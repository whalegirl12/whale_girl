"""AT-SPI access for the Linux WeChat desktop client.

The WeChat Qt tree exposes several editable ``text`` nodes. Most are search
boxes; the composer is distinguished by its conversation name and by sharing a
nearby toolbar send button with a message list. Sending is refused unless that
whole structure is present and the requested conversation is already open.
"""

from __future__ import annotations

import hashlib
import time
from dataclasses import dataclass
from typing import Any, Iterable, Optional

from .runtime_control import automatic_ui_write

SEARCH_NAMES = {"search", "find", "搜索", "搜一搜"}
SEND_NAMES = {"send", "发送"}
CLICK_ACTION_NAMES = {"click", "press", "activate", "invoke", "default"}
EDITABLE_ROLES = {"entry", "text", "document text", "paragraph"}
MAX_TREE_DEPTH = 40
FILEHELPER_TITLES = frozenset({'文件传输助手', 'file transfer', 'file transfer assistant'})


class AtspiBridgeError(RuntimeError):
    """A stable, user-reportable AT-SPI refusal."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


@dataclass(frozen=True)
class NodeRef:
    path: tuple[int, ...]
    node: Any
    role: str
    name: str


@dataclass(frozen=True)
class UiNodes:
    application: Any
    input_node: Any
    send_button: Any
    message_list: Optional[Any] = None
    title: str = ""
    editor_path: tuple[int, ...] = ()
    send_path: tuple[int, ...] = ()
    message_list_path: tuple[int, ...] = ()
    search_inputs: tuple[NodeRef, ...] = ()
    messages: tuple[str, ...] = ()
    frame_bounds: tuple[int, int, int, int] = ()
    editor_bounds: tuple[int, int, int, int] = ()
    send_bounds: tuple[int, int, int, int] = ()


@dataclass(frozen=True)
class SendResult:
    status: str
    reason: str
    target: str


def _walk(node: Any, path: tuple[int, ...] = (), depth: int = 0) -> Iterable[NodeRef]:
    if node is None or depth > MAX_TREE_DEPTH:
        return
    yield NodeRef(path=path, node=node, role=_role(node), name=_name(node))
    try:
        count = int(node.get_child_count())
    except Exception:
        return
    for index in range(max(0, count)):
        try:
            child = node.get_child_at_index(index)
        except Exception:
            continue
        yield from _walk(child, path + (index,), depth + 1)


def _role(node: Any) -> str:
    try:
        role = str(node.get_role_name() or "").strip().lower()
        # Newer AT-SPI names PUSH_BUTTON "button"; keep one internal name.
        return "push button" if role == "button" else role
    except Exception:
        return ""


def _name(node: Any) -> str:
    try:
        return str(node.get_name() or "")
    except Exception:
        return ""


def _editable(node: Any):
    try:
        return node.get_editable_text_iface()
    except Exception:
        return None


def _text(node: Any):
    try:
        return node.get_text_iface()
    except Exception:
        return None


def _action(node: Any):
    try:
        return node.get_action_iface()
    except Exception:
        return None


def _action_count(node: Any) -> int:
    action = _action(node)
    if action is None:
        return 0
    try:
        return max(0, int(action.get_n_actions()))
    except Exception:
        return 0


def _action_names(node: Any) -> tuple[str, ...]:
    action = _action(node)
    if action is None:
        return ()
    names = []
    for index in range(_action_count(node)):
        try:
            names.append(str(action.get_action_name(index) or "").strip())
        except Exception:
            names.append("")
    return tuple(names)


def _click_action_index(node: Any) -> Optional[int]:
    for index, name in enumerate(_action_names(node)):
        normalized = " ".join(name.casefold().split())
        if normalized in CLICK_ACTION_NAMES:
            return index
    return None


def _mouse_click(bounds: tuple[int, int, int, int]) -> bool:
    x, y, width, height = bounds
    if width <= 0 or height <= 0:
        return False
    import gi

    gi.require_version("Atspi", "2.0")
    from gi.repository import Atspi

    return bool(Atspi.generate_mouse_event(x + width // 2, y + height // 2, "b1c"))


def _bounds(node: Any, coord_type: Any = None) -> tuple[int, int, int, int]:
    try:
        if coord_type is None:
            import gi

            gi.require_version("Atspi", "2.0")
            from gi.repository import Atspi

            coord_type = Atspi.CoordType.SCREEN
        extents = node.get_component_iface().get_extents(coord_type)
        return (int(extents.x), int(extents.y), int(extents.width), int(extents.height))
    except Exception:
        return ()


def _inside(inner: tuple[int, int, int, int], outer: tuple[int, int, int, int]) -> bool:
    if len(inner) != 4 or len(outer) != 4:
        return False
    ix, iy, iw, ih = inner
    ox, oy, ow, oh = outer
    if iw <= 0 or ih <= 0 or ow <= 0 or oh <= 0:
        return False
    return ix >= ox and iy >= oy and ix + iw <= ox + ow and iy + ih <= oy + oh


def _application_frame(app: Any) -> tuple[Any, tuple[int, int, int, int]]:
    try:
        count = int(app.get_child_count())
    except Exception:
        count = 0
    for index in range(max(0, count)):
        try:
            child = app.get_child_at_index(index)
        except Exception:
            continue
        if _role(child) == "frame":
            bounds = _bounds(child)
            if bounds:
                return child, bounds
    raise AtspiBridgeError("window_bounds_unavailable", "AT-SPI 无法读取微信主窗几何范围")


def _char_count(node: Any) -> int:
    text = _text(node)
    if text is None:
        return 0
    try:
        return max(0, int(text.get_character_count()))
    except Exception:
        return 0


def _text_value(node: Any) -> str:
    text = _text(node)
    if text is None:
        return ""
    try:
        import gi

        gi.require_version("Atspi", "2.0")
        from gi.repository import Atspi

        count = max(0, int(text.get_character_count()))
        return str(Atspi.Text.get_text(node, 0, count) or "")
    except Exception:
        pass
    try:
        count = max(0, int(text.get_character_count()))
        return str(text.get_text(0, count) or "")
    except Exception:
        return ""


def _clear(node: Any) -> bool:
    return _char_count(node) == 0 and not _text_value(node).strip()


def _wait_text(node: Any, expected: str, timeout: float) -> bool:
    deadline = time.monotonic() + max(0.0, float(timeout))
    while True:
        if _text_value(node) == expected:
            return True
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.05)


def _wait_clear(node: Any, timeout: float) -> bool:
    deadline = time.monotonic() + max(0.0, float(timeout))
    while True:
        if _clear(node):
            return True
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.05)


def _common_prefix(left: tuple[int, ...], right: tuple[int, ...]) -> tuple[int, ...]:
    limit = min(len(left), len(right))
    index = 0
    while index < limit and left[index] == right[index]:
        index += 1
    return left[:index]


def _distance(left: tuple[int, ...], right: tuple[int, ...]) -> int:
    common = _common_prefix(left, right)
    return len(left) + len(right) - 2 * len(common)


def _is_descendant(path: tuple[int, ...], parent: tuple[int, ...]) -> bool:
    return len(path) > len(parent) and path[:len(parent)] == parent


def _has_role(node: Any, role: str) -> bool:
    return any(item.role == role for item in _walk(node))


def _normalize_title(value: str) -> str:
    return " ".join(str(value or "").split()).casefold()


def _editor_title(item: NodeRef, nodes: list[NodeRef]) -> str:
    name = item.name.strip()
    suffix = ' 按住 Ctrl + Super 使用语音输入文字'
    if name.endswith(suffix):
        title = name[:-len(suffix)]
        if title and any(node.role == 'label' and node.name.strip() == title for node in nodes):
            return title
    return name


def is_filehelper_title(value: str) -> bool:
    return _normalize_title(value) in FILEHELPER_TITLES


def chat_titles_match(actual: str, expected: str) -> bool:
    return _normalize_title(actual) == _normalize_title(expected) or (
        is_filehelper_title(actual) and is_filehelper_title(expected)
    )


def _candidate_message_list(
    nodes: list[NodeRef],
    editor_bounds: tuple[int, int, int, int],
    title_bounds: tuple[int, int, int, int],
    frame_bounds: tuple[int, int, int, int],
) -> Optional[NodeRef]:
    lists: list[tuple[tuple[int, int, int], NodeRef]] = []
    for item in nodes:
        if item.role != "list" or not item.path:
            continue
        bounds = _bounds(item.node)
        if not _inside(bounds, frame_bounds):
            continue
        x, y, width, height = bounds
        ex, ey, ew, _ = editor_bounds
        overlap = max(0, min(x + width, ex + ew) - max(x, ex))
        if overlap < max(40, min(width, ew) // 2):
            continue
        if y + height > ey + 4:
            continue
        if title_bounds and y < title_bounds[1] + title_bounds[3] - 4:
            continue
        area = width * height
        vertical_gap = max(0, ey - (y + height))
        lists.append(((overlap, area, -vertical_gap), item))
    if not lists:
        return None
    return max(lists, key=lambda pair: pair[0])[1]


def _title_bounds(
    nodes: list[NodeRef],
    title: str,
    frame_bounds: tuple[int, int, int, int],
    editor_bounds: tuple[int, int, int, int],
) -> tuple[int, int, int, int]:
    wanted = _normalize_title(title)
    choices = []
    for item in nodes:
        if item.role != "label" or _normalize_title(item.name) != wanted:
            continue
        bounds = _bounds(item.node)
        if not _inside(bounds, frame_bounds):
            continue
        if bounds[1] + bounds[3] > editor_bounds[1]:
            continue
        choices.append(bounds)
    return max(choices, key=lambda value: value[1]) if choices else ()


def _message_names(nodes: list[NodeRef], message_list: Optional[NodeRef]) -> tuple[str, ...]:
    if message_list is None:
        return ()
    return tuple(
        item.name.strip()
        for item in nodes
        if item.role == "list item"
        and _is_descendant(item.path, message_list.path)
        and item.name.strip()
    )


def inspect_wechat_tree(app: Any, expected_chat: str = "") -> UiNodes:
    """Return the verified main-chat structure or raise AtspiBridgeError."""
    nodes = list(_walk(app))
    by_path = {item.path: item for item in nodes}
    _, frame_bounds = _application_frame(app)
    search_inputs = tuple(
        item for item in nodes
        if item.role in EDITABLE_ROLES
        and _editable(item.node) is not None
        and _normalize_title(item.name) in SEARCH_NAMES
    )
    editors = [
        item for item in nodes
        if item.role in EDITABLE_ROLES
        and _editable(item.node) is not None
        and item.name.strip()
        and _normalize_title(item.name) not in SEARCH_NAMES
    ]
    sends = [
        item for item in nodes
        if item.role == "push button"
        and _normalize_title(item.name) in SEND_NAMES
        and _action_count(item.node) > 0
    ]
    wanted = _normalize_title(expected_chat)
    if wanted:
        editors = [item for item in editors if chat_titles_match(_editor_title(item, nodes), expected_chat)]

    candidates: list[
        tuple[
            tuple[int, int],
            NodeRef,
            NodeRef,
            NodeRef,
            tuple[str, ...],
            tuple[int, int, int, int],
            tuple[int, int, int, int],
        ]
    ] = []
    for editor in editors:
        for send in sends:
            editor_bounds = _bounds(editor.node)
            send_bounds = _bounds(send.node)
            if not _inside(editor_bounds, frame_bounds) or not _inside(send_bounds, frame_bounds):
                continue
            title_bounds = _title_bounds(nodes, _editor_title(editor, nodes), frame_bounds, editor_bounds)
            lca_path = _common_prefix(editor.path, send.path)
            if not lca_path:
                continue
            send_distance = _distance(editor.path, send.path)
            if send_distance > 8:
                continue
            lca = by_path.get(lca_path)
            if lca is None or not _has_role(lca.node, "tool bar"):
                continue
            message_list = _candidate_message_list(
                nodes, editor_bounds, title_bounds, frame_bounds
            )
            if message_list is None:
                continue
            messages = _message_names(nodes, message_list)
            shared = len(_common_prefix(message_list.path, editor.path))
            candidates.append(((shared, -send_distance), editor, send, message_list, messages, editor_bounds, send_bounds))

    if not candidates:
        if wanted and not editors:
            current = infer_current_chat(app)
            suffix = f"；当前为「{current}」" if current else ""
            raise AtspiBridgeError("target_mismatch", "目标会话未处于当前主聊天视图" + suffix)
        raise AtspiBridgeError("chat_view_not_ready", "AT-SPI 未找到可信的主聊天编辑框、发送按钮和消息列表")
    best_score = max(item[0] for item in candidates)
    best = [item for item in candidates if item[0] == best_score]
    if len(best) > 1:
        unique = {(item[1].path, item[2].path, item[3].path) for item in best}
        if len(unique) > 1:
            raise AtspiBridgeError("ambiguous_chat_view", "AT-SPI 同时发现多个可信聊天视图，拒绝选择")
    _, editor, send, message_list, messages, editor_bounds, send_bounds = best[0]
    return UiNodes(
        application=app,
        input_node=editor.node,
        send_button=send.node,
        message_list=message_list.node,
        title=_editor_title(editor, nodes),
        editor_path=editor.path,
        send_path=send.path,
        message_list_path=message_list.path,
        search_inputs=search_inputs,
        messages=messages,
        frame_bounds=frame_bounds,
        editor_bounds=editor_bounds,
        send_bounds=send_bounds,
    )


def find_wechat_nodes(app: Any, expected_chat: str = "") -> UiNodes:
    """Compatibility wrapper used by callers that only need the composer pair."""
    return inspect_wechat_tree(app, expected_chat)


def infer_current_chat(app: Any) -> str:
    nodes = list(_walk(app))
    editors = [
        item for item in nodes
        if item.role in EDITABLE_ROLES
        and _editable(item.node) is not None
        and item.name.strip()
        and _normalize_title(item.name) not in SEARCH_NAMES
    ]
    titles = {_editor_title(item, nodes) for item in editors}
    return next(iter(titles)) if len(titles) == 1 else ""


def message_fingerprint(messages: Iterable[str]) -> str:
    digest = hashlib.sha256()
    for message in messages:
        raw = str(message or "").strip().encode("utf-8")
        digest.update(len(raw).to_bytes(8, "big"))
        digest.update(raw)
    return digest.hexdigest()


class AtspiWechat:
    def __init__(self, desktop: Any = None, *, control=None):
        self._desktop_override = desktop
        self.control = control
        self._auxiliary_applications = ()

    def _desktop(self):
        if self._desktop_override is not None:
            return self._desktop_override
        import gi

        gi.require_version("Atspi", "2.0")
        from gi.repository import Atspi

        return Atspi.get_desktop(0)

    def find_application(self):
        desktop = self._desktop()
        try:
            count = int(desktop.get_child_count())
        except Exception as exc:
            raise AtspiBridgeError("accessibility_unavailable", f"AT-SPI 桌面不可用：{type(exc).__name__}") from exc
        matches = []
        auxiliary = []
        for index in range(count):
            try:
                app = desktop.get_child_at_index(index)
            except Exception:
                continue
            label = _name(app).casefold()
            # WeChat's embedded browser registers its own WeChatAppEx AT-SPI
            # application; it is not another desktop client.
            if label in {"wechatappex.bin", "wechatappex"}:
                auxiliary.append(app)
                continue
            if "wechat" in label or "微信" in label or "weixin" in label:
                matches.append(app)
        self._auxiliary_applications = tuple(auxiliary)
        if not matches:
            raise AtspiBridgeError("application_missing", "AT-SPI 找不到已登录的 Linux 微信主窗口")
        if len(matches) > 1:
            raise AtspiBridgeError("application_ambiguous", "AT-SPI 发现多个微信应用，拒绝选择")
        return matches[0]

    def nodes(self, expected_chat: str = "") -> UiNodes:
        return inspect_wechat_tree(self.find_application(), expected_chat)

    def release_notice_status(self) -> dict[str, Any]:
        """Inspect only positively identified version-note popups; never press Escape."""
        application = self.find_application()
        from .login import _visible

        hits = []
        signatures = ("更新说明", "版本说明", "新功能介绍", "release notes", "what's new")
        for app in (application, *self._auxiliary_applications):
            for item in _walk(app):
                if item.role not in {"frame", "window", "dialog", "alert"} or not item.name.strip():
                    continue
                title = item.name.strip().casefold()
                if any(signature in title for signature in signatures):
                    hits.append(item)
        if len(hits) > 1:
            return {"status": "ambiguous", "dismissed": False}
        if not hits:
            return {"status": "absent", "dismissed": False}
        notice = hits[0]
        descendants = list(_walk(notice.node))
        close = [item for item in descendants if item.role == "push button"
                 and item.name.strip().casefold() in {"关闭", "close"}
                 and _visible(item.node) and _inside(_bounds(item.node), _bounds(notice.node))]
        if len(close) != 1:
            return {"status": "unrecognized", "dismissed": False}
        # Recognition is read-only. A safe, atomic dismiss needs an observed
        # real notice and component-specific close verification before wiring a writer.
        return {"status": "recognized", "dismissed": False}

    def inspect(self, expected_chat: str = "") -> dict:
        try:
            nodes = self.nodes(expected_chat)
            return {
                "ok": True,
                "ready": True,
                "sendReady": True,
                "receiveReady": bool(nodes.messages),
                "reason": "ready" if nodes.messages else "empty_history",
                "currentChat": nodes.title,
                "editorPath": list(nodes.editor_path),
                "sendPath": list(nodes.send_path),
                "messageListPath": list(nodes.message_list_path),
                "editorEmpty": _clear(nodes.input_node),
                "sendActions": _action_count(nodes.send_button),
                "sendActionNames": list(_action_names(nodes.send_button)),
                "messageCount": len(nodes.messages),
                "messageFingerprint": message_fingerprint(nodes.messages),
                "searchInputs": len(nodes.search_inputs),
                "frameBounds": list(nodes.frame_bounds),
                "editorBounds": list(nodes.editor_bounds),
                "sendBounds": list(nodes.send_bounds),
            }
        except AtspiBridgeError as exc:
            return {
                "ok": False,
                "ready": False,
                "reason": exc.code,
                "error": str(exc),
            }

    def read_current_messages(self, expected_chat: str = "") -> tuple[str, tuple[str, ...]]:
        nodes = self.nodes(expected_chat)
        return nodes.title, nodes.messages

    def _prepare_mouse_submit(
        self,
        nodes: UiNodes,
        wanted: str,
        payload: str,
    ) -> tuple[UiNodes, tuple[int, int, int, int]]:
        from .x11 import X11WindowController, X11WindowError, map_atspi_bounds

        try:
            pid = int(nodes.application.get_process_id())
        except Exception as exc:
            raise AtspiBridgeError("window_pid_unavailable", "无法取得微信 PID，拒绝鼠标点击") from exc
        controller = X11WindowController()
        try:
            window = controller.find_main_window(pid, nodes.title)
            window = controller.activate(window)
            fresh = self.nodes(wanted)
            if fresh.title != nodes.title or _text_value(fresh.input_node) != payload:
                raise AtspiBridgeError("foreground_target_changed", "激活微信后会话或草稿发生变化，拒绝点击")
            controller.assert_foreground(window)
            physical = map_atspi_bounds(
                fresh.frame_bounds,
                fresh.send_bounds,
                window.bounds,
            )
            return fresh, physical
        except X11WindowError as exc:
            raise AtspiBridgeError(exc.code, str(exc)) from exc

    @automatic_ui_write
    def clear_exact_text(
        self,
        text: str,
        target: str,
        *,
        verify_timeout: float = 2.0,
    ) -> str:
        expected = str(text or "")
        wanted = str(target or "").strip()
        if not wanted or not expected:
            raise AtspiBridgeError("target_and_text_required", "精确清理必须同时指定会话与正文")
        nodes = self.nodes(wanted)
        actual = _text_value(nodes.input_node)
        if _clear(nodes.input_node):
            return "already_clear"
        if actual != expected:
            raise AtspiBridgeError("draft_mismatch", "当前草稿与允许清理的正文不完全一致，拒绝清理")
        editable = _editable(nodes.input_node)
        if editable is None:
            raise AtspiBridgeError("editor_unavailable", "微信输入框不支持 AT-SPI 写入")
        editable.set_text_contents("")
        if not _wait_clear(nodes.input_node, verify_timeout):
            raise AtspiBridgeError("clear_not_verified", "精确清理后输入框未清空")
        return "cleared"

    @automatic_ui_write
    def send_text(
        self,
        text: str,
        target: str,
        *,
        dry_run: bool = False,
        resume_existing: bool = False,
        submit_method: str = "auto",
        verify_timeout: float = 2.0,
    ) -> SendResult:
        payload = str(text or "").strip()
        wanted = str(target or "").strip()
        if not wanted:
            raise AtspiBridgeError("target_required", "发送必须明确指定当前会话标题")
        if not payload:
            raise AtspiBridgeError("empty_text", "消息正文不能为空")
        nodes = self.nodes(wanted)
        editable = _editable(nodes.input_node)
        if editable is None:
            raise AtspiBridgeError("editor_unavailable", "微信输入框不支持 AT-SPI 写入")
        existing = _text_value(nodes.input_node)
        existing_empty = _clear(nodes.input_node)
        if not existing_empty and not (resume_existing and existing == payload):
            raise AtspiBridgeError("draft_present", "当前输入框已有草稿，拒绝覆盖、续发或清空")
        action = _action(nodes.send_button)
        if action is None or _action_count(nodes.send_button) < 1:
            raise AtspiBridgeError("send_unavailable", "微信发送按钮不支持 AT-SPI 动作")
        method = str(submit_method or "auto").strip().lower()
        if method not in {"auto", "action", "mouse"}:
            raise AtspiBridgeError("submit_method_invalid", "提交方式只支持 auto、action 或 mouse")
        click_index = _click_action_index(nodes.send_button)
        if method == "action" and click_index is None:
            raise AtspiBridgeError("send_action_unavailable", "发送按钮没有 click/press 语义动作，拒绝调用 SetFocus")
        selected_method = method
        if method == "auto":
            selected_method = "action" if click_index is not None else "mouse"
        if dry_run:
            return SendResult(status="ready", reason=f"dry_run:{selected_method}", target=wanted)
        if selected_method == "mouse":
            # Prove the desktop target before changing the user's composer;
            # validate it again after typing because activation can change it.
            nodes, _ = self._prepare_mouse_submit(nodes, wanted, existing)
            editable = _editable(nodes.input_node)
            if editable is None:
                raise AtspiBridgeError("editor_unavailable", "微信输入框不支持 AT-SPI 写入")
        if existing_empty:
            editable.set_text_contents(payload)
            if not _wait_text(nodes.input_node, payload, verify_timeout):
                raise AtspiBridgeError("draft_not_verified", "AT-SPI 写入后无法确认输入框内容，未发送")
        active_nodes = nodes
        if selected_method == "action":
            accepted = action.do_action(click_index)
        else:
            active_nodes, click_bounds = self._prepare_mouse_submit(nodes, wanted, payload)
            accepted = _mouse_click(click_bounds)
        if accepted is False:
            return SendResult(status="not_sent", reason=f"{selected_method}_rejected", target=wanted)
        if _wait_clear(active_nodes.input_node, verify_timeout):
            return SendResult(status="sent", reason="composer_cleared", target=wanted)
        return SendResult(status="uncertain", reason="composer_not_clear", target=wanted)
