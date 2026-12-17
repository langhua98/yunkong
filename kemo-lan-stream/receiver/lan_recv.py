#!/usr/bin/env python3
"""lan_recv.py — 局域网门铃视频接收主程序。

流程： UDP 接收 → (可选) 会话解密 → RTP 解析 → H.264/H.265 拆包 → Annex-B → ffplay/文件
会话建立 / 保活 / 结束交给 kemo_adapter（复用 kemo_pull.py）。

常用：
  # 先不接设备、用 tests 的合成流验证管线（另一个终端 python tools 发包）：
  LAN_DECRYPT=none python3 lan_recv.py --port 9000 --codec h264 --output file

  # 接真机（需要 kemo_pull.py）：
  python3 lan_recv.py --port 9000 --device 192.168.1.180 \
      --kemo-pull ~/iWFCam_配网/kemo_pull.py --output play
"""
from __future__ import annotations

import argparse
import signal
import sys
import threading
import time

import config as config_mod
from kemo_adapter import KemoSession, KemoUnavailable, make_decryptor
from video_decoder import (H264Depacketizer, H265Depacketizer, Sink, annexb,
                           guess_codec, parse_rtp)
from video_receiver import SeqTracker, UdpReceiver


def build_config() -> config_mod.Config:
    p = argparse.ArgumentParser(description="局域网门铃视频接收")
    p.add_argument("--listen", default=None, help="监听 IP（默认 0.0.0.0）")
    p.add_argument("--port", type=int, default=None, help="监听端口（默认 9000）")
    p.add_argument("--device", default=None, help="门铃 IP（会话用）")
    p.add_argument("--codec", choices=["auto", "h264", "h265"], default=None)
    p.add_argument("--decrypt", choices=["none", "kemo"], default=None)
    p.add_argument("--decrypt-scope", choices=["payload", "packet"], default=None)
    p.add_argument("--output", choices=["play", "file", "both"], default=None)
    p.add_argument("--out-path", default=None)
    p.add_argument("--kemo-pull", default=None, help="kemo_pull.py 路径")
    p.add_argument("--duration", type=int, default=None, help="秒；0=一直跑")
    a = p.parse_args()

    cfg = config_mod.Config()
    if a.listen is not None: cfg.listen_ip = a.listen
    if a.port is not None: cfg.listen_port = a.port
    if a.device is not None: cfg.doorbell_ip = a.device
    if a.codec is not None: cfg.codec = a.codec
    if a.decrypt is not None: cfg.decrypt = a.decrypt
    if a.decrypt_scope is not None: cfg.decrypt_scope = a.decrypt_scope
    if a.output is not None: cfg.output = a.output
    if a.out_path is not None: cfg.out_path = a.out_path
    if a.kemo_pull is not None: cfg.kemo_pull_path = a.kemo_pull
    if a.duration is not None: cfg.duration = a.duration
    return cfg


class Keepalive(threading.Thread):
    def __init__(self, session: KemoSession, interval: int):
        super().__init__(name="keepalive", daemon=True)
        self.session = session
        self.interval = max(1, interval)
        self._stop = threading.Event()

    def run(self):
        while not self._stop.wait(self.interval):
            self.session.ping()

    def stop(self):
        self._stop.set()


def detect_codec(rx: UdpReceiver, decrypt, scope: str, timeout: float = 5.0):
    """auto 模式：收几个包猜 codec，返回 (codec, 已消费的(payload列表))。"""
    deadline = time.monotonic() + timeout
    buffered = []
    while time.monotonic() < deadline:
        item = rx.get(timeout=0.5)
        if not item:
            continue
        data, _ = item
        if scope == "packet":
            data = decrypt(data)
        pkt = parse_rtp(data)
        if not pkt:
            continue
        payload = decrypt(pkt.payload) if scope == "payload" else pkt.payload
        buffered.append((pkt, payload))
        c = guess_codec(payload)
        if c:
            return c, buffered
    return None, buffered


def main() -> int:
    cfg = build_config()
    print(f"[cfg] {cfg.summary()}")

    # 1) 会话（可选）
    session = None
    keepalive = None
    if cfg.decrypt == "kemo":
        try:
            session = KemoSession(cfg).open()
            print(f"[session] 建立成功，pk {len(session.pk)} 字节")
            keepalive = Keepalive(session, cfg.ping_interval)
            keepalive.start()
        except KemoUnavailable as e:
            print(f"[session] 无法建立会话：\n{e}", file=sys.stderr)
            return 3

    try:
        decrypt = make_decryptor(cfg, session)
    except KemoUnavailable as e:
        print(f"[decrypt] {e}", file=sys.stderr)
        return 3

    # 2) 接收
    rx = UdpReceiver(cfg.listen_ip, cfg.listen_port, cfg.recv_buf)
    rx.start()
    print(f"[recv] 监听 {cfg.listen_ip}:{cfg.listen_port} …")

    stop = {"v": False}
    def on_sig(*_):
        stop["v"] = True
    signal.signal(signal.SIGINT, on_sig)
    signal.signal(signal.SIGTERM, on_sig)

    # 3) codec
    prebuf = []
    if cfg.codec == "auto":
        print("[codec] auto：等待码流判别 …")
        c, prebuf = detect_codec(rx, decrypt, cfg.decrypt_scope)
        if not c:
            print("[codec] 没能判别（没收到可识别的 RTP）。显式指定 --codec h264/h265。", file=sys.stderr)
            if not prebuf:
                rx.stop()
                return 4
            c = "h264"
        cfg.codec = c
        print(f"[codec] = {cfg.codec}")

    depacket = H265Depacketizer() if cfg.codec == "h265" else H264Depacketizer()
    seq = SeqTracker()
    try:
        sink = Sink(cfg)
    except RuntimeError as e:
        print(f"[output] {e}", file=sys.stderr)
        rx.stop()
        return 5

    def handle(pkt, payload):
        seq.observe(pkt.seq, rx.stats)
        if pkt.marker:
            rx.stats.frames += 1
        nals = depacket.push(payload)
        if nals:
            sink.write(annexb(nals))

    # 先消费预读缓存
    for pkt, payload in prebuf:
        handle(pkt, payload)

    # 4) 主循环
    start = time.monotonic()
    last_stat = start
    print("[run] 开始。Ctrl-C 结束。")
    try:
        while not stop["v"]:
            if cfg.duration and (time.monotonic() - start) >= cfg.duration:
                print("[run] 到达 --duration，结束。")
                break
            item = rx.get(timeout=0.5)
            now = time.monotonic()
            if now - last_stat >= cfg.stats_interval:
                print(f"[stat] {rx.stats.line()}")
                last_stat = now
            if not item:
                continue
            data, _ = item
            if cfg.decrypt_scope == "packet":
                data = decrypt(data)
            pkt = parse_rtp(data)
            if not pkt:
                continue
            payload = decrypt(pkt.payload) if cfg.decrypt_scope == "payload" else pkt.payload
            handle(pkt, payload)
    finally:
        print("[run] 收尾 …")
        if keepalive:
            keepalive.stop()
        if session:
            session.close()
        rx.stop()
        sink.close()
        s = rx.stats
        dur = max(1e-6, time.monotonic() - start)
        print(f"[done] {s.packets} 包 / {s.frames} 帧 / {s.bytes/1024:.0f} KiB / "
              f"{dur:.1f}s / 丢包~{s.lost}")
        if cfg.output in ("file", "both"):
            print(f"[done] 裸流已写入 {cfg.output_file()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
