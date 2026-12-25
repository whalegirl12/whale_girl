# -*- coding: utf-8 -*-
"""psutil 的 open_files 在个别微信句柄上不返回，不能让它拖死桥接。

2026-12-21 现场：桥接启动线程停在 threading.Thread.start 等新线程拿 GIL，
心跳线程停在 psutil.Process(pid).open_files()，bridge-ready.json 永远不刷新。
这里锁住：查询走子进程、带超时，超时就当查不到（返回 None），不阻塞调用方。
"""
import json
import os
import subprocess
import sys
import types
import unittest
from threading import RLock
from unittest.mock import Mock, patch

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(ROOT, 'bridge'))

# account_mixin 顶部是 `import engine as G`，engine 会拉起整条运行时；单元测试只用到
# G.os / G.json，所以先塞一个最小替身，用完还原（避免污染后面的 bridge_ast）。
_prev_engine = sys.modules.get('engine')
if _prev_engine is None:
    _stub = types.ModuleType('engine')
    _stub.os = os
    _stub.json = json
    _stub.ROOT = ROOT
    sys.modules['engine'] = _stub

_prev_mixin = sys.modules.get('account_mixin')
import account_mixin  # noqa: E402
import proc_files  # noqa: E402

if _prev_mixin is None:
    sys.modules.pop('account_mixin', None)

if _prev_engine is None:
    sys.modules.pop('engine', None)
else:
    sys.modules['engine'] = _prev_engine


class _FakeDB:
    def __init__(self, account_dir):
        self.account_dir = account_dir


class _FakeBot(account_mixin.AccountMixin):
    def __init__(self, account_dir):
        self.db = _FakeDB(account_dir)


class OpenFilesQueryTest(unittest.TestCase):
    def test_timeout_returns_none_instead_of_blocking(self):
        with patch.object(proc_files.subprocess, 'run',
                          side_effect=subprocess.TimeoutExpired(['python'], 3)):
            self.assertIsNone(proc_files.open_files(1234))

    def test_timeout_is_passed_to_subprocess(self):
        done = subprocess.CompletedProcess(['python'], 0, stdout='[]', stderr='')
        with patch.object(proc_files.subprocess, 'run', return_value=done) as run:
            proc_files.open_files(1234, timeout=2.5)
        self.assertEqual(run.call_args.kwargs['timeout'], 2.5)

    def test_paths_are_parsed(self):
        done = subprocess.CompletedProcess(['python'], 0, stdout='["C:\\\\wx\\\\db"]', stderr='')
        with patch.object(proc_files.subprocess, 'run', return_value=done):
            self.assertEqual(proc_files.open_files(1234), ['C:\\wx\\db'])

    def test_failed_probe_returns_none(self):
        done = subprocess.CompletedProcess(['python'], 1, stdout='', stderr='boom')
        with patch.object(proc_files.subprocess, 'run', return_value=done):
            self.assertIsNone(proc_files.open_files(1234))


class WindowAccountMatchTest(unittest.TestCase):
    def test_timeout_means_unknown_account(self):
        bot = _FakeBot('wxid_aaa_1234')
        with patch.object(proc_files, 'open_files', return_value=None):
            self.assertIsNone(bot._window_account_matches(4321))

    def test_probe_runtime_error_means_unknown_account(self):
        bot = _FakeBot('wxid_aaa_1234')
        budget = Mock()
        budget.query.side_effect = RuntimeError('SystemExtendedHandleInformation buffer too big')
        with patch.object(proc_files, 'current_budget', return_value=budget):
            self.assertIsNone(bot._window_account_matches(4321))

    def test_owner_of_the_account_database_matches(self):
        account_dir = os.path.join('root', 'xwechat_files', 'wxid_aaa_1234')
        db = os.path.join(account_dir, 'db_storage', 'message', 'message_0.db')
        bot = _FakeBot(account_dir)
        with patch.object(proc_files, 'open_files', return_value=[db]):
            self.assertTrue(bot._window_account_matches(4321))

    def test_another_account_does_not_match(self):
        account_dir = os.path.join('root', 'xwechat_files', 'wxid_aaa_1234')
        other = os.path.join('root', 'xwechat_files', 'wxid_bbb_5678',
                             'db_storage', 'message', 'message_0.db')
        bot = _FakeBot(account_dir)
        with patch.object(proc_files, 'open_files', return_value=[other]):
            self.assertFalse(bot._window_account_matches(4321))


class MultiAccountTests(unittest.TestCase):
    def setUp(self):
        self.bot = _FakeBot('chosen')
        self.bot.acct = self.bot.db.account = 'chosen'
        self.bot.ACCOUNT = {'verified': False}
        self.bot.account_lock = RLock()
        self.bot.foreground_is_moments = lambda: False
        self.bot.rebind_uia = Mock()
        self.bot.ensure_uia_ready = Mock()
        self.bot._compat_mod = lambda: None
        self.bot._account_recent_names = lambda: ['shared', 'common']
        self.pids = {101: 1, 102: 2}
        self.files = {}
        self.elapsed = 0
        self.calls = []
        self.probe = Mock()
        self.probe._wechat_hwnds.side_effect = lambda: list(self.pids)
        self.probe._session_rows_of.return_value = [('shared', None), ('common', None)]
        self.probe._row_score = None
        stub = types.SimpleNamespace
        boot = stub(account_window_candidates=lambda *_: list(self.pids.items()))
        self.g = stub(WINDOW_HWND=101, uia_boot=boot, os=os, log=Mock(), safe_id=str, safe_name=str)
        modules = {
            'win32gui': stub(IsWindow=lambda h: h in self.pids),
            'win32process': stub(GetWindowThreadProcessId=lambda h: (0, self.pids[h])),
            'wechatauto.uia_driver': stub(WeChatUIA=lambda: self.probe),
            'psutil': stub(process_iter=lambda *_: [stub(pid=i, info={'name': 'Weixin.exe'})
                                                    for i in range(1, 7)], Error=OSError),
        }
        self.enterContext(patch.dict(sys.modules, modules))
        self.enterContext(patch.object(account_mixin, 'G', self.g))
        self.enterContext(patch('time.monotonic', lambda: self.elapsed))
        self.enterContext(patch.object(proc_files, 'open_files', self.read_files))

    def read_files(self, pid, timeout=3.0):
        self.calls.append(pid)
        if pid not in self.files:
            self.elapsed += timeout
            return None
        return [os.path.join(a, 'db_storage', 'msg.db') for a in self.files[pid]]

    def test_hung_configured_window_cannot_steal_other_accounts_reply(self):
        self.files[2] = ['chosen']
        self.assertTrue(self.bot.pick_account_window())
        self.bot.rebind_uia.assert_called_once_with(102)
        self.assertEqual(self.calls, [1, 2])
        self.assertLessEqual(self.elapsed, 3)

    def test_timeout_and_same_conversations_never_pin_another_account(self):
        self.files[1] = ['other']
        self.assertFalse(self.bot.pick_account_window())
        self.assertFalse(self.bot.ACCOUNT['verified'])
        self.bot.rebind_uia.assert_not_called()
        self.assertNotIn('没登录', self.bot.ACCOUNT['why'])
        self.assertLessEqual(self.elapsed, 3.001)
        self.assertEqual(len(self.calls), len(set(self.calls)))

    def test_same_pid_next_round_must_be_verified_again(self):
        self.files = {1: ['chosen'], 2: ['other']}
        self.assertTrue(self.bot.pick_account_window())
        self.files[1] = ['other']
        self.assertFalse(self.bot.pick_account_window(force=True))
        self.assertFalse(self.bot.ACCOUNT['verified'])
        self.assertEqual(self.calls.count(1), 2)
        self.bot.rebind_uia.assert_called_once_with(101)

    def test_auto_selection_does_not_pin_a_single_known_wrong_window(self):
        self.bot.acct = ''
        self.files = {1: ['other', 'chosen']}
        self.pids.pop(102)
        self.assertFalse(self.bot.pick_account_window())
        self.bot.rebind_uia.assert_not_called()

    def test_database_discovery_has_its_own_total_budget(self):
        import wechat_db
        self.assertEqual(wechat_db.resolve_db_dir(roots=[]), '')
        self.assertLessEqual(self.elapsed, 3.001)
        self.assertGreater(len(self.calls), 1)

    def test_reused_window_handle_is_not_bound_to_a_stale_pid(self):
        self.g.WINDOW_HWND = 0
        self.files = {1: ['chosen'], 2: ['other']}
        for current in [(0, 3), OSError('window gone')]:
            with patch.object(sys.modules['win32process'], 'GetWindowThreadProcessId',
                              side_effect=[current]):
                self.assertFalse(self.bot.pick_account_window(force=True))
                self.bot.rebind_uia.assert_not_called()

    def test_all_processes_hang_including_diagnostics(self):
        self.pids.update({103: 3, 104: 4, 105: 5})
        self.assertFalse(self.bot.pick_account_window())
        self.assertLessEqual(self.elapsed, 3.001)
        self.assertEqual(self.calls, [1, 2, 3, 4, 5])
        self.probe._hot_activate_accessibility.assert_not_called()
        self.bot.rebind_uia.assert_not_called()

    def test_process_enumeration_runtime_error_means_unknown_accounts(self):
        sys.modules['psutil'].process_iter = Mock(
            side_effect=RuntimeError('SystemExtendedHandleInformation buffer too big'))
        self.assertIsNone(self.bot._logged_in_account_dirs())

    def test_account_probe_runtime_error_means_unknown_accounts(self):
        self.files = {1: ['chosen']}
        with patch.object(proc_files, 'open_files',
                          side_effect=RuntimeError('SystemExtendedHandleInformation buffer too big')):
            self.assertIsNone(self.bot._logged_in_account_dirs())


if __name__ == '__main__':
    unittest.main()
