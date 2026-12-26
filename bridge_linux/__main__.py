from __future__ import annotations

import argparse
import json
import os
import sys
import time
from pathlib import Path

from .app_control import launch_wechat
from .atspi import AtspiBridgeError, AtspiWechat
from .db import find_accounts, scan_process_memory
from .daemon import run as run_daemon
from .version_gate import VersionGateError, check_client_version


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="鲸鲸 Linux 微信桥")
    parser.add_argument("--self-check", action="store_true")
    parser.add_argument("--launch", action="store_true")
    parser.add_argument("--memory-scan", action="store_true")
    parser.add_argument("--pid", type=int)
    parser.add_argument("--wait-seconds", type=float, default=8.0)
    parser.add_argument("--daemon", action="store_true")
    parser.add_argument("--supervised", action="store_true")
    parser.add_argument("--send", metavar="TEXT")
    parser.add_argument("--atspi-status", action="store_true")
    parser.add_argument("--atspi-visual-status", action="store_true")
    parser.add_argument("--atspi-read-once", action="store_true")
    parser.add_argument("--atspi-send", metavar="TEXT")
    parser.add_argument("--atspi-image-send", metavar="PATH")
    parser.add_argument("--atspi-sticker-send", metavar="PATH")
    parser.add_argument("--atspi-voice-send", metavar="PATH")
    parser.add_argument("--atspi-clear-exact", metavar="TEXT")
    parser.add_argument("--atspi-chat", default="")
    parser.add_argument("--confirm-send", action="store_true")
    parser.add_argument("--resume-existing", action="store_true")
    parser.add_argument("--submit-method", choices=("auto", "action", "mouse"), default="auto")
    parser.add_argument("--db-root", default=str(Path.home() / "文档" / "xwechat_files"))
    args = parser.parse_args(argv)

    try:
        if args.daemon:
            return run_daemon()
        client = check_client_version()
        atspi = AtspiWechat()
        if args.atspi_visual_status:
            from .visual import visual_status
            if not args.atspi_chat.strip():
                raise AtspiBridgeError("target_required", "截图诊断必须指定当前会话")
            print(json.dumps(visual_status(atspi, args.atspi_chat), ensure_ascii=False))
            return 0
        if args.atspi_status:
            state = atspi.inspect(args.atspi_chat)
            state.update({"clientVersion": client.version, "versionSupported": True})
            print(json.dumps(state, ensure_ascii=False))
            return 0 if state.get("ok") else 3
        if args.atspi_read_once:
            title, messages = atspi.read_current_messages(args.atspi_chat)
            from .atspi import message_fingerprint
            print(json.dumps({
                "ok": True,
                "clientVersion": client.version,
                "versionSupported": True,
                "currentChat": title,
                "messageCount": len(messages),
                "messageFingerprint": message_fingerprint(messages),
                "receiveReady": bool(messages),
                "bodyLogged": False,
            }, ensure_ascii=False))
            return 0
        if args.atspi_clear_exact is not None:
            status = atspi.clear_exact_text(
                args.atspi_clear_exact,
                args.atspi_chat,
            )
            print(json.dumps({
                "ok": True,
                "clientVersion": client.version,
                "versionSupported": True,
                "status": status,
                "target": args.atspi_chat,
                "bodyLogged": False,
            }, ensure_ascii=False))
            return 0
        if (
            args.atspi_image_send is not None
            or args.atspi_sticker_send is not None
            or args.atspi_voice_send is not None
        ):
            if not args.atspi_chat.strip():
                raise AtspiBridgeError("target_required", "媒体发送必须指定当前会话")
            if args.atspi_voice_send is not None:
                from .media import VoicePressSender

                media_result = VoicePressSender(atspi).send(
                    args.atspi_voice_send,
                    args.atspi_chat,
                )
            else:
                from .media import ImageClipboardSender

                media_result = ImageClipboardSender(atspi).send(
                    args.atspi_sticker_send or args.atspi_image_send,
                    args.atspi_chat,
                )
            print(json.dumps({
                "ok": media_result.get("status") == "submitted",
                "clientVersion": client.version,
                "versionSupported": True,
                "target": args.atspi_chat,
                "bodyLogged": False,
                **media_result,
            }, ensure_ascii=False))
            return 0 if media_result.get("status") == "submitted" else 3
        if args.atspi_send is not None or args.send is not None:
            text = args.atspi_send if args.atspi_send is not None else args.send
            result = atspi.send_text(
                str(text or ""),
                args.atspi_chat,
                dry_run=not args.confirm_send,
                resume_existing=args.resume_existing,
                submit_method=args.submit_method,
            )
            success = result.status in {"ready", "sent"}
            print(json.dumps({
                "ok": success,
                "clientVersion": client.version,
                "versionSupported": True,
                "status": result.status,
                "reason": result.reason,
                "target": result.target,
                "confirmed": bool(args.confirm_send),
                "submitMethod": args.submit_method,
                "bodyLogged": False,
            }, ensure_ascii=False))
            if result.status == "uncertain":
                return 3
            return 0 if success else 4
        state = atspi.inspect(args.atspi_chat)
        bridge_ready = bool(state.get("ok") and state.get("sendReady"))
        if args.self_check:
            result = {
                "ok": True,
                "versionSupported": True,
                "bridgeReady": bridge_ready,
                "supported": bridge_ready,
                "reason": state.get("reason") or ("ready" if bridge_ready else "bridge_not_ready"),
                "clientVersion": client.version,
                "atspi": state,
                "bodyLogged": False,
            }
            print(json.dumps(result, ensure_ascii=False))
            return 0 if bridge_ready else 3
        accounts = find_accounts(Path(args.db_root))
        pid = launch_wechat(client.executable) if args.launch else args.pid
        memory_keys = 0
        if args.memory_scan:
            from .settings import load_config, process_memory_disabled
            if process_memory_disabled(load_config()):
                raise RuntimeError("已禁用微信进程内存读取（如需临时启用请显式设置 WHALE_ALLOW_WECHAT_MEMORY_READ=1）")
            if not pid:
                raise RuntimeError("内存扫描需要 --pid，或与 --launch 一起使用")
            if not accounts:
                raise RuntimeError("没有找到微信账号目录")
            if args.launch and args.wait_seconds > 0:
                time.sleep(min(30.0, args.wait_seconds))
            memory_keys = len(scan_process_memory(
                pid,
                accounts[0],
                marker_only=os.environ.get("WHALE_MEMORY_SCAN_FULL") != "1",
            ))
        result = {
            "ok": True,
            "versionSupported": True,
            "bridgeReady": bridge_ready,
            "supported": bridge_ready,
            "clientVersion": client.version,
            "accounts": len(accounts),
            "dbRoot": args.db_root,
            **({"pid": pid} if pid else {}),
            **({"memoryKeys": memory_keys} if args.memory_scan else {}),
        }
        print(json.dumps(result, ensure_ascii=False))
        return 0
    except AtspiBridgeError as exc:
        print(json.dumps({
            "ok": False,
            "ready": False,
            "reason": exc.code,
            "error": str(exc),
            "bodyLogged": False,
        }, ensure_ascii=False))
        return 3
    except (VersionGateError, RuntimeError, OSError, ValueError) as exc:
        print(json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False))
        return 2


if __name__ == "__main__":
    sys.exit(main())
