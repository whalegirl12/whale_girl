import hashlib
import ctypes
import importlib.util
import json
import os
import struct
import sys
import tempfile
import unittest
import wave
from pathlib import Path
from types import SimpleNamespace
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("voice_media", ROOT / "bridge" / "voice_media.py")
media = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(media)

WORKER_SPEC = importlib.util.spec_from_file_location("voice_worker", ROOT / "bridge" / "voice_worker.py")
worker = importlib.util.module_from_spec(WORKER_SPEC)
WORKER_SPEC.loader.exec_module(worker)

HOST_SPEC = importlib.util.spec_from_file_location("voice_host", ROOT / "bridge" / "voice_host.py")
host = importlib.util.module_from_spec(HOST_SPEC)
HOST_SPEC.loader.exec_module(host)


class VoiceMediaTest(unittest.TestCase):
    @staticmethod
    def _wav():
        payload = b"\0\0" * 16000
        return (b"RIFF" + struct.pack("<I", 36 + len(payload)) + b"WAVE"
                + b"fmt " + struct.pack("<IHHIIHH", 16, 1, 1, 16000, 32000, 2, 16)
                + b"data" + struct.pack("<I", len(payload)) + payload)

    def test_volcengine_standard_clone_request_and_speed(self):
        pcm = b"\0\0" * 32000

        class Response:
            status_code = 200
            def iter_content(self, _size):
                import base64
                event = json.dumps({"code": 0, "data": base64.b64encode(pcm).decode()}).encode() + b"\n"
                yield event[:11]
                yield event[11:] + b'{"code":20000000,"message":"ok","data":null}'

        class Session:
            def __enter__(self): return self
            def __exit__(self, *_args): return False
            def post(self, url, **kwargs):
                self.url, self.kwargs = url, kwargs
                return Response()

        for mode, voice, resource, rate in (
            ("standard", "zh_female_vv_uranus_bigtts", "seed-tts-2.0", 50),
            ("clone", "iclv_custom_123", "seed-icl-2.0", -25),
        ):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as root:
                session = Session()
                settings = {"Provider": "volcengine", "Model": mode, "Voice": voice,
                            "Speed": 1.5 if mode == "standard" else 0.75}
                with mock.patch.object(media, "_session", return_value=session):
                    result = media.synthesize(settings, "test-key", "测试内容", str(Path(root) / "out.wav"))
                request = session.kwargs
                self.assertEqual(session.url, media.VOLCENGINE_BASE)
                self.assertEqual(request["headers"]["X-Api-Key"], "test-key")
                self.assertEqual(request["headers"]["X-Api-Resource-Id"], resource)
                body = request["json"]["req_params"]
                self.assertEqual(body["speaker"], voice)
                if mode == "clone":
                    self.assertEqual(body["model"], "seed-tts-2.0-standard")
                self.assertEqual(body["audio_params"]["speech_rate"], rate)
                self.assertEqual(body["audio_params"]["format"], "pcm")
                with wave.open(str(Path(root) / "out.wav"), "rb") as output:
                    self.assertEqual((output.getnchannels(), output.getsampwidth(), output.getframerate()), (1, 2, 24000))
                    self.assertEqual(output.getnframes(), 32000)
                self.assertTrue(result["HttpStatus"] == 200)

    def test_volcengine_catalog_and_sanitized_errors(self):
        self.assertEqual(media.catalog("volcengine", "", True, "播客")[0]["Id"], "zh_male_shenyeboke_uranus_bigtts")
        self.assertEqual(media.catalog("volcengine", "", True, "Vv_")[0]["Name"], "Vivi 2.0")
        self.assertEqual(media.catalog("volcengine", "", True, "", "clone"), [])
        self.assertNotIn("sensitive", str(media._volc_error(403, "clone", "sensitive")))
        with tempfile.TemporaryDirectory() as root, self.assertRaisesRegex(ValueError, "复刻"):
            media.save_settings(root, {"Provider": "volcengine", "Model": "clone", "CloneVoice": ""})

    def test_volcengine_settings_keep_separate_mode_voices_and_speed_bounds(self):
        legacy = media.normalize_settings({"Provider": "volcengine", "Model": "clone", "Voice": "legacy-clone-id"})
        self.assertEqual(legacy["CloneVoice"], "legacy-clone-id")
        self.assertEqual(legacy["Voice"], "legacy-clone-id")
        with tempfile.TemporaryDirectory() as root:
            value = media.normalize_settings({"Provider": "volcengine", "Model": "clone",
                                              "StandardVoice": "standard-id", "CloneVoice": "clone-id",
                                              "Speed": 1.25})
            self.assertEqual(value["Voice"], "clone-id")
            self.assertEqual(value["StandardVoice"], "standard-id")
            self.assertEqual(value["Speed"], 1.25)
            with self.assertRaisesRegex(ValueError, "语速"):
                media.save_settings(root, {**value, "Speed": 2.1})

    def test_volcengine_phone_settings_round_trip(self):
        with tempfile.TemporaryDirectory() as root, mock.patch.object(
                host.voice_media, "list_audio_devices", return_value=[{"id": "out", "name": "Output"}]), mock.patch.object(
                host.voice_media, "save_key"), mock.patch.object(
                host.voice_media, "load_key", return_value="fixture-key"):
            body = dict(action="voice-save", provider="volcengine", model="clone", voice="clone-id",
                        standardVoice="standard-id", cloneVoice="clone-id", speed=1.3,
                        device="out", probability=25, timeout=85, groups=True, privateChats=True,
                        hotkey="Ctrl+Alt", instructions="", apiKey="")
            host.run(root, body)
            loaded = media.load_settings(root)
            self.assertEqual(loaded["Provider"], "volcengine")
            self.assertEqual(loaded["Model"], "clone")
            self.assertEqual(loaded["Voice"], "clone-id")
            self.assertEqual(loaded["StandardVoice"], "standard-id")
            self.assertEqual(loaded["CloneVoice"], "clone-id")
            self.assertEqual(loaded["Speed"], 1.3)

    def test_win64_input_union_matches_windows_input_size(self):
        if ctypes.sizeof(ctypes.c_void_p) == 8:
            self.assertEqual(ctypes.sizeof(worker.INPUT), 40)
        fields = {name for name, _ in worker.INPUT_UNION._fields_}
        self.assertEqual(fields, {"ki", "mi"})
        self.assertEqual(
            ctypes.sizeof(worker.INPUT_UNION),
            max(ctypes.sizeof(worker.KEYBDINPUT), ctypes.sizeof(worker.MOUSEINPUT)),
        )

    def test_playback_position_finishes_when_media_ended_is_missing(self):
        from datetime import timedelta
        class Player:
            def __init__(self):
                self.playback_session = SimpleNamespace(
                    playback_state=4, position=timedelta(0), natural_duration=timedelta(seconds=1.0))
                self.current_state = "playing"
                self.closed = False
            def add_media_ended(self, callback): self.ended = callback
            def add_media_failed(self, callback): self.failed = callback
            def set_uri_source(self, uri): pass
            def play(self): self.playback_session.position = timedelta(seconds=1.0)
            def pause(self): pass
            def close(self): self.closed = True
        player = Player()
        devices = SimpleNamespace(create_from_id_async=mock.AsyncMock(return_value=SimpleNamespace()))
        playback = SimpleNamespace(MediaPlayer=lambda: player, MediaPlayerState=SimpleNamespace(CLOSED="closed", PAUSED=4))
        with tempfile.TemporaryDirectory() as root:
            audio = Path(root) / "short.wav"
            with wave.open(str(audio), "wb") as output:
                output.setnchannels(1); output.setsampwidth(2); output.setframerate(16000)
                output.writeframes(b"\0\0" * 16000)
            with mock.patch.dict(sys.modules, {
                "winrt.windows.devices.enumeration": SimpleNamespace(DeviceInformation=devices),
                "winrt.windows.foundation": SimpleNamespace(Uri=lambda value: value),
                "winrt.windows.media.playback": playback,
            }), mock.patch.object(media, "validate_wave", return_value=1.0):
                media._media_player_play(str(audio), "device", lambda: None, lambda: False)
        self.assertTrue(player.closed)

    def test_synthesis_timeout_matches_worker(self):
        with tempfile.TemporaryDirectory() as root:
            for seconds in (5, 85, 90):
                saved = media.save_settings(root, {"SynthTimeoutSec": seconds})
                self.assertEqual(saved["SynthTimeoutSec"], seconds)
            for seconds in (4, 91, 180):
                with self.assertRaises(ValueError):
                    media.save_settings(root, {"SynthTimeoutSec": seconds})
            path = Path(root) / "data" / "voice-send.json"
            path.write_text('{"SynthTimeoutSec":180}', encoding="utf-8")
            self.assertEqual(media.load_settings(root)["SynthTimeoutSec"], 90)

    def test_shortcut_round_trip_and_validation(self):
        self.assertEqual(media.shortcut_label("ctrl + alt"), "Ctrl+Alt")
        self.assertEqual(media.parse_shortcut("Ctrl+Shift+F8")[1], ["Ctrl", "Shift", "F8"])
        with self.assertRaises(ValueError):
            media.parse_shortcut("Ctrl+Ctrl")
        with self.assertRaises(ValueError):
            media.parse_shortcut("Ctrl+A+B")

    def test_settings_keep_user_keys_and_profiles(self):
        with tempfile.TemporaryDirectory() as root:
            settings = {
                **media.DEFAULT_SETTINGS,
                "Enabled": True,
                "Provider": "deepseek",
                "Model": "deepseek-tts",
                "Voice": "stella",
                "Device": "fixture-device",
                "RecordingHotkey": "ctrl+alt",
            }
            with (
                mock.patch.object(media, "save_key"),
                mock.patch.object(
                    media,
                    "list_audio_devices",
                    return_value=[{"id": "fixture-device", "name": "fixture"}],
                ),
                mock.patch.object(media, "load_key", return_value="fixture-key"),
            ):
                media.save_settings(root, settings, "")
            saved = json.loads((Path(root) / "data" / "voice-send.json").read_text(encoding="utf-8"))
            self.assertTrue(saved["Enabled"])
            self.assertEqual(saved["RecordingHotkey"], "Ctrl+Alt")
            self.assertIn("deepseek", saved["Profiles"])

    def test_streaming_wave_header_is_finalized(self):
        payload = bytearray(b"RIFF" + struct.pack("<I", 0xFFFFFFFF) + b"WAVE")
        payload += b"fmt " + struct.pack("<IHHIIHH", 16, 1, 1, 16000, 32000, 2, 16)
        payload += b"data" + struct.pack("<I", 0xFFFFFFFF) + (b"\0\0" * 16000)
        fixed = media.finalize_wave(bytes(payload))
        self.assertEqual(struct.unpack("<I", fixed[4:8])[0], len(fixed) - 8)
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "voice.wav"
            path.write_bytes(fixed)
            self.assertAlmostEqual(media.validate_wave(path), 1.0, places=2)

    def test_worker_path_and_cover_verification(self):
        with tempfile.TemporaryDirectory() as root:
            directory = Path(root) / "data" / "voice-send-jobs"
            directory.mkdir(parents=True)
            job = directory / ("a" * 32 + ".json")
            job.write_text("{}", encoding="utf-8")
            self.assertTrue(worker._valid_path(root, str(job)))
            audio = Path(str(job) + ".wav")
            audio.write_bytes(b"RIFF")
            worker._verify_cover(audio, hashlib.sha256(b"RIFF").hexdigest(), 4)
            with self.assertRaises(RuntimeError):
                worker._verify_cover(audio, "0" * 64, 4)

    def test_host_round_trip_and_offline_deepseek_catalog(self):
        with tempfile.TemporaryDirectory() as root:
            value = {
                **media.DEFAULT_SETTINGS,
                "Provider": "deepseek",
                "Model": "deepseek-tts",
                "Voice": "stella",
                "RecordingHotkey": "ctrl+alt",
            }
            saved = host.run(root, {"action": "save", "settings": value})
            self.assertTrue(saved["ok"])
            self.assertEqual(saved["settings"]["Provider"], "deepseek")
            with mock.patch.object(host.voice_media, "list_audio_devices", return_value=[]):
                loaded = host.run(root, {"action": "load"})
            self.assertEqual(loaded["settings"]["RecordingHotkey"], "Ctrl+Alt")
            self.assertEqual(loaded["deviceError"], "")
            choices = host.run(
                root,
                {"action": "voices", "provider": "deepseek", "key": "fixture"},
            )
            self.assertEqual(choices["choices"][0]["Id"], "stella")

    def test_audio_device_enumeration_uses_winrt(self):
        device = SimpleNamespace(id="out", name="Output")
        enumeration = SimpleNamespace(find_all_async_aqs_filter=mock.AsyncMock(return_value=[device]))
        media_devices = SimpleNamespace(get_audio_render_selector=mock.Mock(return_value="selector"))
        with mock.patch.dict(sys.modules, {
            "winrt.windows.devices.enumeration": SimpleNamespace(DeviceInformation=enumeration),
            "winrt.windows.media.devices": SimpleNamespace(MediaDevice=media_devices),
        }):
            self.assertEqual(media.list_audio_devices(), [{"id": "out", "name": "Output"}])
        enumeration.find_all_async_aqs_filter.assert_awaited_once_with("selector")

    def test_unavailable_device_does_not_hide_settings(self):
        with tempfile.TemporaryDirectory() as root, mock.patch.object(
                host.voice_media, "list_audio_devices", side_effect=TimeoutError):
            for action in ("load", "voice-read"):
                result = host.run(root, {"action": action})
                self.assertTrue(result["ok"])
                self.assertEqual(result["devices"], [])
            folder = Path(root) / "data"
            folder.mkdir(exist_ok=True)
            (folder / "voice-send.json").write_text('{"Enabled":true}', encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "声卡超时"):
                host.run(root, dict(
                    action="voice-save", provider="deepseek", model="deepseek-tts", voice="stella",
                    device="out", probability=30, timeout=5, groups=True, privateChats=True, hotkey="Ctrl+Alt",
                ))

    def test_device_enumeration_error_is_available_to_launcher(self):
        with tempfile.TemporaryDirectory() as root, mock.patch.object(
                host.voice_media, "list_audio_devices", side_effect=OSError("fixture device enumeration failure")):
            result = host.run(root, {"action": "load"})
            self.assertEqual(result["devices"], [])
            self.assertEqual(result["deviceError"], "OSError: fixture device enumeration failure")

    def test_phone_voice_fields_and_validation(self):
        with tempfile.TemporaryDirectory() as root, mock.patch.object(
                host.voice_media, "list_audio_devices", return_value=[{"id": "out", "name": "Output"}]), mock.patch.object(
                host.voice_media, "load_key", return_value="fixture-secret"):
            body = dict(action="voice-save", provider="deepseek", model="deepseek-tts", voice="stella",
                        device="out", probability=30, timeout=5, groups=False, privateChats=True, hotkey="Ctrl+Alt")
            self.assertTrue(host.run(root, body)["ok"])
            host.run(root, dict(action="voice-toggle", enabled=True))
            result = host.run(root, {"action": "voice-read"})
            self.assertNotIn("fixture-secret", json.dumps(result))
            self.assertEqual(result["devices"][0]["label"], "Output")
            self.assertTrue(result["enabled"])
            self.assertFalse(result["groups"])
            self.assertEqual(result["timeout"], 5)
            self.assertTrue(host.run(root, dict(body, action="voice-catalog"))["voices"])
            with self.assertRaises(ValueError):
                host.run(root, dict(body, timeout=91))
            with self.assertRaises(ValueError):
                host.run(root, dict(body, groups="false"))
            self.assertFalse(host.run(root, dict(action="voice-toggle", enabled=False))["enabled"])

    def test_bridge_no_longer_launches_dotnet_launcher_for_voice(self):
        for rel in ("bridge/voice_reply.py", "bridge/cover_audio.py"):
            text = (ROOT / rel).read_text(encoding="utf-8")
            self.assertNotIn("WhaleLauncher.exe", text)
            self.assertIn("voice_worker.py", text)


if __name__ == "__main__":
    unittest.main()
