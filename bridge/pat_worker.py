"""Run one WeChat UIA poke in a disposable process."""
import json
import os
import sys


def execute(payload, *, driver_factory=None, activate=None, window_pid=None, pause=None):
    hwnd = payload.get('hwnd')
    chat = str(payload.get('chat') or '').strip()
    keys = payload.get('keys')
    if type(hwnd) is not int or hwnd <= 0 or not chat or not isinstance(keys, list):
        return {'ok': False, 'reason': 'invalid_request'}
    if payload.get('mode') not in ('probe', 'poke'):
        return {'ok': False, 'reason': 'invalid_request'}
    try:
        if (window_pid is not None and payload.get('pid')
                and window_pid(hwnd) != payload.get('pid')):
            return {'ok': False, 'reason': 'window_mismatch'}
        if activate is not None and not activate(hwnd):
            return {'ok': False, 'reason': 'window_unavailable'}
        if driver_factory is None:
            from wechatauto.uia_driver import WeChatUIA
            driver_factory = lambda target: WeChatUIA(hwnd=target)
        driver = driver_factory(hwnd)
        if not driver.ensure_window():
            return {'ok': False, 'reason': 'window_unavailable'}
        bound_hwnd = int(getattr(driver, 'hwnd', 0) or 0)
        if bound_hwnd and bound_hwnd != hwnd:
            return {'ok': False, 'reason': 'window_mismatch'}
        if window_pid is not None:
            actual_pid = window_pid(hwnd)
            if not actual_pid:
                return {'ok': False, 'reason': 'window_unavailable'}
            if payload.get('pid') and actual_pid != payload.get('pid'):
                return {'ok': False, 'reason': 'window_mismatch'}
        if (not callable(getattr(driver, 'poke', None))
                or not callable(getattr(driver, '_find_friend_avatar', None))):
            return {'ok': False, 'reason': 'wechatauto_api_missing'}
        try:
            from send_state import _chat_identity_level
            current = driver.current_chat()
            if _chat_identity_level(current, keys) is None:
                if payload.get('mode') == 'probe' and payload.get('allow_open') is True:
                    if not driver.open_chat(keys):
                        return {'ok': False, 'reason': 'chat_not_opened'}
                    current = driver.current_chat()
                elif payload.get('mode') == 'probe':
                    return {'ok': False, 'reason': 'send_busy'}
                if _chat_identity_level(current, keys) is None:
                    return {'ok': False, 'reason': 'chat_mismatch'}
        except Exception:
            return {'ok': False, 'reason': 'uia_unavailable'}
        if payload.get('mode') == 'probe':
            scrolled = False
            try:
                dpi = int(payload.get('dpi') or 96)
                avatar = driver._find_friend_avatar(dpi)
                if avatar is None:
                    rows = driver._message_list()
                    if rows is not None:
                        rows.WheelUp(ratioX=0.5, ratioY=0.5, wheelTimes=3)
                        scrolled = True
                        (pause or __import__('time').sleep)(0.6)
                        avatar = driver._find_friend_avatar(dpi)
                return {'ok': avatar is not None,
                        'reason': 'row_found' if avatar is not None else 'no_friend_row'}
            except Exception:
                return {'ok': False, 'reason': 'probe_failed'}
            finally:
                if scrolled:
                    try:
                        driver.scroll_message_list_to_bottom(max_rounds=3)
                    except Exception:
                        pass
        ok = bool(driver.poke())
        return {'ok': ok, 'reason': 'submitted' if ok else 'poke_failed'}
    except Exception:
        return {'ok': False, 'reason': 'uia_unavailable'}


def _run():
    request = json.loads(sys.stdin.buffer.read(8192).decode('utf-8'))
    from pathlib import Path
    bridge_dir = str(Path(__file__).resolve().parent)
    if bridge_dir not in sys.path:
        sys.path.insert(0, bridge_dir)
    compat_dir = str(Path(bridge_dir) / 'compat')
    if compat_dir not in sys.path:
        sys.path.insert(0, compat_dir)
    try:
        import uia_compat
        uia_compat.apply(verbose=False)
        uia_compat.pin_window(request['hwnd'])
    except Exception:
        pass
    try:
        from wechatauto.param import WxParam
        WxParam.ENABLE_FILE_LOGGER = False
        from wechatauto.logger import wxlog
        handler = getattr(wxlog, 'file_handler', None)
        if handler is not None:
            import logging
            logging.getLogger().removeHandler(handler)
            handler.close()
            wxlog.file_handler = None
    except Exception:
        pass
    from window_activation import install, activate
    install()
    import win32gui
    import win32process
    import psutil
    try:
        import ctypes
        from ctypes import wintypes
        request['dpi'] = int(ctypes.windll.user32.GetDpiForWindow(wintypes.HWND(request['hwnd'])) or 96)
    except Exception:
        request['dpi'] = 96

    def window_pid(hwnd):
        if not win32gui.IsWindow(hwnd):
            return None
        return win32process.GetWindowThreadProcessId(hwnd)[1]

    def activate_target(hwnd):
        pid = window_pid(hwnd)
        if not pid or (request.get('pid') and pid != request['pid']):
            return False
        try:
            if not psutil.Process(pid).name().lower().startswith('weixin'):
                return False
        except Exception:
            return False
        return activate(hwnd)

    return execute(request, activate=activate_target, window_pid=window_pid)


if __name__ == '__main__':
    try:
        from contextlib import redirect_stdout
        with redirect_stdout(sys.stderr):
            result = _run()
    except Exception:
        result = {'ok': False, 'reason': 'worker_error'}
    sys.stdout.write(json.dumps(result, separators=(',', ':')))
