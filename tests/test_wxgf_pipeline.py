from pathlib import Path
import sys
import unittest

from PIL import Image


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "ffmpeg"))

import verify_wxgf_pipeline as pipeline  # noqa: E402


class WxgfPipelineTests(unittest.TestCase):
    def test_vendor_loader_keeps_the_three_unmodified_methods(self):
        converter = pipeline.load_vendor_converter()
        self.assertTrue(callable(converter._extract_hevc))
        self.assertTrue(callable(converter._ffmpeg_exe))
        self.assertTrue(callable(converter._wxgf_to_jpg))
        hevc = b"\x00\x00\x00\x01pretend-hevc"
        self.assertEqual(converter._extract_hevc(b"wxgf-header" + hevc), hevc)

    def test_ssim_is_one_for_identical_images_and_stringent_for_changes(self):
        left = Image.new("RGB", (16, 16), (40, 100, 180))
        for x in range(16):
            left.putpixel((x, x), (220, 80, 40))
        right = left.copy()
        self.assertAlmostEqual(pipeline.compute_ssim(left, right), 1.0, places=6)
        right.putpixel((0, 0), (0, 0, 0))
        self.assertLess(pipeline.compute_ssim(left, right), 1.0)


if __name__ == "__main__":
    unittest.main()
