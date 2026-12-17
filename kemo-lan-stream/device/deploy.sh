#!/bin/sh
# deploy.sh — 设备端部署（L 法）。POSIX sh / BusyBox ash 兼容。
# =============================================================================
# 安全第一。本脚本默认只做"预检查"（preflight），不会碰核心进程。
#
# 真正替换 ciapp（kill + 带 LD_PRELOAD 重启）是整个项目最大的设备风险，
# 因为 ciapp 持有 /dev/watchdog 而超时未知。在你没有按 docs/recovery.md 的
# 阶段四完成 Watchdog 验证之前，本脚本"拒绝"执行替换，而不是冒险去做。
#
# 用法：
#   ./deploy.sh preflight                 # 默认：只检查，不改任何东西
#   ./deploy.sh tee                        # 装 .so 并以 tee 模式重启 ciapp
#                                          #   —— 仅在设置 HOOK_WD_VERIFIED=1 时才真正执行
#   HOOK_WD_VERIFIED=1 ./deploy.sh tee     # 你已完成 Watchdog 验证，授权替换
#
# 环境变量：
#   HOOK_DST_IP           接收电脑 IP（tee 模式必填）
#   HOOK_DST_PORT         接收端口（默认 9000）
#   HOOK_MATCH_PORT_MIN/MAX, HOOK_MATCH_IP, HOOK_MIN_LEN, HOOK_REQUIRE_RTP
#                         —— 透传给 rtp_hook.so，用于收窄视频流识别
#   HOOK_WD_VERIFIED=1    明确声明"我已验证 Watchdog 关闭语义/超时/单开行为"
#   SO_SRC                rtp_hook.so 源路径（默认与本脚本同目录）
#
# 约定：所有运行期文件放 /tmp（重启自动清理），绝不改 /usr、/etc、只读 rootfs。
# =============================================================================

set -u

SELF_DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd || echo .)
SO_SRC=${SO_SRC:-$SELF_DIR/rtp_hook.so}
SO_DST=/tmp/rtp_hook.so
STATE=/tmp/kemo-deploy        # 保存原始 PID / argv / env / cwd，供 restore.sh 用
LOG=/tmp/hook.log
WATCHDOG=/dev/watchdog

say()  { printf '%s\n' "$*"; }
err()  { printf 'ERROR: %s\n' "$*" >&2; }
hr()   { printf -- '----------------------------------------\n'; }

# --- 找 ciapp 的 PID（不用 pidof，BusyBox 不一定带全）-------------------------
find_ciapp() {
    for d in /proc/[0-9]*; do
        [ -r "$d/comm" ] || continue
        c=$(cat "$d/comm" 2>/dev/null)
        if [ "$c" = "ciapp" ]; then
            printf '%s\n' "${d#/proc/}"
            return 0
        fi
    done
    # comm 可能被截断，兜底查 cmdline
    for d in /proc/[0-9]*; do
        [ -r "$d/cmdline" ] || continue
        case "$(tr '\0' ' ' < "$d/cmdline" 2>/dev/null)" in
            */ciapp*|ciapp*) printf '%s\n' "${d#/proc/}"; return 0 ;;
        esac
    done
    return 1
}

# --- 谁持有 /dev/watchdog ----------------------------------------------------
watchdog_holder() {
    for d in /proc/[0-9]*; do
        [ -d "$d/fd" ] || continue
        for l in "$d/fd"/*; do
            [ -e "$l" ] || continue
            tgt=$(readlink "$l" 2>/dev/null)
            if [ "$tgt" = "$WATCHDOG" ]; then
                printf '%s\n' "${d#/proc/}"
                return 0
            fi
        done 2>/dev/null
    done
    return 1
}

# --- 读 ELF 头，确认 ELF32 / little-endian / ARM(0x28) ------------------------
# 设备没有 readelf，用 hexdump 读前 20 字节。
check_elf_arm() {
    f=$1
    [ -r "$f" ] || { err "找不到 $f"; return 1; }
    command -v hexdump >/dev/null 2>&1 || { say "  (设备无 hexdump，跳过 ELF 校验)"; return 0; }
    magic=$(hexdump -n 4 -e '4/1 "%02x"' "$f" 2>/dev/null)
    if [ "$magic" != "7f454c46" ]; then err "$f 不是 ELF（magic=$magic）"; return 1; fi
    cls=$(hexdump -s 4 -n 1 -e '1/1 "%d"' "$f" 2>/dev/null)   # 1=ELF32
    dat=$(hexdump -s 5 -n 1 -e '1/1 "%d"' "$f" 2>/dev/null)   # 1=LE
    mach=$(hexdump -s 18 -n 2 -e '1/2 "%d"' "$f" 2>/dev/null) # 40=ARM(LE读)
    say "  ELF: class=$cls(1=32) data=$dat(1=LE) machine=$mach(40=ARM)"
    [ "$cls" = "1" ] && [ "$dat" = "1" ] && [ "$mach" = "40" ] || {
        err "$f 架构不符（需要 ELF32/LE/ARM）"; return 1; }
    return 0
}

# ============================================================================ #
preflight() {
    rc=0
    hr; say "预检查（不改动任何东西）"; hr

    say "[1] ciapp 运行状态"
    if PID=$(find_ciapp); then
        say "  ciapp PID=$PID"
        say "  cmdline: $(tr '\0' ' ' < /proc/$PID/cmdline 2>/dev/null)"
    else
        err "  没找到 ciapp 进程"; rc=1
    fi

    say "[2] rtp_hook.so"
    if [ -r "$SO_SRC" ]; then
        say "  源: $SO_SRC ($(wc -c < "$SO_SRC" 2>/dev/null) 字节)"
        command -v md5sum >/dev/null 2>&1 && say "  md5: $(md5sum "$SO_SRC" | awk '{print $1}')"
        check_elf_arm "$SO_SRC" || rc=1
    else
        err "  找不到 $SO_SRC —— 先交叉编译并上传到设备"; rc=1
    fi

    say "[3] 接收端配置"
    if [ -n "${HOOK_DST_IP:-}" ]; then
        say "  HOOK_DST_IP=$HOOK_DST_IP HOOK_DST_PORT=${HOOK_DST_PORT:-9000}"
        # 能 ping 通最好，但很多设备 busybox ping 需要 root/受限，失败不算错
        if command -v ping >/dev/null 2>&1; then
            ping -c1 -W1 "$HOOK_DST_IP" >/dev/null 2>&1 && say "  ping 通" || say "  ping 不通（可能正常：对方防火墙）"
        fi
    else
        say "  HOOK_DST_IP 未设置（tee 模式会用到）"
    fi

    say "[4] Watchdog 状态  <<< 最高风险"
    if [ -e "$WATCHDOG" ]; then
        if WH=$(watchdog_holder); then
            say "  /dev/watchdog 由 PID=$WH 持有  ($(cat /proc/$WH/comm 2>/dev/null))"
        else
            say "  /dev/watchdog 当前无人持有"
        fi
        say "  !! 超时时间 / NOWAYOUT / 单开行为均未知。"
        say "  !! 替换 ciapp 会关闭它的 watchdog fd，可能触发硬件复位。"
        say "  !! 请先完成 docs/recovery.md 阶段四验证。"
    else
        say "  无 $WATCHDOG 节点"
    fi

    say "[5] 可写空间"
    say "  /tmp: $(df -h /tmp 2>/dev/null | awk 'NR==2{print $4" 可用"}')"

    hr
    if [ "$rc" = 0 ]; then say "预检查通过。"; else err "预检查发现问题（见上）。"; fi
    return $rc
}

# 保存恢复所需的原始信息
save_state() {
    PID=$1
    mkdir -p "$STATE"
    tr '\0' '\n' < /proc/$PID/cmdline > "$STATE/argv"      2>/dev/null
    tr '\0' '\n' < /proc/$PID/environ > "$STATE/environ"   2>/dev/null
    readlink /proc/$PID/cwd           > "$STATE/cwd"       2>/dev/null
    readlink /proc/$PID/exe           > "$STATE/exe"       2>/dev/null
    printf '%s\n' "$PID"              > "$STATE/orig_pid"
    say "  已保存原始状态到 $STATE/（restore.sh 会用到）"
}

tee_deploy() {
    # 先把前置检查全过一遍
    preflight || { err "预检查未通过，终止。"; return 1; }

    if [ -z "${HOOK_DST_IP:-}" ]; then
        err "tee 模式必须设置 HOOK_DST_IP"; return 1
    fi

    hr
    say "准备以 tee 模式替换 ciapp。"
    say "这会：kill 现有 ciapp -> 立刻带 LD_PRELOAD 重启。"
    say "ciapp 的 /dev/watchdog fd 会在 kill 时关闭。"
    hr

    if [ "${HOOK_WD_VERIFIED:-0}" != "1" ]; then
        err "拒绝执行：未确认 Watchdog 安全。"
        say ""
        say "原因：ciapp 关闭 /dev/watchdog 后，若内核 NOWAYOUT 生效或"
        say "      新进程未能及时重新喂狗，设备会在未知的超时后硬复位。"
        say "      仅凭 kill + 重启命令无法保证安全交接。"
        say ""
        say "要继续，必须先按 docs/recovery.md 阶段四验证："
        say "  1) 确认 Watchdog 芯片/驱动的超时时间；"
        say "  2) 确认关闭 fd 的语义（是否 'V' 魔术字优雅关闭 / NOWAYOUT）；"
        say "  3) 确认设备节点能否被新进程及时重新打开（单开/多开）；"
        say "  4) 备好断电恢复手段与 restore.sh。"
        say ""
        say "完成后再运行： HOOK_WD_VERIFIED=1 $0 tee"
        return 2
    fi

    PID=$(find_ciapp) || { err "找不到 ciapp"; return 1; }
    save_state "$PID"

    cp "$SO_SRC" "$SO_DST" || { err "复制 .so 到 $SO_DST 失败"; return 1; }
    : > "$LOG" 2>/dev/null || true

    # 组装环境与参数
    CWD=$(cat "$STATE/cwd" 2>/dev/null); [ -d "$CWD" ] || CWD=/
    set --
    while IFS= read -r a; do set -- "$@" "$a"; done < "$STATE/argv"
    [ "$#" -ge 1 ] || set -- /usr/bin/ciapp

    say ">>> kill $PID 并带 LD_PRELOAD 重启（tee -> $HOOK_DST_IP:${HOOK_DST_PORT:-9000}）"
    say ">>> 若 60 秒内设备复位，断电再上电即可恢复出厂启动（不会写死任何东西）。"

    kill "$PID" 2>/dev/null
    # 等它真的退出（最多 3 秒）
    i=0; while [ $i -lt 30 ] && [ -d "/proc/$PID" ]; do usleep 100000 2>/dev/null || sleep 1; i=$((i+1)); done

    cd "$CWD" 2>/dev/null || cd /
    HOOK_DST_IP="$HOOK_DST_IP" \
    HOOK_DST_PORT="${HOOK_DST_PORT:-9000}" \
    HOOK_MODE=tee \
    HOOK_LOG="${HOOK_LOG:-1}" \
    HOOK_MATCH_PORT_MIN="${HOOK_MATCH_PORT_MIN:-}" \
    HOOK_MATCH_PORT_MAX="${HOOK_MATCH_PORT_MAX:-}" \
    HOOK_MATCH_IP="${HOOK_MATCH_IP:-}" \
    HOOK_MIN_LEN="${HOOK_MIN_LEN:-}" \
    HOOK_REQUIRE_RTP="${HOOK_REQUIRE_RTP:-1}" \
    LD_PRELOAD="$SO_DST" \
    "$@" &
    NEWPID=$!
    printf '%s\n' "$NEWPID" > "$STATE/new_pid"

    # 验证：新进程活着 + 真的加载了 .so + 重新持有了 watchdog
    sleep 2
    rc=0
    if [ -d "/proc/$NEWPID" ]; then
        say "  新 ciapp PID=$NEWPID 存活"
    else
        err "  新 ciapp 启动即退出！立刻运行 ./restore.sh（或断电重启）"; return 1
    fi
    if grep -q rtp_hook.so /proc/$NEWPID/maps 2>/dev/null; then
        say "  已加载 rtp_hook.so"
    else
        err "  新进程未加载 rtp_hook.so（LD_PRELOAD 没生效）"; rc=1
    fi
    if WH=$(watchdog_holder); then
        say "  /dev/watchdog 现由 PID=$WH 持有"
        [ "$WH" = "$NEWPID" ] || say "  （注意：持有者不是新 ciapp，确认喂狗是否正常）"
    else
        err "  没有进程持有 /dev/watchdog —— 若硬件狗在跑，设备可能很快复位！准备断电恢复。"; rc=1
    fi
    hr
    [ "$rc" = 0 ] && say "tee 部署完成。电脑端运行 receiver/lan_recv.py 接收。" \
                  || err "部署存在问题，必要时执行 ./restore.sh。"
    say "调试日志：$LOG"
    return $rc
}

ACTION=${1:-preflight}
case "$ACTION" in
    preflight) preflight ;;
    tee)       tee_deploy ;;
    *) err "未知动作 '$ACTION'（可用：preflight | tee）"; exit 2 ;;
esac
