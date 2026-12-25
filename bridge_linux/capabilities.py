"""Code-level Linux capability report; certification remains a separate gate."""

from __future__ import annotations

import importlib.util
import shutil
from pathlib import Path
from typing import Any

from bridge.ffmpeg_runtime import find_ffmpeg

CAPABILITIES = (
    ("status", "implemented", ""),
    ("start-stop", "implemented", ""),
    ("model-settings", "implemented", ""),
    ("persona", "implemented", ""),
    ("plugins", "certification-required", "Installed plugin list, enable/disable, and uninstall are wired; full Linux acceptance is pending."),
    ("stickers", "certification-required", "Native image path exists; sticker database readback is pending."),
    ("moments", "certification-required", "Text and image publishing, accessible feed rows and named actions require client verification."),
    ("voice", "certification-required", "Private PulseAudio routing and native recorder submission exist; release certification is pending."),
    ("reminders", "certification-required", "Linux reminder queue claim, one-submit delivery, readback, and acknowledgement are wired; real-client evidence is pending."),
    ("diagnostics", "implemented", ""),
    ("settings", "implemented", ""),
    ("text-send", "certification-required", "Single-submit and DB readback are implemented; real client evidence is pending."),
    ("mention-send", "certification-required", "Structured @ formatting is implemented; real group evidence is pending."),
    ("message-receive", "certification-required", "Read-only SQLCipher/WAL path exists; default-permission evidence is pending."),
    ("image-send", "certification-required", "Clipboard image path exists; real UI and DB evidence is pending."),
    ("sticker-send", "certification-required", "Image clipboard path is reusable; native sticker panel is pending."),
    ("voice-send", "certification-required", "Private playback and native recorder readback are implemented; audio fidelity and release certification are pending."),
    ("contacts-sync", "certification-required", "Read-only contact projection exists; account-specific coverage is pending."),
    ("account-switch", "certification-required", "Managed session restart and Web account save are wired; multi-account acceptance is pending."),
)


def image_ffmpeg() -> str | None:
    # 仅选取图片转换程序，保留系统 PATH 供 ffprobe 和其他音频工具使用。
    return find_ffmpeg(Path(__file__).resolve().parents[1])


def dependency_report() -> dict[str, bool]:
    return {
        "Xvfb": bool(shutil.which("Xvfb")),
        "openbox": bool(shutil.which("openbox")),
        "dbus-daemon": bool(shutil.which("dbus-daemon")),
        "xdotool": bool(shutil.which("xdotool")),
        "xclip": bool(shutil.which("xclip")),
        "ffmpeg": bool(image_ffmpeg()),
        "ffprobe": bool(shutil.which("ffprobe")),
        "opencv": importlib.util.find_spec("cv2") is not None,
    }


def capability_report() -> dict[str, Any]:
    dependencies = dependency_report()
    return {
        "ok": True,
        "features": [
            {
                "id": feature,
                "codeStatus": status,
                "reason": reason,
                "requiresCertification": status == "certification-required",
            }
            for feature, status, reason in CAPABILITIES
        ],
        "dependencies": dependencies,
        "automaticSendAllowed": False,
        "note": "Code status is not a Linux support claim; release certification is required.",
    }
