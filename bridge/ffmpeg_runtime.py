"""Resolve FFmpeg from the installed runtime or an existing system installation."""

import os
import shutil
import sys
from pathlib import Path


def _is_windows():
    return sys.platform.startswith("win")


def _is_executable_file(path, windows):
    if not path.is_file():
        return False
    return windows or os.access(str(path), os.X_OK)


def find_ffmpeg(root):
    root = Path(root)
    windows = _is_windows()
    binary_name = "ffmpeg.exe" if windows else "ffmpeg"
    bundled = root / "runtime" / "ffmpeg" / "bin" / binary_name
    if _is_executable_file(bundled, windows):
        return str(bundled)
    on_path = shutil.which("ffmpeg")
    if on_path:
        return on_path
    if not windows:
        return None
    explicit = os.environ.get("IMAGEIO_FFMPEG_EXE")
    if explicit and os.path.isfile(explicit):
        return os.path.abspath(explicit)
    for directory in (
        root / "tools" / "ffmpeg" / "bin",
        *(Path(f"{drive}:/ffmpeg/bin") for drive in "CDEF"),
        Path.home() / "ffmpeg" / "bin",
        Path(os.path.expandvars(r"%LOCALAPPDATA%\Programs\ffmpeg\bin")),
        Path(r"C:\Program Files\ffmpeg\bin"),
        Path(r"D:\Program Files\ffmpeg\bin"),
    ):
        exe = directory / "ffmpeg.exe"
        if exe.is_file():
            return str(exe)
    return None


def configure_ffmpeg(root):
    exe = find_ffmpeg(root)
    if not exe:
        return None
    exe = os.path.abspath(exe)
    if os.path.basename(exe).lower() in ("ffmpeg.exe", "ffmpeg") and shutil.which("ffmpeg") != exe:
        os.environ["PATH"] = os.path.dirname(exe) + os.pathsep + os.environ.get("PATH", "")
    os.environ["IMAGEIO_FFMPEG_EXE"] = exe
    return exe
