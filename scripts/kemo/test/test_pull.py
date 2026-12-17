#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""本地端到端测试：kemo_pull 对着 mock_kemo 把 ①→⑤ 全跑一遍，不碰真网。

断言：
  - login_v2 的 sign、命令口 login 的 k、UDP sync 的 k 三个签名都被服务端验过
  - wakeup 拿到 ip/port/pk
  - 收到视频包，解密后拼出的 H.264 == 服务端发的原始帧
  - 单元：aes 往返、RTP 头解析、md5 盐
"""
import os, sys, io
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))      # 找得到 kemo_pull
sys.path.insert(0, HERE)                        # 找得到 mock_kemo

import kemo_pull as K
import mock_kemo as M


def test_units():
    # md5 盐格式
    assert len(K.md5_hex("x")) == 32
    assert K.cmd_k("APK_1", "login").startswith("0")
    # AES 往返：用 mock 的加密反过来验证客户端解密
    pt = b"hello-h264-" + b"z" * 50
    ct = M.aes_encrypt(pt, M.PK)
    back = K.aes_decrypt(ct, M.PK)
    assert back[:len(pt)] == pt, "AES 解密对不上"
    # pk 为空 = 原样
    assert K.aes_decrypt(b"abc", "") == b"abc"
    # RTP 头解析往返
    pkt = M.build_rtp(0, 96, 7, 123456, len(pt), ct)
    ch, ptype, seq, ts, nlen, cipher = K.parse_rtp(pkt)
    assert ch == 0 and ptype == 96 and seq == 7 and ts == 123456
    assert nlen == len(pt) and cipher == ct
    # 非法首字节
    assert K.parse_rtp(b"\x00" * 20) is None
    print("  ✓ 单元：md5/k、AES 往返、RTP 头解析")


def test_end_to_end():
    mock = M.MockKemo().start()
    out = os.path.join(HERE, "_got.h264")
    if os.path.exists(out):
        os.remove(out)
    n = K.run(mock.base, "alice", "secret", M.PEER, out, seconds=4,
              app_sn="APK_test-0001", lang="en")

    # 三个签名都被验过且通过
    def flag(name):
        return any(e[0] == name and e[1] is True for e in mock.log)
    assert flag("sign_ok"), "HTTP sign 未通过"
    assert flag("login_k_ok"), "命令口 login k 未通过"
    assert flag("sync_k_ok"), "UDP sync k 未通过"

    # 收到的视频 == 原始帧
    assert n == len(M.PLAINTEXT_FRAMES), f"收到 {n} 帧，应为 {len(M.PLAINTEXT_FRAMES)}"
    got = open(out, "rb").read()
    want = b"".join(M.PLAINTEXT_FRAMES)
    assert got == want, "解密后的 H.264 和原始帧不一致"
    os.remove(out)
    print(f"  ✓ 端到端：sign/login-k/sync-k 全通过，收 {n} 帧，H.264 字节级一致")


if __name__ == "__main__":
    print("运行测试：")
    test_units()
    test_end_to_end()
    print("全部通过 ✅")
