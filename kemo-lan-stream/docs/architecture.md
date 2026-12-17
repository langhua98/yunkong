# 架构

目标：自有 Kemo/EKEN 门铃在**授权的局域网**内，把视频直接发到同一网段的电脑，
电脑解密、拆包、连续播放 H.264/H.265，同时**不破坏设备原功能、可一键恢复**。

## 数据流

```
门铃 (192.168.1.180)
  └─ ciapp（原厂进程，硬件 H.264/H.265 编码）
       └─ sendto()  ← rtp_hook.so 在此拦截（LD_PRELOAD）
            ├─(tee) 原包仍发往云端中转  → 云端预览照常
            └─ 复制一份 UDP/RTP → 192.168.1.183:9000（局域网直连）
                                        │
电脑 (192.168.1.183)                     ▼
  receiver/lan_recv.py
    ├─ kemo_adapter   会话建立 / 鉴权 / 取 pk / 保活 / 结束（复用 kemo_pull.py）
    ├─ video_receiver UDP 接收 + 缓冲 + 统计（速率/丢包/帧）
    └─ video_decoder  (会话解密) → RTP 解析 → H.264/H.265 拆包 → Annex-B
            └─ Sink → ffplay 实时播放 和/或 output.h264/.h265 文件
```

> 这是目标链路。**真正的发送接口与封装顺序必须用真机抓包确认**：动态符号里有
> `sendto` 不代表视频一定走它；AES 覆盖的范围、与 RTP 头的先后关系也要实测。

## 设备侧：rtp_hook.so（L 法）

- 纯 C，`dlsym(RTLD_NEXT)` 取真正的 `sendto`，`pthread_once` 一次性初始化。
- **保守识别**：只有 `AF_INET`+UDP、长度≥阈值、首字节 RTP v2、（可选）落在端口/IP
  范围内的包才处理；其余原样放行。默认不配 `HOOK_DST_IP` 就完全透明。
- **tee 模式（默认）**：原包照发 + 复制到 LAN，设备行为零改动，回滚最简单。
- 任何异常都回落到原始 `sendto`，不因日志/辅助 socket 失败影响通信。
- 不解密、不改写、不伪造任何内容——只是把一个已有的 UDP 包多发一份。

## 电脑侧：receiver

| 模块 | 职责 | 协议耦合 |
|------|------|----------|
| `config.py` | 所有可配项（IP/端口/编码/解密/输出/kemo_pull 路径） | 无 |
| `video_receiver.py` | UDP 收包、队列缓冲、速率/丢包/帧统计 | 无（标准 RTP 序号） |
| `video_decoder.py` | RTP 解析、H.264/H.265 拆包、Annex-B、ffplay/文件 | 无（RFC 标准） |
| `kemo_adapter.py` | 会话/签名/pk/保活/解密 —— **调用你的 kemo_pull.py** | 强（必须复用真机实现） |
| `lan_recv.py` | 把上面接起来，模式 A（播放）/ B（文件） | 组合 |

**分层原因**：标准 RTP/拆包/AES 是协议无关的、可脱离设备用合成码流验证（tests/）；
而登录签名、会话、pk 派生、解密范围是厂商私有且必须与真机一致，所以集中在
`kemo_adapter`，由它复用 `kemo_pull.py`，而不是重写。

## 已验证 vs. 待真机验证

- ✅ 已在本仓库用合成真实码流端到端验证：UDP 传输、RTP 解析、FU-A/FU 重组、
  STAP-A/AP 聚合、AES-128-CBC 往返、Annex-B 输出、ffmpeg 可解码（见 tests/）。
- ✅ 设备库：交叉编译为 ELF32/ARM/hard-float、导出 `sendto`、tee 逻辑功能自测通过。
- ⏳ 待真机：`sendto` 是否真的承载视频、AES 的 key/iv/范围/顺序、会话入口函数名、
  Watchdog 超时与关闭语义。这些只能在你的设备上确认（见 testing.md 阶段三~七）。
