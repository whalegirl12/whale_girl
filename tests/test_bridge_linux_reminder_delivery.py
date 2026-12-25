import sqlite3
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

from bridge_linux import daemon
from bridge_linux.ui_jobs import UiJobStore


class ReminderDeliveryTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="whale-linux-reminders-"))
        self.jobs = UiJobStore(self.root / "ui-jobs.json")
        self.target = SimpleNamespace(
            username="filehelper",
            stable_id="wechat:filehelper",
            title="文件传输助手",
        )
        self.catalog = mock.Mock()
        self.catalog.resolve_username.return_value = self.target
        self.navigator = mock.Mock()
        self.control = mock.Mock()
        self.control.auto_allowed.return_value = True
        self.account = SimpleNamespace(account="fixture-own-account")
        self.due = [{
            "id": "reminder-1",
            "wxid": "filehelper",
            "name": "文件传输助手",
            "chatType": "private",
            "delivery": "text",
            "text": "synthetic reminder",
        }]

    def run_delivery(self, *, read_messages=None):
        reader = read_messages or mock.Mock(return_value=[])
        with mock.patch.object(daemon, "_get", return_value={"items": self.due}), \
             mock.patch.object(daemon, "_post", return_value={"ok": True}) as post, \
             mock.patch.object(daemon, "read_messages", reader), \
             mock.patch.object(daemon, "refresh_account"), \
             mock.patch.object(daemon.time, "monotonic", side_effect=[0.0, 7.0]):
            changed = daemon.process_due_reminders(
                atspi=mock.Mock(),
                navigator=self.navigator,
                catalog=self.catalog,
                workdir=self.root,
                account=self.account,
                keys={},
                token="fixture-token",
                jobs=self.jobs,
                control=self.control,
            )
        acks = [
            call.args[1]
            for call in post.call_args_list
            if call.args[0] == "/api/reminders/ack"
        ]
        return changed, acks

    def test_revoked_plugin_after_navigation_never_submits(self):
        self.due[0]["kind"] = "plugin"
        with mock.patch.object(daemon, "_get", return_value={"items": self.due}), \
             mock.patch.object(daemon, "_post", side_effect=[{"ok": True}, {"ok": False}, {"ok": True}]), \
             mock.patch.object(daemon, "read_messages", return_value=[]), \
             mock.patch.object(daemon, "_send_reply") as send:
            daemon.process_due_reminders(atspi=mock.Mock(), navigator=self.navigator,
                catalog=self.catalog, workdir=self.root, account=self.account, keys={},
                token="fixture", jobs=self.jobs, control=self.control)
        self.navigator.select.assert_called_once()
        send.assert_not_called()
        self.assertEqual(self.terminal_job()["status"], "failed")

    def terminal_job(self):
        jobs = self.jobs.snapshot()["jobs"]
        self.assertEqual(len(jobs), 1)
        return jobs[0]

    def seed_job(self, status):
        job = self.jobs.create(
            target_id=self.target.stable_id,
            target_title=self.target.title,
            bubbles=["synthetic reminder"],
            baseline={"cursor": [0, 0, 0, ""], "messageKeys": []},
            idempotency_key="reminder:reminder-1",
        )
        self.jobs.claim(job["id"], "old-writer", ttl_seconds=300)
        self.jobs.mark_sending(job["id"], "old-writer", submit_method="atspi")
        self.jobs.complete(
            job["id"],
            "old-writer",
            status=status,
            reason="fixture",
        )
        return job

    def test_preflight_database_failure_is_acknowledged_without_pending_job(self):
        changed, acks = self.run_delivery(
            read_messages=mock.Mock(side_effect=sqlite3.OperationalError("database unavailable")),
        )

        self.assertTrue(changed)
        self.assertEqual(acks, [{
            "id": "reminder-1",
            "ok": False,
            "error": "OperationalError",
        }])
        self.assertEqual(self.jobs.snapshot()["jobs"], [])

    def test_navigation_failure_before_submit_finishes_job_as_failed(self):
        self.navigator.select.side_effect = OSError("target window unavailable")

        changed, acks = self.run_delivery()

        self.assertTrue(changed)
        self.assertEqual(self.terminal_job()["status"], "failed")
        self.assertEqual(acks[0]["ok"], False)
        self.assertNotIn("uncertain", acks[0])

    def test_known_not_sent_result_finishes_job_as_failed(self):
        with mock.patch.object(daemon, "_send_reply", return_value="not_sent"):
            changed, acks = self.run_delivery()

        self.assertTrue(changed)
        self.assertEqual(self.terminal_job()["status"], "failed")
        self.assertEqual(acks, [{
            "id": "reminder-1",
            "ok": False,
            "error": "not_sent",
        }])

    def test_confirmed_database_readback_acknowledges_success(self):
        evidence = {
            "status": "confirmed",
            "reason": "new_self_message",
            "matchedMessageIds": ["fixture-message"],
            "bodyLogged": False,
        }
        with mock.patch.object(daemon, "_send_reply", return_value="sent"), \
             mock.patch.object(daemon, "confirm_send", return_value=evidence):
            changed, acks = self.run_delivery()

        self.assertTrue(changed)
        self.assertEqual(self.terminal_job()["status"], "confirmed")
        self.assertEqual(acks, [{"id": "reminder-1", "ok": True, "error": ""}])

    def test_exception_after_submit_boundary_finishes_job_uncertain(self):
        with mock.patch.object(daemon, "_send_reply", side_effect=OSError("submit result lost")):
            changed, acks = self.run_delivery()

        self.assertTrue(changed)
        self.assertEqual(self.terminal_job()["status"], "uncertain")
        self.assertEqual(acks, [{
            "id": "reminder-1",
            "ok": False,
            "uncertain": True,
            "error": "OSError",
        }])

    def test_existing_uncertain_job_is_acknowledged_without_resend(self):
        self.seed_job("uncertain")

        with mock.patch.object(daemon, "_send_reply") as send:
            changed, acks = self.run_delivery()

        self.assertTrue(changed)
        send.assert_not_called()
        self.assertEqual(acks, [{
            "id": "reminder-1",
            "ok": False,
            "uncertain": True,
            "error": "fixture",
        }])

    def test_existing_confirmed_job_repairs_missing_ack_without_resend(self):
        self.seed_job("confirmed")

        with mock.patch.object(daemon, "_send_reply") as send:
            changed, acks = self.run_delivery()

        self.assertTrue(changed)
        send.assert_not_called()
        self.assertEqual(acks, [{"id": "reminder-1", "ok": True, "error": ""}])

    def test_live_foreign_claim_is_left_untouched_until_its_lease_expires(self):
        job = self.jobs.create(
            target_id=self.target.stable_id,
            target_title=self.target.title,
            bubbles=["synthetic reminder"],
            baseline={"cursor": [0, 0, 0, ""], "messageKeys": []},
            idempotency_key="reminder:reminder-1",
        )
        self.jobs.claim(job["id"], "live-writer", ttl_seconds=300)

        with mock.patch.object(daemon, "_send_reply") as send:
            changed, acks = self.run_delivery()

        self.assertFalse(changed)
        send.assert_not_called()
        self.assertEqual(acks, [])
        self.assertEqual(self.terminal_job()["status"], "claimed")

    def test_expired_existing_sending_job_becomes_uncertain_not_retried(self):
        job = self.seed_job("uncertain")
        state = self.jobs._load()
        state["jobs"][job["id"]]["status"] = "sending"
        state["jobs"][job["id"]]["owner"] = "old-writer"
        state["jobs"][job["id"]]["claimExpiresAt"] = time.time() - 1
        from bridge_linux.state_store import write_json
        write_json(self.jobs.path, state)

        with mock.patch.object(daemon, "_send_reply") as send:
            changed, acks = self.run_delivery()

        self.assertTrue(changed)
        send.assert_not_called()
        self.assertEqual(self.terminal_job()["status"], "uncertain")
        self.assertTrue(acks[0]["uncertain"])


if __name__ == "__main__":
    unittest.main()
