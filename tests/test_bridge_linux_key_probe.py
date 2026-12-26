import os
import unittest
from unittest import mock

from bridge_linux import key_probe
from bridge_linux.version_gate import ClientInfo


class KeyProbeTests(unittest.TestCase):
    def test_probe_passes_explicit_budget_and_reports_scan_coverage(self):
        def scan(pid, account, **kwargs):
            self.assertEqual(kwargs['max_bytes'], 2048 * 1024 * 1024)
            kwargs['diagnostics'].update(scanComplete=False, budgetExhausted=True)
            return {}
        # 显式开启内存读取以验证旧探测路径的预算与覆盖率汇报
        with mock.patch.dict(os.environ, {'WHALE_ALLOW_WECHAT_MEMORY_READ': '1'}), \
             mock.patch.object(key_probe, 'check_client_version', return_value=ClientInfo('wechat', '4.1.13.29')), \
             mock.patch.object(key_probe, '_wechat_pids', return_value=[123]), \
             mock.patch.object(key_probe, 'find_accounts', return_value=[]), \
             mock.patch.object(key_probe, 'select_account_for_process', return_value=object()), \
             mock.patch.object(key_probe, 'db_page_map', return_value={'fixture.db': bytes(4096)}), \
             mock.patch.object(key_probe.os, 'open', return_value=42), \
             mock.patch.object(key_probe.os, 'close'), \
             mock.patch.object(key_probe, 'scan_process_memory', side_effect=scan):
            result = key_probe.probe(max_mib=2048)
        self.assertEqual(result['reason'], 'scan_incomplete')
        self.assertTrue(result['scan']['budgetExhausted'])

    def test_denied_memory_never_runs_scanner_or_logs_account(self):
        with mock.patch.dict(os.environ, {'WHALE_ALLOW_WECHAT_MEMORY_READ': '1'}), \
             mock.patch.object(key_probe, 'check_client_version', return_value=ClientInfo('wechat', '4.1.13.29')), \
             mock.patch.object(key_probe, '_wechat_pids', return_value=[123]), \
             mock.patch.object(key_probe, 'find_accounts', return_value=[]), \
             mock.patch.object(key_probe, 'select_account_for_process', return_value=object()), \
             mock.patch.object(key_probe, 'db_page_map', return_value={'fixture.db': bytes(4096)}), \
             mock.patch.object(key_probe.os, 'open', side_effect=PermissionError(13, 'denied')), \
             mock.patch.object(key_probe, 'scan_process_memory') as scan:
            result = key_probe.probe()
        self.assertEqual(result['reason'], 'memory_access_denied')
        self.assertEqual(result['errno'], 13)
        self.assertEqual(result['verifiedKeyCount'], 0)
        self.assertNotIn('account', result)
        scan.assert_not_called()

    def test_multiple_processes_are_not_guessed(self):
        with mock.patch.dict(os.environ, {'WHALE_ALLOW_WECHAT_MEMORY_READ': '1'}), \
             mock.patch.object(key_probe, 'check_client_version', return_value=ClientInfo('wechat', '4.1.13.29')), \
             mock.patch.object(key_probe, '_wechat_pids', return_value=[1, 2]):
            self.assertEqual(key_probe.probe()['reason'], 'wechat_process_not_unique')
