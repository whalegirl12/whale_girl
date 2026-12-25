# -*- coding: utf-8 -*-
"""表情包发送目标同样三号合一：wxid / 自定义微信号 / 昵称 / 备注都能定位同一人。"""
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT / 'bridge') not in sys.path:
    sys.path.insert(0, str(ROOT / 'bridge'))

import sticker_transport as transport  # noqa: E402

PEER = {'username': 'wxid_peer', 'alias': 'fish_wechat', 'nick_name': '阿鱼', 'remark': '鱼备注'}


class _DB:
    def __init__(self, rows):
        self.rows = rows

    def search_contact(self, key):
        needle = str(key or '').lower()
        return [row for row in self.rows if any(needle in str(v).lower() for v in row.values())]


class StickerTargetIdentityTests(unittest.TestCase):
    def test_any_identifier_resolves_to_same_contact_and_aliases(self):
        db = _DB([dict(PEER)])
        for shown, username in (('wxid_peer', 'wxid_peer'), ('fish_wechat', ''), ('fish_wechat', 'fish_wechat'),
                                ('阿鱼', ''), ('阿鱼', '阿鱼'), ('鱼备注', '鱼备注')):
            with self.subTest(shown=shown, username=username):
                canonical, aliases = transport.resolve_target(db, shown, username)
                self.assertEqual(canonical, 'wxid_peer')
                self.assertEqual(set(aliases), {'wxid_peer', 'fish_wechat', '阿鱼', '鱼备注'})

    def test_ambiguous_nickname_is_rejected_but_stable_alias_still_works(self):
        db = _DB([dict(PEER), {'username': 'wxid_other', 'alias': 'other_wechat', 'nick_name': '阿鱼', 'remark': ''}])
        with self.assertRaises(ValueError):
            transport.resolve_target(db, '阿鱼')
        canonical, aliases = transport.resolve_target(db, 'fish_wechat', 'fish_wechat')
        self.assertEqual(canonical, 'wxid_peer')
        self.assertIn('fish_wechat', aliases)
        self.assertNotIn('阿鱼', aliases, '重名昵称不能作为核对候选')

if __name__ == '__main__':
    unittest.main()
