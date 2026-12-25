"""Portable PR155 regressions: execute original AST bodies, never import engine/UI."""
import ast
import copy
import html
import re
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock


ROOT = Path(__file__).resolve().parents[1]


def setUpModule():
    # 与桥接入口一致，独立运行时也能找到 pat、send_input 和 message_content。
    bridge = str(ROOT / 'bridge')
    if bridge not in sys.path:
        sys.path.insert(0, bridge)
        unittest.addModuleCleanup(sys.path.remove, bridge)


def functions(path, names, env):
    tree = ast.parse((ROOT / path).read_text(encoding='utf-8-sig'))
    nodes = []
    for name in names:
        matches = [node for node in ast.walk(tree)
                   if isinstance(node, ast.FunctionDef) and node.name == name]
        if len(matches) != 1:
            raise AssertionError('Expected one original function: ' + name)
        nodes.append(copy.deepcopy(matches[0]))
    module = ast.fix_missing_locations(ast.Module(body=nodes, type_ignores=[]))
    exec(compile(module, str(ROOT / path), 'exec'), env)
    return env


class ProbeOwnershipTests(unittest.TestCase):
    def reset(self, value, changed=False, target=True, foreground=4242,
              clear_target=True):
        state = {'value': value, 'chat': 'fixture-chat', 'tick': 10}
        before = (foreground, state['tick'])
        if changed:
            # The user deletes our probe, then types the same visible text.
            state['value'] = ''
            state['tick'] = 20
            state['value'] = value
            state['tick'] = 30
        if not target:
            state['chat'] = 'other-chat'

        def read(_hwnd):
            return {'chat': state['chat'], 'value': state['value'], 'edit': 'fixture-edit'}

        def clear(_hwnd, _edit):
            state['value'] = ''
            if not clear_target:
                state['chat'] = 'other-chat'
            return True

        clear_spy = Mock(side_effect=clear)
        env = {'read_ui': read, '_clear_composer': clear_spy,
               '_target_composer': lambda info, chat: info['chat'] == chat,
               '_last_input_tick': lambda: state['tick'],
               'user32': SimpleNamespace(GetForegroundWindow=lambda: foreground),
               '_PROBE_TEXTS': ('鲸', '¾¨', '笢')}
        functions('bridge/bg_sender.py',
                  ['_input_snapshot', '_draft_may_have_changed', '_composer_text',
                   '_is_blank', '_reset_typed_composer'], env)
        result = env['_reset_typed_composer'](4242, 'fixture-chat', value, before)
        return result, state, clear_spy

    def test_retyped_probe_sentinels_are_user_drafts(self):
        for value in ('鲸', '¾¨', '笢'):
            with self.subTest(value=value):
                result, state, clear = self.reset(value, changed=True)
                self.assertFalse(result)
                self.assertEqual(state['value'], value)
                clear.assert_not_called()

    def test_ordinary_draft_and_other_session_remain_protected(self):
        for kwargs in ({'value': 'fixture user draft', 'changed': True},
                       {'value': '鲸', 'target': False}):
            with self.subTest(kwargs=kwargs):
                result, state, clear = self.reset(**kwargs)
                self.assertFalse(result)
                self.assertEqual(state['value'], kwargs['value'])
                clear.assert_not_called()

    def test_unchanged_probe_and_other_app_activity_can_clean(self):
        for kwargs in ({}, {'changed': True, 'foreground': 9876}):
            with self.subTest(kwargs=kwargs):
                result, state, clear = self.reset('鲸', **kwargs)
                self.assertTrue(result)
                self.assertEqual(state['value'], '')
                clear.assert_called_once()

    def test_blank_unreadable_and_switch_after_clear_controls(self):
        result, _, clear = self.reset('', changed=True)
        self.assertTrue(result)
        clear.assert_not_called()
        result, _, clear = self.reset(None)
        self.assertFalse(result)
        clear.assert_not_called()
        result, _, clear = self.reset('鲸', clear_target=False)
        self.assertFalse(result)
        clear.assert_called_once()

    def test_delayed_uia_probe_readback_is_retained(self):
        state = {'value': '鲸', 'lag': 5, 'tick': 10}
        reads = []

        def read(_hwnd):
            value = state['value']
            if state['lag']:
                state['lag'] -= 1
                value = ''
            reads.append(value)
            return {'value': value, 'edit': 'fixture-edit', 'chat': 'fixture-chat'}

        def clear(_hwnd, _edit):
            state['value'] = ''
            return True

        clear_spy = Mock(side_effect=clear)
        env = {'read_ui': read, 'time': SimpleNamespace(sleep=lambda _: None),
               '_target_composer': lambda info, chat: info['chat'] == chat,
               '_last_input_tick': lambda: state['tick'],
               'user32': SimpleNamespace(GetForegroundWindow=lambda: 4242),
               '_clear_composer': clear_spy}
        functions('bridge/bg_sender.py',
                  ['_composer_text', '_read_typed_composer', '_input_snapshot',
                   '_draft_may_have_changed', '_is_blank', '_reset_typed_composer'], env)
        input_before = env['_input_snapshot']()
        _, value, stable = env['_read_typed_composer'](4242, 'fixture-chat', '鲸')
        self.assertEqual(value, '鲸')
        self.assertTrue(stable)
        self.assertEqual(len(reads), 6)
        # 没有用户编辑时，延迟落入的自有探测字仍可清理，不能把所有探测都拦死。
        self.assertFalse(env['_draft_may_have_changed'](4242, input_before))
        self.assertTrue(env['_reset_typed_composer'](4242, 'fixture-chat', value, input_before))
        clear_spy.assert_called_once_with(4242, 'fixture-edit')
        self.assertEqual(state['value'], '')
        self.assertEqual(env['_input_snapshot'](), input_before)


class ChatSelectionTests(unittest.TestCase):
    def test_empty_group_read_and_temporary_absence_do_not_blacklist(self):
        chat = 'fixture@chatroom'
        db = SimpleNamespace(get_group_members=Mock())
        bot = SimpleNamespace(db=db, self_wxid='self', dead_chats=set(), chat_paused=lambda _: False)
        alive = functions('bridge/account_mixin.py', ['group_is_alive'], {})['group_is_alive']
        bot.group_is_alive = lambda name: alive(bot, name)
        send = functions('bridge/sender_mixin.py', ['send_text'],
                         {'G': SimpleNamespace(log=Mock(), safe_name=str)})['send_text']
        for rows in ([], None, [{}], [{'username': 'self'}]):
            db.get_group_members.return_value = rows
            self.assertTrue(bot.group_is_alive(chat), rows)
        db.get_group_members.return_value = [{'wxid': 'someone-else'}]
        self.assertFalse(send(bot, 'test', 'fixture', chat))
        self.assertNotIn(chat, bot.dead_chats)
        db.get_group_members.return_value = [{'wxid': 'self'}]
        self.assertTrue(bot.group_is_alive(chat))

    def test_foreground_rows_and_search_must_prove_the_requested_title(self):
        rows = []
        env = functions('bridge/compat/uia_compat.py', ['_row_score', 'open_chat'], {
            'log': Mock(), 'time': Mock(),
            '_session_rows': lambda _: rows, '_log_name': str, '_searchable_name': bool,
            '_fallback_open': Mock(return_value=True)})
        bot = SimpleNamespace(ensure_window=lambda: True, current_chat=Mock(return_value='小明的妈妈'),
                              _force_foreground=Mock(), _win=None, _click_ctrl=Mock(),
                              ensure_chat_page=lambda: True)
        for alias in ['明', '小明', '妈妈', '小明的妈妈同事']:
            rows[:] = [('小明的妈妈', 'wrong')]
            self.assertFalse(env['open_chat'](bot, alias), alias)
            bot._click_ctrl.assert_not_called()
        rows[:] = [('小明', 'first'), ('小明', 'second')]
        self.assertFalse(env['open_chat'](bot, '小明'))
        bot._click_ctrl.assert_not_called()
        rows[:] = [('小明', 'right')]
        bot.current_chat.side_effect = ['other', '小明']
        self.assertTrue(env['open_chat'](bot, '小明'))
        bot._click_ctrl.assert_called_once_with('right')
        score = env['_row_score']
        self.assertEqual(score('明', ['明']), 0)
        self.assertEqual(score('小张、小李', ['小李,小张']), 1)
        self.assertIsNone(score('小张、小李', ['小李、小张、小陈']))
        self.assertIsNone(score('小张、小张', ['小李、小张']))


class QuoteDiscriminationTests(unittest.TestCase):
    VALID = ('<msg><appmsg><type>57</type><title>fixture reply</title>'
             '<refermsg><displayname>Fixture</displayname>'
             '<content>fixture original</content></refermsg></appmsg></msg>')
    IMAGE = ('<msg><appmsg><type>57</type><title>这张图写了什么</title>'
             '<refermsg><displayname>Fixture</displayname><type>3</type>'
             '<svrid>9123456789012345601</svrid><msgid>4</msgid>'
             '<content>&lt;msg&gt;&lt;img /&gt;&lt;/msg&gt;</content>'
             '</refermsg></appmsg></msg>')

    def setUp(self):
        self.env = functions('bridge/receiver_mixin.py',
                             ['_nested_quote_text', 'parse_quote_content',
                              'quote_content_text', 'describe_quoted_image', 'on_message_inner'],
                             {'html': html, 're': re,
                              'run_media_with_timeout': lambda recognize, *_: recognize()})

    def receive(self, content, mtype='文本', only_chats=(), rows=(), chat='fixture-chat', send_allowed=True):
        post = Mock(return_value=SimpleNamespace(
            status_code=200, json=lambda: {'ok': True, 'action': 'ignore'}))
        log = Mock()
        self.env['G'] = SimpleNamespace(
            fix_garbled=lambda value: value, ONLY_CHATS=only_chats,
            is_system_notice=lambda *_: False, duplicate_guard=lambda *_: False,
            mention=__import__('mention'), mention_meta=SimpleNamespace(self_mentioned=lambda *_: None),
            LOCAL_HTTP=SimpleNamespace(post=post),
            CONN_STATE={'ok': True}, log=log, log_throttled=Mock(), log_error=Mock(),
            safe_name=str, safe_text=str, safe_id=str)
        self.image = Mock(return_value='蓝底白字')
        self.shard_rows = Mock(return_value=rows)
        self.lookup = Mock(side_effect=lambda _chat, build: build('fixture-tables'))
        runtime = SimpleNamespace(
            me='fixture-self', token='', bot_url='fixture-kernel',
            db=SimpleNamespace(get_nickname=lambda _: 'Fixture', _run_msg_query=self.lookup,
                               _shard_rows=self.shard_rows),
            describe_image=self.image, send_policy_allows=Mock(return_value=send_allowed),
            display_name=lambda _: 'Fixture conversation',
            self_identity_ids=lambda: {'fixture-self'}, self_mention_names=lambda _: ['鲸鲸'], dead_chats=set())
        runtime._pat_feature_on = lambda: True
        runtime._pat_self_names = lambda _: ['鲸鲸']
        runtime.describe_quoted_image = lambda *args: self.env['describe_quoted_image'](runtime, *args)
        msg = {'username': chat, 'sender_username': 'fixture-peer',
               'type': mtype, 'content': content, 'local_id': 1, 'shard': 'quote-shard'}
        self.env['on_message_inner'](runtime, msg, None)
        self.assertFalse(any(call.args and call.args[0] == '提交消息处理失败：'
                             for call in log.call_args_list), log.call_args_list)
        return post

    def test_quoted_mention_stays_in_context_only(self):
        quote = self.VALID.replace('fixture original', '@鲸鲸 开麦')
        payload = self.receive(quote, mtype='文件', chat='fixture@chatroom').call_args.kwargs['json']
        self.assertEqual(payload['reply_body'], 'fixture reply')
        self.assertIn('@鲸鲸 开麦', payload['text'])
        self.assertFalse(payload['at_me'])
        self.assertEqual(payload['mentioned_names'], [])

    def test_group_pat_is_not_a_quote(self):
        post = self.receive('"小张" 拍了拍 "鲸鲸"', mtype='系统消息', chat='fixture@chatroom')
        post.assert_called_once()
        body = post.call_args.kwargs['json']
        self.assertTrue(body['pat'])
        self.assertTrue(body['at_me'])
        self.assertNotIn('quote_reply_text', body)

    def test_group_mention_only_in_quoted_text(self):
        for reply, called, names in [('哈哈', False, []), ('@小张 哈哈', False, ['小张']),
                                     ('@鲸鲸 看看', True, []), ('@鲸鲸', True, [])]:
            quote = self.VALID.replace('fixture original', '@鲸鲸 @小林 吃什么').replace('fixture reply', reply)
            body = self.receive(quote, mtype='文件', chat='fixture@chatroom').call_args.kwargs['json']
            self.assertEqual(body['at_me'], called)
            self.assertEqual(body['mentioned_names'], names)
            self.assertEqual(body['quote_reply_text'], reply)
            self.assertIn('吃什么', body['text'])

    def test_group_quote_reports_sender_identity_without_guessing(self):
        for chat_user, from_user, expected, is_bot in (
            ('fixture-self', 'fixture-peer', 'fixture-self', True),
            ('fixture@chatroom', 'fixture-self', 'fixture-self', True),
            ('fixture-peer', '', 'fixture-peer', False),
            ('fixture@chatroom', 'other@chatroom', '', False),
            ('', '', '', False),
        ):
            with self.subTest(chat_user=chat_user, from_user=from_user):
                quote = self.VALID.replace(
                    '</refermsg>',
                    f'<chatusr>{chat_user}</chatusr><fromusr>{from_user}</fromusr></refermsg>')
                post = self.receive(quote, mtype='文件', chat='fixture@chatroom')
                payload = post.call_args.kwargs['json']
                self.assertEqual(payload['reply_to_user_id'], expected)
                self.assertEqual(payload['reply_to_bot'], is_bot)
                self.assertEqual(payload['reply_to_name'], 'Fixture')

    def test_literal_code_and_malformed_quotes_remain_ordinary_text(self):
        cases = ('请解释 <refermsg> 标签',
                 '代码示例：<refermsg>placeholder</refermsg>',
                 '<refermsg>placeholder</refermsg>',
                 '<msg><appmsg><type>57</type><refermsg>unfinished',
                 '<msg><appmsg><type>6</type><title>fixture attachment</title>'
                 '<refermsg><content>fixture</content></refermsg></appmsg></msg>',
                 self.VALID)
        for text in cases:
            with self.subTest(text=text):
                post = self.receive(text)
                post.assert_called_once()
                self.assertEqual(post.call_args.kwargs['json']['text'], text)

    def test_parser_rejects_literal_malformed_and_nonquote_structure(self):
        cases = ('请解释 <refermsg> 标签',
                 '代码示例：<refermsg>placeholder</refermsg>',
                 '<refermsg><content>fixture</content></refermsg>',
                 '<msg><appmsg><type>57</type><refermsg>unfinished',
                 '<msg><appmsg><type>6</type><title>fixture attachment</title>'
                 '<refermsg><content>fixture</content></refermsg></appmsg></msg>')
        for text in cases:
            with self.subTest(text=text):
                self.assertIsNone(self.env['parse_quote_content'](text))
                self.assertIsNone(self.env['quote_content_text'](self.env['parse_quote_content'](text)))

    def test_valid_quotes_still_reach_kernel_with_original_sender(self):
        for mtype in ('文件', '链接', '卡片'):
            with self.subTest(mtype=mtype):
                post = self.receive(self.VALID, mtype)
                post.assert_called_once()
                payload = post.call_args.kwargs['json']
                self.assertEqual(payload['text'],
                                 '（引用Fixture「fixture original」）fixture reply')
                self.assertEqual(payload['sender_id'], 'fixture-peer')
                self.assertEqual(payload['chat_id'], 'fixture-chat')

    def test_wechatauto_cdata_quote_preserves_third_party_text_and_identity(self):
        # 执行内置上游的 UTF-8 正文解码，覆盖读库返回值到内核请求的衔接。
        decode = functions('vendor/wechatauto/db.py', ['_friendly_content'], {})['_friendly_content']
        text = ('<msg><appmsg><type>57</type><title><![CDATA[你觉得呢？]]></title>'
                '<refermsg><type>1</type><fromusr>fixture-third</fromusr>'
                '<displayname><![CDATA[第三位群友]]></displayname>'
                '<content><![CDATA[明天 < 10 点见 & 带伞]]></content>'
                '</refermsg></appmsg></msg>')
        for chat in ('fixture-chat', 'fixture@chatroom'):
            with self.subTest(chat=chat):
                raw = ('fixture-peer:\n' if chat.endswith('@chatroom') else '') + text
                decoded = decode(raw.encode('utf-8'), '文件/链接/卡片')
                post = self.receive(decoded, '文件/链接/卡片', chat=chat)
                post.assert_called_once()
                payload = post.call_args.kwargs['json']
                self.assertEqual(payload['text'],
                                 '（引用第三位群友「明天 < 10 点见 & 带伞」）你觉得呢？')
                self.assertEqual(payload['sender_id'], 'fixture-peer')
                self.assertEqual(payload['reply_to_user_id'], 'fixture-third')
                self.assertEqual(payload['reply_to_name'], '第三位群友')
                self.assertFalse(payload['reply_to_bot'])

    def test_link_card_decodes_xml_url_entities(self):
        text = ('<msg><appmsg><type>5</type><title>fixture article</title>'
                '<url>https://mp.weixin.qq.com/s?__biz=fixture&amp;mid=42&amp;idx=1</url>'
                '</appmsg></msg>')
        post = self.receive(text, '链接')
        post.assert_called_once()
        self.assertEqual(post.call_args.kwargs['json']['text'],
                         '分享了一个链接：fixture article https://mp.weixin.qq.com/s?__biz=fixture&mid=42&idx=1')

    def test_attachment_and_quote_allowlist_controls(self):
        text = ('<msg><appmsg><type>6</type><title>fixture attachment</title>'
                '<url>https://example.invalid/fixture</url></appmsg></msg>')
        post = self.receive(text, '文件')
        post.assert_called_once()
        self.assertEqual(post.call_args.kwargs['json']['text'],
                         '分享了文件：fixture attachment（仅文件信息，未读取内容）')
        self.receive(self.VALID, '文件', only_chats=('other-chat',)).assert_not_called()

    def test_quoted_photo_uses_original_server_id_and_shard(self):
        rows = [{'local_id': 17, 'shard': 'original-shard'}]
        post = self.receive(self.IMAGE, '文件', rows=rows)

        self.lookup.assert_called_once()
        self.assertEqual(self.lookup.call_args.args[0], 'fixture-chat')
        self.shard_rows.assert_called_once_with('fixture-tables', 'WHERE server_id=? AND local_type=3',
                                                (9123456789012345601,), per_shard_limit=2)
        self.image.assert_called_once_with({'username': 'fixture-chat', 'local_id': 17,
                                            'shard': 'original-shard'})
        self.assertEqual(post.call_args.kwargs['json']['text'],
                         '（引用的图片，图里是：蓝底白字）这张图写了什么')

    def test_group_quote_accepts_original_sender_prefix(self):
        rows = [{'local_id': 17, 'shard': 'original-shard'}]
        post = self.receive('fixture-peer:\n' + self.IMAGE, '文件', rows=rows, chat='test@chatroom')

        self.lookup.assert_called_once()
        self.assertEqual(self.lookup.call_args.args[0], 'test@chatroom')
        self.assertEqual(post.call_args.kwargs['json']['chat_id'], 'test@chatroom')
        self.assertIn('蓝底白字', post.call_args.kwargs['json']['text'])

    def test_quoted_photo_with_no_unique_original_keeps_question(self):
        for rows in ([], [{'local_id': 17, 'shard': ''}],
                     [{'local_id': 17, 'shard': 'shard-one'}, {'local_id': 20, 'shard': 'shard-two'}]):
            with self.subTest(rows=len(rows)):
                post = self.receive(self.IMAGE, '文件', rows=rows)
                self.image.assert_not_called()
                self.assertEqual(post.call_args.kwargs['json']['text'],
                                 '（引用了一张图片，但这边没取到图，无法确认内容）这张图写了什么')

    def test_quoted_photo_does_not_use_local_id_from_xml_if_server_id_is_missing(self):
        post = self.receive(self.IMAGE.replace('<svrid>9123456789012345601</svrid>', ''), '文件')
        self.lookup.assert_not_called()
        self.image.assert_not_called()
        self.assertIn('没取到图', post.call_args.kwargs['json']['text'])

    def test_quoted_photo_is_not_read_in_a_disallowed_chat(self):
        self.receive(self.IMAGE, '文件', only_chats=('other-chat',)).assert_not_called()
        self.lookup.assert_not_called()
        self.image.assert_not_called()
        self.receive(self.IMAGE, '文件', send_allowed=False)
        self.lookup.assert_not_called()
        self.image.assert_not_called()


if __name__ == '__main__':
    unittest.main()
