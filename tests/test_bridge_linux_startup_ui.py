import tempfile
import unittest
from pathlib import Path
from unittest import mock

from bridge_linux.login import LoginSnapshot
from bridge_linux.runtime_control import ControlError, ControlLease
from bridge_linux.startup_ui import RememberedLogin


class StartupLoginTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.lease = ControlLease(Path(directory.name) / 'lease.json')
        self.flow = RememberedLogin()
        self.env = {'WHALE_AUTO_LOGIN': '1'}
        self.status = mock.patch('bridge_linux.startup_ui.login_status').start()
        self.click = mock.patch('bridge_linux.startup_ui.login_action').start()
        self.addCleanup(mock.patch.stopall)

    def tick(self, status):
        self.status.return_value = LoginSnapshot(status, 'test')
        self.flow.tick(None, self.env, self.lease)

    def test_disabled_never_inspects_or_clicks(self):
        self.flow.tick(None, {}, self.lease)
        self.status.assert_not_called()
        self.click.assert_not_called()

    def test_phone_qr_and_logged_in_never_click(self):
        for status in ('awaiting_phone', 'awaiting_scan', 'logged_in', 'verification_required'):
            self.tick(status)
        self.click.assert_not_called()

    def test_remembered_login_clicks_once_even_when_resume_check_is_pending(self):
        self.lease.mark_recovery(reason='startup')
        self.tick('awaiting_login')
        self.tick('awaiting_login')
        self.click.assert_called_once_with(None, 'continue', self.env)
        self.assertTrue(self.lease.snapshot()['recoveryRequired'])

    def test_manual_controller_prevents_even_inspection(self):
        self.lease.claim('browser')
        with self.assertRaises(ControlError):
            self.tick('awaiting_login')
        self.status.assert_not_called()
        self.click.assert_not_called()

    def test_failed_click_is_not_repeated_until_login_episode_changes(self):
        self.click.side_effect = ControlError('failed', 'failed')
        with self.assertRaises(ControlError):
            self.tick('awaiting_login')
        self.tick('awaiting_login')
        self.assertEqual(self.click.call_count, 1)
        self.tick('logged_in')
        self.click.side_effect = None
        self.tick('awaiting_login')
        self.assertEqual(self.click.call_count, 2)
