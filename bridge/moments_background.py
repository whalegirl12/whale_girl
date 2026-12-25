"""微信 4.2 合并时间线的 UIA 与 Win32 后台操作。"""
import time


class Unavailable(RuntimeError):
    pass


def one(items):
    items = list(items)
    if len(items) != 1:
        raise Unavailable()
    return items[0]


def box(control):
    b = control.BoundingRectangle
    return b.left, b.top, b.right, b.bottom


def _desktop_input_tick():
    from bg_sender import _last_input_tick
    return _last_input_tick()


def capture(hwnd):
    import ctypes
    import win32gui as win
    import win32ui
    from PIL import Image

    x, y, right, bottom = win.GetWindowRect(hwnd)
    size = right - x, bottom - y
    dc = win.GetWindowDC(hwnd)
    src = win32ui.CreateDCFromHandle(dc)
    dst = src.CreateCompatibleDC()
    bitmap = win32ui.CreateBitmap()
    try:
        bitmap.CreateCompatibleBitmap(src, *size)
        old = dst.SelectObject(bitmap)
        try:
            if not ctypes.windll.user32.PrintWindow(hwnd, dst.GetSafeHdc(), 2):
                raise Unavailable()
            return Image.frombytes('RGB', size, bitmap.GetBitmapBits(True), 'raw', 'BGRX')
        finally:
            dst.SelectObject(old)
    finally:
        dst.DeleteDC()
        src.DeleteDC()
        win.ReleaseDC(hwnd, dc)
        win.DeleteObject(bitmap.GetHandle())


def reply_point(lines, name, text):
    def compact(s):
        return ''.join(s.split()).replace('：', ':')
    prefix = compact(name) + ':'
    return one((x + w // 2, y + h // 2) for line, x, y, w, h in lines
               if compact(line).startswith(prefix) and len(compact(line)) > len(prefix)
               and (not text or compact(line) == prefix + compact(text)))


def set_draft(edit, content, session=None):
    value = edit.GetValuePattern()
    if not content.strip() or value.Value != '' or value.IsReadOnly:
        raise Unavailable()
    value.SetValue(content)
    # Qt's UIA ValuePattern can activate the window that owns an edit control.
    # Permit only an activation by this bound WeChat process, record it, and
    # return to the foreground that was present before the operation.
    if session is not None:
        session.restore_after_uia()
    time.sleep(.15)
    if value.Value != content:
        raise Unavailable()


class Background:
    def __init__(self, hwnd, pid, allowed):
        import win32gui
        import win32process
        import uiautomation
        from bg_sender import DPI_AWARE
        # PrintWindow 和 UIA 必须共用物理像素，首次点击时再初始化会改变坐标系。
        if not DPI_AWARE:
            raise Unavailable()
        self.win, self.process, self.uia = win32gui, win32process, uiautomation
        self.hwnd, self.pid, self.allowed = hwnd, pid, allowed
        self.foreground = self.win.GetForegroundWindow()
        self.foreground_activations = 0
        self.was_visible = self.win.IsWindowVisible(hwnd)
        self.was_iconic = self.win.IsIconic(hwnd)
        self.input_tick = _desktop_input_tick()
        self.rect = None
        try:
            if not self.was_visible or self.was_iconic:
                # WM messages and PrintWindow need a materialized Qt window.
                # SW_SHOWNOACTIVATE makes it available behind the user's window.
                self.win.ShowWindow(hwnd, 4)
                time.sleep(.08)
            self.rect = self.win.GetWindowRect(hwnd)
            if self.win.GetForegroundWindow() != self.foreground:
                self.restore_after_uia()
            self.check()
            self.root = self.uia.ControlFromHandle(hwnd)
            valid = self.root.ClassName == 'mmui::MainWindow'
        except Exception:
            self.close()
            raise
        if not valid:
            self.close()
            raise Unavailable()

    def check(self, window=None):
        win = self.win
        if (not self.allowed() or not self.pid or win.GetWindowRect(self.hwnd) != self.rect
                or win.GetForegroundWindow() != self.foreground):
            raise Unavailable()
        for w in {self.hwnd, window or self.hwnd}:
            if (not win.IsWindowVisible(w) or win.IsIconic(w)
                    or self.process.GetWindowThreadProcessId(w)[1] != self.pid
                    or (w != self.hwnd and win.GetWindow(w, 4) != self.hwnd)):
                raise Unavailable()

    def restore_after_uia(self):
        """Record and undo a Qt/UIA focus change without taking user focus."""
        current = self.win.GetForegroundWindow()
        if current == self.foreground:
            self.check()
            return
        if (not self.allowed() or not self.win.IsWindow(current)
                or self.process.GetWindowThreadProcessId(current)[1] != self.pid
                or (current != self.hwnd and self.win.GetWindow(current, 4) != self.hwnd)
                or not self.win.IsWindow(self.foreground)
                or self.win.GetForegroundWindow() != current
                or self.input_tick is None or _desktop_input_tick() != self.input_tick):
            raise Unavailable()
        import ctypes
        import win32api
        user32 = ctypes.windll.user32
        own_thread = win32api.GetCurrentThreadId()
        current_thread = self.process.GetWindowThreadProcessId(current)[0]
        if not user32.AttachThreadInput(own_thread, current_thread, True):
            raise Unavailable()
        try:
            self.win.SetForegroundWindow(self.foreground)
        finally:
            user32.AttachThreadInput(own_thread, current_thread, False)
        if self.win.GetForegroundWindow() != self.foreground:
            raise Unavailable()
        self.foreground_activations = getattr(self, 'foreground_activations', 0) + 1
        self.check()

    def close(self):
        """Restore the initial hidden/minimized state when the user stayed away."""
        if not getattr(self, 'was_visible', True) and not getattr(self, 'was_iconic', False):
            state = 0  # SW_HIDE
        elif getattr(self, 'was_iconic', False):
            state = 7  # SW_SHOWMINNOACTIVE
        else:
            return
        try:
            if (self.win.GetForegroundWindow() == self.foreground
                    and self.input_tick is not None and _desktop_input_tick() == self.input_tick
                    and self.allowed() and self.win.IsWindow(self.hwnd)):
                self.win.ShowWindow(self.hwnd, state)
        except Exception:
            # A stale HWND must not mask the operation's original error or
            # prevent the worker from releasing its session.
            pass

    def click(self, xy, window=None, verify=None):
        from bg_sender import WeChatSender
        self.check(window)
        if verify is not None and not verify():
            raise Unavailable()
        WeChatSender(window or self.hwnd).click_screen(*xy)
        self.check(window if window and self.win.IsWindowVisible(window) else None)

    def button(self, control, window=None, draft=None):
        if (control.ProcessId != self.pid or not control.IsEnabled or control.IsOffscreen
                or control.ControlTypeName != 'ButtonControl'):
            raise Unavailable()
        x, y, r, b = box(control)
        if r <= x or b <= y:
            raise Unavailable()
        name = control.Name

        def unchanged():
            return (box(control) == (x, y, r, b) and control.Name == name and control.IsEnabled
                    and (draft is None or draft[0].GetValuePattern().Value == draft[1]))

        self.click(((x+r)//2, (y+b)//2), window, unchanged)

    def timeline(self):
        feed = self.root.ListControl(ClassName='mmui::TimeLineListView', searchDepth=15)
        if not feed.Exists(.15):
            nav = self.root.ToolBarControl(ClassName='mmui::MainTabBar', searchDepth=5)
            if not nav.Exists(.15):
                raise Unavailable()
            discover = nav.ButtonControl(Name='发现', ClassName='mmui::XTabBarItem')
            if not discover.Exists(.15):
                raise Unavailable()
            self.button(discover)
            if not feed.Exists(.5):
                page = self.root.GroupControl(ClassName='mmui::ExtensionDiscoverContentView')
                if not page.Exists(.15):
                    raise Unavailable()
                moments = page.ButtonControl(Name='朋友圈', ClassName='mmui::ExtensionDiscoverContentCell')
                if not moments.Exists(.15):
                    raise Unavailable()
                self.button(moments)
        if not feed.Exists(1) or feed.ProcessId != self.pid or feed.IsOffscreen:
            raise Unavailable()
        return feed

    def scroll(self, feed, delta):
        self.check()
        x, y, r, b = box(feed)
        point = ((x+r)//2, (y+b)//2)
        cx, cy = self.win.ScreenToClient(self.hwnd, point)
        self.win.PostMessage(self.hwnd, 0x200, 0, (cy << 16) | (cx & 65535))
        self.win.PostMessage(self.hwnd, 0x20a, delta << 16, (point[1] << 16) | (point[0] & 65535))
        time.sleep(.4)

    def find(self, moment, publisher, keyword, reply):
        from wechatauto.moment import MomentItem
        feed = self.timeline()
        last = None
        for _ in range(20):
            self.check()
            cells = feed.GetChildren()
            signature = [(c.Name, box(c)) for c in cells]
            if signature == last:
                break
            last = signature
            matches = []
            for n, cell in enumerate(cells):
                if cell.ClassName != 'mmui::TimelineContentCell':
                    continue
                item = MomentItem(cell, moment)
                item._ensure_parsed()
                if item.nickname.strip() == publisher and keyword in item.content:
                    matches.append(n)
            direction = -120
            if matches:
                index = one(matches)
                target = cells[index]
                area = target
                if reply:
                    if index + 1 >= len(cells):
                        self.scroll(feed, direction)
                        continue
                    area = cells[index+1]
                    if area.ClassName != 'mmui::TimelineCommentCell':
                        raise Unavailable()
                _, top, _, bottom = box(feed)
                _, y, _, b = box(area)
                if top <= (y if reply else b-40) and b <= bottom:
                    self.target = target, signature[index], area, (area.Name, box(area))
                    return area
                if b <= bottom:
                    direction = 120
            self.scroll(feed, direction)
        return None

    def verify_target(self):
        self.check()
        target, before, area, region = self.target
        if (target.Name, box(target)) != before or (area.Name, box(area)) != region:
            raise Unavailable()

    def more(self, moment, area):
        import cv2
        import numpy as np
        left, top, right, bottom = box(area)
        x = max(left, right-200) - self.rect[0]
        y = max(top, bottom-72) - self.rect[1]
        w, h = right-self.rect[0]-x, bottom-self.rect[1]-y
        pixels = np.asarray(capture(self.hwnd))[:, :, ::-1]
        hits = []
        for theme in ('dark', 'light'):
            template = cv2.imread(moment._more_template(theme))
            if template is not None:
                hit = moment._match_template_multi(pixels, template, x, y, w, h, min_ncc=.80)
                if hit:
                    hits.append(hit)
        if not hits:
            raise Unavailable()
        _, cx, cy, _ = max(hits)
        point = self.rect[0]+cx, self.rect[1]+cy
        self.verify_target()
        self.click(point)
        menu = self.root.Control(ClassName='mmui::TimelineFloatMenu', searchDepth=2)
        if not menu.Exists(.6):
            raise Unavailable()
        buttons = [c for c in menu.GetChildren() if c.ControlTypeName == 'ButtonControl']
        comment = one(c for c in buttons if c.Name == '评论')
        _, t, r, b = box(comment)
        if not (t <= point[1] <= b and 0 < point[0]-r < 100):
            raise Unavailable()
        return buttons

    def menu_window(self, button):
        # 4.2.1 的菜单在主窗 UIA 树内，但实际接收鼠标消息的是独立的 Qt 弹窗。
        parent = button.GetParentControl()
        window = parent.NativeWindowHandle
        if (parent.ClassName != 'mmui::TimelineFloatMenu' or not window
                or window == self.hwnd or self.owned() != {window}):
            raise Unavailable()
        self.check(window)
        return window

    def interact(self, moment, action, publisher, keyword, content='', reply_to='', text=''):
        if not publisher or not keyword or action not in ('like', 'unlike', 'comment', 'reply'):
            raise Unavailable()
        if action in ('comment', 'reply') and (not content.strip() or (action == 'reply' and not reply_to)):
            raise Unavailable()
        if self.root.Control(ClassName='mmui::TimelineFloatMenu', searchDepth=2).Exists(.1):
            raise Unavailable()
        area = self.find(moment, publisher, keyword, action == 'reply')
        if area is None:
            return 'target_not_found'
        prior = self.owned()
        if prior:
            raise Unavailable()
        if action == 'reply':
            from moments_ocr import MomentsOCR
            x, y, r, b = box(area)
            ox, oy = self.rect[:2]
            crop = capture(self.hwnd).crop((x-ox,y-oy,r-ox,b-oy))
            dx, dy = reply_point(MomentsOCR.recognize(crop), reply_to, text)
            self.verify_target()
            self.click((x+dx,y+dy))
        else:
            buttons = self.more(moment, area)
            name = {'like': '赞', 'unlike': '取消', 'comment': '评论'}[action]
            choices = [c for c in buttons if c.Name == name]
            if len(choices) != 1:
                window = self.menu_window(buttons[0])
                # Esc 仅投给本次打开的菜单，发给主窗口会让微信隐藏。
                self.win.PostMessage(window, 0x0100, 0x1B, 1)
                return 'cancel_not_found' if action == 'unlike' else 'interaction_failed'
            self.verify_target()
            self.button(choices[0], self.menu_window(choices[0]))
            if action != 'comment':
                if self.root.Control(ClassName='mmui::TimelineFloatMenu', searchDepth=2).Exists(.1):
                    raise Unavailable()
                return True
        time.sleep(.25)
        dialog = one(self.owned())
        self.check(dialog)
        if self.win.GetClassName(dialog) != 'Qt51514QWindowToolSaveBits':
            raise Unavailable()
        root = self.uia.ControlFromHandle(dialog)
        children = root.GetChildren()
        edit = one(c for c in children if c.ControlTypeName == 'EditControl')
        send = one(c for c in children if c.ControlTypeName == 'ButtonControl' and c.Name == '发送')
        self.verify_target()
        self.check(dialog)
        set_draft(edit, content, self)
        self.verify_target()
        if edit.GetValuePattern().Value != content or send.Name != '发送':
            raise Unavailable()
        self.button(send, dialog, (edit, content))
        return True if not self.win.IsWindowVisible(dialog) else 'interaction_failed'

    def owned(self):
        result = set()
        def visit(w, _):
            if (self.win.IsWindowVisible(w) and self.win.GetWindow(w, 4) == self.hwnd
                    and self.process.GetWindowThreadProcessId(w)[1] == self.pid):
                result.add(w)
        self.win.EnumWindows(visit, None)
        return result



def run_interaction(runtime, moment, action, query, log):
    import win32process
    from moments import reply_to_comment

    hwnd = runtime.ACCOUNT.get('hwnd')
    permission = query.get('_permission_allowed')

    def allowed():
        return (runtime.ACCOUNT.get('verified') and runtime.ACCOUNT.get('hwnd') == hwnd
                and ((action != 'comments_reply' and not query.get('autoComment'))
                     or (callable(permission) and permission() is True)))

    session = None
    try:
        pid = runtime.ACCOUNT.get('pid') or win32process.GetWindowThreadProcessId(hwnd)[1]
        session = Background(hwnd, pid, allowed)
        if action == 'comments_reply':
            return reply_to_comment(moment, query, log, background=session)
        return session.interact(moment, action, (query.get('publisher') or '').strip(),
                                (query.get('keyword') or '').strip(), query.get('content') or '',
                                query.get('replyTo') or '')
    except Exception as exc:
        log('朋友圈后台操作停止 type=%s' % type(exc).__name__)
        return 'background_unavailable'
    finally:
        if session is not None:
            session.close()
            if session.foreground_activations:
                log('朋友圈后台操作：记录并恢复微信前台激活 count=%d'
                    % session.foreground_activations)


def publish_existing(account, query, gate, report):
    # 微信会主动激活新发表面板。后台只接管用户为本次手动发表打开的空白文本面板。
    if query.get('manual') is not True or query.get('image'):
        return 'failed', 'background_text_only'
    text = query.get('text')
    if not isinstance(text, str) or not 8 <= len(text) <= 120:
        return 'failed', 'invalid_draft'
    submitted = False
    session = None
    try:
        from moments_publish import WeChatPostScreen
        session = Background(account['hwnd'], account['pid'], gate)
        report('editor')
        panel = one(w for w in session.owned()
                    if session.uia.ControlFromHandle(w).ClassName == 'mmui::SnsPublishPanel')
        session.check(panel)
        root = session.uia.ControlFromHandle(panel)
        controls = list(WeChatPostScreen._controls(root))
        edit = one(c for c in controls if c.ClassName == 'mmui::XValidatorTextEdit')
        button = one(c for c in controls if c.ClassName == 'mmui::XOutlineButton' and c.Name == '发表')
        # 含图片、视频或其它未知组件时不能把用户已有素材一起发出去。
        body = one(c for c in controls if c.ClassName == 'mmui::PublishInputView')
        if any(c.ClassName not in ('mmui::PublishInputView', 'mmui::XDivider',
                                   'mmui::PublishComponent', 'mmui::PublishPrivacyView')
               for c in body.GetParentControl().GetChildren()):
            return 'failed', 'editor_not_empty'
        report('draft')
        session.check(panel)
        set_draft(edit, text, session)
        if session.foreground_activations:
            report('foreground_returned')
        session.check(panel)
        if edit.GetValuePattern().Value != text or button.Name != '发表' or not button.IsEnabled:
            return 'failed', 'draft_not_verified'
        report('submit')
        submitted = True
        session.button(button, panel, (edit, text))
        report('submitted')
        return 'unconfirmed', ''
    except Exception:
        if submitted:
            return 'unconfirmed', 'submit_not_observed'
        return 'failed', 'background_panel_unavailable'
    finally:
        if session is not None:
            session.close()
