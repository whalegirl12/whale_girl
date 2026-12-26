"""Long-running Linux WeChat bridge without restarting or injecting WeChat."""

from __future__ import annotations

import hashlib
import json
import os
import re
import secrets
import signal
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

from .atspi import AtspiBridgeError, AtspiWechat, chat_titles_match, is_filehelper_title
from .catalog import CatalogError, ChatCatalog, contacts_from_workdir
from .contracts import control_paths
from .kernel_ipc import KernelEndpoint
from .db import (
    Account,
    bridge_snapshot_keys,
    decrypt_account,
    find_accounts,
    read_messages,
    read_sessions,
    refresh_account,
    scan_process_memory,
    message_database_paths,
)
from .navigator import AtspiNavigationAdapter, Navigator
from .messages import friendly_message_text, parse_group_content
from .mentions import format_group_reply
from . import voice_send
from .media import ImageClipboardSender, MediaError, VoicePressSender
from .paths import (
    bridge_outbox_file,
    bridge_ready_file,
    bridge_state_file,
    data_home,
    kernel_base_url,
    secure_dir,
)
from .readback import (
    SendBaseline,
    baseline as message_baseline,
    confirm_media_send,
    confirm_send,
)
from .runtime_control import ControlLease
from .settings import inbound_token, load_config, process_memory_disabled, sending_enabled
from .ui_jobs import UiJobError, UiJobStore
from .version_gate import check_client_version

STOP = False
STATE_VERSION = 2
OUTBOX_VERSION = 1
ATSPI_TEST_CHAT = "文件传输助手"


class KernelHttpError(RuntimeError):
    def __init__(self, status: int, path: str):
        super().__init__(f"内核接口 HTTP {status}")
        self.status = status
        self.path = path


def failure_diagnostic(exc: Exception) -> tuple[str, str]:
    if isinstance(exc, KernelHttpError):
        return f"http_{int(exc.status)}", str(exc.path)
    code = str(getattr(exc, "code", "") or type(exc).__name__)
    if isinstance(exc, OSError) and exc.errno:
        code = f"{code}:errno_{int(exc.errno)}"
    return code, ""


def _stop(*_args):
    global STOP
    STOP = True


def _load_json(path: Path, fallback):
    try:
        value = json.loads(path.read_text("utf-8"))
        return value if isinstance(value, type(fallback)) else fallback
    except (OSError, ValueError, TypeError, json.JSONDecodeError):
        return fallback


def _state_default() -> dict:
    return {"version": STATE_VERSION, "db": {}, "atspi": {}, "sidebar": {}}


def load_state(path: Path | None = None) -> dict:
    state = _load_json(path or bridge_state_file(), _state_default())
    if not isinstance(state, dict) or state.get("version") != STATE_VERSION:
        return _state_default()
    state.setdefault("db", {})
    state.setdefault("atspi", {})
    state.setdefault("sidebar", {})
    if (
        not isinstance(state["db"], dict)
        or not isinstance(state["atspi"], dict)
        or not isinstance(state["sidebar"], dict)
    ):
        return _state_default()
    return state


def _write_private_json(target: Path, payload: dict) -> None:
    target = Path(target)
    secure_dir(target.parent)
    serialized = json.dumps(payload, ensure_ascii=False, indent=2, sort_keys=True)
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
    descriptor = None
    temporary = None
    for _attempt in range(5):
        candidate = target.with_name(
            f".{target.name}.{os.getpid()}.{secrets.token_hex(8)}.tmp"
        )
        try:
            descriptor = os.open(candidate, flags, 0o600)
            temporary = candidate
            break
        except FileExistsError:
            continue
    if descriptor is None or temporary is None:
        raise OSError("无法创建唯一临时文件")
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as output:
            output.write(serialized)
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, target)
    finally:
        try:
            temporary.unlink()
        except OSError:
            pass


def write_state(state: dict, path: Path | None = None) -> None:
    _write_private_json(Path(path or bridge_state_file()), state)


def _outbox_default() -> dict:
    return {"version": OUTBOX_VERSION, "items": {}}


def load_outbox(path: Path | None = None) -> dict:
    target = Path(path or bridge_outbox_file())
    if not target.exists():
        return _outbox_default()
    try:
        outbox = json.loads(target.read_text("utf-8"))
    except (OSError, ValueError, TypeError, json.JSONDecodeError) as exc:
        raise RuntimeError("outbox 无法读取，拒绝回放或重建") from exc
    if not isinstance(outbox, dict) or outbox.get("version") != OUTBOX_VERSION:
        raise RuntimeError("outbox 版本或结构无效，拒绝回放或重建")
    items = outbox.get("items")
    if not isinstance(items, dict):
        raise RuntimeError("outbox items 结构无效，拒绝回放或重建")
    return {"version": OUTBOX_VERSION, "items": items}


def write_outbox(outbox: dict, path: Path | None = None) -> None:
    _write_private_json(Path(path or bridge_outbox_file()), outbox)


def outbox_key(source: str, msg_id: str) -> str:
    return hashlib.sha256(
        (str(source) + "\0" + str(msg_id)).encode("utf-8")
    ).hexdigest()


def outbox_reply(result: dict) -> dict:
    if isinstance(result.get('reply'), dict):
        result = result['reply']
    bubbles = result.get("bubbles")
    if not isinstance(bubbles, list):
        bubbles = [result.get("reply")] if result.get("reply") else []
    reply = {
        "reply": str(result.get("reply") or ""),
        "bubbles": [str(item) for item in bubbles if isinstance(item, str) and item.strip()],
    }
    # 纯图响应的文字只供界面提示，不能作为气泡提交。文件路径以领取时的内核校验为准。
    if result.get("stickerOnly") is True:
        reply.update(stickerOnly=True, reply="", bubbles=[])
    sticker = result.get("sticker")
    fields = ("id", "generation", "chatUsername")
    if isinstance(sticker, dict) and all(
        isinstance(sticker.get(field), str) and sticker[field].strip() for field in fields
    ):
        reply["sticker"] = {field: sticker[field] for field in fields}
    voice = result.get("voice")
    if isinstance(voice, dict) and voice.get("delivery") in ("voice", "text"):
        reply["voice"] = {
            "delivery": voice["delivery"],
            "instructions": str(voice.get("instructions") or "")[:8000],
        }
    return reply


def put_outbox(
    outbox: dict,
    *,
    source: str,
    msg_id: str,
    target: str,
    result: dict,
    status: str = "pending",
    target_id: str = "",
    target_title: str = "",
    baseline: dict | None = None,
) -> str:
    key = outbox_key(source, msg_id)
    outbox.setdefault("items", {})[key] = {
        "source": str(source),
        "target": str(target or ""),
        "targetId": str(target_id or ""),
        "targetTitle": str(target_title or target or ""),
        "status": str(status),
        "reply": outbox_reply(result),
        "baseline": dict(baseline or {}),
    }
    return key


def set_outbox_status(outbox: dict, key: str, status: str) -> None:
    item = outbox.setdefault("items", {}).get(key)
    if isinstance(item, dict):
        item["status"] = str(status)


def remove_outbox_item(outbox: dict, key: str) -> None:
    outbox.setdefault("items", {}).pop(str(key), None)


_endpoint: KernelEndpoint | None = None


def _ipc_json(method, path, data, headers, timeout):
    try:
        status, raw = _endpoint.request(method, path, data, headers, timeout)
    except (OSError, ValueError) as exc:
        raise RuntimeError(f"内核本地连接失败：{type(exc).__name__}") from exc
    if not 200 <= status < 300:
        raise KernelHttpError(status, path)
    result = json.loads(raw)
    if not isinstance(result, dict):
        raise RuntimeError("内核返回非对象 JSON")
    return result


def _post(path: str, body: dict, token: str = "", base_url: str | None = None, timeout: float = 120):
    payload = dict(body)
    payload.setdefault("local", True)
    data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    headers = {
        "Content-Type": "application/json",
        "x-whale-bridge": "1",
    }
    if token:
        headers["x-bot-token"] = token
    if _endpoint:
        return _ipc_json("POST", path, data, headers, timeout)
    if os.environ.get("WHALE_DESKTOP_IPC") == "1":
        raise RuntimeError("内核正处于本地 IPC 模式，但本地会话不可用")
    base = str(base_url or kernel_base_url()).rstrip("/")
    request = urllib.request.Request(base + path, data=data, headers=headers, method="POST")
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(request, timeout=timeout) as response:
            status = int(getattr(response, "status", 0))
            body_bytes = response.read()
    except urllib.error.HTTPError as exc:
        raise KernelHttpError(int(exc.code), path) from exc
    except (urllib.error.URLError, OSError) as exc:
        raise RuntimeError(f"内核请求失败：{type(exc).__name__}") from exc
    if status < 200 or status >= 300:
        raise KernelHttpError(status, path)
    try:
        result = json.loads(body_bytes.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as exc:
        raise RuntimeError("内核返回无效 JSON") from exc
    if not isinstance(result, dict):
        raise RuntimeError("内核返回非对象 JSON")
    return result


def _get(path: str, token: str = "", base_url: str | None = None, timeout: float = 12):
    headers = {"x-whale-bridge": "1"}
    if token:
        headers["x-bot-token"] = token
    if _endpoint:
        return _ipc_json("GET", path, None, headers, timeout)
    if os.environ.get("WHALE_DESKTOP_IPC") == "1":
        raise RuntimeError("内核正处于本地 IPC 模式，但本地会话不可用")
    base = str(base_url or kernel_base_url()).rstrip("/")
    request = urllib.request.Request(base + path, headers=headers, method="GET")
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(request, timeout=timeout) as response:
            status = int(getattr(response, "status", 0))
            body_bytes = response.read()
    except urllib.error.HTTPError as exc:
        raise KernelHttpError(int(exc.code), path) from exc
    except (urllib.error.URLError, OSError) as exc:
        raise RuntimeError(f"内核请求失败：{type(exc).__name__}") from exc
    if status < 200 or status >= 300:
        raise KernelHttpError(status, path)
    try:
        result = json.loads(body_bytes.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as exc:
        raise RuntimeError("内核返回无效 JSON") from exc
    if not isinstance(result, dict):
        raise RuntimeError("内核返回非对象 JSON")
    return result


def _heartbeat(
    account: Account | None,
    pid: int,
    *,
    token: str,
    atspi_ready: bool,
    db_ready: bool,
    state_code: str,
):
    body = {
        "platform": "wechat",
        "uia": atspi_ready,
        "rest": db_ready,
        # Current accessibility snapshots lack sender/direction metadata and
        # never reach the inbound webhook; only the database is a listener.
        "listener": db_ready,
        "ffmpeg": False,
        "account": account.account if account else "",
        "account_wxid": account.account.rsplit("_", 1)[0] if account else "",
        "account_ok": bool(account),
        "account_why": state_code,
        "wechat_pid": pid,
        "window": "atspi" if atspi_ready else "x11_no_accessibility",
        "bridge_elevated": False,
        "local": True,
    }
    return _post("/api/bridge/heartbeat", body, token=token, timeout=8)


def _wechat_pids() -> list[int]:
    out = []
    for entry in Path("/proc").iterdir():
        if not entry.name.isdigit():
            continue
        try:
            comm = (entry / "comm").read_text("utf-8").strip().lower()
        except OSError:
            continue
        if comm in {"wechat", "weixin"}:
            out.append(int(entry.name))
    return sorted(out)


def _pid_is_wechat(pid: int) -> bool:
    try:
        return Path(f"/proc/{int(pid)}/comm").read_text("utf-8").strip().lower() in {"wechat", "weixin"}
    except OSError:
        return False


def _select_account(accounts: list[Account], config: dict) -> Account | None:
    if not accounts:
        return None
    wanted = str(((config.get("wechat") or {}).get("account")) or "").strip()
    if not wanted:
        return accounts[0]
    exact = [item for item in accounts if item.account == wanted]
    if exact:
        return exact[0]
    prefix = [item for item in accounts if item.account.startswith(wanted)]
    return prefix[0] if len(prefix) == 1 else None


def configured_db_root(config: dict) -> Path:
    configured = str(os.environ.get("WHALE_WECHAT_DB_DIR") or "").strip()
    if not configured:
        configured = str(((config.get("wechat") or {}).get("dbDir")) or "").strip()
    if configured:
        return Path(configured).expanduser()
    home = Path.home()
    candidates = [
        home / "文档" / "xwechat_files",
        home / "Documents" / "xwechat_files",
        home / ".local" / "share" / "wechat" / "xwechat_files",
        home / "xwechat_files",
    ]
    for candidate in candidates:
        if find_accounts(candidate):
            return candidate
    return candidates[0]


def _active_accounts(pid: int, accounts: list[Account]) -> list[Account]:
    observed = set()
    for source in (Path(f"/proc/{pid}/fd"), Path(f"/proc/{pid}/maps")):
        try:
            entries = source.iterdir() if source.is_dir() else [source]
        except OSError:
            continue
        for entry in entries:
            try:
                text = str(entry.readlink()) if entry.is_symlink() else entry.read_text("utf-8")
            except OSError:
                continue
            for account in accounts:
                marker = str(account.db_storage)
                if marker in text:
                    observed.add(account.account)
    return [account for account in accounts if account.account in observed]


def select_account_for_process(accounts: list[Account], config: dict, pid: int) -> Account | None:
    wanted = str(((config.get("wechat") or {}).get("account")) or "").strip()
    if wanted:
        selected = _select_account(accounts, config)
        if selected is None:
            return None
        active = _active_accounts(pid, accounts)
        if active and selected.account not in {item.account for item in active}:
            return None
        return selected
    active = _active_accounts(pid, accounts)
    if len(active) == 1:
        return active[0]
    if len(active) > 1:
        return None
    if len(accounts) == 1:
        return accounts[0]
    return None


def _safe_label(value: str) -> str:
    return hashlib.sha256(str(value or "").encode("utf-8")).hexdigest()[:12]


def _accessibility_hashes(messages: tuple[str, ...]) -> list[str]:
    return [
        hashlib.sha256(str(message or "").strip().encode("utf-8")).hexdigest()
        for message in messages
    ]


def plan_accessibility_messages(
    entry: dict | None,
    title: str,
    messages: tuple[str, ...],
) -> tuple[list[dict], dict, bool]:
    """Plan new current-chat messages without persisting their body."""
    hashes = _accessibility_hashes(messages)
    chat_key = _safe_label(title)
    if entry is None:
        return [], {
            "chat_key": chat_key,
            "tail": hashes[-80:],
            "next_seq": 1,
        }, True

    previous = [str(value) for value in entry.get("tail", []) if value]
    overlap = 0
    for size in range(min(len(previous), len(hashes)), 0, -1):
        if previous[-size:] == hashes[:size]:
            overlap = size
            break
    if previous and hashes and overlap == 0:
        return [], {
            **entry,
            "chat_key": chat_key,
            "tail": hashes[-80:],
        }, True

    next_seq = max(1, int(entry.get("next_seq") or 1))
    planned = []
    for offset, text in enumerate(messages[overlap:]):
        planned.append({
            "text": text,
            "fingerprint": hashes[overlap + offset],
            "msg_id": f"atspi:{chat_key}:{next_seq + offset}",
            "index": overlap + offset,
        })
    return planned, dict(entry), False


def commit_accessibility_message(
    entry: dict,
    title: str,
    messages: tuple[str, ...],
    index: int,
) -> dict:
    hashes = _accessibility_hashes(messages)
    return {
        **entry,
        "chat_key": _safe_label(title),
        "tail": hashes[: index + 1][-80:],
        "next_seq": max(1, int(entry.get("next_seq") or 1)) + 1,
    }


def _message_order(message: dict) -> tuple[int, int, int]:
    return (
        int(message.get("sort_seq") or 0),
        int(message.get("create_time") or 0),
        int(message.get("local_id") or 0),
    )


def _db_entry(state: dict, username: str) -> dict | None:
    key = _safe_label(username)
    value = state["db"].get(key)
    return value if isinstance(value, dict) else None


def _commit_db_entry(state: dict, username: str, message: dict) -> None:
    state["db"][_safe_label(username)] = {
        "order": list(_message_order(message)),
        "shard": str(message.get("shard") or ""),
        "msg_id": str(message.get("msg_id") or ""),
    }


def _db_has_newer(entry: dict | None, message: dict) -> bool:
    if not entry:
        return True
    try:
        previous = tuple(int(value) for value in entry.get("order", []))
    except (TypeError, ValueError):
        return True
    current = _message_order(message)
    if current != previous:
        return current > previous
    return str(message.get("shard") or "") > str(entry.get("shard") or "")


def database_message_actionable(message: dict, own_username: str) -> bool:
    sender = str(message.get("sender_username") or "")
    return (
        str(message.get("type") or "") == "文本"
        and bool(sender)
        and sender != str(own_username or "")
        and not sender.startswith("gh_")
    )


def database_message_decision(entry: dict | None, message: dict, own_username: str) -> str:
    if not _db_has_newer(entry, message):
        return "stale"
    if not database_message_actionable(message, own_username):
        return "skip"
    return "process"


def pending_reply_decision(pending, sender_enabled: bool) -> str:
    if pending is None:
        return "commit"
    return "send" if sender_enabled else "defer"


def outbox_record_decision(record, sender_enabled: bool) -> str:
    if not isinstance(record, dict):
        return "new"
    status = str(record.get("status") or "")
    if status == "uncertain":
        return "blocked"
    if status == "sending":
        return "blocked"
    if status in {"confirmed", "sticker_finished"}:
        return "confirmed"
    if status in {"pending", "sticker_pending"}:
        if not sender_enabled:
            return "defer"
        if status == "sticker_pending" or (record.get("reply") or {}).get("stickerOnly"):
            return "sticker"
        return "send"
    return "blocked"


def db_chat_owned_by_atspi(username: str, atspi_owns_filehelper: bool) -> bool:
    return bool(atspi_owns_filehelper and str(username or "") == "filehelper")


def _inbound_payload(title: str, text: str, msg_id: str, *, is_group: bool = False) -> dict:
    return atspi_inbound_payload(title, text, msg_id, is_group=is_group)


# 纯 AT-SPI 无内存模式下的时间分隔线与系统提示过滤规则（避免误回复系统提示或产生回环）
_ATSPI_TIME_RE = re.compile(
    r"^(?:"
    r"\d{1,2}:\d{2}"
    r"|(?:昨天|前天|星期[一二三四五六日天]|周[一二三四五六日天])\s*\d{1,2}:\d{2}"
    r"|\d{4}年\d{1,2}月\d{1,2}日(?:\s*\d{1,2}:\d{2})?"
    r"|\d{1,2}月\d{1,2}日(?:\s*\d{1,2}:\d{2})?"
    r")$"
)
_ATSPI_SYSTEM_RE = re.compile(
    r"^(?:"
    r"以上是打招呼的消息"
    r"|我通过了你的朋友验证请求.*"
    r"|你已添加了.*"
    r"|以下为新消息"
    r"|.*撤回了一条消息"
    r"|\[?(?:图片|动画表情|表情|语音|视频|文件)\]?"
    r")$"
)
_ATSPI_ECHO_TTL_SECONDS = 600.0
_ATSPI_VOICE_RE = re.compile(r'^语音\s*\d+(?:\.\d+)?\s*["″”]?\s*秒$')
_ATSPI_UNREAD_RE = re.compile(r"^\[(\d+)\+?条\]$")
# 侧边栏系统号/通知类会话不主动切换自动回复
_ATSPI_IGNORED_SIDEBAR_CHATS = frozenset({
    "腾讯新闻", "微信团队", "微信支付", "服务通知", "订阅号消息",
    "公众号", "微信运动", "折叠的群聊", "QQ邮箱提醒", "朋友推荐消息",
    "WeChat Team", "WeChat Pay", "Service Notifications",
})


def parse_atspi_sidebar_row(raw_name: str) -> dict:
    """解析 Linux 微信 AT-SPI 左侧会话列表项文本，提取标题、未读数与预览。"""
    lines = [line.strip() for line in str(raw_name or "").splitlines() if line.strip()]
    if not lines:
        return {"title": "", "unread": 0, "preview": "", "time": ""}
    title = lines[0]
    unread = 0
    rest = lines[1:]
    if rest:
        m = _ATSPI_UNREAD_RE.match(rest[0])
        if m:
            unread = int(m.group(1))
            rest = rest[1:]
    ts = ""
    if rest and _ATSPI_TIME_RE.match(rest[-1]):
        ts = rest[-1]
        rest = rest[:-1]
    preview = " ".join(rest).strip()
    return {"title": title, "unread": unread, "preview": preview, "time": ts}


def plan_atspi_sidebar_switch(
    state: dict,
    rows: list[dict],
    current_chat: str,
) -> tuple[str | None, str, bool]:
    """检测侧边栏非当前会话的新增未读，返回 (目标会话标题, 预览摘要, 状态是否变化)。"""
    sidebar = state.setdefault("sidebar", {})
    initialized = bool(sidebar.get("_initialized"))
    items = sidebar.setdefault("items", {})
    changed = False
    chosen_title = None
    chosen_preview = ""

    for row in rows:
        title = str(row.get("title") or "").strip()
        if not title or title in _ATSPI_IGNORED_SIDEBAR_CHATS:
            continue
        unread = int(row.get("unread") or 0)
        preview = normalize_atspi_text(row.get("preview") or "")
        key = _safe_label(title)
        prev = items.get(key)
        snapshot = {"unread": unread, "preview": preview}
        if prev != snapshot:
            changed = True
        if (
            initialized
            and chosen_title is None
            and unread > 0
            and not (current_chat and chat_titles_match(current_chat, title))
            and (
                not isinstance(prev, dict)
                or unread > int(prev.get("unread") or 0)
                or (preview and preview != str(prev.get("preview") or ""))
            )
        ):
            chosen_title = title
            chosen_preview = preview
        items[key] = snapshot

    if not initialized:
        sidebar["_initialized"] = True
        changed = True
    return chosen_title, chosen_preview, changed


def normalize_atspi_text(text: str) -> str:
    """归一化 AT-SPI 文本空白，用于自发消息回声匹配。"""
    return " ".join(str(text or "").split())


def _atspi_text_hash(text: str) -> str:
    return hashlib.sha256(normalize_atspi_text(text).encode("utf-8")).hexdigest()[:24]


def is_ignorable_atspi_message(text: str) -> bool:
    """判断 AT-SPI 列表项是否为时间线、系统提示或非文本占位，不应触发自动回复。"""
    cleaned = normalize_atspi_text(text)
    if not cleaned:
        return True
    return bool(
        _ATSPI_TIME_RE.match(cleaned)
        or _ATSPI_SYSTEM_RE.match(cleaned)
        or _ATSPI_VOICE_RE.match(cleaned)
    )


def _prune_atspi_echoes(echoes: list, now: float) -> list[dict]:
    kept = []
    for item in echoes:
        if not isinstance(item, dict):
            continue
        digest = str(item.get("hash") or "")
        at = float(item.get("at") or 0.0)
        if digest and (now - at) <= _ATSPI_ECHO_TTL_SECONDS:
            kept.append({"hash": digest, "at": at})
    return kept[-80:]


def record_atspi_echoes(entry: dict | None, texts: list[str] | tuple[str, ...], *, now: float | None = None) -> dict:
    """在纯 AT-SPI 模式发送消息前预先登记自发回声指纹，防止下一拍轮询自己回复自己。"""
    ts = time.time() if now is None else float(now)
    next_entry = dict(entry) if isinstance(entry, dict) else {}
    echoes = _prune_atspi_echoes(list(next_entry.get("sent_echoes") or []), ts)
    for raw in texts:
        normalized = normalize_atspi_text(raw)
        if normalized:
            echoes.append({"hash": _atspi_text_hash(normalized), "at": ts})
    next_entry["sent_echoes"] = echoes[-80:]
    return next_entry


def consume_atspi_echo(entry: dict | None, text: str, *, now: float | None = None) -> bool:
    """若文本命中此前桥接自发的回声记录，消费该记录并返回 True。"""
    if not isinstance(entry, dict):
        return False
    ts = time.time() if now is None else float(now)
    echoes = _prune_atspi_echoes(list(entry.get("sent_echoes") or []), ts)
    normalized = normalize_atspi_text(text)
    if not normalized:
        entry["sent_echoes"] = echoes
        return False
    # 兼容微信列表项可能带上的「昵称: 正文」或「昵称\n正文」前缀
    candidates = {_atspi_text_hash(normalized)}
    for sep in ("\n", ": ", "："):
        if sep in str(text or ""):
            tail = normalize_atspi_text(str(text).split(sep, 1)[1])
            if tail:
                candidates.add(_atspi_text_hash(tail))
    for idx, item in enumerate(echoes):
        if item["hash"] in candidates:
            del echoes[idx]
            entry["sent_echoes"] = echoes
            return True
    entry["sent_echoes"] = echoes
    return False


def atspi_inbound_payload(title: str, text: str, msg_id: str, *, is_group: bool = False) -> dict:
    """构造无内存纯 AT-SPI 模式的入站 webhook 负载。"""
    clean_title = str(title or "").strip() or ATSPI_TEST_CHAT
    if is_filehelper_title(clean_title):
        chat_id = "filehelper"
    else:
        chat_id = f"atspi:{_safe_label(clean_title)}"
    return {
        "chat_id": chat_id,
        "chat_type": "group" if is_group else "private",
        "user_id": chat_id,
        "senderId": chat_id,
        "sender_id": chat_id,
        "senderName": clean_title,
        "nickname": clean_title,
        "text": text,
        "msg_id": msg_id,
        # 群聊点名由内核按正文里的 @人设名/别名判定（at_me 不能一律为真，否则群里
        # 每一句都会被她当成在跟自己说话）；私聊本来就是对她说的。
        "at_me": not is_group,
        "chat_title": clean_title if is_group else "",
        "local": True,
    }


def _atspi_switch_to_title(atspi: AtspiWechat, current_chat: str, target_candidates: list[str]) -> str:
    """尝试在不读进程内存的前提下确认当前会话或通过 AT-SPI 侧边栏切换到目标会话。"""
    wanted = [str(c or "").strip() for c in target_candidates if str(c or "").strip()]
    if not wanted:
        return ""
    for candidate in wanted:
        if current_chat and chat_titles_match(current_chat, candidate):
            return current_chat
    adapter = AtspiNavigationAdapter(atspi)
    for candidate in wanted:
        try:
            if adapter._activate(candidate):
                fresh = adapter.current_title()
                if fresh and chat_titles_match(fresh, candidate):
                    return fresh
        except Exception:
            continue
    return ""


def process_sticker_queue_atspi(
    *,
    atspi: AtspiWechat,
    token: str,
    control: ControlLease,
    current_chat: str = "",
    reservation: dict | None = None,
) -> bool:
    """纯 AT-SPI 无内存模式发送表情包（支持回复附带预留任务与手动排队测试任务）。"""
    if not control.auto_allowed():
        return False
    if reservation is not None:
        try:
            gate = _get("/api/stickers/gate", token=token)
        except KernelHttpError as exc:
            if exc.status == 404:
                return True
            raise
        if not any(
            job.get("id") == reservation.get("id")
            and job.get("status") == "reserved"
            and job.get("generation") == reservation.get("generation")
            for job in gate.get("jobs", [])
        ):
            return True
        items = [reservation]
    else:
        try:
            response = _get("/api/stickers/pending", token=token)
        except KernelHttpError as exc:
            if int(exc.status) in {403, 404}:
                return False
            raise
        items = response.get("items")
    if not isinstance(items, list) or not items:
        return False

    sender = ImageClipboardSender(atspi)
    handled = False

    def ack(job_id: str, status: str, error: str = "") -> None:
        try:
            _post("/api/stickers/ack", {"id": job_id, "status": status, "error": error}, token=token)
        except Exception:
            pass

    for item in items:
        if not isinstance(item, dict):
            continue
        job_id = str(item.get("id") or "")
        if not job_id:
            continue
        candidates = [str(item.get("chatName") or ""), str(item.get("chat") or "")]
        if reservation is not None and current_chat:
            candidates.insert(0, current_chat)
        active_title = _atspi_switch_to_title(atspi, current_chat, candidates)
        if not active_title:
            continue
        try:
            claimed_response = _post("/api/stickers/claim", {"id": job_id}, token=token)
            claimed = claimed_response.get("item")
            if not isinstance(claimed, dict) or str(claimed.get("status") or "") != "sending":
                handled = True
                continue
            media_path = Path(str(claimed.get("path") or ""))
            submitted_result = sender.send(media_path, active_title)
            if submitted_result.get("status") == "submitted":
                ack(job_id, "confirmed")
            else:
                ack(job_id, "failed", "media_not_submitted")
            handled = True
        except Exception as exc:
            ack(job_id, "failed", str(getattr(exc, "code", type(exc).__name__)))
            handled = True
    return handled


def process_due_reminders_atspi(
    *,
    atspi: AtspiWechat,
    token: str,
    control: ControlLease,
    state: dict,
    current_chat: str = "",
) -> bool:
    """纯 AT-SPI 无内存模式发送到期定时提醒，并登记自发回声避免回环。"""
    if not control.auto_allowed():
        return False
    try:
        response = _get("/api/reminders/due", token=token)
    except KernelHttpError as exc:
        if int(exc.status) in {403, 404}:
            return False
        raise
    items = response.get("items")
    if not isinstance(items, list) or not items:
        return False

    handled = False
    for item in items:
        if not isinstance(item, dict):
            continue
        item_id = str(item.get("id") or "")
        if not item_id:
            continue
        if str(item.get("delivery") or "text") != "text":
            _post("/api/reminders/ack", {"id": item_id, "ok": False, "error": "linux_delivery_requires_native_adapter"}, token=token)
            handled = True
            continue
        active_title = _atspi_switch_to_title(
            atspi,
            current_chat,
            [str(item.get("name") or ""), str(item.get("wxid") or "")],
        )
        if not active_title:
            continue
        content = str(item.get("text") or "")
        bubbles = _split_text(content)
        if not bubbles:
            _post("/api/reminders/ack", {"id": item_id, "ok": False, "error": "empty_text"}, token=token)
            handled = True
            continue
        chat_key = _safe_label(active_title)
        state["atspi"][chat_key] = record_atspi_echoes(state["atspi"].get(chat_key), bubbles)
        try:
            status = _send_reply(atspi, active_title, {"bubbles": bubbles})
            if status == "sent":
                _post("/api/reminders/ack", {"id": item_id, "ok": True, "error": ""}, token=token)
            elif status == "uncertain":
                _post("/api/reminders/ack", {"id": item_id, "ok": False, "error": "atspi_uncertain", "uncertain": True}, token=token)
            else:
                _post("/api/reminders/ack", {"id": item_id, "ok": False, "error": str(status)}, token=token)
        except Exception as exc:
            _post("/api/reminders/ack", {"id": item_id, "ok": False, "error": str(getattr(exc, "code", type(exc).__name__))}, token=token)
        handled = True
    return handled


def process_atspi_current_chat(
    *,
    atspi: AtspiWechat,
    state: dict,
    outbox: dict,
    outbox_path: Path,
    token: str,
    sender_enabled: bool,
    control: ControlLease,
    outbox_cleanup: list[str] | None = None,
    bootstrap_unread_preview: str = "",
    voice_dir: Path | None = None,
) -> bool:
    """纯 AT-SPI 无内存模式：读取当前打开会话的新消息、过滤自发回声并自动回复。"""
    # 群聊识别与消息读取必须来自同一份 AT-SPI 快照；旧版读消息方法不返回群标记时按私聊处理。
    reader = getattr(atspi, "read_current_chat", None)
    if callable(reader):
        title, messages, is_group = reader()
    else:
        title, messages = atspi.read_current_messages()
        is_group = False
    if not str(title or "").strip():
        return False
    chat_key = _safe_label(title)
    entry = state["atspi"].get(chat_key)
    planned, next_entry, reset = plan_accessibility_messages(entry, title, messages)
    if reset:
        # 若由侧边栏新增未读首次切入该会话，仅把最后一条可回复消息作为本次待处理项，避免漏回也绝不重回旧历史
        if bootstrap_unread_preview and messages:
            target_idx = None
            norm_preview = normalize_atspi_text(bootstrap_unread_preview)
            for rev_idx in range(len(messages) - 1, -1, -1):
                cand = messages[rev_idx]
                if is_ignorable_atspi_message(cand):
                    continue
                if norm_preview and normalize_atspi_text(cand) == norm_preview:
                    target_idx = rev_idx
                    break
                if target_idx is None:
                    target_idx = rev_idx
            if target_idx is not None:
                hashes = _accessibility_hashes(messages)
                next_entry = {
                    "chat_key": chat_key,
                    "tail": hashes[:target_idx][-80:],
                    "next_seq": max(1, int((entry or {}).get("next_seq") or 1)),
                }
                if isinstance(entry, dict) and entry.get("sent_echoes"):
                    next_entry["sent_echoes"] = entry["sent_echoes"]
                planned = [{
                    "text": messages[target_idx],
                    "fingerprint": hashes[target_idx],
                    "msg_id": f"atspi:{chat_key}:{next_entry['next_seq']}",
                    "index": target_idx,
                }]
                reset = False
        if reset:
            # 首次附着或窗口切换后仅建立基线，保留已登记的回声，绝不重回历史消息
            if isinstance(entry, dict) and entry.get("sent_echoes"):
                next_entry["sent_echoes"] = entry["sent_echoes"]
            state["atspi"][chat_key] = next_entry
            return True
    if not planned:
        return False

    changed = False
    working_entry = dict(next_entry)
    for item in planned:
        text = str(item.get("text") or "")
        msg_id = str(item.get("msg_id") or "")
        idx = int(item.get("index") or 0)
        # 过滤桥接自发消息回声、时间分隔线与系统提示，防止自回环
        if consume_atspi_echo(working_entry, text) or is_ignorable_atspi_message(text):
            working_entry = commit_accessibility_message(working_entry, title, messages, idx)
            state["atspi"][chat_key] = working_entry
            changed = True
            continue

        key = outbox_key("atspi", msg_id)
        record = outbox.setdefault("items", {}).get(key)
        decision = outbox_record_decision(record, sender_enabled)
        if decision == "new":
            response = _post(
                "/webhook/wechat",
                atspi_inbound_payload(title, text, msg_id, is_group=is_group),
                token=token,
            )
            pending = outbox_reply(response)
            if not pending.get("bubbles") and not pending.get("sticker"):
                working_entry = commit_accessibility_message(working_entry, title, messages, idx)
                state["atspi"][chat_key] = working_entry
                changed = True
                continue
            key = put_outbox(
                outbox,
                source="atspi",
                msg_id=msg_id,
                target=title,
                result=response,
                status="sticker_pending" if pending.get("stickerOnly") else "pending",
                target_id=chat_key,
                target_title=title,
            )
            record = outbox["items"][key]
            write_outbox(outbox, outbox_path)
            decision = outbox_record_decision(record, sender_enabled)

        if decision == "defer":
            break
        if decision == "blocked":
            break
        if decision == "send":
            if not control.auto_allowed():
                break
            reply = outbox_reply(record["reply"])
            bubbles = reply.get("bubbles") or []
            # 发送前先登记回声指纹，保证哪怕紧接着重启也不会把自己的话再送入内核
            working_entry = record_atspi_echoes(working_entry, bubbles)
            state["atspi"][chat_key] = working_entry
            set_outbox_status(outbox, key, "sending")
            write_outbox(outbox, outbox_path)
            voice_status = _send_voice_reply(
                atspi=atspi,
                title=title,
                reply=reply,
                incoming=text,
                is_group=is_group,
                data_dir=Path(voice_dir) if voice_dir is not None else data_home(),
            )
            status = "sent" if voice_status == "sent" else _send_reply(atspi, title, record["reply"])
            if status == "sent":
                has_image = bool(record["reply"].get("sticker"))
                set_outbox_status(outbox, key, "sticker_pending" if has_image else "confirmed")
                write_outbox(outbox, outbox_path)
                decision = outbox_record_decision(record, sender_enabled)
            elif status == "uncertain":
                set_outbox_status(outbox, key, "uncertain")
                write_outbox(outbox, outbox_path)
                break
            else:
                set_outbox_status(outbox, key, "pending")
                write_outbox(outbox, outbox_path)
                break

        if decision == "sticker":
            reservation = record["reply"].get("sticker")
            if reservation and control.auto_allowed():
                process_sticker_queue_atspi(
                    atspi=atspi,
                    token=token,
                    control=control,
                    current_chat=title,
                    reservation=reservation,
                )
            set_outbox_status(outbox, key, "sticker_finished")
            write_outbox(outbox, outbox_path)

        working_entry = commit_accessibility_message(working_entry, title, messages, idx)
        state["atspi"][chat_key] = working_entry
        if outbox_cleanup is not None:
            outbox_cleanup.append(key)
        changed = True
    return changed


_VOICE_HEALTH = {"failures": 0, "cooldown_until": 0.0}
_VOICE_CONFIRM_TIMEOUT_SECONDS = 5.0


def _atspi_voice_bubble_count(atspi: AtspiWechat, title: str) -> int | None:
    """读取当前会话里可见的语音气泡数量；旧测试替身不支持时返回 None。"""
    reader = getattr(atspi, "read_current_chat", None)
    if not callable(reader):
        return None
    try:
        snapshot = reader()
        if not isinstance(snapshot, (tuple, list)) or len(snapshot) < 2:
            return None
        current_title, messages = snapshot[0], snapshot[1]
        if normalize_atspi_text(str(current_title or "")) != normalize_atspi_text(str(title or "")):
            return None
        return sum(
            1
            for message in messages
            if _ATSPI_VOICE_RE.match(normalize_atspi_text(str(message or "")))
        )
    except Exception:
        return None


def _wait_atspi_voice_bubble(
    atspi: AtspiWechat,
    title: str,
    before_count: int | None,
    timeout: float | None = None,
) -> bool | None:
    """发送点击后从会话列表确认真的多出一条语音气泡；读不到列表时返回 None。"""
    if before_count is None:
        return None
    if timeout is None:
        timeout = _VOICE_CONFIRM_TIMEOUT_SECONDS
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        current_count = _atspi_voice_bubble_count(atspi, title)
        if current_count is None:
            return None
        if current_count > before_count:
            return True
        time.sleep(0.25)
    return False


def _voice_failed(code: str, *, cooldown: bool = True) -> None:
    now = time.monotonic()
    if cooldown:
        _VOICE_HEALTH["failures"] += 1
        if _VOICE_HEALTH["failures"] >= 2:
            _VOICE_HEALTH["cooldown_until"] = now + 300.0
    print(f"[voice] fallback_to_text code={code}", flush=True)


def _send_voice_reply(
    *,
    atspi: AtspiWechat,
    title: str,
    reply: dict,
    incoming: str,
    is_group: bool,
    data_dir: Path,
) -> str:
    """按配置合成并发送语音；仅确认点击发送成功后返回 sent，其余结果回退文字。"""
    if time.monotonic() < _VOICE_HEALTH["cooldown_until"]:
        return "not_selected"
    config = voice_send.read_settings(data_dir)
    turn = reply.get("voice") if isinstance(reply.get("voice"), dict) else None
    try:
        selected, reason = voice_send.choose(config, incoming, is_group, turn=turn)
    except Exception as exc:
        _voice_failed(type(exc).__name__)
        return "failed"
    if not selected:
        return "not_selected"
    print(f"[voice] selected reason={reason} group={bool(is_group)}", flush=True)
    spoken = "\n".join(reply.get("bubbles") or []).strip()
    if not spoken:
        _voice_failed("voice_empty_text")
        return "failed"
    path: Path | None = None
    try:
        job_dir = data_dir / "voice-send-jobs"
        job_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        path = job_dir / f"linux-{int(time.time() * 1000)}-{secrets.token_hex(4)}.wav"
        synthesized = voice_send.synthesize(
            config,
            voice_send.read_key(data_dir),
            spoken,
            path,
            instructions=str((turn or {}).get("instructions") or config.get("Instructions") or ""),
        )
        print(
            f"[voice] synth ok bytes={synthesized.get('bytes')} "
            f"seconds={synthesized.get('durationSeconds')} ms={synthesized.get('requestMs')}",
            flush=True,
        )
        voice_bubbles_before = _atspi_voice_bubble_count(atspi, title)
        result = VoicePressSender(atspi).send(path, title)
        if isinstance(result, dict) and result.get("status") == "submitted":
            confirmed = _wait_atspi_voice_bubble(atspi, title, voice_bubbles_before)
            if confirmed is False:
                _voice_failed("voice_bubble_not_visible")
                print(
                    f"[voice] submitted but bubble missing seconds={result.get('durationSeconds')}",
                    flush=True,
                )
                return "failed"
            if confirmed is True:
                print("[voice] bubble confirmed", flush=True)
            else:
                print("[voice] bubble confirmation unavailable", flush=True)
            _VOICE_HEALTH["failures"] = 0
            _VOICE_HEALTH["cooldown_until"] = 0.0
            print(f"[voice] submitted seconds={result.get('durationSeconds')}", flush=True)
            return "sent"
        _voice_failed("voice_submit_not_confirmed")
        return "failed"
    except Exception as exc:
        _voice_failed(str(getattr(exc, "code", "") or type(exc).__name__))
        return "failed"
    finally:
        if path is not None:
            try:
                path.unlink()
            except OSError:
                pass


def _send_reply(sender: AtspiWechat, title: str, result: dict) -> str:
    bubbles = result.get("bubbles")
    if not isinstance(bubbles, list):
        bubbles = [result.get("reply")] if result.get("reply") else []
    sent_any = False
    for bubble in bubbles:
        if not isinstance(bubble, str) or not bubble.strip():
            continue
        outcome = sender.send_text(
            bubble,
            title,
            submit_method="auto",
            verify_timeout=3.0,
        )
        if outcome.status == "uncertain":
            return "uncertain"
        if outcome.status not in {"sent"}:
            return "uncertain" if sent_any else outcome.status
        sent_any = True
    return 'sent' if sent_any else 'not_sent'


def _split_text(text: str, limit: int = 1800) -> list[str]:
    value = str(text or "")
    if not value:
        return []
    return [value[offset:offset + limit] for offset in range(0, len(value), limit)]


def _resolve_kernel_target(catalog: ChatCatalog | None, wxid: str, name: str = ""):
    if catalog is None:
        return None
    try:
        return catalog.resolve_username(str(wxid or ""))
    except CatalogError:
        try:
            return catalog.resolve_title(str(name or ""))
        except CatalogError:
            return None


def sync_contacts(
    workdir: Path,
    account: str,
    token: str,
    *,
    refresh_request: int = 0,
) -> dict:
    items = []
    for row in contacts_from_workdir(workdir):
        username = str(row.get("username") or "")
        if not username:
            continue
        items.append({
            "wxid": username,
            "name": str(row.get("title") or username),
            "remark": str(row.get("alias") or ""),
            "isGroup": username.endswith("@chatroom"),
        })
    items.append({"wxid": "filehelper", "name": "文件传输助手", "remark": "", "isGroup": False})
    return _post("/api/wechat/contacts/sync", {
        "account": account,
        "items": items,
        "at": time.time(),
        "complete": True,
        "refreshRequest": int(refresh_request or 0),
    }, token=token)


def process_due_reminders(
    *,
    atspi: AtspiWechat,
    navigator: Navigator,
    catalog: ChatCatalog,
    workdir: Path,
    account: Account,
    keys: dict[str, bytes],
    token: str,
    jobs: UiJobStore,
    control: ControlLease,
) -> bool:
    """Claim, submit once, read back, and acknowledge due kernel tasks."""
    if not control.auto_allowed():
        return False
    try:
        response = _get("/api/reminders/due", token=token)
    except KernelHttpError as exc:
        if int(exc.status) in {403, 404}:
            return False
        raise
    items = response.get("items")
    if not isinstance(items, list):
        return False
    changed = False
    owner = f"bridge-reminder:{os.getpid()}"

    def acknowledge(item_id: str, *, ok: bool, error: str = "", uncertain: bool = False) -> None:
        payload = {"id": item_id, "ok": ok, "error": str(error or "")}
        if uncertain:
            payload["uncertain"] = True
        _post("/api/reminders/ack", payload, token=token)

    def failure_code(exc: Exception) -> str:
        return str(getattr(exc, "code", "") or type(exc).__name__)

    for item in items:
        if not isinstance(item, dict):
            continue
        item_id = str(item.get("id") or "")
        if not item_id:
            continue
        if str(item.get("delivery") or "text") != "text":
            acknowledge(
                item_id,
                ok=False,
                error="linux_delivery_requires_native_adapter",
            )
            changed = True
            continue
        target = _resolve_kernel_target(
            catalog,
            str(item.get("wxid") or ""),
            str(item.get("name") or ""),
        )
        if target is None:
            acknowledge(item_id, ok=False, error="target_not_in_authorized_catalog")
            changed = True
            continue
        content = str(item.get("text") or "")
        if item.get("chatType") == "group" and item.get("atName"):
            try:
                content = format_group_reply(str(item["atName"]), content)
            except ValueError:
                pass
        bubbles = _split_text(content)
        try:
            before_rows = read_messages(workdir, target.username, limit=100, strict=True)
            before = message_baseline(before_rows)
            job = jobs.create(
                target_id=target.stable_id,
                target_title=target.title,
                bubbles=bubbles,
                baseline={"cursor": list(before.cursor), "messageKeys": sorted(before.message_keys)},
                idempotency_key="reminder:" + item_id,
            )
        except Exception as exc:
            acknowledge(item_id, ok=False, error=failure_code(exc))
            changed = True
            continue
        job_id = str(job["id"])
        claim = None
        submitting = False
        try:
            current = jobs.get(job_id) or job
            status = str(current.get("status") or "")
            if status == "confirmed":
                acknowledge(item_id, ok=True)
                changed = True
                continue
            if status == "uncertain":
                acknowledge(
                    item_id,
                    ok=False,
                    uncertain=True,
                    error=str(current.get("reason") or "job_uncertain"),
                )
                changed = True
                continue
            if status in {"claimed", "sending"}:
                if float(current.get("claimExpiresAt") or 0) > time.time():
                    continue
                refreshed = jobs.snapshot()["jobs"]
                current = next(
                    (row for row in refreshed if str(row.get("id") or "") == job_id),
                    current,
                )
                status = str(current.get("status") or "")
                if status == "uncertain":
                    acknowledge(
                        item_id,
                        ok=False,
                        uncertain=True,
                        error=str(current.get("reason") or "sending_lease_expired"),
                    )
                    changed = True
                    continue
            claim = jobs.claim(job_id, owner, ttl_seconds=300)
            changed = True
            navigator.select(target.stable_id)
            jobs.mark_sending(job_id, owner, submit_method="atspi")
            submitting = True
            submitted_result = _send_reply(
                atspi,
                target.title,
                {"reply": content, "bubbles": bubbles},
            )
            submitted = submitted_result in {"sent", "uncertain"}
            evidence = {}
            if submitted:
                deadline = time.monotonic() + 6.0
                while True:
                    refresh_account(account, keys, workdir)
                    after_rows = read_messages(workdir, target.username, limit=100, strict=True)
                    evidence = confirm_send(
                        before,
                        after_rows,
                        own_username=account.account.rsplit("_", 1)[0],
                        bubbles=bubbles,
                        submitted=True,
                        target_username=target.username,
                    )
                    if evidence.get("status") == "confirmed" or time.monotonic() >= deadline:
                        break
                    time.sleep(0.4)
            if submitted and evidence.get("status") == "confirmed":
                jobs.complete(
                    job_id,
                    owner,
                    status="confirmed",
                    reason="new_self_message",
                    evidence=evidence,
                )
                acknowledge(item_id, ok=True)
            elif submitted:
                jobs.complete(
                    job_id,
                    owner,
                    status="uncertain",
                    reason=str(evidence.get("reason") or "readback_uncertain"),
                    evidence=evidence,
                )
                acknowledge(
                    item_id,
                    ok=False,
                    uncertain=True,
                    error=str(evidence.get("reason") or "readback_uncertain"),
                )
            else:
                jobs.complete(
                    job_id,
                    owner,
                    status="failed",
                    reason=str(submitted_result),
                )
                acknowledge(item_id, ok=False, error=str(submitted_result))
        except Exception as exc:
            code = failure_code(exc)
            current = jobs.get(job_id) or {}
            status = str(current.get("status") or "")
            if claim is not None and status in {"claimed", "sending"} and current.get("owner") == owner:
                terminal = "uncertain" if submitting or status == "sending" else "failed"
                try:
                    jobs.complete(
                        job_id,
                        owner,
                        status=terminal,
                        reason=code,
                    )
                    current = jobs.get(job_id) or {}
                    status = str(current.get("status") or "")
                except Exception:
                    pass
            if status == "confirmed":
                acknowledge(item_id, ok=True)
            elif status == "uncertain":
                acknowledge(
                    item_id,
                    ok=False,
                    uncertain=True,
                    error=str(current.get("reason") or code),
                )
            elif status == "sending" and submitting:
                acknowledge(item_id, ok=False, uncertain=True, error=code)
            elif status == "claimed" and claim is None:
                continue
            elif status == "sending" and claim is None:
                continue
            else:
                acknowledge(item_id, ok=False, error=code)
            if status not in {"claimed", "sending"} or submitting:
                changed = True
            else:
                continue
        changed = True
    return changed


def process_sticker_queue(
    *,
    atspi: AtspiWechat,
    navigator: Navigator,
    catalog: ChatCatalog,
    workdir: Path,
    account: Account,
    keys: dict[str, bytes],
    token: str,
    jobs: UiJobStore,
    control: ControlLease,
    reservation: dict | None = None,
    target_id: str = "",
) -> bool:
    """Return whether a queue item was handled, not whether delivery was confirmed."""
    if not control.auto_allowed():
        return False
    if reservation is not None:
        # 预留任务不在手动队列里，且只能发回原账号的原会话，不能按同名联系人猜测。
        try:
            reserved_target = catalog.resolve(target_id)
        except CatalogError:
            return False
        if (reserved_target.username != reservation.get("chatUsername")
                or reserved_target.account != account.account):
            return False
        # 开关切换、内核重启或预留过期后不再切换会话，也不阻塞后续入站。
        try:
            gate = _get("/api/stickers/gate", token=token)
        except KernelHttpError as exc:
            if exc.status == 404:
                return True
            raise
        if not any(
            job.get("id") == reservation.get("id") and job.get("status") == "reserved"
            and job.get("generation") == reservation.get("generation")
            for job in gate["jobs"]
        ):
            return True
        items = [reservation]
    else:
        try:
            response = _get("/api/stickers/pending", token=token)
        except KernelHttpError as exc:
            if int(exc.status) in {403, 404}:
                return False
            raise
        items = response.get("items")
    if not isinstance(items, list):
        return False
    changed = False
    owner = f"bridge-sticker:{os.getpid()}"
    sender = ImageClipboardSender(atspi)

    def ack(job_id: str, status: str, error: str = "") -> bool:
        try:
            _post("/api/stickers/ack", {
                "id": job_id,
                "status": status,
                "error": error,
            }, token=token)
            return True
        except Exception:
            return False

    def complete_local(
        claim: dict | None,
        status: str,
        reason: str,
        evidence: dict | None = None,
    ) -> None:
        if not isinstance(claim, dict):
            return
        local_id = str(claim.get("id") or "")
        current = jobs.get(local_id) if local_id else None
        if not isinstance(current, dict) or current.get("status") not in {
            "claimed",
            "sending",
        }:
            return
        try:
            jobs.complete(
                local_id,
                owner,
                status=status,
                reason=reason,
                evidence=evidence,
            )
        except Exception:
            pass

    for item in items:
        if not isinstance(item, dict):
            continue
        job_id = str(item.get("id") or "")
        if not job_id:
            continue
        if reservation is not None:
            target = reserved_target
        else:
            target = _resolve_kernel_target(
                catalog,
                str(item.get("chat") or ""),
                str(item.get("chatName") or ""),
            )
            if target is None:
                try:
                    target = catalog.resolve_title(str(item.get("chat") or ""))
                except CatalogError:
                    target = None
        if target is None:
            continue
        try:
            navigator.select(target.stable_id)
        except (AtspiBridgeError, CatalogError):
            continue
        try:
            before_rows = read_messages(workdir, target.username, limit=100, strict=True)
        except (OSError, ValueError):
            if reservation is None:
                changed = True
            continue
        before = message_baseline(before_rows)
        job = jobs.create(
            target_id=target.stable_id,
            target_title=target.title,
            bubbles=["media"],
            baseline={"cursor": list(before.cursor), "messageKeys": sorted(before.message_keys)},
            idempotency_key="sticker:" + job_id,
        )
        claim = None
        kernel_claimed = False
        crossed_submit_boundary = False
        submitted = False
        evidence = {}
        try:
            try:
                claim = jobs.claim(str(job["id"]), owner, ttl_seconds=300)
            except UiJobError:
                local = jobs.get(str(job["id"])) or job
                local_status = str(local.get("status") or "")
                terminal_ack = {
                    "confirmed": "confirmed",
                    "uncertain": "unconfirmed",
                    "failed": "failed",
                    "cancelled": "cancelled",
                }.get(local_status)
                if reservation is not None:
                    # 已有终态不再领取，其他写者持有租约时留到下一轮。
                    return bool(terminal_ack)
                if terminal_ack:
                    try:
                        claimed_response = _post(
                            "/api/stickers/claim",
                            {"id": job_id},
                            token=token,
                        )
                        terminal_claim = claimed_response.get("item")
                        if (
                            isinstance(terminal_claim, dict)
                            and terminal_claim.get("status") == "sending"
                        ):
                            ack(job_id, terminal_ack, "local_job_" + local_status)
                    except Exception:
                        pass
                changed = True
                continue

            claimed_response = _post("/api/stickers/claim", {"id": job_id}, token=token)
            claimed = claimed_response.get("item")
            if not isinstance(claimed, dict):
                complete_local(
                    claim,
                    "uncertain",
                    "kernel_claim_response_invalid",
                )
                changed = True
                continue
            claimed_status = str(claimed.get("status") or "")
            if claimed_status != "sending":
                terminal_local = {
                    "confirmed": ("confirmed", "kernel_already_confirmed"),
                    "unconfirmed": ("uncertain", "kernel_already_unconfirmed"),
                    "uncertain": ("uncertain", "kernel_already_uncertain"),
                    "failed": ("failed", "kernel_already_failed"),
                    "cancelled": ("cancelled", "kernel_already_cancelled"),
                    "canceled": ("cancelled", "kernel_already_cancelled"),
                }.get(
                    claimed_status,
                    (
                        "uncertain",
                        "kernel_claim_status_"
                        + (claimed_status[:80] or "missing"),
                    ),
                )
                complete_local(claim, terminal_local[0], terminal_local[1])
                changed = True
                continue

            kernel_claimed = True
            if reservation is not None and any(
                claimed.get(field) != reservation.get(field) for field in ("id", "generation", "chatUsername")
            ):
                complete_local(claim, "failed", "reservation_mismatch")
                if claimed.get("id") == job_id:
                    ack(job_id, "failed", "reservation_mismatch")
                return True
            if not control.auto_allowed():
                complete_local(claim, "cancelled", "manual_control_active")
                ack(job_id, "cancelled", "manual_control_active")
                return True
            jobs.mark_sending(str(claim["id"]), owner, submit_method="clipboard")
            crossed_submit_boundary = True
            media_path = Path(str(claimed.get("path") or ""))
            submitted_result = sender.send(media_path, target.title)
            submitted = submitted_result.get("status") == "submitted"
            if submitted:
                deadline = time.monotonic() + 6.0
                while True:
                    refresh_account(account, keys, workdir)
                    after_rows = read_messages(workdir, target.username, limit=100, strict=True)
                    evidence = confirm_media_send(
                        before,
                        after_rows,
                        own_username=account.account.rsplit("_", 1)[0],
                        kinds=("图片", "动画表情"),
                        submitted=True,
                        target_username=target.username,
                    )
                    if evidence.get("status") == "confirmed" or time.monotonic() >= deadline:
                        break
                    time.sleep(0.4)
            if submitted and evidence.get("status") == "confirmed":
                jobs.complete(
                    str(claim["id"]),
                    owner,
                    status="confirmed",
                    reason="new_self_media_message",
                    evidence=evidence,
                )
                ack(job_id, "confirmed")
            elif submitted:
                jobs.complete(
                    str(claim["id"]),
                    owner,
                    status="uncertain",
                    reason=str(evidence.get("reason") or "readback_uncertain"),
                    evidence=evidence,
                )
                ack(
                    job_id,
                    "unconfirmed",
                    str(evidence.get("reason") or "readback_uncertain"),
                )
            else:
                jobs.complete(
                    str(claim["id"]),
                    owner,
                    status="failed",
                    reason="media_not_submitted",
                )
                ack(job_id, "failed", "media_not_submitted")
        except Exception as exc:
            reason = str(getattr(exc, "code", type(exc).__name__))
            if crossed_submit_boundary:
                evidence = {
                    "status": "uncertain",
                    "reason": reason,
                    "matchedMessageIds": [],
                    "bodyLogged": False,
                }
                complete_local(
                    claim,
                    "uncertain",
                    reason,
                    evidence,
                )
                if kernel_claimed:
                    ack(job_id, "unconfirmed", reason)
            else:
                complete_local(claim, "failed", reason)
                if kernel_claimed:
                    ack(job_id, "failed", reason)
                elif reservation is not None:
                    # 领取响应丢失时，下一轮先查内核是否仍为 reserved，绝不盲发。
                    return False
        changed = True
    return changed


def wait_for_account(config: dict) -> tuple[int, Account]:
    """Keep the bridge alive while the managed client waits for login."""
    last_reason = "wechat_not_running"
    while not STOP:
        pids = _wechat_pids()
        if len(pids) == 1:
            accounts = []
            try:
                accounts = find_accounts(configured_db_root(config))
                account = select_account_for_process(accounts, config, pids[0])
            except (OSError, RuntimeError):
                account = None
                last_reason = "account_probe_failed"
            if account is not None and not supervised_login_pending():
                return pids[0], account
            last_reason = "account_not_ready" if accounts else "wechat_login_required"
        elif len(pids) > 1:
            last_reason = "multiple_wechat_processes"
        else:
            last_reason = "wechat_not_running"
        _write_private_json(bridge_ready_file(), {
            "ready": True,
            "state": "waiting-login",
            "bridgeReady": False,
            "pid": os.getpid(),
            "at": time.time(),
            "reason": last_reason,
            "bodyLogged": False,
        })
        time.sleep(2)
    raise RuntimeError("bridge stopped while waiting for login")


def supervised_login_pending() -> bool:
    if '--supervised' not in sys.argv:
        return False
    from types import SimpleNamespace
    from .login import login_status
    try:
        session = SimpleNamespace(status=lambda: SimpleNamespace(state='running'))
        return login_status(session).status != 'logged_in'
    except Exception:
        return True


def run() -> int:
    global _endpoint
    _endpoint = KernelEndpoint.consume(os.environ)
    if os.environ.get("WHALE_DESKTOP_IPC") == "1" and _endpoint is None:
        raise RuntimeError("内核正处于本地 IPC 模式，但未收到本地会话")
    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)
    client = check_client_version()
    config = load_config()
    pid, account = wait_for_account(config)
    _write_private_json(bridge_ready_file(), {
        'ready': True, 'state': 'initializing', 'bridgeReady': False,
        'pid': os.getpid(), 'at': time.time(), 'reason': 'database_initializing',
        'bodyLogged': False,
    })
    token = inbound_token(config)
    if not token:
        raise RuntimeError("gateway_wechat_inbound_token_empty：显式空 token，拒绝调用本地 webhook")
    state_path = bridge_state_file()
    state = load_state(state_path)
    outbox_path = bridge_outbox_file()
    outbox = load_outbox(outbox_path)
    atspi = AtspiWechat()
    control_socket, _control_token = control_paths(
        config.get("linux") if isinstance(config.get("linux"), dict) else {},
        environ=os.environ,
    )
    control = ControlLease(control_socket.with_name("control-lease.json"))
    atspi.control = control
    jobs = UiJobStore()
    sender_enabled = sending_enabled(config)
    keys: dict[str, bytes] = {}
    workdir: Path | None = None
    catalog: ChatCatalog | None = None
    navigator: Navigator | None = None
    permission_code = ""
    memory_disabled = process_memory_disabled(config)
    if memory_disabled:
        # 严格禁止读取微信进程内存，直接进入纯 AT-SPI 无内存模式
        permission_code = "process_memory_disabled"
    else:
        try:
            keys = bridge_snapshot_keys(scan_process_memory(pid, account, marker_only=True))
            if keys:
                if 'session/session.db' not in keys or not message_database_paths(keys):
                    raise RuntimeError('database_required_keys_missing')
                workdir = decrypt_account(account, keys)
        except RuntimeError as exc:
            permission_code = "memory_permission_denied" if "Permission" in str(exc) or "权限" in str(exc) else "database_key_unavailable"
    if workdir is not None:
        try:
            catalog = ChatCatalog.from_workdir(workdir, account=account.account)
            navigator = Navigator(
                catalog,
                adapter=AtspiNavigationAdapter(atspi),
                jobs=jobs,
                control=control,
            )
        except (CatalogError, OSError, ValueError) as exc:
            print(
                f"[bridge] catalog unavailable type={type(exc).__name__} "
                f"reason={getattr(exc, 'code', 'error')}",
                flush=True,
            )
    print(
        f"[bridge] started pid={pid} account={_safe_label(account.account)} "
        f"db={'ready' if workdir else permission_code or 'unavailable'} "
        f"mode={'atspi_only' if memory_disabled else 'db'} send={'enabled' if sender_enabled else 'disabled'}",
        flush=True,
    )
    outbox_cleanup: list[str] = []
    contacts_synced = False
    while not STOP:
        if not _pid_is_wechat(pid):
            raise RuntimeError("微信进程已退出或 PID 已变化；桥接停止，不会重启微信")
        try:
            sender_enabled = sending_enabled(load_config())
        except (OSError, ValueError, TypeError):
            sender_enabled = False
        try:
            atspi_state = atspi.inspect()
        except Exception as exc:
            atspi_state = {'ok': False, 'reason': str(getattr(exc, 'code', type(exc).__name__))}
        atspi_ready = bool(atspi_state.get("ok") and atspi_state.get("sendReady"))
        state_code = permission_code or "database_key_unavailable"
        if workdir:
            state_code = "database_ready"
        elif memory_disabled and atspi_ready:
            state_code = "atspi_only_ready"
        elif not atspi_ready:
            state_code = str(atspi_state.get("reason") or "atspi_unavailable")
        heartbeat_result = {}
        try:
            heartbeat_result = _heartbeat(
                account,
                pid,
                token=token,
                atspi_ready=atspi_ready,
                db_ready=bool(workdir),
                state_code=state_code,
            )
            _write_private_json(bridge_ready_file(), {
                "ready": True,
                "state": "running",
                "bridgeReady": True,
                "pid": os.getpid(),
                "at": time.time(),
                "account": _safe_label(account.account),
                "atspi": atspi_ready,
                "database": bool(workdir),
                "sendEnabled": sender_enabled,
                "controlAutoAllowed": control.auto_allowed(),
                "bodyLogged": False,
            })
            if not control.auto_allowed():
                jobs.pause("manual_control_or_recovery")
            else:
                jobs.resume()
        except Exception as exc:
            code, api_path = failure_diagnostic(exc)
            suffix = f" path={api_path}" if api_path else ""
            print(f"[bridge] heartbeat failed code={code}{suffix}", flush=True)

        if workdir is not None and (
            not contacts_synced
            or heartbeat_result.get("contactsRefresh")
        ):
            try:
                sync_contacts(
                    workdir,
                    account.account,
                    token,
                    refresh_request=int(heartbeat_result.get("contactsRefresh") or 0),
                )
                contacts_synced = True
            except Exception as exc:
                code, api_path = failure_diagnostic(exc)
                suffix = f" path={api_path}" if api_path else ""
                print(f"[bridge] contacts sync failed code={code}{suffix}", flush=True)

        changed = False
        current_chat = str(atspi_state.get("currentChat") or "").strip()
        if memory_disabled and workdir is None and atspi_ready:
            bootstrap_preview = ""
            # 先巡检左侧会话列表，若其他非系统会话出现新增未读且允许自动操作，则切过去响应
            if sender_enabled and control.auto_allowed():
                try:
                    sidebar_adapter = AtspiNavigationAdapter(atspi)
                    parsed_rows = [parse_atspi_sidebar_row(r.name) for r in sidebar_adapter._rows()]
                    switch_title, switch_preview, sb_changed = plan_atspi_sidebar_switch(
                        state, parsed_rows, current_chat
                    )
                    if sb_changed:
                        changed = True
                    if switch_title and sidebar_adapter._activate(switch_title):
                        current_chat = sidebar_adapter.current_title() or switch_title
                        bootstrap_preview = switch_preview
                except Exception as exc:
                    code, api_path = failure_diagnostic(exc)
                    suffix = f" path={api_path}" if api_path else ""
                    print(f"[bridge] atspi sidebar poll failed code={code}{suffix}", flush=True)
            try:
                if process_atspi_current_chat(
                    atspi=atspi,
                    state=state,
                    outbox=outbox,
                    outbox_path=outbox_path,
                    token=token,
                    sender_enabled=sender_enabled,
                    control=control,
                    outbox_cleanup=outbox_cleanup,
                    bootstrap_unread_preview=bootstrap_preview,
                ):
                    changed = True
            except Exception as exc:
                code, api_path = failure_diagnostic(exc)
                suffix = f" path={api_path}" if api_path else ""
                print(
                    f"[bridge] atspi chat loop failed code={code}{suffix}",
                    flush=True,
                )
            if sender_enabled and control.auto_allowed():
                try:
                    if process_due_reminders_atspi(
                        atspi=atspi,
                        token=token,
                        control=control,
                        state=state,
                        current_chat=current_chat,
                    ):
                        changed = True
                except Exception as exc:
                    code, api_path = failure_diagnostic(exc)
                    suffix = f" path={api_path}" if api_path else ""
                    print(f"[bridge] atspi reminder poll failed code={code}{suffix}", flush=True)
                try:
                    if process_sticker_queue_atspi(
                        atspi=atspi,
                        token=token,
                        control=control,
                        current_chat=current_chat,
                    ):
                        changed = True
                except Exception as exc:
                    code, api_path = failure_diagnostic(exc)
                    suffix = f" path={api_path}" if api_path else ""
                    print(f"[bridge] atspi sticker poll failed code={code}{suffix}", flush=True)

        atspi_owns_filehelper = (
            not memory_disabled
            and workdir is None
            and atspi_ready
            and is_filehelper_title(atspi_state.get("currentChat", ""))
        )
        if atspi_owns_filehelper:
            try:
                title, messages = atspi.read_current_messages(ATSPI_TEST_CHAT)
                chat_key = _safe_label(title)
                entry = state["atspi"].get(chat_key)
                planned, next_entry, reset = plan_accessibility_messages(entry, title, messages)
                if reset:
                    state["atspi"][chat_key] = next_entry
                    changed = True
                elif planned:
                    # Accessibility list items have no reliable direction or sender
                    # identity. They are observed for diagnostics only; do not feed
                    # them into the reply pipeline or they can loop on our own sends.
                    state["atspi"][chat_key] = commit_accessibility_message(
                        next_entry, title, messages, int(planned[0]["index"])
                    )
                    changed = True
            except Exception as exc:
                print(
                    f"[bridge] atspi receive failed type={type(exc).__name__} "
                    f"reason={getattr(exc, 'code', 'error')}",
                    flush=True,
                )

        if workdir is not None:
            try:
                if refresh_account(account, keys, workdir):
                    pass
                sessions = read_sessions(workdir, strict=True)
                for session in sessions:
                    username = str(session.get("username") or "")
                    if not username:
                        continue
                    if catalog is None:
                        continue
                    try:
                        target = catalog.resolve_username(username)
                    except CatalogError:
                        continue
                    if db_chat_owned_by_atspi(username, atspi_owns_filehelper):
                        continue
                    messages = read_messages(workdir, username, limit=50, strict=True)
                    entry = _db_entry(state, username)
                    if entry is None:
                        if messages:
                            _commit_db_entry(state, username, messages[-1])
                            changed = True
                        continue
                    for message in messages:
                        message_decision = database_message_decision(
                            entry,
                            message,
                            account.account.rsplit("_", 1)[0],
                        )
                        if message_decision == "stale":
                            continue
                        if message_decision == "skip":
                            _commit_db_entry(state, username, message)
                            entry = _db_entry(state, username)
                            changed = True
                            continue
                        msg_id = str(message.get("msg_id") or "")
                        if not msg_id:
                            continue
                        key = outbox_key("db", msg_id)
                        record = outbox.setdefault("items", {}).get(key)
                        record_decision = outbox_record_decision(record, sender_enabled)
                        # 发送后 6 秒内微信可能还没把已发消息落进可读的数据库快照，
                        # 之前会把这种记录标成 uncertain 并永远卡住游标：后面的新消息
                        # 全部不再处理。这里只做只读的迟到确认，不重发任何 UI 操作。
                        if (
                            record_decision == "blocked"
                            and isinstance(record, dict)
                            and str(record.get("status") or "") == "uncertain"
                        ):
                            late_job = None
                            try:
                                late_job = jobs.create(
                                    target_id=str(record.get("targetId") or target.stable_id),
                                    target_title=str(record.get("targetTitle") or target.title),
                                    bubbles=outbox_reply(record["reply"])["bubbles"],
                                    baseline=record.get("baseline") or {},
                                    idempotency_key=msg_id,
                                )
                                late_status = str(late_job.get("status") or "")
                                if late_status == "uncertain":
                                    late_job = jobs.reconcile_send(
                                        str(late_job["id"]),
                                        target_id=str(record.get("targetId") or target.stable_id),
                                        target_username=username,
                                        own_username=account.account.rsplit("_", 1)[0],
                                        messages=messages,
                                    )
                                    late_status = str(late_job.get("status") or "")
                                if late_status == "confirmed":
                                    has_image = bool(record["reply"].get("sticker"))
                                    set_outbox_status(
                                        outbox, key, "sticker_pending" if has_image else "confirmed"
                                    )
                                    write_outbox(outbox, outbox_path)
                                    record_decision = "sticker" if has_image else "confirmed"
                                    print(
                                        f"[bridge] send late-confirmed msg_id={msg_id}",
                                        flush=True,
                                    )
                                elif (
                                    late_status == "uncertain"
                                    and time.time() - float(late_job.get("updatedAt") or 0) >= 20.0
                                ):
                                    # 一直无法确认的记录不重发；放行后面的新消息，避免一个
                                    # 不确定样本把整个账号的私聊轮询永久卡死。
                                    _commit_db_entry(state, username, message)
                                    entry = _db_entry(state, username)
                                    changed = True
                                    print(
                                        f"[bridge] send uncertain-skipped msg_id={msg_id}",
                                        flush=True,
                                    )
                                    continue
                            except Exception as exc:
                                print(
                                    "[bridge] uncertain reconcile failed "
                                    f"code={getattr(exc, 'code', type(exc).__name__)}",
                                    flush=True,
                                )
                        if record_decision == "blocked":
                            break
                        if record_decision == "confirmed":
                            _commit_db_entry(state, username, message)
                            entry = _db_entry(state, username)
                            outbox_cleanup.append(key)
                            changed = True
                            continue
                        if record_decision == "new":
                            title = target.title
                            parsed = parse_group_content(
                                message.get("content"),
                                str(message.get("sender_username") or ""),
                            )
                            sender = (
                                str(message.get("sender_username") or "")
                                or parsed.sender_username
                                or "unknown"
                            )
                            payload = {
                                "chat_id": username,
                                "chat_type": target.chat_type,
                                "user_id": sender,
                                "senderId": sender,
                                "sender_id": sender,
                                "senderName": sender,
                                "nickname": sender,
                                "text": friendly_message_text(message),
                                "msg_id": msg_id,
                                "chat_title": title,
                                "local": True,
                            }
                            result = _post("/webhook/wechat", payload, token=token)
                            if result.get("ok") is not True:
                                raise RuntimeError("webhook business failure")
                            if result.get("action") == "reply" and (result.get("reply") or result.get("stickerOnly")):
                                key = put_outbox(
                                    outbox,
                                    source="db",
                                    msg_id=msg_id,
                                    target=title,
                                    result=result,
                                    status="pending",
                                    target_id=target.stable_id,
                                    target_title=title,
                                )
                                write_outbox(outbox, outbox_path)
                                record = outbox["items"][key]
                            if not isinstance(record, dict):
                                _commit_db_entry(state, username, message)
                                entry = _db_entry(state, username)
                                changed = True
                                continue
                            record_decision = outbox_record_decision(record, sender_enabled)
                        if record_decision == "defer":
                            break
                        if record_decision == "blocked":
                            break
                        if record_decision == "send":
                            if not control.auto_allowed():
                                jobs.pause("manual_control_or_recovery")
                                break
                            target_id = str(record.get("targetId") or target.stable_id)
                            target_title = target.title
                            if target_id != target.stable_id:
                                set_outbox_status(outbox, key, "uncertain")
                                write_outbox(outbox, outbox_path)
                                break
                            if navigator is None:
                                break
                            before_rows = read_messages(workdir, username, limit=100, strict=True)
                            before = message_baseline(before_rows)
                            record["targetId"] = target_id
                            record["targetTitle"] = target_title
                            record["baseline"] = {
                                "cursor": list(before.cursor),
                                "messageKeys": sorted(before.message_keys),
                            }
                            owner = f"bridge:{os.getpid()}"
                            ui_job = jobs.create(
                                target_id=target_id,
                                target_title=target_title,
                                bubbles=outbox_reply(record["reply"])["bubbles"],
                                baseline=record["baseline"],
                                idempotency_key=msg_id,
                            )
                            try:
                                ui_job = jobs.claim(
                                    str(ui_job["id"]),
                                    owner,
                                    ttl_seconds=300,
                                )
                                ui_job = jobs.mark_sending(
                                    str(ui_job["id"]),
                                    owner,
                                    submit_method="atspi",
                                )
                            except UiJobError as exc:
                                if exc.code == "job_uncertain":
                                    set_outbox_status(outbox, key, "uncertain")
                                    write_outbox(outbox, outbox_path)
                                break
                            set_outbox_status(outbox, key, "sending")
                            write_outbox(outbox, outbox_path)
                            try:
                                if not control.auto_allowed():
                                    raise AtspiBridgeError('manual_control_active', 'automatic UI writes are paused')
                                navigator.select(target_id)
                            except (AtspiBridgeError, CatalogError) as exc:
                                jobs.complete(
                                    str(ui_job["id"]),
                                    owner,
                                    status="failed",
                                    reason=str(getattr(exc, "code", "navigation_failed")),
                                )
                                set_outbox_status(outbox, key, "pending")
                                write_outbox(outbox, outbox_path)
                                print(
                                    f"[bridge] send preflight failed code={getattr(exc, 'code', 'navigation_failed')}",
                                    flush=True,
                                )
                                break
                            status = _send_reply(atspi, target_title, record["reply"])
                            submitted = status in {"sent", "uncertain"}
                            if not submitted:
                                jobs.complete(
                                    str(ui_job["id"]),
                                    owner,
                                    status="failed",
                                    reason=str(status),
                                )
                                set_outbox_status(outbox, key, "pending")
                                write_outbox(outbox, outbox_path)
                                break
                            deadline = time.monotonic() + 6.0
                            evidence = {}
                            while True:
                                try:
                                    refresh_account(account, keys, workdir)
                                    after_rows = read_messages(
                                        workdir,
                                        username,
                                        limit=100,
                                        strict=True,
                                    )
                                    evidence = confirm_send(
                                        before,
                                        after_rows,
                                        own_username=account.account.rsplit("_", 1)[0],
                                        bubbles=outbox_reply(record["reply"])["bubbles"],
                                        submitted=True,
                                        target_username=username,
                                    )
                                except Exception as exc:
                                    evidence = {
                                        "status": "uncertain",
                                        "reason": f"readback_failed:{type(exc).__name__}",
                                        "matchedMessageIds": [],
                                        "bodyLogged": False,
                                    }
                                if evidence.get("status") == "confirmed":
                                    break
                                if time.monotonic() >= deadline:
                                    break
                                time.sleep(0.4)
                            if evidence.get("status") != "confirmed":
                                jobs.complete(
                                    str(ui_job["id"]),
                                    owner,
                                    status="uncertain",
                                    reason=str(evidence.get("reason") or "readback"),
                                    evidence=evidence,
                                )
                                set_outbox_status(outbox, key, "uncertain")
                                write_outbox(outbox, outbox_path)
                                print(
                                    f"[bridge] send uncertain reason={evidence.get('reason', 'readback')}",
                                    flush=True,
                                )
                                break
                            jobs.complete(
                                str(ui_job["id"]),
                                owner,
                                status="confirmed",
                                reason=str(evidence.get("reason") or "confirmed"),
                                evidence=evidence,
                            )
                            # 先持久化文字已确认，图片故障或重启都不能重复发送文字。
                            has_image = bool(record["reply"].get("sticker"))
                            set_outbox_status(outbox, key, "sticker_pending" if has_image else "confirmed")
                            write_outbox(outbox, outbox_path)
                            record_decision = outbox_record_decision(record, sender_enabled)
                        if record_decision == "sticker":
                            reservation = record["reply"].get("sticker")
                            if not reservation or record.get("targetId") != target.stable_id or (
                                reservation.get("chatUsername") != username
                            ):
                                set_outbox_status(outbox, key, "uncertain")
                                write_outbox(outbox, outbox_path)
                                break
                            if navigator is None or not atspi_ready or not process_sticker_queue(
                                atspi=atspi, navigator=navigator, catalog=catalog, workdir=workdir,
                                account=account, keys=keys, token=token, jobs=jobs, control=control,
                                reservation=reservation, target_id=target.stable_id,
                            ):
                                break
                            set_outbox_status(outbox, key, "sticker_finished")
                            write_outbox(outbox, outbox_path)
                        _commit_db_entry(state, username, message)
                        entry = _db_entry(state, username)
                        outbox_cleanup.append(key)
                        changed = True
            except Exception as exc:
                code, api_path = failure_diagnostic(exc)
                suffix = f" path={api_path}" if api_path else ""
                print(f"[bridge] database poll failed code={code}{suffix}", flush=True)

        if (
            workdir is not None
            and catalog is not None
            and navigator is not None
            and sender_enabled
            and atspi_ready
            and control.auto_allowed()
        ):
            try:
                if process_due_reminders(
                    atspi=atspi,
                    navigator=navigator,
                    catalog=catalog,
                    workdir=workdir,
                    account=account,
                    keys=keys,
                    token=token,
                    jobs=jobs,
                    control=control,
                ):
                    changed = True
            except Exception as exc:
                code, api_path = failure_diagnostic(exc)
                suffix = f" path={api_path}" if api_path else ""
                print(f"[bridge] reminder poll failed code={code}{suffix}", flush=True)

        if (
            workdir is not None
            and catalog is not None
            and navigator is not None
            and sender_enabled
            and atspi_ready
            and control.auto_allowed()
        ):
            try:
                if process_sticker_queue(
                    atspi=atspi,
                    navigator=navigator,
                    catalog=catalog,
                    workdir=workdir,
                    account=account,
                    keys=keys,
                    token=token,
                    jobs=jobs,
                    control=control,
                ):
                    changed = True
            except Exception as exc:
                code, api_path = failure_diagnostic(exc)
                suffix = f" path={api_path}" if api_path else ""
                print(f"[bridge] sticker poll failed code={code}{suffix}", flush=True)

        if changed:
            try:
                write_state(state, state_path)
                if outbox_cleanup:
                    for key in outbox_cleanup:
                        remove_outbox_item(outbox, key)
                    write_outbox(outbox, outbox_path)
                    outbox_cleanup.clear()
            except OSError as exc:
                code, _api_path = failure_diagnostic(exc)
                print(f"[bridge] state/outbox write failed code={code}", flush=True)
        time.sleep(2)
    return 0
