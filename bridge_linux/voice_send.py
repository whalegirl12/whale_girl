"""Linux 语音回复：读取语音发送配置，用 Breeze API 合成 WAV，供原生录音器发送。"""

from __future__ import annotations

import io
import json
import math
import os
import random
import re
import time
import urllib.error
import urllib.request
import wave
from pathlib import Path
from typing import Any, Callable

BREEZE_BASE = "https://api.breeze.blue/v1"
BREEZE_DEFAULT_MODEL = "breeze-tts-2"
MAX_AUDIO_BYTES = 16 * 1024 * 1024


class VoiceSendError(RuntimeError):
    def __init__(self, code: str, message: str = ""):
        super().__init__(message or code)
        self.code = code


REQUEST = re.compile(
    r"(?:发|来|说|讲|回复)(?:给我|个|一条|一句|句|段|一段|条|一下|点|一段话|个回复|次|一)?\s*语音"
    r"|用语音(?:回|说|讲)|语音(?:回我|回复|说一句)"
)
NEGATIVE = re.compile(r"不要|别(?:再)?|不想|不用|不能|怎么|如何|他说|她说|有人说|关闭|取消|[\"“”‘’]")


def requested(text: str) -> bool:
    value = str(text or "")
    return len(value) <= 500 and not NEGATIVE.search(value) and bool(REQUEST.search(value))


def read_settings(data_dir: Path | str) -> dict[str, Any]:
    path = Path(data_dir) / "voice-send.json"
    try:
        value = json.loads(path.read_text("utf-8-sig"))
    except (OSError, ValueError):
        return {}
    return value if isinstance(value, dict) else {}


def read_key(data_dir: Path | str) -> str:
    path = Path(data_dir) / "voice-send-breeze.key"
    try:
        return path.read_text("utf-8").strip()
    except OSError:
        return ""


def choose(
    config: dict[str, Any],
    incoming: str,
    is_group: bool,
    rng: Callable[[], float] = random.random,
    turn: dict[str, Any] | None = None,
) -> tuple[bool, str]:
    """返回 (是否发语音, 原因)。与 Windows bridge/voice_reply.choose 的决策顺序一致。"""
    if config.get("Enabled") is not True:
        return False, "disabled"
    if config.get("Groups" if is_group else "Private", True) is not True:
        return False, "chat_type_disabled"
    if re.search(
        r"(?:不要|别|不用|不想|取消|关闭).{0,12}语音|语音.{0,8}(?:不要|取消|关闭)"
        r"|(?:用|只要|只用).{0,3}(?:文字|文本)|(?:文字|文本)回复",
        str(incoming or ""),
    ):
        return False, "user_requested_text"
    if isinstance(turn, dict) and turn.get("delivery") in ("voice", "text"):
        return turn["delivery"] == "voice", "plugin_turn"
    if requested(incoming):
        return True, "explicit_voice_request"
    try:
        chance = float(config.get("Probability", 0))
    except (TypeError, ValueError):
        return False, "invalid_probability"
    if not math.isfinite(chance) or not 0 < chance <= 100:
        return False, "probability_disabled_or_invalid"
    selected = rng() < chance / 100
    return selected, "probability_hit" if selected else "probability_miss"


def finalize_wave(data: bytes) -> bytes:
    if len(data) < 44 or data[:4] != b"RIFF" or data[8:12] != b"WAVE":
        raise VoiceSendError("voice_wav_invalid", "语音接口未返回有效 WAV 音频")
    result = bytearray(data)
    riff = int.from_bytes(result[4:8], "little")
    unknown_riff = riff >= 0xFFFF0000
    if not unknown_riff and riff + 8 > len(result):
        raise VoiceSendError("voice_wav_incomplete", "WAV 音频下载不完整")
    block_align = 0
    at = 12
    while at + 8 <= len(result):
        length = int.from_bytes(result[at + 4 : at + 8], "little")
        start = at + 8
        end = start + length
        tag = bytes(result[at : at + 4])
        if tag == b"data":
            if block_align <= 0:
                raise VoiceSendError("voice_wav_format_invalid", "WAV 缺少有效采样格式")
            if unknown_riff and length >= 0xFFFF0000:
                actual = len(result) - start
                if actual % block_align:
                    raise VoiceSendError("voice_wav_incomplete", "WAV 音频采样不完整")
                result[4:8] = (len(result) - 8).to_bytes(4, "little")
                result[at + 4 : at + 8] = actual.to_bytes(4, "little")
                return bytes(result)
            if unknown_riff or end > len(result) or length % block_align:
                raise VoiceSendError("voice_wav_incomplete", "WAV 音频长度异常或下载不完整")
            return bytes(result)
        if end > len(result):
            raise VoiceSendError("voice_wav_incomplete", "WAV 音频头不完整")
        if tag == b"fmt ":
            if length < 16:
                raise VoiceSendError("voice_wav_format_invalid", "WAV 采样格式不完整")
            fmt = int.from_bytes(result[start : start + 2], "little")
            channels = int.from_bytes(result[start + 2 : start + 4], "little")
            rate = int.from_bytes(result[start + 4 : start + 8], "little")
            byte_rate = int.from_bytes(result[start + 8 : start + 12], "little")
            block_align = int.from_bytes(result[start + 12 : start + 14], "little")
            bits = int.from_bytes(result[start + 14 : start + 16], "little")
            if (
                fmt not in (1, 3)
                or not 1 <= channels <= 8
                or not 8000 <= rate <= 192000
                or not 8 <= bits <= 32
                or bits % 8
                or block_align != channels * bits // 8
                or byte_rate != rate * block_align
            ):
                raise VoiceSendError("voice_wav_format_invalid", "WAV 采样格式异常或不支持")
        at = end + (length % 2)
    raise VoiceSendError("voice_wav_invalid", "WAV 没有音频数据")


def validate_wave(path: Path | str) -> float:
    try:
        with wave.open(str(path), "rb") as source:
            frames = source.getnframes()
            seconds = frames / max(1, source.getframerate())
    except (OSError, EOFError, wave.Error) as exc:
        raise VoiceSendError("voice_wav_invalid", "合成音频不可读取") from exc
    if frames <= 0:
        raise VoiceSendError("voice_wav_empty", "合成接口返回了空音频")
    if seconds < 1:
        raise VoiceSendError("voice_too_short", f"合成音频只有 {seconds:.2f} 秒")
    if seconds > 55:
        raise VoiceSendError("voice_too_long", f"合成音频为 {seconds:.2f} 秒，超过 55 秒上限")
    return seconds


def pad_short_speech(audio: bytes) -> bytes:
    with wave.open(io.BytesIO(audio), "rb") as src:
        frames, rate = src.getnframes(), src.getframerate()
        if frames >= rate or frames <= 0:
            return audio
        channels, width = src.getnchannels(), src.getsampwidth()
        if not 8000 <= rate <= 192000 or not 1 <= channels <= 8 or not 1 <= width <= 4:
            raise VoiceSendError("voice_wav_format_invalid", "语音采样格式异常")
        pcm = src.readframes(frames)
        if len(pcm) != frames * channels * width:
            raise VoiceSendError("voice_wav_incomplete", "合成音频下载不完整")
    out = io.BytesIO()
    with wave.open(out, "wb") as dest:
        dest.setparams((channels, width, rate, 0, "NONE", ""))
        silence = b"\x80" if width == 1 else bytes(width)
        dest.writeframes(pcm + silence * (rate - frames) * channels)
    return out.getvalue()


def _timeout(config: dict[str, Any]) -> float:
    try:
        value = float(config.get("SynthTimeoutSec", 85))
    except (TypeError, ValueError):
        return 85.0
    return max(5.0, min(90.0, value)) if math.isfinite(value) else 85.0


def synthesize(
    config: dict[str, Any],
    key: str,
    text: str,
    out_path: Path | str,
    instructions: str = "",
) -> dict[str, Any]:
    provider = str(config.get("Provider") or "breezeblue")
    if provider != "breezeblue":
        raise VoiceSendError("voice_provider_unsupported", "Linux 当前仅接入 BreezeBlue 语音合成")
    voice = str(config.get("Voice") or "")
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,160}", voice):
        raise VoiceSendError("voice_id_invalid", "BreezeBlue voice_id 无效")
    text = str(text or "").strip()
    if not 1 <= len(text) <= 1000:
        raise VoiceSendError("voice_text_length", "语音合成文本需为 1～1000 字")
    if not key:
        raise VoiceSendError("voice_key_missing", "尚未配置 BreezeBlue API Key")
    model = str(config.get("Model") or BREEZE_DEFAULT_MODEL)
    body: dict[str, Any] = {"text": text}
    if model:
        body["model_id"] = model
    if instructions:
        body["instructions"] = instructions[:8000]
    request = urllib.request.Request(
        BREEZE_BASE + "/text-to-speech/" + voice + "?output_format=wav&delivery=sync",
        data=json.dumps(body, ensure_ascii=False).encode("utf-8"),
        headers={"xi-api-key": key.strip(), "Content-Type": "application/json", "Accept": "audio/wav"},
        method="POST",
    )
    started = time.monotonic()
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(request, timeout=_timeout(config)) as response:
            status = int(getattr(response, "status", 0))
            audio = response.read(MAX_AUDIO_BYTES + 1)
    except urllib.error.HTTPError as exc:
        raise VoiceSendError(f"voice_http_{int(exc.code)}", f"BreezeBlue 返回 HTTP {int(exc.code)}") from exc
    except (urllib.error.URLError, OSError, TimeoutError) as exc:
        raise VoiceSendError("voice_network_error", f"BreezeBlue 请求失败：{type(exc).__name__}") from exc
    if status != 200:
        raise VoiceSendError(f"voice_http_{status}", f"BreezeBlue 返回 HTTP {status}")
    if len(audio) > MAX_AUDIO_BYTES:
        raise VoiceSendError("voice_audio_too_large", "BreezeBlue 返回音频超过 16MB")
    audio = pad_short_speech(finalize_wave(audio))
    target = Path(out_path)
    target.parent.mkdir(parents=True, exist_ok=True)
    temporary = target.with_name("." + target.name + f".{os.getpid()}.{int(time.time() * 1000)}.tmp")
    fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "wb") as output:
            output.write(audio)
    except Exception:
        try:
            temporary.unlink()
        except OSError:
            pass
        raise
    os.replace(temporary, target)
    seconds = validate_wave(target)
    return {
        "bytes": len(audio),
        "durationSeconds": round(seconds, 3),
        "requestMs": int((time.monotonic() - started) * 1000),
    }
