"""Session control client against a private, synthetic agentd socket."""

import json
import os
import shutil
import socketserver
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path

DRIVER = Path(sys.argv.pop(1)).resolve() if __name__ == "__main__" else None
A = "11111111-1111-4111-8111-111111111111"


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        request = json.loads(self.rfile.readline(1 << 20))
        self.server.calls.append(request["operation"])
        result = self.server.reply(request["operation"])
        self.wfile.write(json.dumps({"version": 1, "result": result}).encode() + b"\n")


@unittest.skipUnless(DRIVER, "Run with the control-test driver path")
class Control(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.work = self.root / "work"
        self.work.mkdir()
        path = self.root / "agentd.sock"
        self.server = socketserver.UnixStreamServer(str(path), Handler)
        path.chmod(0o600)
        self.server.calls = []
        self.server.reply = self.reply
        self.output = "ready$ "
        self.errors = {}
        self.addCleanup(self.server.server_close)
        worker = threading.Thread(target=self.server.serve_forever, args=(0.02,))
        worker.start()
        self.addCleanup(worker.join)
        self.addCleanup(self.server.shutdown)

    def reply(self, op):
        kind = op["type"]
        if kind in self.errors:
            return {"Err": self.errors[kind]}
        if kind == "create":
            return {"Ok": {"id": A, "state": "created"}}
        if kind == "output":
            data = self.output.encode()[op["offset"] :]
            return {
                "Ok": {
                    "offset": op["offset"],
                    "next_offset": op["offset"] + len(data),
                    "text": data.decode(),
                }
            }
        if kind == "input":
            self.output += "\x1b[1m" + op["input"].replace("\n", "\r\n") + "\x1b[0m"
            return {"Ok": {"accepted": True}}
        return {"Ok": {"id": A}}

    def drive(self, *args):
        run = subprocess.run(
            [DRIVER, self.root, *map(str, args)],
            capture_output=True,
            timeout=30,
            check=True,
        )
        return run.stdout.decode()

    def types(self):
        return [c["type"] for c in self.server.calls]

    def test_launch_command_session(self):
        out = self.drive(
            "launch", "Shell", "generic_pty", self.work, "sh -c 'echo hi'", "", ""
        )
        self.assertIn("Started Shell", out)
        self.assertIn(f"session {A}", out)
        create, start = self.server.calls
        self.assertEqual(
            create,
            {
                "type": "create",
                "spec": {
                    "name": "Shell",
                    "harness": "generic_pty",
                    "workspace": str(self.work),
                    "model": {"name": "none"},
                    "runtime": {"budget": {"cpu_weight": 100, "timeout_seconds": 3600}},
                },
            },
        )
        self.assertEqual(start["type"], "start")
        self.assertEqual(start["id"], A)
        self.assertEqual(
            start["launch"],
            {"program": shutil.which("sh"), "args": ["-c", "echo hi"], "pty": True},
        )

    def test_command_quoting(self):
        self.drive(
            "launch",
            "q",
            "generic_pty",
            self.work,
            r"""sh -c "echo \"a b\"" 'c d' e\ f ''""",
            "",
            "",
        )
        self.assertEqual(
            self.server.calls[1]["launch"]["args"],
            ["-c", 'echo "a b"', "c d", "e f", ""],
        )

    def test_budget_fields(self):
        budget = json.dumps(
            {
                "priority": "high",
                "memoryMiB": "512",
                "cpuPercent": "150",
                "minutes": "90",
            }
        )
        self.drive("launch", "b", "generic_pty", self.work, "sh", "", "", budget)
        self.assertEqual(
            self.server.calls[0]["spec"]["runtime"]["budget"],
            {
                "cpu_weight": 400,
                "timeout_seconds": 5400,
                "memory_max_bytes": 512 << 20,
                "memory_high_bytes": (512 << 20) // 4 * 3,
                "cpu_quota_micros_per_second": 1500000,
            },
        )
        self.server.calls.clear()
        for bad in (
            {"memoryMiB": "12"},
            {"cpuPercent": "0"},
            {"minutes": "2000"},
            {"priority": "urgent"},
            {"memoryMiB": "lots"},
        ):
            out = self.drive(
                "launch", "b", "generic_pty", self.work, "sh", "", "", json.dumps(bad)
            )
            self.assertRegex(out, "must be|Choose a priority")
        self.assertEqual(self.server.calls, [])

    def test_launch_harness_session(self):
        out = self.drive(
            "launch", "Review", "opencode", self.work, "", "qwen3:8b", "Fix the tests"
        )
        self.assertIn("Started Review", out)
        self.assertEqual(self.types(), ["create", "harness_start"])
        self.assertEqual(self.server.calls[0]["spec"]["model"], {"name": "qwen3:8b"})
        self.assertEqual(self.server.calls[1]["input"], "Fix the tests")
        self.assertNotEqual(self.server.calls[1]["operation_id"], "")

    def test_invalid_launch_makes_no_call(self):
        cases = [
            ("", "generic_pty", self.work, "sh", "", ""),
            ("x", "unknown", self.work, "sh", "", ""),
            ("x", "generic_pty", "relative/dir", "sh", "", ""),
            ("x", "generic_pty", self.root / "missing", "sh", "", ""),
            ("x", "generic_pty", self.work, "", "", ""),
            ("x", "generic_pty", self.work, "no-such-program-cerynth", "", ""),
            ("x", "codex", self.work, "", "", "task"),
            ("x", "codex", self.work, "", "model", ""),
            ("bad\x07name", "generic_pty", self.work, "sh", "", ""),
            ("x", "generic_pty", self.work, "sh -c 'unclosed", "", ""),
        ]
        for case in cases:
            self.drive("launch", *case)
        self.assertEqual(self.server.calls, [])

    def test_daemon_errors_are_reported_plainly(self):
        self.errors["create"] = "workspace is outside\x1b[31m the allowed roots"
        out = self.drive("launch", "x", "generic_pty", self.work, "sh", "", "")
        self.assertIn(
            "Could not create the session: workspace is outside[31m the allowed roots",
            out,
        )
        self.assertNotIn("\x1b", out)
        self.errors = {"start": "guard denied the launch"}
        out = self.drive("launch", "x", "generic_pty", self.work, "sh", "", "")
        self.assertIn("Session created but not started: guard denied the launch", out)
        self.assertIn(f"session {A}", out)

    def test_stop_and_cleanup(self):
        self.assertIn("Stopped", self.drive("stop", A))
        self.assertIn("Cleaned up", self.drive("cleanup", A))
        self.assertEqual(
            self.server.calls, [{"type": "stop", "id": A}, {"type": "cleanup", "id": A}]
        )
        self.errors["stop"] = "session is terminal"
        self.assertIn("Stop failed: session is terminal", self.drive("stop", A))
        self.server.calls.clear()
        self.drive("stop", "../not-an-id")
        self.assertEqual(self.server.calls, [])

    def test_terminal_reads_incrementally_and_sends_lines(self):
        out = self.drive("terminal", A, "echo hi")
        status, _, text = out.partition("\n---\n")
        self.assertEqual(status, "Attached")
        self.assertIn("ready$ echo hi\n", text)
        self.assertNotIn("\x1b", text)
        self.assertNotIn("\r", text)
        inputs = [c for c in self.server.calls if c["type"] == "input"]
        self.assertEqual(inputs, [{"type": "input", "id": A, "input": "echo hi\n"}])
        offsets = [c["offset"] for c in self.server.calls if c["type"] == "output"]
        self.assertEqual(offsets, sorted(offsets))
        self.assertTrue(
            all(c["limit"] == 32768 for c in self.server.calls if c["type"] == "output")
        )

    def test_terminal_reports_unavailable_output(self):
        self.errors["output"] = "session has no output yet"
        out = self.drive("terminal", A, "x")
        self.assertTrue(out.startswith("Output unavailable: session has no output yet"))

    def test_unsafe_socket_is_refused(self):
        (self.root / "agentd.sock").chmod(0o666)
        self.assertIn("Stop failed", self.drive("stop", A))
        self.assertEqual(self.server.calls, [])

    def test_escape_sequences_are_removed(self):
        raw = "a\x1b[31mred\x1b[0m\r\nb\x1b]0;title\x07c\bd\x1b(Be\x1b[?2004h\x00f\x1b]8;;http://x\x1b\\link"
        run = subprocess.run(
            [DRIVER, "-", "plain"],
            input=raw.encode(),
            capture_output=True,
            check=True,
            timeout=5,
        )
        self.assertEqual(run.stdout.decode(), "ared\nbdeflink")


if __name__ == "__main__":
    os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
    unittest.main()
