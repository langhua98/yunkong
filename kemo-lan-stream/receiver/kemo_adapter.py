"""会话 / 鉴权 / 保活 / 解密的适配层 —— 复用你现有的 kemo_pull.py。

需求规格书第 3 / 6.2 节明确：**不要重写已有协议**。本文件只做"适配"：
把你 iWFCam_配网/kemo_pull.py 里已经实现并经过真机验证的函数包进来，
给接收主程序一个稳定接口。

设计要点：
  * 模块顶层**不**导入 kemo_pull —— 这样纯测试（AES 往返、拆包）无需设备协议即可运行。
  * 只有真正要建立会话时才去找、导入 kemo_pull；找不到就"大声报错"并说明怎么办，
    绝不伪造协议。
  * AES-128-CBC 用 pk 的前 16 字节同时作 key 和 IV —— 这是按规格书记录的当前方案，
    但**必须以真实抓包校验加解密范围与顺序**（见 Config.decrypt_scope）。
"""
from __future__ import annotations

import importlib.util
import os
import sys
from typing import Callable, Optional


# ======================================================================= AES
# 独立实现，不依赖 kemo_pull，供 tests/ 与解密回退使用。
# 若 kemo_pull.aes_decrypt 存在，优先用它（保证与真机完全一致）。
def aes128_cbc_decrypt(key: bytes, iv: bytes, ct: bytes) -> bytes:
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

    if len(key) != 16 or len(iv) != 16:
        raise ValueError("AES-128-CBC 需要 16 字节 key 和 iv")
    dec = Cipher(algorithms.AES(key), modes.CBC(iv)).decryptor()
    return dec.update(ct) + dec.finalize()


def aes128_cbc_encrypt(key: bytes, iv: bytes, pt: bytes) -> bytes:
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

    if len(key) != 16 or len(iv) != 16:
        raise ValueError("AES-128-CBC 需要 16 字节 key 和 iv")
    enc = Cipher(algorithms.AES(key), modes.CBC(iv)).encryptor()
    return enc.update(pt) + enc.finalize()


# =============================================================== kemo_pull 定位
_CANDIDATES = [
    "iWFCam_配网/kemo_pull.py",
    "../iWFCam_配网/kemo_pull.py",
    "../../iWFCam_配网/kemo_pull.py",
    os.path.expanduser("~/iWFCam_配网/kemo_pull.py"),
    "kemo_pull.py",
]


def _find_kemo_pull(explicit: str = "") -> Optional[str]:
    if explicit:
        return explicit if os.path.isfile(explicit) else None
    env = os.environ.get("KEMO_PULL_PATH", "")
    if env and os.path.isfile(env):
        return env
    for c in _CANDIDATES:
        if os.path.isfile(c):
            return os.path.abspath(c)
    return None


def load_kemo_pull(path: str = ""):
    """导入 kemo_pull 模块；找不到时抛出带指引的异常。"""
    p = _find_kemo_pull(path)
    if not p:
        raise KemoUnavailable(
            "找不到 kemo_pull.py。它实现了登录签名 / 会话 / pk / RTP 拆包，必须复用而非重写。\n"
            "  做法：把你的 iWFCam_配网/kemo_pull.py 放到接收电脑上，"
            "用 --kemo-pull <路径> 或环境变量 KEMO_PULL_PATH 指定。\n"
            "  若只想先验证 UDP/RTP/AES/拆包管线，可用 LAN_DECRYPT=none 跑 tests/ 的合成码流。"
        )
    spec = importlib.util.spec_from_file_location("kemo_pull", p)
    if not spec or not spec.loader:
        raise KemoUnavailable(f"无法加载 {p}")
    mod = importlib.util.module_from_spec(spec)
    sys.modules["kemo_pull"] = mod
    spec.loader.exec_module(mod)   # 执行你的真实协议代码
    return mod


class KemoUnavailable(RuntimeError):
    pass


# ================================================================== 会话封装
class KemoSession:
    """包住 kemo_pull 的会话建立 / 保活 / 结束 / 取 pk。

    具体方法名按你的 kemo_pull.py 调整——这里按规格书 3.1 列的函数名做自动适配，
    找不到对应函数时明确报出，不臆造。
    """

    def __init__(self, cfg) -> None:
        self.cfg = cfg
        self.km = None
        self.pk: Optional[bytes] = None
        self._session_obj = None

    def open(self):
        self.km = load_kemo_pull(self.cfg.kemo_pull_path)
        # 规格书 3.1 提到的入口：sign_login / cmd_k / CmdConn / wakeup / ping / pull_stream。
        # 不同版本命名可能不同，这里按常见入口尝试，缺失则报清楚。
        for entry in ("open_preview", "start_preview", "wakeup", "login"):
            fn = getattr(self.km, entry, None)
            if callable(fn):
                self._session_obj = fn(self.cfg.doorbell_ip) if _takes_arg(fn) else fn()
                break
        else:
            raise KemoUnavailable(
                "kemo_pull.py 里没找到会话入口（open_preview/start_preview/wakeup/login 之一）。\n"
                "  打开 kemo_pull.py 看实际入口名，然后在 kemo_adapter.KemoSession.open 里对上。"
            )
        self.pk = self._extract_pk()
        if not self.pk or len(self.pk) < 16:
            raise KemoUnavailable(
                "会话建立了但没拿到有效 pk（>=16 字节）。pk 必须对应本次视频会话，不能用过期的。"
            )
        return self

    def _extract_pk(self) -> Optional[bytes]:
        # 常见存放位置：返回对象的 .pk / 模块级 session / ~/.kemo/session.json
        for src in (self._session_obj, self.km):
            pk = getattr(src, "pk", None)
            if isinstance(pk, (bytes, bytearray)):
                return bytes(pk)
            if isinstance(pk, str):
                return _maybe_hex_or_raw(pk)
        # session.json 兜底
        try:
            import json
            with open(self.cfg.session_json, "r", encoding="utf-8") as f:
                j = json.load(f)
            pk = j.get("pk")
            if isinstance(pk, str):
                return _maybe_hex_or_raw(pk)
        except Exception:
            pass
        return None

    def ping(self) -> None:
        fn = getattr(self.km, "ping", None) or getattr(self.km, "keepalive", None)
        if callable(fn):
            try:
                fn(self._session_obj) if _takes_arg(fn) else fn()
            except Exception:
                pass

    def close(self) -> None:
        for name in ("preview_finish", "preview-finish", "stop_preview", "close"):
            fn = getattr(self.km, name.replace("-", "_"), None) if self.km else None
            if callable(fn):
                try:
                    fn(self._session_obj) if _takes_arg(fn) else fn()
                except Exception:
                    pass
                return


def _takes_arg(fn) -> bool:
    try:
        import inspect
        return len(inspect.signature(fn).parameters) >= 1
    except (ValueError, TypeError):
        return False


def _maybe_hex_or_raw(s: str) -> bytes:
    s2 = s.strip()
    try:
        if len(s2) % 2 == 0 and all(c in "0123456789abcdefABCDEF" for c in s2):
            return bytes.fromhex(s2)
    except ValueError:
        pass
    return s2.encode("latin-1", "ignore")


# ============================================================ 解密器工厂
def make_decryptor(cfg, session: Optional[KemoSession]) -> Callable[[bytes], bytes]:
    """返回一个 payload->明文 的函数，按 cfg.decrypt / decrypt_scope 组装。

    scope=payload：只解 RTP 负载（parse_rtp 之后对 payload 调用）。
    scope=packet ：解整包（parse_rtp 之前对整段 UDP 数据调用）。
    ⚠️ 到底解哪段、AES 是否覆盖 RTP 头、块对齐如何——都**必须按真实抓包验证**。
    """
    if cfg.decrypt == "none":
        return lambda b: b

    if session is None or not session.pk:
        raise KemoUnavailable("decrypt=kemo 但没有会话 pk。先建立会话，或用 LAN_DECRYPT=none 测试。")

    # 若 kemo_pull 自带 aes_decrypt，优先用它（与真机一致）
    km = session.km
    km_dec = getattr(km, "aes_decrypt", None) if km else None
    if callable(km_dec):
        return lambda b: _call_km_dec(km_dec, session.pk, b)

    key = session.pk[:16]
    iv = session.pk[:16]   # 规格书：当前实现用 pk 前 16 字节同时作 key 与 IV（需真机校验）

    def dec(b: bytes) -> bytes:
        n = len(b) - (len(b) % 16)   # 只解 16 的整数倍部分，余数（若有）按原样留在后面
        if n <= 0:
            return b
        try:
            head = aes128_cbc_decrypt(key, iv, b[:n])
        except Exception:
            return b
        return head + b[n:]

    return dec


def _call_km_dec(fn, pk, b):
    try:
        return fn(pk, b)
    except TypeError:
        try:
            return fn(b, pk)
        except Exception:
            return b
    except Exception:
        return b
