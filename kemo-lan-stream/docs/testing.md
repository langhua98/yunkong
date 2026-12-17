# 测试流程（分阶段，设备安全优先）

不允许一开始就改门铃核心进程。按阶段推进，每阶段有明确验收。

## 阶段一：静态检查

```sh
cd device && make CROSS=arm-linux-musleabihf- check
```
- 核对 `rtp_hook.so`：ELF32 / ARM / hard-float ABI、导出 `sendto`、`NEEDED` 只含 musl 加载器。
- 检查 ciapp 动态符号里确有 `sendto` 等（在设备上 `hexdump`/现有工具，或离线对 ciapp.bin 分析）。

**验收**：`.so` 能在目标系统加载且无未解析符号（设备上 `LD_PRELOAD` 一个无害命令试）。

> 本仓库内：已用 `arm-linux-gnueabihf-`（glibc）交叉验证 ELF32/ARM/hard-float 与导出符号；
> 真·musl 无未解析符号需用你的 musl 工具链在设备上确认。

## 阶段二：非侵入式验证（电脑端，已在本仓库通过）

```sh
cd kemo-lan-stream
python3 -m pytest tests/ -q
```
覆盖：RTP 解析、H.264/H.265 拆包（single/STAP-A/AP/FU）、AES-128-CBC 往返、
以及**端到端**：合成真实 H.264/H.265 → RTP(含 FU 分片) → AES → 真 UDP → 接收 → 解密 →
拆包 → 写文件 → ffmpeg 解码出相同帧数。

也可跑真程序：
```sh
cd receiver
LAN_DECRYPT=none python3 lan_recv.py --port 9000 --codec auto --output file --out-path cap.h264 --duration 10
# 另开一个发包端（或接设备 tee），结束后：
ffplay cap.h264
```

**验收**：电脑能生成可播放的 H.264/H.265。✅ 已通过（22 用例）。

## 阶段三：设备端兼容性验证（不改视频路径）

- 在设备上 `HOOK_DST_IP` **不设**（库保持透明）或指向一个丢弃端口，`LD_PRELOAD` 加载，
  确认 ciapp 正常启动、原功能不受影响、`/tmp/hook.log` 能写。
- 开 `HOOK_LOG=1` 但用一个不影响业务的目标，观察 `seen`（命中 UDP 总数）增长、`hit`（识别为
  视频）是否为 0（此阶段不该误判信令为视频）。

**验收**：动态库初始化、真实函数调用、异常处理、日志都正常，原视频路径不变。

## 阶段四：Watchdog 安全验证

见 recovery.md。**未完成不得进入核心进程替换测试。**

## 阶段五：局域网视频传输测试

完成阶段四后：
```sh
HOOK_DST_IP=192.168.1.183 HOOK_LOG=1 HOOK_WD_VERIFIED=1 sh deploy.sh tee   # 设备
python3 lan_recv.py --port 9000 --kemo-pull <path> --output both --out-path lan.h264  # 电脑
```
记录：原始视频数据格式、包数、实际传输目标（`hook.log`）、本地接收字节/包数、帧率、延迟、丢包率
（lan_recv 的 `[stat]`/`[done]`）。

## 阶段六：连续播放测试（≥60 秒）

`--duration 90` 连续跑。检查：是否连续、花屏、明显丢帧、内存增长、会话断开、设备是否复位。

## 阶段七：恢复测试

```sh
sh restore.sh         # 或 sh restore.sh reboot
```
确认：ciapp 正常、watchdog 正常、设备重新上线、原云端预览正常、/tmp 临时文件清理。

---

### 本仓库当前测试结论

| 项 | 状态 |
|----|------|
| RTP / 拆包 / AES / Annex-B / UDP 端到端（合成码流） | ✅ 22 用例通过，ffmpeg 可解码 |
| `rtp_hook.so` 架构（ELF32/ARM/hard-float）、导出符号、tee 功能自测 | ✅ 通过（glibc 交叉 + 本机功能自测） |
| musl 无未解析符号加载、真机 sendto 承载视频、AES 范围/顺序、会话入口名、Watchdog 语义 | ⏳ 需你的设备与 kemo_pull.py 确认 |
