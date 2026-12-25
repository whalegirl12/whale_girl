"""Bounded remembered-account login; never submit QR or phone confirmations."""

from __future__ import annotations

from .ui_probe import login_action, login_status


class RememberedLogin:
    def __init__(self):
        self.attempted = False
        self.result = {'status': 'not_checked'}

    def tick(self, session, environ, lease):
        if environ.get('WHALE_AUTO_LOGIN') != '1':
            return
        with lease.login_maintenance():
            state = login_status(session, environ)
            self.result = {'status': state.status, 'reason': state.reason}
            if state.status in {'logged_in', 'awaiting_scan', 'unavailable'}:
                self.attempted = False
            if state.status != 'awaiting_login' or self.attempted:
                return
            # Set before input: ambiguous or failed clicks require explicit
            # intervention rather than retrying indefinitely on an unchanged UI.
            self.attempted = True
            login_action(session, 'continue', environ)
            self.result = {'status': 'login_clicked', 'requiresPhoneApproval': True}
