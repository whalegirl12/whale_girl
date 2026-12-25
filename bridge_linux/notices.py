"""Close only allowlisted, mapped WeChat informational windows."""

from __future__ import annotations

import re
import subprocess
import time

from .atspi import AtspiWechat, _bounds, _walk
from .login import _visible, _logged_in_shell
from .x11 import X11WindowController, client_window_ids, window_info, map_atspi_bounds


def _candidate(application):
    hits = []
    for root in application:
        if not _visible(root):
            continue
        nodes = [n for n in _walk(root) if _visible(n.node)]
        texts = {n.name.strip().casefold() for n in nodes if n.role in {'label', 'heading'}}
        title = root.get_name().strip().casefold()
        latest = '\u5f53\u524d\u7248\u672c\u5df2\u7ecf\u662f\u6700\u65b0\u7248\u672c' in texts
        release = (any(s in title or s in texts for s in
                       ('\u66f4\u65b0\u8bf4\u660e', '\u7248\u672c\u8bf4\u660e', '\u65b0\u529f\u80fd\u4ecb\u7ecd', 'release notes', "what's new"))
                   and any(re.search(r'\b\d+\.\d+\.\d+(?:\.\d+)?\b', s) for s in texts | {title}))
        if not (latest or release):
            continue
        names = {'\u6211\u77e5\u9053\u4e86'} if latest else {'\u5173\u95ed', 'close', '\u6211\u77e5\u9053\u4e86'}
        buttons = [n for n in nodes if n.role == 'push button' and n.name.strip().casefold() in names]
        if len(buttons) == 1:
            hits.append((root, buttons[0]))
    return hits


def dismiss_notice(client=None):
    client = client or AtspiWechat()
    app = client.find_application()
    hits = _candidate(app)
    if len(hits) != 1:
        return {'status': 'ambiguous' if hits else 'absent', 'dismissed': False}
    root, button = hits[0]
    pid = int(app.get_process_id())
    logical = _bounds(root)
    # Match a mapped native window by process and proportional geometry. Hidden
    # Qt accessibles can retain SHOWING, so that alone cannot authorize input.
    windows = []
    for xid in client_window_ids():
        info = window_info(xid)
        if info.pid != pid:
            continue
        try:
            mapped = map_atspi_bounds(logical, _bounds(button.node), info.bounds)
            scale = info.bounds[2] / logical[2]
            if abs(info.bounds[0] - logical[0] * scale) > 4 or abs(info.bounds[1] - logical[1] * scale) > 4:
                continue
            windows.append((info, mapped))
        except Exception:
            continue
    if len(windows) != 1:
        return {'status': 'window_unverified', 'dismissed': False}
    info, rect = windows[0]
    controller = X11WindowController()
    controller.activate(info)
    fresh = _candidate(client.find_application())
    if len(fresh) != 1 or _bounds(fresh[0][0]) != logical or _bounds(fresh[0][1].node) != _bounds(button.node):
        return {'status': 'changed', 'dismissed': False}
    controller.assert_foreground(info)
    # Native X11 coordinates avoid Qt/GDK scale-factor ambiguity in AT-SPI input.
    x, y, w, h = rect
    subprocess.run(['xdotool', 'mousemove', str(x+w//2), str(y+h//2), 'click', '1'],
                   check=True, capture_output=True, timeout=3)
    for _ in range(10):
        time.sleep(.15)
        if info.xid not in client_window_ids():
            ready = _logged_in_shell([n for n in _walk(client.find_application()) if _visible(n.node)])
            return {'status': 'dismissed' if ready else 'main_not_ready', 'dismissed': True,
                    'mainReady': ready}
    return {'status': 'close_failed', 'dismissed': False}
