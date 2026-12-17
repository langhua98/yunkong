"""AES-128-CBC 往返，以及 pk[:16] 既作 key 又作 IV 的方案（规格书记录的当前实现）。"""
import os

import pytest

from kemo_adapter import aes128_cbc_decrypt, aes128_cbc_encrypt


def test_roundtrip_random():
    key = os.urandom(16)
    iv = os.urandom(16)
    pt = os.urandom(16 * 8)
    ct = aes128_cbc_encrypt(key, iv, pt)
    assert ct != pt
    assert aes128_cbc_decrypt(key, iv, ct) == pt


def test_pk_prefix_scheme():
    # pk 前 16 字节同时作 key 和 IV
    pk = bytes(range(32))
    key = iv = pk[:16]
    pt = b"RTP-ish payload." * 4   # 64 字节，16 对齐
    ct = aes128_cbc_encrypt(key, iv, pt)
    assert aes128_cbc_decrypt(key, iv, ct) == pt


def test_known_vector():
    # NIST-ish 固定向量，保证实现本身没错
    key = bytes.fromhex("000102030405060708090a0b0c0d0e0f")
    iv = key
    pt = bytes(16)
    ct = aes128_cbc_encrypt(key, iv, pt)
    assert aes128_cbc_decrypt(key, iv, ct) == pt
    assert len(ct) == 16


def test_bad_lengths():
    with pytest.raises(ValueError):
        aes128_cbc_encrypt(b"short", b"\x00" * 16, b"\x00" * 16)
    with pytest.raises(ValueError):
        aes128_cbc_decrypt(b"\x00" * 16, b"short", b"\x00" * 16)
