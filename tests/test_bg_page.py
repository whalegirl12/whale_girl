"""后台通道的页面归位：停在通讯录/收藏/发现/朋友圈时也要能点回聊天页。"""
import sys
import unittest
from contextlib import nullcontext
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
import bg_sender  # noqa: E402


def _tab(name, left=10, top=100):
    return SimpleNamespace(
        Name=name,
        ClassName='mmui::XTabBarItem',
        BoundingRectangle=SimpleNamespace(left=left, top=top, right=left + 40, bottom=top + 40),
    )


def _info(**kw):
    base = {'rows': [], 'edit': None, 'tabs': [], 'chat': None}
    base.update(kw)
    return base


class ChatTabTest(unittest.TestCase):
    def test_search_excludes_history_network_and_duplicate_names(self):
        def row(cls, name='群A'):
            return SimpleNamespace(ClassName='mmui::'+cls, Name=name, IsOffscreen=False)
        hit = row('SearchContentCellView')
        noise = [row('SearchMessageCellView'), row('XTableCell'), row('SearchContentCellView','群A2')]
        self.assertIs(bg_sender._search_hit(noise+[hit], '群A'), hit)
        self.assertIsNone(bg_sender._search_hit([hit, row('SearchContentCellView')], '群A'))
        assistant = row('XTableCell', '文件传输助手')
        self.assertIsNone(bg_sender._search_hit([assistant], assistant.Name))
        self.assertIs(bg_sender._search_hit([row('XTableCell','功能'), assistant], assistant.Name), assistant)

    def test_minimized_restored_on_failure_but_not_during_user_takeover(self):
        for foreground, expected in [(12, 1), (42, 0)]:
            with patch.object(bg_sender, 'user32') as api:
                api.IsIconic.side_effect = [True, False]
                api.GetForegroundWindow.side_effect = [12, foreground, foreground, foreground, foreground]
                with self.assertRaises(ValueError), bg_sender._restore_minimized(42):
                    raise ValueError()
                self.assertEqual(api.ShowWindow.call_count, expected)

    def test_bridge_activation_restores_original_foreground(self):
        with patch.object(bg_sender, 'user32') as api, \
                patch.object(bg_sender, '_last_input_tick', return_value=10):
            api.IsIconic.return_value = False
            api.IsWindowVisible.return_value = True
            api.GetForegroundWindow.side_effect = [12, 42, 42, 42, 42]
            api.IsWindow.return_value = True
            with bg_sender._restore_minimized(42) as watch:
                watch.started_input = 10
                watch.changed = True
            api.SetForegroundWindow.assert_called_once_with(12)

    def test_failed_bridge_operation_returns_to_chat_without_stealing_other_app_focus(self):
        clicks = []
        chat = _tab('微信')
        before = _info(tabs=[('微信', chat)])
        after = _info(rows=[('Peer', object())], tabs=[('微信', chat)])
        sender = SimpleNamespace(hwnd=42, click_screen=lambda x, y: clicks.append((x, y)))
        with patch.object(bg_sender, '_foreground_hwnd', return_value=99), \
                patch.object(bg_sender, '_last_input_tick', return_value=10), \
                patch.object(bg_sender, 'WeChatSender', return_value=sender), \
                patch.object(bg_sender.user32, 'IsWindow', return_value=True), \
                patch.object(bg_sender.user32, 'IsIconic', return_value=False), \
                patch.object(bg_sender.user32, 'IsWindowVisible', return_value=True), \
                patch.object(bg_sender.user32, 'SetForegroundWindow') as restore_foreground, \
                patch.object(bg_sender, 'read_ui', side_effect=[before, after]), \
                patch.object(bg_sender.time, 'sleep'):
            with self.assertRaises(ValueError), bg_sender._restore_minimized(42, recover_chat_page=True) as watch:
                watch.started_input = 10
                watch.changed = True
                raise ValueError()
        self.assertEqual(clicks, [(30, 120)])
        restore_foreground.assert_not_called()

    def test_user_input_after_activation_does_not_restore_old_foreground(self):
        with patch.object(bg_sender, 'user32') as api, \
                patch.object(bg_sender, '_last_input_tick', return_value=11):
            api.IsIconic.return_value = False
            api.IsWindowVisible.return_value = True
            api.GetForegroundWindow.side_effect = [12, 42, 99]
            with bg_sender._restore_minimized(42) as watch:
                watch.started_input = 10
                watch.changed = True
            api.SetForegroundWindow.assert_not_called()

    def test_user_takeover_schedules_restore_after_the_operation_stops(self):
        with patch.object(bg_sender, '_foreground_hwnd', return_value=99), \
                patch.object(bg_sender, '_last_input_tick', return_value=11), \
                patch.object(bg_sender, '_schedule_deferred_chat_restore') as schedule, \
                patch.object(bg_sender.user32, 'IsIconic', return_value=False), \
                patch.object(bg_sender.user32, 'IsWindowVisible', return_value=True):
            with bg_sender._restore_minimized(42) as watch:
                watch.started_input = 10
                watch.changed = True
        schedule.assert_called_once_with(42)

    def test_idle_restore_returns_to_chat_in_background_after_user_leaves(self):
        clicks = []
        chat = _tab('微信')
        before = _info(tabs=[('微信', chat)])
        after = _info(rows=[('Peer', object())], tabs=[('微信', chat)])
        sender = SimpleNamespace(hwnd=42, click_screen=lambda x, y: clicks.append((x, y)))
        with patch.object(bg_sender, '_foreground_hwnd', return_value=99), \
                patch.object(bg_sender, '_last_input_tick', return_value=10), \
                patch.object(bg_sender, '_WriteGuard', return_value=nullcontext()), \
                patch.object(bg_sender, 'WeChatSender', return_value=sender), \
                patch.object(bg_sender.user32, 'IsWindow', return_value=True), \
                patch.object(bg_sender.user32, 'IsIconic', return_value=False), \
                patch.object(bg_sender.user32, 'IsWindowVisible', return_value=True), \
                patch.object(bg_sender, 'read_ui', side_effect=[before, after]), \
                patch.object(bg_sender.time, 'sleep'):
            self.assertTrue(bg_sender._restore_chat_page_when_idle(42, 10))
        self.assertEqual(clicks, [(30, 120)])

    def test_picks_wechat_tab_not_first(self):
        chat = _tab('微信')
        other = _tab('通讯录', left=100)
        self.assertIs(bg_sender._chat_tab_target(_info(tabs=[('通讯录', other), ('微信', chat)])), chat)

    def test_falls_back_to_first_tab(self):
        first = _tab('通讯录')
        self.assertIs(bg_sender._chat_tab_target(_info(tabs=[('通讯录', first)])), first)

    def test_no_tabs(self):
        self.assertIsNone(bg_sender._chat_tab_target(_info()))


class EnsureChatPageTest(unittest.TestCase):
    def setUp(self):
        self.clicked = []
        self.sender = SimpleNamespace(
            hwnd=1,
            click_screen=lambda x, y: self.clicked.append((x, y)),
        )

    def test_clicks_chat_tab_then_reads_session_list(self):
        chat = _tab('微信')
        before = _info(tabs=[('微信', chat)])
        after = _info(rows=[('Peer', object())], tabs=[('微信', chat)])
        with patch.object(bg_sender, 'read_ui', side_effect=[after]), \
                patch.object(bg_sender.time, 'sleep'):
            out = bg_sender._ensure_chat_page(self.sender, before, timeout=0)
        self.assertEqual(self.clicked, [(30, 120)])
        self.assertEqual(out['rows'][0][0], 'Peer')

    def test_no_tab_does_not_click(self):
        with patch.object(bg_sender, 'read_ui') as read:
            out = bg_sender._ensure_chat_page(self.sender, _info(), timeout=0)
        self.assertEqual(out['rows'], [])
        self.assertEqual(self.clicked, [])
        read.assert_not_called()

    def test_already_on_chat_page_does_not_click(self):
        info = _info(rows=[('Peer', object())], tabs=[('微信', _tab('微信'))])
        with patch.object(bg_sender, 'read_ui') as read:
            out = bg_sender._ensure_chat_page(self.sender, info)
        self.assertIs(out, info)
        self.assertEqual(self.clicked, [])
        read.assert_not_called()

    def test_force_exits_open_chat_to_reveal_list(self):
        chat = _tab('微信')
        before = _info(edit=object(), chat='Other', tabs=[('微信', chat)])
        after = _info(rows=[('Peer', object())], tabs=[('微信', chat)])
        with patch.object(bg_sender, 'read_ui', side_effect=[after]), \
                patch.object(bg_sender.time, 'sleep'):
            out = bg_sender._ensure_chat_page(self.sender, before, timeout=0, force=True)
        self.assertEqual(self.clicked, [(30, 120)])
        self.assertEqual(out['rows'][0][0], 'Peer')


class ForegroundRecoveryTest(unittest.TestCase):
    def test_recovers_chat_page_in_background_without_changing_foreground(self):
        state = {'foreground': 99, 'input_tick': 10, 'clicks': []}
        chat = _tab('微信')
        sender = SimpleNamespace(hwnd=1, click_screen=lambda x, y: state['clicks'].append((x, y)))
        watch = SimpleNamespace(changed=True, user_takeover=False, started_input=10)
        after = _info(rows=[('Peer', object())], tabs=[('微信', chat)])
        with patch.object(bg_sender, '_foreground_hwnd', side_effect=lambda: state['foreground']), \
                patch.object(bg_sender, '_last_input_tick', side_effect=lambda: state['input_tick']), \
                patch.object(bg_sender.user32, 'IsWindow', return_value=True), \
                patch.object(bg_sender.user32, 'IsWindowVisible', return_value=True), \
                patch.object(bg_sender.user32, 'IsIconic', return_value=False), \
                patch.object(bg_sender, 'read_ui', return_value=after), \
                patch.object(bg_sender.time, 'sleep'):
            recovered = bg_sender._recover_chat_page_after_activation(
                sender, _info(tabs=[('微信', chat)]), watch)
        self.assertEqual(state['clicks'], [(30, 120)])
        self.assertEqual(state['foreground'], 99)
        self.assertEqual(recovered['rows'][0][0], 'Peer')

    def test_user_input_during_activation_skips_page_recovery(self):
        clicks = []
        sender = SimpleNamespace(hwnd=1, click_screen=lambda x, y: clicks.append((x, y)))
        watch = SimpleNamespace(changed=True, user_takeover=True, started_input=10)
        info = _info(tabs=[('微信', _tab('微信'))])
        with patch.object(bg_sender, '_last_input_tick', return_value=11), \
                patch.object(bg_sender.user32, 'IsWindow') as is_window:
            recovered = bg_sender._recover_chat_page_after_activation(sender, info, watch)
        self.assertIs(recovered, info)
        self.assertEqual(clicks, [])
        is_window.assert_not_called()

    def test_user_input_just_before_navigation_cancels_background_click(self):
        ticks = iter((10, 11))
        clicks = []
        sender = SimpleNamespace(hwnd=1, click_screen=lambda x, y: clicks.append((x, y)))
        class Watch:
            changed = True
            started_input = 10

            @property
            def user_takeover(self):
                return next(ticks) != self.started_input

        watch = Watch()
        info = _info(tabs=[('微信', _tab('微信'))])
        after = _info(rows=[('Peer', object())])
        with patch.object(bg_sender, '_last_input_tick', side_effect=lambda: next(ticks)), \
                patch.object(bg_sender.user32, 'IsWindow', return_value=True), \
                patch.object(bg_sender.user32, 'IsWindowVisible', return_value=True), \
                patch.object(bg_sender.user32, 'IsIconic', return_value=False), \
                patch.object(bg_sender, 'read_ui', return_value=after), \
                patch.object(bg_sender.time, 'sleep'):
            bg_sender._recover_chat_page_after_activation(sender, info, watch)
        self.assertEqual(clicks, [])

    def test_foreground_watch_distinguishes_bridge_activation_from_user_input(self):
        watch = bg_sender._ForegroundWatch(42)
        watch.started_input = 10
        watch.changed = True
        with patch.object(bg_sender, '_last_input_tick', return_value=10):
            self.assertFalse(watch.user_takeover)
        with patch.object(bg_sender, '_last_input_tick', return_value=11):
            self.assertTrue(watch.user_takeover)

if __name__ == '__main__':
    unittest.main()
