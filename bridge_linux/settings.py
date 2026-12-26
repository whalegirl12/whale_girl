"""Pure Linux bridge config semantics shared with startup tests.

Keep ``inbound_token`` aligned with ``bridge/runtime_config.py``: a missing
field uses the public localhost default, while an explicitly empty value stays
empty and must be rejected by the daemon.
"""

from __future__ import annotations

import json
import os

from .paths import config_file


def load_config() -> dict:
    try:
        value = json.loads(config_file().read_text('utf-8-sig'))
    except FileNotFoundError:
        return {}
    if not isinstance(value, dict):
        raise ValueError('配置根节点必须是对象')
    return value


def sending_enabled(config: dict) -> bool:
    override = os.environ.get('WHALE_LINUX_BRIDGE_SEND')
    if override is not None:
        return override == '1'
    return _section(config, 'wechat').get('linuxSendEnabled') is True


def process_memory_disabled(config: dict | None = None) -> bool:
    """默认禁用读取微信进程内存；仅在显式授权且未强制禁用时允许。"""
    if os.environ.get('WHALE_NO_PROCESS_MEMORY') == '1':
        return True
    if os.environ.get('WHALE_ALLOW_WECHAT_MEMORY_READ') == '1':
        return False
    if isinstance(config, dict) and _section(config, 'wechat').get('linuxAllowMemoryRead') is True:
        return False
    return True


def _section(config: dict, name: str) -> dict:
    value = config.get(name)
    if value is None:
        return {}
    if not isinstance(value, dict):
        raise ValueError(f"配置节必须是对象：{name}")
    return value


def inbound_token(config: dict) -> str:
    gateway = _section(_section(config, "gateway"), "wechat")
    return str(gateway.get("inboundToken", "change-me-wechat") or "")
