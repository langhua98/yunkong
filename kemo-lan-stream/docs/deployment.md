# 部署

> 顺序很重要。先把电脑端跑通（非侵入式），再碰设备；碰设备前先做完 Watchdog 验证
> （recovery.md 阶段四），并备好 `restore.sh`。

## A. 电脑端（先做，零风险）

```sh
cd receiver
python3 -m venv .venv && . .venv/bin/activate      # 可选
pip install -r requirements.txt                    # cryptography；FFmpeg 需系统另装
```

先不接设备，用合成码流确认管线（见 testing.md 阶段二）。确认 ffplay 能出画面后再往下。

接真机（需要你的 `kemo_pull.py`）：

```sh
python3 lan_recv.py \
  --listen 0.0.0.0 --port 9000 \
  --device 192.168.1.180 \
  --kemo-pull /path/to/iWFCam_配网/kemo_pull.py \
  --codec auto --decrypt kemo --decrypt-scope payload \
  --output play
```

- `--decrypt none` 可先验证"收到的就是明文码流"（配合设备 tee）。
- `--output file --out-path cap.h264` 存裸流，便于离线用 ffmpeg 分析。
- 所有项也可用环境变量（见 config.py）。

## B. 设备端交叉编译

在装了 musl hard-float 工具链（或 Tina SDK）的机器上：

```sh
cd device
make CROSS=arm-linux-musleabihf-        # 或你的 Tina SDK 前缀
make CROSS=arm-linux-musleabihf- check  # 核对 ELF32/ARM/hard-float、依赖、导出符号
```

把产物 `rtp_hook.so` 传到设备 `/tmp/`（设备根文件系统只读，用 `/tmp`）：

```sh
# 举例：设备有 NFS 客户端，可挂载电脑共享目录拷过去；或用你现有的传输方式
```

## C. 设备端预检查（不改任何东西）

```sh
cd /tmp && sh deploy.sh preflight
```

看清楚：ciapp PID、`.so` 架构是否 ELF32/ARM、接收端配置、**谁持有 /dev/watchdog**、
/tmp 空间。有问题先解决，不要往下。

## D. 启用 tee（替换核心进程，⚠️ 有风险）

**只有在完成 recovery.md 阶段四、确认 Watchdog 安全后**才做这一步，并确保能物理断电：

```sh
HOOK_DST_IP=192.168.1.183 HOOK_DST_PORT=9000 \
HOOK_LOG=1 HOOK_WD_VERIFIED=1 \
sh deploy.sh tee
```

脚本会 kill 旧 ciapp、带 `LD_PRELOAD` 重启、并自检（存活/是否加载 .so/是否重新持有
watchdog）。随后在电脑端运行 lan_recv.py。首次务必开 `HOOK_LOG=1`，查 `/tmp/hook.log`
的 `seen/hit`，确认只命中视频流。

收窄识别（确认了视频源端口后，减少误伤）：

```sh
HOOK_DST_IP=192.168.1.183 HOOK_MATCH_PORT_MIN=6000 HOOK_MATCH_PORT_MAX=6100 \
HOOK_MATCH_IP=<云端中转IP> HOOK_WD_VERIFIED=1 sh deploy.sh tee
```

## E. 出问题

见 recovery.md。最快：`sh restore.sh` → 不行 `sh restore.sh reboot` → 再不行物理断电。
因为从不写 rootfs，断电上电即原始固件。
