from io import StringIO
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "ffmpeg"))

from test_verify_windows_exe import _synthetic_pe as synthetic_pe
import verify_runtime as runtime  # noqa: E402
import verify_windows_exe as pe  # noqa: E402
import verify_wxgf_pipeline as wxgf  # noqa: E402


VERSION_OUTPUT = (
    "ffmpeg version 9.1 Copyright (c) 2000-2026 the FFmpeg developers\n"
    "built with gcc 9.2.0 (MinGW-W64 x86_64-posix-dwarf, built by Brecht Sanders)\n"
    "configuration: --target-os=mingw32 --arch=x86_64 "
    "--cross-prefix=x86_64-w64-mingw32- --enable-static --disable-shared "
    "--disable-gpl --disable-version3 --disable-nonfree --disable-autodetect "
    "--disable-x86asm --disable-everything --disable-network --disable-avdevice "
    "--disable-doc --disable-debug --disable-ffplay --disable-ffprobe "
    "--enable-ffmpeg --enable-protocol=file --enable-demuxer=hevc "
    "--enable-parser=hevc --enable-decoder=hevc --enable-encoder=mjpeg "
    "--enable-muxer=image2 --enable-swscale --enable-filter='scale,format' "
    "--extra-ldflags=-static\n"
    "libavutil      61. 19.100 / 61. 19.100\n"
    "libavcodec     63. 24.100 / 63. 24.100\n"
    "libavformat    63. 16.100 / 63. 16.100\n"
    "libavfilter    12.  8.100 / 12.  8.100\n"
    "libswscale     10.  5.100 / 10.  5.100\n"
    "libswresample   7.  6.100 /  7.  6.100\n"
)

DEMUXERS_OUTPUT = "Formats:\n ---\n D   hevc    raw HEVC video\n"
DECODERS_OUTPUT = "Decoders:\n ------\n VFS..D hevc   HEVC\n"
ENCODERS_OUTPUT = "Encoders:\n ------\n VFS..D mjpeg  MJPEG\n"
MUXERS_OUTPUT = "Formats:\n ---\n  E  image2  image2 sequence\n"
FILTERS_OUTPUT = "Filters:\n ------\n .. crop V->V\n .. format V->V\n .. scale V->V\n"

PROTOCOLS_OUTPUT = (
    "Supported file protocols:\n"
    "Input:\n"
    "  file\n"
    "Output:\n"
    "  file\n"
)


def real_outputs() -> dict[str, str]:
    return {
        "demuxers": DEMUXERS_OUTPUT,
        "decoders": DECODERS_OUTPUT,
        "encoders": ENCODERS_OUTPUT,
        "muxers": MUXERS_OUTPUT,
        "filters": FILTERS_OUTPUT,
        "protocols": PROTOCOLS_OUTPUT,
    }


class FfmpegProfileTests(unittest.TestCase):
    def test_real_9_1_outputs_pass_required_profile(self):
        runtime.validate_version(VERSION_OUTPUT, "9.1")
        runtime.validate_configuration(runtime.parse_configuration(VERSION_OUTPUT))
        profile = runtime.validate_runtime_profile(real_outputs())

        self.assertEqual(profile["demuxers"], frozenset({"hevc"}))
        self.assertEqual(profile["decoders"], frozenset({"hevc"}))
        self.assertEqual(profile["encoders"], frozenset({"mjpeg"}))
        self.assertEqual(profile["muxers"], frozenset({"image2"}))
        self.assertIn("scale", profile["filters"])
        self.assertIn("format", profile["filters"])
        self.assertIn("crop", profile["filters"])
        self.assertEqual(profile["protocols"]["Input"], {"file"})
        self.assertEqual(profile["protocols"]["Output"], {"file"})

    def test_version_must_match_exact_9_1_token(self):
        accepted = (
            "ffmpeg version 9.1",
            "ffmpeg version 9.1 Copyright (c) 2000-2026 the FFmpeg developers",
        )
        for output in accepted:
            with self.subTest(output=output):
                runtime.validate_version(output, "9.1")

        rejected = (
            "",
            "ffmpeg version 9.1.1 Copyright",
            "ffmpeg version 9.10 Copyright",
            "ffmpeg version 9.1-dev Copyright",
            "ffmpeg version 9.0 Copyright",
            "FFmpeg version 9.1 Copyright",
        )
        for output in rejected:
            with self.subTest(output=output):
                with self.assertRaisesRegex(RuntimeError, "版本不符"):
                    runtime.validate_version(output, "9.1")

    def test_configuration_requires_minimal_network_and_exact_components(self):
        tokens = runtime.parse_configuration(VERSION_OUTPUT)
        runtime.validate_configuration(tokens)

        split_filters = [
            token for token in tokens if not token.startswith("--enable-filter=")
        ] + ["--enable-filter=scale", "--enable-filter=format"]
        runtime.validate_configuration(split_filters)

        cases = (
            (("--disable-autodetect",), (), "--disable-autodetect"),
            ((), ("--enable-libx265",), "libx265"),
            (("--disable-network",), (), "--disable-network"),
            ((), ("--enable-network",), "--enable-network"),
            (("--enable-parser=hevc",), (), "--enable-parser"),
            ((), ("--enable-parser=hevc,h264",), "h264"),
            (("--disable-everything",), (), "--disable-everything"),
            ((), ("--enable-gpl",), "--enable-gpl"),
            ((), ("--enable-encoder=mjpeg,png",), "png"),
            ((), ("--enable-muxer=image2,mp4",), "mp4"),
            ((), ("--enable-protocol=file,http",), "http"),
        )
        for removed, extra, message in cases:
            with self.subTest(message=message):
                mutated = [token for token in tokens if token not in removed]
                mutated.extend(extra)
                with self.assertRaisesRegex(RuntimeError, message):
                    runtime.validate_configuration(mutated)

    def test_rejects_extra_codecs_muxers_and_demuxers(self):
        runtime.validate_runtime_profile(real_outputs())
        cases = (
            ("demuxers", " D   image2          image2 sequence\n", "image2"),
            ("decoders", " V..... h264         H.264 / AVC\n", "h264"),
            ("encoders", " V..... png          PNG image\n", "png"),
            ("muxers", "  E  mp4             MP4 format\n", "mp4"),
        )
        for key, extra_line, expected in cases:
            with self.subTest(key=key):
                outputs = real_outputs()
                outputs[key] += extra_line
                with self.assertRaisesRegex(RuntimeError, expected):
                    runtime.validate_runtime_profile(outputs)

    def test_filters_require_scale_and_format_while_allowing_9_1_extras(self):
        without_scale = "\n".join(
            line for line in FILTERS_OUTPUT.splitlines() if " scale " not in line
        )
        outputs = real_outputs()
        outputs["filters"] = without_scale
        with self.assertRaisesRegex(RuntimeError, "scale"):
            runtime.validate_runtime_profile(outputs)

        outputs = real_outputs()
        outputs["filters"] += (
            " .. hue               V->V       Modify colors in video\n"
        )
        runtime.validate_runtime_profile(outputs)

    def test_protocols_must_be_file_only_for_input_and_output(self):
        input_http = PROTOCOLS_OUTPUT.replace(
            "Input:\n  file\n", "Input:\n  file\n  http\n"
        )
        outputs = real_outputs()
        outputs["protocols"] = input_http
        with self.assertRaisesRegex(RuntimeError, "http"):
            runtime.validate_runtime_profile(outputs)

        output_tcp = PROTOCOLS_OUTPUT.replace("Output:\n  file", "Output:\n  tcp")
        outputs = real_outputs()
        outputs["protocols"] = output_tcp
        with self.assertRaisesRegex(RuntimeError, "tcp"):
            runtime.validate_runtime_profile(outputs)

        missing_output = PROTOCOLS_OUTPUT.replace("Output:\n  file\n", "")
        outputs = real_outputs()
        outputs["protocols"] = missing_output
        with self.assertRaisesRegex(RuntimeError, "Output"):
            runtime.validate_runtime_profile(outputs)

    def test_cli_check_runs_expected_9_1_queries(self):
        calls: list[tuple[str, ...]] = []
        outputs = real_outputs()
        mapping = {
            ("-version",): VERSION_OUTPUT,
            ("-hide_banner", "-demuxers"): outputs["demuxers"],
            ("-hide_banner", "-decoders"): outputs["decoders"],
            ("-hide_banner", "-encoders"): outputs["encoders"],
            ("-hide_banner", "-muxers"): outputs["muxers"],
            ("-hide_banner", "-filters"): outputs["filters"],
            ("-hide_banner", "-protocols"): outputs["protocols"],
        }

        def runner(_exe, *args):
            calls.append(args)
            return mapping[args]

        profile = runtime._check_cli(Path("ffmpeg"), "9.1", runner=runner)
        self.assertEqual(
            calls,
            [
                ("-version",),
                ("-hide_banner", "-demuxers"),
                ("-hide_banner", "-decoders"),
                ("-hide_banner", "-encoders"),
                ("-hide_banner", "-muxers"),
                ("-hide_banner", "-filters"),
                ("-hide_banner", "-protocols"),
            ],
        )
        self.assertIn("hevc", profile["demuxers"])

        def bad_runner(_exe, *args):
            if args[-1] == "-protocols":
                return PROTOCOLS_OUTPUT.replace("  file\nOutput", "  file\n  https\nOutput")
            return mapping[args]

        with self.assertRaisesRegex(RuntimeError, "https"):
            runtime._check_cli(Path("ffmpeg"), "9.1", runner=bad_runner)

    def test_platform_executable_selection_and_pe_checks(self):
        self.assertEqual(wxgf.expected_executable_name("win32"), "ffmpeg.exe")
        self.assertEqual(wxgf.expected_executable_name("linux"), "ffmpeg")
        self.assertEqual(wxgf.expected_executable_name("darwin"), "ffmpeg")

        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            native = root / "ffmpeg"
            native.write_bytes(b"native-ffmpeg")
            windows_exe = root / "ffmpeg.exe"
            windows_exe.write_bytes(synthetic_pe())

            self.assertEqual(
                wxgf.require_executable_name(windows_exe, "win32"),
                windows_exe.resolve(),
            )
            self.assertEqual(
                wxgf.require_executable_name(native, "linux"),
                native.resolve(),
            )
            self.assertEqual(
                wxgf.require_executable_name(native, "darwin"),
                native.resolve(),
            )
            with self.assertRaisesRegex(ValueError, "ffmpeg.exe"):
                wxgf.require_executable_name(native, "win32")
            with self.assertRaisesRegex(ValueError, r"需要 ffmpeg"):
                wxgf.require_executable_name(windows_exe, "linux")

            linux_info = runtime._inspect_executable(native, "linux")
            self.assertEqual(linux_info["size"], len(b"native-ffmpeg"))
            self.assertEqual(linux_info["platform"], "linux")
            self.assertNotIn("imports", linux_info)
            darwin_info = runtime._inspect_executable(native, "darwin")
            self.assertEqual(darwin_info["platform"], "darwin")

            with self.assertRaises(pe.PEError):
                runtime._inspect_executable(native, "win32")

            pe_info = runtime._inspect_executable(windows_exe, "win32")
            self.assertEqual(pe_info["machine"], "x64")

            x86 = root / "x86.exe"
            x86.write_bytes(synthetic_pe(machine=0x14C))
            with self.assertRaisesRegex(RuntimeError, "x64"):
                runtime._inspect_executable(x86, "win32")

            bad_dll = root / "bad-dll.exe"
            bad_dll.write_bytes(synthetic_pe(dll="libwinpthread-1.dll"))
            with self.assertRaisesRegex(RuntimeError, "libwinpthread-1.dll"):
                runtime._inspect_executable(bad_dll, "win32")

    def test_20_mib_limit_is_enforced_by_runtime_and_standalone_pe_check(self):
        pe.validate_size(pe.MAX_EXE_BYTES)
        with self.assertRaisesRegex(pe.PEError, "20 MiB"):
            pe.validate_size(pe.MAX_EXE_BYTES + 1)

        with tempfile.TemporaryDirectory() as temp:
            oversized = Path(temp) / "oversized.exe"
            with oversized.open("wb") as handle:
                handle.write(synthetic_pe())
                handle.truncate(pe.MAX_EXE_BYTES + 1)

            with self.assertRaisesRegex(pe.PEError, "20 MiB"):
                pe.parse_pe(oversized)
            with self.assertRaisesRegex(RuntimeError, "20 MiB"):
                runtime._inspect_executable(oversized, "linux")

            stderr = StringIO()
            with patch("sys.stderr", stderr):
                code = pe.main(
                    [
                        "--exe",
                        str(oversized),
                        "--machine",
                        "x64",
                        "--system-dlls-only",
                    ]
                )
            self.assertEqual(code, 1)
            self.assertIn("20 MiB", stderr.getvalue())

    def test_modules_import_without_pillow(self):
        blocker = (
            "import importlib.abc, sys\n"
            "class BlockPillow(importlib.abc.MetaPathFinder):\n"
            "    def find_spec(self, fullname, path=None, target=None):\n"
            "        if fullname == 'PIL' or fullname.startswith('PIL.'):\n"
            "            raise ModuleNotFoundError('No module named PIL')\n"
            "        return None\n"
            "sys.meta_path.insert(0, BlockPillow())\n"
            "sys.path.insert(0, sys.argv[1])\n"
            "import verify_windows_exe\n"
            "import verify_wxgf_pipeline\n"
            "import verify_runtime\n"
            "print(verify_wxgf_pipeline.expected_executable_name('linux'))\n"
        )
        proc = subprocess.run(
            [sys.executable, "-c", blocker, str(ROOT / "scripts" / "ffmpeg")],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.strip(), "ffmpeg")

        with patch.dict(sys.modules, {"PIL": None}):
            with self.assertRaisesRegex(RuntimeError, "Pillow"):
                wxgf._load_pillow()


class VendorWxgfTests(unittest.TestCase):
    def test_converter_selects_target_program_and_restores_path(self):
        with tempfile.TemporaryDirectory() as temp:
            exe = Path(temp) / wxgf.expected_executable_name()
            exe.write_bytes(b"stub")
            if os.name != "nt":
                exe.chmod(0o755)
            old_path = os.environ.get("PATH")
            converter, previous_path = wxgf._converter_for_exe(
                exe, wxgf.DEFAULT_MEDIA
            )
            try:
                self.assertEqual(
                    Path(converter._ffmpeg_exe()).resolve(),
                    exe.resolve(),
                )
                self.assertEqual(
                    os.environ.get("PATH", "").split(os.pathsep)[0],
                    str(exe.parent),
                )
            finally:
                wxgf._restore_path(previous_path)
            self.assertEqual(os.environ.get("PATH"), old_path)

        if os.name != "nt":
            with tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                real = root / "ffmpeg-9.1"
                real.write_bytes(b"stub")
                real.chmod(0o755)
                bin_dir = root / "bin"
                bin_dir.mkdir()
                link = bin_dir / "ffmpeg"
                try:
                    link.symlink_to(real)
                except OSError:
                    return
                old_path = os.environ.get("PATH")
                converter, previous_path = wxgf._converter_for_exe(
                    link, wxgf.DEFAULT_MEDIA
                )
                try:
                    self.assertEqual(
                        Path(converter._ffmpeg_exe()).resolve(),
                        real.resolve(),
                    )
                finally:
                    wxgf._restore_path(previous_path)
                self.assertEqual(os.environ.get("PATH"), old_path)

    def test_converter_rejects_wrong_vendor_target_and_restores_path(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            exe = root / wxgf.expected_executable_name()
            exe.write_bytes(b"stub")
            if os.name != "nt":
                exe.chmod(0o755)
            other = root / "other-ffmpeg"
            other.write_bytes(b"other")

            class WrongConverter:
                def _ffmpeg_exe(self):
                    return str(other)

            old_path = os.environ.get("PATH")
            with patch.object(
                wxgf, "load_vendor_converter", return_value=WrongConverter()
            ):
                with self.assertRaisesRegex(RuntimeError, "没有选中目标 FFmpeg"):
                    wxgf._converter_for_exe(exe, wxgf.DEFAULT_MEDIA)
            self.assertEqual(os.environ.get("PATH"), old_path)

    def test_verify_fixtures_restores_path_when_pillow_missing(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            exe = root / wxgf.expected_executable_name()
            exe.write_bytes(b"stub")
            if os.name != "nt":
                exe.chmod(0o755)
            old_path = os.environ.get("PATH")
            with patch.object(
                wxgf,
                "_load_pillow",
                side_effect=RuntimeError("wxgf 夹具验证需要 Pillow"),
            ):
                with self.assertRaisesRegex(RuntimeError, "Pillow"):
                    wxgf.verify_fixtures(exe, root, wxgf.DEFAULT_MEDIA)
            self.assertEqual(os.environ.get("PATH"), old_path)

if __name__ == "__main__":
    unittest.main()
