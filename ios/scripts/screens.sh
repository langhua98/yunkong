#!/bin/bash
# 用 iPhone 模拟器给每一页截图（浅色、深色各一套），GitHub Actions 里跑（.github/workflows/ios.yml 的 screens）。
# 用法：bash scripts/screens.sh <模拟器版 Yunkong.app> <截图放哪>
# App 用 -demo 启动：假设备、假记录，不连云盘；-screen 决定一打开停在哪一页。
set -euo pipefail
app="$1"
out="$2"
bundle=com.langhua98.xiaoju.yunkong
mkdir -p "$out"

# 挑最新系统里的 iPhone（优先不带 Max 的 Pro）
read -r udid name < <(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
d = json.load(sys.stdin)["devices"]
def ver(rt):
    m = re.search(r"iOS-(\d+)-(\d+)", rt)
    return (int(m.group(1)), int(m.group(2))) if m else (0, 0)
c = [(ver(rt), ("Pro" in x["name"] and "Max" not in x["name"]), x) for rt, xs in d.items() if "iOS" in rt for x in xs
     if x["name"].startswith("iPhone")]
c.sort(key=lambda t: (t[0], t[1]))
x = c[-1][2]
print(x["udid"], x["name"])
')
echo "模拟器：${name}（${udid}）"

xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b
xcrun simctl status_bar "$udid" override --time "9:41" --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100 || true
xcrun simctl install "$udid" "$app"

for mode in light dark; do
  xcrun simctl ui "$udid" appearance "$mode"
  for s in console device live playback timeline recset events settings add; do
    xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
    xcrun simctl launch "$udid" "$bundle" -demo -screen "$s" -AppleLanguages "(zh-Hans)" -AppleLocale zh_CN >/dev/null
    # 慢的 Mac（Intel）上 App 好几秒才画出来：一直截，直到不是纯色的启动画面（纯色截图只有七八十 KB），
    # 再多等几秒，让弹出的全屏画面、跳转动画都走完，最后截一张
    sleep 5
    shown=no
    for i in $(seq 1 20); do
      xcrun simctl io "$udid" screenshot "$out/$mode-$s.png" >/dev/null 2>&1 || true
      size=$(stat -f%z "$out/$mode-$s.png" 2>/dev/null || echo 0)
      if [ "$size" -gt 120000 ]; then shown=yes; break; fi
      sleep 2
    done
    sleep 5
    xcrun simctl io "$udid" screenshot "$out/$mode-$s.png" >/dev/null 2>&1
    echo "截好 ${mode}-${s}（画出来了：${shown}）"
  done
done
ls -la "$out"
