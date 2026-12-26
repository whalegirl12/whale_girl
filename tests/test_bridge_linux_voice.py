"""Linux 纯 AT-SPI 语音回复：决策、WAV 校验、成功发送与失败回退文字。"""

from __future__ import annotations

import io
import json
import tempfile
import unittest
import wave
from pathlib import Path
from unittest import mock

from bridge_linux import daemon, voice_send
from bridge_linux.atspi import SendResult


def _wav_bytes(seconds: float = 2.0, rate: int = 8000) -> bytes:
    out = io.BytesIO()
    with wave.open(out, "wb") as target:
        target.setnchannels(1)
        target.setsampwidth(2)
        target.setframerate(rate)
        target.writeframes(b"\x00\x00" * int(rate * seconds))
    return out.getvalue()


class _FakeControl:
    def auto_allowed(self) -> bool:
        return True


class _FakeAtspi:
    def __init__(self, title: str, initial_messages: list[str]):
        self.title = title
        self.messages = list(initial_messages)
        self.sent_texts: list[tuple[str, str]] = []

    def read_current_messages(self, expected_chat: str = ""):
        return self.title, tuple(self.messages)

    def send_text(self, text: str, target: str, **_kwargs) -> SendResult:
        self.sent_texts.append((target, text))
        self.messages.append(text)
        return SendResult(status="sent", reason="composer_cleared", target=target)


class TestVoiceSend(unittest.TestCase):
    def setUp(self):
        daemon._VOICE_HEALTH.update(failures=0, cooldown_until=0.0)
        self.addCleanup(setattr, daemon, "_VOICE_CONFIRM_TIMEOUT_SECONDS", daemon._VOICE_CONFIRM_TIMEOUT_SECONDS)

    def test_choose_respects_switches_explicit_request_and_plugin_override(self):
        base = {"Enabled": True, "Private": True, "Groups": True, "Probability": 0}
        self.assertEqual(voice_send.choose(base, "发个语音", False)[0], True)
        self.assertEqual(voice_send.choose(base, "别发语音，用文字", False), (False, "user_requested_text"))
        self.assertEqual(voice_send.choose(base, "发个语音", False, turn={"delivery": "text"})[0], False)
        self.assertEqual(voice_send.choose(base, "你好", False, turn={"delivery": "voice"})[0], True)
        self.assertEqual(voice_send.choose({**base, "Enabled": False}, "发个语音", False)[0], False)
        self.assertEqual(voice_send.choose({**base, "Groups": False}, "发个语音", True)[0], False)
        self.assertEqual(voice_send.choose({**base, "Probability": 100}, "你好", False, rng=lambda: 0.5)[0], True)
        self.assertEqual(voice_send.choose({**base, "Probability": 0}, "你好", False, rng=lambda: 0.0)[0], False)
        self.assertEqual(voice_send.choose(base, "他说发个语音吧", False)[0], False)

    def test_wav_finalize_and_short_audio_padding(self):
        raw = _wav_bytes(0.25, rate=8000)
        finalized = voice_send.finalize_wave(raw)
        self.assertEqual(finalized[:4], b"RIFF")
        with self.assertRaises(voice_send.VoiceSendError):
            voice_send.finalize_wave(b"not-a-wav")
        padded = voice_send.pad_short_speech(finalized)
        with wave.open(io.BytesIO(padded), "rb") as source:
            self.assertEqual(source.getnframes(), 8000)

    def _run_once(self, atspi, voice_dir: Path, fake_post):
        outbox_path = voice_dir / "outbox.json"
        outbox = {"version": daemon.OUTBOX_VERSION, "items": {}}
        state = daemon._state_default()
        with mock.patch.object(daemon, "_post", side_effect=fake_post):
            daemon.process_atspi_current_chat(
                atspi=atspi, state=state, outbox=outbox, outbox_path=outbox_path,
                token="tok", sender_enabled=True, control=_FakeControl(), voice_dir=voice_dir,
            )
            atspi.messages.append("你好呀")
            daemon.process_atspi_current_chat(
                atspi=atspi, state=state, outbox=outbox, outbox_path=outbox_path,
                token="tok", sender_enabled=True, control=_FakeControl(), voice_dir=voice_dir,
            )
        return state, outbox

    def test_selected_voice_sends_audio_without_text_and_ignores_own_voice_bubble(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / "voice-send.json").write_text(json.dumps({
                "Enabled": True, "Private": True, "Groups": True, "Probability": 100,
                "Provider": "breezeblue", "Voice": "voice_test_001",
            }), "utf-8")
            (folder / "voice-send-breeze.key").write_text("test-key", "utf-8")
            atspi = _FakeAtspi("alice", ["21:30", "旧消息"])
            webhook_calls = []
            sent_paths = []

            def fake_post(path, body, token="", timeout=20):
                if path == "/webhook/wechat":
                    webhook_calls.append(body)
                    return {"ok": True, "bubbles": ["在呢"]}
                return {"ok": True}

            def fake_synth(config, key, text, path, instructions=""):
                self.assertEqual(text, "在呢")
                self.assertEqual(key, "test-key")
                Path(path).write_bytes(_wav_bytes(2.0))
                return {"bytes": 32044, "durationSeconds": 2.0, "requestMs": 1}

            class FakeSender:
                def __init__(self, _atspi):
                    pass

                def send(self, path, target):
                    self.path = Path(path)
                    self.target = target
                    self.assert_exists = self.path.exists()
                    sent_paths.append(self)
                    return {"status": "submitted", "kind": "voice", "bytes": 32044, "durationSeconds": 2.0}

            with mock.patch.object(voice_send, "synthesize", side_effect=fake_synth), \
                 mock.patch.object(daemon, "VoicePressSender", FakeSender):
                state, outbox = self._run_once(atspi, folder, fake_post)
                self.assertEqual(len(webhook_calls), 1)
                self.assertEqual(atspi.sent_texts, [])
                self.assertEqual(len(sent_paths), 1)
                self.assertEqual(sent_paths[0].target, "alice")
                self.assertTrue(sent_paths[0].assert_exists)
                self.assertFalse(sent_paths[0].path.exists(), "临时音频发送后应删除")
                self.assertEqual(outbox["items"][next(iter(outbox["items"]))]["status"], "confirmed")
                # 下一次轮询看到自己的语音条占位与时间线，不触发回环。
                atspi.messages.extend(["语音2\"秒", "21:33"])
                outbox_path = folder / "outbox.json"
                with mock.patch.object(daemon, "_post", side_effect=fake_post):
                    daemon.process_atspi_current_chat(
                        atspi=atspi, state=state, outbox=outbox, outbox_path=outbox_path,
                        token="tok", sender_enabled=True, control=_FakeControl(), voice_dir=folder,
                    )
                self.assertEqual(len(webhook_calls), 1)

    def test_voice_failure_falls_back_to_text(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / "voice-send.json").write_text(json.dumps({
                "Enabled": True, "Private": True, "Groups": True, "Probability": 100,
                "Provider": "breezeblue", "Voice": "voice_test_001",
            }), "utf-8")
            (folder / "voice-send-breeze.key").write_text("test-key", "utf-8")
            atspi = _FakeAtspi("alice", ["21:30", "旧消息"])

            def fake_post(path, body, token="", timeout=20):
                if path == "/webhook/wechat":
                    return {"ok": True, "bubbles": ["文字回复"]}
                return {"ok": True}

            with mock.patch.object(voice_send, "synthesize", side_effect=voice_send.VoiceSendError("voice_http_401")):
                self._run_once(atspi, folder, fake_post)
            self.assertEqual(atspi.sent_texts, [("alice", "文字回复")])
            self.assertFalse(any((folder / "voice-send-jobs").glob("*.wav")))

    def _voice_folder(self, folder: Path):
        (folder / "voice-send.json").write_text(json.dumps({
            "Enabled": True, "Private": True, "Groups": True, "Probability": 100,
            "Provider": "breezeblue", "Voice": "voice_test_001",
        }), "utf-8")
        (folder / "voice-send-breeze.key").write_text("test-key", "utf-8")

    def test_voice_submit_requires_new_visible_bubble(self):
        class ConfirmingAtspi(_FakeAtspi):
            def read_current_chat(self, expected_chat: str = ""):
                return self.title, tuple(self.messages), False

        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            self._voice_folder(folder)
            atspi = ConfirmingAtspi("alice", ["21:30", "旧消息"])

            def fake_post(path, body, token="", timeout=20):
                return {"ok": True, "bubbles": ["在呢"]}

            def fake_synth(config, key, text, path, instructions=""):
                Path(path).write_bytes(_wav_bytes(2.0))
                return {"bytes": 32044, "durationSeconds": 2.0, "requestMs": 1}

            class FakeSender:
                def __init__(self, _atspi):
                    pass

                def send(self, path, target):
                    self_path = Path(path)
                    self_path.read_bytes()
                    atspi.messages.append('语音2"秒')
                    return {"status": "submitted", "kind": "voice", "bytes": 32044, "durationSeconds": 2.0}

            with mock.patch.object(voice_send, "synthesize", side_effect=fake_synth), \
                 mock.patch.object(daemon, "VoicePressSender", FakeSender):
                state, outbox = self._run_once(atspi, folder, fake_post)
            self.assertEqual(atspi.sent_texts, [])
            self.assertEqual(outbox["items"][next(iter(outbox["items"]))]["status"], "confirmed")
            self.assertEqual(daemon._VOICE_HEALTH["failures"], 0)

    def test_voice_click_without_new_bubble_falls_back_to_text(self):
        class StuckAtspi(_FakeAtspi):
            def read_current_chat(self, expected_chat: str = ""):
                return self.title, tuple(self.messages), False

        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            self._voice_folder(folder)
            daemon._VOICE_CONFIRM_TIMEOUT_SECONDS = 0.05
            atspi = StuckAtspi("alice", ["21:30", "旧消息"])

            def fake_post(path, body, token="", timeout=20):
                return {"ok": True, "bubbles": ["文字回复"]}

            def fake_synth(config, key, text, path, instructions=""):
                Path(path).write_bytes(_wav_bytes(2.0))
                return {"bytes": 32044, "durationSeconds": 2.0, "requestMs": 1}

            class FakeSender:
                def __init__(self, _atspi):
                    pass

                def send(self, path, target):
                    # 模拟点击提交被微信忽略：返回 submitted，但会话里没有新语音气泡。
                    return {"status": "submitted", "kind": "voice", "bytes": 32044, "durationSeconds": 2.0}

            with mock.patch.object(voice_send, "synthesize", side_effect=fake_synth), \
                 mock.patch.object(daemon, "VoicePressSender", FakeSender):
                state, outbox = self._run_once(atspi, folder, fake_post)
            self.assertEqual(atspi.sent_texts, [("alice", "文字回复")])
            self.assertEqual(outbox["items"][next(iter(outbox["items"]))]["status"], "confirmed")
            self.assertEqual(daemon._VOICE_HEALTH["failures"], 1)
            self.assertFalse(any((folder / "voice-send-jobs").glob("*.wav")))

    def test_outbox_reply_keeps_only_safe_voice_turn_fields(self):
        reply = daemon.outbox_reply({
            "bubbles": ["你好"],
            "voice": {"delivery": "voice", "instructions": "温柔一点", "secret": "drop-me"},
        })
        self.assertEqual(reply["voice"], {"delivery": "voice", "instructions": "温柔一点"})
        self.assertNotIn("voice", daemon.outbox_reply({"bubbles": ["你好"], "voice": {"delivery": "bad"}}))


if __name__ == "__main__":
    unittest.main()
