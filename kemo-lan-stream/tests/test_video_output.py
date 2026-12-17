"""端到端（阶段二验收）：合成真实 H.264/H.265 裸流 → NAL 切分 → RTP 打包
(single + FU-A) → AES 加密负载 → 真 UDP 发送 → 接收 → 解密 → 拆包 → 写文件
→ 用 ffmpeg 解码验证可播放、帧数一致。

需要系统有 ffmpeg（含 libx264 / libx265）。缺失则 skip。
"""
import os
import shutil
import socket
import struct
import subprocess
import tempfile
import time

import pytest

from kemo_adapter import aes128_cbc_encrypt
from video_decoder import (H264Depacketizer, H265Depacketizer, annexb,
                           parse_rtp)
from video_receiver import UdpReceiver

FFMPEG = shutil.which("ffmpeg")
pytestmark = pytest.mark.skipif(not FFMPEG, reason="需要 ffmpeg")

MTU_PAYLOAD = 1100          # 超过就走 FU-A 分片
PK = bytes(range(32))       # 测试会话密钥；前 16 字节作 AES key/iv


# ----------------------------------------------------------------- 合成码流
def synth_stream(codec: str, path: str) -> None:
    enc = "libx265" if codec == "h265" else "libx264"
    fmt = "hevc" if codec == "h265" else "h264"
    cmd = [
        FFMPEG, "-y", "-loglevel", "error",
        "-f", "lavfi", "-i", "testsrc=size=160x120:rate=10:duration=1",
        "-c:v", enc, "-g", "10", "-pix_fmt", "yuv420p",
    ]
    if codec == "h264":
        cmd += ["-profile:v", "baseline", "-x264-params", "annexb=1"]
    cmd += ["-f", fmt, path]
    subprocess.run(cmd, check=True)


def split_annexb(data: bytes):
    """按起始码切 NAL（返回不含起始码的 NAL 列表）。"""
    nals = []
    i = 0
    n = len(data)
    starts = []
    while i + 3 < n:
        if data[i] == 0 and data[i + 1] == 0 and data[i + 2] == 1:
            starts.append(i + 3)
            i += 3
        elif data[i] == 0 and data[i + 1] == 0 and data[i + 2] == 0 and data[i + 3] == 1:
            starts.append(i + 4)
            i += 4
        else:
            i += 1
    for k, s in enumerate(starts):
        e = (starts[k + 1] - 3) if k + 1 < len(starts) else n
        # 去掉 4 字节起始码多出来的 0
        while e > s and data[e - 1] == 0:
            e -= 1
        if e > s:
            nals.append(data[s:e])
    return nals


# ----------------------------------------------------------------- RTP 打包
def packetize(nals, codec: str, ssrc=0x0A0B0C0D):
    """把 NAL 列表打成一串 RTP 包（bytes 列表）。大包走 FU-A/FU。"""
    pkts = []
    seq = 0
    ts = 0
    pt = 96
    for idx, nal in enumerate(nals):
        marker = 1 if idx == len(nals) - 1 else 0
        if len(nal) <= MTU_PAYLOAD:
            pkts.append(_rtp(pt, seq, ts, ssrc, marker, nal))
            seq = (seq + 1) & 0xFFFF
        else:
            frags = _fragment(nal, codec)
            for j, fp in enumerate(frags):
                m = marker if j == len(frags) - 1 else 0
                pkts.append(_rtp(pt, seq, ts, ssrc, m, fp))
                seq = (seq + 1) & 0xFFFF
        ts += 3000
    return pkts


def _fragment(nal: bytes, codec: str):
    out = []
    if codec == "h264":
        hdr = nal[0]
        nri = hdr & 0x60
        typ = hdr & 0x1F
        body = nal[1:]
        chunks = [body[i:i + MTU_PAYLOAD] for i in range(0, len(body), MTU_PAYLOAD)]
        for i, c in enumerate(chunks):
            fu_ind = nri | 28
            fu_hdr = typ | (0x80 if i == 0 else 0) | (0x40 if i == len(chunks) - 1 else 0)
            out.append(bytes([fu_ind, fu_hdr]) + c)
    else:  # h265
        b0, b1 = nal[0], nal[1]
        typ = (b0 >> 1) & 0x3F
        body = nal[2:]
        chunks = [body[i:i + MTU_PAYLOAD] for i in range(0, len(body), MTU_PAYLOAD)]
        for i, c in enumerate(chunks):
            p0 = (b0 & 0x81) | (49 << 1)
            fu_hdr = typ | (0x80 if i == 0 else 0) | (0x40 if i == len(chunks) - 1 else 0)
            out.append(bytes([p0, b1, fu_hdr]) + c)
    return out


def _rtp(pt, seq, ts, ssrc, marker, payload):
    b0 = 0x80
    b1 = (0x80 if marker else 0) | (pt & 0x7F)
    return bytes([b0, b1]) + struct.pack("!HII", seq, ts, ssrc) + payload


def _encrypt_payload(payload: bytes) -> bytes:
    """与 kemo_adapter.make_decryptor 的 scope=payload 方案一致：加密 16 对齐前缀。"""
    key = iv = PK[:16]
    n = len(payload) - (len(payload) % 16)
    if n <= 0:
        return payload
    return aes128_cbc_encrypt(key, iv, payload[:n]) + payload[n:]


# ----------------------------------------------------------------- 接收端复原
def run_pipeline(port: int, npkts: int, codec: str, decrypt: bool) -> bytes:
    from kemo_adapter import aes128_cbc_decrypt

    key = iv = PK[:16]

    def dec(b: bytes) -> bytes:
        if not decrypt:
            return b
        n = len(b) - (len(b) % 16)
        if n <= 0:
            return b
        return aes128_cbc_decrypt(key, iv, b[:n]) + b[n:]

    depk = H265Depacketizer() if codec == "h265" else H264Depacketizer()
    rx = UdpReceiver("127.0.0.1", port)
    rx.start()
    out = bytearray()
    got = 0
    deadline = time.monotonic() + 5
    while got < npkts and time.monotonic() < deadline:
        item = rx.get(timeout=0.3)
        if not item:
            continue
        data, _ = item
        got += 1
        pkt = parse_rtp(data)
        assert pkt is not None
        payload = dec(pkt.payload)
        nals = depk.push(payload)
        if nals:
            out += annexb(nals)
    rx.stop()
    return bytes(out)


def _decode_frames(path: str) -> int:
    """用 ffmpeg 把裸流解成 rawvideo，数帧（返回帧数）。"""
    with tempfile.TemporaryDirectory() as d:
        raw = os.path.join(d, "out.yuv")
        r = subprocess.run(
            [FFMPEG, "-y", "-loglevel", "error", "-i", path,
             "-f", "rawvideo", "-pix_fmt", "yuv420p", raw],
            capture_output=True,
        )
        assert r.returncode == 0, r.stderr.decode(errors="ignore")
        frame_bytes = 160 * 120 * 3 // 2
        return os.path.getsize(raw) // frame_bytes


@pytest.mark.parametrize("codec", ["h264", "h265"])
@pytest.mark.parametrize("decrypt", [False, True])
def test_end_to_end(codec, decrypt, tmp_path):
    src = str(tmp_path / f"src.{codec}")
    synth_stream(codec, src)
    original = open(src, "rb").read()
    assert len(original) > 0

    # 源流能被 ffmpeg 解码，拿到基准帧数
    base_frames = _decode_frames(src)
    assert base_frames >= 5

    nals = split_annexb(original)
    assert len(nals) >= 2

    pkts = packetize(nals, codec)
    if decrypt:
        pkts = [p[:12] + _encrypt_payload(p[12:]) for p in pkts]

    # 绑定一个空闲端口
    probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    probe.bind(("127.0.0.1", 0))
    port = probe.getsockname()[1]
    probe.close()

    # 先起接收，再发包
    import threading
    result = {}

    def receiver():
        result["data"] = run_pipeline(port, len(pkts), codec, decrypt)

    th = threading.Thread(target=receiver)
    th.start()
    time.sleep(0.3)

    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    for p in pkts:
        s.sendto(p, ("127.0.0.1", port))
        time.sleep(0.001)
    s.close()
    th.join(timeout=8)

    recovered = result.get("data", b"")
    assert recovered, "接收端没还原出任何数据"

    # 还原出的 NAL 集合应与源一致（忽略起始码长度差异，比较 NAL 内容）
    assert split_annexb(recovered) == nals

    # 写出文件并确认 ffmpeg 能解码出同样多的帧 —— 真·可播放
    out_path = str(tmp_path / f"recovered.{codec}")
    open(out_path, "wb").write(recovered)
    assert _decode_frames(out_path) == base_frames
