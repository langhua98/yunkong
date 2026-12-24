#!/bin/bash
# 给每一页截图，GitHub Actions 里跑（.github/workflows/ios.yml 的 screens）。
# 用法：bash scripts/screens.sh <模拟器编号> <模拟器版 Yunkong.app> <截图放哪>
# App 用 -demo 启动：假设备、假录像，不连云盘；-screen 决定一打开停在哪一页，-night 是晚上。
set -euo pipefail
sim="$1"
app="$2"
out="$3"
bundle=com.langhua98.xiaoju.yunkong
mkdir -p "$out"

ready() {   # 编号 时间
  xcrun simctl bootstatus "$1" -b >/dev/null
  xcrun simctl status_bar "$1" override --time "$2" --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100 || true
}

shot() {   # 编号 文件名 页 [-night]
  local id="$1" file="$out/$2.png" last=0 size i
  xcrun simctl terminate "$id" "$bundle" 2>/dev/null || true
  xcrun simctl launch "$id" "$bundle" -demo -screen "$3" ${4:+"$4"} -AppleLanguages "(zh-Hans)" -AppleLocale zh_CN >/dev/null
  sleep 3
  # 一直截，直到画出来了（纯色的启动画面只有几十 KB），而且连着两张一样大：跳转、弹出的动画都走完了
  for i in $(seq 1 30); do
    xcrun simctl io "$id" screenshot "$file" >/dev/null 2>&1 || true
    size=$(stat -f%z "$file" 2>/dev/null || echo 0)
    if [ "$size" -gt 120000 ] && [ $((size > last ? size - last : last - size)) -lt $((size / 200)) ]; then break; fi
    last=$size
    sleep 1
  done
  echo "截好 $2（第 $i 张）"
}

xcrun simctl install "$sim" "$app"
ready "$sim" "15:26"
xcrun simctl ui "$sim" appearance light
for s in home home4 only device past pad live tall liveset phone om set zones recset rec monitor feed events detail settings add; do shot "$sim" "light-$s" "$s"; done
ready "$sim" "21:40"
xcrun simctl ui "$sim" appearance dark
for s in home device past pad live tall set feed settings; do shot "$sim" "dark-$s" "$s" -night; done

# 小屏幕（iPhone SE）、最大的字：几页容易挤的
xcrun simctl shutdown "$sim" || true
runtime=$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
r = [x for x in json.load(sys.stdin)["runtimes"] if x["isAvailable"] and "iOS" in x["name"] and any("SE-3rd" in t["identifier"] for t in x.get("supportedDeviceTypes", []))]
r.sort(key=lambda x: [int(n) for n in x["version"].split(".")])
print(r[-1]["identifier"] if r else "")')
if [ -n "$runtime" ]; then
  small=$(xcrun simctl create small com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation "$runtime")
  xcrun simctl boot "$small"
  ready "$small" "15:26"
  xcrun simctl install "$small" "$app"
  # 新模拟器上第一次打开特别慢，会截到手机桌面：先空跑一次
  xcrun simctl launch "$small" "$bundle" -demo >/dev/null; sleep 25
  for s in home device pad live set; do shot "$small" "small-$s" "$s"; done
  xcrun simctl ui "$small" content_size accessibility-large || true
  for s in home device set; do shot "$small" "bigtext-$s" "$s"; done
fi
ls -la "$out"
