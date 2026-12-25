# -*- coding: utf-8 -*-
"""psutil 的 open_files 在个别微信句柄上不返回，不能让它拖死桥接。

2026-12-21 现场：桥接启动线程停在 threading.Thread.start 等新线程拿 GIL，
心跳线程停在 psutil.Process(pid).open_files()，bridge-ready.json 永远不刷新。
这里锁住：查询走子进程、带超时，超时就当查不到（返回 None），不阻塞调用方。
"""
import json
import os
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

    def test_reused_window_handle_is_not_bound_to_a_stale_pid(self):
        self.g.WINDOW_HWND = 0
        self.files = {1: ['chosen'], 2: ['other']}
        for current in [(0, 3), OSError('window gone')]:
            with patch.object(sys.modules['win32process'], 'GetWindowThreadProcessId',
                              side_effect=[current]):
                self.assertFalse(self.bot.pick_account_window(force=True))
                self.bot.rebind_uia.assert_not_called()

    def test_process_enumeration_runtime_error_means_unknown_accounts(self):
        failure = RuntimeError('SystemExtendedHandleInformation buffer too big')
        for source in ('enumeration', 'account_probe'):
            with self.subTest(source=source):
                if source == 'enumeration':
                    sys.modules['psutil'].process_iter = Mock(side_effect=failure)
                else:
                    self.files = {1: ['chosen']}
                    sys.modules['psutil'].process_iter = Mock(return_value=[
                        types.SimpleNamespace(pid=i, info={'name': 'Weixin.exe'})
                        for i in range(1, 7)
                    ])
                    self.enterContext(patch.object(proc_files, 'open_files', side_effect=failure))
                self.assertIsNone(self.bot._logged_in_account_dirs())


if __name__ == '__main__':
    unittest.main()
