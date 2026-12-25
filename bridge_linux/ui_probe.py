"""Keep native display connections out of the long-lived supervisor."""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace
from typing import Any, Mapping

from .login import LoginSnapshot
from .runtime_control import ControlError


def probe(action: str, session: Any, environ: Mapping[str, str], operation: str = '') -> dict:
    request = {'action': action, 'operation': operation,
               'running': bool(session is not None and session.status().state == 'running')}
    try:
        result = subprocess.run(
            [sys.executable, '-B', '-m', 'bridge_linux.ui_probe'],
            input=json.dumps(request), text=True, encoding='utf-8', capture_output=True,
            env=dict(environ), cwd=Path(__file__).resolve().parents[1], timeout=20,
        )
    except subprocess.TimeoutExpired as exc:
        raise ControlError('ui_probe_timeout', 'WeChat UI inspection timed out', 409) from exc
    except OSError as exc:
        raise ControlError('ui_probe_failed', 'WeChat UI worker could not start', 409) from exc
    if result.returncode or len(result.stdout) > 1024 * 1024:
        raise ControlError('ui_probe_failed', 'WeChat UI worker exited without a valid response', 409)
    try:
        response = json.loads(result.stdout.strip().splitlines()[-1])
        if response.get('ok') is True and isinstance(response.get('result'), dict):
            return response['result']
        code = response.get('code')
        if isinstance(code, str) and code:
            raise ControlError(code, 'WeChat UI operation requires attention', 409)
    except (ValueError, IndexError, AttributeError):
        pass
    raise ControlError('ui_probe_failed', 'WeChat UI worker returned an invalid response', 409)


def login_status(session: Any, environ: Mapping[str, str]) -> LoginSnapshot:
    return LoginSnapshot(**probe('login-status', session, environ))


def capture_login_qr(session: Any, environ: Mapping[str, str]) -> dict:
    return probe('login-qr', session, environ)


def login_action(session: Any, operation: str, environ: Mapping[str, str]) -> dict:
    return probe('login-action', session, environ, operation)


def _inspect(request: dict) -> dict:
    from .login import capture_login_qr as capture, login_action as click, login_status as status

    session = SimpleNamespace(status=lambda: SimpleNamespace(
        state='running' if request.get('running') is True else 'stopped'))
    action = request.get('action')
    if action == 'login-status':
        return status(session).as_dict()
    if action == 'login-qr':
        return capture(session)
    if action == 'login-action':
        return click(session, str(request.get('operation') or ''))
    if action == 'update-notice':
        from .atspi import AtspiWechat

        if session is None or session.status().state != 'running':
            return {'status': 'unavailable', 'dismissed': False}
        return AtspiWechat().release_notice_status()
    if action == 'dismiss-notice':
        from .notices import dismiss_notice
        if session.status().state != 'running':
            return {'status': 'unavailable', 'dismissed': False}
        return dismiss_notice()
    if action == 'recovery':
        from .atspi import AtspiWechat, _clear
        from .navigator import AtspiNavigationAdapter
        from .x11 import X11WindowController

        checks = dict.fromkeys(('loggedIn', 'target', 'draft', 'focus'), False)
        checks['loggedIn'] = status(session).status == 'logged_in'
        if not checks['loggedIn']:
            return checks
        client = AtspiWechat()
        nodes = client.nodes()
        checks['target'] = bool(nodes.title and AtspiNavigationAdapter(client).selected_row() == nodes.title)
        checks['draft'] = _clear(nodes.input_node)
        controller = X11WindowController()
        window = controller.find_main_window(int(nodes.application.get_process_id()), nodes.title)
        controller.assert_foreground(window)
        checks['focus'] = True
        return checks
    raise ControlError('unknown_ui_probe', 'unsupported UI inspection')


def main() -> int:
    try:
        request = json.loads(sys.stdin.read(4096))
        result = _inspect(request)
        response = {'ok': True, 'result': result}
    except Exception as exc:
        response = {'ok': False, 'code': str(getattr(exc, 'code', 'ui_probe_failed'))}
    print(json.dumps(response, ensure_ascii=True), flush=True)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
