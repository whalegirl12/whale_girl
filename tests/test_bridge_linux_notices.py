import unittest
from unittest import mock
from types import SimpleNamespace

from bridge_linux import notices
from test_bridge_linux_atspi import FakeNode


def notice(label='当前版本已经是最新版本'):
    return FakeNode('', 'filler', [FakeNode(label, 'label'),
        FakeNode('我知道了', 'push button', bounds=(120, 150, 80, 30))], bounds=(100, 100, 200, 120))


class NoticeTests(unittest.TestCase):
    def setUp(self):
        self.visible = mock.patch.object(notices, '_visible', return_value=True).start()
        mock.patch.object(notices, '_bounds', side_effect=lambda node: node.bounds).start()
        self.addCleanup(mock.patch.stopall)

    def test_unnamed_information_popup_is_identified(self):
        self.assertEqual(len(notices._candidate([notice()])), 1)

    def test_logout_confirmation_and_version_only_popup_are_ignored(self):
        for text in ('退出登录后将无法收到新消息，确定退出登录?', '微信 4.1.13', '删除聊天记录?'):
            self.assertEqual(notices._candidate([notice(text)]), [])

    def test_release_notes_require_version_and_unique_close(self):
        root = notice('更新说明')
        self.assertEqual(notices._candidate([root]), [])
        root.children.append(FakeNode('微信 4.1.13', 'label'))
        self.assertEqual(len(notices._candidate([root])), 1)
        root.children.append(FakeNode('关闭', 'push button'))
        self.assertEqual(notices._candidate([root]), [])

    def test_hidden_popup_is_ignored(self):
        self.visible.return_value = False
        self.assertEqual(notices._candidate([notice()]), [])

    def run_close(self, ids, fresh=None):
        root = notice()
        app = mock.MagicMock()
        app.__iter__.side_effect = lambda: iter([root])
        app.get_process_id.return_value = 28
        client = mock.Mock()
        client.find_application.return_value = app
        window = SimpleNamespace(xid=123, pid=28, bounds=(150,150,300,180))
        with mock.patch.object(notices, 'client_window_ids', side_effect=ids), \
             mock.patch.object(notices, 'window_info', return_value=window), \
             mock.patch.object(notices, 'X11WindowController', autospec=True), \
             mock.patch.object(notices.subprocess, 'run') as click, \
             mock.patch.object(notices.time, 'sleep'), \
             mock.patch.object(notices, '_logged_in_shell', return_value=True):
            if fresh is not None:
                client.find_application.side_effect = [app, fresh]
            result = notices.dismiss_notice(client)
        return result, click

    def test_close_verified_by_native_window_disappearance(self):
        result, click = self.run_close([[123], []])
        self.assertEqual(result, {'status':'dismissed', 'dismissed':True, 'mainReady':True})
        click.assert_called_once()
        self.assertNotIn('Escape', repr(click.call_args))

    def test_stale_accessible_without_native_window_never_clicks(self):
        result, click = self.run_close([[]])
        self.assertEqual(result['status'], 'window_unverified')
        click.assert_not_called()

    def test_changed_dialog_never_clicks(self):
        result, click = self.run_close([[123]], fresh=[])
        self.assertEqual(result['status'], 'changed')
        click.assert_not_called()

    def test_failed_close_is_not_reported_as_dismissed(self):
        result, click = self.run_close([[123]] * 11)
        self.assertEqual(result['status'], 'close_failed')
        self.assertFalse(result['dismissed'])
