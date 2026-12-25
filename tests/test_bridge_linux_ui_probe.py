import os
import subprocess
import unittest
from types import SimpleNamespace
from unittest import mock

from bridge_linux.runtime_control import ControlError
from bridge_linux.ui_probe import probe
import test_bridge_linux_supervisor as supervisor_tests


class UiProbeTests(unittest.TestCase):
    def test_native_crash_becomes_control_error_without_exposing_output(self):
        result = SimpleNamespace(returncode=-11, stdout='', stderr='private native dump')
        with mock.patch('bridge_linux.ui_probe.subprocess.run', return_value=result):
            with self.assertRaises(ControlError) as caught:
                probe('login-qr', None, os.environ)
        self.assertEqual(caught.exception.code, 'ui_probe_failed')
        self.assertNotIn('private', str(caught.exception))

    def test_timeout_and_invalid_response_fail_closed(self):
        for result in [subprocess.TimeoutExpired('worker', 20),
                       SimpleNamespace(returncode=0, stdout='not json')]:
            with self.subTest(result=result):
                runner = mock.Mock(side_effect=result) if isinstance(result, Exception) else mock.Mock(return_value=result)
                with mock.patch('bridge_linux.ui_probe.subprocess.run', runner):
                    with self.assertRaises(ControlError):
                        probe('recovery', None, os.environ)

    def test_dispatch_uses_current_session_environment_on_every_probe(self):
        fixture = supervisor_tests.LinuxSupervisorLifecycleTests()
        self.addCleanup(fixture.doCleanups)
        runtime, _, _ = fixture.make_runtime()
        runtime.start_components()
        result = SimpleNamespace(returncode=0, stdout='{"ok":true,"result":{"status":"awaiting_scan","reason":"qr_view_visible"}}')
        with mock.patch('bridge_linux.ui_probe.subprocess.run', return_value=result) as run:
            runtime.dispatch('login-status', {})
            first = run.call_args.kwargs['env']
            runtime._session = SimpleNamespace(environment={'DISPLAY': ':123', 'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/new-bus'},
                status=lambda: SimpleNamespace(state='running'))
            runtime.dispatch('login-status', {})
            second = run.call_args.kwargs['env']
        self.assertEqual(first['DISPLAY'], ':99')
        self.assertEqual(second['DISPLAY'], ':123')
        self.assertEqual(second['DBUS_SESSION_BUS_ADDRESS'], 'unix:path=/new-bus')

    def test_real_worker_returns_unavailable_without_importing_native_display(self):
        result = probe('login-status', None, os.environ)
        self.assertEqual(result['status'], 'unavailable')
        self.assertFalse(result['automaticSend'])

    def test_notice_probe_is_unavailable_when_session_is_stopped(self):
        result = probe('update-notice', None, os.environ)
        self.assertEqual(result, {'status': 'unavailable', 'dismissed': False})
