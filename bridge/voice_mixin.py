# -*- coding: utf-8 -*-
"""Bridge runtime mixin: VoiceMixin."""
import engine as G
try:
    import voice_evidence
except ImportError:
    from . import voice_evidence
try:
    import cover_audio
except ImportError:
    from . import cover_audio


def _background_target(hwnd, keys, *, strict=False):
    if not getattr(G, 'BACKGROUND_SEND', False) or not G.BG_SEND.get('enabled', True):
        return None
    import bg_media
    bg = bg_media.bg
    if bg.user32.GetForegroundWindow() == hwnd:
        return None if G.BG_SEND.get('fallback', True) and not strict else ''
    if (bg._running_wechat_version(hwnd) or ()) < (4, 2):
        return None if G.BG_SEND.get('fallback', True) else ''
    with bg_media.session(hwnd, G.BG_SEND.get('unhide', True)) as sender:
        info = bg_media.navigate(sender, keys)
        bg_media.button(info, '发语音')
        return {'Chat': bg_media.exact_chat(info), 'Background': True, 'Pid': info['ctrl'].ProcessId,
                'Foreground': sender.original_fg, 'Unhide': G.BG_SEND.get('unhide', True)}


class VoiceMixin:

    def send_voice_reply(self, text, who, username, cancelled=None, outcome=None, diagnostic=None, turn=None, test_id=None):
        if not self.group_is_alive(username) or not self.account_send_allowed('自动语音'):
            if diagnostic is not None:
                diagnostic('voice', 'resolve_target', 'failed', 'VOICE_ACCOUNT_OR_CHAT_NOT_READY')
            return False
        if not self.send_policy_allows(username, who):
            return False
        if cancelled is not None and cancelled():
            if outcome is not None:
                outcome.update(Status='failed', Error='语音测试已取消')
            return False
        hwnd = int(self.ACCOUNT.get('hwnd') or 0)
        if not hwnd:
            return False

        def prepare():
            if not self.send_policy_allows(username, who):
                return ''
            if (not self.group_is_alive(username) or not self.sticker_quarantine_allows(username, who) or (not self.account_send_allowed('自动语音发送前'))) or int(self.ACCOUNT.get('hwnd') or 0) != hwnd:
                return ''
            with self.gui_lock:
                target = _background_target(hwnd, self.aliases_for(username, who), strict=True)
                if target is not None:
                    return target
                if self.gui is None:
                    self.gui = self.new_window_driver()
                self.bind_gui_window(self.gui)
                u = self.gui._get_uia()
                if u is None:
                    return ''
                keys = self.aliases_for(username, who)
                if u.current_chat() not in keys and (not u.open_chat(keys)):
                    return ''
                current = str(u.current_chat() or '')
                if current not in keys:
                    return ''
                return current
        kwargs = {'diagnostic': diagnostic} if diagnostic is not None else {}
        # 失败前已有的记录不能用来确认本次发送。
        db = getattr(self, 'db', None)
        baseline = None
        since = G.time.time()
        me = getattr(self, 'me', '')

        def prepare_with_evidence():
            nonlocal baseline, since
            target = prepare()
            if target:
                baseline = voice_evidence.snapshot(db, username)
                since = G.time.time()
            return target
        evidence = outcome if outcome is not None else {}
        handled = G.voice_reply.deliver(G.ROOT, text, hwnd, prepare_with_evidence, G.log, cancelled=cancelled,
                                     outcome=evidence, send_lock=self.send_lock, turn=turn, test_id=test_id, **kwargs)
        if not handled:
            return False
        confirmed = me == getattr(self, 'me', '') and voice_evidence.confirm(db, username, me, baseline, since)
        evidence.update(Status='confirmed' if confirmed else 'unconfirmed',
                        Evidence='new_outgoing_voice' if confirmed else 'no_matching_record')
        if diagnostic is not None:
            diagnostic('voice', 'database_confirmation', 'confirmed' if confirmed else 'unconfirmed',
                       'VOICE_DB_CONFIRMED' if confirmed else 'VOICE_DB_UNCONFIRMED')
        G.log('[voice] stage=database_confirmation result=%s' % evidence['Status'])
        # 读库延迟、失败或用户取消都不能证明未发送，不重复录音或补发文字。
        return True

    def send_cover_reply(self, cover_id, cover_artifact, cover_sha256, cover_size,
                         who, username, cancelled=None, outcome=None):
        if not self.group_is_alive(username) or not self.account_send_allowed('翻唱原音频'):
            return False
        if not self.send_policy_allows(username, who):
            return False
        if cancelled is not None and cancelled():
            if outcome is not None:
                outcome.update(Status='failed', Error='翻唱原音频已取消')
            return False
        hwnd = int(self.ACCOUNT.get('hwnd') or 0)
        if not hwnd:
            return False
        try:
            configured = cover_audio.configured_root(G.CURRENT_CONFIG)
        except Exception:
            if outcome is not None:
                outcome.update(Status='failed', Error='宿主未授权 cover.dataRoot')
            return False

        def prepare():
            if not self.send_policy_allows(username, who):
                return ''
            if (not self.group_is_alive(username) or not self.sticker_quarantine_allows(username, who)
                    or (not self.account_send_allowed('翻唱原音频发送前'))
                    or int(self.ACCOUNT.get('hwnd') or 0) != hwnd):
                return ''
            with self.gui_lock:
                target = _background_target(hwnd, self.aliases_for(username, who))
                if target is not None:
                    return target
                if self.gui is None:
                    self.gui = self.new_window_driver()
                self.bind_gui_window(self.gui)
                u = self.gui._get_uia()
                if u is None:
                    return ''
                keys = self.aliases_for(username, who)
                if u.current_chat() not in keys and (not u.open_chat(keys)):
                    return ''
                current = str(u.current_chat() or '')
                return current if current in keys else ''

        return cover_audio.deliver(
            G.ROOT, cover_id, configured, cover_artifact, cover_sha256, cover_size,
            hwnd, prepare, G.log, cancelled=cancelled, outcome=outcome, send_lock=self.send_lock,
        )

    def voice_test_loop(self):
        while True:
            try:
                G.voice_send_test.process_pending(G.ROOT, self.send_voice_reply)
            except Exception:
                pass
            G.time.sleep(0.25)
