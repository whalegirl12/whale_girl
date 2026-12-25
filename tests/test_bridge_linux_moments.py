import unittest
from contextlib import nullcontext
from unittest.mock import Mock, patch
from test_bridge_linux_atspi import FakeNode
from bridge_linux import moments


class TextMoments(unittest.TestCase):
    def setUp(self):
        self.submit = FakeNode("发表", "button", action_count=1)
        self.field = FakeNode(role="text", editable=True)
        self.menu = FakeNode("发表文字", "menu item", action_count=1)
        self.frame = FakeNode("朋友圈", "frame", [FakeNode("发表", "button")])
        self.app = FakeNode(children=[self.frame, self.menu])
        self.app.get_process_id = lambda: 13
        self.atspi = Mock()
        self.atspi.find_application.return_value = self.app
        self.control = Mock()
        self.control.automatic_write.return_value = nullcontext()
        self.menu.do_action = self.open_editor

    def open_editor(self, index):
        self.frame.children.append(FakeNode(children=[
            self.field, self.submit, FakeNode("取消", "button")]))
        return True

    def run_job(self, permissions):
        calls = []
        def post(path, body):
            calls.append((path, body))
            if path.endswith("/claim"):
                self.assertNotIn("publishOnly", body)
                return {"job": {"id": "a", "action": "publish", "query": {"text": "鲸鲸 🐋"}}}
            if path.endswith("/publish-gate"):
                return {"allowed": permissions.pop(0)}
            return {}
        with patch.object(moments, "_bounds", return_value=(10, 20, 30, 40)),                 patch.object(moments.subprocess, "run"):
            moments.poll(post, "fixture", self.atspi, self.control, 13, lambda: True)
        self.assertTrue(calls[-1][0].endswith("/complete"))
        return calls[-1][1]["publishStatus"]

    def test_submit_once_without_claiming_success(self):
        self.assertEqual(self.run_job([True, True]), "unconfirmed")
        self.assertEqual(self.field.text, "鲸鲸 🐋")
        self.assertEqual(self.submit.action_calls, 1)

    def test_revoke_before_submit(self):
        self.assertEqual(self.run_job([True, False]), "failed")
        self.assertEqual(self.submit.action_calls, 0)

    def test_existing_draft(self):
        self.field.text = "保留草稿"
        self.open_editor(0)
        self.assertEqual(self.run_job([True]), "failed")
        self.assertEqual(self.field.text, "保留草稿")
        self.assertEqual(self.submit.action_calls, 0)

    def test_image_picker_checks_path_and_open(self):
        import tempfile
        from pathlib import Path
        with tempfile.TemporaryDirectory() as directory, patch.object(moments, "data_home", return_value=Path(directory)):
            root = Path(directory) / "moments" / "post-images"
            root.mkdir(parents=True)
            path = root / "测试 图片.png"
            path.touch()
            field = FakeNode("文件名：", "text", editable=True)
            button = FakeNode("打开", "button", action_count=1)
            dialog = FakeNode("选择图片", "dialog", [field, button])
            post = FakeNode("发表", "button", action_count=1)
            post.do_action = lambda _: self.app.children.append(dialog) or True
            outside = Path(directory) / "other.png"
            outside.touch()
            with self.assertRaises(ValueError):
                moments.choose_image(self.app, outside, post)
            moments.choose_image(self.app, path, post)
            self.assertEqual(field.text, str(path.resolve()))
            self.assertEqual(button.action_calls, 1)

    def test_feed_target_and_duplicate(self):
        button = FakeNode("赞", "button", action_count=1)
        row = FakeNode("朋友\n午后散步", "list item", [button])
        self.frame.children.append(row)
        self.assertEqual(moments.entries(self.frame)[0][1]["text"], "午后散步")
        query = {"publisher": "朋友", "keyword": "散步"}
        moments.interact(self.app, self.frame, "like", query, lambda: True)
        self.frame.children.append(row)
        with self.assertRaises(ValueError):
            moments.interact(self.app, self.frame, "like", query, lambda: True)
        self.assertEqual(button.action_calls, 1)

    def test_comment_rechecks_before_submit(self):
        button = FakeNode("评论", "button", action_count=1)
        row = FakeNode("朋友\n午后散步", "list item", [button])
        send = FakeNode("发送", "button", action_count=1)
        self.frame.children.extend([row, send])
        button.do_action = lambda _: self.frame.children.append(self.field) or True
        query = {"publisher": "朋友", "keyword": "散步", "content": "天气好"}
        auth = iter([True, False])
        with self.assertRaises(ValueError):
            moments.interact(self.app, self.frame, "comment", query, lambda: next(auth))
        self.assertEqual(send.action_calls, 0)
