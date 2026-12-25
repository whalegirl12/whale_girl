import unittest
from unittest import mock

from bridge_linux import capabilities


class BridgeLinuxCapabilitiesTests(unittest.TestCase):
    def test_bundled_ffmpeg_does_not_replace_system_ffprobe(self):
        with mock.patch.object(capabilities, "find_ffmpeg", return_value="/app/runtime/ffmpeg/bin/ffmpeg"), \
                mock.patch.object(capabilities.shutil, "which", return_value=None):
            deps = capabilities.dependency_report()
        self.assertTrue(deps["ffmpeg"])
        self.assertFalse(deps["ffprobe"])

    def test_capability_report_exposes_ffmpeg_and_ffprobe(self):
        paths = {"ffmpeg": "/usr/bin/ffmpeg", "ffprobe": "/usr/bin/ffprobe"}
        with mock.patch.object(
            capabilities.shutil, "which", side_effect=paths.get
        ):
            report = capabilities.capability_report()
        self.assertTrue(report["dependencies"]["ffmpeg"])
        self.assertTrue(report["dependencies"]["ffprobe"])

    def test_dependency_report_marks_missing_ffprobe(self):
        with mock.patch.object(
            capabilities.shutil,
            "which",
            side_effect=lambda name: "/usr/bin/ffmpeg" if name == "ffmpeg" else None,
        ):
            report = capabilities.dependency_report()
        self.assertTrue(report["ffmpeg"])
        self.assertFalse(report["ffprobe"])


if __name__ == "__main__":
    unittest.main()
