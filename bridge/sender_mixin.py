# -*- coding: utf-8 -*-
"""Bridge runtime mixin: SenderMixin."""
import engine as G

# 拍一拍的硬预算（BUGS #127）。拍不到就放弃，绝不能把可能卡住的原生界面调用
# 塞进全局发送锁：拍一拍曾经在「当前会话里没有可右键的对方消息行」时，
# 把 send_lock 永久占住，导致所有会话都不再回话。
PAT_PROBE_BUDGET = 3.5     # 秒：只读探测（找消息列表 / 翻屏找对方行）的总时限
PAT_LOCK_WAIT = 2.0        # 秒：等发送锁的上限；等不到就不拍，不排进发送队列
PAT_TOTAL_BUDGET = 9.0     # 秒：整次拍一拍（探测 + 右键点菜单）的硬截止
PAT_FAIL_BACKOFF = 20.0    # 秒：失败后同一会话的退避，避免连续触发重活


class SenderMixin:

    def bg_send(self, text, chat_display_name, chat_username=''):
        """零焦点通道：用窗口消息打字 + 点发送，全程不抢前台。

        见 `bridge/bg_sender.py` 与 `docs/微信消息后台发送.md`。只有确认未输入才可回退；
        不透明或可能已发送的结果按 handled 终止。**不动 gui、不碰 win32gui**，
        所以即使 wechatauto 的 UIA 引擎挂了这条也能用。
        """
        from send_attempt import operation_for_call, bind_runtime_identity
        import time as elapsed_time
        operation = operation_for_call(len(text))
        if not bind_runtime_identity(operation, self, chat_username):
            raise G.ChatIdentityError('后台通道账号或目标改变')
        clock = getattr(G.time, 'monotonic', elapsed_time.monotonic)
        if not G.BG_SEND.get('enabled', True) or self.BG_STATS['disabled']:
            return False
        hwnd = self._bg_hwnd()
        if not hwnd:
            return False
        allow_foreground = G.BG_SEND.get('fallback', True)
        if allow_foreground and self.BG_STATS.get('residueHwnd') == hwnd:
            operation.record('not_sent', 'background_residue_session')
            return False
        if clock() < self.BG_STATS['cooldownUntil']:
            return False
        if not operation.reserve('background'):
            return operation.result.handled
        try:
            import bg_sender
        except Exception:
            try:
                from . import bg_sender
            except Exception as e:
                self.BG_STATS['disabled'] = True
                G.log('后台通道：模块导入失败，本次运行内关闭这条通道：', repr(e))
                return False
        try:
            bg_sender.configure(G.BG_SEND, state_file=G.os.path.join(G.ROOT, 'data', 'wechat-encoding.json'))
        except Exception:
            pass
        if chat_username:
            keys = self.aliases_for(chat_username, chat_display_name) or [chat_display_name]
        else:
            keys = [chat_display_name]
        t0 = clock()
        try:
            ok, why = bg_sender.send(text, chat=keys, hwnd=hwnd, log=G.log,
                                     char_gap=G.BG_SEND.get('charGap', 0.04),
                                     strip_unencodable=G.BG_SEND.get('strip', True),
                                     verify=G.BG_SEND.get('verify', True), unhide=G.BG_SEND.get('unhide', True),
                                     char_mode=G.BG_SEND.get('charMode') or 'auto',
                                     allow_legacy_invoke=not allow_foreground)
        except Exception as e:
            ok, why = (False, 'exception:' + type(e).__name__)
            G.log_warn('后台通道异常：', repr(e))
        self.BG_STATS['tried'] += 1
        self.BG_STATS['last'] = why
        self.BG_STATS['lastAt'] = G.time.time()
        status = 'uncertain' if why == 'sent_unverified' else 'submitted' if ok else 'failed'
        G.log('[delivery] stage=background result=%s reason=%s' % (status, why))
        if why == 'chat_mismatch':
            operation.record('identity_mismatch', why)
            raise G.ChatIdentityError('后台通道：当前会话不是目标 %s' % G.safe_name(chat_display_name))
        if why == 'content_mismatch':
            operation.record('draft_dirty', why)
            raise G.DraftDirtyError('正文回读校验未通过，本次输入已清理，未发送（%s）' % why)
        if why == 'input_not_empty':
            operation.record('draft_dirty', why)
            raise G.DraftDirtyError('目标输入框已有草稿，本条未输入也未发送，请先手动处理草稿（input_not_empty）')
        if why == 'input_dirty':
            operation.record('draft_dirty', why)
            raise G.DraftDirtyError('本次输入中断或清理未确认，已暂停发送，请检查目标输入框（input_dirty）')
        if why == 'residue_left':
            # 等待不会修好同一窗口的后台提交。前台兜底只适用于后续新消息。
            self.BG_STATS['residueHwnd'] = hwnd
            if not allow_foreground:
                self.BG_STATS['cooldownUntil'] = clock() + 120
            operation.record('draft_dirty', why)
            raise G.DraftDirtyError('已尝试点击发送但输入框未清空，请先核对微信是否已收到，避免重复补发（residue_left）')
        if ok:
            operation.effect_started = True
            operation.record('uncertain' if why == 'sent_unverified' else 'submitted', why)
            self.BG_STATS['ok'] += 1
            self.BG_STATS['treeFails'] = 0
            G.log('后台通道已处理（%s，未确认送达，%.1fs）' % (why, clock() - t0))
            return True
        if not operation.can_continue() and not operation.effect_started:
            return False
        safe_before_input = {'empty', 'no_window', 'minimized', 'tree_not_ready', 'chat_not_found',
                             'no_input_field', 'no_send_button', 'send_point_unavailable',
                             'gbk_unsupported', 'uipi_denied', 'input_unreadable', 'foreground_required'}
        if why not in safe_before_input:
            operation.effect_started = True
            operation.record('uncertain', str(why))
            G.log('后台通道结果不确定，禁止换通道重发：', str(why))
            return True
        operation.record('not_sent', why)
        G.log('后台通道确认未输入（%s，%.1fs），可准备其它通道：%s' % (why, clock() - t0, G.safe_name(chat_display_name)))
        if why == 'tree_not_ready':
            self.BG_STATS['treeFails'] += 1
            if self.BG_STATS['treeFails'] >= 3:
                self.BG_STATS['cooldownUntil'] = clock() + 600
                self.BG_STATS['treeFails'] = 0
                G.log_throttled('bg-tree-cooldown', '后台通道连续 3 次读不到控件树，先停 10 分钟再试（其余通道不受影响）。排查：python -m bridge --bg-probe')
        if why == 'uipi_denied':
            G.log_throttled('bg-uipi', '后台通道被 UIPI 拒绝：微信是管理员权限、桥接不是。把两边权限调成一样（都用管理员，或都不用）即可。')
        elif why == 'minimized':
            G.log_throttled('bg-min', '微信最小化了：零焦点通道要求窗口显示出来（用「显示但不激活」拉出来，不抢前台）。')
        elif why == 'tree_not_ready':
            G.log_throttled('bg-tree', '后台通道读不到控件树：确认微信没缩在托盘；4.2 需要 wechatauto 的 gate 热激活，必要时提权重试。诊断：python -m bridge --bg-probe')
        elif why == 'chat_not_found' and chat_username:
            G.log('后台通道：%s 不在会话列表里，改用会搜索的通道' % G.safe_name(chat_display_name))
        return False

    def uia_send(self, text, who, username='', *, require_foreground=False):
        """UIA 单次不透明调用；True 表示已处理，不等于确认送达。"""
        from send_attempt import operation_for_call, bind_runtime_identity
        from send_input import is_blank, input_value
        operation = operation_for_call(len(text))
        if not operation.reserve('uia'):
            return operation.result.handled
        if not self.account_send_allowed('UIA'):
            operation.record('identity_mismatch', 'uia_account')
            return False
        if not self.wechat_window_alive():
            with self.gui_lock:
                self.UIA_CACHE['u'] = None
            return False
        u = self.UIA_CACHE['u']
        try:
            with self.gui_lock:
                fresh = self.gui._get_uia() if self.gui is not None else None
            if fresh is not None:
                u = fresh
            self.UIA_CACHE['u'] = u
        except Exception:
            u = self.UIA_CACHE['u']
        if u is None:
            operation.record('not_sent', 'uia_unavailable')
            return False
        if G.BACKGROUND_SEND:
            self.install_quiet_uia(u)
        keys = self.aliases_for(username, who) if username else [who]
        try:
            cur = None
            try:
                cur = u.current_chat()
            except Exception:
                pass
            hit_cur = cur == who or any((cur == k for k in keys if k))
            if not hit_cur and username:
                hit_cur = bool(cur) and self.open_cache.get(username) == cur
            if not hit_cur:
                if not u.open_chat(keys):
                    try:
                        u.back_to_chat_tab()
                    except Exception:
                        pass
                    if not operation.reserve('uia_reopen') or not u.open_chat(keys):
                        return False
                if username:
                    try:
                        self.open_cache[username] = u.current_chat() or ''
                        G.log('UIA 已切到会话：', G.safe_name(self.open_cache[username]))
                    except Exception:
                        pass
            self._require_chat_identity(u, who, keys, 'UIA')
            if not bind_runtime_identity(operation, self, username):
                raise G.ChatIdentityError('UIA 准备期间账号或目标改变')
            if (not self.account_send_allowed('UIA 复核') or not self.send_policy_allows(username, who)
                    or not self.sticker_quarantine_allows(username, who)):
                operation.record('cancelled', 'uia_gate_changed')
                return False
            if not is_blank(input_value(u)):
                raise G.DraftDirtyError('UIA 输入框有草稿或不可读，本条不输入')
            if require_foreground or getattr(G, 'MOMENTS_FORCE_FOREGROUND', False):
                window = self.snapshot_win_state()
                if not window['hwnd'] or window['fg'] != window['hwnd']:
                    operation.record('cancelled', 'uia_foreground_lost')
                    return False
            handled = operation.opaque('uia_send_text', lambda: u.send_text(text))
            if operation.result.status == 'submitted' and not is_blank(input_value(u)):
                operation.record('uncertain', 'uia_composer_unverified_after_submit')
            G.log('UIA 发送阶段=%s（不确定结果不重发）' % operation.result.status)
            return handled
        except (G.ChatIdentityError, G.DraftDirtyError) as exc:
            operation.record('identity_mismatch' if isinstance(exc, G.ChatIdentityError) else 'draft_dirty', type(exc).__name__)
            raise
        except Exception as e:
            operation.record('not_sent', 'uia_preparation:' + type(e).__name__)
            G.log_warn('UIA 发送异常：', repr(e))
        return False

    def recover_uia(self, reason=''):
        """强制重新热激活 UIA（rewrite gate byte + 校验），成功返回 True。

        微信跑久了会把 accessibility gate byte 归零，UIA 引擎就变成「假死」：
        能读消息、发不出去。以前只能重启桥接；这里让它自己救回来。
        """
        try:
            if self.gui is None:
                return False
            if not self.wechat_window_alive():
                with self.gui_lock:
                    self.UIA_CACHE['u'] = None
                G.log('UIA 重新热激活跳过（微信主窗当前不存在）')
                return False
            with self.gui_lock:
                self.UIA_CACHE['u'] = None
                u = self.gui._get_uia(refresh=True)
                if self.uia_driver_ready(u):
                    self.UIA_CACHE['u'] = u
                else:
                    u = None
            if u is not None:
                G.log('UIA 已重新热激活%s' % ('（' + reason + '）' if reason else ''))
                return True
            G.log_warn('UIA 重新热激活失败%s' % ('（' + reason + '）' if reason else ''))
        except Exception as e:
            G.log('UIA 重新热激活异常：', repr(e))
        return False

    def keyboard_send(self, text, chat_display_name, chat_username=''):
        """键盘输入通道：只读核对会话/草稿 → 粘贴 → 回车 → 回读数据库确认。

        为什么需要它：UIA 依赖微信的 accessibility gate，微信跑久了/窗口状态怪的时候
        整条路都会挂（见 recover_uia 的注释）。键盘通道只用 Win32 按键 + 剪贴板，
        输入走微信搜索框；发送前仍须取得只读身份和空输入框证据。
        代价：会抢前台、慢一些，所以只在 UIA 真的发不出去时用。
        """
        from send_attempt import operation_for_call, bind_runtime_identity
        from send_input import is_blank, input_value
        operation = operation_for_call(len(text))
        if not operation.reserve('keyboard'):
            return operation.result.handled
        if not self.account_send_allowed('键盘通道'):
            operation.record('identity_mismatch', 'keyboard_account')
            return False
        try:
            import ctypes
            import win32api
            import win32clipboard
            import win32con
            import win32gui
            user32 = ctypes.windll.user32
        except Exception as e:
            G.log('键盘通道不可用（缺少 win32 模块）：', repr(e))
            return False
        hwnd = int(self.ACCOUNT.get('hwnd') or 0) or self.find_weixin_hwnd()
        if not hwnd:
            G.log('键盘通道：找不到微信主窗')
            return False

        def fg():
            return user32.GetForegroundWindow()
        if fg() != hwnd:
            user32.keybd_event(win32con.VK_MENU, 0, 0, 0)
            G.time.sleep(0.05)
            user32.SetForegroundWindow(hwnd)
            G.time.sleep(0.2)
            user32.keybd_event(win32con.VK_MENU, 0, 2, 0)
            G.time.sleep(0.2)
        if fg() != hwnd:
            try:
                user32.SwitchToThisWindow(hwnd, True)
                G.time.sleep(0.3)
            except Exception:
                pass
        if fg() != hwnd:
            G.log('键盘通道：抢不到前台，放弃这次（UIA 也不可用时这条就发不出去了）')
            return False

        def set_clip(t):
            opened = False
            for _ in range(5):
                try:
                    win32clipboard.OpenClipboard()
                    opened = True
                    break
                except Exception:
                    G.time.sleep(0.1)
            if not opened:
                raise RuntimeError('剪贴板打不开（可能被别的程序占用）')
            try:
                win32clipboard.EmptyClipboard()
                win32clipboard.SetClipboardData(win32clipboard.CF_UNICODETEXT, t)
            finally:
                win32clipboard.CloseClipboard()

        def get_clip():
            """读出剪贴板当前文本；没有文本/读不到返回 None（M6 还原用）。"""
            for _ in range(5):
                try:
                    win32clipboard.OpenClipboard()
                    try:
                        return win32clipboard.GetClipboardData(win32clipboard.CF_UNICODETEXT)
                    finally:
                        win32clipboard.CloseClipboard()
                except Exception:
                    G.time.sleep(0.1)
            return None

        def restore_clip(saved):
            """发完把用户剪贴板还回去（M6）：以前发完剪贴板里一直留着要发的内容。"""
            if saved is None:
                return
            try:
                set_clip(saved)
            except Exception as e:
                G.log('键盘通道：还原剪贴板失败：', repr(e))

        def tap(vk, mods=()):
            for m in mods:
                user32.keybd_event(m, 0, 0, 0)
            user32.keybd_event(vk, 0, 0, 0)
            user32.keybd_event(vk, 0, 2, 0)
            for m in reversed(mods):
                user32.keybd_event(m, 0, 2, 0)
            G.time.sleep(0.12)

        def confirmed_target():
            """打开会话后确认「现在开着的到底是谁」。

            键盘通道是模拟按键，搜不到人时回车会落到「当前那个会话」上，
            正文就直接发给别人了 —— 2026-10-25 12:21 的日志里就出现过
            「键盘通道：按键发了，但数据库里没确认到（可能发到了别的会话）」。
            这里用 UIA 的只读能力核对（读会话名在「能读不能发」的假死状态下依然可用）；
            读不到就宁可这条失败，也不盲发 —— 私聊内容发错人比晚回一条严重得多。
            返回 (是否匹配, 当前会话名)。
            """
            try:
                u = self.gui._get_uia() if self.gui is not None else None
                cur = u.current_chat() if u is not None else None
            except Exception:
                cur = None
            if not cur:
                return (None, None)
            cands = {chat_display_name}
            try:
                if chat_username:
                    cands.update(self.aliases_for(chat_username, chat_display_name))
                    cached = self.open_cache.get(chat_username)
                    if cached:
                        cands.add(cached)
            except Exception:
                pass
            self._require_chat_identity(u, chat_display_name, cands, '键盘')
            matched = G._chat_identity_level(cur, cands) is not None
            if matched and not is_blank(input_value(u)):
                raise G.DraftDirtyError('键盘通道输入框有草稿或不可读')
            return (matched, cur)
        t_start = G.time.time()
        from sticker_transport import db_identity, _outgoing
        try:
            database_identity = db_identity(self.db)
        except Exception:
            database_identity = None
        saved_clip = get_clip()
        try:
            tap(ord('F'), (win32con.VK_CONTROL,))
            G.time.sleep(0.5)
            set_clip(chat_display_name)
            tap(ord('V'), (win32con.VK_CONTROL,))
            G.time.sleep(0.8)
            tap(win32con.VK_RETURN)
            G.time.sleep(0.9)
            matched, cur = confirmed_target()
            if matched is None:
                G.log('键盘通道：读不到当前会话名，为防发错人这次不发')
                raise G.ChatIdentityError('键盘通道读不到当前会话名')
            if not matched:
                G.log('键盘通道：打开的是「%s」而不是「%s」，为防发错人这次不发' % (G.safe_name(cur), G.safe_name(chat_display_name)))
                raise G.ChatIdentityError('键盘通道打开的是 %s 而不是 %s' % (G.safe_name(cur), G.safe_name(chat_display_name)))
            if not bind_runtime_identity(operation, self, chat_username):
                raise G.ChatIdentityError('键盘准备期间账号或目标改变')
            if (not self.account_send_allowed('键盘复核') or not self.send_policy_allows(chat_username, chat_display_name)
                    or not self.sticker_quarantine_allows(chat_username, chat_display_name)):
                operation.record('cancelled', 'keyboard_gate_changed')
                return False
            def paste_and_confirm():
                set_clip(text)
                tap(ord('V'), (win32con.VK_CONTROL,))
                G.time.sleep(0.4)
                tap(win32con.VK_RETURN)
                want = str(text).strip()
                for _ in range(8):
                    G.time.sleep(0.5)
                    try:
                        msgs = self.db.get_messages(chat_username or chat_display_name, limit=5) or []
                    except Exception:
                        msgs = []
                    for m in msgs:
                        try:
                            if float(m.get('create_time') or 0) <= t_start:
                                continue
                        except Exception:
                            continue
                        if (database_identity is not None and db_identity(self.db) == database_identity
                                and _outgoing(self.db, m, database_identity[1])
                                and str(m.get('content') or '').strip() == want):
                            return True
                G.log_error('键盘通道：按键发了，但数据库里没确认到，结果不确定且禁止重发')
                return False
            return operation.opaque('keyboard_paste', paste_and_confirm, true_status='confirmed')
        except (G.ChatIdentityError, G.DraftDirtyError) as exc:
            operation.record('identity_mismatch' if isinstance(exc, G.ChatIdentityError) else 'draft_dirty', type(exc).__name__)
            raise
        except Exception as e:
            if operation.effect_started:
                operation.record('uncertain', 'keyboard_exception')
                return True
            G.log('键盘通道按键失败：', repr(e))
            return False
        finally:
            restore_clip(saved_clip)

    # 连续发送失败只是暂时停发：以前一旦停掉就永久跳过，要重启桥接才恢复。
    def chat_paused(self, chat_username):
        """这个会话要不要停发：被移出群是长期失效，连续失败只停一会儿。"""
        if not chat_username:
            return False
        if chat_username in self.dead_chats:
            return True
        until = (self.dead_chat_until or {}).get(chat_username) or 0
        if until and G.time.time() < until:
            return True
        if until:
            self.dead_chat_until.pop(chat_username, None)
            G.log('重新尝试发送（停发时间已到）：', G.safe_name(chat_username))
        return False

    def pause_chat(self, chat_username, display):
        retry_sec = 300
        if not chat_username:
            return
        self.dead_chat_until[chat_username] = G.time.time() + retry_sec
        G.log('连续发送失败，先停掉这个会话 %d 分钟：%s'
              % (retry_sec // 60, G.safe_name(display)))

    def send_policy_allows(self, chat_username, chat_display_name):
        # 排队、模型生成或语音合成期间都可能改名单，发送前向内核核对当前规则。
        base = self.bot_url.rsplit('/webhook', 1)[0]
        headers = {'x-whale-bridge': '1', 'x-bot-token': self.token}
        try:
            response = G.LOCAL_HTTP.post(base + '/api/wechat/send-permission', headers=headers,
                                         json={'chatId': chat_username, 'name': chat_display_name}, timeout=3)
            policy = response.json() if response.status_code == 200 else None
            if isinstance(policy, dict) and policy.get('ok') is True:
                if policy.get('allowed') is True:
                    return True
                reason = {'not_whitelisted': '不在白名单内', 'unresolved_chat': '无法确认会话 ID'}.get(policy.get('reason'), '已静音')
                G.log_throttled('send-policy-' + reason, '发言范围：' + reason + '，跳过发送', ttl=60)
                return False
        except Exception:
            pass
        G.log_throttled('send-policy-unavailable', '发言范围：内核未确认允许发送，已暂停', ttl=60)
        return False

    # ---------- 拍一拍：复用 wechatauto.poke 的头像定位与原生菜单 ----------

    @staticmethod
    def _pat_window_dpi(u):
        """与 wechatauto.poke 使用同一窗口 DPI，供只读探测复用上游头像定位。"""
        try:
            import ctypes
            import ctypes.wintypes as wt
            hwnd = int(
                getattr(getattr(u, '_win', None), 'NativeWindowHandle', 0)
                or getattr(u, 'hwnd', 0) or 0
            )
            if hwnd:
                return int(ctypes.windll.user32.GetDpiForWindow(wt.HWND(hwnd)) or 96)
        except Exception:
            pass
        return 96

    @staticmethod
    def _pat_wechatauto_ready(u):
        """确认当前 wechatauto 提供桥接复用的拍一拍入口。"""
        return callable(getattr(u, 'poke', None)) and callable(
            getattr(u, '_find_friend_avatar', None))

    def _pat_find_avatar(self, u):
        """只读探测：复用 wechatauto 的 DPI 头像定位，不在桥接里重写截图判行。"""
        finder = getattr(u, '_find_friend_avatar', None)
        if not callable(finder):
            return None
        return finder(self._pat_window_dpi(u))

    def _pat_scroll_for_friend_row(self, u, rhythm=None):
        """当前视口只有自己的消息时，往上翻一屏再复用上游头像定位。

        只翻一屏：翻得越多，越容易把微信界面留在历史里，而且每翻一次都要
        重新跑一遍定位。拍不到就不拍，比反复翻屏更重要（BUGS #127）。
        """
        try:
            lst = u._message_list()
        except Exception:
            return None
        if lst is None:
            return None
        try:
            lst.WheelUp(ratioX=0.5, ratioY=0.5, wheelTimes=3)
        except Exception:
            return None
        if rhythm is not None:
            rhythm.nap(0.6)
        else:
            G.time.sleep(0.6)
        return self._pat_find_avatar(u)

    @staticmethod
    def _pat_expired(deadline):
        """拍一拍是否已经超过硬截止时间。"""
        import time as _time
        return deadline is not None and _time.monotonic() >= deadline

    def _pat_note_skip(self, key, target, reason, backoff=True):
        """记一次「这次不拍」；确实失败了才退避，忙碌类跳过不记罚。"""
        import time as _time
        if backoff:
            fails = getattr(self, 'PAT_FAIL', None)
            if fails is None:
                fails = self.PAT_FAIL = {}
            fails[key] = _time.monotonic()
        G.log('拍一拍跳过（原因=%s）：%s' % (reason or 'unknown', G.safe_name(target)))
        G.log('[delivery] stage=pat result=skipped reason=%s target=%s'
              % (reason or 'unknown', G.safe_name(target)))

    def _pat_probe_row(self, resolved, keys, deadline):
        """只读探测：当前会话里有没有可右键的对方消息行。

        这里复用 wechatauto 的 ``_find_friend_avatar``，只读控件树 / 截屏 /
        最多翻一屏，**不碰键盘鼠标、不右键**，所以放在后台线程里限时跑
        （见 ``_pat_probe_bounded``）：上游原生界面调用没有超时，卡住也只丢掉
        这一条拍一拍，拖不住消息 worker，更不会占着 send_lock。
        """
        try:
            from wechatauto import rhythm
        except Exception:
            rhythm = None
        gui = getattr(self, 'gui', None)
        if gui is None:
            # 建驱动真机要 5~10 秒，放到探测里做，不占发送锁。
            try:
                got = self.gui_lock.acquire(timeout=1.0)
            except Exception:
                got = False
            if not got:
                return None, None, 'gui_busy'
            try:
                if getattr(self, 'gui', None) is None:
                    G.log('初始化微信窗口驱动…（拍一拍探测，不占发送队列）')
                    self.gui = self.new_window_driver()
                gui = self.gui
            finally:
                self.gui_lock.release()
        self.bind_gui_window(gui)
        u = gui._get_uia()
        if u is None:
            return None, None, 'uia_unavailable'
        if not self._pat_wechatauto_ready(u):
            return None, None, 'wechatauto_api_missing'
        account_hwnd = int(self.ACCOUNT.get('hwnd') or 0)
        bound_hwnd = int(getattr(u, 'hwnd', 0) or 0)
        if account_hwnd and bound_hwnd and account_hwnd != bound_hwnd:
            return None, None, 'window_mismatch'
        try:
            cur = u.current_chat() or ''
        except Exception:
            cur = ''
        if G._chat_identity_level(cur, keys) is None:
            # 切会话会改动微信界面：发送正在进行时不做，免得两边抢同一个窗口。
            if self.send_lock.locked():
                return None, None, 'send_busy'
            if not u.open_chat(keys):
                return None, None, 'chat_not_opened'
            try:
                cur = u.current_chat() or ''
            except Exception:
                cur = ''
            if G._chat_identity_level(cur, keys) is None:
                return None, None, 'chat_mismatch'
        if not u.ensure_window():
            return None, None, 'window_unavailable'
        avatar = self._pat_find_avatar(u)
        scrolled = False
        if avatar is None and not self._pat_expired(deadline):
            avatar = self._pat_scroll_for_friend_row(u, rhythm)
            scrolled = avatar is not None
            if avatar is None:
                try:
                    u.scroll_message_list_to_bottom(max_rounds=3)
                except Exception:
                    pass
        if avatar is None:
            return None, None, 'no_friend_row'
        return u, (avatar, scrolled), ''

    def _pat_probe_bounded(self, resolved, keys, deadline):
        """在守护线程里跑探测，超时就放弃这一条。

        为什么必须用线程：``uiautomation`` 的跨进程调用、``ImageGrab`` 都可能
        卡在微信侧不返回，纯靠循环里检查 deadline 是拦不住的。探测只读、无副作用，
        超时后即使线程还卡着也不会影响后续消息和发送。
        """
        import threading
        import time as _time
        th = getattr(self, '_pat_probe_thread', None)
        if th is not None and th.is_alive():
            return None, None, 'pat_busy'
        box = {}

        def work():
            try:
                box['u'], box['probe'], box['reason'] = self._pat_probe_row(resolved, keys, deadline)
            except BaseException as exc:                      # noqa: BLE001
                box['error'] = exc

        th = threading.Thread(target=work, daemon=True, name='whale-pat-probe')
        self._pat_probe_thread = th
        th.start()
        th.join(max(0.2, min(PAT_PROBE_BUDGET, deadline - _time.monotonic())))
        if th.is_alive():
            return None, None, 'probe_timeout'
        if 'error' in box:
            G.log_warn('拍一拍探测异常：', repr(box['error']))
            return None, None, 'probe_error'
        return box.get('u'), box.get('probe'), box.get('reason') or ''

    def _pat_click_row(self, u, who, deadline):
        """复用 wechatauto.poke 完成右键头像与原生“拍一拍”菜单点击。

        头像定位、DPI 换算、透明层点击、窗口归属和菜单识别全部由
        wechatauto 处理；桥接只在已拿到 send_lock、核对会话并确保微信在前台后
        调用它，失败时关闭可能残留的菜单再重试一次。
        """
        try:
            from wechatauto import rhythm
            import uiautomation as auto
        except Exception as exc:
            G.log_warn('拍一拍失败：UIA/节奏依赖不可用', repr(exc))
            return False
        for attempt in range(2):
            if self._pat_expired(deadline):
                G.log('拍一拍超时（第 %d 次调用前），放弃本次' % (attempt + 1))
                return False
            try:
                ok = bool(u.poke())
            except Exception as exc:
                G.log_warn('拍一拍调用 wechatauto.poke 异常（第 %d 次）：' % (attempt + 1), repr(exc))
                ok = False
            if ok:
                G.log('[pat] wechatauto.poke ok %s' % G.safe_name(who))
                return True
            if attempt == 0 and not self._pat_expired(deadline):
                try:
                    import win32gui
                    hwnd = int(getattr(getattr(u, '_win', None), 'NativeWindowHandle', 0)
                               or getattr(u, 'hwnd', 0) or 0)
                    if hwnd and win32gui.GetForegroundWindow() == hwnd:
                        auto.SendKeys('{ESC}')
                except Exception:
                    pass
                rhythm.nap(0.25)
        G.log('拍一拍失败：wechatauto.poke 未完成（窗口/头像/菜单校验未通过）')
        return False

    def send_pat(self, chat_display_name, chat_username='', pat_id=''):
        """在微信里对当前会话的对方发起「拍一拍」，并把结果回执给内核。

        拍一拍不是消息：它不经过输入框和发送按钮，实际动作复用
        ``wechatauto.poke()``（DPI 头像定位 + 原生 UIA 菜单）。失败只记日志，
        不补发文字，避免把「没拍到」伪装成「拍到了」。

        两条硬约束（BUGS #127）：拍不到就跳过，绝不让它拖住别的消息。
          1. 找行这种只读探测放在守护线程里、带硬截止；上游原生界面调用
             一旦卡住，只丢这一条拍一拍，不占消息 worker；
          2. 右键点菜单这种必须串行的动作才进 ``send_lock``，等锁有上限、
             进锁后每一步都看截止时间，不会再让全局发送锁被永久占住。

        无论拍没拍到，只要内核给了回执单号（``patId``）就回一条
        ``POST /api/pat/ack``：内核据此落账每小时额度、并把结果记进动作账本，
        下一轮她才知道自己到底拍没拍到（BUGS #128）。
        """
        ok = False
        reason = 'unknown'
        try:
            ok, reason = self._send_pat_impl(chat_display_name, chat_username)
        except Exception as exc:
            reason = 'exception'
            G.log_warn('拍一拍异常（不影响正文回复）：', repr(exc))
        if pat_id:
            self.notify_pat_result(chat_username or chat_display_name, pat_id, ok, reason)
        return bool(ok)

    def notify_pat_result(self, chat_username, pat_id, ok, reason):
        """把拍一拍结果回执给内核（best-effort：回执失败只记日志，不影响回复）。"""
        try:
            base = self.bot_url.rsplit('/webhook', 1)[0]
            headers = {'x-whale-bridge': '1'}
            if self.token:
                headers['x-bot-token'] = self.token
            G.LOCAL_HTTP.post(base + '/api/pat/ack', headers=headers,
                              json={'chatId': str(chat_username or ''),
                                    'patId': str(pat_id or ''),
                                    'ok': bool(ok),
                                    'reason': str(reason or '')[:60]},
                              timeout=3)
        except Exception as exc:
            G.log_warn('拍一拍回执没送到内核（不影响回复）：', repr(exc))

    def _send_pat_impl(self, chat_display_name, chat_username=''):
        """拍一拍的实际执行体；返回 (是否拍到, 原因码)。"""
        import time as _time
        target = str(chat_display_name or '').strip()
        key = str(chat_username or target or '').strip()
        if not key or not target:
            return False, 'no_target'
        if not self._pat_feature_on():
            G.log('拍一拍功能已关闭，跳过发送：', G.safe_name(target))
            return False, 'feature_off'
        pat_last = getattr(self, 'PAT_LAST', None)
        if pat_last is None:
            pat_last = self.PAT_LAST = {}
        now = _time.monotonic()
        last = float(pat_last.get(key) or 0.0)
        cooldown = 8.0
        cfg = getattr(G, 'CURRENT_CONFIG', None) or {}
        if isinstance(cfg, dict):
            try:
                cooldown = float((cfg.get('pat') or {}).get('cooldownSec', 8) or 0)
            except Exception:
                cooldown = 8.0
        cooldown = max(0.0, min(3600.0, cooldown))
        if cooldown > 0 and now - last < cooldown:
            G.log('拍一拍冷却中（%.0f 秒），跳过：%s' % (cooldown, G.safe_name(target)))
            return False, 'cooldown'
        # 失败退避：拍不到时（当前会话没有可右键的对方行等）不要每条消息都把
        # 上游头像定位/窗口探测这套重活重来一遍。
        pat_fail = getattr(self, 'PAT_FAIL', None)
        if isinstance(pat_fail, dict):
            fail_at = float(pat_fail.get(key) or 0.0)
            if PAT_FAIL_BACKOFF > 0 and now - fail_at < PAT_FAIL_BACKOFF:
                G.log_throttled('pat-fail-backoff:' + key,
                                '拍一拍上次没拍成，%.0f 秒内不再重试：%s'
                                % (PAT_FAIL_BACKOFF, G.safe_name(target)), ttl=30)
                return False, 'fail_backoff'
        if chat_username and self.chat_paused(chat_username):
            G.log('跳过已失效的会话（拍一拍）：', G.safe_name(target))
            return False, 'chat_paused'
        if chat_username and self.is_self_chat(chat_username):
            G.log('拍一拍跳过：文件传输助手不支持拍一拍')
            return False, 'self_chat'
        if str(chat_username or '').lower().endswith('@chatroom'):
            # 群聊里右键只能拍到「当前可见的一条好友消息」的头像，无法保证是目标人；
            # 宁可不拍，也不要在群里拍错人。
            G.log('拍一拍跳过：群聊不主动拍（避免拍到别人）')
            return False, 'group_skip'
        resolved = self.ui_chat_name(chat_username, target)
        if not resolved:
            G.log('拍一拍跳过：会话名不可用：', G.safe_id(chat_username or target))
            return False, 'name_unresolved'
        if not self.account_send_allowed('拍一拍'):
            return False, 'account_denied'
        keys = [str(k).strip() for k in (self.aliases_for(chat_username, resolved) or [resolved])
                if str(k or '').strip()]
        if not keys:
            keys = [str(resolved)]
        if self.send_lock.locked():
            self._pat_note_skip(key, resolved, 'send_busy', backoff=False)
            return False, 'send_busy'
        deadline = now + PAT_TOTAL_BUDGET
        # 第一段：只读探测，带硬截止，跑在守护线程里 —— 没有对方消息行、或上游
        # 原生调用卡住，都只丢掉这一条拍一拍，不动 send_lock、不挡别的消息。
        # wechatauto 的头像定位靠屏幕像素判断收发方向，因此探测阶段也只复用现有
        # 安全前台流程把微信摆到可见位置，结束后由 with_window_on_top 还原。
        def probe_in_foreground():
            got = self.force_send_foreground(
                lambda: self._pat_probe_bounded(resolved, keys, deadline),
                require_foreground=True, normalize=False)
            return got if isinstance(got, tuple) else (None, None, 'foreground_required')

        u, probe, reason = self.with_window_on_top(probe_in_foreground)
        if not probe:
            reason = reason or 'no_friend_row'
            self._pat_note_skip(key, resolved, reason,
                                backoff=reason not in ('send_busy', 'pat_busy', 'gui_busy'))
            return False, reason
        _avatar, scrolled = probe
        # 第二段：右键 + 点菜单必须和其它发送串行，但具体动作交给
        # wechatauto.poke()；等锁有上限，进锁后每一步都看截止时间。
        if not self.send_lock.acquire(timeout=PAT_LOCK_WAIT):
            self._pat_note_skip(key, resolved, 'send_busy', backoff=False)
            return False, 'send_busy'
        ok = False
        fail_reason = 'click_failed'
        try:
            if (not self.account_send_allowed('拍一拍复核')
                    or not self.send_policy_allows(chat_username, resolved)):
                self._pat_note_skip(key, resolved, 'policy_denied', backoff=False)
                return False, 'policy_denied'
            self._require_chat_identity(u, resolved, keys, '拍一拍')
            # wechatauto.poke 会检查微信是否真的在前台；复用现有安全的
            # force_send_foreground 准备窗口，不另写一套抢焦点/置顶逻辑。
            try:
                ok = bool(self.with_window_on_top(
                    lambda: self.force_send_foreground(
                        lambda: self._pat_click_row(u, resolved, deadline),
                        require_foreground=True, normalize=False)))
            finally:
                if scrolled:
                    try:
                        u.scroll_message_list_to_bottom(max_rounds=3)
                    except Exception:
                        pass
        except G.ChatIdentityError as exc:
            G.log_error('拍一拍会话核对没通过：%s' % exc)
            ok = False
            fail_reason = 'identity_mismatch'
        except Exception as exc:
            G.log_warn('拍一拍异常：', repr(exc))
            ok = False
            fail_reason = 'exception'
        finally:
            self.send_lock.release()
        if ok:
            pat_last[key] = _time.monotonic()
            fails = getattr(self, 'PAT_FAIL', None)
            if isinstance(fails, dict):
                fails.pop(key, None)
            sent_at = getattr(self, 'PAT_SENT', None)
            if sent_at is None:
                sent_at = self.PAT_SENT = {}
            sent_at[key] = _time.time()
            G.log('[delivery] stage=pat result=submitted reason=wechat_unverified target=%s' % G.safe_name(resolved))
            return True, 'sent'
        self._pat_note_skip(key, resolved, fail_reason)
        return False, fail_reason

    def send_text(self, text, chat_display_name, chat_username='', force=False):
        from send_attempt import logical_operation, prepared_adapter, bind_runtime_identity
        pending = getattr(self, '_text_send_inflight', None)
        if pending is not None and pending.is_alive():
            G.log('前一次不透明发送尚未结束，本条不进入输入框')
            return False
        if chat_username and self.chat_paused(chat_username):
            G.log('跳过已失效的会话：', G.safe_name(chat_display_name))
            return False
        if chat_username and (not self.group_is_alive(chat_username)):
            # 只有明确的移出通知才长期停发；成员表快照可能不全，下次发送重新核对。
            G.log('群成员表里没有当前账号，跳过本次发送：', G.safe_name(chat_display_name))
            return False
        if chat_username and self.is_self_chat(chat_username):
            # 微信里没有「和自己聊天」，只能发文件传输助手；否则会拿 wxid 去搜会话。
            chat_username, chat_display_name = 'filehelper', '文件传输助手'
        # 所有发送入口统一把「内部 id 当会话名」挡在这里。以前只有 care 会传 wxid，
        # 现在不管调用方是谁，都先换成昵称/备注；换不出来就放弃，别让 open_chat 空转。
        resolved = self.ui_chat_name(chat_username, chat_display_name)
        if not resolved:
            G.log('[delivery] stage=resolve_target result=failed reason=chat_name_unresolved chat=%s' % G.safe_id(chat_username or chat_display_name))
            hint = ('请为该群设置可搜索的群名或群备注'
                    if str(chat_username or chat_display_name).lower().endswith('@chatroom')
                    else '请为该联系人设置可搜索的备注')
            G.log_throttled('send-no-name-' + str(chat_username or chat_display_name)[:18],
                            '发送跳过：%s 没有可核对的会话名称，%s后重试'
                            % (G.safe_id(chat_username or chat_display_name), hint),
                            ttl=600)
            return False
        chat_display_name = resolved
        display = G.safe_name(chat_display_name)
        if not self.account_send_allowed('发送'):
            return False
        with self.send_lock, G._SendStateScope(len(text)), logical_operation(len(text)) as operation:
            if not bind_runtime_identity(operation, self, chat_username):
                return False
            pending = getattr(self, '_text_send_inflight', None)
            if pending is not None and pending.is_alive():
                return False
            if not self.send_policy_allows(chat_username, chat_display_name):
                return False
            if not self.sticker_quarantine_allows(chat_username, chat_display_name):
                return False
            t_start = G.time.time()
            allow_mark_dead = True
            foreground_fallback = False
            if G.BACKGROUND_SEND and G.BG_SEND.get('enabled', True):
                G.SEND_STATE['start'] = G.time.time()
                try:
                    if self.bg_send(text, chat_display_name, chat_username):
                        self.fail_streak.pop(chat_username, None)
                        if operation.result.status == 'uncertain':
                            G.log('后台发送结果未知，禁止重发（%.1fs）→ %s' % (G.time.time() - t_start, display))
                        elif operation.result.status == 'submitted':
                            G.log('后台发送已提交（%.1fs）→ %s' % (G.time.time() - t_start, display))
                        elif operation.result.status == 'confirmed':
                            G.log('后台发送已确认（%.1fs）→ %s' % (G.time.time() - t_start, display))
                        else:
                            G.log('后台发送已处理，结果尚未确认（阶段=%s，%.1fs）→ %s' % (operation.result.status, G.time.time() - t_start, display))
                        return True
                except G.DraftDirtyError as e:
                    allow_mark_dead = False
                    G.log_error('发送暂停：%s' % e)
                    return False
                except (G.ChatIdentityError, G.DraftDirtyError) as e:
                    G.log_error('会话核对没通过，这条不发（%s）：%s' % (display, e))
                    return False
                except Exception as e:
                    operation.effect_started = True
                    operation.record('uncertain', 'background_exception:' + type(e).__name__)
                    G.log('后台通道结果不确定，不再换通道：', type(e).__name__)
                    return True
                if not G.BG_SEND.get('fallback', True):
                    allow_mark_dead = False
                    G.log_error('后台通道失败且已关闭前台兜底，这条不发：', display)
                    return False
                foreground_fallback = operation.result.reason in ('foreground_required', 'background_residue_session')
                if foreground_fallback:
                    G.log('[delivery] stage=foreground result=prepare reason=%s' % operation.result.reason)
            if not operation.can_continue():
                return operation.result.handled
            with self.gui_lock:
                if self.gui is None:
                    G.log('初始化微信窗口驱动…（会抢一下焦点，约 5~10 秒）')
                    self.gui = self.new_window_driver()
            self.bind_gui_window(self.gui)
            uia_available = False
            try:
                uia_available = self.gui._get_uia() is not None
            except Exception:
                uia_available = False

            def send_uia():
                if foreground_fallback:
                    return self.uia_send(text, chat_display_name, chat_username, require_foreground=True)
                return self.uia_send(text, chat_display_name, chat_username)

            G.SEND_STATE['start'] = G.time.time()
            try:
                if self.with_window_on_top(lambda: prepared_adapter(operation, 'uia', send_uia),
                                           require_foreground=foreground_fallback):
                    self.fail_streak.pop(chat_username, None)
                    G.log('UIA 已处理，阶段=%s（不等于确认送达）' % operation.result.status)
                    return True
            except (G.ChatIdentityError, G.DraftDirtyError) as e:
                operation.record('identity_mismatch' if isinstance(e, G.ChatIdentityError) else 'draft_dirty', type(e).__name__)
                G.log_error('会话或草稿核对没通过，这条不发（%s）' % display)
                return False
            except Exception as e:
                if operation.effect_started:
                    operation.record('uncertain', 'uia_exception')
                    return True
                G.log('UIA 准备未完成：', type(e).__name__)
            if not operation.can_continue():
                return operation.result.handled
            if operation.reserve('recovery'):
                if self.recover_uia('发送失败'):
                    try:
                        if self.with_window_on_top(lambda: prepared_adapter(operation, 'uia_recovery', send_uia),
                                                   require_foreground=foreground_fallback):
                            self.fail_streak.pop(chat_username, None)
                            if operation.result.status == 'uncertain':
                                G.log('重新激活后的发送结果不确定，禁止重发：', display)
                            else:
                                G.log('重新激活 UIA 后已提交（未确认送达）→ %s' % display)
                            return True
                    except (G.ChatIdentityError, G.DraftDirtyError) as e:
                        operation.record('identity_mismatch' if isinstance(e, G.ChatIdentityError) else 'draft_dirty', type(e).__name__)
                        G.log_error('会话或草稿核对没通过，这条不发（%s）' % display)
                        return False
                    except Exception as e:
                        if operation.effect_started:
                            operation.record('uncertain', 'recovery_send_exception')
                            return True
                        G.log('重新激活后仍未准备好：', type(e).__name__)
            if not operation.can_continue():
                return operation.result.handled
            if not foreground_fallback and operation.reserve('foreground_preparation'):
                try:
                    # The previous attempts are proved pre-input failures.
                    # Preparation may now move the window, then invoke once.
                    if self.with_window_on_top(lambda: self.force_send_foreground(
                            lambda: prepared_adapter(operation, 'uia_foreground', lambda: self.uia_send(text, chat_display_name, chat_username)))):
                        self.fail_streak.pop(chat_username, None)
                        G.log('安全前台准备后的发送阶段=%s' % operation.result.status)
                        return True
                except (G.ChatIdentityError, G.DraftDirtyError) as e:
                    operation.record('identity_mismatch' if isinstance(e, G.ChatIdentityError) else 'draft_dirty', type(e).__name__)
                    return False
                except Exception as e:
                    if operation.effect_started:
                        operation.record('uncertain', 'foreground_send_exception')
                        return True
                    G.log('前台准备未完成，尚未输入：', type(e).__name__)
            if not operation.can_continue():
                return operation.result.handled
            if uia_available:
                G.log('UIA 发不出去，跳过 OCR 兜底：', display)
            else:
                G.log_throttled('uia-unavailable', 'UIA 不可用：先试键盘通道；如果一直这样，到启动器「诊断」页点「UIA 自检」看原因（常见：微信需要重新登录、鲸鱼娘不是管理员而微信是、微信缩在托盘）', ttl=600)
                G.log('UIA 不可用，走 OCR 兜底')
            if G.KEYBOARD_FALLBACK:
                G.SEND_STATE['start'] = G.time.time()
                try:
                    if prepared_adapter(operation, 'keyboard', lambda: self.keyboard_send(text, chat_display_name, chat_username)):
                        self.fail_streak.pop(chat_username, None)
                        G.log('键盘发送阶段=%s（未确认结果不重发）' % operation.result.status)
                        return True
                except (G.ChatIdentityError, G.DraftDirtyError) as e:
                    G.log_error('会话核对没通过，这条不发（%s）：%s' % (display, e))
                    return False
            if not operation.can_continue():
                return operation.result.handled
            if not uia_available:
                G.SEND_STATE['start'] = G.time.time()
                try:
                    from send_input import is_blank, input_value
                    if not operation.reserve('ocr'):
                        return operation.result.handled
                    with self.gui_lock:
                        try:
                            self.gui = self.new_window_driver()
                        except Exception as e:
                            G.log('重建窗口驱动失败：', repr(e))
                    self.bind_gui_window(self.gui)
                    target_gui = self.gui
                    u = target_gui._get_uia()
                    if u is None:
                        raise G.ChatIdentityError('OCR 准备后仍读不到当前会话，本条不输入')
                    self._require_chat_identity(u, chat_display_name, self.aliases_for(chat_username, chat_display_name), 'OCR')
                    if not is_blank(input_value(u)):
                        raise G.DraftDirtyError('OCR 输入框有草稿或不可读')
                    if not bind_runtime_identity(operation, self, chat_username):
                        raise G.ChatIdentityError('OCR 准备期间账号或目标改变')
                    if (not self.account_send_allowed('OCR 复核') or not self.send_policy_allows(chat_username, chat_display_name)
                            or not self.sticker_quarantine_allows(chat_username, chat_display_name)):
                        operation.record('cancelled', 'ocr_gate_changed')
                        return False
                    _box = {}
                    _ocr_cancel = G.threading.Event()

                    def _ocr_send():
                        try:
                            if _ocr_cancel.is_set():
                                return
                            _box['r'] = self.with_window_on_top(lambda: not _ocr_cancel.is_set() and operation.opaque(
                                'ocr_send', lambda: target_gui.send_msg(text, chat_display_name, True)))
                        except Exception as _e:
                            _box['e'] = _e
                        finally:
                            operation.finish_inflight()
                    _th = G.threading.Thread(target=_ocr_send, daemon=True)
                    self._text_send_inflight = _th
                    operation.begin_inflight()
                    try:
                        _th.start()
                    except Exception:
                        operation.finish_inflight()
                        raise
                    _th.join(min(8.0, max(0.0, operation.budget - (operation.clock() - operation.started))))
                    if _th.is_alive():
                        G.log('OCR 兜底未返回，结果不确定；禁止重复及并行发送')
                        _ocr_cancel.set()
                        operation.record('uncertain', 'ocr_inflight_timeout')
                        return True
                    else:
                        if 'e' in _box:
                            raise _box['e']
                        resp = _box.get('r')
                    if bool(resp):
                        self.fail_streak.pop(chat_username, None)
                        return True
                    G.log('兜底发送失败：%s' % resp)
                except (G.ChatIdentityError, G.DraftDirtyError) as e:
                    operation.record('identity_mismatch' if isinstance(e, G.ChatIdentityError) else 'draft_dirty', type(e).__name__)
                    return False
                except Exception as e:
                    pending = getattr(self, '_text_send_inflight', None)
                    if pending is not None and pending.is_alive():
                        _ocr_cancel.set()
                        operation.record('uncertain', 'ocr_wait_exception')
                        return True
                    if operation.effect_started:
                        operation.record('uncertain', 'ocr_exception')
                        return True
                    G.log('兜底准备异常：%s' % type(e).__name__)
            if not operation.can_continue():
                return operation.result.handled
            if chat_username and allow_mark_dead:
                if G.time.time() - float(self.ACCOUNT.get('blockedAt') or 0) < 30:
                    G.log('账号窗口没确认，这条不算会话失效，先不发：', display)
                    return False
                self.fail_streak[chat_username] = self.fail_streak.get(chat_username, 0) + 1
                if self.fail_streak[chat_username] >= 2:
                    self.fail_streak[chat_username] = 0
                    self.pause_chat(chat_username, chat_display_name)
            G.log_error('发送最终失败，请把微信窗口保持在桌面、别最小化（这条 %d 字，正文不写日志）' % len(text))
            return False

    def send_at(self, member, text, chat_display_name, chat_username=''):
        """真 @；仅已知未输入的失败可回退，进入不透明调用后按 handled 终止。"""
        from send_attempt import logical_operation, bind_runtime_identity
        from send_input import is_blank, input_value
        pending = getattr(self, '_text_send_inflight', None)
        if pending is not None and pending.is_alive():
            return False
        if not member or not text:
            return False
        # 和 send_text 同一道闸：群名/成员名可能是 wxid，@ 的时候同样搜不到。
        chat_display_name = self.ui_chat_name(chat_username, chat_display_name)
        if not chat_display_name:
            return False
        if chat_username and (self.chat_paused(chat_username) or not self.group_is_alive(chat_username)):
            return False
        if not self.account_send_allowed('@ 成员'):
            return False
        with self.send_lock, G._SendStateScope(len(text)), logical_operation(len(text)) as operation:
            if not bind_runtime_identity(operation, self, chat_username):
                return False
            pending = getattr(self, '_text_send_inflight', None)
            if pending is not None and pending.is_alive():
                return False
            if not self.send_policy_allows(chat_username, chat_display_name):
                return False
            if not self.sticker_quarantine_allows(chat_username, chat_display_name):
                return False
            with self.gui_lock:
                if self.gui is None:
                    G.log('初始化微信窗口驱动…（会抢一下焦点，约 5~10 秒）')
                    self.gui = self.new_window_driver()
            self.bind_gui_window(self.gui)
            try:
                if not operation.reserve('mention'):
                    return operation.result.handled
                u = self.gui._get_uia()
                if u is None:
                    raise G.ChatIdentityError('@ 读不到当前会话')
                self._require_chat_identity(u, chat_display_name, self.aliases_for(chat_username, chat_display_name), '@')
                if not is_blank(input_value(u)):
                    raise G.DraftDirtyError('@ 输入框有草稿或不可读')
                if not bind_runtime_identity(operation, self, chat_username):
                    raise G.ChatIdentityError('@ 准备期间账号或目标改变')
                if (not self.account_send_allowed('@ 复核') or not self.send_policy_allows(chat_username, chat_display_name)
                        or not self.sticker_quarantine_allows(chat_username, chat_display_name)):
                    operation.record('cancelled', 'mention_gate_changed')
                    return False
                ok = bool(self.with_window_on_top(lambda: operation.opaque('mention', lambda: self.gui.at_member(member, text, who=chat_display_name, verify=False))))
                if ok:
                    G.log('@ 已处理，阶段=%s → %s' % (operation.result.status, G.safe_name(chat_display_name)))
                    return True
                G.log('@ 成员失败（%s），改用普通发送' % G.safe_name(member))
            except (G.ChatIdentityError, G.DraftDirtyError) as e:
                operation.record('identity_mismatch' if isinstance(e, G.ChatIdentityError) else 'draft_dirty', type(e).__name__)
                return False
            except Exception as e:
                if operation.effect_started:
                    operation.record('uncertain', 'mention_exception')
                    return True
                G.log('@ 成员异常：', repr(e))
        return False
