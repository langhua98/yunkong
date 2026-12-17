"""RTP 固定头解析（RFC 3550）。"""
import struct

from video_decoder import parse_rtp


def make_rtp(payload=b"\xaa" * 20, *, version=2, marker=False, pt=96, seq=1,
             ts=0, ssrc=0x11223344, cc=0, ext=False, padding=0):
    b0 = (version << 6) | (0x20 if padding else 0) | (0x10 if ext else 0) | (cc & 0x0F)
    b1 = (0x80 if marker else 0) | (pt & 0x7F)
    hdr = bytes([b0, b1]) + struct.pack("!HII", seq, ts, ssrc)
    hdr += b"\x00\x00\x00\x00" * cc
    if ext:
        words = 1
        hdr += struct.pack("!HH", 0xBEDE, words) + b"\x00" * (4 * words)
    out = hdr + payload
    if padding:
        out += b"\x00" * (padding - 1) + bytes([padding])
    return out


def test_basic():
    p = parse_rtp(make_rtp(b"hello world!!", seq=7, ts=12345, marker=True))
    assert p is not None
    assert p.version == 2 and p.marker and p.payload_type == 96
    assert p.seq == 7 and p.timestamp == 12345
    assert p.payload == b"hello world!!"


def test_reject_non_rtp():
    assert parse_rtp(b"") is None
    assert parse_rtp(b"\x00" * 4) is None            # 太短
    assert parse_rtp(b"\x40" + b"\x00" * 15) is None  # version=1


def test_csrc_skipped():
    p = parse_rtp(make_rtp(b"PAY", cc=2))
    assert p is not None and p.payload == b"PAY"


def test_extension_skipped():
    p = parse_rtp(make_rtp(b"PAY", ext=True))
    assert p is not None and p.payload == b"PAY"


def test_padding_stripped():
    p = parse_rtp(make_rtp(b"DATA", padding=4))
    assert p is not None and p.payload == b"DATA"
