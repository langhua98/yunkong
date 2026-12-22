# 小橘云控（yunkong）

小橘推送「云控」的控制端代码，搬到这里来写新软件。

2026-12-15 从 [langhua98/meta-work](https://github.com/langhua98/meta-work)（提交 `55bc48c`）搬过来，**带着提交历史**（`git log -- ios/Remote` 能看到每个文件是怎么一步步改过来的）。meta-work 里的那份**没删**，小橘推送还在用。

这个 App 是怎么来的（监控从厂家 App 换到我们自己的 App，中间用了哪些技术）：见 [docs/心路历程.md](docs/心路历程.md)。

## 小橘云控 App（iPhone）

单独的 iPhone 云控 App，照苹果的设计规范（HIG）做成**监控控制台**。两个 App 可以同时装。

- **控制台**：每台绑定的设备一张卡片，上面直接播**实时小画面**（低清晰度、不带声音；设置里可选一直播 / 只在 Wi-Fi 下 / 不播；电量低的设备不自动播），角上是在线状态、电量、夜视。顶上一排汇总：几台在线、几台没回应、几台电量低、几条在执行。
- **设备页**：点卡片进去，上面接着播实时画面（静音、截图、全屏），全屏转横屏；下面是状态、控制按钮（照控制中心）、录像回放、移动侦测、云台、最近记录。
- **回放**：上面系统播放器（进度条、全屏、画中画），下面按天列出录像（小图、时长、认出了什么）。录像来自安卓的移动侦测；监控没有存储卡，由家里电脑的桥接录（有动静的片段 + 全天每 10 分钟一段，存小橘云盘）。监控多一个「全天」24 小时时间轴（点哪儿从哪儿放，自动接下一段）和录像设置（灵敏度、前后几秒、晚上自动开夜视）。
- **事件**：所有指令和回执，按天分组，能按设备筛选。
- **不用再绑定**：一打开（和下拉刷新、设置里「试一下」连上时）就去云盘 `/小橘推送/遥控/` 找在用的被控端，自动放进控制台：文件夹里有 `设备.json`（家里电脑的监控桥接启动时写的）或 `备用通道.json`（安卓被控端 0.31+ 写的）才算。从控制台删掉的不会再自动加回来。
- 一台设备只开一路实时画面（`ios/App/LiveHub.swift`），小图、设备页、全屏共用，进出不断流；App 退到后台全停。
- 对方那头断了（推流端掉线，或者连着但 10 秒没画面）不马上结束：等一会儿、自动重新叫它推流一次，30 秒左右还不行才停；停的时候说清楚是对方那头的问题还是这台手机的连接断了（`ios/Remote/RemoteVideo.swift` 的 `watchdog`）。
- 颜色全用系统语义色（自动深色模式），iOS 26 上控制条是液态玻璃（Liquid Glass），iOS 17–18 用毛玻璃。

- **下载**（没签名，用 SideStore 或自己的证书签名后安装）：https://github.com/langhua98/yunkong/releases/download/yunkong-ios/XiaojuYunkong-latest.ipa
- 第一次打开：点右上角齿轮，填小橘云盘地址（空着 = 家里电脑）、`xa_` 令牌（要有上传权限）、配对口令，点「试一下」看能不能连上。令牌和小橘推送是分开存的，这里要再填一次。
- 改了 `ios/` 推到 main，GitHub Actions（`.github/workflows/ios.yml`）会在 Mac 上自动编，新 ipa 发到 Release「yunkong-ios」。仓库加了 secret `XIAOJU_TOKEN` 的话还会传到小橘云盘「软件包」。
- 要求 iOS 17 以上。

云端和家里电脑的分工、进度：见 [docs/电脑交接.md](docs/电脑交接.md)。

## 目录

| 目录 | 是什么 | 原来在 meta-work 的 |
|---|---|---|
| `ios/App/` | 界面：控制台、设备页、实时画面、回放、事件、设置；设备和事件的存储；演示数据（`-demo`，截图用） | 新写的 |
| `ios/Remote/` | 发指令、实时画面（H.264 硬解 + 声音对齐）、移动侦测、备用通道 | `src/xiaoju-push/App/Remote/`（已经改过，见下面） |
| `ios/Shared/` | `Theme.swift`（系统语义色、震动）、`CloudFiles.swift`（小橘云盘文件客户端，拿回执里的照片、录音、录像） | `src/xiaoju-push/App/Theme.swift`（已经重写）、`Assistant/CloudFiles.swift` |
| `ios/scripts/screens.sh` | 在模拟器里给每一页截图（浅色、深色），Actions 的 screens 任务跑，截图在运行页面的 Artifacts 里 | 新写的 |
| `ios/project.yml` | XcodeGen 工程配置 | 新写的 |
| `scripts/遥控/` | 电脑上发指令的脚本 `遥控.py`，加本地链路测试（假云盘、假被控端、假 ntfy） | `scripts/遥控/` |
| `scripts/upload_package.py` | 把编好的安装包传到小橘云盘「软件包」，建直链 | `scripts/upload_package.py` |
| `web/` | 网页版云控（功能和 App 一样），加给 xiaoju-cloud 的直播通道补丁（见 `web/README.md`） | `web/yunkong/` |

0.2 起 `ios/Remote/` 和 `Theme.swift` 已经和小橘推送**分开了**（旧的云控页面删了，`RemoteControl` 改成记事件、记设备状态），那边再改**不能直接覆盖**过来，要手动合。`RemoteVideo.swift`、`RemoteAV.swift`、`RemoteMonitor.swift`、`RemoteBackup.swift`、`CloudFiles.swift` 改动很小，合起来不难。

## 测试（电脑脚本）

```
python scripts/遥控/test/test_remote.py   # 假云盘 + 假被控端，用真的 遥控.py 发各种指令
python scripts/遥控/test/test_backup.py   # 云盘连不上时走 ntfy 备用通道（加密）
```

Windows 上要先设 `PYTHONUTF8=1`（不然子进程的中文输出按 GBK 解码会出错）。2026-12-15 在 Windows 上这两个测试都通过了。

## 协议

控制端（这里）、被控端、服务端用同一套协议，**改协议要几边一起改**：

- 被控端：[langhua98/xiaoju-remote](https://github.com/langhua98/xiaoju-remote)。iPhone 被控端 Vania 在根目录，安卓被控端法莉娅在 `android/`。
- 服务端：xiaoju-cloud（小橘云盘），用的是「即时信箱」和「直播通道」两个接口。
- meta-work 里小橘推送的云控、网页版云控也在用这一套。

速查：

- **发指令**：`POST /api/agent/v1/relay?box=遥控/<设备名>/收件`，带 `Authorization: Bearer <xa_ 令牌>`，内容例如 `{"id":"…","pair":"0","do":"photo","lens":"back"}`。
  - `pair` 是配对口令，空着就是 `"0"`。
  - `do` 可以是：`info`、`photo`（`lens`）、`audio`（`seconds`）、`location`、`torch`（`on`）、`vibrate`（`ms`）、`ring`（`seconds`）、`shell`、`gimbal`、`update`（`check`）、`log`、`bench`、`video`、`video_set`、`cancel`。
  - 服务端还没有即时信箱时，App 改成往云盘写文件 `/小橘推送/遥控/<设备名>/收件/<id>.json`。
- **等回执**：`GET /api/agent/v1/relay?box=遥控/<设备名>/回执/<id>&wait=秒数`（长轮询），返回 `{"messages":[{"body":{…回执…}}]}`。回执里有 `id`、`text`，有照片或录音的还有 `files`（云盘上的文件路径）；还没做完时先回一条带 `pending` 的。
- **实时画面**：先连上观看端，再发 `{"do":"video","codec":"h264","transport":"ws","room":"遥控/<设备名>/视频/<16 位十六进制>","audio":true,…}`。
  - 被控端连 `wss://<云盘>/api/agent/v1/stream?role=pub&room=<房间>` 推流（令牌要有上传权限）。观看端用 `role=sub&ack=1&window=8`，每收到一帧回一条 `"ok"`。
  - 服务端会告诉推流端 `{"subs":N}`（有几个人在看），告诉观看端 `{"pub":true|false}`；发给观看端的第一条还带 `"h264":true`。
  - 二进制帧格式：
    - `[4][角度/90][8 字节大端毫秒时间][标志，第 0 位 = 关键帧][Annex-B]`：H.264，关键帧前面要带上 SPS/PPS；
    - `[2][2 = 8 kHz / 1 = 16 kHz][时间 8 字节][μ-law]`：声音；
    - `[3][角度][时间 8 字节][JPEG]`、`[1][角度][JPEG]`：JPEG 兼容模式。
  - 有声音时，观看端按声音的时间戳对表，画面按时间戳播放（见 `ios/Remote/RemoteAV.swift`）。
- **备用通道**：云盘连不上时走 ntfy.sh，指令和回执都加密。密钥要在云盘正常时取一次（见 `ios/Remote/RemoteBackup.swift`、`scripts/遥控/遥控.py`）。
