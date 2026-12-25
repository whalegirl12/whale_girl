"""Linux 桥数据库入站载荷的寻址字段契约（X-02）。

只测纯函数推导与字段形状；SQLite 里真实正文如何编码 @ 文本、引用/拍一拍
元数据是否可得，仍需 Ubuntu + 目标微信版本的实机确认（见 bridge_linux/README.md）。
"""

import unittest

from bridge_linux import daemon
from bridge_linux.mentions import resolve_self_names


PERSONA = {"persona": {"name": "鲸鲸", "aliases": ["小鲸", "鲸鱼娘", "所有人"]}}


def group_message(content, sender="wxid_friend", msg_id="room_1:message_0.db:1"):
    return {
        "type": "文本",
        "content": content,
        "sender_username": sender,
        "msg_id": msg_id,
    }


class DatabaseInboundPayloadTests(unittest.TestCase):
    def setUp(self):
        self.names = resolve_self_names(PERSONA)
        self.assertEqual(self.names, ("鲸鲸", "小鲸", "鲸鱼娘"))

    def group(self, message):
        return daemon.database_inbound_payload(
            message,
            chat_id="room_1@chatroom",
            chat_type="group",
            chat_title="深海鱼塘",
            own_username="wxid_self",
            self_names=self.names,
        )

    def test_group_at_self_sets_at_me_and_keeps_only_own_names(self):
        payload = self.group(group_message("wxid_friend:\n@鲸鲸\u2005今天吃什么"))
        self.assertEqual(payload["chat_id"], "room_1@chatroom")
        self.assertEqual(payload["chat_type"], "group")
        self.assertEqual(payload["user_id"], "wxid_friend")
        self.assertEqual(payload["senderId"], "wxid_friend")
        self.assertEqual(payload["sender_id"], "wxid_friend")
        self.assertEqual(payload["senderName"], "wxid_friend")
        self.assertEqual(payload["nickname"], "wxid_friend")
        self.assertEqual(payload["text"], "@鲸鲸\u2005今天吃什么")
        self.assertEqual(payload["msg_id"], "room_1:message_0.db:1")
        self.assertEqual(payload["chat_title"], "深海鱼塘")
        self.assertTrue(payload["local"])
        self.assertTrue(payload["at_me"])
        self.assertEqual(payload["mentioned_names"], [])
        self.assertEqual(payload["self_names"], ["鲸鲸", "小鲸", "鲸鱼娘"])
        self.assertEqual(payload["content_source"], "text")

    def test_group_at_other_is_reported_but_does_not_ping_bot(self):
        payload = self.group(group_message("wxid_friend:\n@张三\u2005你来看看"))
        self.assertFalse(payload["at_me"])
        self.assertEqual(payload["mentioned_names"], ["张三"])
        self.assertEqual(payload["text"], "@张三\u2005你来看看")

    def test_group_at_self_and_other_still_lists_the_other_person(self):
        payload = self.group(group_message("@小鲸\u2005@张三，帮他看看"))
        self.assertTrue(payload["at_me"])
        self.assertEqual(payload["mentioned_names"], ["张三"])

    def test_group_at_all_is_neither_self_nor_other(self):
        payload = self.group(group_message("@所有人\u2005开会"))
        self.assertFalse(payload["at_me"])
        self.assertEqual(payload["mentioned_names"], [])

    def test_group_without_mentions_defaults_to_empty_addressing(self):
        payload = self.group(group_message("今天天气不错"))
        self.assertFalse(payload["at_me"])
        self.assertEqual(payload["mentioned_names"], [])
        self.assertEqual(payload["self_names"], ["鲸鲸", "小鲸", "鲸鱼娘"])

    def test_group_bare_alias_without_at_leaves_address_to_kernel(self):
        payload = self.group(group_message("鲸鲸今天好累"))
        self.assertFalse(payload["at_me"])
        self.assertEqual(payload["mentioned_names"], [])

    def test_group_mentioning_group_title_is_not_another_member(self):
        payload = self.group(group_message("@深海鱼塘\u2005在吗"))
        self.assertFalse(payload["at_me"])
        self.assertEqual(payload["mentioned_names"], [])

    def test_private_message_keeps_text_but_does_not_infer_group_mentions(self):
        payload = daemon.database_inbound_payload(
            group_message("@鲸鲸 在吗"),
            chat_id="wxid_friend",
            chat_type="private",
            chat_title="朋友",
            own_username="wxid_self",
            self_names=self.names,
        )
        self.assertEqual(payload["chat_id"], "wxid_friend")
        self.assertEqual(payload["chat_type"], "private")
        self.assertEqual(payload["text"], "@鲸鲸 在吗")
        self.assertFalse(payload["at_me"])
        self.assertEqual(payload["mentioned_names"], [])
        self.assertEqual(payload["self_names"], ["鲸鲸", "小鲸", "鲸鱼娘"])
        self.assertEqual(payload["content_source"], "text")

    def test_non_text_message_is_derived_and_never_claims_raw_text(self):
        payload = daemon.database_inbound_payload(
            {
                "type": "图片",
                "content": b"\x89PNG...",
                "sender_username": "wxid_friend",
                "msg_id": "m-image",
            },
            chat_id="room_1@chatroom",
            chat_type="group",
            chat_title="深海鱼塘",
            own_username="wxid_self",
            self_names=self.names,
        )
        self.assertEqual(payload["text"], "[image]")
        self.assertEqual(payload["content_source"], "derived")
        self.assertFalse(payload["at_me"])
        self.assertEqual(payload["mentioned_names"], [])

    def test_missing_message_fields_fall_back_to_safe_defaults(self):
        payload = daemon.database_inbound_payload(
            {},
            chat_id="wxid_friend",
            chat_type="private",
            chat_title="",
        )
        self.assertEqual(payload["chat_id"], "wxid_friend")
        self.assertEqual(payload["chat_type"], "private")
        self.assertEqual(payload["user_id"], "unknown")
        self.assertEqual(payload["senderId"], "unknown")
        self.assertEqual(payload["text"], "")
        self.assertEqual(payload["msg_id"], "")
        self.assertTrue(payload["local"])
        self.assertFalse(payload["at_me"])
        self.assertEqual(payload["mentioned_names"], [])
        self.assertEqual(payload["self_names"], [])
        self.assertEqual(payload["content_source"], "derived")

    def test_group_at_self_without_persona_names_is_not_guessed(self):
        payload = daemon.database_inbound_payload(
            group_message("@鲸鲸\u2005在吗"),
            chat_id="room_1@chatroom",
            chat_type="group",
            chat_title="深海鱼塘",
            own_username="wxid_self",
        )
        self.assertFalse(payload["at_me"])
        self.assertEqual(payload["mentioned_names"], ["鲸鲸"])
        self.assertEqual(payload["self_names"], [])

    def test_reply_and_pat_fields_are_not_fabricated_until_db_metadata_is_verified(self):
        payload = self.group(group_message("@鲸鲸\u2005回你上一条"))
        for field in (
            "reply_to_bot",
            "reply_to_name",
            "reply_to_user_id",
            "reply_body",
            "pat",
        ):
            self.assertNotIn(field, payload)

    def test_group_type_can_be_derived_from_chatroom_suffix(self):
        payload = daemon.database_inbound_payload(
            group_message("@鲸鲸\u2005在吗"),
            chat_id="room_1@chatroom",
            chat_type="",
            chat_title="深海鱼塘",
            self_names=self.names,
        )
        self.assertEqual(payload["chat_type"], "group")
        self.assertTrue(payload["at_me"])


if __name__ == "__main__":
    unittest.main()
