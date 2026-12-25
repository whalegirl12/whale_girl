# -*- coding: utf-8 -*-
"""主动搭话的目标身份：wxid、自定义微信号、昵称（外加备注）要认成同一个人。

现场（2026-12-22 21:28）：
- 联系人没设备注时，微信窗口标题显示昵称 Mr.Murder（9 字）；
- 主人/白名单里填的是自定义微信号 Mr_Murder_（10 字），桥接拿它去搜索，
  能搜到会话，但核对只拿这 10 个字去比 9 个字的昵称，判成「不是目标」；
- 用户把备注改成和微信号一样后，标题变成了 10 个字，才「碰巧」通过。
所以搜索词要优先用能搜到人的自定义微信号，核对候选要同时包含该联系人的
昵称/备注/微信号/wxid（非原始 id 形式），并且任意一种写法都能解析到同一行。
"""
import unittest
from types import SimpleNamespace
from unittest.mock import Mock

from bridge_ast import load_function
from test_care_target_name import env_with

CANON = 'wxid_master_test'   # 微信内部 wxid
ALIAS = 'zhangsan88'         # 10 位自定义微信号（contact.alias）
NICK = 'Mr.Person'           # 9 位昵称（没设备注时窗口标题显示它）
REMARK = '备注名九个字呀'


class _FakeConn:
    """够用的 contact 表替身：按 SQL 里的 WHERE 形态从行里筛，返回元组行。"""

    def __init__(self, rows):
        self.rows = list(rows)
        self.closed = False

    def execute(self, sql, params=()):
        sql = ' '.join(str(sql).split())
        rows = self.rows
        if 'WHERE username=?' in sql:
            rows = [r for r in rows if r[0] == params[0]]
        elif 'WHERE alias=?' in sql:
            rows = [r for r in rows if r[1] and r[1].lower() == str(params[0]).lower()]
        elif 'WHERE remark=? OR nick_name=?' in sql:
            rows = [r for r in rows if r[2] == params[0] or r[3] == params[1]]
            rows = rows[:2]
        return SimpleNamespace(fetchall=lambda: rows[:1] if 'LIMIT 1' in sql else rows)

    def close(self):
        self.closed = True


class ThreeFormIdentityTests(unittest.TestCase):
    def environment(self, remark='', nick=NICK, rows=None):
        if rows is None:
            rows = [(CANON, ALIAS, remark, nick)]
        conn = _FakeConn(rows)

        def get_nickname(user):
            for r in rows:
                if r[0] == user:
                    return r[2] or r[3] or user
            return user

        db = SimpleNamespace(_contact_conn=Mock(return_value=conn),
                             get_nickname=Mock(side_effect=get_nickname))
        env = env_with()
        env.update(db=db, name_cache={}, alias_cache={}, me='wxid_self')
        for name in ('_contact_identity', 'display_name', 'aliases_for', '_require_chat_identity'):
            load_function(name, env)
        return env, conn

    def test_three_identifiers_resolve_to_one_contact_row(self):
        for remark in ('', REMARK):
            with self.subTest(remark=remark):
                env, _ = self.environment(remark=remark)
                for ident in (CANON, ALIAS, ALIAS.upper(), NICK, remark):
                    if not ident:
                        continue
                    identity = env['_contact_identity'](ident)
                    self.assertEqual(identity.get('username'), CANON, ident)
                    self.assertEqual(identity.get('alias'), ALIAS)
                    self.assertEqual(identity.get('remark'), remark)
                    self.assertEqual(identity.get('nick'), NICK)

    def test_without_remark_search_by_alias_and_accept_nickname_title(self):
        # 用户的现场：没设备注 → 标题是昵称；按微信号搜到人后不能判「不是目标」
        env, _ = self.environment(remark='')
        for ident in (CANON, ALIAS, NICK):
            with self.subTest(ident=ident):
                env['alias_cache'].clear()
                resolved = env['ui_chat_name'](ident, ident)
                self.assertEqual(resolved, NICK)
                keys = env['aliases_for'](ident, resolved)
                self.assertEqual(keys[0], ALIAS, '搜索词优先用能搜到人的自定义微信号')
                self.assertIn(NICK, keys)

                opened = []

                def open_chat(candidates):
                    opened.extend(candidates)
                    return ALIAS in candidates

                u = SimpleNamespace(current_chat=lambda: NICK, open_chat=open_chat)
                self.assertTrue(u.open_chat(keys))
                env['_require_chat_identity'](u, resolved, keys, 'UIA')
                self.assertEqual(opened[0], ALIAS)

    def test_with_remark_every_identifier_accepts_remark_title(self):
        env, _ = self.environment(remark=REMARK)
        for ident in (CANON, ALIAS, NICK):
            with self.subTest(ident=ident):
                env['alias_cache'].clear()
                resolved = env['ui_chat_name'](ident, ident)
                self.assertEqual(resolved, REMARK)
                keys = env['aliases_for'](ident, resolved)
                self.assertEqual(keys[0], ALIAS)
                self.assertIn(REMARK, keys)
                self.assertIn(NICK, keys, '昵称也要在核对候选里')
                env['_require_chat_identity'](SimpleNamespace(current_chat=lambda: REMARK),
                                              resolved, keys, 'UIA')

    def test_kernel_resolved_nickname_keeps_alias_as_search_keyword(self):
        # 内核联系人缓存查到的是昵称（没设备注），桥接不能把搜索词换成昵称：
        # 昵称搜不到，微信号能搜到；核对时昵称也在候选里。
        env, _ = self.environment(remark='')
        resolved = env['ui_chat_name'](ALIAS, NICK)
        keys = env['aliases_for'](ALIAS, resolved)
        self.assertEqual(resolved, NICK)
        self.assertEqual(keys[0], ALIAS)
        self.assertIn(NICK, keys)

    def test_remark_equal_to_wechat_id_is_still_a_real_title(self):
        # 用户把备注改成和微信号一样时，它仍是本地库写着的标题，不能被当成「只有 id」挡掉
        env, _ = self.environment(remark=ALIAS)
        self.assertEqual(env['ui_chat_name'](ALIAS, ALIAS), ALIAS)
        keys = env['aliases_for'](ALIAS, ALIAS)
        self.assertEqual(keys[0], ALIAS)
        env['_require_chat_identity'](SimpleNamespace(current_chat=lambda: ALIAS), ALIAS, keys, 'UIA')

    def test_ambiguous_nickname_is_never_used_to_pick_a_contact(self):
        rows = [(CANON, ALIAS, '', NICK), ('wxid_other_test', 'otherid99', '', NICK)]
        env, _ = self.environment(rows=rows)
        self.assertEqual(env['_contact_identity'](NICK), {})
        self.assertEqual(env['ui_chat_name'](NICK, NICK), '', '重名昵称不能猜人，不能发')
        self.assertEqual(env['ui_chat_name'](ALIAS, ALIAS), NICK, '稳定标识仍能解析')

    def test_missing_contact_row_still_refuses_the_bare_wxid(self):
        env, _ = self.environment(rows=[])
        self.assertEqual(env['ui_chat_name'](CANON, CANON), '')
        self.assertEqual(env['aliases_for'](CANON, CANON), [])
        # 自定义微信号本身可搜索：只作为搜索关键词保留，但 ui_chat_name 仍拒绝把 id 当标题
        self.assertEqual(env['ui_chat_name'](ALIAS, ALIAS), '')
        self.assertEqual(env['aliases_for'](ALIAS, ALIAS), [ALIAS])


if __name__ == '__main__':
    unittest.main()
