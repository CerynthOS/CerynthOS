"""Exercise the same client used by QML on synthetic, private sockets."""

import hashlib
import json
import os
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

CLIENT = Path(sys.argv.pop(1)).resolve() if __name__ == "__main__" else None
A = "11111111-1111-4111-8111-111111111111"
B = "22222222-2222-4222-8222-222222222222"
SCHEMA = "cerynth.guard/v1alpha1"


def pending():
    action = {"kind": "fs.read", "target": "example.txt", "args": {}}
    data = json.dumps(
        {"action": action, "session_id": A}, sort_keys=True, separators=(",", ":")
    )
    info = {
        "approval_id": B,
        "digest": "sha256:" + hashlib.sha256(data.encode()).hexdigest(),
        "risk": "low",
        "expires_at": int(time.time()) + 90,
        "summary": "never-export",
    }
    return {"session_id": A, "action": action, "approval": info}


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        message = json.loads(self.rfile.readline(4096))
        self.wfile.write(json.dumps(self.server.reply(message)).encode() + b"\n")


@unittest.skipUnless(CLIENT, "Run the Guard test with a fixture driver path")
class Tests(unittest.TestCase):
    def serve(self, name, reply):
        path = self.root / name
        server = socketserver.UnixStreamServer(str(path), Handler)
        path.chmod(0o600)
        server.reply = reply
        self.addCleanup(server.server_close)
        worker = threading.Thread(target=server.serve_forever, args=(0.01,))
        worker.start()
        self.addCleanup(worker.join)
        self.addCleanup(server.shutdown)

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.row = pending()
        self.requests = []
        self.listing = [self.row]
        self.owner = os.getuid()
        self.change = False
        self.reject = False
        self.revoke = False
        self.wrong_risk = False
        self.grant_rows = []
        self.guard_sessions = []
        self.serve(
            "agentd.sock",
            lambda _: {
                "version": 1,
                "result": {
                    "Ok": [
                        {
                            "owner_uid": self.owner,
                            "id": A,
                            "spec": {"name": "Example"},
                            "state": "running",
                        }
                    ]
                },
            },
        )
        self.serve("guard.sock", self.guard)

    def guard(self, msg):
        if msg["op"] == "grants":
            return {"type": "grants", "grants": self.grant_rows}
        if msg["op"] == "sessions":
            return {"type": "sessions", "sessions": self.guard_sessions}
        if msg["op"] in ("revoke_grant", "pause_session", "resume_session"):
            self.requests.append(msg)
            if msg["op"] == "revoke_grant":
                return {"type": "ok"}
            return {"type": "paused", "sessions": [A], "processes": {}}
        if msg["op"] == "pending_approvals":
            result = json.loads(
                json.dumps({"type": "pending", "approvals": self.listing})
            )
            if self.revoke:
                self.owner += 1
            if self.change:
                self.row["action"]["target"] = "changed.txt"
            return result
        self.requests.append(msg)
        if self.reject:
            return {"type": "error", "message": "never-export"}
        if self.wrong_risk:
            self.row["approval"]["risk"] = "high"
        verdict = "allow" if msg["response"]["response"] == "approve" else "deny"
        return {
            "type": "decision",
            "decision": {
                "schema": SCHEMA,
                "session_id": A,
                "approval": self.row["approval"],
                "decision": verdict,
            },
        }

    def run_client(self, answer="approve"):
        result = subprocess.run(
            [CLIENT, self.root, answer], check=True, capture_output=True, timeout=12
        )
        self.assertNotIn(b"never-export", result.stdout + result.stderr)
        return result.stdout.decode()

    def test_once_and_deny(self):
        for choice in ["approve", "deny"]:
            self.requests.clear()
            output = self.run_client(choice)
            self.assertIn("Guard confirmed", output)
            self.assertEqual(
                self.requests,
                [
                    {
                        "op": "approve",
                        "response": {
                            "schema": SCHEMA,
                            "approval_id": B,
                            "digest": self.row["approval"]["digest"],
                            "response": choice,
                            "scope": "once",
                        },
                    }
                ],
            )

    def test_expired_and_altered(self):
        self.row["approval"]["expires_at"] = 1
        self.run_client()
        self.row["approval"]["expires_at"] = int(time.time()) + 60
        self.change = True
        self.run_client()
        self.assertFalse(self.requests)

    def test_duplicate_and_foreign(self):
        self.listing.append(self.row)
        self.run_client()
        self.listing.pop()
        self.owner += 1
        self.run_client()
        self.assertFalse(self.requests)

    def test_private_socket(self):
        (self.root / "guard.sock").chmod(0o666)
        self.run_client()
        self.assertFalse(self.requests)

    def test_malformed_and_hidden(self):
        self.row["action"]["args"] = {"private": "never-export"}
        self.run_client()
        self.row["approval"].pop("digest")
        self.run_client()
        self.assertFalse(self.requests)

    def test_duplicate_across_sessions(self):
        self.listing.append(dict(self.row, session_id=B))
        self.assertIn("invalid", self.run_client())
        self.assertFalse(self.requests)

    def test_ownership_lost_before_submit(self):
        self.revoke = True
        self.assertIn("changed", self.run_client())
        self.assertFalse(self.requests)

    def test_reply_must_match_preview(self):
        self.wrong_risk = True
        self.assertIn("unconfirmed", self.run_client())
        self.assertEqual(len(self.requests), 1)

    def test_refresh_cannot_replay(self):
        self.assertIn("0 Already submitted", self.run_client("refresh-after-submit"))
        self.assertEqual(len(self.requests), 1)

    def redigest(self):
        data = json.dumps(
            {"action": self.row["action"], "session_id": A},
            sort_keys=True,
            separators=(",", ":"),
            ensure_ascii=False,  # Guard and Qt hash raw UTF-8
        )
        self.row["approval"]["digest"] = (
            "sha256:" + hashlib.sha256(data.encode()).hexdigest()
        )

    def test_arguments_shown_in_full_can_be_approved(self):
        # Arguments that fit on screen are displayed verbatim, so the person
        # sees everything Guard will authorize (for example a git push).
        self.row["action"] = {
            "kind": "git.push",
            "target": "origin/main",
            "args": {"remote": "origin", "refspec": "never-export"},
        }
        self.redigest()
        self.assertIn("confirmed one-time", self.run_client())
        self.assertEqual(len(self.requests), 1)

    def test_oversized_arguments_cannot_be_approved(self):
        self.row["action"]["args"] = {"private": "never-export" * 400}
        self.redigest()
        self.assertIn("changed", self.run_client())
        self.assertFalse(self.requests)
        self.assertIn("confirmed denial", self.run_client("deny"))

    def test_disguised_target_cannot_be_approved(self):
        self.row["action"]["target"] = "safe\u202etxt.exe"
        self.redigest()
        self.assertIn("changed", self.run_client())
        self.assertFalse(self.requests)

    def test_scoped_approval_and_grant_controls(self):
        self.row["task_id"] = "task-7"
        self.grant_rows = [
            {
                "grant_id": B,
                "session_id": A,
                "kind": "fs.read",
                "target": "example.txt",
                "scope": "session",
                "expires_at": int(time.time()) + 60,
                "uses": 2,
            }
        ]
        self.guard_sessions = [{"session_id": A, "paused": {"since": 1}}]
        for scope in ["task", "session"]:
            self.requests.clear()
            self.assertIn(
                "approval for this " + scope, self.run_client("approve-" + scope)
            )
            self.assertEqual(self.requests[0]["response"]["scope"], scope)
        listing = self.run_client("list")
        self.assertIn("grants 1 paused 1", listing)
        self.requests.clear()
        self.assertIn("revoked", self.run_client("revoke"))
        self.assertIn("paused the session", self.run_client("pause:" + A))
        self.assertIn("resumed", self.run_client("resume:" + A))
        self.assertIn("no longer visible", self.run_client("pause:" + B))
        self.assertEqual(
            [r["op"] for r in self.requests],
            ["revoke_grant", "pause_session", "resume_session"],
        )

    def test_spawn_and_taskless_requests_stay_single_use(self):
        self.row["action"] = {"kind": "session.spawn", "target": "child", "args": {}}
        self.redigest()
        self.assertIn("changed", self.run_client("approve-session"))
        self.row["action"] = {"kind": "fs.read", "target": "example.txt", "args": {}}
        self.redigest()
        self.assertIn("changed", self.run_client("approve-task"))
        self.assertFalse(self.requests)

    def test_authority_rejects(self):
        self.reject = True
        self.assertIn("unconfirmed", self.run_client())
        self.assertEqual(len(self.requests), 1)


if __name__ == "__main__":
    unittest.main()
