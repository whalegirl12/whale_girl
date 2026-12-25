"""仅用假数据库/HTTP，不访问真实微信或朋友圈。"""
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
from moments import collect, collect_own_comments, reply_to_comment, MomentsReader
from moments_actions import perform


def _ok():
    return SimpleNamespace(is_success=True)


def _failed():
    return SimpleNamespace(is_success=False)


class MomentsTest(unittest.TestCase):
    def test_collect_own_comments_returns_stable_ids_and_milliseconds(self):
        reader = Mock()
        reader.get_moments.return_value = [{
            'tid': 123, 'username': 'self-id', 'nickname': 'Me', 'text': 'post', 'create_time': 1700000000,
            'comments': [
                {'comment_id': 456, 'username': 'peer-id', 'nickname': 'Peer',
                 'content': 'hello', 'create_time': 1700000001, 'ref_comment_id': 5},
                {'comment_id': 789, 'username': 'self-id', 'nickname': 'Me',
                 'content': 'own reply', 'create_time': 1700000002},
                {'comment_id': 7, 'username': 'gone', 'b_deleted': 1},
            ],
        }]
        items = collect_own_comments(SimpleNamespace(wxid='self-id'), {'limit': 1},
                                     lambda db: reader)
        reader.get_moments.assert_called_once_with(limit=1, username='self-id')
        self.assertEqual(items, [{
            'id': '123', 'text': 'post', 'time': 1700000000000,
            'comments': [{'id': '456', 'authorId': 'peer-id', 'author': 'Peer',
                          'text': 'hello', 'time': 1700000001000,
                          'replyToId': '5', 'type': 0}],
        }])

    def test_collect_own_comments_requires_bounded_limit_and_account(self):
        factory = Mock()
        for account, limit in (('', 10), ('self', True), ('self', 51)):
            with self.subTest(account=account, limit=limit):
                with self.assertRaises(ValueError):
                    collect_own_comments(SimpleNamespace(wxid=account), {'limit': limit}, factory)
        factory.assert_not_called()

    @patch('moments_actions._open_moments', return_value=True)
    @patch('moments_actions._bring_foreground', return_value=True)
    def test_comment_reply_confirms_only_matching_new_database_reply(self, _fg, _open):
        target = {'comment_id': 'target', 'username': 'peer-id', 'nickname': 'Peer',
                  'content': 'question', 'b_deleted': 0}
        sent = {'comment_id': 'answer', 'username': 'self-id', 'nickname': 'Me',
                'content': 'answer text', 'ref_comment_id': 'target'}
        feed = {'tid': 123, 'username': 'self-id', 'nickname': 'Me', 'text': 'post'}
        store = Mock()
        store.get_moment.side_effect = [dict(feed, comments=[target]), dict(feed, comments=[target, sent])]
        store.get_moments.return_value = [dict(feed, tid=123, comments=[target])]
        item = SimpleNamespace(nickname='Me', content='post', _ensure_parsed=lambda: None)
        moment = Mock()
        moment._wx = SimpleNamespace(_db=SimpleNamespace(wxid='self-id'))
        moment.find_moment.return_value = item
        moment.ReplyComment.return_value = _ok()
        with patch.dict('sys.modules', {'wechatauto': SimpleNamespace(MomentDB=lambda db: store)}):
            result = reply_to_comment(moment, {'postId': '123', 'commentId': 'target',
                                               'authorId': 'peer-id', 'text': 'question', 'content': 'answer text',
                                               '_permission_allowed': lambda: True})
        self.assertEqual(result, {'status': 'sent'})
        moment.ReplyComment.assert_called_once_with(item, reply_to='Peer', content='answer text',
                                                   target_text='question')

    @patch('moments_actions._open_moments', return_value=True)
    @patch('moments_actions._bring_foreground', return_value=True)
    def test_comment_reply_unknown_receipt_is_uncertain_and_duplicate_target_never_sends(self, _fg, _open):
        feed = {'tid': 123, 'username': 'self-id', 'nickname': 'Me', 'text': 'post',
                'comments': [{'comment_id': 'target', 'username': 'peer-id', 'nickname': 'Peer'},
                             {'comment_id': 'target', 'username': 'peer-id', 'nickname': 'Peer'}]}
        store = Mock(get_moment=Mock(return_value=feed))
        moment = Mock()
        moment._wx = SimpleNamespace(_db=SimpleNamespace(wxid='self-id'))
        with patch.dict('sys.modules', {'wechatauto': SimpleNamespace(MomentDB=lambda db: store)}):
            result = reply_to_comment(moment, {'postId': '123', 'commentId': 'target', 'authorId': 'peer-id',
                                               'text': '', 'content': 'answer'})
        self.assertEqual(result['status'], 'failed')
        self.assertEqual(result['error'], 'target_ambiguous')
        moment.ReplyComment.assert_not_called()

    @patch('moments_actions._open_moments', return_value=True)
    @patch('moments_actions._bring_foreground', return_value=True)
    def test_comment_reply_rejects_changed_comment_identity_before_click(self, _fg, _open):
        comment = {'comment_id': 'target', 'username': 'peer-id', 'nickname': 'Peer',
                   'content': 'current text', 'b_deleted': 0}
        store = Mock(get_moment=Mock(return_value={
            'tid': 123, 'username': 'self-id', 'nickname': 'Me', 'text': 'post', 'comments': [comment],
        }))
        moment = Mock()
        moment._wx = SimpleNamespace(_db=SimpleNamespace(wxid='self-id'))
        with patch.dict('sys.modules', {'wechatauto': SimpleNamespace(MomentDB=lambda db: store)}):
            result = reply_to_comment(moment, {'postId': '123', 'commentId': 'target',
                                               'authorId': 'changed-peer', 'text': 'current text',
                                               'content': 'answer'})
        self.assertEqual(result, {'status': 'failed', 'error': 'target_mismatch'})
        moment.ReplyComment.assert_not_called()

    @patch('moments_actions._open_moments', return_value=True)
    @patch('moments_actions._bring_foreground', return_value=True)
    def test_comment_reply_preserves_negative_vendor_tid_without_abs_conversion(self, _fg, _open):
        target = {'comment_id': 'target', 'username': 'peer-id', 'nickname': 'Peer',
                  'content': 'question', 'b_deleted': 0}
        feed = {'tid': -123, 'username': 'self-id', 'nickname': 'Me', 'text': 'post', 'comments': [target]}
        store = Mock()
        store.get_moment.side_effect = [feed, feed]
        store.get_moments.return_value = [feed]
        item = SimpleNamespace(nickname='Me', content='post', _ensure_parsed=lambda: None)
        moment = Mock()
        moment._wx = SimpleNamespace(_db=SimpleNamespace(wxid='self-id'))
        moment.find_moment.return_value = item
        moment.ReplyComment.return_value = _ok()
        with patch.dict('sys.modules', {'wechatauto': SimpleNamespace(MomentDB=lambda db: store)}):
            result = reply_to_comment(moment, {'postId': '-123', 'commentId': 'target',
                                               'authorId': 'peer-id', 'text': 'question', 'content': 'answer',
                                               '_permission_allowed': lambda: True})
        self.assertEqual(result['status'], 'uncertain')
        store.get_moment.assert_any_call(-123)
        moment.ReplyComment.assert_called_once()

    @patch('moments_actions._open_moments', return_value=True)
    @patch('moments_actions._bring_foreground', return_value=True)
    def test_comment_reply_rejects_automatic_multi_comment_author_and_duplicate_name_text(self, _fg, _open):
        target = {'comment_id': 'target', 'username': 'peer-id', 'nickname': 'Peer',
                  'content': 'same text', 'b_deleted': 0}
        cases = [
            ([target, {'comment_id': 'other', 'username': 'other-id', 'nickname': 'P eer',
                       'content': 'same text twice', 'b_deleted': 0}], False),
            ([target, {'comment_id': 'other', 'username': 'peer-id', 'nickname': 'Peer',
                       'content': 'different', 'b_deleted': 0}], True),
            ([target, {'comment_id': 'other', 'username': 'other-id', 'nickname': 'Peer',
                       'content': 'same text', 'b_deleted': 0}], False),
        ]
        for comments, auto in cases:
            store = Mock()
            post = {'tid': 123, 'username': 'self-id', 'nickname': 'Me', 'text': 'post',
                    'comments': comments}
            store.get_moment.return_value = post
            moment = Mock()
            moment._wx = SimpleNamespace(_db=SimpleNamespace(wxid='self-id'))
            with patch.dict('sys.modules', {'wechatauto': SimpleNamespace(MomentDB=lambda db: store)}):
                result = reply_to_comment(moment, {'postId': '123', 'commentId': 'target',
                                                   'authorId': 'peer-id', 'text': 'same text',
                                                   'content': 'answer', 'auto': auto})
            self.assertEqual(result, {'status': 'failed', 'error': 'target_ambiguous'})
            moment.ReplyComment.assert_not_called()

    def test_comment_reply_permission_is_rechecked_immediately_before_callback(self):
        http = Mock()
        interact = Mock(return_value={'status': 'sent'})
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'comments-3', 'action': 'comments_reply', 'query': {'account': 'self-id'}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': False}),
        ]
        MomentsReader(SimpleNamespace(wxid='self-id'), http, '', {}, Mock(), interact=interact).tick()
        interact.assert_not_called()
        self.assertEqual([call.args[0].rsplit('/', 1)[-1] for call in http.post.call_args_list],
                         ['claim', 'permission', 'permission'])

    def test_interaction_checks_target_before_writing(self):
        moment = Mock()
        moment.find_moment.return_value = SimpleNamespace(nickname='Other', content='spring', _ensure_parsed=lambda: None)
        self.assertEqual(perform(moment, 'comment',
                                 {'publisher': 'Peer', 'keyword': 'spring', 'content': 'hello'}),
                         'target_mismatch')
        moment.Comment.assert_not_called()

    @patch('moments_actions._bring_foreground', return_value=True)
    def test_like_cancel_comment_and_reply_delegate_to_library(self, _foreground):
        moment = Mock()
        item = SimpleNamespace(nickname='Peer', content='spring', _ensure_parsed=lambda: None)
        moment.find_moment.return_value = item
        moment.Like.return_value = _ok()
        moment.Comment.return_value = _ok()
        moment.ReplyComment.return_value = _ok()
        query = {'publisher': 'Peer', 'keyword': 'spring', 'content': 'hello'}
        self.assertIs(perform(moment, 'like', query), True)
        moment.Like.assert_called_once_with(item, cancel=False, max_retry=6)
        self.assertIs(perform(moment, 'unlike', query), True)
        moment.Like.assert_called_with(item, cancel=True, max_retry=6)
        self.assertIs(perform(moment, 'comment', query), True)
        moment.Comment.assert_called_once_with(item, 'hello', max_retry=6)
        reply = dict(query, replyTo='Peer')
        self.assertIs(perform(moment, 'reply', reply), True)
        moment.ReplyComment.assert_called_once_with(item, reply_to='Peer', content='hello')

    @patch('moments_actions._bring_foreground', return_value=True)
    def test_unlike_does_not_fall_back_to_like(self, _foreground):
        moment = Mock()
        moment.find_moment.return_value = SimpleNamespace(nickname='Peer', content='spring', _ensure_parsed=lambda: None)
        moment.Like.return_value = _failed()
        self.assertEqual(perform(moment, 'unlike', {'publisher': 'Peer', 'keyword': 'spring'}),
                         'cancel_not_found')

    @patch('moments_actions._bring_foreground', return_value=True)
    def test_failed_comment_is_not_reported_as_success(self, _foreground):
        moment = Mock()
        moment.find_moment.return_value = SimpleNamespace(nickname='Peer', content='spring', _ensure_parsed=lambda: None)
        moment.Comment.return_value = _failed()
        self.assertEqual(perform(moment, 'comment',
                                 {'publisher': 'Peer', 'keyword': 'spring', 'content': 'hello'}),
                         'interaction_failed')

    @patch('moments_actions._bring_foreground', return_value=True)
    def test_opens_moments_before_locating_and_writing(self, _foreground):
        order = []

        class Wx:
            _db = None
            _gui = SimpleNamespace(main_hwnd=0)

            def SwitchToMoments(inner):
                order.append('switch')
                return True

        item = SimpleNamespace(nickname='Peer', content='spring', _ensure_parsed=lambda: None)

        def find_moment(**kwargs):
            order.append('find')
            return item

        moment = Mock()
        moment._wx = Wx()
        moment.find_moment = find_moment
        moment.Like.return_value = _ok()
        moment.Like.side_effect = lambda *a, **kw: order.append('like') or _ok()
        self.assertIs(perform(moment, 'like', {'publisher': 'Peer', 'keyword': 'spring'}), True)
        self.assertEqual(order, ['switch', 'find', 'like'], '手动互动必须先打开朋友圈、再定位、最后写操作')

    @patch('moments_actions._bring_foreground', return_value=False)
    def test_does_not_click_when_wechat_is_not_foreground(self, _foreground):
        moment = Mock()
        moment.find_moment.return_value = SimpleNamespace(nickname='Peer', content='spring', _ensure_parsed=lambda: None)
        self.assertEqual(perform(moment, 'like', {'publisher': 'Peer', 'keyword': 'spring'}),
                         'interaction_failed')
        moment.Like.assert_not_called()

    def test_bounded_read_and_own_account(self):
        reader = Mock()
        reader.get_moments.return_value = [{'tid': 123, 'text': '测试', 'images': [1], 'location': 'private'}]
        db = SimpleNamespace(wxid='test-account')
        factory = Mock(return_value=reader)
        items = collect(db, {'limit': 2, 'keyword': '测试', 'own': True, 'username': 'other'}, factory)
        factory.assert_called_once_with(db)
        reader.get_moments.assert_called_once_with(limit=2, keyword='测试', username='test-account')
        self.assertEqual(items[0]['id'], '123')
        self.assertEqual(items[0]['imageCount'], 1)
        self.assertNotIn('location', items[0])

    def test_reject_unbounded_scan(self):
        factory = Mock()
        for limit in (0, 51, True, -1, '20'):
            with self.assertRaises(ValueError):
                collect(SimpleNamespace(wxid='test'), {'limit': limit}, factory)
        factory.assert_not_called()

    def test_no_task_no_database_read(self):
        http, factory = Mock(), Mock()
        http.post.return_value = SimpleNamespace(status_code=200, json=lambda: {'job': None})
        MomentsReader(SimpleNamespace(wxid='test'), http, '', {}, Mock(), factory).tick()
        factory.assert_not_called()
        self.assertEqual(http.post.call_count, 1)

    def test_error_is_safe_and_not_retried(self):
        http, factory, log = Mock(), Mock(side_effect=RuntimeError('private text')), Mock()
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'j', 'query': {}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200, json=lambda: {'ok': True}),
        ]
        MomentsReader(SimpleNamespace(wxid='test'), http, '', {}, log, factory).tick()
        payload = http.post.call_args_list[-1].kwargs['json']
        self.assertEqual(payload['error'], 'read_failed')
        self.assertNotIn('private', str(log.call_args))
        self.assertEqual(factory.call_count, 1)

    def test_claim_uses_account_directory_for_binding(self):
        http = Mock()
        http.post.return_value = SimpleNamespace(status_code=200, json=lambda: {'job': None})
        db = SimpleNamespace(account='account-dir', wxid='wxid-1')
        MomentsReader(db, http, '', {}, Mock(), Mock()).tick()
        self.assertEqual(http.post.call_args.kwargs['json']['account'], 'account-dir')

    def test_claim_http_error_is_logged_without_reading(self):
        http, factory, log = Mock(), Mock(), Mock()
        http.post.return_value = SimpleNamespace(status_code=403)
        reader = MomentsReader(SimpleNamespace(wxid='test'), http, '', {}, log, factory)
        reader.tick()
        reader.tick()
        factory.assert_not_called()
        self.assertEqual(log.call_count, 1)
        self.assertIn('403', str(log.call_args))

    def test_complete_http_error_is_logged(self):
        http, factory, log = Mock(), Mock(), Mock()
        factory.return_value.get_moments.return_value = []
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'j', 'action': 'read', 'query': {}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=409),
        ]
        MomentsReader(SimpleNamespace(wxid='test'), http, '', {}, log, factory).tick()
        self.assertIn('409', str(log.call_args))

    def test_interaction_failure_uses_action_code(self):
        http, factory, log = Mock(), Mock(), Mock()
        http.post.side_effect = [
            SimpleNamespace(status_code=200,
                            json=lambda: {'job': {'id': 'j', 'action': 'like', 'query': {}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200, json=lambda: {'ok': True}),
        ]
        interact = Mock(side_effect=RuntimeError('private text'))
        MomentsReader(SimpleNamespace(wxid='test'), http, '', {}, log, factory, interact=interact).tick()
        payload = http.post.call_args_list[-1].kwargs['json']
        self.assertEqual(payload['error'], 'interaction_failed')
        self.assertNotIn('performed', payload)
        self.assertIn('互动', str(log.call_args))
        self.assertNotIn('private', str(log.call_args))

    def test_read_execution_gate_blocks_claimed_job_without_reading_or_completing(self):
        http, factory = Mock(), Mock()
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'j', 'action': 'read', 'query': {}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': False, 'status': 'cancelled'}),
        ]
        MomentsReader(SimpleNamespace(wxid='test'), http, '', {}, Mock(), factory).tick()
        factory.assert_not_called()
        self.assertEqual(http.post.call_count, 2)
        self.assertEqual(http.post.call_args_list[1].args[0].rsplit('/', 1)[-1], 'permission')

    def test_action_execution_gate_blocks_claimed_job_before_interaction(self):
        http, interact = Mock(), Mock()
        http.post.side_effect = [
            SimpleNamespace(status_code=200,
                            json=lambda: {'job': {'id': 'j', 'action': 'like', 'query': {}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': False, 'status': 'cancelled'}),
        ]
        MomentsReader(SimpleNamespace(wxid='test'), http, '', {}, Mock(), Mock(), interact=interact).tick()
        interact.assert_not_called()
        self.assertEqual(http.post.call_count, 2)

    def test_comments_read_and_reply_use_existing_claim_permission_complete_pipeline(self):
        http = Mock()
        feed = [{'id': 'post', 'comments': []}]
        factory = Mock(return_value=SimpleNamespace(get_moments=Mock(return_value=[])))
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'comments-1', 'action': 'comments_read', 'query': {'account': 'account-dir', 'limit': 10}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200),
        ]
        MomentsReader(SimpleNamespace(account='account-dir', wxid='self-id'), http, '', {}, Mock(), factory).tick()
        self.assertEqual(http.post.call_args_list[-1].kwargs['json']['items'], [])
        self.assertEqual([call.args[0].rsplit('/', 1)[-1] for call in http.post.call_args_list],
                         ['claim', 'permission', 'complete'])

    def test_comments_read_requires_matching_account_directory(self):
        http = Mock()
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'comments-4', 'action': 'comments_read',
                                                                      'query': {'account': 'other-dir', 'limit': 10}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200),
        ]
        factory = Mock()
        MomentsReader(SimpleNamespace(account='account-dir', wxid='self-id'), http, '', {}, Mock(), factory).tick()
        factory.assert_not_called()
        self.assertEqual(http.post.call_args_list[-1].kwargs['json']['error'], 'account_mismatch')

    def test_comments_reply_missing_callback_completes_as_safe_failure(self):
        http = Mock()
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'comments-2', 'action': 'comments_reply', 'query': {'account': 'self-id'}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200),
        ]
        MomentsReader(SimpleNamespace(wxid='self-id'), http, '', {}, Mock()).tick()
        result = http.post.call_args_list[-1].kwargs['json']
        self.assertEqual(result['status'], 'failed')
        self.assertEqual(result['error'], 'unsupported')

    def test_comments_reply_permission_is_rechecked_before_interaction(self):
        http = Mock()
        interact = Mock(return_value={'status': 'sent'})
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'comments-3', 'action': 'comments_reply', 'query': {'account': 'self-id'}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': False}),
        ]
        MomentsReader(SimpleNamespace(wxid='self-id'), http, '', {}, Mock(), interact=interact).tick()
        interact.assert_not_called()
        self.assertEqual([call.args[0].rsplit('/', 1)[-1] for call in http.post.call_args_list],
                         ['claim', 'permission', 'permission'])

    def test_comments_reply_account_directory_mismatch_never_calls_interaction(self):
        http = Mock()
        interact = Mock()
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'comments-5', 'action': 'comments_reply',
                                                                      'query': {'account': 'other-dir'}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200),
        ]
        MomentsReader(SimpleNamespace(account='account-dir', wxid='self-id'), http, '', {}, Mock(), interact=interact).tick()
        interact.assert_not_called()
        self.assertEqual(http.post.call_args_list[-1].kwargs['json']['error'], 'account_mismatch')

    def test_collect_reports_commented_by_me_and_decodes_image_only_when_requested(self):
        reader = Mock()
        reader.get_moments.return_value = [{
            'tid': 9, 'username': 'peer-id', 'nickname': 'Peer', 'text': 'hi',
            'images': [{'md5': 'abc', 'size': 100, 'width': 10, 'height': 10}],
            'comments': [{'username': 'self-id'}, {'username': 'other', 'b_deleted': 1}],
        }]
        factory = Mock(return_value=reader)
        db = SimpleNamespace(wxid='self-id')
        with patch('moments._cache_files', return_value=[]) as cache, \
                patch('moments._moment_image_file', return_value='/incoming/abc.jpg') as decode:
            plain = collect(db, {'limit': 1}, factory)
            self.assertTrue(plain[0]['commentedByMe'])
            self.assertEqual(plain[0]['imageFile'], '')
            cache.assert_not_called()
            decode.assert_not_called()
            with_img = collect(db, {'limit': 1, 'withImage': True, 'imageDir': '/incoming'}, factory)
            self.assertEqual(with_img[0]['imageFile'], '/incoming/abc.jpg')
            cache.assert_called_once_with(db)
            self.assertEqual(decode.call_args.args[2], '/incoming')

    def test_collect_commented_by_me_ignores_deleted_comments(self):
        reader = Mock()
        reader.get_moments.return_value = [{
            'tid': 9, 'username': 'peer-id', 'text': 'hi',
            'comments': [{'username': 'self-id', 'b_deleted': 1}],
        }]
        items = collect(SimpleNamespace(wxid='self-id'), {'limit': 1}, Mock(return_value=reader))
        self.assertFalse(items[0]['commentedByMe'])

    @patch('moments_actions._bring_foreground', return_value=True)
    def test_comment_failure_detail_is_logged_without_content(self, _foreground):
        moment = Mock()
        item = SimpleNamespace(nickname='Peer', content='spring', _ensure_parsed=lambda: None)
        moment._wx._gui.main_hwnd = 0
        moment.find_moment.return_value = item
        moment.Comment.return_value = {'status': '失败', 'message': '粘贴 spring 失败 peer 机密评论'}
        logs = []
        result = perform(moment, 'comment', {
            'publisher': 'Peer', 'keyword': 'spring', 'content': '机密评论',
        }, log=logs.append)
        self.assertEqual(result, 'interaction_failed')
        text = '\n'.join(logs)
        self.assertIn('failed reason=', text)
        self.assertNotIn('spring', text)
        self.assertNotIn('机密评论', text)

    @patch('moments_actions._bring_foreground', return_value=True)
    def test_perform_retries_location_after_reopening_moments(self, _foreground):
        moment = Mock()
        item = SimpleNamespace(nickname='Peer', content='spring', _ensure_parsed=lambda: None)
        moment._wx._gui.main_hwnd = 0
        moment.find_moment.side_effect = [None, item]
        moment._read_visible_items.return_value = []
        moment.Like.return_value = _ok()
        with patch('time.sleep'):
            self.assertIs(perform(moment, 'like', {'publisher': 'Peer', 'keyword': 'spring'}), True)
        self.assertEqual(moment.find_moment.call_count, 2)


if __name__ == '__main__':
    unittest.main()
