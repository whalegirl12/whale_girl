#!/usr/bin/env python3
"""Inspect a Windows PE executable without third-party dependencies."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import struct
import sys
from typing import Iterable


MACHINE_NAMES = {
    0x014C: "x86",
    0x8664: "x64",
    0xAA64: "arm64",
}

MAX_EXE_BYTES = 20 * 1024 * 1024

# An FFmpeg executable built with MinGW must only import DLLs shipped with Windows.
WINDOWS_SYSTEM_DLLS = frozenset(
    {
        "advapi32.dll",
        "avicap32.dll",
        "avrt.dll",
        "bcrypt.dll",
        "cfgmgr32.dll",
        "combase.dll",
        "comdlg32.dll",
        "crypt32.dll",
        "d3d11.dll",
        "dwmapi.dll",
        "dxgi.dll",
        "gdi32.dll",
        "imm32.dll",
        "iphlpapi.dll",
        "kernel32.dll",
        "mfplat.dll",
        "mpr.dll",
        "msimg32.dll",
        "msvcrt.dll",
        "ncrypt.dll",
        "ntdll.dll",
        "ole32.dll",
        "oleaut32.dll",
        "powrprof.dll",
        "psapi.dll",
        "rpcrt4.dll",
        "secur32.dll",
        "setupapi.dll",
        "shell32.dll",
        "shcore.dll",
        "shlwapi.dll",
        "user32.dll",
        "userenv.dll",
        "version.dll",
        "winmm.dll",
        "ws2_32.dll",
        "wtsapi32.dll",
        "xinput1_4.dll",
    }
)
WINDOWS_SYSTEM_PREFIXES = ("api-ms-win-", "ext-ms-win-")


class PEError(ValueError):
    """The input is not a supported PE executable."""


def validate_size(size: int, max_bytes: int = MAX_EXE_BYTES) -> None:
    if size > max_bytes:
        limit_mib = max_bytes / (1024 * 1024)
        raise PEError(
            f"文件大小 {size} 字节超过上限 {limit_mib:g} MiB（{max_bytes} 字节）"
        )


def _u16(data: bytes, offset: int) -> int:
    if offset < 0 or offset + 2 > len(data):
        raise PEError(f"PE 数据越界（offset={offset}）")
    return struct.unpack_from("<H", data, offset)[0]


def _u32(data: bytes, offset: int) -> int:
    if offset < 0 or offset + 4 > len(data):
        raise PEError(f"PE 数据越界（offset={offset}）")
    return struct.unpack_from("<I", data, offset)[0]


def _c_string(data: bytes, offset: int, limit: int = 512) -> str:
    if offset < 0 or offset >= len(data):
        raise PEError(f"PE 字符串偏移越界（offset={offset}）")
    end = data.find(b"\0", offset, min(len(data), offset + limit))
    if end < 0:
        raise PEError(f"PE 字符串缺少终止符（offset={offset}）")
    try:
        return data[offset:end].decode("ascii")
    except UnicodeDecodeError as exc:
        raise PEError(f"PE 导入 DLL 名称不是 ASCII（offset={offset}）") from exc


def parse_pe(path: Path, *, max_bytes: int = MAX_EXE_BYTES) -> dict[str, object]:
    validate_size(path.stat().st_size, max_bytes)
    data = path.read_bytes()
    if len(data) < 0x40 or data[:2] != b"MZ":
        raise PEError("缺少 MZ 头")
    pe_offset = _u32(data, 0x3C)
    if pe_offset + 24 > len(data) or data[pe_offset : pe_offset + 4] != b"PE\0\0":
        raise PEError("缺少 PE 签名")

    coff = pe_offset + 4
    machine = _u16(data, coff)
    section_count = _u16(data, coff + 2)
    optional_size = _u16(data, coff + 16)
    optional = coff + 20
    if optional + optional_size > len(data):
        raise PEError("可选头超出文件范围")
    magic = _u16(data, optional)
    if magic == 0x20B:
        data_dir_offset = optional + 112
        count_offset = optional + 108
    elif magic == 0x10B:
        data_dir_offset = optional + 96
        count_offset = optional + 92
    else:
        raise PEError(f"未知的可选头格式 0x{magic:04x}")

    directory_count = _u32(data, count_offset)
    import_rva = 0
    if directory_count > 1:
        import_rva = _u32(data, data_dir_offset + 8)

    section_table = optional + optional_size
    sections: list[tuple[int, int, int, int]] = []
    for index in range(section_count):
        entry = section_table + index * 40
        if entry + 40 > len(data):
            raise PEError("节表超出文件范围")
        virtual_size = _u32(data, entry + 8)
        virtual_address = _u32(data, entry + 12)
        raw_size = _u32(data, entry + 16)
        raw_pointer = _u32(data, entry + 20)
        sections.append((virtual_address, virtual_size, raw_pointer, raw_size))

    def rva_to_offset(rva: int) -> int:
        for virtual_address, virtual_size, raw_pointer, raw_size in sections:
            span = max(virtual_size, raw_size)
            if virtual_address <= rva < virtual_address + span:
                offset = raw_pointer + (rva - virtual_address)
                if 0 <= offset < len(data):
                    return offset
        raise PEError(f"RVA 0x{rva:x} 不在任何文件节中")

    imports: list[str] = []
    if import_rva:
        descriptor = rva_to_offset(import_rva)
        for _ in range(4096):
            if descriptor + 20 > len(data):
                raise PEError("导入表超出文件范围")
            fields = struct.unpack_from("<5I", data, descriptor)
            if not any(fields):
                break
            name_rva = fields[3]
            if not name_rva:
                raise PEError("导入描述符缺少 DLL 名称")
            dll = _c_string(data, rva_to_offset(name_rva))
            if dll.lower() not in (item.lower() for item in imports):
                imports.append(dll)
            descriptor += 20
        else:
            raise PEError("导入描述符过多")

    return {
        "path": str(path),
        "size": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "machine_code": f"0x{machine:04x}",
        "machine": MACHINE_NAMES.get(machine, f"unknown-0x{machine:04x}"),
        "imports": sorted(imports, key=str.lower),
    }


def validate_imports(imports: Iterable[str], allowed: frozenset[str]) -> list[str]:
    def is_windows_system(dll: str) -> bool:
        lowered = dll.lower()
        return lowered in allowed or lowered.startswith(WINDOWS_SYSTEM_PREFIXES)

    return sorted(
        (dll for dll in imports if not is_windows_system(dll)),
        key=str.lower,
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exe", type=Path, required=True)
    parser.add_argument("--machine", choices=sorted(MACHINE_NAMES.values()), default="")
    parser.add_argument("--system-dlls-only", action="store_true")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)

    try:
        info = parse_pe(args.exe)
    except (OSError, PEError) as exc:
        print(f"[ffmpeg-exe] 无法解析 {args.exe}: {exc}", file=sys.stderr)
        return 1

    problems: list[str] = []
    if args.machine and info["machine"] != args.machine:
        problems.append(f"架构为 {info['machine']}，需要 {args.machine}")
    if args.system_dlls_only:
        unexpected = validate_imports(info["imports"], WINDOWS_SYSTEM_DLLS)
        if unexpected:
            problems.append("依赖了非 Windows 系统 DLL: " + ", ".join(unexpected))
    if problems:
        for problem in problems:
            print(f"[ffmpeg-exe] {problem}", file=sys.stderr)
        return 1

    if args.json:
        print(json.dumps(info, ensure_ascii=False, indent=2))
    else:
        print(
            f"[ffmpeg-exe] {info['machine']} {info['size']} bytes "
            f"sha256={info['sha256']}"
        )
        print("[ffmpeg-exe] imports: " + (", ".join(info["imports"]) or "(none)"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
