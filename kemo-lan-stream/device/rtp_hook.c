/*
 * rtp_hook.c — 用户态 sendto() 拦截库（L 法）
 * -----------------------------------------------------------------------------
 * 用途：在"自有设备 / 授权环境"里，把门铃 ciapp 本来要发往云端中转的视频 RTP 包，
 *       额外复制一份（默认 tee 模式）直接发到同一局域网里的接收电脑，从而省掉公网
 *       绕行、降低延迟。其它所有网络通信保持原样。
 *
 * 设计原则（对应需求规格书 4.2 / 第五部分）：
 *   1. 只用 dlsym(RTLD_NEXT) 解析真正的 libc 函数，一次性初始化（线程安全）。
 *   2. 默认极其保守：没配置目标地址、或数据不满足视频流识别条件，一律按原样放行，
 *      绝不处理。未识别的数据流不处理。
 *   3. 任何异常（dlsym 失败、辅助 socket 建立失败、复制失败）都不能影响原始发送，
 *      始终回落到真正的 sendto()。
 *   4. 不改变视频编码数据内容，不引入 C++ 运行时。
 *   5. tee 模式（默认）：原包照发云端 + 复制一份到 LAN —— 对设备行为零改动，最易回滚。
 *      redirect 模式（HOOK_MODE=redirect）：只发 LAN，不发原目标。谨慎使用。
 *
 * 环境变量配置：
 *   HOOK_DST_IP         本地接收电脑 IP（必填，否则本库完全不生效）
 *   HOOK_DST_PORT       视频接收端口（默认 9000）
 *   HOOK_MODE           tee（默认）| redirect
 *   HOOK_LOG            1 开启调试日志（默认 0 关闭）
 *   HOOK_LOG_PATH       日志路径（默认 /tmp/hook.log）
 *   HOOK_MATCH_PORT_MIN 视频源目的端口范围下限（默认 0 = 不按端口过滤）
 *   HOOK_MATCH_PORT_MAX 视频源目的端口范围上限（默认 0 = 不按端口过滤）
 *   HOOK_MATCH_IP       只处理发往该目的 IP 的包（可选；默认不按目的 IP 过滤）
 *   HOOK_MIN_LEN        视频包最小长度（默认 32，排除心跳/信令小包）
 *   HOOK_REQUIRE_RTP    1（默认）要求负载首字节是 RTP v2；0 关闭该检查
 *
 * 编译（目标 musl hard-float，见 Makefile）：
 *   arm-linux-musleabihf-gcc -shared -fPIC -O2 -Wall -Wextra -o rtp_hook.so rtp_hook.c -ldl
 *
 * 使用（设备上，先用 restore.sh 备好回滚）：
 *   HOOK_DST_IP=192.168.1.183 HOOK_DST_PORT=9000 LD_PRELOAD=/tmp/rtp_hook.so <ciapp...>
 *
 * 重要：本库只负责"复制/改发一个已经由 ciapp 产生的 UDP 包"。它不会，也不应该，
 *       去解密、改写或伪造任何内容。视频会话、鉴权、密钥仍由设备与其所有者掌握。
 */

#define _GNU_SOURCE
#include <arpa/inet.h>
#include <dlfcn.h>
#include <errno.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

/* ------------------------------------------------------------------ 原始符号 */

typedef ssize_t (*sendto_fn)(int, const void *, size_t, int,
                             const struct sockaddr *, socklen_t);

static sendto_fn real_sendto = NULL;

/* 配置与派生 socket 一次性初始化 */
static pthread_once_t init_once = PTHREAD_ONCE_INIT;

/* ------------------------------------------------------------------ 配置 */

enum { MODE_TEE = 0, MODE_REDIRECT = 1 };

static struct {
    int            enabled;        /* 配好了 HOOK_DST_IP 才为 1 */
    int            mode;           /* MODE_TEE / MODE_REDIRECT */
    int            log_on;
    int            require_rtp;
    int            min_len;
    uint16_t       port_min;       /* 主机字节序；0 = 不过滤 */
    uint16_t       port_max;
    uint32_t       match_ip_be;    /* 网络字节序；0 = 不过滤 */
    int            has_match_ip;
    struct sockaddr_in dst;        /* LAN 接收端 */
    char           log_path[256];
} cfg;

/* tee/redirect 用的发送 socket（UDP）。初始化失败则保持 -1，拦截自动退化为放行。 */
static int tee_fd = -1;

/* 日志限频：最多每 LOG_MIN_INTERVAL_MS 写一条非错误日志 */
#define LOG_MIN_INTERVAL_MS 500
static pthread_mutex_t log_lock = PTHREAD_MUTEX_INITIALIZER;
static long long last_log_ms = 0;

/* 统计（限频打印用） */
static unsigned long stat_seen = 0;   /* 命中 UDP 的总包数 */
static unsigned long stat_hit = 0;    /* 识别为视频并处理的包数 */

/* ------------------------------------------------------------------ 工具 */

static long long now_ms(void)
{
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (long long)tv.tv_sec * 1000 + tv.tv_usec / 1000;
}

/* 日志绝不因失败而影响调用方；错误日志不限频，普通日志限频。 */
static void hlog(int is_error, const char *fmt, ...)
{
    if (!cfg.log_on)
        return;

    pthread_mutex_lock(&log_lock);
    if (!is_error) {
        long long t = now_ms();
        if (t - last_log_ms < LOG_MIN_INTERVAL_MS) {
            pthread_mutex_unlock(&log_lock);
            return;
        }
        last_log_ms = t;
    }
    pthread_mutex_unlock(&log_lock);

    FILE *f = fopen(cfg.log_path, "a");
    if (!f)
        return;

    time_t now = time(NULL);
    struct tm tmv;
    char ts[32] = "";
    if (localtime_r(&now, &tmv))
        strftime(ts, sizeof ts, "%H:%M:%S", &tmv);

    va_list ap;
    va_start(ap, fmt);
    fprintf(f, "[%s] ", ts);
    vfprintf(f, fmt, ap);
    fputc('\n', f);
    va_end(ap);
    fclose(f);
}

static int parse_bool(const char *v, int dflt)
{
    if (!v || !*v)
        return dflt;
    return (*v == '1' || *v == 'y' || *v == 'Y' || *v == 't' || *v == 'T');
}

/* ------------------------------------------------------------------ 初始化 */

static void init_cfg(void)
{
    /* 先拿到真正的 sendto —— 这是唯一绝不能缺的符号 */
    real_sendto = (sendto_fn)dlsym(RTLD_NEXT, "sendto");

    memset(&cfg, 0, sizeof cfg);
    cfg.mode        = MODE_TEE;
    cfg.require_rtp = 1;
    cfg.min_len     = 32;
    snprintf(cfg.log_path, sizeof cfg.log_path, "%s", "/tmp/hook.log");

    const char *lp = getenv("HOOK_LOG_PATH");
    if (lp && *lp)
        snprintf(cfg.log_path, sizeof cfg.log_path, "%s", lp);
    cfg.log_on = parse_bool(getenv("HOOK_LOG"), 0);

    const char *ip = getenv("HOOK_DST_IP");
    if (!ip || !*ip) {
        /* 没有目标 —— 本库保持完全透明 */
        hlog(1, "rtp_hook loaded but HOOK_DST_IP unset: pass-through only");
        return;
    }

    const char *ps = getenv("HOOK_DST_PORT");
    int port = ps && *ps ? atoi(ps) : 9000;
    if (port <= 0 || port > 65535)
        port = 9000;

    memset(&cfg.dst, 0, sizeof cfg.dst);
    cfg.dst.sin_family = AF_INET;
    cfg.dst.sin_port   = htons((uint16_t)port);
    if (inet_pton(AF_INET, ip, &cfg.dst.sin_addr) != 1) {
        hlog(1, "rtp_hook: bad HOOK_DST_IP '%s', pass-through only", ip);
        return;
    }

    const char *mode = getenv("HOOK_MODE");
    if (mode && strcmp(mode, "redirect") == 0)
        cfg.mode = MODE_REDIRECT;

    cfg.require_rtp = parse_bool(getenv("HOOK_REQUIRE_RTP"), 1);

    const char *ml = getenv("HOOK_MIN_LEN");
    if (ml && *ml) {
        int v = atoi(ml);
        if (v >= 0)
            cfg.min_len = v;
    }

    const char *pmin = getenv("HOOK_MATCH_PORT_MIN");
    const char *pmax = getenv("HOOK_MATCH_PORT_MAX");
    if (pmin && *pmin)
        cfg.port_min = (uint16_t)atoi(pmin);
    if (pmax && *pmax)
        cfg.port_max = (uint16_t)atoi(pmax);

    const char *mip = getenv("HOOK_MATCH_IP");
    if (mip && *mip) {
        struct in_addr a;
        if (inet_pton(AF_INET, mip, &a) == 1) {
            cfg.match_ip_be  = a.s_addr;
            cfg.has_match_ip = 1;
        } else {
            hlog(1, "rtp_hook: bad HOOK_MATCH_IP '%s', ignored", mip);
        }
    }

    /* 建一个独立 UDP socket 发送复制/改发包，避免动到 ciapp 自己的 fd */
    tee_fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (tee_fd < 0) {
        hlog(1, "rtp_hook: tee socket() failed (%s); pass-through only",
             strerror(errno));
        return;   /* enabled 保持 0 */
    }

    cfg.enabled = 1;
    hlog(1, "rtp_hook enabled: dst=%s:%d mode=%s rtp=%d min_len=%d "
            "port=[%u,%u] match_ip=%d",
         ip, port, cfg.mode == MODE_REDIRECT ? "redirect" : "tee",
         cfg.require_rtp, cfg.min_len, cfg.port_min, cfg.port_max,
         cfg.has_match_ip);
}

static inline void ensure_init(void)
{
    pthread_once(&init_once, init_cfg);
}

/* ------------------------------------------------------------------ 识别 */

/*
 * RTP 固定头（RFC 3550）：第 1 字节高 2 位为版本号，必须为 2。
 * 这只是"看起来像 RTP"的弱判据，必须与地址/端口/长度一起用，且仍需运行时日志验证。
 */
static int looks_like_rtp(const unsigned char *p, size_t len)
{
    if (len < 12)                 /* RTP 固定头 12 字节 */
        return 0;
    if ((p[0] >> 6) != 2)         /* version == 2 */
        return 0;
    return 1;
}

/*
 * 判断这个 sendto 是否是我们要处理的视频流。返回 1 处理，0 放行。
 * 需求：不能仅凭长度判断；综合 AF_INET + 目的端口/IP + RTP 版本 + 长度。
 */
static int match_video(const void *buf, size_t len,
                       const struct sockaddr *to, socklen_t tolen)
{
    if (!cfg.enabled)
        return 0;
    if (!to || tolen < (socklen_t)sizeof(struct sockaddr_in))
        return 0;
    if (to->sa_family != AF_INET)                 /* 只处理 IPv4 UDP */
        return 0;
    if ((int)len < cfg.min_len)                   /* 排除心跳/小信令包 */
        return 0;

    const struct sockaddr_in *sin = (const struct sockaddr_in *)to;

    if (cfg.has_match_ip && sin->sin_addr.s_addr != cfg.match_ip_be)
        return 0;

    if (cfg.port_min || cfg.port_max) {
        uint16_t dport = ntohs(sin->sin_port);
        uint16_t lo = cfg.port_min ? cfg.port_min : 0;
        uint16_t hi = cfg.port_max ? cfg.port_max : 65535;
        if (dport < lo || dport > hi)
            return 0;
    }

    if (cfg.require_rtp && !looks_like_rtp((const unsigned char *)buf, len))
        return 0;

    return 1;
}

/* ------------------------------------------------------------------ 拦截点 */

ssize_t sendto(int sockfd, const void *buf, size_t len, int flags,
               const struct sockaddr *dest_addr, socklen_t addrlen)
{
    ensure_init();

    /* real_sendto 必须存在；否则这个进程无论如何都发不了包，照原样返回错误。 */
    if (!real_sendto) {
        errno = ENOSYS;
        return -1;
    }

    if (!cfg.enabled)
        return real_sendto(sockfd, buf, len, flags, dest_addr, addrlen);

    __atomic_add_fetch(&stat_seen, 1, __ATOMIC_RELAXED);

    int hit = match_video(buf, len, dest_addr, addrlen);
    if (!hit) {
        /* 非目标流：完全不干预 */
        return real_sendto(sockfd, buf, len, flags, dest_addr, addrlen);
    }

    __atomic_add_fetch(&stat_hit, 1, __ATOMIC_RELAXED);

    /* 复制一份到 LAN。失败绝不影响原发送。 */
    if (tee_fd >= 0) {
        ssize_t c = real_sendto(tee_fd, buf, len, 0,
                                (const struct sockaddr *)&cfg.dst,
                                sizeof cfg.dst);
        if (c < 0)
            hlog(1, "tee sendto LAN failed: %s", strerror(errno));
    }

    if (cfg.log_on) {
        const struct sockaddr_in *sin = (const struct sockaddr_in *)dest_addr;
        char ipbuf[INET_ADDRSTRLEN] = "?";
        inet_ntop(AF_INET, &sin->sin_addr, ipbuf, sizeof ipbuf);
        hlog(0, "video %s %s:%u len=%zu seen=%lu hit=%lu",
             cfg.mode == MODE_REDIRECT ? "redirect->LAN" : "tee->LAN",
             ipbuf, ntohs(sin->sin_port), len,
             __atomic_load_n(&stat_seen, __ATOMIC_RELAXED),
             __atomic_load_n(&stat_hit, __ATOMIC_RELAXED));
    }

    if (cfg.mode == MODE_REDIRECT) {
        /*
         * 只发 LAN：返回"仿佛原发送成功"的字节数，让 ciapp 认为云端发送正常，
         * 不触发它的错误重连逻辑。注意这会切断云端预览——仅在明确需要时使用。
         */
        return (ssize_t)len;
    }

    /* tee（默认）：原包照常发往原目标，设备行为完全不变 */
    return real_sendto(sockfd, buf, len, flags, dest_addr, addrlen);
}
