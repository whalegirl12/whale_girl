"""JSON adapter used by the Flutter launcher for voice settings and checks."""
from __future__ import annotations

import json
import re
import sys
import time
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import voice_media
import voice_reply


def _text(body: dict, key: str) -> str:
    value = body.get(key, "")
    return "" if value is None else str(value)


def _cancel_test(root: str, stem: str) -> None:
    if not re.fullmatch(r"[a-f0-9]{32}", stem):
        raise ValueError("无效的语音测试编号")
    path = Path(root) / "data" / "voice-send-tests" / stem
    if path.with_suffix(".json").exists() or path.with_suffix(".claimed").exists():
        path.with_suffix(".cancel").write_text("cancelled", encoding="utf-8")


def _test_message(result: dict) -> str:
    status = result.get("Status")
    if status == "confirmed":
        return "已在文件传输助手中确认本次语音发送记录，请试听内容。"
    if status == "failed":
        return "测试发送失败：" + str(result.get("Error") or "请检查微信和桥接状态")
    if status in ("sent_unconfirmed", "unconfirmed"):
        return "测试录音和发送操作已完成，请到文件传输助手试听（尚未确认微信送达），不会自动重发。"
    return "测试发送结果未确认，请检查文件传输助手；不会自动重发。" + str(result.get("Error") or "")


def _test(root: str, progress=None) -> str:
    import psutil

    settings = voice_media.load_settings(root)
    if settings.get("Enabled") is not True:
        raise RuntimeError("请先打开语音发送实验开关")
    directory = Path(root) / "data" / "voice-send-tests"
    directory.mkdir(parents=True, exist_ok=True)
    stem = uuid.uuid4().hex
    path = directory / stem
    job = directory.parent / "voice-send-jobs" / (stem + ".json")
    limit = min(voice_reply.TEST_SYNTH_LIMIT, voice_reply.synth_timeout(settings))
    # 单独计算每一步的等待时间。接口慢、没有桥接和录音中断需要不同的处理。
    stages = (
        (8, "正在等待桥接接收测试", "桥接未接收测试，请启动或重启桥接后再试"),
        (12, "正在检查微信账号和文件传输助手", "桥接未能开始试发，请检查微信和桥接状态"),
        (limit + 5, f"正在合成语音（最长 {limit:.0f} 秒）", "语音合成超时，本次测试已取消"),
        (26, "语音已合成，正在确认文件传输助手", "微信会话确认超时，本次测试已取消"),
        (75, "正在微信录音，请勿切换窗口", "录音结果未确认，请检查文件传输助手，不会自动重发"),
    )
    signals = (path.with_suffix(".claimed"), job, Path(str(job) + ".ready"), Path(str(job) + ".go"))
    stage = 0
    pid = None
    last_report = None
    complete = False
    started = time.monotonic()
    try:
        (path.with_suffix(".tmp")).write_text(
            json.dumps({"CreatedAt": int(time.time() * 1000)}), encoding="utf-8"
        )
        path.with_suffix(".tmp").replace(path.with_suffix(".json"))
        while True:
            if voice_media.load_settings(root).get("Enabled") is not True:
                raise RuntimeError("语音发送已关闭")
            result_file = path.with_suffix(".result")
            if result_file.exists():
                complete = True
                result = json.loads(result_file.read_text(encoding="utf-8-sig"))
                return _test_message(result)
            now = time.monotonic()
            for index in range(len(signals), stage, -1):
                if signals[index - 1].exists():
                    stage, started = index, now
                    break
            if path.with_suffix(".cancel").exists():
                return ("测试已取消。" if stage < 4 else
                        "已请求停止录音，请检查文件传输助手，不会自动重发。")
            if stage and pid is None:
                try:
                    pid = int(path.with_suffix(".owner").read_text(encoding="ascii"))
                except (OSError, ValueError):
                    pass  # 桥接刚刚认领，可能还在写入进程号。
            elapsed = now - started
            report = (stage, int(elapsed))
            if report != last_report:
                if pid is not None and not psutil.pid_exists(pid):
                    if result_file.exists():
                        continue
                    raise RuntimeError("桥接已停止或重启，本次测试已结束。请先检查文件传输助手，不会自动重发。")
                if progress:
                    progress(stem, f"{stages[stage][1]} · {int(elapsed)} 秒")
                last_report = report
            if elapsed >= stages[stage][0]:
                raise RuntimeError(stages[stage][2])
            time.sleep(0.1)
    finally:
        if not complete:
            try:
                path.with_suffix(".cancel").write_text("cancelled", encoding="utf-8")
            except OSError:
                pass
        suffixes = (
            (".json", ".tmp", ".claimed", ".result", ".cancel")
            if complete
            else (".json", ".tmp")
        )
        for suffix in suffixes:
            try:
                path.with_suffix(suffix).unlink()
            except OSError:
                pass


def _devices():
    try:
        return voice_media.list_audio_devices(), ""
    except Exception as exc:
        # 设备不可用时仍可读取语音配置。真正启用前仍由 save_settings 校验声卡。
        return [], f"{type(exc).__name__}: {exc}"


def _choices(rows):
    return [{"id": row["Id"], "label": row["Name"]} for row in rows[:500]]


def _phone_voice(root, request):
    action = request["action"]
    settings = voice_media.load_settings(root)
    if action == "voice-read":
        devices, device_error = _devices()
        profiles = []
        for row in voice_media.provider_rows(root):
            pid = row["Id"]
            profile = settings if pid == settings["Provider"] else settings["Profiles"].get(pid)
            if not isinstance(profile, dict):
                profile = row["defaults"]
            model = profile.get("Model") or row["defaults"]["Model"]
            voice = profile.get("Voice") or row["defaults"]["Voice"]
            standard_voice = profile.get("StandardVoice")
            clone_voice = profile.get("CloneVoice")
            if pid == "volcengine":
                if not standard_voice:
                    standard_voice = voice if model == "standard" and voice else voice_media.VOLCENGINE_STANDARD_VOICE
                if not clone_voice:
                    clone_voice = voice if model == "clone" else ""
            profiles.append({
                "id": pid, "label": row["Name"], "keyUrl": row["KeyUrl"], "hasKey": row["hasKey"],
                "model": model, "voice": voice, "instructions": profile.get("Instructions", ""),
                "models": _choices(voice_media.provider_choices(pid, [], model, False)),
                "voices": _choices(voice_media.provider_choices(pid, [], voice, True, model)),
                "standardVoice": standard_voice or voice_media.VOLCENGINE_STANDARD_VOICE,
                "cloneVoice": clone_voice or "",
                "speed": profile.get("Speed", 1.0),
            })
        return {
            "ok": True, "profiles": profiles, "enabled": settings["Enabled"],
            "provider": settings["Provider"], "probability": settings["Probability"],
            "groups": settings["Groups"], "privateChats": settings["Private"],
            "timeout": settings["SynthTimeoutSec"], "hotkey": settings["RecordingHotkey"],
            "device": settings["Device"], "devices": [
                {"id": d["id"], "label": d["name"]} for d in devices
            ],
            "deviceError": device_error,
        }

    def flag(name):
        if type(request.get(name)) is not bool:
            raise ValueError("开关状态无效")
        return request[name]

    if action == "voice-toggle":
        settings["Enabled"] = flag("enabled")
        voice_media.save_settings(root, settings)
        return {"ok": True, "enabled": settings["Enabled"], "message": "语音开关已更新。"}

    def field(name, limit, optional=False):
        value = request.get(name, "")
        if not isinstance(value, str) or len(value) > limit or (not optional and not value.strip()):
            raise ValueError("请检查语音设置中的 " + name)
        return value.strip()

    pid = field("provider", 32)
    voice_media.provider(pid)
    key = field("apiKey", 250, True)
    if any(c.isspace() for c in key):
        raise ValueError("语音 Key 不能包含空格或换行")
    if action == "voice-save":
        def number(name):
            value = request.get(name)
            if type(value) not in (float, int):
                raise ValueError("语音概率和超时必须填写数字")
            return value
        settings.update(Provider=pid, Model=field("model", 160), Voice=field("voice", 160),
                        Device=field("device", 512), RecordingHotkey=field("hotkey", 60),
                        Instructions=field("instructions", 1000, True), Probability=number("probability"),
                        SynthTimeoutSec=number("timeout"), Groups=flag("groups"), Private=flag("privateChats"))
        if pid == "volcengine":
            settings["StandardVoice"] = field("standardVoice", 160, True) or (
                settings["Voice"] if settings["Model"] == "standard" else voice_media.VOLCENGINE_STANDARD_VOICE
            )
            settings["CloneVoice"] = field("cloneVoice", 160, True) or (
                settings["Voice"] if settings["Model"] == "clone" else ""
            )
            settings["Speed"] = number("speed") if "speed" in request else 1.0
            settings["Voice"] = settings["CloneVoice"] if settings["Model"] == "clone" else settings["StandardVoice"]
        voice_media.save_settings(root, settings, key)
        return {"ok": True, "message": "语音配置已保存。"}
    key = key or voice_media.load_key(voice_media.key_file(root, pid))
    if action == "voice-check-key":
        ok, message = voice_media.check_key(pid, key)
        return {"ok": ok, "message": message, "error": None if ok else message}
    if action == "voice-catalog":
        from concurrent.futures import ThreadPoolExecutor
        model = field("model", 160, True)
        with ThreadPoolExecutor(max_workers=2) as pool:
            models = pool.submit(voice_media.catalog, pid, key, False)
            voices = pool.submit(voice_media.catalog, pid, key, True, "", model)
            return {"ok": True, "models": _choices(models.result()), "voices": _choices(voices.result())}
    raise ValueError("未知语音操作")


def _report_test(stem: str, message: str) -> None:
    print(json.dumps({"testId": stem, "progress": message}, ensure_ascii=False), flush=True)


def run(root: str, request: dict) -> object:
    action = str(request.get("action") or "")
    if action.startswith("voice-"):
        try:
            return _phone_voice(root, request)
        except TimeoutError:
            raise ValueError("读取声卡超时，请在电脑上刷新声卡") from None
        except ValueError:
            raise
        except Exception:
            raise ValueError("语音操作失败，请检查电脑的声卡和语音服务连接") from None
    if action == "load":
        devices, device_error = _devices()
        settings = voice_media.load_settings(root)
        settings["Device"] = voice_media.resolve_device(settings.get("Device", ""), devices)
        return {
            "ok": True,
            "settings": settings,
            "devices": devices,
            "deviceError": device_error,
            "providers": voice_media.provider_rows(root),
        }
    if action == "disable":
        settings = voice_media.load_settings(root)
        settings["Enabled"] = False
        settings = voice_media.save_settings(root, settings)
        return {"ok": True, "settings": settings}
    if action == "save":
        settings = voice_media.save_settings(root, request.get("settings"), _text(request, "key"))
        return {"ok": True, "settings": settings}
    if action in ("check-key", "models", "voices"):
        provider_id = _text(request, "provider")
        key = _text(request, "key") or voice_media.load_key(
            voice_media.key_file(root, provider_id)
        )
        if action == "check-key":
            available, message = voice_media.check_key(provider_id, key)
            return {
                "ok": available,
                "message": message,
                "error": None if available else message,
            }
        return {
            "ok": True,
            "choices": voice_media.catalog(
                provider_id,
                key,
                action == "voices",
                _text(request, "search"),
                _text(request, "model"),
            ),
        }
    if action == "preview":
        import tempfile
        import winsound
        settings = voice_media.normalize_settings(request.get("settings"))
        if settings["Provider"] != "volcengine":
            raise ValueError("请选择火山引擎语音")
        text = _text(request, "text").strip()
        if not 1 <= len(text) <= 200:
            raise ValueError("试听文本应为 1～200 字")
        key = _text(request, "key") or voice_media.load_key(voice_media.key_file(root, "volcengine"))
        if not key:
            raise ValueError("请先填写火山引擎 API Key")
        with tempfile.TemporaryDirectory() as directory:
            file = str(Path(directory) / "preview.wav")
            try:
                voice_media.synthesize(settings, key, text, file, timeout=settings["SynthTimeoutSec"])
            except voice_media.requests.Timeout:
                raise ValueError("语音合成超时，请稍后重试") from None
            except voice_media.requests.RequestException:
                raise ValueError("火山引擎连接失败，请检查网络") from None
            winsound.PlaySound(file, winsound.SND_FILENAME | winsound.SND_NODEFAULT)
        return {"ok": True, "message": "试听完成，未发送微信消息"}
    if action == "test":
        return {"ok": True, "message": _test(root, _report_test if request.get("progress") else None)}
    if action == "cancel-test":
        _cancel_test(root, _text(request, "testId"))
        return {"ok": True}
    raise ValueError("未知语音操作")


def main() -> int:
    try:
        sys.stdin.reconfigure(encoding="utf-8")
        sys.stdout.reconfigure(encoding="utf-8")
        root = str(Path(sys.argv[1]).resolve())
        request = json.loads(sys.stdin.read())
        output = run(root, request if isinstance(request, dict) else {})
        sys.stdout.write(json.dumps(output, ensure_ascii=False))
        return 0
    except Exception as exc:
        sys.stdout.write(json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False))
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
