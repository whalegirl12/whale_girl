import io
import json
import os
import sys
import time
import unittest
from pathlib import Path
from unittest import mock

from bridge_linux import daemon


ROOT = Path(__file__).resolve().parents[1]
ARTIFACTS = ROOT / "artifacts" / "bridge-linux-tests"


class FakeResponse:
    status = 200

    def __init__(self, payload):
        self.payload = payload

    def read(self):
        return json.dumps(self.payload).encode("utf-8")

    def __enter__(self):
        return self

    def __exit__(self, *_args):
        return False


class FakeOpener:
    def __init__(self, response):
        self.response = response
        self.request = None

    def open(self, request, timeout):
        self.request = request
        return self.response


class BridgeLinuxHeartbeatTests(unittest.TestCase):
    def test_heartbeat_reports_detected_system_ffmpeg(self):
        with mock.patch.object(daemon, "image_ffmpeg", return_value="/usr/bin/ffmpeg") as which, \
             mock.patch.object(daemon, "_post", return_value={"ok": True}) as post:
            daemon._heartbeat(
                None,
                123,
                token="fixture",
                atspi_ready=False,
                db_ready=False,
                state_code="database_unavailable",
            )
        which.assert_called_once_with()
        self.assertTrue(post.call_args.args[1]["ffmpeg"])

    def test_heartbeat_reports_missing_ffmpeg(self):
        with mock.patch.object(daemon, "image_ffmpeg", return_value=None), \
             mock.patch.object(daemon, "_post", return_value={"ok": True}) as post:
            daemon._heartbeat(
                None,
                123,
                token="fixture",
                atspi_ready=False,
                db_ready=False,
                state_code="database_unavailable",
            )
        self.assertFalse(post.call_args.args[1]["ffmpeg"])


@unittest.skipUnless(sys.platform == "linux", "requires Linux file permissions")
class BridgeLinuxDaemonTests(unittest.TestCase):
    def test_supervised_bridge_waits_for_actual_login_before_key_scan(self):
        from bridge_linux.login import LoginSnapshot
        with mock.patch.object(sys, 'argv', ['bridge_linux', '--supervised']), \
             mock.patch('bridge_linux.login.login_status', return_value=LoginSnapshot('awaiting_phone', 'phone')):
            self.assertTrue(daemon.supervised_login_pending())
        with mock.patch.object(sys, 'argv', ['bridge_linux', '--supervised']), \
             mock.patch('bridge_linux.login.login_status', return_value=LoginSnapshot('logged_in', 'ready')):
            self.assertFalse(daemon.supervised_login_pending())

    def test_standalone_reader_does_not_require_supervisor_login_probe(self):
        with mock.patch.object(sys, 'argv', ['bridge_linux']), \
             mock.patch('bridge_linux.login.login_status') as probe:
            self.assertFalse(daemon.supervised_login_pending())
            probe.assert_not_called()

    def test_accessibility_diagnostics_do_not_claim_inbound_listener(self):
        with mock.patch.object(daemon, '_post', return_value={'ok': True}) as post:
            daemon._heartbeat(None, 123, token='fixture', atspi_ready=True,
                              db_ready=False, state_code='memory_permission_denied')
        body = post.call_args.args[1]
        self.assertTrue(body['uia'])
        self.assertFalse(body['listener'])
        self.assertEqual(body['account_why'], 'memory_permission_denied')

    def test_database_listener_is_reported_without_current_chat(self):
        with mock.patch.object(daemon, '_post', return_value={'ok': True}) as post:
            daemon._heartbeat(None, 123, token='fixture', atspi_ready=False,
                              db_ready=True, state_code='database_ready')
        self.assertTrue(post.call_args.args[1]['listener'])

    def test_first_accessibility_snapshot_is_baseline_only(self):
        planned, entry, reset = daemon.plan_accessibility_messages(None, "文件传输助手", ("old",))
        self.assertEqual(planned, [])
        self.assertTrue(reset)
        self.assertEqual(entry["next_seq"], 1)
        self.assertEqual(len(entry["tail"]), 1)

    def test_repeated_accessibility_text_advances_by_one_suffix_item(self):
        _, entry, _ = daemon.plan_accessibility_messages(None, "文件传输助手", ("same",))
        planned, _next, reset = daemon.plan_accessibility_messages(entry, "文件传输助手", ("same", "same"))
        self.assertFalse(reset)
        self.assertEqual(len(planned), 1)
        self.assertEqual(planned[0]["text"], "same")

    def test_no_overlap_rebaselines_instead_of_replaying(self):
        _, entry, _ = daemon.plan_accessibility_messages(None, "文件传输助手", ("a", "b"))
        planned, next_entry, reset = daemon.plan_accessibility_messages(entry, "文件传输助手", ("c", "d"))
        self.assertTrue(reset)
        self.assertEqual(planned, [])
        self.assertEqual(len(next_entry["tail"]), 2)

    def test_db_cursor_compares_shard_after_integer_fields(self):
        entry = {"order": [10, 20, 30], "shard": "a"}
        self.assertFalse(daemon._db_has_newer(entry, {
            "sort_seq": 10, "create_time": 20, "local_id": 30, "shard": "a",
        }))
        self.assertTrue(daemon._db_has_newer(entry, {
            "sort_seq": 10, "create_time": 20, "local_id": 30, "shard": "b",
        }))

    def test_database_filters_self_non_text_and_system_senders(self):
        self.assertTrue(daemon.database_message_actionable({
            "type": "文本", "sender_username": "peer",
        }, "self"))
        self.assertFalse(daemon.database_message_actionable({
            "type": "文本", "sender_username": "self",
        }, "self"))
        self.assertFalse(daemon.database_message_actionable({
            "type": "图片", "sender_username": "peer",
        }, "self"))
        self.assertFalse(daemon.database_message_actionable({
            "type": "文本", "sender_username": "gh_system",
        }, "self"))

    def test_mixed_old_history_never_rolls_back_db_cursor(self):
        entry = {"order": [10, 100, 10], "shard": "message_1.db"}
        stale_self = {
            "type": "文本", "sender_username": "self",
            "sort_seq": 9, "create_time": 90, "local_id": 9, "shard": "message_0.db",
        }
        self.assertEqual(daemon.database_message_decision(entry, stale_self, "self"), "stale")
        self.assertEqual(entry["order"], [10, 100, 10], "旧消息不得倒退游标")

        new_system = {
            "type": "图片", "sender_username": "peer",
            "sort_seq": 11, "create_time": 110, "local_id": 11, "shard": "message_1.db",
        }
        self.assertEqual(daemon.database_message_decision(entry, new_system, "self"), "skip")
        state = {"db": {daemon._safe_label("peer"): entry}}
        daemon._commit_db_entry(state, "peer", new_system)
        entry = daemon._db_entry(state, "peer")
        self.assertEqual(entry["order"], [11, 110, 11])

        old_actionable = {
            "type": "文本", "sender_username": "peer",
            "sort_seq": 10, "create_time": 100, "local_id": 10, "shard": "message_1.db",
        }
        self.assertEqual(daemon.database_message_decision(entry, old_actionable, "self"), "stale")

    def test_pending_reply_is_not_consumed_while_send_is_disabled(self):
        self.assertEqual(daemon.pending_reply_decision(("target", {"reply": "x"}), False), "defer")
        self.assertEqual(daemon.pending_reply_decision(None, False), "commit")
        self.assertEqual(daemon.pending_reply_decision(("target", {"reply": "x"}), True), "send")

    def test_filehelper_is_owned_by_only_one_receive_source(self):
        self.assertTrue(daemon.db_chat_owned_by_atspi("filehelper", True))
        self.assertFalse(daemon.db_chat_owned_by_atspi("filehelper", False))
        self.assertFalse(daemon.db_chat_owned_by_atspi("peer", True))

    def test_reply_sender_uses_auto_only_after_pipeline_allows_send(self):
        sender = mock.Mock()
        sender.send_text.return_value = mock.Mock(status="sent")
        self.assertEqual(
            daemon._send_reply(sender, "文件传输助手", {"reply": "x", "bubbles": ["x"]}),
            "sent",
        )
        _, kwargs = sender.send_text.call_args
        self.assertEqual(kwargs["submit_method"], "auto")

    def test_partial_bubble_failure_is_uncertain_not_replayed(self):
        sender = mock.Mock()
        sender.send_text.side_effect = [
            mock.Mock(status="sent"),
            mock.Mock(status="not_sent"),
        ]
        self.assertEqual(
            daemon._send_reply(
                sender,
                "文件传输助手",
                {"reply": "ab", "bubbles": ["a", "b"]},
            ),
            "uncertain",
        )

    def test_kernel_post_carries_token_and_local_bridge_marker(self):
        opener = FakeOpener(FakeResponse({"ok": True}))
        with mock.patch.object(daemon, "kernel_base_url", return_value="http://127.0.0.1:9999"), \
             mock.patch.object(daemon.urllib.request, "build_opener", return_value=opener):
            result = daemon._post("/webhook/wechat", {"text": "x"}, token="secret")
        self.assertEqual(result, {"ok": True})
        headers = {key.lower(): value for key, value in opener.request.header_items()}
        self.assertEqual(headers["x-bot-token"], "secret")
        self.assertEqual(headers["x-whale-bridge"], "1")
        self.assertTrue(json.loads(opener.request.data.decode("utf-8"))["local"])

    def test_kernel_http_failures_keep_status_and_safe_path(self):
        code, api_path = daemon.failure_diagnostic(
            daemon.KernelHttpError(403, "/api/bridge/heartbeat")
        )
        self.assertEqual(code, "http_403")
        self.assertEqual(api_path, "/api/bridge/heartbeat")

    def test_non_http_failures_keep_stable_error_code_without_message(self):
        class BridgeFailure(RuntimeError):
            code = "outbox_invalid"

        code, api_path = daemon.failure_diagnostic(BridgeFailure("secret text"))
        self.assertEqual(code, "outbox_invalid")
        self.assertEqual(api_path, "")
        self.assertNotIn("secret", code)

    def test_state_file_is_private_and_atomic(self):
        work = ARTIFACTS / f"state-{time.time_ns()}"
        work.mkdir(parents=True)
        path = work / "state.json"
        daemon.write_state({"version": 2, "db": {}, "atspi": {}}, path)
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)

    def test_state_replace_does_not_follow_existing_symlink(self):
        work = ARTIFACTS / f"state-symlink-{time.time_ns()}"
        work.mkdir(parents=True)
        victim = work / "victim.json"
        victim.write_text("untouched", "utf-8")
        target = work / "state.json"
        target.symlink_to(victim)
        daemon.write_state({"version": 2, "db": {}, "atspi": {}}, target)
        self.assertEqual(victim.read_text("utf-8"), "untouched")
        self.assertFalse(target.is_symlink())
        self.assertEqual(target.stat().st_mode & 0o777, 0o600)

    def test_outbox_round_trip_is_private_and_keeps_pending_reply(self):
        work = ARTIFACTS / f"outbox-{time.time_ns()}"
        work.mkdir(parents=True)
        path = work / "outbox.json"
        outbox = daemon.load_outbox(path)
        key = daemon.put_outbox(
            outbox,
            source="db",
            msg_id="peer:message_0.db:7",
            target="文件传输助手",
            result={"reply": "answer", "bubbles": ["answer"]},
        )
        daemon.write_outbox(outbox, path)
        loaded = daemon.load_outbox(path)
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(loaded["items"][key]["status"], "pending")
        self.assertEqual(loaded["items"][key]["reply"]["bubbles"], ["answer"])

    def test_uncertain_outbox_survives_reload_and_is_never_auto_retried(self):
        work = ARTIFACTS / f"outbox-uncertain-{time.time_ns()}"
        work.mkdir(parents=True)
        path = work / "outbox.json"
        outbox = daemon.load_outbox(path)
        key = daemon.put_outbox(
            outbox,
            source="db",
            msg_id="m1",
            target="文件传输助手",
            result={"reply": "x"},
            status="uncertain",
        )
        daemon.write_outbox(outbox, path)
        loaded = daemon.load_outbox(path)
        self.assertEqual(daemon.outbox_record_decision(loaded["items"][key], True), "blocked")
        self.assertEqual(daemon.outbox_record_decision(loaded["items"][key], False), "blocked")

    def test_pending_outbox_defers_when_send_disabled_and_confirmed_never_resends(self):
        pending = {"status": "pending"}
        confirmed = {"status": "confirmed"}
        sending = {"status": "sending"}
        self.assertEqual(daemon.outbox_record_decision(pending, False), "defer")
        self.assertEqual(daemon.outbox_record_decision(pending, True), "send")
        self.assertEqual(daemon.outbox_record_decision(confirmed, True), "confirmed")
        self.assertEqual(daemon.outbox_record_decision(confirmed, False), "confirmed")
        self.assertEqual(daemon.outbox_record_decision(sending, True), "blocked")

    def test_corrupt_outbox_fails_closed(self):
        work = ARTIFACTS / f"outbox-corrupt-{time.time_ns()}"
        work.mkdir(parents=True)
        path = work / "outbox.json"
        path.write_text("{not-json", "utf-8")
        with self.assertRaises(RuntimeError):
            daemon.load_outbox(path)

    def test_configured_account_must_match_process_opened_database(self):
        from bridge_linux.db import Account

        accounts = [Account(Path("/data"), "wxid_a_1234"), Account(Path("/data"), "wxid_b_5678")]
        config = {"wechat": {"account": "wxid_a_1234"}}
        with mock.patch.object(daemon, "_active_accounts", return_value=[accounts[1]]):
            self.assertIsNone(daemon.select_account_for_process(accounts, config, 123))

    def test_configured_db_dir_is_used_verbatim(self):
        work = ARTIFACTS / f"db-root-{time.time_ns()}"
        work.mkdir(parents=True)
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("WHALE_WECHAT_DB_DIR", None)
            self.assertEqual(
                daemon.configured_db_root({"wechat": {"dbDir": str(work)}}),
                work,
            )

    def test_unconfigured_multi_account_without_process_proof_is_refused(self):
        from bridge_linux.db import Account

        accounts = [Account(Path("/data"), "wxid_a_1234"), Account(Path("/data"), "wxid_b_5678")]
        with mock.patch.object(daemon, "_active_accounts", return_value=[]):
            self.assertIsNone(daemon.select_account_for_process(accounts, {}, 123))


if __name__ == "__main__":
    unittest.main()
