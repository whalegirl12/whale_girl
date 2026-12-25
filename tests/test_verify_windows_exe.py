import struct
import sys
from pathlib import Path
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "ffmpeg"))

import verify_windows_exe as pe  # noqa: E402


def _synthetic_pe(*, machine=0x8664, dll="KERNEL32.dll"):
    image = bytearray(0x400)
    image[:2] = b"MZ"
    pe_offset = 0x80
    struct.pack_into("<I", image, 0x3C, pe_offset)
    image[pe_offset : pe_offset + 4] = b"PE\0\0"
    coff = pe_offset + 4
    struct.pack_into("<HHIIIHH", image, coff, machine, 1, 0, 0, 0, 0xF0, 0x22)
    optional = coff + 20
    struct.pack_into("<H", image, optional, 0x20B)
    struct.pack_into("<I", image, optional + 108, 16)
    struct.pack_into("<II", image, optional + 120, 0x1000, 40)
    section = optional + 0xF0
    image[section : section + 8] = b".idata\0\0"
    struct.pack_into("<IIII", image, section + 8, 0x200, 0x1000, 0x200, 0x200)

    descriptor = 0x200
    name = 0x240
    struct.pack_into("<IIIII", image, descriptor, 0, 0, 0, 0x1000 + (name - 0x200), 0)
    encoded = dll.encode("ascii") + b"\0"
    image[name : name + len(encoded)] = encoded
    return bytes(image)


class VerifyWindowsExeTests(unittest.TestCase):
    def test_parses_x64_machine_imports_and_hash(self):
        with tempfile.TemporaryDirectory() as temp:
            exe = Path(temp) / "ffmpeg.exe"
            exe.write_bytes(_synthetic_pe(dll="KERNEL32.dll"))
            info = pe.parse_pe(exe)
        self.assertEqual(info["machine"], "x64")
        self.assertEqual(info["imports"], ["KERNEL32.dll"])
        self.assertEqual(len(info["sha256"]), 64)

    def test_system_dll_gate_rejects_mingw_runtime(self):
        unexpected = pe.validate_imports(
            ["KERNEL32.dll", "libwinpthread-1.dll"], pe.WINDOWS_SYSTEM_DLLS
        )
        self.assertEqual(unexpected, ["libwinpthread-1.dll"])

    def test_rejects_non_pe_and_wrong_machine(self):
        with tempfile.TemporaryDirectory() as temp:
            invalid = Path(temp) / "invalid.exe"
            invalid.write_bytes(b"not a PE")
            with self.assertRaises(pe.PEError):
                pe.parse_pe(invalid)
            x86 = Path(temp) / "x86.exe"
            x86.write_bytes(_synthetic_pe(machine=0x14C, dll="USER32.dll"))
            self.assertEqual(pe.parse_pe(x86)["machine"], "x86")


if __name__ == "__main__":
    unittest.main()
