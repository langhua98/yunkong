"""H.264 (RFC 6184) 与 H.265 (RFC 7798) 拆包重组。"""
from video_decoder import (H264Depacketizer, H265Depacketizer, annexb,
                           guess_codec)


# ----------------------------------------------------------------- H.264
def test_h264_single_nal():
    d = H264Depacketizer()
    nal = bytes([0x65]) + b"slice-data-here"   # type 5 (IDR)
    assert d.push(nal) == [nal]


def test_h264_stap_a():
    d = H264Depacketizer()
    sps = bytes([0x67, 0x42, 0x00, 0x1e])
    pps = bytes([0x68, 0xce, 0x3c, 0x80])
    payload = bytes([0x78])                    # STAP-A header (type 24)
    for n in (sps, pps):
        payload += len(n).to_bytes(2, "big") + n
    assert d.push(payload) == [sps, pps]


def test_h264_fu_a_reassembly():
    d = H264Depacketizer()
    # 原始 NAL：type 5, 头 0x65；分 3 片
    body = bytes(range(60))
    frags = [body[:20], body[20:40], body[40:]]
    fu_ind = 0x60 | 28                         # NRI from 0x65(=0x60), type 28
    outs = []
    outs += d.push(bytes([fu_ind, 0x80 | 5]) + frags[0])   # S=1
    outs += d.push(bytes([fu_ind, 0x05]) + frags[1])       # middle
    outs += d.push(bytes([fu_ind, 0x40 | 5]) + frags[2])   # E=1
    assert outs == [bytes([0x65]) + body]


def test_h264_fu_a_missing_start_dropped():
    d = H264Depacketizer()
    # 没收到起始分片 → 丢弃，不产出
    assert d.push(bytes([0x7c, 0x05]) + b"orphan") == []


# ----------------------------------------------------------------- H.265
def test_h265_single_nal():
    d = H265Depacketizer()
    # type 19 (IDR_W_RADL): b0 = 19<<1 = 0x26, b1 任意(layer/tid)
    nal = bytes([0x26, 0x01]) + b"hevc-slice"
    assert d.push(nal) == [nal]


def test_h265_fu_reassembly():
    d = H265Depacketizer()
    # 目标 NAL type 19；FU 包头 b0 = 49<<1 = 0x62
    body = bytes(range(50))
    b1 = 0x01
    outs = []
    outs += d.push(bytes([0x62, b1, 0x80 | 19]) + body[:20])   # S
    outs += d.push(bytes([0x62, b1, 19]) + body[20:40])        # mid
    outs += d.push(bytes([0x62, b1, 0x40 | 19]) + body[40:])   # E
    # 重组出的 NAL：b0 = (0x62 & 0x81) | (19<<1) = 0x00|0x26 = 0x26
    assert outs == [bytes([0x26, b1]) + body]


def test_h265_ap():
    d = H265Depacketizer()
    vps = bytes([0x40, 0x01, 0x0c])    # type 32
    sps = bytes([0x42, 0x01, 0x01])    # type 33
    payload = bytes([0x60, 0x01])      # AP header type 48
    for n in (vps, sps):
        payload += len(n).to_bytes(2, "big") + n
    assert d.push(payload) == [vps, sps]


# ----------------------------------------------------------------- 其它
def test_annexb():
    out = annexb([b"\x67AB", b"\x68CD"])
    assert out == b"\x00\x00\x00\x01\x67AB\x00\x00\x00\x01\x68CD"


def test_guess_codec():
    assert guess_codec(bytes([0x67, 0, 0])) == "h264"   # SPS
    assert guess_codec(bytes([0x7c, 0x85])) == "h264"   # FU-A
    assert guess_codec(bytes([0x40, 0x01])) == "h265"   # VPS (type 32)
