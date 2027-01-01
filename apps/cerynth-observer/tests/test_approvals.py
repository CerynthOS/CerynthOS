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

    def test_valid_digest_with_hidden_arguments(self):
        self.row["action"]["args"] = {"private": "never-export"}
        data = json.dumps(
            {"action": self.row["action"], "session_id": A},
            sort_keys=True,
            separators=(",", ":"),
        )
        self.row["approval"]["digest"] = (
            "sha256:" + hashlib.sha256(data.encode()).hexdigest()
        )
        self.assertIn("changed", self.run_client())
        self.assertFalse(self.requests)
        self.assertIn("confirmed denial", self.run_client("deny"))

    def test_authority_rejects(self):
        self.reject = True
        self.assertIn("unconfirmed", self.run_client())
        self.assertEqual(len(self.requests), 1)


if __name__ == "__main__":
    unittest.main()
