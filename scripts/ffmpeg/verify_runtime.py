#!/usr/bin/env python3
"""Verify a minimal FFmpeg 9.1 runtime and its real wxgf conversion path."""

from __future__ import annotations

import argparse
from collections import defaultdict
import hashlib
import platform
from pathlib import Path
import shlex
import subprocess
import sys
from typing import Callable, Mapping, Sequence

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import verify_windows_exe as pe
import verify_wxgf_pipeline as wxgf


DEFAULT_EXE_NAME = wxgf.expected_executable_name()

REQUIRED_CONFIG_SWITCHES = frozenset(
    {
        "--enable-static",
        "--disable-shared",
        "--disable-autodetect",
        "--disable-gpl",
        "--disable-version3",
        "--disable-nonfree",
        "--disable-ffprobe",
        "--disable-ffplay",
        "--disable-avdevice",
        "--enable-ffmpeg",
        "--enable-swscale",
        "--disable-everything",
        "--disable-network",
    }
)
FORBIDDEN_CONFIG_SWITCHES = frozenset(
    {
        "--enable-gpl",
        "--enable-version3",
        "--enable-nonfree",
        "--enable-network",
        "--enable-everything",
        "--enable-autodetect",
    }
)
REQUIRED_CONFIG_GROUPS = {
    "--enable-protocol": frozenset({"file"}),
    "--enable-demuxer": frozenset({"hevc"}),
    "--enable-parser": frozenset({"hevc"}),
    "--enable-decoder": frozenset({"hevc"}),
    "--enable-encoder": frozenset({"mjpeg"}),
    "--enable-muxer": frozenset({"image2"}),
    "--enable-filter": frozenset({"scale", "format"}),
}
REQUIRED_COMPONENTS = (
    ("demuxers", "解复用器", frozenset({"hevc"})),
    ("decoders", "解码器", frozenset({"hevc"})),
    ("encoders", "编码器", frozenset({"mjpeg"})),
    ("muxers", "复用器", frozenset({"image2"})),
)
REQUIRED_FILTERS = frozenset({"scale", "format"})
REQUIRED_PROTOCOLS = frozenset({"file"})


def _run(exe: Path, *args: str, timeout: int = 30) -> str:
    try:
        proc = subprocess.run(
            [str(exe), *args],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise RuntimeError(f"无法运行 {exe}: {exc}") from exc
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout).strip().splitlines()
        tail = detail[-1] if detail else "无输出"
        raise RuntimeError(f"{' '.join(args) or '-version'} 返回 {proc.returncode}: {tail}")
    return (proc.stdout or "") + (proc.stderr or "")


def _diff_text(expected: frozenset[str], actual: frozenset[str]) -> str:
    parts: list[str] = []
    missing = expected - actual
    extra = actual - expected
    if missing:
        parts.append("缺少 " + ", ".join(sorted(missing)))
    if extra:
        parts.append("多余 " + ", ".join(sorted(extra)))
    return "，".join(parts) if parts else "内容不符"


def validate_version(output: str, version: str) -> str:
    lines = output.splitlines()
    first_line = lines[0].strip() if lines else ""
    prefix = "ffmpeg version "
    actual = ""
    if first_line.startswith(prefix):
        remainder = first_line[len(prefix) :].strip()
        actual = remainder.split(None, 1)[0] if remainder else ""
    if actual != version:
        raise RuntimeError(f"版本不符，需要 {version}，实际：{first_line}")
    return first_line


def parse_configuration(version_output: str) -> list[str]:
    for raw_line in version_output.splitlines():
        line = raw_line.strip()
        if not line.startswith("configuration:"):
            continue
        value = line.split(":", 1)[1].strip()
        if not value:
            raise RuntimeError("FFmpeg 构建配置为空")
        try:
            return shlex.split(value, posix=True)
        except ValueError as exc:
            raise RuntimeError(f"无法解析 FFmpeg 构建配置：{exc}") from exc
    raise RuntimeError("FFmpeg -version 输出缺少 configuration 构建配置")


def validate_configuration(tokens: Sequence[str]) -> None:
    switches: set[str] = set()
    groups: dict[str, set[str]] = defaultdict(set)
    for token in tokens:
        if not token.startswith("--"):
            continue
        name, separator, value = token.partition("=")
        if name in FORBIDDEN_CONFIG_SWITCHES or name.startswith("--enable-lib"):
            raise RuntimeError(f"构建启用了禁止选项：{name}")
        if separator:
            groups[name].update(
                item.strip() for item in value.split(",") if item.strip()
            )
        else:
            switches.add(name)

    missing_switches = REQUIRED_CONFIG_SWITCHES - switches
    if missing_switches:
        raise RuntimeError("构建配置缺少：" + ", ".join(sorted(missing_switches)))

    for option, expected in REQUIRED_CONFIG_GROUPS.items():
        actual = frozenset(groups.get(option, ()))
        if actual != expected:
            raise RuntimeError(f"构建配置 {option} 不符：{_diff_text(expected, actual)}")


def parse_listing(output: str, label: str) -> set[str]:
    lines = output.splitlines()
    separator_index = None
    for index, line in enumerate(lines):
        stripped = line.strip()
        if len(stripped) >= 3 and set(stripped) == {"-"}:
            separator_index = index
            break
    if separator_index is None:
        raise RuntimeError(f"无法解析{label}输出：缺少分隔线")

    names: set[str] = set()
    for line in lines[separator_index + 1 :]:
        stripped = line.strip()
        if not stripped:
            continue
        parts = stripped.split()
        if len(parts) < 2:
            raise RuntimeError(f"无法解析{label}条目：{line}")
        names.add(parts[1])
    if not names:
        raise RuntimeError(f"{label}输出为空")
    return names


def parse_protocols(output: str) -> dict[str, set[str]]:
    sections: dict[str, set[str]] = {"Input": set(), "Output": set()}
    found: set[str] = set()
    current: str | None = None
    for raw_line in output.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        if line in ("Input:", "Output:"):
            current = line[:-1]
            found.add(current)
            continue
        if current is None:
            continue
        sections[current].update(line.split())

    missing_sections = set(sections) - found
    if missing_sections:
        raise RuntimeError("协议输出缺少：" + ", ".join(sorted(missing_sections)))
    return sections


def validate_runtime_profile(outputs: Mapping[str, str]) -> dict[str, object]:
    required_keys = [key for key, _, _ in REQUIRED_COMPONENTS] + [
        "filters",
        "protocols",
    ]
    missing_outputs = [key for key in required_keys if key not in outputs]
    if missing_outputs:
        raise RuntimeError("缺少运行时输出：" + ", ".join(missing_outputs))

    parsed: dict[str, object] = {}
    for key, label, expected in REQUIRED_COMPONENTS:
        actual = frozenset(parse_listing(outputs[key], label))
        if actual != expected:
            raise RuntimeError(f"{label}不符：{_diff_text(expected, actual)}")
        parsed[key] = actual

    # FFmpeg 9.1 会随 CLI 和依赖自动列出额外基础滤镜，这里只要求所需滤镜存在。
    filters = frozenset(parse_listing(outputs["filters"], "滤镜"))
    missing_filters = REQUIRED_FILTERS - filters
    if missing_filters:
        raise RuntimeError("滤镜缺少：" + ", ".join(sorted(missing_filters)))
    parsed["filters"] = filters

    protocols = parse_protocols(outputs["protocols"])
    for direction, label in (("Input", "输入协议"), ("Output", "输出协议")):
        actual = frozenset(protocols[direction])
        if actual != REQUIRED_PROTOCOLS:
            raise RuntimeError(
                f"{label}必须仅包含 file：{_diff_text(REQUIRED_PROTOCOLS, actual)}"
            )
    parsed["protocols"] = protocols
    return parsed


def _check_cli(
    exe: Path,
    version: str,
    runner: Callable[..., str] = _run,
) -> dict[str, object]:
    version_output = runner(exe, "-version")
    validate_version(version_output, version)
    validate_configuration(parse_configuration(version_output))

    outputs = {
        "demuxers": runner(exe, "-hide_banner", "-demuxers"),
        "decoders": runner(exe, "-hide_banner", "-decoders"),
        "encoders": runner(exe, "-hide_banner", "-encoders"),
        "muxers": runner(exe, "-hide_banner", "-muxers"),
        "filters": runner(exe, "-hide_banner", "-filters"),
        "protocols": runner(exe, "-hide_banner", "-protocols"),
    }
    return validate_runtime_profile(outputs)


def _inspect_executable(
    exe: Path,
    platform_name: str | None = None,
) -> dict[str, object]:
    platform_name = sys.platform if platform_name is None else platform_name
    size = exe.stat().st_size
    try:
        pe.validate_size(size)
    except pe.PEError as exc:
        raise RuntimeError(str(exc)) from exc

    if platform_name.startswith("win"):
        info = pe.parse_pe(exe)
        if info["machine"] != "x64":
            raise RuntimeError(f"PE 架构是 {info['machine']}，需要 x64")
        unexpected = pe.validate_imports(info["imports"], pe.WINDOWS_SYSTEM_DLLS)
        if unexpected:
            raise RuntimeError("依赖非 Windows 系统 DLL：" + ", ".join(unexpected))
        return info

    digest = hashlib.sha256()
    with exe.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return {
        "path": str(exe),
        "size": size,
        "sha256": digest.hexdigest(),
        "machine": platform.machine() or "native",
        "platform": platform_name,
    }


def verify(exe: Path, version: str, fixtures_dir: Path, media_path: Path) -> dict[str, object]:
    resolved = wxgf.require_executable_name(exe)
    info = _inspect_executable(resolved)
    _check_cli(resolved, version)
    pipeline = wxgf.verify_fixtures(exe, fixtures_dir, media_path)
    return {
        "version": version,
        "executable": info,
        "wxgf": pipeline,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--exe",
        type=Path,
        default=Path(DEFAULT_EXE_NAME),
        help=f"待验证的可执行文件（当前系统默认 {DEFAULT_EXE_NAME}）",
    )
    parser.add_argument("--version", default="9.1")
    parser.add_argument("--fixtures-dir", type=Path, default=wxgf.DEFAULT_FIXTURES)
    parser.add_argument("--media-path", type=Path, default=wxgf.DEFAULT_MEDIA)
    args = parser.parse_args(argv)
    try:
        result = verify(args.exe, args.version, args.fixtures_dir, args.media_path)
    except Exception as exc:
        print(f"[ffmpeg-runtime] 失败：{exc}", file=sys.stderr)
        return 1
    info = result["executable"]
    print(
        f"[ffmpeg-runtime] FFmpeg {result['version']} {info.get('machine', 'native')} "
        f"{info['size']} bytes sha256={info['sha256']}"
    )
    for row in result["wxgf"]["fixtures"]:
        print(
            f"[ffmpeg-runtime] {row['fixture']} {row['width']}x{row['height']} "
            f"ssim={row['ssim']:.6f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
