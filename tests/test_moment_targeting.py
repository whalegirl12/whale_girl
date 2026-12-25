"""Verify upstream 1.3.0.13 matches a moment by all supplied filters."""
import ast
import textwrap
import unittest
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[1]


def load_upstream_methods(*names):
    source = (ROOT / 'vendor' / 'wechatauto' / 'moment.py').read_text('utf-8')
    tree = ast.parse(source)
    moment = next(
        node for node in tree.body
        if isinstance(node, ast.ClassDef) and node.name == 'Moment'
    )
    namespace = {}
    for node in moment.body:
        if isinstance(node, ast.FunctionDef) and node.name in names:
            code = 'from __future__ import annotations\n' + textwrap.dedent(
                ast.get_source_segment(source, node)
            )
            exec(code, namespace)
    missing = [name for name in names if name not in namespace]
    if missing:
        raise AssertionError('上游缺少目标匹配方法：' + '、'.join(missing))
    return namespace


class FakeControl:
    def __init__(self, name=''):
        self.Name = name


class FakeItem:
    def __init__(self, nickname, content, raw=''):
        self.publisher = nickname
        self.text = content
        self.control = FakeControl(raw)


class MomentTargetingTest(unittest.TestCase):
    def setUp(self):
        self.methods = load_upstream_methods('_target_idx', '_matches')

    def test_target_idx_requires_publisher_and_keyword(self):
        posts = [
            {'nickname': 'Peer', 'text': 'first post'},
            {'nickname': 'Peer', 'text': 'spring is here'},
            {'nickname': 'Other', 'text': 'spring too'},
        ]
        target = self.methods['_target_idx']
        self.assertEqual(target(None, posts, 'Peer', 'spring'), 1)
        self.assertEqual(target(None, posts, 'Peer', None), 0)
        self.assertEqual(target(None, posts, None, 'spring'), 1)
        self.assertIsNone(target(None, posts, 'Peer', 'missing'))

    def test_matches_requires_both_when_both_given(self):
        matches = self.methods['_matches']
        self.assertTrue(matches(None, FakeItem('Peer', 'spring is here'), 'Peer', 'spring'))
        self.assertFalse(matches(None, FakeItem('Peer', 'first post'), 'Peer', 'spring'))
        self.assertFalse(matches(None, FakeItem('Other', 'spring is here'), 'Peer', 'spring'))
        self.assertTrue(matches(None, FakeItem('Peer', 'spring is here'), None, 'spring'))
        self.assertTrue(matches(None, FakeItem('Peer', 'anything'), 'Peer', None))
        self.assertFalse(matches(None, FakeItem('Peer', 'anything'), None, None))

    def test_matches_falls_back_to_raw_control_name(self):
        matches = self.methods['_matches']
        item = SimpleNamespace(control=FakeControl('Peer spring is here'))
        self.assertTrue(matches(None, item, 'Peer', 'spring'))


if __name__ == '__main__':
    unittest.main()
