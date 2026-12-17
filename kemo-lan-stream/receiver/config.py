"""接收端配置。IP / 端口 / 编码 / 输出 / kemo_pull 位置，全部可配，不硬编码。

优先级：命令行参数 > 环境变量 > 这里的默认值。
"""
from __future__ import annotations

import os
from dataclasses import dataclass, field


def _env(name: str, default: str) -> str:
    v = os.environ.get(name)
    return v if v is not None and v != "" else default


def _env_int(name: str, default: int) -> int:
    try:
        return int(os.environ.get(name, "") or default)
    except ValueError:
        return default


@dataclass
class Config:
    # --- 网络（接收端）---
    listen_ip: str = field(default_factory=lambda: _env("LAN_LISTEN_IP", "0.0.0.0"))
    listen_port: int = field(default_factory=lambda: _env_int("LAN_LISTEN_PORT", 9000))
    recv_buf: int = field(default_factory=lambda: _env_int("LAN_RECV_BUF", 4 << 20))  # SO_RCVBUF

    # --- 设备（用于会话建立 / 保活，交给 kemo_adapter）---
    doorbell_ip: str = field(default_factory=lambda: _env("KEMO_DEVICE_IP", "192.168.1.180"))

    # --- 编码 ---
    # auto | h264 | h265 —— auto 时按 RTP payload type / NAL 结构猜，并可被 kemo 会话信息纠正
    codec: str = field(default_factory=lambda: _env("LAN_CODEC", "auto"))

    # --- 解密 ---
    # none | kemo —— none：数据未加密，直接拆包（先用假数据/明文测试时用）
    #                kemo：用 kemo_adapter 提供的会话密钥 AES-128-CBC 解密
    decrypt: str = field(default_factory=lambda: _env("LAN_DECRYPT", "kemo"))
    # 解密作用范围：payload（仅 RTP 负载）| packet（整包）—— 必须按真实抓包校验！
    decrypt_scope: str = field(default_factory=lambda: _env("LAN_DECRYPT_SCOPE", "payload"))

    # --- 输出 ---
    # play（ffplay 实时） | file（写裸流） | both
    output: str = field(default_factory=lambda: _env("LAN_OUTPUT", "play"))
    out_path: str = field(default_factory=lambda: _env("LAN_OUT_PATH", ""))  # 空=自动 output.h264/5
    ffplay: str = field(default_factory=lambda: _env("LAN_FFPLAY", "ffplay"))

    # --- kemo_pull.py 位置（协议/会话复用）---
    # 留空则按 KEMO_PULL_PATH 环境变量，再按常见路径查找。
    kemo_pull_path: str = field(default_factory=lambda: _env("KEMO_PULL_PATH", ""))

    # --- 保活 / 会话 ---
    ping_interval: int = field(default_factory=lambda: _env_int("KEMO_PING_INTERVAL", 5))
    session_json: str = field(
        default_factory=lambda: _env(
            "KEMO_SESSION_JSON", os.path.expanduser("~/.kemo/session.json")
        )
    )

    # --- 运行 ---
    stats_interval: float = 1.0        # 每秒打印一次统计
    duration: int = field(default_factory=lambda: _env_int("LAN_DURATION", 0))  # 0=一直跑

    def output_file(self) -> str:
        if self.out_path:
            return self.out_path
        ext = "h265" if self.codec == "h265" else "h264"
        return f"output.{ext}"

    def summary(self) -> str:
        return (
            f"listen={self.listen_ip}:{self.listen_port} device={self.doorbell_ip} "
            f"codec={self.codec} decrypt={self.decrypt}/{self.decrypt_scope} "
            f"output={self.output}"
        )
