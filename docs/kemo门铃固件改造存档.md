# Kemo / EKEN 门铃固件改造 · 存档

> 对象：用户自己的 Kemo/EKEN/Aiwit WiFi 门铃「前门」（`com.eken.aiwit`），自有设备、自有局域网。
> 目标：画面/声音/云台/事件/录像**全本地、不经厂家云**，并取得**可改写固件、安全可回滚、不变砖**的能力。
> 本文**全程脱敏**：root 口令、door_agent 口令、WiFi 密码、设备 UDID/MAC、厂家云地址与凭据、家庭 VPN 细节、OSS 临时令牌、固件 dump（含 WiFi 明文密码）等**一律不入库**，统一放本地文件：
> **`%USERPROFILE%\Documents\C_CPP_Projects\iWFCam_配网\doorbell_local\门铃_敏感信息_本地勿公开.md`**
> 下文凡涉及敏感值处，均写「见本地敏感文件」。

最后更新：2026-12-21。

---

## 1. 设备与系统

| 项 | 值 |
|---|---|
| 型号 | EKEN / Kemo / Aiwit WiFi 门铃（`com.eken.aiwit`），固件 2.1.8 |
| SoC | Allwinner **V831 / V837S**（`sun8iw19p1`；源码路径 `tina_831_ipc`，厂商 eken `ci_client`） |
| 系统 | Tina Linux（OpenWrt 系）/ 内核 4.9 / musl libc / armv7l |
| 算力 | 单核 Cortex-A7；**片上 NPU（NNA）**；H.264/H.265 硬编（`/dev/cedar_dev`）；ISP |
| 内存/存储 | RAM ~60MB；**SPI NOR 8MB、已切满、无空闲分区**；无 SD |
| WiFi | Realtek RTL8189FS（SDIO，驱动 `8189fs.ko`） |
| 供电 | 插电，平时休眠（PIR/按铃/本地叫醒才醒，事件驱动） |
| 主程序 | `/usr/bin/ciapp`（厂家大一统二进制 1.35MB，ISP/编码/RTP/云/指令全包；仅依赖 libstdc++/libgcc/musl） |

### 分区表（`/proc/mtd`）

| mtd | 名称 | 大小 | 说明 |
|---|---|---|---|
| mtd0 | uboot | 768K | 引导 |
| mtd1 | misc | 64K | **A/B 槽选择器**（前 8 字节） |
| mtd2 | bootinfo | 128K | dtb1，`root=mtdblock5` |
| mtd3 | bootinfo2 | 128K | dtb2，`root=mtdblock6` |
| mtd4 | boot | 1.81M | **Android boot image**（内核+ramdisk，双槽共用） |
| mtd5 | rootfs | 1.81M | **A/B 槽之一**（squashfs4.0 / xz / 256K 块） |
| mtd6 | rootfs2 | 1.81M | **A/B 槽之二**（同上） |
| mtd7 | system | 896K | squashfs4.0 / 128K 块（内核模块+WiFi校准+语音amr） |
| mtd8 | user | 64K | 配置 |
| mtd9 | user2 | 64K | 配置（**含 WiFi 明文密码 → 敏感**） |
| mtd10 | rootfs_data | 512K | **JFFS2 可写 overlay**（两槽共用，钩子放这） |
| mtd11 | UDISK | 0 | 空 |

---

## 2. 已达成的能力（总览）

- **完全本地**：实时看、PIR 推送、录像（动静片段+全天开关）、双向对讲、本地叫醒——**全不走厂家云**（靠 overlay 里的 `LD_PRELOAD` 钩子改连 + PC 桥接）。
- **root 全掌控**：telnet(23) root 登录（口令见本地敏感文件）。
- **固件已完整 dump**：8MB 全分区逐块 dump + MD5 校验（dump 文件与 MD5 见本地敏感文件 / 本地 dump 目录）。
- **A/B 双槽启动机制已逆向 + 实测**（见 §3）。
- **OTA 包格式已逆向**（见 §4）。
- **固件镜像构建工具链已搭好并实测**（见 §5）。
- **安全升级/回滚系统已端到端实测**（见 §6、§8）：改固件只写空闲槽、写前校验、翻槽后看门狗盯着、坏了自动回滚，**不变砖**。

---

## 3. A/B 双槽启动机制（已逆向 + 实测）

- **选择器 = `/dev/mtdblock1`(misc) 前 8 字节** = `{u32 magic 0xAABBCCDD, u32 槽号}`（flash 里字节序 `dd cc bb aa <槽号> 00 00 00`）。
- **槽映射（静态逆向 + 重启实测双确认）**：
  - 槽号 **0 → rootfs2 = mtd6**（`root=/dev/mtdblock6`）
  - 槽号 **1 → rootfs = mtd5**（`root=/dev/mtdblock5`）
- ciapp 内相关函数：`set_slot @0x19674`（往 misc 写 8 字节 `{magic, 槽号}`，内部 write=0x194d4）；`get_slot @0x196b0`（读 8 字节、校验 magic、返回槽号）。OTA 激活逻辑：写完 rootfs2 后 `set_slot(0)`、写完 rootfs 后 `set_slot(1)`。
- **翻槽 = 改 misc 第 4 字节那个 u32（0↔1）**，可逆、不碰 uboot/内核/当前槽。
- 设备写 flash 只有 `dd`（无 flash_erase/mtd/nandwrite），用**块设备整扇区读改写**：读扇区0→改第4字节→写回→`sync`（mtdblock 自带擦除+RMW，只动槽号、其余保留）。

---

## 4. OTA 包格式（已逆向）

- 从偏移 0 起的 **TLV 记录**：每条 = `u32 tag` + `u32 size` + `u32 crc32(payload)` + `payload`。
- **CRC = 标准 zlib CRC-32**（多项式 0xedb88320，table@0xeb3d8）。
- tag 表：`0x20201111`=uboot、`0x20201234`=boot、`0x20203333`=system、`0x20201121`=rootfs（写进空闲槽）、`0x20205678`=bootinfo。
- OTA 暂存文件：`/tmp/fw_ota.bin`。
- 可据此做**自建 OTA 服务器**（自己推更新、双槽安全升级）。

---

## 5. 固件镜像构建工具链（已搭好 + 实测）

- Windows 装了 **WSL2 + Ubuntu 26.04**（`wsl -d Ubuntu -u root`），内含 **squashfs-tools 4.7.5**（mksquashfs / unsquashfs）+ xz-utils。
- **厂家 squashfs 的 xz 压缩器选项是魔改的 12 字节**（dict=256K + 多 4 字节 BCJ/自定义），新版 unsquashfs 读超级块会报 `error reading stored compressor options`，但**照样能完整解包**。
- **重打包命令**（不用 BCJ、不用厂家选项，标准 xz 即可，设备内核认）：
  ```bash
  mksquashfs <解包的树> out.bin -comp xz -b 262144 -noappend
  ```
- **实测**：重打镜像写进空闲槽 mtd5 后，**设备内核 `mount -t squashfs /dev/mtdblock5` 成功**，并能 `switch` 翻过去真启起来（见 §10）。
- **中文路径在 WSL 有坑** → 用纯英文工作目录 **`C:\fwwork`**（`orig.bin`=mtd6、`orig5.bin`=mtd5、`repack.bin`=重打包产物）。
- 标准流程：
  ```
  unsquashfs 原镜像 → 改文件树 → mksquashfs 重打包
    → flash_slot.py write 写空闲槽 → da_client EXEC 在设备上 mount 测（不重启）
    → slot_ctl.py switch 翻槽启动测 → 不行自动回滚
  ```

---

## 6. 升级 / 回滚系统（不变砖）

**不变砖三原则**（已实测）：
1. 改固件**只写空闲槽的 rootfs**（mtd5/mtd6 里当前没在跑的那个）；**绝不碰** uboot / boot(内核) / bootinfo / 当前运行槽 / misc 之外的分区 / `ciconfig.ini`。
2. 写前校验（镜像须 `hsqs` 开头、≤1900544、PUT 带 crc32、写后回读 md5 比对）。
3. 翻槽后 PC 盯着：超时没回、没落到目标槽、或健康检查不过 → **自动把 misc 写回「已知好槽」并重启回去**（好槽是出厂可启的，必回得来）。

---

## 7. 快速端口 door_agent（设备端二进制通道）

设备上没有 base64/xxd/od/nc/wget/scp，telnet 文本通道搬大二进制不现实 → 自编了一个独立小程序：

- **`door_agent`**：门铃本机监听 **TCP 8890**，口令认证（口令文件在设备 `/overlay/agent_token`，PC 侧副本见本地敏感文件；**值不入库**）。跟 ciapp 完全分开、降优先级跑，挂了开机脚本 10 秒重拉；`/overlay/NO_AGENT` 可关。
- 由 ciapp wrapper 开机 15 秒后起守护循环。
- 协议 **DA1**（一问一答）：`PING` / `STAT` / `EXEC "<秒> <命令>"` / `GET 路径` / `PUT "<八进制权限> <路径>"+数据`（≤8MB，回 crc32）/ `LIST 路径`。
- 拒绝读写 `ciconfig.ini`（写坏变砖、含 WiFi 密码）。
- 注意：门铃 busybox `ps` 不认 `w`、无 `netstat`、无 `command` 内建。

---

## 8. 工具清单（所有工具的位置与用途）

> PC 侧脚本默认目录（除非注明）：
> **`%USERPROFILE%\Documents\C_CPP_Projects\iWFCam_配网\doorbell_local\`**（下表记作 `<DL>\`）
> 含口令的脚本在库里只写路径、不贴源码；真实口令见本地敏感文件。

### PC 侧（本次固件/双槽/OTA 相关）

| 工具 | 本地路径 | 用途 / 用法 |
|---|---|---|
| door_exec.py | `<DL>\door_exec.py` | telnet 在门铃上跑一条命令。**含 root 口令（脱敏版见本地敏感文件说明）**。`python door_exec.py "<cmd>" <host> [settle]` |
| push_file.py | `<DL>\push_file.py` | telnet 慢速传文件（八进制 printf，小文件用）。**含 root 口令**。`python push_file.py <本地> [<设备路径>] [host]` |
| dump_fw.py | `<DL>\dump_fw.py` | 逐分区 dump 8MB NOR（dd→md5→hexdump 回传→校验） |
| **slot_ctl.py** | `<DL>\slot_ctl.py` | **A/B 翻槽/回滚/看门狗**。`status`(只读) / `switch\|rollback\|set 0\|1 --go`；写前校验+回读校验+重启后盯着+不健康自动回滚。不带 `--go` 只演练。`--health "<设备命令>"` 可加自定义健康检查 |
| **da_client.py** | `<DL>\da_client.py` | **door_agent(8890) 客户端**：`ping/stat/exec/get/put/list`。口令读本目录 `.agent_token`（**不入库**） |
| **flash_slot.py** | `<DL>\flash_slot.py` | **写空闲槽**（经 da_client 快速端口）。`plan`(PUT+md5不写flash) / `write`(真写+回读md5) / `verify`。硬红线：只写空闲 rootfs 槽、拒写当前槽/boot/uboot/misc；镜像须 hsqs 开头、≤1900544 |
| fetch_token.py | `<DL>\fetch_token.py` | 从门铃 `/overlay/agent_token` 取口令到本地 `.agent_token`（不打印值、不入库） |

### 设备端 / 钩子 / 桥接（既有本地化方案）

| 工具 | 本地路径 | 用途 |
|---|---|---|
| door_agent.c / door_agent | `<DL>\door_agent.c` / `<DL>\door_agent`(ARM ELF) | 设备端快速端口（§7）；静态编译，部署在设备 `/overlay/door_agent` |
| rtp_hook.c / rtp_hook*.so | `<DL>\rtp_hook.c` 等 | `LD_PRELOAD` 媒体转发 + 指令改连钩子（装在 `/overlay`） |
| ciapp wrapper | 设备 `/usr/bin/ciapp`（源模板 `<DL>\ciapp_wrap.prod` 等） | 开机带 dead-man 回退启动 ciapp + 起 door_agent |
| wdfeed.c / door_wol.c | `<DL>\wdfeed.c` / `<DL>\door_wol.c` | 看门狗喂狗 / 本地叫醒辅助 |
| menling_bridge.py | 上层 `iWFCam_配网\menling_bridge.py` | 门铃桥接（qiao_keeper 看门狗拉起的计划任务「门铃桥接」） |
| xiaoju_bridge.py | 上层 `iWFCam_配网\xiaoju_bridge.py` | 监控桥接（计划任务「监控桥接」） |
| local_cmd_server.py / mitm_cmd.py / lan_recv.py / capture_server.py | `<DL>\` | 本地指令服务器 / 抓包转发 / LAN 收流 / 抓图 |

### 工具链 / 数据

| 项 | 位置 |
|---|---|
| squashfs-tools 4.7.5 | WSL Ubuntu（`wsl -d Ubuntu -u root`） |
| squashfs 工作目录 | `C:\fwwork\`（orig.bin / orig5.bin / repack.bin）；WSL 内 `/root/ex6`(解包树)、`/root/repack.bin` |
| 固件 dump（**含敏感**） | `%USERPROFILE%\Documents\C_CPP_Projects\iWFCam_配网\doorbell_firmware_dump\`（11 分区 .bin + full_flash.bin + 解包树）。**不入库**；MD5 清单见本地敏感文件 |

---

## 9. 实测记录（时间线）

- **2026-12-xx**：确认门铃可达、全本地；telnet root；dump 全 8MB 固件并 MD5 校验；解包 rootfs，确认 WiFi 变体（有 motor.ko、无 adbd）。
- **2026-12-21 槽映射可逆实验**：misc 槽号改 1→重启→`root=/dev/mtdblock5`（跑 mtd5）→写回 0→重启→`root=/dev/mtdblock6`，本地叫醒/开流恢复正常。映射钉死：槽0=mtd6、槽1=mtd5。
- **2026-12-21 写槽/翻槽/回滚全链实测**：
  1. 把当前固件(mtd06)写进空闲槽 mtd5（dd + 回读 md5 一致）；
  2. `switch` 翻到 mtd5 → 健康(root=mtd5) → 保留；`rollback` 回 mtd6 → 健康 → 直播恢复；
  3. 工具链装好后，用 **mksquashfs 重打的镜像**写 mtd5 → 设备内核 `mount` 成功 → `switch` 翻过去**真启起来、健康、被保留**（自打包镜像能当系统跑）；
  4. **坏镜像自动回滚**：`switch --health "exit 1"` 强制判坏 → 看门狗自动写回好槽恢复（不变砖闭环）；
  5. 收尾 `rollback` 回 mtd6 原厂基线，画面正常。
- 当前状态：跑 **mtd6（原厂那份）**；空闲槽 **mtd5 留着一份验证过能启的「自打包镜像」**。

---

## 10. 功能 / 服务路线图

### 「保证现有功能不坏」的并存三分类
- **A 类 · 旁路消费型（最安全，不碰 ciapp）**：新加独立小程序，**吃 ciapp 已吐出的 H264 流 / 事件**或只读共享传感器（像 door_agent 那样独立、降优先级）。现有功能不受影响、改崩只崩自己。摄像头被 ciapp 独占 → 不抢，接它已在发的流。
- **B 类 · 增强型（动 ciapp 配置/行为）**：如叠字幕、改唤醒策略；靠 A/B 双槽先在空闲槽试。
- **C 类 · 替换型（自写 agent 换掉 ciapp）**：最强掌控、最高风险，只在双槽+回滚下做。

### 候选清单（★=可做成 A 类安全并存）
- 🎥 ★ 固件内置 **RTSP/ONVIF**（吃现有 H264 流、一路变多路）→ 甩掉 PC/云，变标准开放摄像头；★ go2rtc 式全协议；★ 多目的地录像（NAS+云盘）。
- 🧠 ★ 端侧 AI（用 NPU 跑自训模型）：人脸识别（熟人不扰/陌生人报警）、包裹检测、访客时间线、智能免打扰；车牌/车辆识别。（需逆向 NNA 模型格式，硬件+运行时现成。）
- 🔊 ★ 声音事件检测（狗叫/玻璃碎/烟感/婴儿哭）；自定义门铃声/语音问候；夜间威慑播报+红外灯。
- 🏠 ★ 门铃当传感中枢（PIR/环境光/温度/网络质量）推 Home Assistant；来人联动开灯。
- 🌍 ★ 内置 WireGuard/Tailscale 或接自家 VPN → 外网不经厂家云随时看；★ 断网本地可用 + mDNS 自动发现；跟自家 云控 App/相机生态统一管理。
- ⚡ ★ 只认人才醒（NPU 当闸门）省电省流；自适应码率/分辨率；夜间高灵敏/安静时段。
- 🛡️ ★ 断云焊进固件本体（恢复出厂也断云）；WiFi 密码加密；出站防火墙；★ 自愈守护（盯 ciapp+桥接自动拉起）；自建 OTA。
- 🎨 ★ 门口延时摄影；视频叠时间/温度/天气 OSD（ciapp 有 SetOSD）；访客二维码/一次性门禁码。

**建议起步**：① 固件内置 RTSP/ONVIF（纯 A 类、零风险，变独立开放摄像头）；稳一手可先做 ② 断云焊进固件本体（小而稳，顺便练流水线）。

---

## 11. 安全红线（必须守）

- 看门狗 **nowayout**：ciapp 被 kill 约 15 秒硬复位 → 换 ciapp 只能干净 `reboot`，**绝不 kill**。
- **绝不碰 `/etc/ciconfig.ini`**（改坏变砖、含 WiFi 密码）。door_agent 已硬拒绝读写它。
- 改固件**只写空闲槽**，不碰 uboot/内核/boot/当前槽。
- **两个会话绝不同时碰门铃或桥接**；桥接由 `qiao_keeper.py` 看门狗拉起，别手动开第二个「门铃桥接」。
- 密钥类（root 口令 / door_agent token / WiFi 密码 / UDID / MAC / 厂家云凭据 / OSS 令牌 / VPN 细节 / 邮箱）**不入任何公开库**，统一放本地敏感文件。
- 不在用户电脑上做真的关机/删除/卸载测试。
