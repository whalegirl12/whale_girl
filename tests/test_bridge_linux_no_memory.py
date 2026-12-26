"""验证 Linux 桥接默认严禁读取微信进程内存，且纯 AT-SPI 模式可完成收发、表情包与定时提醒。"""

from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from bridge_linux import daemon, key_probe, settings, supervisor
from bridge_linux import atspi as atspi_engine
from bridge_linux.atspi import SendResult


class _FakeControl:
    def __init__(self, allowed: bool = True):
        self._allowed = allowed

    def auto_allowed(self) -> bool:
        return self._allowed


class _FakeAtspi:
    """本地模拟 AT-SPI 微信主聊天窗，不访问任何真实进程或内存。"""

    def __init__(self, title: str, initial_messages: list[str]):
        self.title = title
        self.messages = list(initial_messages)
        self.sent_texts: list[tuple[str, str]] = []

    def read_current_messages(self, expected_chat: str = ""):
        return self.title, tuple(self.messages)

    def send_text(self, text: str, target: str, **_kwargs) -> SendResult:
        self.sent_texts.append((target, text))
        # 模拟发送后消息立刻出现在微信 AT-SPI 列表尾部
        self.messages.append(text)
        return SendResult(status="sent", reason="composer_cleared", target=target)


class _FakeGroupAtspi(_FakeAtspi):
    """群聊版：标题栏多出成员数标签，AT-SPI 读到的是一组消息文本。"""

    def read_current_chat(self, expected_chat: str = ""):
        return self.title, tuple(self.messages), True


class TestBridgeLinuxNoProcessMemory(unittest.TestCase):
    def test_atspi_group_chat_is_marked_group_and_not_forced_at_me(self):
        group = daemon.atspi_inbound_payload("群聊", "@鲸鱼 冒个泡吧", "atspi:g:1", is_group=True)
        self.assertEqual(group["chat_type"], "group")
        self.assertEqual(group["chat_title"], "群聊")
        self.assertFalse(group["at_me"])
        private = daemon.atspi_inbound_payload("alice", "在吗", "atspi:p:1")
        self.assertEqual(private["chat_type"], "private")
        self.assertTrue(private["at_me"])
        self.assertEqual(private["chat_title"], "")

    def test_group_title_member_count_detects_group_only_in_header(self):
        header_sentinel, title_sentinel, body_sentinel, fullwidth_sentinel = (object() for _ in range(4))
        nodes = [
            atspi_engine.NodeRef((1,), header_sentinel, "label", "示例群聊(3)"),
            atspi_engine.NodeRef((2,), title_sentinel, "label", "示例群聊"),
            atspi_engine.NodeRef((3,), body_sentinel, "label", "消息正文(3)"),
            atspi_engine.NodeRef((4,), fullwidth_sentinel, "label", "示例群聊（5）"),
        ]
        editor_bounds = (100, 420, 600, 80)
        frame_bounds = (100, 20, 900, 700)
        bounds_by_node = {
            header_sentinel: (100, 44, 120, 24),
            body_sentinel: (100, 500, 120, 24),
            fullwidth_sentinel: (100, 70, 120, 24),
        }
        with mock.patch.object(atspi_engine, "_bounds", side_effect=lambda node: bounds_by_node.get(node, (0, 0, 0, 0))):
            self.assertEqual(atspi_engine._group_member_count("示例群聊", nodes, frame_bounds, editor_bounds), 3)
            self.assertIsNone(atspi_engine._group_member_count("alice", nodes, frame_bounds, editor_bounds))
            # 标题栏里可带全角括号；正文区里的「xxx(3)」和私聊标题后面的普通文字都不算成员数。
            header_only = [nodes[3]]
            self.assertEqual(atspi_engine._group_member_count("示例群聊", header_only, frame_bounds, editor_bounds), 5)
            self.assertIsNone(atspi_engine._group_member_count("示例群聊", [nodes[2]], frame_bounds, editor_bounds))
            self.assertIsNone(atspi_engine._group_member_count("消息正文", [nodes[2]], frame_bounds, editor_bounds))

    def test_atspi_group_chat_loop_posts_group_payload(self):
        with tempfile.TemporaryDirectory() as tmp:
            outbox_path = Path(tmp) / "outbox.json"
            outbox = {"version": daemon.OUTBOX_VERSION, "items": {}}
            state = daemon._state_default()
            atspi = _FakeGroupAtspi("示例群聊", ["@鲸鱼 旧消息"])
            webhook_calls = []

            def fake_post(path: str, body: dict, token: str = "", timeout: int = 20):
                if path == "/webhook/wechat":
                    webhook_calls.append(body)
                    return {"ok": True, "bubbles": ["在呢"]}
                return {"ok": True}

            with mock.patch.object(daemon, "_post", side_effect=fake_post):
                self.assertTrue(daemon.process_atspi_current_chat(
                    atspi=atspi, state=state, outbox=outbox, outbox_path=outbox_path,
                    token="tok", sender_enabled=True, control=_FakeControl(True),
                ))
                self.assertEqual(webhook_calls, [])
                atspi.messages.append("@鲸鱼 冒个泡吧")
                self.assertTrue(daemon.process_atspi_current_chat(
                    atspi=atspi, state=state, outbox=outbox, outbox_path=outbox_path,
                    token="tok", sender_enabled=True, control=_FakeControl(True),
                ))
            self.assertEqual(len(webhook_calls), 1)
            self.assertEqual(webhook_calls[0]["text"], "@鲸鱼 冒个泡吧")
            self.assertEqual(webhook_calls[0]["chat_type"], "group")
            self.assertEqual(webhook_calls[0]["chat_title"], "示例群聊")
            self.assertFalse(webhook_calls[0]["at_me"])
            self.assertNotEqual(webhook_calls[0]["chat_id"], "filehelper")
            self.assertEqual(atspi.sent_texts, [("示例群聊", "在呢")])

    def test_default_disables_process_memory_and_blocks_key_probe(self):
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("WHALE_ALLOW_WECHAT_MEMORY_READ", None)
            os.environ.pop("WHALE_NO_PROCESS_MEMORY", None)
            self.assertTrue(settings.process_memory_disabled({}))
            with mock.patch.object(key_probe.os, "open") as mock_open, \
                 mock.patch.object(key_probe, "scan_process_memory") as mock_scan, \
                 mock.patch.object(key_probe, "load_config", return_value={}):
                res = key_probe.probe()
            self.assertFalse(res["ok"])
            self.assertEqual(res["reason"], "process_memory_disabled")
            mock_open.assert_not_called()
            mock_scan.assert_not_called()

    def test_supervisor_does_not_open_proc_mem_by_default(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sup = supervisor.Supervisor(
                root,
                environ={
                    "WHALE_DATA_HOME": str(root / "data"),
                    "WHALE_CONFIG_HOME": str(root / "config"),
                    "XDG_RUNTIME_DIR": str(root / "run"),
                },
                full_config={"linux": {"profile": "server-headless"}},
                popen=mock.MagicMock(return_value=mock.MagicMock(pid=999)),
                clock=lambda: 100.0,
            )
            spec = supervisor.ComponentSpec(
                name="bridge",
                argv=["python3", "-m", "bridge_linux.daemon"],
                env={},
                cwd=root,
                log_path=root / "bridge.log",
            )
            with mock.patch.dict(os.environ, {}, clear=False):
                os.environ.pop("WHALE_ALLOW_WECHAT_MEMORY_READ", None)
                os.environ.pop("WHALE_NO_PROCESS_MEMORY", None)
                with mock.patch("bridge_linux.session.wechat_pids", return_value=[123]), \
                     mock.patch.object(supervisor.os, "open") as mock_open:
                    comp = sup._popen_component(spec)
                self.addCleanup(comp.log_handle.close)
                mock_open.assert_not_called()

    def test_atspi_current_chat_full_loop_without_echo_or_memory(self):
        with tempfile.TemporaryDirectory() as tmp:
            outbox_path = Path(tmp) / "outbox.json"
            outbox = {"version": daemon.OUTBOX_VERSION, "items": {}}
            state = daemon._state_default()
            atspi = _FakeAtspi("alice", ["21:30", "历史旧消息"])
            control = _FakeControl(True)
            webhook_calls = []

            def fake_post(path: str, body: dict, token: str = "", timeout: int = 20):
                if path == "/webhook/wechat":
                    webhook_calls.append(body)
                    return {"ok": True, "bubbles": ["在呢", "咋啦"]}
                return {"ok": True}

            with mock.patch.object(daemon, "_post", side_effect=fake_post):
                # 第 1 拍：首次附着只建基线，绝不回复历史旧消息
                changed1 = daemon.process_atspi_current_chat(
                    atspi=atspi,
                    state=state,
                    outbox=outbox,
                    outbox_path=outbox_path,
                    token="tok",
                    sender_enabled=True,
                    control=control,
                )
                self.assertTrue(changed1)
                self.assertEqual(len(webhook_calls), 0)
                self.assertEqual(len(atspi.sent_texts), 0)

                # 第 2 拍：用户发来一条新消息 -> 调内核并发送两条气泡
                atspi.messages.append("21:32")
                atspi.messages.append("你好呀")
                changed2 = daemon.process_atspi_current_chat(
                    atspi=atspi,
                    state=state,
                    outbox=outbox,
                    outbox_path=outbox_path,
                    token="tok",
                    sender_enabled=True,
                    control=control,
                )
                self.assertTrue(changed2)
                self.assertEqual(len(webhook_calls), 1)
                self.assertEqual(webhook_calls[0]["text"], "你好呀")
                self.assertEqual(webhook_calls[0]["senderName"], "alice")
                self.assertEqual(atspi.sent_texts, [("alice", "在呢"), ("alice", "咋啦")])

                # 第 3 拍：轮询看到自己刚发的「在呢」「咋啦」与图片/系统提示 -> 严禁回环！
                atspi.messages.extend(["[图片]", "以上是打招呼的消息", "昨天 20:00"])
                changed3 = daemon.process_atspi_current_chat(
                    atspi=atspi,
                    state=state,
                    outbox=outbox,
                    outbox_path=outbox_path,
                    token="tok",
                    sender_enabled=True,
                    control=control,
                )
                self.assertTrue(changed3)
                self.assertEqual(len(webhook_calls), 1, "自发消息或系统/时间行绝不能触发回环")

                # 第 4 拍：用户再发一条新消息 -> 正常继续回复
                atspi.messages.append("你是什么模型")
                changed4 = daemon.process_atspi_current_chat(
                    atspi=atspi,
                    state=state,
                    outbox=outbox,
                    outbox_path=outbox_path,
                    token="tok",
                    sender_enabled=True,
                    control=control,
                )
                self.assertTrue(changed4)
                self.assertEqual(len(webhook_calls), 2)
                self.assertEqual(webhook_calls[1]["text"], "你是什么模型")

    def test_atspi_sticker_queue_and_reminders_without_memory(self):
        atspi = _FakeAtspi("文件传输助手", ["旧消息"])
        control = _FakeControl(True)
        state = daemon._state_default()
        acked = []

        def fake_get(path: str, token: str = ""):
            if path == "/api/stickers/pending":
                return {"items": [{"id": "stk-1", "chat": "文件传输助手", "chatName": "文件传输助手"}]}
            if path == "/api/reminders/due":
                return {"items": [{"id": "rem-1", "wxid": "filehelper", "name": "文件传输助手", "delivery": "text", "text": "记得喝水"}]}
            return {}

        def fake_post(path: str, body: dict, token: str = "", timeout: int = 20):
            if path == "/api/stickers/claim":
                return {"item": {"id": "stk-1", "status": "sending", "path": "/private/tmp/demo.png"}}
            acked.append((path, body))
            return {"ok": True}

        with mock.patch.object(daemon, "_get", side_effect=fake_get), \
             mock.patch.object(daemon, "_post", side_effect=fake_post), \
             mock.patch.object(daemon.ImageClipboardSender, "send", return_value={"status": "submitted"}):
            ok_stk = daemon.process_sticker_queue_atspi(
                atspi=atspi,
                token="tok",
                control=control,
                current_chat="文件传输助手",
            )
            ok_rem = daemon.process_due_reminders_atspi(
                atspi=atspi,
                token="tok",
                control=control,
                state=state,
                current_chat="文件传输助手",
            )

        self.assertTrue(ok_stk)
        self.assertTrue(ok_rem)
        self.assertIn(("/api/stickers/ack", {"id": "stk-1", "status": "confirmed", "error": ""}), acked)
        self.assertIn(("/api/reminders/ack", {"id": "rem-1", "ok": True, "error": ""}), acked)
        self.assertEqual(atspi.sent_texts, [("文件传输助手", "记得喝水")])
        # 确认提醒文本已登记进回声表，下一拍不会回环
        chat_key = daemon._safe_label("文件传输助手")
        self.assertTrue(daemon.consume_atspi_echo(state["atspi"][chat_key], "记得喝水"))

    def test_atspi_sidebar_unread_switch_and_bootstrap(self):
        # 解析真实 Linux 微信侧边栏格式
        row_alice = daemon.parse_atspi_sidebar_row("alice\n[1条] \n你是什么模型\n21:57\n")
        self.assertEqual(row_alice, {"title": "alice", "unread": 1, "preview": "你是什么模型", "time": "21:57"})
        row_news = daemon.parse_atspi_sidebar_row("腾讯新闻\n[3条] \n头条新闻\n21:14\n")
        self.assertEqual(row_news["title"], "腾讯新闻")
        self.assertEqual(row_news["unread"], 3)

        state = daemon._state_default()
        # 第 1 拍只建基线，不切到已有历史未读
        t1, p1, c1 = daemon.plan_atspi_sidebar_switch(state, [row_alice, row_news], "文件传输助手")
        self.assertIsNone(t1)
        self.assertTrue(c1)

        # 第 2 拍：腾讯新闻新增未读应被忽略；非系统联系人 alice 新增未读应触发切换
        row_news_2 = daemon.parse_atspi_sidebar_row("腾讯新闻\n[4条] \n又一条\n21:58\n")
        row_alice_2 = daemon.parse_atspi_sidebar_row("alice\n[2条] \n在不在呀\n21:58\n")
        t2, p2, c2 = daemon.plan_atspi_sidebar_switch(state, [row_news_2, row_alice_2], "文件传输助手")
        self.assertEqual(t2, "alice")
        self.assertEqual(p2, "在不在呀")
        self.assertTrue(c2)

        # 首次切入 alice 带 bootstrap_unread_preview：只回复新消息「在不在呀」，不重回旧历史
        with tempfile.TemporaryDirectory() as tmp:
            outbox_path = Path(tmp) / "outbox.json"
            outbox = {"version": daemon.OUTBOX_VERSION, "items": {}}
            atspi = _FakeAtspi("alice", ["很早的旧消息", "21:58", "在不在呀"])
            control = _FakeControl(True)
            calls = []

            def fake_post(path: str, body: dict, token: str = "", timeout: int = 20):
                if path == "/webhook/wechat":
                    calls.append(body)
                    return {"ok": True, "bubbles": ["在呀"]}
                return {"ok": True}

            with mock.patch.object(daemon, "_post", side_effect=fake_post):
                daemon.process_atspi_current_chat(
                    atspi=atspi,
                    state=state,
                    outbox=outbox,
                    outbox_path=outbox_path,
                    token="tok",
                    sender_enabled=True,
                    control=control,
                    bootstrap_unread_preview=p2,
                )
            self.assertEqual(len(calls), 1)
            self.assertEqual(calls[0]["text"], "在不在呀")
            self.assertEqual(atspi.sent_texts, [("alice", "在呀")])

    def test_recovery_checks_accept_atspi_ready_without_database(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = {
                "WHALE_DATA_HOME": str(root / "data"),
                "WHALE_CONFIG_HOME": str(root / "config"),
                "XDG_RUNTIME_DIR": str(root / "run"),
            }
            sup = supervisor.Supervisor(
                root,
                environ=env,
                full_config={"linux": {"profile": "server-headless"}},
                clock=lambda: 200.0,
            )
            fake_proc = mock.MagicMock()
            fake_proc.poll.return_value = None
            sup._components["bridge"] = supervisor.ComponentRuntime(
                spec=supervisor.ComponentSpec("bridge", ["python3"], {}, root, root / "b.log"),
                process=fake_proc,
                log_handle=mock.MagicMock(),
                state="running",
                pid=777,
                started_at=150.0,
            )
            marker = {
                "pid": 777,
                "database": False,
                "atspi": True,
                "account": "acct123",
                "at": 195.0,
            }
            ui_ok = {"loggedIn": True, "target": True, "draft": True, "focus": True}
            with mock.patch.dict(os.environ, {}, clear=False):
                os.environ.pop("WHALE_ALLOW_WECHAT_MEMORY_READ", None)
                with mock.patch.object(supervisor, "probe_ui", return_value=ui_ok), \
                     mock.patch.object(supervisor, "read_json", side_effect=[{}, marker]):
                    checks = sup._recovery_checks()
            self.assertTrue(all(checks.values()), f"纯 AT-SPI 恢复校验应全部通过: {checks}")


if __name__ == "__main__":
    unittest.main()
