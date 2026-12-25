import hashlib
import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'bridge'))
spec = importlib.util.spec_from_file_location('cover_audio', ROOT / 'bridge' / 'cover_audio.py')
cover = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cover)
spec_reminder = importlib.util.spec_from_file_location(
    'reminder_watch', ROOT / 'bridge' / 'reminder_watch.py')
reminder = importlib.util.module_from_spec(spec_reminder)
spec_reminder.loader.exec_module(reminder)


def make_directory_junction(target, link):
    """Create a reparse-point directory alias when symlink privileges are absent."""
    result = subprocess.run(['cmd', '/c', 'mklink', '/J', str(link), str(target)],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if result.returncode != 0 or not link.exists():
        raise OSError('无法创建目录 junction 用于等价拒绝验证')


def wav(seconds=1, sample=0x20):
    rate = 8000
    data = bytes([sample]) * (rate * seconds)
    return (
        b'RIFF' + (36 + len(data)).to_bytes(4, 'little') + b'WAVE'
        + b'fmt ' + (16).to_bytes(4, 'little') + (1).to_bytes(2, 'little')
        + (1).to_bytes(2, 'little') + rate.to_bytes(4, 'little')
        + rate.to_bytes(4, 'little') + (1).to_bytes(2, 'little')
        + (8).to_bytes(2, 'little') + b'data' + len(data).to_bytes(4, 'little') + data
    )


class CoverAudioTests(unittest.TestCase):
    def test_cover_worker_receives_install_root_and_task_path(self):
        with tempfile.TemporaryDirectory() as root:
            source = Path(root) / "source.wav"
            source.write_bytes(wav())
            digest = hashlib.sha256(source.read_bytes()).hexdigest()
            calls = []
            class Process:
                def __init__(self, args, **kwargs):
                    self.args = args
                    calls.append(args)
                    self.path = args[-1]
                    Path(self.path + ".wav").write_bytes(source.read_bytes())
                    Path(self.path + ".ready").write_text("ready")
                def poll(self):
                    if Path(self.path + ".go").exists():
                        Path(self.path + ".result").write_text('{"Status":"sent_unconfirmed"}')
                        return 0
                    return None
                def wait(self, timeout=None): return 0
            trusted = cover.configured_root({'cover': {'dataRoot': root}})
            with patch.object(cover.subprocess, "Popen", Process) as start:
                self.assertTrue(cover.deliver(root, "a" * 32, trusted, "source.wav", digest,
                                              source.stat().st_size, 1,
                                              lambda: "fixture-chat", lambda *args: None))
            args = calls[0]
            self.assertEqual(args[-2], root)
            self.assertEqual(Path(args[-1]).parent, Path(root).resolve() / "data" / "voice-send-jobs")
            self.assertTrue(args[-1].endswith(".json"))
    def test_configured_root_only_reads_host_config_cover_data_root(self):
        with tempfile.TemporaryDirectory() as root:
            trusted = cover.configured_root({'cover': {'dataRoot': root}})
            self.assertEqual(trusted.path, os.path.realpath(root))
            self.assertEqual(cover._trusted_root(trusted), os.path.realpath(root))
            for config in ({}, {'cover': {}}, {'cover': {'dataRoot': 'relative'}}):
                with self.subTest(config=config):
                    with self.assertRaises(ValueError):
                        cover.configured_root(config)
            with self.assertRaisesRegex(ValueError, 'cover_root_untrusted'):
                cover._trusted_root(root)

    def test_copy_verified_hashes_and_writes_private_original_bytes(self):
        with tempfile.TemporaryDirectory() as root:
            source = Path(root) / 'source.wav'
            target = Path(root) / 'job.wav'
            data = wav()
            source.write_bytes(data)
            digest = hashlib.sha256(data).hexdigest()
            self.assertEqual(cover.copy_verified(source, target, digest, len(data)), len(data))
            self.assertEqual(target.read_bytes(), data)

    def test_hash_mismatch_and_non_wav_leave_no_playable_target(self):
        with tempfile.TemporaryDirectory() as root:
            source = Path(root) / 'source.wav'
            target = Path(root) / 'job.wav'
            source.write_bytes(wav())
            with self.assertRaisesRegex(ValueError, 'cover_hash_mismatch'):
                cover.copy_verified(source, target, '0' * 64, source.stat().st_size)
            self.assertFalse(target.exists())
            source.write_bytes(b'not wave' + b'x' * 40)
            with self.assertRaisesRegex(ValueError, 'cover_artifact_invalid'):
                cover.copy_verified(source, target, hashlib.sha256(source.read_bytes()).hexdigest(),
                                    source.stat().st_size)

    def test_artifact_path_rejects_parent_symlink_absolute_and_alternate_separator_escape(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            (root / 'work' / 'order').mkdir(parents=True)
            wav_file = root / 'work' / 'order' / 'cover.wav'
            wav_file.write_bytes(wav())
            self.assertEqual(cover._artifact_path(str(root), 'work/order/cover.wav'), str(wav_file.resolve()))
            for value in ('../source.wav', str(wav_file), 'work//order/cover.wav', 'work/./order/cover.wav'):
                with self.subTest(value=value):
                    with self.assertRaises(ValueError):
                        cover._artifact_path(str(root), value)
            link = root / 'work' / 'link'
            target = root / 'work' / 'order'
            try:
                os.symlink(target, link, target_is_directory=True)
            except OSError as exc:
                # 无 SeCreateSymbolicLink 特权时（WinError 1314），junction 同属 reparse point，
                # 被测函数对二者的拒绝路径一致，用它验证同等拒绝。
                if getattr(exc, 'winerror', None) != 1314:
                    raise
                make_directory_junction(target, link)
            with self.assertRaisesRegex(ValueError, 'cover_artifact_unsafe'):
                cover._artifact_path(str(root), 'work/link/cover.wav')

    def test_copy_checks_cancellation_while_streaming(self):
        with tempfile.TemporaryDirectory() as root:
            source = Path(root) / 'source.wav'
            target = Path(root) / 'job.wav'
            data = wav(2)
            source.write_bytes(data)
            checks = Mock(side_effect=[False, True])
            with self.assertRaisesRegex(RuntimeError, 'cover_delivery_cancelled'):
                cover.copy_verified(source, target, hashlib.sha256(data).hexdigest(), len(data),
                                    cancelled=checks)

    def test_copy_rejects_source_swapped_after_initial_validation(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            source = root / 'source.wav'
            replacement = root / 'replacement.wav'
            target = root / 'job.wav'
            data = wav()
            source.write_bytes(data)
            replacement.write_bytes(wav(sample=0x41))
            digest = hashlib.sha256(data).hexdigest()
            original_open = cover._open_no_follow

            def swap_then_open(path_value, flags):
                os.replace(replacement, source)
                return original_open(path_value, flags)

            cover._open_no_follow = swap_then_open
            try:
                with self.assertRaisesRegex(ValueError, 'cover_artifact_changed'):
                    cover.copy_verified(source, target, digest, len(data))
            finally:
                cover._open_no_follow = original_open
            self.assertFalse(target.exists())

    def test_private_audio_is_rehashed_before_playback(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            jobs = root / 'data' / 'voice-send-jobs'
            jobs.mkdir(parents=True)
            audio = jobs / ('a' * 32 + '.wav')
            data = wav()
            audio.write_bytes(data)
            digest = hashlib.sha256(data).hexdigest()
            self.assertEqual(
                cover.verify_private_audio(audio, jobs, digest, len(data)), len(data))
            audio.write_bytes(data[:-1] + b'!')
            with self.assertRaisesRegex(ValueError, 'cover_hash_mismatch'):
                cover.verify_private_audio(audio, jobs, digest, len(data))

    def test_private_audio_accepts_canonical_directory_alias(self):
        with tempfile.TemporaryDirectory() as root:
            jobs = Path(root) / 'voice-send-jobs'
            jobs.mkdir()
            audio = jobs / ('a' * 32 + '.wav')
            data = wav()
            audio.write_bytes(data)
            alias = str(Path(root) / 'VOICE~1' / audio.name)
            canonical = str(audio.resolve())
            realpath = os.path.realpath

            # Windows TEMP may use an 8.3 directory alias while validation returns its long name.
            def resolve_alias(value, *args, **kwargs):
                return canonical if str(value) == alias else realpath(value, *args, **kwargs)

            with patch.object(cover.os.path, 'realpath', side_effect=resolve_alias):
                self.assertEqual(cover.verify_private_audio(
                    alias, jobs, hashlib.sha256(data).hexdigest(), len(data)), len(data))

    def test_reminder_queue_root_is_never_forwarded(self):
        args = reminder._cover_delivery_args({
            'coverId': 'order-a',
            'coverArtifact': 'work/order-a/cover.wav',
            'coverSha256': 'a' * 64,
            'coverSize': 1000,
            'coverRoot': 'C:\\attacker-root',
        })
        self.assertEqual(args, (
            'order-a', 'work/order-a/cover.wav', 'a' * 64, 1000))


if __name__ == '__main__':
    unittest.main()
