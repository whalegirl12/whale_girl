# -*- coding: utf-8 -*-
"""care_watch 的三条桥接请求都必须带桥接 token（X-04）。"""
import ast
import sys
from contextlib import contextmanager
from pathlib import Path
from types import ModuleType, SimpleNamespace
from unittest.mock import Mock, patch
import unittest

ROOT = Path(__file__).resolve().parents[1]
LOOP = ROOT / 'bridge' / 'loop_mixin.py'


def load_function(path, name, scope):
    tree = ast.parse(path.read_text(encoding='utf-8-sig'))
    node = next(n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == name)
    exec(compile(ast.Module(body=[node], type_ignores=[]), str(path), 'exec'), scope)
    return scope[name]


class CareBridgeHeadersTests(unittest.TestCase):
    def test_all_care_calls_pass_shared_bridge_headers(self):
        tree = ast.parse(LOOP.read_text(encoding='utf-8-sig'))
        watch = next(n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == 'care_watch')
        calls = {}
        header_assignment = None
        for node in ast.walk(watch):
            if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == 'headers' for t in node.targets):
                header_assignment = node
            if not isinstance(node, ast.Call):
                continue
            func = node.func
            if not (isinstance(func, ast.Attribute) and func.attr in ('get', 'post')):
                continue
            if not (isinstance(func.value, ast.Attribute) and func.value.attr == 'LOCAL_HTTP'):
                continue
            endpoint = next((sub.value for arg in node.args for sub in ast.walk(arg)
                             if isinstance(sub, ast.Constant) and isinstance(sub.value, str) and '/api/care' in sub.value), None)
            if endpoint is None:
                continue
            headers_kw = next((kw for kw in node.keywords if kw.arg == 'headers'), None)
            self.assertIsNotNone(headers_kw, endpoint + ' 缺少 headers')
            self.assertIsInstance(headers_kw.value, ast.Name, endpoint + ' 必须复用 headers 变量')
            self.assertEqual(headers_kw.value.id, 'headers', endpoint)
            calls[endpoint] = node
        self.assertEqual(set(calls), {'/api/care/due', '/api/care', '/api/care/sent'})
        self.assertIsNotNone(header_assignment, 'care_watch 应统一构造 headers')
        for token, expected in (('fixture-token', 'fixture-token'), (None, '')):
            scope = {'self': SimpleNamespace(token=token)}
            exec(compile(ast.fix_missing_locations(
                ast.Module(body=[header_assignment], type_ignores=[])), str(LOOP), 'exec'), scope)
            self.assertEqual(scope['headers'], {'x-whale-bridge': '1', 'x-bot-token': expected})

    def test_care_watch_sends_headers_on_due_and_generate_requests(self):
        class StopCare(Exception):
            pass
        sleeps = [0]

        def sleep(_seconds):
            sleeps[0] += 1
            if sleeps[0] > 1:
                raise StopCare()

        g = SimpleNamespace(
            ROOT='fixture-root',
            os=SimpleNamespace(path=SimpleNamespace(join=lambda *parts: 'fixture-state.json')),
            time=SimpleNamespace(sleep=sleep, time=lambda: 1000.0, strftime=lambda _: 'fixture-day'),
            json=__import__('json'),
            CARE_ENABLED=True, CARE_QUIET_MIN=0,
            log=Mock(), log_warn=Mock(), log_throttled=Mock(),
            safe_text=lambda text: text, safe_name=lambda name: name,
        )
        get = Mock(side_effect=[
            SimpleNamespace(json=lambda: {'due': True, 'target': {'wxid': 'fixture-peer', 'name': 'fixture-room'}}),
            SimpleNamespace(json=lambda: {'text': 'fixture text'}),
        ])
        g.LOCAL_HTTP = SimpleNamespace(get=get, post=Mock())
        runtime = SimpleNamespace(
            token='fixture-token', bot_url='fixture://kernel/webhook',
            foreground_is_fullscreen=lambda: False,
            is_self_chat=lambda _u: False,
            ui_chat_name=lambda _u, name: name,
            send_text=Mock(return_value=False),
        )
        attempts = ModuleType('send_attempt')

        class Attempt:
            result = None
            effect_started = False
            account_identity = None

        @contextmanager
        def logical_operation(*_args, **_kwargs):
            yield Attempt()

        attempts.logical_operation = logical_operation
        attempts.bind_runtime_identity = lambda *_args: False
        runtime_json = ModuleType('runtime_json')
        runtime_json.atomic_write_json = Mock()
        run = load_function(LOOP, 'care_watch', {'G': g})
        with patch.dict(sys.modules, {'send_attempt': attempts, 'runtime_json': runtime_json}):
            with self.assertRaises(StopCare):
                run(runtime)
        self.assertEqual(get.call_count, 2)
        expected = {'x-whale-bridge': '1', 'x-bot-token': 'fixture-token'}
        for call in get.call_args_list:
            self.assertEqual(call.kwargs.get('headers'), expected)
        # 发送结果未确认时不会回执 POST；sent 的 headers 由上面的静态断言覆盖。
        g.LOCAL_HTTP.post.assert_not_called()


if __name__ == '__main__':
    unittest.main()
