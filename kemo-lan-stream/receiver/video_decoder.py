"""RTP 解析 + H.264/H.265 拆包 + 裸流输出。

这一层是**协议无关**的标准实现：
  - RTP 固定头：RFC 3550
  - H.264 拆包：RFC 6184（single / STAP-A / FU-A）
  - H.265 拆包：RFC 7798（single / AP / FU）
输出 Annex-B（每个 NAL 前加 00 00 00 01），可写文件、可喂 ffplay。

⚠️ 关于与 kemo_pull.py 的关系：
  需求规格书要求"优先复用现有 Depacketizer"。如果你的 kemo_pull.py 里已有经过真机
  验证的拆包实现，应通过 kemo_adapter 用它替换这里（见 build_depacketizer）。
  这里的实现是标准 RFC 版本，正确但**未经你的真机码流验证**——先用 tests/ 的合成码流
  验证，再用真实抓包比对。
"""
from __future__ import annotations

import subprocess
from dataclasses import dataclass
from typing import List, Optional

START = b"\x00\x00\x00\x01"


# --------------------------------------------------------------------------- RTP
@dataclass
class RtpPacket:
    version: int
    padding: bool
    marker: bool
    payload_type: int
    seq: int
    timestamp: int
    ssrc: int
    payload: bytes


def parse_rtp(data: bytes) -> Optional[RtpPacket]:
    """解析一个 RTP 包；不像 RTP 就返回 None。"""
    if len(data) < 12:
        return None
    b0 = data[0]
    version = b0 >> 6
    if version != 2:
        return None
    padding = bool(b0 & 0x20)
    ext = bool(b0 & 0x10)
    cc = b0 & 0x0F
    b1 = data[1]
    marker = bool(b1 & 0x80)
    pt = b1 & 0x7F
    seq = int.from_bytes(data[2:4], "big")
    ts = int.from_bytes(data[4:8], "big")
    ssrc = int.from_bytes(data[8:12], "big")

    off = 12 + cc * 4
    if len(data) < off:
        return None
    if ext:
        if len(data) < off + 4:
            return None
        ext_words = int.from_bytes(data[off + 2 : off + 4], "big")
        off += 4 + ext_words * 4
        if len(data) < off:
            return None
    payload = data[off:]
    if padding and payload:
        pad = payload[-1]
        if 0 < pad <= len(payload):
            payload = payload[:-pad]
    return RtpPacket(version, padding, marker, pt, seq, ts, ssrc, payload)


# ----------------------------------------------------------------- H.264 (6184)
class H264Depacketizer:
    """把 RTP 负载重组成 NAL 单元（含 1 字节 NAL 头，不含起始码）。"""

    def __init__(self) -> None:
        self._fu: Optional[bytearray] = None
        self._fu_hdr: int = 0

    def push(self, payload: bytes) -> List[bytes]:
        if not payload:
            return []
        nal_type = payload[0] & 0x1F
        if 1 <= nal_type <= 23:                       # 单 NAL
            self._fu = None
            return [bytes(payload)]
        if nal_type == 24:                            # STAP-A
            self._fu = None
            out: List[bytes] = []
            i = 1
            while i + 2 <= len(payload):
                size = int.from_bytes(payload[i : i + 2], "big")
                i += 2
                if size == 0 or i + size > len(payload):
                    break
                out.append(bytes(payload[i : i + size]))
                i += size
            return out
        if nal_type == 28:                            # FU-A
            if len(payload) < 2:
                return []
            fu_ind = payload[0]
            fu_hdr = payload[1]
            start = bool(fu_hdr & 0x80)
            end = bool(fu_hdr & 0x40)
            frag = payload[2:]
            if start:
                nal_header = (fu_ind & 0xE0) | (fu_hdr & 0x1F)
                self._fu = bytearray([nal_header])
                self._fu_hdr = nal_header
            if self._fu is None:
                return []                              # 丢了起始分片，等下一个
            self._fu.extend(frag)
            if end:
                nal = bytes(self._fu)
                self._fu = None
                return [nal]
            return []
        # 25-27(STAP-B/MTAP)、29(FU-B) 等少见类型：这里不处理，返回空
        self._fu = None
        return []


# ----------------------------------------------------------------- H.265 (7798)
class H265Depacketizer:
    def __init__(self) -> None:
        self._fu: Optional[bytearray] = None

    @staticmethod
    def _type(b0: int) -> int:
        return (b0 >> 1) & 0x3F

    def push(self, payload: bytes) -> List[bytes]:
        if len(payload) < 2:
            return []
        t = self._type(payload[0])
        if 0 <= t <= 47:                              # 单 NAL
            self._fu = None
            return [bytes(payload)]
        if t == 48:                                   # AP 聚合
            self._fu = None
            out: List[bytes] = []
            i = 2
            while i + 2 <= len(payload):
                size = int.from_bytes(payload[i : i + 2], "big")
                i += 2
                if size == 0 or i + size > len(payload):
                    break
                out.append(bytes(payload[i : i + size]))
                i += size
            return out
        if t == 49:                                   # FU
            if len(payload) < 3:
                return []
            fu_hdr = payload[2]
            start = bool(fu_hdr & 0x80)
            end = bool(fu_hdr & 0x40)
            fu_type = fu_hdr & 0x3F
            frag = payload[3:]
            if start:
                b0 = (payload[0] & 0x81) | (fu_type << 1)
                b1 = payload[1]
                self._fu = bytearray([b0, b1])
            if self._fu is None:
                return []
            self._fu.extend(frag)
            if end:
                nal = bytes(self._fu)
                self._fu = None
                return [nal]
            return []
        self._fu = None
        return []


def annexb(nals: List[bytes]) -> bytes:
    """把若干 NAL 单元拼成 Annex-B 裸流。"""
    return b"".join(START + n for n in nals)


def guess_codec(payload: bytes) -> Optional[str]:
    """从一个 RTP 负载粗猜 h264/h265（仅用于 auto，弱判据）。"""
    if len(payload) < 2:
        return None
    h264_t = payload[0] & 0x1F
    h265_t = (payload[0] >> 1) & 0x3F
    # H.265 FU/AP/PACI 类型值（49/48/50）在 H.264 里是 FU-A(28 以外)…用结构区分：
    if h264_t in (1, 5, 6, 7, 8, 24, 28):
        return "h264"
    if h265_t in (32, 33, 34, 19, 20, 21, 48, 49):
        return "h265"
    return None


# ----------------------------------------------------------------- 输出 sink
class Sink:
    """把 Annex-B 字节写到文件 和/或 ffplay。"""

    def __init__(self, cfg) -> None:
        self.cfg = cfg
        self._fh = None
        self._proc: Optional[subprocess.Popen] = None
        want_file = cfg.output in ("file", "both")
        want_play = cfg.output in ("play", "both")
        if want_file:
            self._fh = open(cfg.output_file(), "wb")
        if want_play:
            codec = "hevc" if cfg.codec == "h265" else "h264"
            cmd = [
                cfg.ffplay, "-loglevel", "warning", "-fflags", "nobuffer",
                "-flags", "low_delay", "-probesize", "32", "-analyzeduration", "0",
                "-f", codec, "-i", "pipe:0", "-window_title", "kemo-lan",
            ]
            try:
                self._proc = subprocess.Popen(cmd, stdin=subprocess.PIPE)
            except FileNotFoundError:
                raise RuntimeError(
                    f"找不到 ffplay（{cfg.ffplay}）。装 FFmpeg，或用 LAN_OUTPUT=file 只存文件。"
                )

    def write(self, data: bytes) -> None:
        if not data:
            return
        if self._fh:
            self._fh.write(data)
        if self._proc and self._proc.stdin:
            try:
                self._proc.stdin.write(data)
            except BrokenPipeError:
                self._proc = None       # ffplay 被关掉了；文件继续

    def close(self) -> None:
        if self._fh:
            self._fh.flush()
            self._fh.close()
            self._fh = None
        if self._proc:
            try:
                if self._proc.stdin:
                    self._proc.stdin.close()
                self._proc.wait(timeout=2)
            except Exception:
                self._proc.kill()
            self._proc = None
