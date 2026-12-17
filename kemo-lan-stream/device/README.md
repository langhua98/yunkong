# device/ — 设备端拦截库与部署

局域网视频直传的设备侧（L 法）。核心是一个用户态 `LD_PRELOAD` 库，把 ciapp
本要发往云端的视频 RTP 包**复制一份**直发到局域网电脑；其余通信一律原样放行。

| 文件 | 作用 |
|------|------|
| `rtp_hook.c` | 拦截 `sendto()` 的纯 C 源码 |
| `Makefile` | 交叉编译 + `readelf` 检查 |
| `deploy.sh` | 预检查 / 部署（Watchdog 安全门控） |
| `restore.sh` | 一键回滚（**部署前先备好**） |

## 1. 编译

目标 ABI：`ARMv7 / Tina Linux / musl / hard-float`。

```sh
# 用你的 musl 工具链（推荐）
make CROSS=arm-linux-musleabihf-
# 或 Allwinner Tina SDK 的工具链前缀
make CROSS=/path/to/tina/.../arm-openwrt-linux-muslgnueabi-
make check          # 核对 ELF32 / ARM / 依赖 / 导出 sendto / 未解析符号
```

> ⚠️ 不要用宿主 `gcc` 或 `arm-linux-gnueabihf-`(glibc) 产物上设备：它们带
> `@GLIBC_*` 版本化符号，在 musl 上**无法解析**、不能加载。那两种只用于
> 代码/告警/架构验证。真正上设备的 `.so` 必须由 **musl hard-float** 工具链产出。
> 本仓库只提交源码，不提交 `.so`——请在本地按上面编译。

验收（阶段一）：`make check` 应显示 `ELF32 / ARM / hard-float ABI`、导出 `sendto`，
且 `NEEDED` 只有 musl 加载器（如 `libc.so`）。在设备上 `LD_PRELOAD` 一个无害命令
确认不产生未解析符号。

## 2. 工作模式

- **tee（默认，最安全）**：原包照发云端 + 复制一份到 LAN。设备行为零改动、
  云端预览照常、回滚最简单。推荐一直用这个。
- **redirect**（`HOOK_MODE=redirect`）：只发 LAN、不发原目标，并对 ciapp 谎报
  发送成功。会切断云端预览，仅在明确需要时用。

## 3. 视频流识别（保守优先）

只有**同时**满足以下条件的包才会被处理，其它一律放行：

- `AF_INET` 且走 UDP（`sendto` 的目的地址族为 IPv4）；
- 长度 ≥ `HOOK_MIN_LEN`（默认 32，排除心跳/DNS/信令小包）；
- 负载首字节是 RTP v2（`HOOK_REQUIRE_RTP=1`，默认开）；
- 若设了端口范围 / 目的 IP，还需落在范围内。

默认**不配置目标地址就完全透明**，不处理任何数据。首次务必开 `HOOK_LOG=1`，
看 `/tmp/hook.log` 里 `seen/hit` 比例，确认只命中视频、没有误伤信令，再逐步收窄
`HOOK_MATCH_PORT_MIN/MAX`、`HOOK_MATCH_IP`。

### 环境变量

| 变量 | 默认 | 说明 |
|------|------|------|
| `HOOK_DST_IP` | （空=禁用） | 接收电脑 IP，**必填才生效** |
| `HOOK_DST_PORT` | 9000 | 接收端口 |
| `HOOK_MODE` | tee | `tee` / `redirect` |
| `HOOK_LOG` | 0 | 1=开调试日志 |
| `HOOK_LOG_PATH` | /tmp/hook.log | 日志路径 |
| `HOOK_MATCH_PORT_MIN` | 0 | 目的端口下限（0=不过滤） |
| `HOOK_MATCH_PORT_MAX` | 0 | 目的端口上限（0=不过滤） |
| `HOOK_MATCH_IP` | （空） | 只处理发往该目的 IP 的包 |
| `HOOK_MIN_LEN` | 32 | 视频包最小长度 |
| `HOOK_REQUIRE_RTP` | 1 | 要求 RTP v2 首字节 |

## 4. 部署（⚠️ Watchdog 风险）

**ciapp 持有 `/dev/watchdog`，超时时间未知。** kill ciapp 会关闭该 fd，若内核
`NOWAYOUT` 生效或新进程没能及时重新喂狗，设备会在未知超时后**硬复位**。

因此 `deploy.sh` 默认只做预检查，且**拒绝**在未验证 Watchdog 前替换核心进程：

```sh
./deploy.sh preflight          # 只读检查：ciapp、.so 架构、配置、watchdog 持有者、空间
```

完成 `docs/recovery.md` 阶段四（确认超时/关闭语义/单开/断电恢复）后，再授权替换：

```sh
HOOK_DST_IP=192.168.1.183 HOOK_DST_PORT=9000 HOOK_WD_VERIFIED=1 ./deploy.sh tee
```

`tee` 会：保存原始 PID/argv/env/cwd 到 `/tmp/kemo-deploy/` → `kill` 旧 ciapp →
带 `LD_PRELOAD` 重启 → 自检（存活 / 是否加载 `.so` / 是否重新持有 watchdog）。
任一自检失败都会提示运行 `restore.sh` 或断电。

## 5. 回滚

```sh
./restore.sh          # 温和：停注入版、用原始参数重启干净 ciapp，并自检
./restore.sh reboot   # 彻底（最可靠）：重启，rcS 按出厂方式拉起 ciapp
```

所有运行期文件都在 `/tmp`，重启清空。**从不改 `/usr`、`/etc`、rootfs**，所以
最终兜底永远是：物理断电再上电 = 原始固件行为。
