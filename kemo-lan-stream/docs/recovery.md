# 恢复与 Watchdog 安全（最重要的一章）

设备能否安全地被替换核心进程，**完全取决于对 /dev/watchdog 的理解**。在证明安全交接
之前，宁可停在预检查，也不要自动替换。`deploy.sh tee` 默认就是拒绝执行的。

## 为什么危险

- ciapp 打开了 `/dev/watchdog` 并定期"喂狗"。超时时间未知。
- 一旦 kill ciapp，它的 watchdog fd 关闭。此时有两种可能：
  1. 驱动按"优雅关闭"处理（关闭前写了 `V` 魔术字，或驱动默认停表）→ 不会复位；
  2. 驱动设了 `CONFIG_WATCHDOG_NOWAYOUT` / 硬件狗一旦启动不可停 → 到点**硬复位**。
- 新进程即使马上重启，也可能来不及重新打开设备并喂狗；而且很多 watchdog 设备**不能
  被两个进程同时打开**，接管存在竞态。
- 所以：**不能仅凭"kill 了、马上又起来了、PID 还在"就认为安全。**

## 阶段四：Watchdog 验证（替换前必须完成）

目标是把上面的"未知"变成"已知"。建议在**能随时物理断电**的情况下逐项确认：

1. **超时时间**
   - 查内核/驱动：`dmesg | grep -i watchdog`、`cat /sys/class/watchdog/watchdog*/timeout`
     （若有 sysfs 节点）、设备树/板级配置。
   - 若 ciapp 的喂狗周期可观测，超时通常是其数倍。
2. **NOWAYOUT / 关闭语义**
   - 查 `cat /sys/class/watchdog/watchdog*/nowayout`（1 = 不可停）。
   - 若为 0 且支持 `V` 魔术字优雅关闭，则"干净关闭 fd"可能安全。
3. **单开 / 多开**
   - 确认 `/dev/watchdog` 能否被第二个进程打开（决定能否用辅助喂狗程序过渡）。
4. **进程退出后的实际行为**
   - 在可断电前提下，做一次**可控**观察：记录 kill ciapp 后设备是否在某固定秒数复位。
     这一步本身就有复位风险，务必备好断电恢复，且不要在远程无人值守时做。
5. **接管方案**
   - 若确认安全：直接 kill→带 LD_PRELOAD 重启（deploy.sh tee 做的就是这个）。
   - 若 NOWAYOUT 且超时很短：考虑 `exec` 替换（见下）或放弃替换、改用其它注入时机。

> 完成并记录结论后，才用 `HOOK_WD_VERIFIED=1 sh deploy.sh tee`。
> `HOOK_WD_VERIFIED=1` 是你对"我已验证"的明确签字，不是绕过开关。

### 降低风险的替代注入点（可选研究）

- **开机即注入**：若能在 ciapp **首次启动前**就让它带上 `LD_PRELOAD`（例如在 rcS 启动
  ciapp 的那条命令前 `export LD_PRELOAD=...`），就**不需要 kill 正在喂狗的进程**，从根本上
  避开交接竞态。代价是要改启动方式（规格书默认不改 rcS/只读 rootfs），需你权衡；可用
  overlay 或启动early-hook 实现，务必同样备好回滚。
- **`exec` 原地替换**：用一个小包装先接管 watchdog 再 `exec` ciapp，避免 fd 出现空窗。
  实现复杂、仍需验证单开语义，列为进阶项。

## 回滚

```sh
sh restore.sh          # 温和：停注入版 ciapp → 用原始 argv/env 重启干净 ciapp → 自检
sh restore.sh reboot   # 彻底、最可靠：重启，rcS 按出厂方式拉起 ciapp
```

兜底（永远有效，因为从不写持久化存储）：**物理断电再上电 = 原始固件行为**。

### 回滚后自检清单

- `ciapp` 在跑且 **未** 加载 `rtp_hook.so`（`grep rtp_hook /proc/<pid>/maps` 为空）。
- `/dev/watchdog` 有进程持有。
- 设备原有云端预览恢复正常。
- `/tmp` 下临时文件已清理（restore.sh 会删 `/tmp/rtp_hook.so`）。

## 绝对不要

- 不要在无法物理接触设备时做阶段四或首次 tee。
- 不要默认关闭 Watchdog。
- 不要在未验证时 kill ciapp。
- 不要给 deploy/restore 加"无限重启"循环——失败就停下来让人判断，而不是反复复位。
