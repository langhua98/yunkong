# kemo-lan-stream

自有 Kemo/EKEN 智能门铃 **局域网视频直传**（L 法）。在授权环境下，把门铃本要经公网
云端中转的视频 RTP，直接送到同一局域网的电脑，低延迟播放 H.264/H.265，并保持设备原
功能与一键恢复。

```
device/     设备端 LD_PRELOAD 拦截库（纯 C）+ 交叉编译 + 部署/回滚（Watchdog 安全门控）
receiver/   电脑端：UDP 接收 → 会话解密 → RTP 拆包 → ffplay/裸流
tests/      协议无关部分的真实测试（含合成码流端到端）
docs/       架构 / 部署 / 恢复 / 测试
```

## 快速上手

```sh
# 电脑端（零风险，先跑通）
python3 -m pytest tests/ -q                      # 验证 RTP/拆包/AES/端到端
cd receiver && pip install -r requirements.txt   # FFmpeg 需系统另装

# 设备端（交叉编译，用你的 musl hard-float / Tina SDK 工具链）
cd device && make CROSS=arm-linux-musleabihf- check
```

接真机的完整步骤见 `docs/deployment.md`；**动设备前务必先读 `docs/recovery.md`**。

## 边界

仅用于**设备所有者授权的本地视频传输**。不用于未授权访问其他设备、获取他人视频/账号、
破解第三方认证、冒充他人、修改厂商服务器或绕过设备所有者的访问控制。

## 已完成 vs. 需你的设备确认（重要，勿当全部已完成）

| 已在本仓库验证 ✅ | 需真机 / 你的 kemo_pull.py 确认 ⏳ |
|---|---|
| RTP 解析、H.264/H.265 拆包（single/STAP-A/AP/FU）| `sendto` 是否真承载视频 |
| AES-128-CBC 往返、`pk[:16]` 作 key/iv 方案 | AES 的 key/iv/覆盖范围/与 RTP 头的顺序 |
| UDP→解密→拆包→文件 端到端，ffmpeg 可解码（22 用例）| 会话入口函数名、pk 的真实获取路径 |
| `.so` 为 ELF32/ARM/hard-float、导出 `sendto`、tee 功能自测 | musl 上无未解析符号、能在设备加载 |
| deploy/restore 的 Watchdog 安全门控逻辑 | Watchdog 超时 / NOWAYOUT / 单开语义 |

> **关于 `kemo_pull.py`**：规格书要求复用它实现的登录签名、会话、`pk`、拆包，**不要重写**。
> 本仓库里没有该文件（它属于 `iWFCam_配网/`）。`receiver/kemo_adapter.py` 以"适配"方式
> 调用它：用 `--kemo-pull <路径>` 或 `KEMO_PULL_PATH` 指定；找不到就明确报错并给出做法，
> **绝不臆造协议**。未接入它时，可用 `LAN_DECRYPT=none` + tests 的合成码流验证整条管线。
