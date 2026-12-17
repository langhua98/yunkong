"""UDP 接收 + 缓存 + 统计。

接收线程只管收包、塞进队列（不阻塞），解码/会话保活在别的地方跑。
统计：接收速率、按 RTP 序号估计的丢包、收到的包数/字节数。
"""
from __future__ import annotations

import socket
import threading
import time
from collections import deque
from dataclasses import dataclass, field
from typing import Deque, Optional, Tuple


@dataclass
class Stats:
    packets: int = 0
    bytes: int = 0
    lost: int = 0                 # 按 RTP 序号估计
    dups_or_reorder: int = 0
    frames: int = 0               # 按 RTP marker 计
    first_ts: float = 0.0
    last_report: float = field(default_factory=time.monotonic)
    _win_pkts: int = 0
    _win_bytes: int = 0

    def line(self) -> str:
        now = time.monotonic()
        dt = max(1e-6, now - self.last_report)
        pps = self._win_pkts / dt
        kbps = self._win_bytes * 8 / dt / 1000
        self._win_pkts = 0
        self._win_bytes = 0
        self.last_report = now
        loss_pct = (self.lost / (self.packets + self.lost) * 100) if (self.packets + self.lost) else 0.0
        return (
            f"pkts={self.packets} frames={self.frames} "
            f"{pps:6.0f} pkt/s {kbps:8.1f} kbps "
            f"lost~{self.lost}({loss_pct:.1f}%) reorder={self.dups_or_reorder}"
        )


class UdpReceiver:
    def __init__(self, listen_ip: str, listen_port: int, recv_buf: int = 4 << 20,
                 maxq: int = 2048) -> None:
        self.addr = (listen_ip, listen_port)
        self.recv_buf = recv_buf
        self.sock: Optional[socket.socket] = None
        self._q: Deque[Tuple[bytes, float]] = deque(maxlen=maxq)
        self._lock = threading.Lock()
        self._ev = threading.Event()
        self._thread: Optional[threading.Thread] = None
        self._running = False
        self.stats = Stats()
        self.src: Optional[Tuple[str, int]] = None   # 第一个发包方（门铃的源地址）

    def start(self) -> None:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, self.recv_buf)
        except OSError:
            pass
        s.bind(self.addr)
        s.settimeout(0.5)
        self.sock = s
        self._running = True
        self.stats.first_ts = time.monotonic()
        self._thread = threading.Thread(target=self._loop, name="udp-recv", daemon=True)
        self._thread.start()

    def _loop(self) -> None:
        assert self.sock
        while self._running:
            try:
                data, src = self.sock.recvfrom(65535)
            except socket.timeout:
                continue
            except OSError:
                break
            if self.src is None:
                self.src = src
            t = time.monotonic()
            self.stats.packets += 1
            self.stats.bytes += len(data)
            self.stats._win_pkts += 1
            self.stats._win_bytes += len(data)
            with self._lock:
                self._q.append((data, t))
            self._ev.set()

    def get(self, timeout: float = 0.5):
        """取一个数据报 (bytes, recv_time)；超时返回 None。"""
        self._ev.wait(timeout)
        with self._lock:
            if self._q:
                item = self._q.popleft()
                if not self._q:
                    self._ev.clear()
                return item
            self._ev.clear()
        return None

    def stop(self) -> None:
        self._running = False
        if self._thread:
            self._thread.join(timeout=1.5)
        if self.sock:
            self.sock.close()
            self.sock = None


class SeqTracker:
    """按 16 位 RTP 序号估丢包/乱序。"""

    def __init__(self) -> None:
        self._last: Optional[int] = None

    def observe(self, seq: int, stats: Stats) -> None:
        if self._last is None:
            self._last = seq
            return
        expected = (self._last + 1) & 0xFFFF
        if seq == expected:
            pass
        else:
            gap = (seq - expected) & 0xFFFF
            if gap < 0x8000:               # 向前跳：丢包
                stats.lost += gap
            else:                          # 向后：乱序/重复
                stats.dups_or_reorder += 1
                return
        self._last = seq
