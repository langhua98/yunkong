#!/bin/sh
# restore.sh — 一键恢复原始 ciapp 启动方式。POSIX sh / BusyBox ash 兼容。
# =============================================================================
# 必须在部署"之前"就准备好这个脚本（需求 5.4）。
#
# 恢复策略分两层，从温和到彻底：
#   1) 温和：停掉带 LD_PRELOAD 的测试 ciapp，用 deploy.sh 保存的原始 argv/env/cwd
#      干净重启一个不带注入的 ciapp。
#   2) 彻底（推荐，也是最可靠的"恢复原始启动方式"）：reboot，让 /etc/init.d/rcS
#      按出厂方式重新拉起 ciapp。因为我们从没改过 rootfs/rcS，重启即回到原状。
#
# 用法：
#   ./restore.sh            # 温和恢复，并自检
#   ./restore.sh reboot     # 直接重启（最可靠）
#
# 如果温和恢复后设备仍异常（watchdog 无人喂、通信不通）：立刻 `reboot`，
# 再不行就物理断电再上电——由于没有任何持久化改动，上电后就是原始固件行为。
# =============================================================================

set -u
STATE=/tmp/kemo-deploy
SO_DST=/tmp/rtp_hook.so
WATCHDOG=/dev/watchdog

say() { printf '%s\n' "$*"; }
err() { printf 'ERROR: %s\n' "$*" >&2; }
hr()  { printf -- '----------------------------------------\n'; }

find_ciapp() {
    for d in /proc/[0-9]*; do
        [ -r "$d/comm" ] || continue
        [ "$(cat "$d/comm" 2>/dev/null)" = "ciapp" ] && { printf '%s\n' "${d#/proc/}"; return 0; }
    done
    return 1
}
watchdog_holder() {
    for d in /proc/[0-9]*; do
        [ -d "$d/fd" ] || continue
        for l in "$d/fd"/*; do
            [ -e "$l" ] || continue
            [ "$(readlink "$l" 2>/dev/null)" = "$WATCHDOG" ] && { printf '%s\n' "${d#/proc/}"; return 0; }
        done 2>/dev/null
    done
    return 1
}

if [ "${1:-}" = "reboot" ]; then
    say "按出厂方式恢复：reboot（rcS 会重新拉起原始 ciapp）"
    sync; reboot
    exit 0
fi

hr; say "温和恢复：停测试版 ciapp，重启原始 ciapp"; hr

# 1) 停掉带 LD_PRELOAD 的实例
NEWPID=""
[ -r "$STATE/new_pid" ] && NEWPID=$(cat "$STATE/new_pid" 2>/dev/null)
CUR=$(find_ciapp || true)
KILL_TARGET=${NEWPID:-$CUR}
if [ -n "$KILL_TARGET" ] && [ -d "/proc/$KILL_TARGET" ]; then
    # 确认它确实加载了注入库，才动手；否则可能是出厂 ciapp，不碰
    if grep -q rtp_hook.so /proc/$KILL_TARGET/maps 2>/dev/null; then
        say "停掉注入版 ciapp PID=$KILL_TARGET"
        kill "$KILL_TARGET" 2>/dev/null
        i=0; while [ $i -lt 30 ] && [ -d "/proc/$KILL_TARGET" ]; do usleep 100000 2>/dev/null || sleep 1; i=$((i+1)); done
    else
        say "PID=$KILL_TARGET 未加载 rtp_hook.so，像是原始 ciapp，不动它。"
    fi
else
    say "没有在跑的注入版 ciapp。"
fi

# 2) 若现在没有 ciapp 在跑，用保存的原始参数拉起一个干净的
if ! find_ciapp >/dev/null; then
    if [ -r "$STATE/argv" ]; then
        CWD=$(cat "$STATE/cwd" 2>/dev/null); [ -d "$CWD" ] || CWD=/
        set --
        while IFS= read -r a; do set -- "$@" "$a"; done < "$STATE/argv"
        [ "$#" -ge 1 ] || set -- /usr/bin/ciapp
        say "重启原始 ciapp（不带 LD_PRELOAD）：$*"
        cd "$CWD" 2>/dev/null || cd /
        # 明确不带 LD_PRELOAD
        env -u LD_PRELOAD "$@" &
        sleep 2
    else
        err "没有保存的原始参数，直接起 /usr/bin/ciapp"
        env -u LD_PRELOAD /usr/bin/ciapp & sleep 2
    fi
else
    say "已有 ciapp 在跑。"
fi

# 3) 自检
hr; say "自检"; hr
if PID=$(find_ciapp); then
    say "  ciapp 运行中 PID=$PID"
    grep -q rtp_hook.so /proc/$PID/maps 2>/dev/null && err "  仍加载着 rtp_hook.so（恢复不彻底，建议 reboot）" \
        || say "  未加载注入库 ✓"
else
    err "  ciapp 没起来！立刻执行： $0 reboot"
fi
if WH=$(watchdog_holder); then say "  /dev/watchdog 由 PID=$WH 持有 ✓"; else err "  无人持有 watchdog —— 建议立刻 reboot"; fi

rm -f "$SO_DST" 2>/dev/null
say ""
say "如仍异常：执行 '$0 reboot'；再不行物理断电再上电（无持久化改动，上电即原始固件）。"
