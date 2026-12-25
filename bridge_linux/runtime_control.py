"""Authenticated Unix-socket control and single-writer arbitration."""

from __future__ import annotations

import hmac
import json
import os
import secrets
import socket
import socketserver
import stat
import threading
import time
from contextlib import contextmanager
from functools import wraps
from pathlib import Path
from typing import Any, Callable, Mapping

from .paths import control_lease_file, runtime_socket_file, runtime_token_file
from .state_store import atomic_write_text, read_json, read_private_text, write_json

PROTOCOL_VERSION = 1
MAX_MESSAGE_BYTES = 512 * 1024
CONTROL_ACTIONS = frozenset({
    "kernel-endpoint",
    "status",
    "start",
    "stop",
    "stop-kernel",
    "restart-kernel",
    "restart-bridge",
    "restart-wechat",
    "restart-runtime",
    "diagnostics",
    "logs",
    "config-read",
    "config-save",
    "pairing-create",
    "pairing-revoke",
    "service-enable",
    "service-disable",
    "login-status",
    "login-qr",
    "login-action",
    "update-notice",
    "backup-create",
    "backup-inspect",
    "backup-restore",
    "migration-preflight",
    "control-claim",
    "control-release",
    "control-recover",
    "control-status",
})
READ_ONLY_ACTIONS = frozenset({
    "kernel-endpoint", "status", "diagnostics", "logs", "config-read", "login-status",
    "login-qr", "control-status", "update-notice",
})
RECOVERY_CHECKS = ("account", "target", "focus", "draft", "queue", "control")
_LEASE_LOCKS: dict[str, Any] = {}
_LEASE_LOCKS_GUARD = threading.Lock()


class ControlError(RuntimeError):
    def __init__(self, code: str, message: str, status: int = 409):
        super().__init__(message)
        self.code = code
        self.status = status


class ControlLease:
    """Persistent manual-control lease shared by all local clients."""

    VERSION = 1

    def __init__(self, path: Path | None = None):
        self.path = Path(path or control_lease_file())
        with _LEASE_LOCKS_GUARD:
            self._lock = _LEASE_LOCKS.setdefault(str(self.path.resolve()), threading.RLock())
        self._state = self._load()
        self._lock_depth = 0

    @contextmanager
    def _locked(self):
        with self._lock:
            if self._lock_depth:
                self._lock_depth += 1
                try:
                    yield
                finally:
                    self._lock_depth -= 1
                return
            self.path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            with self.path.with_name(self.path.name + '.lock').open('a+b') as lock:
                try:
                    import fcntl
                    fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
                except ImportError:
                    pass
                self._lock_depth = 1
                try:
                    self._state = self._load()
                    yield
                finally:
                    self._lock_depth = 0

    @contextmanager
    def automatic_write(self):
        # Manual claims and UI writes cross the same process-wide boundary.
        with self._locked():
            if not self.auto_allowed():
                raise ControlError('manual_control_active', 'automatic UI writes are paused')
            yield

    @contextmanager
    def login_maintenance(self):
        # Login cannot satisfy the normal logged-in recovery check. It still
        # shares the writer lock and must never override a manual controller.
        with self._locked():
            if self.snapshot()['owner']:
                raise ControlError('manual_control_active', 'login automation is paused')
            yield

    def _default(self) -> dict[str, Any]:
        return {
            "version": self.VERSION,
            "epoch": 0,
            "lease": None,
            "recoveryRequired": False,
            "recoveryReason": "",
            "updatedAt": 0.0,
        }

    def _load(self) -> dict[str, Any]:
        value = read_json(self.path, None)
        if not isinstance(value, dict) or value.get("version") != self.VERSION:
            return self._default()
        if value.get("lease") is not None and not isinstance(value.get("lease"), dict):
            return self._default()
        return {
            **self._default(),
            **value,
            "recoveryRequired": bool(value.get("recoveryRequired", False)),
            "epoch": int(value.get("epoch") or 0),
        }

    def _save(self) -> None:
        self._state["updatedAt"] = time.time()
        write_json(self.path, self._state)

    def _expire_locked(self, now: float) -> bool:
        lease = self._state.get("lease")
        if not isinstance(lease, dict):
            return False
        try:
            expires = float(lease.get("expiresAt") or 0)
        except (TypeError, ValueError):
            expires = 0
        if expires > now:
            return False
        self._state.update({
            "lease": None,
            "epoch": int(self._state.get("epoch") or 0) + 1,
            "recoveryRequired": True,
            "recoveryReason": "control_lease_expired",
        })
        self._save()
        return True

    def expire(self, now: float | None = None) -> bool:
        with self._locked():
            return self._expire_locked(time.time() if now is None else float(now))

    def snapshot(self, now: float | None = None) -> dict[str, Any]:
        with self._locked():
            self._expire_locked(time.time() if now is None else float(now))
            lease = self._state.get("lease")
            return {
                "owner": lease.get("owner") if isinstance(lease, dict) else "",
                "expiresAt": lease.get("expiresAt") if isinstance(lease, dict) else 0,
                "epoch": int(self._state.get("epoch") or 0),
                "recoveryRequired": bool(self._state.get("recoveryRequired")),
                "recoveryReason": str(self._state.get("recoveryReason") or ""),
                "autoAllowed": bool(
                    not isinstance(lease, dict)
                    and not self._state.get("recoveryRequired")
                ),
            }

    def auto_allowed(self, now: float | None = None) -> bool:
        return self.snapshot(now)["autoAllowed"]

    def claim(
        self,
        owner: str,
        *,
        ttl_seconds: int = 90,
        now: float | None = None,
    ) -> dict[str, Any]:
        owner = str(owner or "").strip()
        if not owner or len(owner) > 120 or any(ord(ch) < 32 for ch in owner):
            raise ControlError("control_owner_invalid", "invalid control owner")
        if not 15 <= int(ttl_seconds) <= 3600:
            raise ControlError("control_ttl_invalid", "control lease must be 15-3600 seconds")
        moment = time.time() if now is None else float(now)
        with self._locked():
            self._expire_locked(moment)
            current = self._state.get("lease")
            if isinstance(current, dict) and current.get("owner") != owner:
                raise ControlError(
                    "control_busy",
                    "another client already owns manual control",
                )
            self._state.update({
                "lease": {
                    "owner": owner,
                    "expiresAt": moment + int(ttl_seconds),
                    "claimedAt": float(current.get("claimedAt") or moment)
                    if isinstance(current, dict) else moment,
                    "epoch": int(self._state.get("epoch") or 0),
                },
            })
            self._save()
            return self.snapshot(moment)

    def release(
        self,
        owner: str,
        *,
        reason: str = "manual_release",
        now: float | None = None,
    ) -> dict[str, Any]:
        moment = time.time() if now is None else float(now)
        with self._locked():
            self._expire_locked(moment)
            current = self._state.get("lease")
            if not isinstance(current, dict) or current.get("owner") != str(owner):
                raise ControlError("control_not_owner", "manual control is not owned by this client")
            self._state.update({
                "lease": None,
                "epoch": int(self._state.get("epoch") or 0) + 1,
                "recoveryRequired": True,
                "recoveryReason": str(reason or "manual_release")[:120],
            })
            self._save()
            return self.snapshot(moment)

    def mark_recovery(
        self,
        *,
        reason: str,
        now: float | None = None,
    ) -> dict[str, Any]:
        moment = time.time() if now is None else float(now)
        with self._locked():
            self._expire_locked(moment)
            self._state.update({
                "lease": None,
                "epoch": int(self._state.get("epoch") or 0) + 1,
                "recoveryRequired": True,
                "recoveryReason": str(reason or "recovery_required")[:120],
            })
            self._save()
            return self.snapshot(moment)

    def recover(
        self,
        checks: Mapping[str, Any] | None,
        *,
        now: float | None = None,
        expected_epoch: int | None = None,
    ) -> dict[str, Any]:
        value = dict(checks or {})
        missing = [key for key in RECOVERY_CHECKS if value.get(key) is not True]
        if missing:
            raise ControlError(
                "control_recovery_incomplete",
                "recovery checks are incomplete: " + ", ".join(missing),
            )
        moment = time.time() if now is None else float(now)
        with self._locked():
            self._expire_locked(moment)
            if self._state.get('lease') is not None:
                raise ControlError('control_busy', 'release manual control before recovery')
            if expected_epoch is not None and self._state['epoch'] != expected_epoch:
                raise ControlError('control_changed', 'manual control changed during recovery; check again')
            self._state.update({
                "lease": None,
                "epoch": int(self._state.get("epoch") or 0) + 1,
                "recoveryRequired": False,
                "recoveryReason": "",
            })
            self._save()
            return self.snapshot(moment)


def automatic_ui_write(method):
    @wraps(method)
    def guarded(self, *args, **kwargs):
        control = getattr(self, 'control', None)
        if control is None:
            return method(self, *args, **kwargs)
        with control.automatic_write():
            return method(self, *args, **kwargs)
    return guarded


def token_matches(actual: str, expected: str) -> bool:
    return hmac.compare_digest(str(actual or ""), str(expected or ""))


def ensure_control_token(path: Path | None = None) -> tuple[Path, str]:
    target = Path(path or runtime_token_file())
    try:
        current = read_private_text(target, limit=256)
    except OSError:
        current = ""
    if not current:
        current = secrets.token_hex(32)
        atomic_write_text(target, current + "\n", mode=0o600)
    mode = stat.S_IMODE(target.stat().st_mode)
    if os.name != "nt" and mode & 0o077:
        raise ControlError("control_token_permissions", "control token must not be accessible to other users")
    return target, current


def _receive_line(connection: socket.socket, limit: int = MAX_MESSAGE_BYTES) -> bytes:
    chunks: list[bytes] = []
    size = 0
    while True:
        chunk = connection.recv(min(65536, limit + 1 - size))
        if not chunk:
            break
        size += len(chunk)
        if size > limit:
            raise ControlError("control_message_too_large", "control request is too large", 413)
        chunks.append(chunk)
        if b"\n" in chunk:
            break
    return b"".join(chunks).split(b"\n", 1)[0]


class _ControlRequestHandler(socketserver.StreamRequestHandler):
    def handle(self) -> None:
        server = self.server
        try:
            raw = _receive_line(self.request)
            if not raw:
                raise ControlError("control_request_invalid", "empty control request", 400)
            request = json.loads(raw.decode("utf-8"))
            if not isinstance(request, dict):
                raise ControlError("control_request_invalid", "control request must be an object", 400)
            if not token_matches(request.get("token"), server.expected_token):
                raise ControlError("control_unauthorized", "invalid control token", 401)
            action = str(request.get("action") or "")
            payload = request.get("payload")
            if payload is None:
                payload = {}
            if not isinstance(payload, dict):
                raise ControlError("control_payload_invalid", "control payload must be an object", 400)
            if action not in CONTROL_ACTIONS:
                raise ControlError("control_action_invalid", "unknown control action", 400)
            result = server.dispatch(action, payload)
            response = {"ok": True, "data": result}
        except ControlError as exc:
            response = {
                "ok": False,
                "error": {"code": exc.code, "message": str(exc), "status": exc.status},
            }
        except (UnicodeDecodeError, ValueError, TypeError):
            response = {
                "ok": False,
                "error": {
                    "code": "control_request_invalid",
                    "message": "control request is not valid JSON",
                    "status": 400,
                },
            }
        except Exception as exc:
            response = {
                "ok": False,
                "error": {
                    "code": "control_internal",
                    "message": type(exc).__name__,
                    "status": 500,
                },
            }
        encoded = (json.dumps(response, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
        try:
            self.wfile.write(encoded)
            self.wfile.flush()
        except OSError:
            pass


class _ThreadingUnixServer(getattr(socketserver, "ThreadingUnixStreamServer", object)):
    daemon_threads = True
    allow_reuse_address = False

    def __init__(self, path: str, expected_token: str, dispatch: Callable[[str, dict[str, Any]], Any]):
        self.expected_token = expected_token
        self.dispatch = dispatch
        super().__init__(path, _ControlRequestHandler)


class ControlServer:
    def __init__(
        self,
        dispatch: Callable[[str, dict[str, Any]], Any],
        *,
        socket_path: Path | None = None,
        token_path: Path | None = None,
    ):
        self.socket_path = Path(socket_path or runtime_socket_file())
        self.token_path, self.token = ensure_control_token(token_path)
        self._dispatch = dispatch
        self._server: Any = None
        self._thread: threading.Thread | None = None

    def start(self) -> None:
        if self._server is not None:
            return
        if not hasattr(socketserver, "ThreadingUnixStreamServer"):
            raise ControlError(
                "control_socket_unsupported",
                "this Python runtime does not provide Unix stream sockets",
                503,
            )
        self.socket_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        if self.socket_path.exists() or self.socket_path.is_symlink():
            self.socket_path.unlink()
        server = _ThreadingUnixServer(
            str(self.socket_path),
            self.token,
            self._dispatch,
        )
        os.chmod(self.socket_path, 0o600)
        self._server = server
        self._thread = threading.Thread(
            target=server.serve_forever,
            name="whale-linux-control",
            daemon=True,
        )
        self._thread.start()

    def stop(self) -> None:
        server = self._server
        self._server = None
        thread = self._thread
        self._thread = None
        if server is not None:
            server.shutdown()
            server.server_close()
        if thread is not None and thread.is_alive():
            thread.join(timeout=2)
        try:
            if self.socket_path.exists() or self.socket_path.is_symlink():
                self.socket_path.unlink()
        except OSError:
            pass


class ControlClient:
    def __init__(
        self,
        *,
        socket_path: Path | None = None,
        token_path: Path | None = None,
        timeout: float = 10.0,
    ):
        self.socket_path = Path(socket_path or runtime_socket_file())
        self.token_path = Path(token_path or runtime_token_file())
        self.timeout = max(0.1, float(timeout))

    def request(self, action: str, payload: Mapping[str, Any] | None = None) -> dict[str, Any]:
        if action not in CONTROL_ACTIONS:
            raise ControlError("control_action_invalid", "unknown control action", 400)
        if not hasattr(socket, "AF_UNIX"):
            raise ControlError("runtime_unavailable", "Unix sockets are unavailable", 503)
        token = read_private_text(self.token_path, limit=256)
        request = {
            "version": PROTOCOL_VERSION,
            "token": token,
            "action": action,
            "payload": dict(payload or {}),
        }
        encoded = (json.dumps(request, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
        connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        connection.settimeout(self.timeout)
        try:
            connection.connect(str(self.socket_path))
            connection.sendall(encoded)
            chunks: list[bytes] = []
            size = 0
            while True:
                chunk = connection.recv(65536)
                if not chunk:
                    break
                size += len(chunk)
                if size > MAX_MESSAGE_BYTES:
                    raise ControlError("control_response_too_large", "control response is too large", 502)
                chunks.append(chunk)
                if b"\n" in chunk:
                    break
        except (FileNotFoundError, ConnectionRefusedError, TimeoutError, socket.timeout) as exc:
            raise ControlError("runtime_unavailable", "Linux runtime is not reachable", 503) from exc
        finally:
            connection.close()
        raw = b"".join(chunks).split(b"\n", 1)[0]
        try:
            response = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, ValueError, TypeError) as exc:
            raise ControlError("control_response_invalid", "runtime returned invalid JSON", 502) from exc
        if not isinstance(response, dict):
            raise ControlError("control_response_invalid", "runtime returned an invalid response", 502)
        if response.get("ok") is not True:
            error = response.get("error") if isinstance(response.get("error"), dict) else {}
            raise ControlError(
                str(error.get("code") or "control_failed"),
                str(error.get("message") or "runtime rejected the action"),
                int(error.get("status") or 409),
            )
        return response.get("data") if isinstance(response.get("data"), dict) else {}


def require_auto_control(
    action: str,
    lease: ControlLease,
    *,
    now: float | None = None,
) -> None:
    if action not in READ_ONLY_ACTIONS and not lease.auto_allowed(now):
        raise ControlError(
            "manual_control_active",
            "automatic UI writes are paused by manual control or recovery checks",
        )
