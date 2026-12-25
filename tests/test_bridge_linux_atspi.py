import unittest
from unittest import mock

from bridge_linux import atspi
from bridge_linux.atspi import AtspiBridgeError, AtspiWechat


TARGET = "文件传输助手"
MARKER = "鲸鲸 Linux 桥接自检 2026-12-07：文字发送测试。"


class EditorHintTests(unittest.TestCase):
    def test_voice_hint_requires_matching_header_before_stripping(self):
        suffix = ' 按住 Ctrl + Super 使用语音输入文字'
        item = atspi.NodeRef((0,1),None,'text',TARGET+suffix)
        label = atspi.NodeRef((0,2),None,'label',TARGET)
        self.assertEqual(atspi._editor_title(item,[item,label]),TARGET)
        self.assertEqual(atspi._editor_title(item,[item]),TARGET+suffix)


class Bounds:
    def __init__(self, rect):
        self.x, self.y, self.width, self.height = rect


class FakeNode:
    def __init__(
        self,
        name="",
        role="filler",
        children=None,
        *,
        bounds=(0, 0, 0, 0),
        editable=False,
        action_count=0,
        action_names=None,
        text="",
        clear_on_action=True,
        async_sets=0,
    ):
        self.name = name
        self.role = role
        self.children = list(children or [])
        self.bounds = tuple(bounds)
        self.editable = editable
        self.action_count = action_count
        self.action_names = tuple(action_names or (("click",) if action_count else ()))
        self.text = text
        self.clear_on_action = clear_on_action
        self.async_sets = async_sets
        self.pending_text = None
        self.pending_reads = 0
        self.action_calls = 0
        self.send_target = None

    def get_state_set(self):
        class States:
            @staticmethod
            def contains(_state):
                return True
        return States()

    def get_child_count(self):
        return len(self.children)

    def get_child_at_index(self, index):
        return self.children[index]

    def get_role_name(self):
        return self.role

    def get_name(self):
        return self.name

    def get_editable_text_iface(self):
        return self if self.editable else None

    def get_text_iface(self):
        return self if self.editable else None

    def get_action_iface(self):
        return self if self.action_count > 0 else None

    def get_n_actions(self):
        return self.action_count

    def get_action_name(self, index):
        return self.action_names[index]

    def get_component_iface(self):
        return self

    def get_extents(self, _coord_type):
        return Bounds(self.bounds)

    def set_text_contents(self, value):
        if self.async_sets <= 0:
            self.text = value
            return
        self.pending_text = value
        self.pending_reads = self.async_sets

    def get_character_count(self):
        return len(self.text)

    def get_text(self, _start, _end):
        if self.pending_text is not None:
            if self.pending_reads <= 0:
                self.text = self.pending_text
                self.pending_text = None
            else:
                self.pending_reads -= 1
        return self.text

    def do_action(self, _index):
        self.action_calls += 1
        if self.clear_on_action:
            if self.send_target is not None:
                self.send_target.text = ""
            else:
                self.text = ""
        return True


def make_app(*, editor_text="", message_items=(), editor_bounds=(335, 368, 324, 79)):
    search = FakeNode("搜索", "text", bounds=(165, 82, 96, 22), editable=True)
    editor = FakeNode(
        TARGET,
        "text",
        bounds=editor_bounds,
        editable=True,
        text=editor_text,
    )
    send = FakeNode("发送", "push button", bounds=(607, 454, 48, 29), action_count=1)
    send.send_target = editor
    toolbar = FakeNode("", "tool bar", [send], bounds=(320, 450, 340, 40))
    editor_parent = FakeNode("", "filler", [editor], bounds=editor_bounds)
    composer = FakeNode("", "filler", [editor_parent, toolbar], bounds=(315, 360, 360, 100))
    message_list = FakeNode(
        "",
        "list",
        [FakeNode(text, "list item") for text in message_items],
        bounds=(315, 117, 360, 242),
    )
    title = FakeNode(TARGET, "label", bounds=(331, 82, 84, 21))
    right = FakeNode("", "filler", [title, message_list, composer], bounds=(315, 70, 360, 410))
    left_list = FakeNode(
        "",
        "list",
        [FakeNode("other", "list item")],
        bounds=(127, 117, 188, 382),
    )
    hidden_list = FakeNode("", "list", [FakeNode("hidden", "list item")], bounds=(0, 0, 0, 0))
    frame = FakeNode("微信", "frame", [left_list, right, hidden_list], bounds=(66, 36, 610, 464))
    app = FakeNode("wechat", "application", [frame], bounds=(66, 36, 610, 464))
    desktop = FakeNode("desktop", "desktop", [app], bounds=(0, 0, 1920, 1080))
    return desktop, editor, send


class BridgeLinuxAtspiTests(unittest.TestCase):
    def setUp(self):
        self.bounds_patch = mock.patch.object(
            atspi,
            "_bounds",
            side_effect=lambda node, coord_type=None: tuple(node.bounds),
        )
        self.bounds_patch.start()
        self.visibility_patch = mock.patch('bridge_linux.login._visible', return_value=True)
        self.visibility_patch.start()
        self.addCleanup(self.visibility_patch.stop)
        self.addCleanup(self.bounds_patch.stop)

    def test_desktop_override_does_not_shadow_method(self):
        desktop, _, _ = make_app()
        client = AtspiWechat(desktop)
        self.assertEqual(client.find_application().get_name(), "wechat")

    def test_embedded_wechat_browser_is_not_a_second_desktop_client(self):
        desktop, _, _ = make_app()
        desktop.children.append(FakeNode('WeChatAppEx.bin', 'application'))
        self.assertEqual(AtspiWechat(desktop).find_application().get_name(), 'wechat')

    def test_release_notice_probe_never_dismisses_unnamed_or_other_dialogs(self):
        desktop, _, _ = make_app()
        app = desktop.children[0]
        app.children.append(FakeNode('微信', 'dialog', [
            FakeNode('退出登录?', 'label', bounds=(100, 100, 100, 20)),
            FakeNode('关闭', 'push button', bounds=(120, 130, 40, 20)),
        ], bounds=(90, 90, 200, 100)))
        client = AtspiWechat(desktop)
        self.assertEqual(client.release_notice_status()['status'], 'absent')

    def test_release_notice_requires_unique_named_window_and_visible_close(self):
        desktop, _, _ = make_app()
        app = desktop.children[0]
        notice = FakeNode('更新说明 4.1.13', 'dialog', [
            FakeNode('新功能介绍', 'label', bounds=(100, 100, 100, 20)),
            FakeNode('关闭', 'push button', bounds=(180, 100, 30, 20)),
        ], bounds=(90, 90, 200, 160))
        app.children.append(notice)
        result = AtspiWechat(desktop).release_notice_status()
        self.assertEqual(result, {'status': 'recognized', 'dismissed': False})
        app.children.append(notice)
        self.assertEqual(AtspiWechat(desktop).release_notice_status()['status'], 'ambiguous')

    def test_filehelper_builtin_title_alias_is_accepted(self):
        desktop, editor, _ = make_app()
        editor.name = 'File Transfer'
        self.assertEqual(AtspiWechat(desktop).nodes(TARGET).title, 'File Transfer')

    def test_filehelper_alias_does_not_accept_other_contacts(self):
        desktop, editor, _ = make_app()
        editor.name = 'File Transfer private group'
        with self.assertRaises(AtspiBridgeError) as caught:
            AtspiWechat(desktop).nodes(TARGET)
        self.assertEqual(caught.exception.code, 'target_mismatch')

    def test_visible_empty_message_list_is_allowed_for_send(self):
        desktop, _, _ = make_app()
        status = AtspiWechat(desktop).inspect(TARGET)
        self.assertTrue(status["ok"])
        self.assertTrue(status["sendReady"])
        self.assertFalse(status["receiveReady"])
        self.assertEqual(status["messageCount"], 0)
        self.assertEqual(status["messageListPath"], [0, 1, 1])

    def test_hidden_and_left_session_lists_are_not_selected(self):
        desktop, _, _ = make_app(message_items=("alpha", "beta"))
        nodes = AtspiWechat(desktop).nodes(TARGET)
        self.assertEqual(nodes.messages, ("alpha", "beta"))
        self.assertEqual(nodes.message_list_path, (0, 1, 1))

    def test_editor_outside_window_is_rejected(self):
        desktop, _, _ = make_app(editor_bounds=(0, 0, 100, 20))
        status = AtspiWechat(desktop).inspect(TARGET)
        self.assertFalse(status["ok"])
        self.assertEqual(status["reason"], "chat_view_not_ready")

    def test_dry_run_does_not_type_or_click(self):
        desktop, editor, send = make_app()
        result = AtspiWechat(desktop).send_text(MARKER, TARGET, dry_run=True)
        self.assertEqual(result.status, "ready")
        self.assertEqual(editor.text, "")
        self.assertEqual(send.action_calls, 0)

    def test_send_waits_for_async_text_and_verifies_submit(self):
        desktop, editor, send = make_app()
        editor.async_sets = 2
        result = AtspiWechat(desktop).send_text(MARKER, TARGET, verify_timeout=0.5)
        self.assertEqual(result.status, "sent")
        self.assertEqual(send.action_calls, 1)

    def test_existing_exact_marker_can_resume_without_overwrite(self):
        desktop, editor, send = make_app(editor_text=MARKER)
        result = AtspiWechat(desktop).send_text(
            MARKER,
            TARGET,
            resume_existing=True,
            verify_timeout=0.2,
        )
        self.assertEqual(result.status, "sent")
        self.assertEqual(send.action_calls, 1)

    def test_other_existing_draft_is_never_overwritten_or_cleared(self):
        desktop, editor, send = make_app(editor_text="user draft")
        with self.assertRaises(AtspiBridgeError) as caught:
            AtspiWechat(desktop).send_text(MARKER, TARGET, resume_existing=True)
        self.assertEqual(caught.exception.code, "draft_present")
        self.assertEqual(editor.text, "user draft")
        self.assertEqual(send.action_calls, 0)

    def test_clear_exact_refuses_a_different_draft(self):
        desktop, editor, _ = make_app(editor_text="user draft")
        with self.assertRaises(AtspiBridgeError) as caught:
            AtspiWechat(desktop).clear_exact_text(MARKER, TARGET)
        self.assertEqual(caught.exception.code, "draft_mismatch")
        self.assertEqual(editor.text, "user draft")

    def test_clear_exact_only_removes_the_matching_marker(self):
        desktop, editor, _ = make_app(editor_text=MARKER)
        status = AtspiWechat(desktop).clear_exact_text(MARKER, TARGET)
        self.assertEqual(status, "cleared")
        self.assertEqual(editor.text, "")

    def test_action_rejection_is_not_reported_as_sent(self):
        desktop, _, send = make_app()
        send.do_action = mock.Mock(return_value=False)
        result = AtspiWechat(desktop).send_text(MARKER, TARGET, verify_timeout=0.05)
        self.assertEqual(result.status, "not_sent")
        self.assertEqual(result.reason, "action_rejected")

    def test_setfocus_only_action_is_never_treated_as_click(self):
        desktop, editor, send = make_app(editor_text=MARKER)
        send.action_names = ("SetFocus",)
        send.do_action = mock.Mock(return_value=True)
        with self.assertRaises(AtspiBridgeError) as caught:
            AtspiWechat(desktop).send_text(
                MARKER,
                TARGET,
                resume_existing=True,
                submit_method="action",
            )
        self.assertEqual(caught.exception.code, "send_action_unavailable")
        send.do_action.assert_not_called()
        self.assertEqual(editor.text, MARKER)

    def test_mouse_submit_uses_verified_button_center_once(self):
        desktop, editor, send = make_app(editor_text=MARKER)
        send.action_names = ("SetFocus",)
        client = AtspiWechat(desktop)
        nodes = client.nodes(TARGET)
        def click_once(_bounds):
            editor.text = ""
            return True

        with mock.patch.object(client, "_prepare_mouse_submit", return_value=(nodes, (607, 454, 48, 29))), \
             mock.patch.object(atspi, "_mouse_click", side_effect=click_once) as click:
            result = client.send_text(
                MARKER,
                TARGET,
                resume_existing=True,
                submit_method="mouse",
                verify_timeout=0.2,
            )
        self.assertEqual(result.status, "sent")
        click.assert_called_once_with((607, 454, 48, 29))

    def test_mouse_submit_refuses_if_foreground_cannot_be_proven(self):
        desktop, editor, send = make_app(editor_text=MARKER)
        send.action_names = ("SetFocus",)
        client = AtspiWechat(desktop)
        with mock.patch.object(
            client,
            "_prepare_mouse_submit",
            side_effect=AtspiBridgeError("window_not_foreground", "not foreground"),
        ), mock.patch.object(atspi, "_mouse_click") as click:
            with self.assertRaises(AtspiBridgeError) as caught:
                client.send_text(
                    MARKER,
                    TARGET,
                    resume_existing=True,
                    submit_method="mouse",
                )
        self.assertEqual(caught.exception.code, "window_not_foreground")
        click.assert_not_called()
        self.assertEqual(editor.text, MARKER)

    def test_mouse_preflight_failure_leaves_empty_composer_untouched(self):
        desktop, editor, send = make_app()
        send.action_names = ("SetFocus",)
        client = AtspiWechat(desktop)
        with mock.patch.object(
            client,
            "_prepare_mouse_submit",
            side_effect=AtspiBridgeError("main_window_missing", "missing"),
        ), mock.patch.object(atspi, "_mouse_click") as click:
            with self.assertRaises(AtspiBridgeError):
                client.send_text(MARKER, TARGET)
        self.assertEqual(editor.text, "")
        click.assert_not_called()


if __name__ == "__main__":
    unittest.main()
