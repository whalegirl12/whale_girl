import sys
import types
import unittest
sys.path.insert(0, 'bridge')
from pat_worker import execute

class Driver:
    def __init__(self, chat='Target', ok=True, avatar=(20, 30)):
        self.chat, self.ok, self.avatar, self.calls = chat, ok, avatar, 0
        self.rows = types.SimpleNamespace(WheelUp=lambda **kwargs: None)
        self.restored = 0
    def ensure_window(self): return True
    def current_chat(self): return self.chat
    def open_chat(self, _keys): self.chat = 'Target'; return True
    def _find_friend_avatar(self, _dpi=96): return self.avatar
    def _message_list(self): return self.rows
    def scroll_message_list_to_bottom(self, max_rounds=3): self.restored += 1
    def poke(self): self.calls += 1; return self.ok

class PatWorkerTests(unittest.TestCase):
    def request(self, **kwargs):
        return {'mode': 'poke', 'hwnd': 123, 'pid': 77,
                'chat': 'Target', 'keys': ['Target'], **kwargs}

    def test_poke_checks_window_and_chat_before_action(self):
        driver = Driver()
        activated = []
        result = execute(self.request(), driver_factory=lambda hwnd: driver,
                         activate=lambda hwnd: activated.append(hwnd) or True,
                         window_pid=lambda hwnd: 77)
        self.assertEqual(result, {'ok': True, 'reason': 'submitted'})
        self.assertEqual(driver.calls, 1)
        self.assertEqual(activated, [123])

    def test_wrong_chat_never_pokes(self):
        driver = Driver('Other')
        result = execute(self.request(), driver_factory=lambda hwnd: driver,
                         activate=lambda hwnd: True, window_pid=lambda hwnd: 77)
        self.assertEqual(result['reason'], 'chat_mismatch')
        self.assertEqual(driver.calls, 0)

    def test_wrong_window_process_never_pokes(self):
        driver = Driver()
        result = execute(self.request(), driver_factory=lambda hwnd: driver,
                         activate=lambda hwnd: True, window_pid=lambda hwnd: 88)
        self.assertEqual(result['reason'], 'window_mismatch')
        self.assertEqual(driver.calls, 0)

    def test_probe_opens_only_requested_chat_and_restores_scrolled_list(self):
        driver = Driver('Other', avatar=None)
        result = execute(self.request(mode='probe', allow_open=True, dpi=120),
                         driver_factory=lambda hwnd: driver, activate=lambda hwnd: True,
                         window_pid=lambda hwnd: 77, pause=lambda seconds: None)
        self.assertEqual(result['reason'], 'no_friend_row')
        self.assertEqual(driver.chat, 'Target')
        self.assertEqual(driver.restored, 1)
        self.assertEqual(driver.calls, 0)

    def test_probe_refuses_to_change_chat_while_another_send_is_busy(self):
        driver = Driver('Other')
        result = execute(self.request(mode='probe', allow_open=False),
                         driver_factory=lambda hwnd: driver, activate=lambda hwnd: True,
                         window_pid=lambda hwnd: 77)
        self.assertEqual(result['reason'], 'send_busy')
        self.assertEqual(driver.chat, 'Other')

if __name__ == '__main__':
    unittest.main()
