#!/usr/bin/env python3
"""Exercise the unmodified vendor wxgf -> JPEG path with real HEVC fixtures."""

from __future__ import annotations

import argparse
import ast
from io import BytesIO
import os
from pathlib import Path
import shutil
import sys


ROOT = Path(__file__).resolve().parents[2]
DEFAULT_MEDIA = ROOT / "vendor" / "wechatauto" / "media.py"
DEFAULT_FIXTURES = ROOT / "tests" / "fixtures" / "ffmpeg"
FIXTURES = (
    ("hevc8_64x64.hevc", "hevc8_64x64.reference.png", 64, 64),
    ("hevc10_64x64.hevc", "hevc10_64x64.reference.png", 64, 64),
)


def expected_executable_name(platform_name: str | None = None) -> str:
    platform_name = sys.platform if platform_name is None else platform_name
    return "ffmpeg.exe" if platform_name.startswith("win") else "ffmpeg"


def require_executable_name(exe: Path, platform_name: str | None = None) -> Path:
    expanded = exe.expanduser()
    resolved = expanded.resolve()
    platform_name = sys.platform if platform_name is None else platform_name
    expected = expected_executable_name(platform_name)
    actual = expanded.name
    if platform_name.startswith("win"):
        matches = actual.lower() == expected.lower()
    else:
        matches = actual == expected
    if not matches:
        raise ValueError(f"当前平台需要 {expected}，实际是 {actual}")
    if not resolved.is_file():
        raise FileNotFoundError(f"找不到 FFmpeg 可执行文件：{resolved}")
    return resolved


def _load_pillow():
    try:
        from PIL import Image, ImageStat
    except ImportError as exc:
        raise RuntimeError("wxgf 夹具验证需要 Pillow，当前环境未安装") from exc
    return Image, ImageStat


def _restore_path(old_path: str | None) -> None:
    if old_path is None:
        os.environ.pop("PATH", None)
    else:
        os.environ["PATH"] = old_path


def _same_executable(candidate: str | os.PathLike[str], target: Path) -> bool:
    try:
        return Path(candidate).resolve() == target
    except (OSError, TypeError, ValueError):
        return False


def load_vendor_converter(media_path: Path = DEFAULT_MEDIA):
    """Load only the three unmodified vendor methods used by wxgf conversion."""
    tree = ast.parse(media_path.read_text(encoding="utf-8-sig"), str(media_path))
    for node in tree.body:
        if isinstance(node, ast.ClassDef) and node.name == "MediaDownloader":
            wanted = {"_extract_hevc", "_ffmpeg_exe", "_wxgf_to_jpg"}
            methods = [
                item
                for item in node.body
                if isinstance(item, ast.FunctionDef) and item.name in wanted
            ]
            if {item.name for item in methods} != wanted:
                raise RuntimeError("vendor MediaDownloader 缺少 wxgf 转码所需方法")
            selected = ast.ClassDef(
                name="VendorMediaConverter",
                bases=[],
                keywords=[],
                body=methods,
                decorator_list=[],
            )
            module = ast.fix_missing_locations(
                ast.Module(body=[selected], type_ignores=[])
            )
            namespace = {"os": os}
            exec(compile(module, str(media_path), "exec"), namespace)
            return namespace["VendorMediaConverter"]()
    raise RuntimeError("vendor 中找不到 MediaDownloader")


def compute_ssim(left, right) -> float:
    left = left.convert("RGB")
    right = right.convert("RGB")
    if left.size != right.size:
        raise ValueError(f"图像尺寸不同：{left.size} != {right.size}")
    channels: list[float] = []
    for channel in ("R", "G", "B"):
        a = list(left.getchannel(channel).tobytes())
        b = list(right.getchannel(channel).tobytes())
        count = len(a)
        mean_a = sum(a) / count
        mean_b = sum(b) / count
        var_a = sum((value - mean_a) ** 2 for value in a) / count
        var_b = sum((value - mean_b) ** 2 for value in b) / count
        covariance = (
            sum((av - mean_a) * (bv - mean_b) for av, bv in zip(a, b)) / count
        )
        c1 = (0.01 * 255) ** 2
        c2 = (0.03 * 255) ** 2
        numerator = (2 * mean_a * mean_b + c1) * (2 * covariance + c2)
        denominator = (
            (mean_a**2 + mean_b**2 + c1) * (var_a + var_b + c2)
        )
        channels.append(numerator / denominator)
    return sum(channels) / len(channels)


def _converter_for_exe(exe: Path, media_path: Path):
    target = require_executable_name(exe)
    launcher = exe.expanduser()
    if not launcher.is_absolute():
        launcher = Path.cwd() / launcher
    converter = load_vendor_converter(media_path)
    old_path = os.environ.get("PATH")
    prefix = str(launcher.parent)
    os.environ["PATH"] = prefix + (os.pathsep + old_path if old_path else "")
    try:
        which_result = shutil.which("ffmpeg")
        if not which_result or not _same_executable(which_result, target):
            raise RuntimeError(
                f"未修改的 vendor 链路没有选中目标 FFmpeg：{which_result}"
            )
        selected = converter._ffmpeg_exe()
        if not selected or not _same_executable(selected, target):
            raise RuntimeError(
                f"未修改的 vendor 链路没有选中目标 FFmpeg：{selected}"
            )
    except Exception:
        _restore_path(old_path)
        raise
    return converter, old_path


def _validate_jpeg_fixture(
    jpeg: bytes,
    reference_path: Path,
    Image,
    ImageStat,
    *,
    hevc_name: str,
    reference_name: str,
    width: int,
    height: int,
) -> tuple[int, float]:
    if not jpeg or not jpeg.startswith(b"\xff\xd8\xff"):
        raise RuntimeError(f"{hevc_name} 经 vendor 转码后不是有效 JPEG")
    with Image.open(BytesIO(jpeg)) as output_image:
        output_image.load()
        actual = output_image.convert("RGB")
    with Image.open(reference_path) as reference_image:
        reference = reference_image.convert("RGB")
    if actual.size != (width, height) or reference.size != (width, height):
        raise RuntimeError(
            f"{hevc_name} 尺寸不符：输出 {actual.size}，参考 {reference.size}"
        )
    if min(ImageStat.Stat(reference).stddev) < 1.0:
        raise RuntimeError(f"{reference_name} 是纯色图，无法用于相似度比较")
    similarity = compute_ssim(actual, reference)
    if similarity < 0.99:
        raise RuntimeError(
            f"{hevc_name} 像素相似度 {similarity:.6f} 低于 0.99"
        )
    return len(jpeg), similarity


def verify_fixtures(
    exe: Path,
    fixtures_dir: Path = DEFAULT_FIXTURES,
    media_path: Path = DEFAULT_MEDIA,
) -> dict[str, object]:
    converter, old_path = _converter_for_exe(exe, media_path)
    rows: list[dict[str, object]] = []
    try:
        Image, ImageStat = _load_pillow()
        for hevc_name, reference_name, width, height in FIXTURES:
            hevc = (fixtures_dir / hevc_name).read_bytes()
            if not hevc.startswith(b"\x00\x00\x00\x01"):
                raise RuntimeError(f"{hevc_name} 不是 Annex-B 起始码开头")
            wxgf = b"wxgf-header-without-start-code" + hevc
            jpeg = converter._wxgf_to_jpg(wxgf)
            jpeg_bytes, similarity = _validate_jpeg_fixture(
                jpeg,
                fixtures_dir / reference_name,
                Image,
                ImageStat,
                hevc_name=hevc_name,
                reference_name=reference_name,
                width=width,
                height=height,
            )
            rows.append(
                {
                    "fixture": hevc_name,
                    "width": width,
                    "height": height,
                    "jpegBytes": jpeg_bytes,
                    "ssim": round(similarity, 6),
                }
            )
    finally:
        _restore_path(old_path)
    return {"fixtures": rows}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exe", type=Path, required=True)
    parser.add_argument("--fixtures-dir", type=Path, default=DEFAULT_FIXTURES)
    parser.add_argument("--media-path", type=Path, default=DEFAULT_MEDIA)
    args = parser.parse_args(argv)
    try:
        result = verify_fixtures(args.exe, args.fixtures_dir, args.media_path)
    except Exception as exc:
        print(f"[wxgf-pipeline] 失败：{exc}", file=sys.stderr)
        return 1
    for row in result["fixtures"]:
        print(
            f"[wxgf-pipeline] {row['fixture']} {row['width']}x{row['height']} "
            f"ssim={row['ssim']:.6f} jpeg={row['jpegBytes']} bytes"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
