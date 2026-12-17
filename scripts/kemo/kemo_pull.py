#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Kemo（com.eken.aiwit 3.2.9）自己收流客户端。

照着反编译结果复刻 App 的信令，把某台设备的实时 H.264 画面收下来、AES 解密、存成文件。
不经过 Kemo App，但仍要连厂家云（session_id / wakeup / pk 都从那来）。

五步：
  ① HTTPS login_v2          -> session_id
  ② HTTPS list_v8           -> 设备列表 + cmd_servers/p2p/stun
  ③ TCP/TLS 连命令服 + login + 心跳
  ④ 发 wakeup               -> ip / video_port / audio_port / speak_port / pk
  ⑤ UDP 发 sync, 收 RTP 包, AES-128-CBC 解密 -> H.264

用法：
  python3 kemo_pull.py --base https://api.v2.gdxp.com \\
      --user 账号 --pass 密码 --peer 设备udid --out live.h264 --seconds 20

本地自测（对着 mock_kemo.py，不碰真网）：见 test/test_pull.py
"""
import argparse, hashlib, json, socket, ssl, struct, sys, threading, time
import urllib.parse, urllib.request

from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

# ---- 反编译得到的两个硬编码盐 ----
SIGN_SALT = "EKDB_ni&Hb&Zt&zz^7qn9"   # HTTP login_v2 的 sign
CMD_SALT  = "eead%Hb27Zf$v#vG"        # TCP 命令口 login/sync 的 k（DoorbellApplication.f7649b）
APP_NAME  = "aiwit"

# 合法媒体包的 payload type（m2.c.k）
MEDIA_TYPES = {95, 96, 97, 100, 101, 102, 103, 105}


# ========== 小工具 ==========
def md5_hex(s: str) -> str:
    """u2.h.W()：标准 md5 十六进制，不足 32 位前面补 0。"""
    h = hashlib.md5(s.encode("utf-8")).hexdigest()
    return h.rjust(32, "0")


def sign_login(username: str, password: str) -> str:
    return md5_hex(username + "/" + password + SIGN_SALT)


def cmd_k(udid: str, cmd: str) -> str:
    """命令口里的 k 字段：'0' + md5(CMD_SALT + udid + cmd)。"""
    return "0" + md5_hex(CMD_SALT + udid + cmd)


def aes_decrypt(payload: bytes, pk: str) -> bytes:
    """复刻 libEZMediaUtils.so 的 decryptAESData：
    AES-128-CBC，key = IV = pk 的前 16 字节原始字节，解密整块。pk 空则原样返回。"""
    if not pk:
        return payload
    key = pk.encode("utf-8")[:16].ljust(16, b"\x00")
    iv = key                              # 反汇编确认 IV == key
    n = len(payload) & ~0x0F              # 只解整 16 字节块
    if n == 0:
        return b""
    dec = Cipher(algorithms.AES(key), modes.CBC(iv)).decryptor()
    return dec.update(payload[:n]) + dec.finalize()


# ========== RTP 头解析（m2.c.k） ==========
def parse_rtp(pkt: bytes):
    """返回 (channel, ptype, seq, ts, nlen, ciphertext) 或 None。channel: 0=视频 1=音频。"""
    if len(pkt) < 13:
        return None
    b0 = pkt[0] & 0xFF
    if not (128 <= b0 <= 131):            # 首字节必须 0x80..0x83
        return None
    ptype = pkt[1] & 0x7F
    if ptype not in MEDIA_TYPES:
        return None
    channel = b0 & 0x03
    seq = (pkt[3] & 0xFF) | ((pkt[2] & 0xFF) << 8)
    ts = (pkt[7] & 0xFF) | ((pkt[4] & 0xFF) << 24) | ((pkt[5] & 0xFF) << 16) | ((pkt[6] & 0xFF) << 8)
    nlen = (pkt[8] & 0xFF) | ((pkt[9] & 0xFF) << 8) | ((pkt[10] & 0xFF) << 16) | ((pkt[11] & 0xFF) << 24)
    return channel, ptype, seq, ts, nlen, pkt[12:]


# ========== ① HTTPS 登录 ==========
def http_post(url: str, form: dict, timeout=20):
    data = urllib.parse.urlencode(form).encode()
    req = urllib.request.Request(url, data=data, method="POST",
                                 headers={"Content-Type": "application/x-www-form-urlencoded"})
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE       # App 不校验证书
    with urllib.request.urlopen(req, timeout=timeout, context=ctx) as r:
        return json.loads(r.read())


def http_get(url: str, timeout=20):
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    with urllib.request.urlopen(url, timeout=timeout, context=ctx) as r:
        return json.loads(r.read())


def login_v2(base: str, username: str, password: str, app_sn: str) -> dict:
    r = http_post(base.rstrip("/") + "/login_v2", {
        "username": urllib.parse.quote(username),
        "password": urllib.parse.quote(password),
        "pushToken": "pushToken",
        "appSn": app_sn,
        "sign": sign_login(username, password),
    })
    if r.get("resultCode") != 0 or "content" not in r:
        raise RuntimeError(f"login_v2 失败: {r}")
    return r["content"]      # {session_id, username, uid, ...}


# ========== ② HTTPS 拉配置 ==========
def list_v8(base: str, session_id: str, app_sn: str) -> dict:
    url = f"{base.rstrip('/')}/list_v8/{urllib.parse.quote(session_id)}/{urllib.parse.quote(app_sn)}"
    r = http_get(url)
    return r.get("content", r)


def pick_cmd_server(cfg: dict):
    """从 list_v8 配置里挑命令服务器 (ip, port, use_tls)。"""
    arr = cfg.get("cmd_servers") or []
    if not arr:
        raise RuntimeError("配置里没有 cmd_servers")
    s = arr[0]
    use_tls = bool(cfg.get("enable_tls_encryption", 1))
    port = s.get("tls_port") or s.get("ssl_port") or (8891 if use_tls else 8890)
    return s["ip"], int(port), use_tls


# ========== ③④ 命令连接 ==========
class CmdConn:
    """TCP/TLS 命令口：发裸 JSON、收裸 JSON、心跳、等待某条回执。"""
    def __init__(self, ip, port, use_tls, udid, login_username, push_token=""):
        self.ip, self.port, self.use_tls = ip, port, use_tls
        self.udid = udid
        self.login_username = login_username
        self.push_token = push_token
        self.sock = None
        self.alive = False
        self._waiters = {}          # cmd -> [list of (filter, event, box)]
        self._lock = threading.Lock()
        self._hb_seq = 0

    def connect(self):
        raw = socket.create_connection((self.ip, self.port), timeout=15)
        if self.use_tls:
            ctx = ssl.create_default_context()
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE
            self.sock = ctx.wrap_socket(raw, server_hostname=self.ip)
        else:
            self.sock = raw
        self.alive = True
        threading.Thread(target=self._read_loop, daemon=True).start()

    def send(self, obj: dict):
        self.sock.sendall(json.dumps(obj).encode("utf-8"))

    def _read_loop(self):
        while self.alive:
            try:
                data = self.sock.recv(4096)
            except Exception:
                break
            if not data:
                break
            # 服务端可能一次塞多条，尽量逐条解
            for obj in _split_json(data):
                self._dispatch(obj)
        self.alive = False

    def _dispatch(self, obj):
        cmd = obj.get("cmd")
        with self._lock:
            waiters = self._waiters.get(cmd, [])
            left = []
            for flt, ev, box in waiters:
                if flt is None or flt(obj):
                    box.append(obj)
                    ev.set()
                else:
                    left.append((flt, ev, box))
            self._waiters[cmd] = left

    def expect(self, cmd, flt=None):
        """先登记等待者，再发请求，避免回执早到被丢。返回 (event, box)。"""
        ev = threading.Event()
        box = []
        with self._lock:
            self._waiters.setdefault(cmd, []).append((flt, ev, box))
        return ev, box

    @staticmethod
    def _await(ev, box, timeout):
        return box[0] if ev.wait(timeout) else None

    def login(self, lang="en"):
        ev, box = self.expect("login", lambda o: True)
        self.send({
            "cmd": "login",
            "udid": self.udid,
            "username": self.login_username,
            "pushToken": self.push_token,
            "lang": lang,
            "AppName": APP_NAME,
            "k": cmd_k(self.udid, "login"),
        })
        resp = self._await(ev, box, 15)
        if resp is None:
            raise RuntimeError("login 无回执")
        if resp.get("err_no", -1) < 0:
            raise RuntimeError(f"login 失败: {resp}")
        return resp

    def start_heartbeat(self, interval=25):
        def loop():
            while self.alive:
                time.sleep(interval)
                try:
                    self._hb_seq += 1
                    self.send({"cmd": "heartbeat", "udid": self.udid, "sn": self._hb_seq})
                except Exception:
                    break
        threading.Thread(target=loop, daemon=True).start()

    def wakeup(self, peer, timeout=20):
        ev, box = self.expect("wakeup", lambda o: o.get("peer") == peer or o.get("err_no", 0) != 0)
        self.send({"cmd": "wakeup", "udid": self.udid, "peer": peer})
        resp = self._await(ev, box, timeout)
        if resp is None:
            raise RuntimeError("wakeup 无回执")
        if resp.get("err_no", 0) != 0:
            raise RuntimeError(f"wakeup 失败 err_no={resp.get('err_no')}: {resp}")
        return resp     # {ip, video_port, audio_port, speak_port, pk, ...}

    def preview_finish(self, peer):
        try:
            self.send({"cmd": "preview-finish", "udid": self.udid, "peer": peer})
        except Exception:
            pass

    def close(self):
        self.alive = False
        try:
            self.sock.close()
        except Exception:
            pass


def _split_json(data: bytes):
    """把一段可能含多条 JSON 的字节流尽量拆开。"""
    s = data.decode("utf-8", "ignore").strip()
    out = []
    dec = json.JSONDecoder()
    i = 0
    while i < len(s):
        while i < len(s) and s[i] != "{":
            i += 1
        if i >= len(s):
            break
        try:
            obj, end = dec.raw_decode(s, i)
            out.append(obj)
            i = end
        except json.JSONDecodeError:
            break
    return out


# ========== ⑤ UDP 收流 ==========
def pull_stream(ip, video_port, pk, udid, peer, out_path, seconds=20,
                use_kcp=False, on_frame=None):
    """对 ip:video_port 发 sync，收 RTP 视频包，解密后写 out_path（H.264 裸流）。
    返回收到的有效视频包数。on_frame(plaintext, ptype) 可选回调。"""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.settimeout(2.0)
    sock.bind(("", 0))

    sync = {
        "cmd": "sync", "udid": udid, "peer": peer, "type": "udp",
        "from": 1,                       # 视频通道（音频推断为 2，待实测）
        "k": cmd_k(udid, "sync"),
    }
    if use_kcp:
        sync["kcp_enable"] = 1
    sock.sendto(json.dumps(sync).encode(), (ip, video_port))

    f = open(out_path, "wb") if out_path else None
    got = 0
    last_sync = time.time()
    start = time.time()
    try:
        while time.time() - start < seconds:
            if time.time() - last_sync >= 5:
                try:
                    sock.sendto(json.dumps({
                        "cmd": "rdsession-heartbeat", "udid": udid, "peer": peer,
                        "type": "udp", "net_mode": 2, "speed": 0, "packet_loss": 0.0,
                    }).encode(), (ip, video_port))
                except Exception:
                    pass
                last_sync = time.time()
            try:
                data, _ = sock.recvfrom(2048)
            except socket.timeout:
                continue
            parsed = parse_rtp(data)
            if not parsed:
                continue
            channel, ptype, seq, ts, nlen, cipher = parsed
            if channel != 0:             # 只要视频
                continue
            pt = aes_decrypt(cipher, pk)
            if 0 < nlen <= len(pt):
                pt = pt[:nlen]           # 按设备给的明文长度截尾
            if ptype == 95:              # AI 检测框 JSON，不是画面
                if on_frame:
                    on_frame(pt, ptype)
                continue
            if f:
                f.write(pt)
            if on_frame:
                on_frame(pt, ptype)
            got += 1
    finally:
        if f:
            f.close()
        sock.close()
    return got


# ========== 整条链路 ==========
def run(base, username, password, peer, out_path, seconds, app_sn, lang="en"):
    print(f"① 登录 {base} ...")
    content = login_v2(base, username, password, app_sn)
    session_id = content["session_id"]
    login_username = content.get("username", session_id)
    print(f"   session_id={session_id[:8]}… uid={content.get('uid')}")

    print("② 拉配置 list_v8 ...")
    cfg = list_v8(base, session_id, app_sn)
    ip, port, use_tls = pick_cmd_server(cfg)
    use_kcp = bool(cfg.get("use_kcp", 0))
    print(f"   cmd_server={ip}:{port} tls={use_tls} kcp={use_kcp}")

    print("③ 连命令服 + login ...")
    conn = CmdConn(ip, port, use_tls, app_sn, login_username, push_token="")
    conn.connect()
    conn.login(lang=lang)
    conn.start_heartbeat()
    print("   login OK")

    print(f"④ wakeup {peer} ...")
    w = conn.wakeup(peer)
    media_ip = w["ip"]; vport = int(w["video_port"]); pk = w.get("pk", "")
    print(f"   media={media_ip} video_port={vport} pk={'(空=不加密)' if not pk else pk[:4]+'…'}")

    print(f"⑤ 收流 {seconds}s -> {out_path} ...")
    n = pull_stream(media_ip, vport, pk, app_sn, peer, out_path, seconds=seconds, use_kcp=use_kcp)
    conn.preview_finish(peer)
    conn.close()
    print(f"   收到 {n} 个视频包，写入 {out_path}")
    return n


def main():
    ap = argparse.ArgumentParser(description="Kemo 自己收流")
    ap.add_argument("--base", default="https://api.v2.gdxp.com")
    ap.add_argument("--user", required=True)
    ap.add_argument("--pass", dest="password", required=True)
    ap.add_argument("--peer", required=True, help="设备 udid")
    ap.add_argument("--out", default="live.h264")
    ap.add_argument("--seconds", type=int, default=20)
    ap.add_argument("--app-sn", default="APK_00000000-0000-0000-0000-000000000001",
                    help="本机标识，固定一个即可")
    ap.add_argument("--lang", default="en")
    a = ap.parse_args()
    try:
        run(a.base, a.user, a.password, a.peer, a.out, a.seconds, a.app_sn, a.lang)
    except Exception as e:
        print("失败：", e, file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
