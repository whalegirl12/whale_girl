"""Windows 微信后台媒体操作。只对已绑定的窗口发消息。"""
from contextlib import contextmanager
import time

try:
    import bg_sender as bg
except ImportError:
    from . import bg_sender as bg


def tray_icon(nodes):
    hits = [n for n in nodes if n.AutomationId == 'NotifyItemIcon'
            and n.Name.strip() in ('微信', 'WeChat', 'Weixin') and not n.IsOffscreen]
    if len(hits) > 1:
        raise ValueError('托盘存在多个微信图标')
    return hits[0] if hits else None


def taskbar_button(nodes):
    aliases = ('微信', 'WeChat', 'Weixin')
    hits = []
    for node in nodes:
        if (getattr(node, 'ClassName', '') != 'Taskbar.TaskListButtonAutomationPeer'
                or not str(getattr(node, 'AutomationId', '')).startswith('Appid:')
                or getattr(node, 'IsOffscreen', True)):
            continue
        name = str(getattr(node, 'Name', '') or '').strip()
        if any(name == alias or name.startswith(alias + ' -') or name.startswith(alias + ' —')
               for alias in aliases):
            hits.append(node)
    if len(hits) > 1:
        raise ValueError('任务栏存在多个微信窗口组')
    if hits:
        import re
        match = re.search(r'[-—]\s*(\d+)\s*(?:个)?窗口', str(hits[0].Name))
        if match and int(match.group(1)) != 1:
            raise ValueError('微信任务栏组包含多个窗口')
    return hits[0] if hits else None


def minimize_after_tray_wake(gui, hwnd, attempts=150, pause=0.01, stable_samples=10):
    """Release a tray-woken window from foreground without reactivating peers."""
    stable = 0
    for _ in range(attempts):
        visible = bool(gui.IsWindowVisible(hwnd))
        iconic = bool(gui.IsIconic(hwnd))
        if visible and not iconic:
            gui.ShowWindow(hwnd, 6)  # SW_MINIMIZE
            stable = 0
        elif visible and iconic and gui.GetForegroundWindow() != hwnd:
            stable += 1
            if stable >= stable_samples:
                return True
        else:
            stable = 0
        time.sleep(pause)
    return False


def restore_tray(hwnd):
    import win32gui as gui
    from win32process import GetWindowThreadProcessId as owner
    task = gui.FindWindow('Shell_TrayWnd', None)
    if gui.IsWindowVisible(hwnd):
        return False
    before = gui.GetForegroundWindow()
    if not task or not before or before == hwnd:
        return False
    pid = owner(hwnd)[1]
    shell = {task}
    expanded = False
    overflow = None

    def nodes(h):
        return bg._descendants(bg._uia().ControlFromHandle(h))

    def minimize_and_release():
        # The tray UIA Invoke may activate WeChat. Minimize immediately and let
        # Windows restore the previous foreground window; SetForegroundWindow
        # here is both policy-restricted and can re-activate WeChat indirectly.
        minimize_after_tray_wake(gui, hwnd)

    try:
        bar = nodes(task)
        # Prefer the named notification icon when Windows exposes it. Some
        # tray layouts expose only the app's taskbar group, whose title remains
        # tied to one WeChat window by the checks below.
        icon = tray_icon(bar) or taskbar_button(bar)
        if not icon:
            expand, = [n for n in bar if n.AutomationId == 'SystemTrayIcon'
                       and '隐藏的图标' in n.Name and not n.IsOffscreen]
            expand.GetInvokePattern().Invoke()
            expanded = True
            for _ in range(15):
                time.sleep(.04)
                overflow = gui.FindWindow('TopLevelWindowForOverflowXamlIsland', None)
                if overflow and gui.IsWindowVisible(overflow) and owner(overflow)[1] == owner(task)[1]:
                    shell.add(overflow)
                    icon = tray_icon(nodes(overflow))
                    if icon:
                        break
        if not icon or gui.GetForegroundWindow() not in shell | {before} or gui.IsWindowVisible(hwnd):
            return False
        # 托盘图标不提供账号 ID，多主窗时无法把唯一图标归到绑定账号。
        others = []
        def collect(h, _):
            if (h != hwnd and gui.GetClassName(h) == gui.GetClassName(hwnd)
                    and gui.GetWindowText(h) in ('微信', 'WeChat', 'Weixin')):
                others.append(h)
        gui.EnumWindows(collect, None)
        if others or owner(hwnd)[1] != pid:
            return False
        icon.GetInvokePattern().Invoke()
        for _ in range(100):
            time.sleep(.015)
            if owner(hwnd)[1] != pid:
                return False
            if gui.IsWindowVisible(hwnd):
                minimize_and_release()
                break
        return bool(gui.IsWindowVisible(hwnd) and gui.IsIconic(hwnd)
                    and gui.GetForegroundWindow() != hwnd and owner(hwnd)[1] == pid)
    except Exception:
        return False
    finally:
        if expanded and gui.GetForegroundWindow() in shell:
            try:
                if overflow and gui.IsWindowVisible(overflow):
                    expand.GetInvokePattern().Invoke()
            except Exception:
                pass
        # If tray invocation partially succeeded and then raised, still release
        # WeChat from the foreground. Never force-focus another process here.
        try:
            minimize_and_release()
        except Exception:
            pass


def center(node):
    r = node.BoundingRectangle
    if r.right <= r.left or r.bottom <= r.top:
        raise ValueError('empty control')
    return ((r.left+r.right)//2, (r.top+r.bottom)//2)


def button(info, label):
    control, = [n for n in info['nodes'] if n.ClassName == 'mmui::XButton'
                and (n.Name == label or n.Name.startswith(label+' (')) and not n.IsOffscreen]
    return center(control)


def record_buttons(nodes):
    panel, = [n.BoundingRectangle for n in nodes if n.ClassName == 'mmui::ChatVoiceRecordView']

    def inside(n):
        r = n.BoundingRectangle
        return (panel.left <= r.left < r.right <= panel.right
                and panel.top <= r.top < r.bottom <= panel.bottom)

    cancel, = [n for n in nodes if n.ClassName == 'mmui::XButton' and n.Name == '取消' and inside(n)]
    # 外层 MouseEventView 包住整条音轨，只有最右边和取消同宽的小按钮可以发送。
    width = cancel.BoundingRectangle.right - cancel.BoundingRectangle.left
    send, = [n for n in nodes if n.ClassName == 'mmui::XMouseEventView' and inside(n)
             and abs(n.BoundingRectangle.right-n.BoundingRectangle.left-width) <= 2
             and panel.right-n.BoundingRectangle.right < width//2]
    return center(cancel), center(send)


def exact_chat(info):
    # 不能把联系人名称末尾的数字括号当成未读数去掉。
    import re
    raw = str(getattr(info.get('edit'), 'Name', '') or '').strip()
    return re.sub(r'(?:(?:长按|按住)鼠标\s*)?语音输入(?:文字)?$', '', raw).strip()


def record_state(sender, chat, cleanup=False):
    info = bg.read_ui(sender.hwnd)
    if exact_chat(info) != chat or not bg._is_blank(info['value']):
        raise ValueError('录音目标发生变化')
    if not cleanup:
        check_window(sender)
    return record_buttons(info['nodes'])


def record(sender, chat, start, play, cancelled):
    committed = False
    try:
        sender.click_screen(*start)
        time.sleep(.5)
        buttons = record_state(sender, chat)

        def check():
            if cancelled() or record_state(sender, chat) != buttons:
                raise RuntimeError('录音取消或控件变化')

        check()
        play(check)
        time.sleep(.35)
        check()
        committed = True
        sender.click_screen(*buttons[1])
    finally:
        if not committed:
            try:
                cancel, _ = record_state(sender, chat, cleanup=True)
                sender.click_screen(*cancel)
            except Exception:
                pass


def check_window(sender):
    u = bg.user32
    if (sender.watch.changed or not u.IsWindowVisible(sender.hwnd) or u.IsIconic(sender.hwnd)
            or u.GetForegroundWindow() == sender.hwnd):
        raise ValueError('后台窗口状态发生变化')


@contextmanager
def session(hwnd, unhide=True):
    with bg._WriteGuard(), bg._restore_minimized(hwnd) as watch:
        u = bg.user32
        sender = bg.WeChatSender(hwnd)
        sender.original_fg = u.GetForegroundWindow()
        if sender.original_fg == hwnd:
            raise ValueError('需要后台窗口')
        if not u.IsWindowVisible(hwnd) and not (unhide and restore_tray(hwnd)):
            raise ValueError('无法从托盘恢复')
        if u.IsIconic(hwnd):
            watch.minimize_on_exit = False
        sender.watch = watch
        watch.start()
        if unhide and u.IsIconic(hwnd):
            u.ShowWindow(hwnd, bg.SW_SHOWNOACTIVATE)
            time.sleep(bg.TIMING['unhide'])
        check_window(sender)
        yield sender


def navigate(sender, aliases):
    check_window(sender)
    info = bg.read_ui(sender.hwnd)
    if info['edit'] and not bg._is_blank(info['value']):
        raise ValueError('已有草稿')
    if not bg.open_chat(sender, aliases):
        raise ValueError('会话切换失败')
    info = bg.read_ui(sender.hwnd)
    check_window(sender)
    if not exact_chat(info) or exact_chat(info) not in aliases or not bg._is_blank(info['value']):
        raise ValueError('目标或草稿校验失败')
    return info

def choose_image(sender, path, verify):
    import win32gui as gui
    from win32process import GetWindowThreadProcessId as owner
    hwnd = sender.hwnd
    pid = owner(hwnd)[1]

    def dialogs():
        hits = []

        def collect(h, _):
            if (gui.IsWindowVisible(h) and gui.GetClassName(h) == '#32770'
                    and gui.GetWindow(h, 4) == hwnd and owner(h)[1] == pid
                    and gui.GetWindowText(h) == '选择文件'):
                hits.append(h)

        gui.EnumWindows(collect, None)
        return hits

    if dialogs():
        raise ValueError('已有文件选择窗口')
    info = verify()
    check_window(sender)
    sender.click_screen(*button(info, '发送文件'))
    for _ in range(30):
        time.sleep(.05)
        hits = dialogs()
        if hits:
            break
    dialog, = hits
    submitted = False
    try:
        edits = []

        def collect(h, _):
            if gui.GetClassName(h) == 'Edit' and gui.IsWindowVisible(h):
                edits.append(h)

        gui.EnumChildWindows(dialog, collect, None)
        edit, = edits
        # 跨进程 GetWindowText 无法读取 Edit 的内容。
        from ctypes import wintypes
        send = bg.user32.SendMessageTimeoutW
        def message(msg, count, data):
            result = ctypes.c_size_t()
            if not send(wintypes.HWND(edit), msg, count, data, 2, 500, ctypes.byref(result)):
                raise TimeoutError('文件选择窗口未响应')
            return result.value

        buf = ctypes.create_unicode_buffer(len(path)+2)
        if message(13, len(buf), buf) or not message(12, 0, ctypes.c_wchar_p(path)):
            raise ValueError('文件名输入框不为空或不可写')
        verify()
        check_window(sender)
        if (dialogs() != [dialog] or not gui.IsChild(dialog, edit)
                or not message(13, len(buf), buf) or buf.value != path):
            raise ValueError('附件路径回读不符')
        gui.PostMessage(dialog, 273, 1, gui.GetDlgItem(dialog, 1))
        submitted = True
    finally:
        if not submitted and dialogs() == [dialog]:
            gui.PostMessage(dialog, 16, 0, 0)


def submit_image(sender, chat):
    info = bg.read_ui(sender.hwnd)
    if exact_chat(info) != chat or str(info['value']).strip() != '\ufffc' or not info['send_xy']:
        raise ValueError('附件或目标已变化')
    check_window(sender)
    sender.click_screen(*info['send_xy'])
    # PostMessage 返回时微信尚未消费抬起事件，不能立即最小化。
    time.sleep(.4)
