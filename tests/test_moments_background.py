import sys
import unittest
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
import moments_background as bg


class BackgroundTests(unittest.TestCase):
    def setUp(self):
        clock = patch.object(bg.time, 'sleep')
        clock.start()
        self.addCleanup(clock.stop)
        self.session = s = object.__new__(bg.Background)
        s.hwnd, s.pid, s.foreground = 11, 12, 55
        s.foreground_activations = 0
        s.input_tick = 88
        s.rect = (0, 0, 900, 700)
        s.allowed = lambda: True
        s.process = Mock()
        s.process.GetWindowThreadProcessId.return_value = (1, 12)
        s.win = Mock()
        s.win.GetWindowRect.return_value = s.rect
        s.win.GetForegroundWindow.return_value = 55
        s.win.IsIconic.return_value = False
        s.win.IsWindowVisible.return_value = True
        s.win.GetWindow.return_value = 11
        s.root = Mock()
        s.root.Control.return_value.Exists.return_value = False

    def test_guard_stops_before_input(self):
        s = self.session
        sender = Mock()
        with patch.dict(sys.modules, bg_sender=NS(WeChatSender=sender)):
            for method, value in [('IsIconic', True), ('IsWindowVisible', False),
                                  ('GetForegroundWindow', 11), ('GetWindow', 44),
                                  ('GetWindowRect', (1, 0, 901, 700))]:
                with patch.object(s.win, method, return_value=value):
                    with self.assertRaises(bg.Unavailable):
                        s.click((30, 30), 14)
            s.process.GetWindowThreadProcessId.return_value = (1, 22)
            with self.assertRaises(bg.Unavailable):
                s.click((30, 30))
            sender.assert_not_called()
        s.win.ShowWindow.assert_not_called()
        s.win.SetForegroundWindow.assert_not_called()

    def test_scroll_is_addressed_to_bound_window(self):
        s = self.session
        s.win.ScreenToClient.return_value = (11, 22)
        feed = NS(BoundingRectangle=NS(left=0, top=0, right=100, bottom=120))
        s.scroll(feed, -120)
        s.win.PostMessage.assert_called_with(11, 0x20a, -120 << 16, (60 << 16) | 50)

    def test_like_and_cancel_are_distinct(self):
        s = self.session
        s.find = Mock(return_value=object())
        s.verify_target = Mock()
        menu = NS(NativeWindowHandle=17, ClassName='mmui::TimelineFloatMenu')
        like = NS(Name='赞', GetParentControl=lambda: menu)
        s.owned = Mock(side_effect=[set(), {17}, set(), {17}])
        s.more = Mock(return_value=[like, NS(Name='评论')])
        s.button = Mock()
        self.assertEqual(s.interact(None, 'unlike', 'a', 'b'), 'cancel_not_found')
        s.button.assert_not_called()
        s.win.PostMessage.assert_called_once_with(17, 0x0100, 0x1B, 1)
        self.assertIs(s.interact(None, 'like', 'a', 'b'), True)
        s.button.assert_called_once_with(like, 17)

    def test_changed_cell_is_rejected(self):
        c = NS(Name='edited', BoundingRectangle=NS(left=1, top=2, right=3, bottom=4))
        self.session.target = c, ('original', bg.box(c)), c, (c.Name, bg.box(c))
        with self.assertRaises(bg.Unavailable):
            self.session.verify_target()

    def test_reply_must_have_one_exact_row(self):
        rows = [('张 三：测试', 10, 20, 30, 40), ('小张三:测试', 2, 2, 2, 2)]
        self.assertEqual(bg.reply_point(rows, '张三', '测试'), (25, 40))
        for invalid in (rows * 2, rows[1:], [('张三:测试二', 1, 2, 3, 4)]):
            with self.assertRaises(bg.Unavailable):
                bg.reply_point(invalid, '张三', '测试')

    def test_no_overwriting_or_blind_send(self):
        edit = Mock()
        pattern = edit.GetValuePattern.return_value
        pattern.Value, pattern.IsReadOnly = 'existing', False
        with self.assertRaises(bg.Unavailable):
            bg.set_draft(edit, 'draft')
        pattern.SetValue.assert_not_called()
        pattern.Value = ''
        with self.assertRaises(bg.Unavailable):
            bg.set_draft(edit, 'draft')

    def test_uia_draft_write_restores_and_records_focus_change(self):
        edit = Mock()
        value = edit.GetValuePattern.return_value
        value.Value, value.IsReadOnly = '', False
        value.SetValue.side_effect = lambda text: setattr(value, 'Value', text)
        session = Mock()
        bg.set_draft(edit, 'draft', session)
        session.restore_after_uia.assert_called_once_with()

    def test_restore_after_uia_only_returns_from_bound_wechat_window(self):
        import ctypes

        s = self.session
        s.win.GetForegroundWindow.side_effect = [17, 17, 55, 55]
        s.win.IsWindow.return_value = True
        s.win.GetWindow.return_value = 11
        user32 = Mock()
        user32.AttachThreadInput.return_value = True
        with patch.object(bg, '_desktop_input_tick', return_value=88), patch.object(
                ctypes, 'windll', NS(user32=user32)), patch.dict(
                sys.modules, win32api=NS(GetCurrentThreadId=lambda: 9)):
            s.restore_after_uia()
        s.win.SetForegroundWindow.assert_called_once_with(55)
        self.assertEqual(s.foreground_activations, 1)
        self.assertEqual(user32.AttachThreadInput.call_args_list, [
            unittest.mock.call(9, 1, True), unittest.mock.call(9, 1, False)])

    def test_restore_after_uia_does_not_take_foreground_from_another_app(self):
        s = self.session
        s.win.GetForegroundWindow.return_value = 17
        s.win.IsWindow.return_value = True
        s.process.GetWindowThreadProcessId.return_value = (1, 99)
        with self.assertRaises(bg.Unavailable):
            s.restore_after_uia()
        s.win.SetForegroundWindow.assert_not_called()

    def test_close_restores_hidden_state_without_user_input(self):
        s = self.session
        s.was_visible, s.was_iconic = False, False
        with patch.object(bg, '_desktop_input_tick', return_value=s.input_tick):
            s.close()
        s.win.ShowWindow.assert_called_once_with(s.hwnd, 0)

    def test_close_preserves_window_when_user_input_changed(self):
        s = self.session
        s.was_visible, s.was_iconic = False, False
        with patch.object(bg, '_desktop_input_tick', return_value=s.input_tick + 1):
            s.close()
        s.win.ShowWindow.assert_not_called()

    def test_close_ignores_stale_window_errors(self):
        s = self.session
        s.was_visible, s.was_iconic = False, False
        s.win.IsWindow.side_effect = OSError('stale HWND')
        with patch.object(bg, '_desktop_input_tick', return_value=s.input_tick):
            s.close()
        s.win.ShowWindow.assert_not_called()

    def test_constructor_restores_hidden_window_if_hwnd_dies_during_setup(self):
        win = Mock()
        win.GetForegroundWindow.return_value = 55
        win.IsWindowVisible.return_value = False
        win.IsIconic.return_value = False
        win.GetWindowRect.side_effect = OSError('stale HWND')
        win.IsWindow.return_value = True
        with patch.dict(sys.modules, win32gui=win,
                        win32process=NS(GetWindowThreadProcessId=lambda hwnd: (1, 12)),
                        uiautomation=NS()), patch.dict(
                            sys.modules, bg_sender=NS(DPI_AWARE=True)), patch.object(
                                bg, '_desktop_input_tick', return_value=88):
            with self.assertRaisesRegex(OSError, 'stale HWND'):
                bg.Background(11, 12, lambda: True)
        self.assertEqual(win.ShowWindow.call_args_list, [
            unittest.mock.call(11, 4), unittest.mock.call(11, 0)])

    def test_timeline_fails_fast_when_navigation_bar_is_missing(self):
        s = self.session
        s.root.ListControl.return_value.Exists.return_value = False
        s.root.ToolBarControl.return_value.Exists.return_value = False
        s.button = Mock()
        with self.assertRaises(bg.Unavailable):
            s.timeline()
        s.root.ToolBarControl.return_value.Exists.assert_called_once_with(.15)
        s.button.assert_not_called()

    def test_timeline_fails_fast_when_discover_button_is_missing(self):
        s = self.session
        s.root.ListControl.return_value.Exists.return_value = False
        nav = s.root.ToolBarControl.return_value
        nav.Exists.return_value = True
        nav.ButtonControl.return_value.Exists.return_value = False
        s.button = Mock()
        with self.assertRaises(bg.Unavailable):
            s.timeline()
        nav.ButtonControl.return_value.Exists.assert_called_once_with(.15)
        s.button.assert_not_called()

    def test_comment_requires_new_owned_editor_and_unmodified_draft(self):
        s = self.session
        s.find = Mock(return_value=object())
        menu = NS(NativeWindowHandle=17, ClassName='mmui::TimelineFloatMenu')
        s.more = Mock(return_value=[NS(Name='评论', GetParentControl=lambda: menu)])
        s.verify_target = Mock()
        s.owned = Mock(side_effect=[set(), {17}, {19}])
        s.win.GetClassName.return_value = 'Qt51514QWindowToolSaveBits'
        s.uia = Mock()
        edit = Mock(ControlTypeName='EditControl')
        value = edit.GetValuePattern.return_value
        value.Value, value.IsReadOnly = '', False
        value.SetValue.side_effect = lambda text: setattr(value, 'Value', text)
        send = NS(ControlTypeName='ButtonControl', Name='发送')
        s.uia.ControlFromHandle.return_value.GetChildren.return_value = [edit, send]
        s.button = Mock()
        self.assertEqual(s.interact(None, 'comment', 'a', 'b', 'draft'), 'interaction_failed')
        s.button.assert_called_with(send, 19, (edit, 'draft'))
        self.assertEqual(s.button.call_count, 2)

    def test_edit_changed_during_gate_does_not_receive_click(self):
        s = self.session
        edit = Mock()
        edit.GetValuePattern.return_value.Value = 'changed'
        button = NS(ProcessId=12, Name='发送', IsEnabled=True, IsOffscreen=False,
                    ControlTypeName='ButtonControl', BoundingRectangle=NS(left=1, top=2, right=3, bottom=4))
        sender = Mock()
        with patch.dict(sys.modules, bg_sender=NS(WeChatSender=sender)):
            with self.assertRaises(bg.Unavailable):
                s.button(button, 14, (edit, 'draft'))
            sender.assert_not_called()

    def test_publication_does_not_open_wechat(self):
        with patch.object(bg, 'Background') as session:
            for query in ({'manual': False}, {'manual': True, 'image': 'private.png'}):
                self.assertEqual(bg.publish_existing({}, query, None, None),
                                 ('failed', 'background_text_only'))
            session.assert_not_called()

    def test_manual_text_panel_verified_once(self):
        s = self.session
        s.owned = lambda: {17}
        s.uia = Mock()
        root = s.uia.ControlFromHandle.return_value
        root.ClassName = 'mmui::SnsPublishPanel'
        body = Mock(ClassName='mmui::PublishInputView')
        body.GetParentControl.return_value.GetChildren.return_value = [body]
        button = NS(ClassName='mmui::XOutlineButton', Name='发表', IsEnabled=True)
        edit = Mock(ClassName='mmui::XValidatorTextEdit')
        pattern = edit.GetValuePattern.return_value
        pattern.Value, pattern.IsReadOnly = '', False
        pattern.SetValue.side_effect = lambda value: setattr(pattern, 'Value', value)
        s.button = Mock()
        with patch.object(bg, 'Background', return_value=s), patch(
                'moments_publish.WeChatPostScreen._controls', return_value=[body, edit, button]):
            result = bg.publish_existing({'hwnd': 11, 'pid': 12},
                                         {'manual': True, 'text': '0123456789'}, s.allowed, Mock())
            self.assertEqual(result, ('unconfirmed', ''))
            s.button.assert_called_once_with(button, 17, (edit, "0123456789"))


if __name__ == '__main__':
    unittest.main()
