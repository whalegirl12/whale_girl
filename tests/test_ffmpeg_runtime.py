import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
from ffmpeg_runtime import configure_ffmpeg, find_ffmpeg


class FfmpegRuntimeTests(unittest.TestCase):
    def test_windows_prefers_bundled_exe_over_path_and_explicit_override(self):
        with tempfile.TemporaryDirectory() as root:
            exe = Path(root) / 'runtime/ffmpeg/bin/ffmpeg.exe'
            exe.parent.mkdir(parents=True)
            exe.touch()
            exe.with_name('ffmpeg').touch()
            override = Path(root) / 'other' / 'ffmpeg.exe'
            override.parent.mkdir()
            override.touch()
            with patch('ffmpeg_runtime.sys.platform', 'win32'), \
                    patch.dict(os.environ, {'PATH': str(override.parent),
                                            'IMAGEIO_FFMPEG_EXE': str(override)}), \
                    patch('ffmpeg_runtime.shutil.which', return_value=str(override)):
                self.assertEqual(configure_ffmpeg(root), str(exe))
                self.assertEqual(os.environ['IMAGEIO_FFMPEG_EXE'], str(exe))
                self.assertEqual(os.environ['PATH'].split(os.pathsep)[0], str(exe.parent))

    def test_windows_falls_back_to_system_path(self):
        with tempfile.TemporaryDirectory() as root:
            on_path = Path(root) / 'system' / 'ffmpeg.exe'
            on_path.parent.mkdir()
            on_path.touch()
            with patch('ffmpeg_runtime.sys.platform', 'win32'), \
                    patch('ffmpeg_runtime.shutil.which', return_value=str(on_path)), \
                    patch.dict(os.environ, {'IMAGEIO_FFMPEG_EXE': ''}):
                self.assertEqual(find_ffmpeg(root), str(on_path))

    def test_windows_keeps_legacy_explicit_configuration(self):
        with tempfile.TemporaryDirectory() as root:
            explicit = Path(root) / 'legacy' / 'ffmpeg.exe'
            explicit.parent.mkdir()
            explicit.touch()
            with patch('ffmpeg_runtime.sys.platform', 'win32'), \
                    patch('ffmpeg_runtime.shutil.which', return_value=None), \
                    patch.dict(os.environ, {'IMAGEIO_FFMPEG_EXE': str(explicit)}):
                self.assertEqual(find_ffmpeg(root), os.path.abspath(str(explicit)))

    def test_windows_keeps_legacy_directory_search(self):
        with tempfile.TemporaryDirectory() as root:
            exe = Path(root) / 'tools/ffmpeg/bin/ffmpeg.exe'
            exe.parent.mkdir(parents=True)
            exe.touch()
            with patch('ffmpeg_runtime.sys.platform', 'win32'), \
                    patch('ffmpeg_runtime.shutil.which', return_value=None), \
                    patch.dict(os.environ, {'IMAGEIO_FFMPEG_EXE': ''}):
                self.assertEqual(find_ffmpeg(root), str(exe))

    def test_unix_prefers_executable_suffixless_bundled_binary(self):
        for platform in ('linux', 'darwin'):
            with self.subTest(platform=platform), tempfile.TemporaryDirectory() as root:
                exe = Path(root) / 'runtime/ffmpeg/bin/ffmpeg'
                exe.parent.mkdir(parents=True)
                exe.touch()
                exe.with_name('ffmpeg.exe').touch()
                with patch('ffmpeg_runtime.sys.platform', platform), \
                        patch('ffmpeg_runtime.shutil.which', return_value=None), \
                        patch('ffmpeg_runtime.os.access', return_value=True) as access, \
                        patch.dict(os.environ, {'IMAGEIO_FFMPEG_EXE': ''}):
                    self.assertEqual(find_ffmpeg(root), str(exe))
                    access.assert_any_call(str(exe), os.X_OK)

    def test_unix_configure_exposes_bundled_binary_to_path_and_legacy_env(self):
        for platform in ('linux', 'darwin'):
            with self.subTest(platform=platform), tempfile.TemporaryDirectory() as root:
                exe = Path(root) / 'runtime/ffmpeg/bin/ffmpeg'
                exe.parent.mkdir(parents=True)
                exe.touch()
                with patch('ffmpeg_runtime.sys.platform', platform), \
                        patch('ffmpeg_runtime.shutil.which', return_value=None), \
                        patch('ffmpeg_runtime.os.access', return_value=True), \
                        patch.dict(os.environ, {'PATH': '', 'IMAGEIO_FFMPEG_EXE': ''}):
                    expected = os.path.abspath(str(exe))
                    self.assertEqual(configure_ffmpeg(root), expected)
                    self.assertEqual(os.environ['IMAGEIO_FFMPEG_EXE'], expected)
                    self.assertEqual(os.environ['PATH'].split(os.pathsep)[0], str(exe.parent))

    def test_unix_requires_executable_bundle_before_path_fallback(self):
        for platform in ('linux', 'darwin'):
            with self.subTest(platform=platform), tempfile.TemporaryDirectory() as root:
                bundled = Path(root) / 'runtime/ffmpeg/bin/ffmpeg'
                bundled.parent.mkdir(parents=True)
                bundled.touch()
                on_path = Path(root) / 'system/bin/ffmpeg'
                on_path.parent.mkdir(parents=True)
                on_path.touch()
                with patch('ffmpeg_runtime.sys.platform', platform), \
                        patch('ffmpeg_runtime.shutil.which', return_value=str(on_path)), \
                        patch('ffmpeg_runtime.os.access', return_value=False), \
                        patch.dict(os.environ, {'IMAGEIO_FFMPEG_EXE': ''}):
                    self.assertEqual(find_ffmpeg(root), str(on_path))
                with patch('ffmpeg_runtime.sys.platform', platform), \
                        patch('ffmpeg_runtime.shutil.which', return_value=None), \
                        patch('ffmpeg_runtime.os.access', return_value=False), \
                        patch.dict(os.environ, {'IMAGEIO_FFMPEG_EXE': ''}):
                    self.assertIsNone(find_ffmpeg(root))

    def test_unix_ignores_exe_windows_search_and_legacy_explicit_config(self):
        for platform in ('linux', 'darwin'):
            with self.subTest(platform=platform), tempfile.TemporaryDirectory() as root:
                bundled_exe = Path(root) / 'runtime/ffmpeg/bin/ffmpeg.exe'
                bundled_exe.parent.mkdir(parents=True)
                bundled_exe.touch()
                tools_dir = Path(root) / 'tools/ffmpeg/bin'
                tools_dir.mkdir(parents=True)
                (tools_dir / 'ffmpeg.exe').touch()
                (tools_dir / 'ffmpeg').touch()
                with patch('ffmpeg_runtime.sys.platform', platform), \
                        patch('ffmpeg_runtime.shutil.which', return_value=None), \
                        patch('ffmpeg_runtime.os.access', return_value=True), \
                        patch.dict(os.environ, {'IMAGEIO_FFMPEG_EXE': str(bundled_exe)}):
                    self.assertIsNone(find_ffmpeg(root))

    def test_imageio_wheel_is_not_a_search_fallback(self):
        with tempfile.TemporaryDirectory() as root:
            legacy = (Path(root) / 'runtime/python/Lib/site-packages/imageio_ffmpeg/binaries'
                      / 'ffmpeg-win-x86_64-v9.0.2.exe')
            legacy.parent.mkdir(parents=True)
            legacy.touch()
            with patch('ffmpeg_runtime.sys.platform', 'win32'), \
                    patch('ffmpeg_runtime.shutil.which', return_value=None), \
                    patch.object(Path, 'is_file', return_value=False), \
                    patch.dict(os.environ, {'IMAGEIO_FFMPEG_EXE': ''}):
                self.assertIsNone(find_ffmpeg(root))

    def test_runtime_source_has_no_imageio_package_lookup(self):
        source = Path(__file__).resolve().parents[1].joinpath('bridge/ffmpeg_runtime.py').read_text(encoding='utf-8')
        self.assertNotIn('from imageio_ffmpeg', source)
        self.assertNotIn('imageio_ffmpeg/binaries', source)
        self.assertNotIn('ffmpeg-win-x86_64-', source)


if __name__ == '__main__':
    unittest.main()
