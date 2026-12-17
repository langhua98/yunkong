#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""假的 Kemo 厂家云 + 假设备，只为本地把 kemo_pull.py 的五步链路跑通。

- HTTPS: /login_v2 (POST), /list_v8/{sid}/{appsn} (GET)
- TCP/TLS 命令口: 收 login/wakeup/heartbeat 裸 JSON，回裸 JSON
- UDP 设备: 收 sync 后，用 AES-128-CBC(key=iv=pk[:16]) 加密一段已知 H.264，
  按 Kemo 的 12 字节 RTP 头推给客户端

校验点：login 的 k、sign 都按真算法验证，wakeup 下发 ip/port/pk，
收到的画面解密后应与原始 H.264 完全一致。
"""
import datetime, hashlib, json, os, socket, ssl, struct, tempfile, threading, time
import http.server, ssl as _ssl
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

SIGN_SALT = "EKDB_ni&Hb&Zt&zz^7qn9"
CMD_SALT = "eead%Hb27Zf$v#vG"
PK = "KemoLiveKey_16+padding"     # 媒体密钥，前16字节当 key/iv
SESSION_ID = "sess_abcdef0123456789"
PEER = "EK0000000001"
# 一段假的 H.264 Annex-B（随便几个 NALU），收端解出来要和它一致
PLAINTEXT_FRAMES = [
    bytes.fromhex("00000001674d4015") + b"SPS-payload-aaaaaaaa",
    bytes.fromhex("0000000168ee3cb0") + b"PPS-bb",
    bytes.fromhex("0000000165") + b"IDR-frame-" + b"c" * 80,
    bytes.fromhex("0000000141") + b"P-frame-" + b"d" * 60,
]


def md5_hex(s):
    return hashlib.md5(s.encode()).hexdigest().rjust(32, "0")


def aes_encrypt(pt, pk):
    key = pk.encode()[:16].ljust(16, b"\x00")
    iv = key
    pad = (-len(pt)) % 16
    buf = pt + b"\x00" * pad          # 设备侧按块加密，尾部补齐
    enc = Cipher(algorithms.AES(key), modes.CBC(iv)).encryptor()
    return enc.update(buf) + enc.finalize()


def build_rtp(channel, ptype, seq, ts, plaintext_len, ciphertext):
    hdr = bytearray(12)
    hdr[0] = 0x80 | (channel & 0x03)
    hdr[1] = ptype & 0x7F
    hdr[2] = (seq >> 8) & 0xFF
    hdr[3] = seq & 0xFF
    hdr[4] = (ts >> 24) & 0xFF
    hdr[5] = (ts >> 16) & 0xFF
    hdr[6] = (ts >> 8) & 0xFF
    hdr[7] = ts & 0xFF
    # 下行：bytes 8-11 = 明文长度（小端）
    hdr[8] = plaintext_len & 0xFF
    hdr[9] = (plaintext_len >> 8) & 0xFF
    hdr[10] = (plaintext_len >> 16) & 0xFF
    hdr[11] = (plaintext_len >> 24) & 0xFF
    return bytes(hdr) + ciphertext


def make_self_signed():
    """生成临时自签证书，返回 (certfile, keyfile)。"""
    from cryptography import x509
    from cryptography.x509.oid import NameOID
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "mock-kemo")])
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
            .public_key(key.public_key()).serial_number(1)
            .not_valid_before(datetime.datetime.utcnow() - datetime.timedelta(days=1))
            .not_valid_after(datetime.datetime.utcnow() + datetime.timedelta(days=30))
            .sign(key, hashes.SHA256()))
    cf = tempfile.NamedTemporaryFile(delete=False, suffix=".pem")
    kf = tempfile.NamedTemporaryFile(delete=False, suffix=".pem")
    cf.write(cert.public_bytes(serialization.Encoding.PEM)); cf.close()
    kf.write(key.private_bytes(serialization.Encoding.PEM,
             serialization.PrivateFormat.TraditionalOpenSSL,
             serialization.NoEncryption())); kf.close()
    return cf.name, kf.name


class MockKemo:
    def __init__(self, host="127.0.0.1"):
        self.host = host
        self.log = []
        self.cmd_port = None
        self.udp_port = None
        self.http_port = None
        self._certfile, self._keyfile = make_self_signed()

    # ---- UDP 假设备 ----
    def _start_udp(self):
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.bind((self.host, 0))
        self.udp_port = s.getsockname()[1]

        def loop():
            while True:
                data, addr = s.recvfrom(4096)
                try:
                    obj = json.loads(data.decode("utf-8", "ignore"))
                except Exception:
                    continue
                cmd = obj.get("cmd")
                self.log.append(("udp", cmd, obj))
                if cmd == "sync":
                    # 校验 sync 的 k
                    expect = "0" + md5_hex(CMD_SALT + obj["udid"] + "sync")
                    self.log.append(("sync_k_ok", obj.get("k") == expect, None))
                    # 推几帧加密视频
                    seq = 0
                    for pt in PLAINTEXT_FRAMES:
                        ct = aes_encrypt(pt, PK)
                        pkt = build_rtp(0, 96, seq, seq * 3000, len(pt), ct)
                        s.sendto(pkt, addr)
                        seq += 1
                        time.sleep(0.01)
        threading.Thread(target=loop, daemon=True).start()

    # ---- TCP/TLS 命令口 ----
    def _start_cmd(self):
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind((self.host, 0))
        srv.listen(5)
        self.cmd_port = srv.getsockname()[1]
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(self._certfile, self._keyfile)

        def handle(conn):
            conn = ctx.wrap_socket(conn, server_side=True)
            while True:
                try:
                    data = conn.recv(4096)
                except Exception:
                    break
                if not data:
                    break
                try:
                    obj = json.loads(data.decode("utf-8", "ignore"))
                except Exception:
                    continue
                cmd = obj.get("cmd")
                self.log.append(("cmd", cmd, obj))
                if cmd == "login":
                    expect = "0" + md5_hex(CMD_SALT + obj["udid"] + "login")
                    self.log.append(("login_k_ok", obj.get("k") == expect, None))
                    conn.sendall(json.dumps({"cmd": "login", "err_no": 0, "devices": [
                        {"udid": PEER, "state": 1, "mode": 0}]}).encode())
                elif cmd == "wakeup":
                    conn.sendall(json.dumps({
                        "cmd": "wakeup", "err_no": 0, "peer": obj["peer"],
                        "ip": self.host, "area": "test",
                        "video_port": self.udp_port, "audio_port": self.udp_port,
                        "speak_port": self.udp_port, "pk": PK,
                    }).encode())
                elif cmd == "heartbeat":
                    conn.sendall(json.dumps({"cmd": "heartbeat"}).encode())
            try:
                conn.close()
            except Exception:
                pass

        def accept_loop():
            while True:
                try:
                    c, _ = srv.accept()
                except Exception:
                    break
                threading.Thread(target=handle, args=(c,), daemon=True).start()
        threading.Thread(target=accept_loop, daemon=True).start()

    # ---- HTTPS ----
    def _start_http(self):
        mock = self
        certfile, keyfile = self._certfile, self._keyfile

        class H(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):  # 静音
                pass

            def _json(self, obj):
                body = json.dumps(obj).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_POST(self):
                ln = int(self.headers.get("Content-Length", 0))
                raw = self.rfile.read(ln).decode()
                form = dict(urllib_parse_qsl(raw))
                mock.log.append(("http", self.path, form))
                if self.path.endswith("/login_v2"):
                    # 校验 sign（注意：客户端对 user/pass 做了 urlencode）
                    import urllib.parse as up
                    u = up.unquote(form.get("username", ""))
                    p = up.unquote(form.get("password", ""))
                    ok = form.get("sign") == md5_hex(u + "/" + p + SIGN_SALT)
                    mock.log.append(("sign_ok", ok, None))
                    self._json({"resultCode": 0, "content": {
                        "session_id": SESSION_ID, "username": "mockuser", "uid": 42, "master": 1}})
                else:
                    self._json({"resultCode": -1})

            def do_GET(self):
                mock.log.append(("http", self.path, None))
                if "/list_v8/" in self.path:
                    self._json({"resultCode": 0, "content": {
                        "cmd_servers": [{"ip": mock.host, "tls_port": mock.cmd_port, "port": mock.cmd_port}],
                        "p2p_servers": [{"ip": mock.host, "port": 17050}],
                        "stun_servers": [{"ip": mock.host, "port": 17051}],
                        "enable_tls_encryption": 1, "enable_encryption": 1, "use_kcp": 0,
                        "devices": [{"udid": PEER, "state": 1, "mode": 0, "name": "门口"}],
                    }})
                else:
                    self._json({"resultCode": -1})

        httpd = http.server.HTTPServer((self.host, 0), H)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(certfile, keyfile)
        httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
        self.http_port = httpd.server_address[1]
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        self._httpd = httpd

    def start(self):
        self._start_udp()
        self._start_cmd()
        self._start_http()
        time.sleep(0.2)
        return self

    @property
    def base(self):
        return f"https://{self.host}:{self.http_port}"


def urllib_parse_qsl(s):
    import urllib.parse as up
    return up.parse_qsl(s, keep_blank_values=True)


if __name__ == "__main__":
    m = MockKemo().start()
    print("mock base:", m.base, "cmd_port:", m.cmd_port, "udp_port:", m.udp_port)
    print("按 Ctrl-C 退出")
    try:
        while True:
            time.sleep(1)
    except KeyboardInterrupt:
        pass
