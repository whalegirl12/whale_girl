"""Native Moments publishing in the same single writer as chat delivery."""
import hashlib
from pathlib import Path
from .paths import data_home
import subprocess
import time

from .atspi import (_action, _bounds, _clear, _click_action_index, _editable,
                    _text_value, _wait_text, _walk)

FRAMES = {"朋友圈", "Moments"}
POST = {"发表", "Post"}
MENU = {"发表文字", "发表文字动态", "Post Text"}


def unique(nodes, role, names):
    matches = [r.node for r in nodes if r.role == role and r.name in names]
    if len(matches) != 1:
        raise ValueError("ambiguous_control")
    return matches[0]


def wait_for(find):
    end = time.monotonic() + 2
    while True:
        try:
            return find()
        except ValueError:
            if time.monotonic() >= end:
                raise
            time.sleep(.12)


def click(node):
    index = _click_action_index(node)
    if index is None or not _action(node).do_action(index):
        raise ValueError("action_failed")


def editors(frame):
    return [r.node for r in _walk(frame) if r.role in ("text", "entry")
            and _editable(r.node) is not None]


def timeline(app):
    tree = list(_walk(app))
    if not any(r.role == "frame" and r.name in FRAMES for r in tree):
        click(unique(tree, "push button", FRAMES))
    frame = wait_for(lambda: unique(_walk(app), "frame", FRAMES))
    if editors(frame):
        raise ValueError("existing_draft")
    return frame


def choose_image(app, filename, post):
    root = (data_home() / "moments" / "post-images").resolve(strict=True)
    path = Path(filename).resolve(strict=True)
    if (not path.is_relative_to(root) or path.suffix.lower() not in {".png", ".jpg", ".jpeg"}
            or not path.is_file() or path.stat().st_size > 8 * 1024 * 1024):
        raise ValueError("invalid_asset")

    def dialogs():
        return [r.node for r in _walk(app) if r.role in {"dialog", "frame", "file chooser"}
                and r.name in {"Open", "Open File", "Select File", "打开", "选择文件", "选择图片"}]

    def picker():
        windows = dialogs()
        if len(windows) != 1:
            raise ValueError("picker_missing")
        return windows[0]

    if dialogs():
        raise ValueError("picker_busy")
    click(post)
    window = wait_for(picker)
    field = unique(_walk(window), "text", {"File name:", "文件名:", "文件名：", "文件名(N):"})
    if not _clear(field):
        raise ValueError("picker_busy")
    _editable(field).set_text_contents(str(path))
    if not _wait_text(field, str(path), 1) or picker() != window:
        raise ValueError("picker_changed")
    click(unique(_walk(window), "push button", {"Open", "打开", "打开(O)", "打开(&O)"}))


def prepare(app, text, image=None):
    frame = timeline(app)
    post = unique(_walk(frame), "push button", POST)
    if image:
        choose_image(app, image, post)
    else:
        x, y, w, h = _bounds(post)
        if min(x, y) < 0 or min(w, h) <= 0:
            raise ValueError("hidden_button")
        # WeChat offers text-only publishing through the Post context menu.
        subprocess.run(["xdotool", "mousemove", str(x + w // 2), str(y + h // 2),
                        "click", "3"], check=True, timeout=3)
        click(wait_for(lambda: unique(_walk(app), "menu item", MENU)))

    def composer():
        if unique(_walk(app), "frame", FRAMES) != frame:
            raise ValueError("window_changed")
        fields = editors(frame)
        if len(fields) != 1:
            raise ValueError("ambiguous_editor")
        # Scope the submit button to the editor's closest container with Cancel.
        nodes = list(_walk(frame))
        path = next(r.path for r in nodes if r.node == fields[0])
        for depth in range(len(path) - 1, -1, -1):
            group = [r for r in nodes if r.path[:depth] == path[:depth]]
            if any(r.role == "push button" and r.name in {"Cancel", "取消"} for r in group):
                return fields[0], unique(group, "push button", POST)
        raise ValueError("missing_composer")

    field, submit = wait_for(composer)
    if not _clear(field):
        raise ValueError("existing_draft")
    _editable(field).set_text_contents(text)
    if not _wait_text(field, text, 1):
        raise ValueError("draft_mismatch")

    def submit_once():
        if composer() != (field, submit) or _text_value(field) != text:
            raise ValueError("editor_changed")
        click(submit)

    return submit_once


def poll(post, account, atspi, control, pid, active):
    identity = {"account": account}
    job = post("/api/moments/claim", identity.copy()).get("job")
    if not job:
        return
    identity["id"] = job["id"]
    if job.get("action") != "publish":
        return handle_feed(job, identity, post, atspi, control, pid, active)
    result = dict(identity, publishStatus="failed", error="unsupported")

    def allowed():
        return (active() and post("/api/moments/publish-gate", identity).get("allowed") is True)

    try:
        query = job["query"]
        text = query.get("text")
        if isinstance(text, str) and text.strip():
            result["error"] = "permission_denied"
            with control.automatic_write():
                app = atspi.find_application()
                if app.get_process_id() == pid and allowed():
                    result["error"] = "editor_unavailable"
                    submit = prepare(app, text, query.get("image"))
                    if allowed() and atspi.find_application() == app:
                        # A lost action response cannot prove WeChat did not post.
                        result.update(publishStatus="unconfirmed", error="")
                        submit()
    except Exception:
        # Never log the draft, and never retry a possibly committed action.
        if result["publishStatus"] == "unconfirmed":
            result["error"] = "submit_uncertain"
    post("/api/moments/complete", result)


def entries(frame):
    rows = []
    for ref in _walk(frame):
        if ref.role != "list item":
            continue
        parts = [part.strip() for part in ref.name.splitlines() if part.strip()]
        if len(parts) < 2:
            parts = [r.name.strip() for r in _walk(ref.node) if r.role == "label" and r.name.strip()]
        if len(parts) < 2:
            continue
        author, text = parts[0], parts[1]
        key = hashlib.sha256((author + "\n" + text).encode()).hexdigest()
        rows.append((ref.node, {
            "id": key, "nickname": author, "text": text, "create_time": 0,
            # AT-SPI 当前无法可靠判断这些状态；显式返回未知，内核会跳过自动互动。
            "own": None, "likedByMe": None, "commentedByMe": None,
            "imageCount": 0, "videoCount": 0,
        }))
    return rows


def interact(app, frame, action, query, allowed):
    def target():
        matches = [node for node, item in entries(frame)
                   if item["nickname"] == query["publisher"] and query["keyword"]
                   and query["keyword"] in item["text"]]
        if len(matches) != 1:
            raise ValueError("ambiguous_target")
        return matches[0]

    row = target()
    labels = {"like": {"Like", "赞", "点赞"}, "unlike": {"Unlike", "取消赞", "取消点赞"},
              "comment": {"Comment", "评论"}, "reply": {"Reply", "回复"}}[action]
    scope = row
    if action == "reply":
        names = [r for r in _walk(row) if r.name == query["replyTo"] and r.role == "label"]
        if len(names) != 1 or len(names[0].path) < 2:
            raise ValueError("ambiguous_reply")
        scope = next(r.node for r in _walk(row) if r.path == names[0].path[:-1])
    if not any(r.role == "push button" and r.name in labels for r in _walk(scope)):
        menu = unique(_walk(scope), "push button", {"More", "更多", "评论和赞", "Like or Comment"})
        if not allowed() or target() != row:
            raise ValueError("target_changed")
        click(menu)
        button = wait_for(lambda: unique(_walk(app), "push button", labels))
    else:
        button = unique(_walk(scope), "push button", labels)
    if not allowed() or target() != row:
        raise ValueError("target_changed")
    click(button)
    if action in {"like", "unlike"}:
        return
    content = query["content"]
    if not content.strip():
        raise ValueError("empty_comment")

    def editor():
        fields = editors(frame)
        if len(fields) != 1:
            raise ValueError("ambiguous_editor")
        return fields[0]

    field = wait_for(editor)
    if not _clear(field):
        raise ValueError("existing_draft")
    _editable(field).set_text_contents(content)
    if (not _wait_text(field, content, 1) or not allowed() or target() != row
            or editor() != field or _text_value(field) != content):
        raise ValueError("comment_changed")
    click(unique(_walk(frame), "push button", {"Send", "发送"}))


def handle_feed(job, identity, post, atspi, control, pid, active):
    result = dict(identity, error="unsupported")
    try:
        with control.automatic_write():
            app = atspi.find_application()

            def allowed():
                return (active() and app.get_process_id() == pid and atspi.find_application() == app
                        and post("/api/moments/permission", identity).get("allowed") is True)

            if not allowed():
                raise ValueError("permission_denied")
            frame = timeline(app)
            action, query = job["action"], job["query"]
            if action == "read" and not query.get("own") and not query.get("username"):
                items = [item for _, item in entries(frame) if (query.get("keyword") or "") in item["text"]]
                result = dict(identity, items=items[:query.get("limit", 20)])
            elif action in {"like", "unlike", "comment", "reply"}:
                interact(app, frame, action, query, allowed)
                result = dict(identity, performed=True)
    except Exception:
        result["error"] = "target_not_found"
    post("/api/moments/complete", result)
