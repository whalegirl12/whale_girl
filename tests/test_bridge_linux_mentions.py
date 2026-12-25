import unittest

from bridge_linux.mentions import (
    derive_mention_fields,
    format_group_reply,
    mentions_identity,
    parse_group_message,
    resolve_self_names,
)


class LinuxMentionTests(unittest.TestCase):
    def test_structured_atuserlist_wins_over_display_name_changes(self):
        message = parse_group_message(
            "wxid_sender:\n@Old Name hello",
            '<msg><atuserlist>wxid_self_1234</atuserlist></msg>',
        )
        self.assertEqual(message.sender, "wxid_sender")
        self.assertTrue(mentions_identity(
            message,
            self_usernames={"wxid_self_1234"},
            self_names={"New Name"},
        ))

    def test_display_name_fallback_is_exact_after_normalization(self):
        message = parse_group_message("wxid_sender:\n@Alice\u2005hello")
        self.assertFalse(mentions_identity(message, self_names={"Bob"}))
        self.assertTrue(mentions_identity(message, self_names={"Alice"}))

    def test_broadcast_mentions_are_not_treated_as_identity(self):
        message = parse_group_message("wxid_sender:\n@所有人 hello")
        self.assertFalse(mentions_identity(message, self_names={"所有人"}))

    def test_structured_atuserlist_without_self_overrides_similar_display_name(self):
        message = parse_group_message(
            "wxid_sender:\n@Alice hello",
            "<msg><atuserlist>wxid_someone_else</atuserlist></msg>",
        )
        self.assertFalse(mentions_identity(
            message,
            self_usernames={"wxid_self"},
            self_names={"Alice"},
        ))

    def test_display_mention_ends_at_space_or_punctuation(self):
        message = parse_group_message("wxid_sender:\n@Alice 你好，@Bob，再见")
        self.assertEqual(message.display_mentions, ("Alice", "Bob"))
        self.assertTrue(mentions_identity(message, self_names={"Alice"}))
        self.assertFalse(mentions_identity(message, self_names={"Ali"}))

    def test_reply_format_uses_wechat_at_delimiter(self):
        self.assertEqual(format_group_reply("Alice", "hello"), "@Alice\u2005hello")

    def test_resolve_self_names_uses_persona_and_drops_internal_ids(self):
        config = {"persona": {
            "name": "鲸鲸",
            "aliases": ["小鲸", "鲸鲸", "所有人", "wxid_self", " All "],
        }}
        self.assertEqual(
            resolve_self_names(config, extra_names=["鲸鱼娘", ""], exclude=["wxid_self"]),
            ("鲸鲸", "小鲸", "鲸鱼娘"),
        )
        self.assertEqual(resolve_self_names({"persona": []}), ())
        self.assertEqual(resolve_self_names(None), ())

    def test_derive_fields_at_self_via_display_name(self):
        fields = derive_mention_fields(
            "@鲸鲸\u2005在吗",
            self_names=("鲸鲸", "小鲸"),
        )
        self.assertTrue(fields["at_me"])
        self.assertEqual(fields["mentioned_names"], [])
        self.assertEqual(fields["self_names"], ["鲸鲸", "小鲸"])

    def test_derive_fields_at_other_does_not_address_bot(self):
        fields = derive_mention_fields(
            "@张三\u2005你来看看",
            self_names=("鲸鲸", "小鲸"),
        )
        self.assertFalse(fields["at_me"])
        self.assertEqual(fields["mentioned_names"], ["张三"])

    def test_derive_fields_self_and_other_mentions_are_split_apart(self):
        fields = derive_mention_fields(
            "@小鲸\u2005@张三，帮他看看",
            self_names=("鲸鲸", "小鲸"),
        )
        self.assertTrue(fields["at_me"])
        self.assertEqual(fields["mentioned_names"], ["张三"])

    def test_derive_fields_ignores_broadcast_and_group_title(self):
        broadcast = derive_mention_fields(
            "@所有人\u2005开会",
            self_names=("鲸鲸",),
        )
        self.assertFalse(broadcast["at_me"])
        self.assertEqual(broadcast["mentioned_names"], [])
        titled = derive_mention_fields(
            "@深海鱼塘\u2005在吗",
            self_names=("鲸鲸",),
            group_title="深海鱼塘",
        )
        self.assertEqual(titled["mentioned_names"], [])

    def test_derive_fields_structured_username_wins_over_renamed_display(self):
        fields = derive_mention_fields(
            "hello",
            self_usernames=("wxid_self",),
            self_names=("New Name",),
            source="<msg><atuserlist>wxid_self</atuserlist></msg>",
        )
        self.assertTrue(fields["at_me"])
        self.assertEqual(fields["mentioned_names"], [])

    def test_derive_fields_bare_name_is_left_to_kernel_alias_cleanup(self):
        fields = derive_mention_fields("鲸鲸今天好累", self_names=("鲸鲸",))
        self.assertFalse(fields["at_me"])
        self.assertEqual(fields["mentioned_names"], [])

    def test_derive_fields_private_never_infers_group_addressing(self):
        fields = derive_mention_fields(
            "@鲸鲸 在吗",
            is_group=False,
            self_names=("鲸鲸",),
        )
        self.assertFalse(fields["at_me"])
        self.assertEqual(fields["mentioned_names"], [])
        self.assertEqual(fields["self_names"], ["鲸鲸"])

    def test_derive_fields_without_names_reports_what_it_sees(self):
        self.assertEqual(
            derive_mention_fields("@鲸鲸 在吗"),
            {"at_me": False, "mentioned_names": ["鲸鲸"], "self_names": []},
        )
        self.assertEqual(
            derive_mention_fields(None),
            {"at_me": False, "mentioned_names": [], "self_names": []},
        )


if __name__ == "__main__":
    unittest.main()
