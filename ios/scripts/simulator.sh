#!/bin/bash
# 挑一台模拟器：最新系统里的 iPhone（优先不带 Max 的 Pro），打开它，输出 SIM=<编号>。GitHub Actions 里用。
set -euo pipefail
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
echo "模拟器：${name}（${udid}）" >&2
xcrun simctl boot "$udid" >&2 || true
echo "SIM=$udid"
