"""Exercise the native client against a private, synthetic owner service."""

import json
import os
import socketserver
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path

BINARY = Path(sys.argv.pop(1)).resolve() if __name__ == "__main__" else None
A = "11111111-1111-4111-8111-111111111111"
B = "22222222-2222-4222-8222-222222222222"


def session(key=A, **fields):
    return dict(
        {
            "id": key,
            "owner_uid": os.getuid(),
            "state": "running",
            "boundary": "process_group",
            "created_at_ms": 10,
            "updated_at_ms": 20,
            "spec": {
                "name": "Example <b>agent</b>",
                "harness": "generic_pty",
                "workspace": "never-export",
                "runtime": {},
            },
        },
        **fields,
    )


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        request = json.loads(self.rfile.readline(8192))
        op = request["operation"]
        self.server.calls.append(op)
        value = self.server.reply(op)
        response = {"version": 1, "result": {"Ok": value}}
        if isinstance(value, dict) and "__error__" in value:
            response = {"version": 1, "result": {"Err": value["__error__"]}}
        data = value if isinstance(value, bytes) else json.dumps(response).encode()
        try:
            self.wfile.write(data + b"\n")
        except (BrokenPipeError, ConnectionResetError):
            pass


@unittest.skipUnless(BINARY, "Run the native client test with a binary path")
class Observer(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.path = self.root / "agentd.sock"
        self.server = socketserver.UnixStreamServer(str(self.path), Handler)
        self.path.chmod(0o600)
        self.server.calls = []
        self.export_number = 0
        self.rows = [session()]
        self.responses = {
            "events": {"events": [], "last_sequence": 0, "oldest_sequence": 0},
            "resource_view": {},
            "gpu_jobs": {"devices": {}, "jobs": {}},
            "resource_accounting": {},
            "models": [],
            "adapters": [],
        }
        self.server.reply = self.reply
        self.addCleanup(self.server.server_close)
        thread = threading.Thread(target=self.server.serve_forever, args=(0.03,))
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(self.server.shutdown)

    def reply(self, op):
        return self.rows if op["type"] == "list" else self.responses[op["type"]]

    def observe(self, selected="", duration=1100, peer=""):
        self.export_number += 1
        dest = self.root / f"snapshot-{self.export_number}.json"
        command = [
            BINARY,
            "--agent-directory",
            self.root,
            "--inference-directory",
            self.root,
            "--exit-after-ms",
            str(duration),
            "--snapshot-json",
            dest,
        ]
        if peer:
            command.extend(["--compare-session", peer])
        if selected:
            command.extend(["--select-session", selected])
        run = subprocess.run(command, capture_output=True, timeout=12, check=True)
        for diagnostic in (
            b"TypeError",
            b"ReferenceError",
            b"Unable to assign",
            b"Binding loop",
        ):
            self.assertNotIn(diagnostic, run.stderr)
        self.assertEqual(dest.stat().st_mode & 0o077, 0)
        return json.loads(dest.read_text())

    def test_model_and_harness_catalog(self):
        self.responses["models"] = [
            {"name": "qwen3:8b", "size": 5200000000, "digest": "never-export"},
            {"name": "token: never-export", "size": 1},
        ]
        self.responses["adapters"] = [
            {"kind": "generic_pty", "name": "generic-pty", "capabilities": ["launch"]},
            {
                "name": "codex",
                "installed": True,
                "version": "1.2.3",
                "authentication": "logged_in",
                "path": "/home/x/never-export",
            },
        ]
        view = self.observe(duration=2600)
        self.assertEqual(view["models"][0], {"name": "qwen3:8b", "size": 5200000000})
        self.assertEqual(view["models"][1]["name"], "[redacted]")
        self.assertEqual(view["adapters"][0]["name"], "generic-pty")
        self.assertTrue(view["adapters"][0]["installed"])
        self.assertEqual(view["adapters"][1]["version"], "1.2.3")
        self.assertNotIn("never-export", json.dumps(view))
        types = [c["type"] for c in self.server.calls]
        # Refreshed every 2 s, but the catalog only on a 30 s cadence.
        self.assertGreaterEqual(types.count("list"), 2)
        self.assertEqual(types.count("models"), 1)
        self.assertEqual(types.count("adapters"), 1)

    def test_model_backend_error_is_shown(self):
        self.responses["models"] = {"__error__": "cannot reach Ollama endpoint"}
        view = self.observe()
        self.assertEqual(view["modelsError"], "cannot reach Ollama endpoint")
        self.assertNotIn("models", view)
        self.assertFalse(view["stale"])

    def test_owner_list(self):
        self.rows += [
            session(B, owner_uid=os.getuid() + 1),
            session("../outside"),
            {},
            session(),
        ]
        view = self.observe(B)
        self.assertFalse(view["stale"])
        self.assertEqual([s["id"] for s in view["sessions"]], [A])
        self.assertNotIn("never-export", json.dumps(view))
        self.assertNotIn(B, json.dumps(self.server.calls))
        self.assertTrue(view["incompleteSessions"])

    def test_unsafe_socket(self):
        self.path.chmod(0o666)
        self.assertTrue(self.observe()["stale"])
        self.assertFalse(self.server.calls)

    def test_malformed_list(self):
        self.rows = {"unexpected": []}
        self.assertTrue(self.observe()["stale"])
        self.assertEqual(self.server.calls, [{"type": "list"}])

    def test_removed_session(self):
        def changing(op):
            if op["type"] == "list" and self.server.calls.count(op) > 1:
                return [session(B)]
            return self.reply(op)

        self.responses["resource_accounting"] = {"memory_current_bytes": 512}
        self.server.reply = changing
        view = self.observe(A, 2700)
        self.assertEqual(view["sessions"][0]["id"], B)
        self.assertNotIn("accounting", view)
        self.assertNotIn(A, json.dumps(view))
        self.assertEqual(
            sum(c["type"] == "resource_accounting" for c in self.server.calls), 1
        )

    def test_filtered_event_payload(self):
        source = {
            "schema_version": 1,
            "event_id": B,
            "trace_id": A,
            "sequence": 1,
            "timestamp_ms": 100,
            "session_id": A,
            "category": "resource",
            "name": "memory_update",
            "attributes": {"source": "harness_report", "private_note": "never-export"},
        }
        self.responses["events"] = {
            "events": [
                source,
                source,
                dict(source, sequence=2, session_id=B),
                dict(source, sequence=3, schema_version=9),
                {},
                dict(source, sequence=4, name="<img src=x>"),
            ],
            "last_sequence": 4,
            "oldest_sequence": 1,
        }
        view = self.observe(A)
        self.assertFalse(view["stale"])
        self.assertEqual([item["name"] for item in view["events"]], ["memory_update"])
        self.assertTrue(view["eventsPartial"])
        self.assertNotIn("never-export", json.dumps(view))
        self.assertEqual(view["events"][0]["attributes"]["source"], "harness_report")

    def test_protocol_failure(self):
        self.rows = b'{"version":2,"result":{"Ok":[]}}'
        self.assertTrue(self.observe()["stale"])

    def test_frame_limit(self):
        self.rows = b" " * (4 * 1024 * 1024 + 1)
        self.assertTrue(self.observe()["stale"])

    def test_no_event_retention_after_removal(self):
        def change(op):
            if op["type"] == "list" and self.server.calls.count(op) > 1:
                return []
            return self.reply(op)

        self.server.reply = change
        event = {
            "schema_version": 1,
            "event_id": B,
            "trace_id": A,
            "sequence": 1,
            "timestamp_ms": 0,
            "session_id": A,
            "category": "session",
            "name": "created",
            "attributes": {"source": "runtime"},
        }
        self.responses["events"] = {
            "events": [event],
            "last_sequence": 1,
            "oldest_sequence": 1,
        }
        view = self.observe(A, 2800)
        self.assertEqual(view["events"], [])
        self.assertNotIn(A, json.dumps(view))

    def test_event_order_and_limits(self):
        import uuid

        records = [
            {
                "event_id": str(uuid.UUID(int=i)),
                "trace_id": A,
                "session_id": A,
                "sequence": i,
                "timestamp_ms": i,
                "schema_version": 1,
                "name": "created",
                "category": "session",
                "extra": 42,
            }
            for i in range(1, 601)
        ]
        self.responses["events"] = {
            "events": records[::-1],
            "last_sequence": 600,
            "oldest_sequence": 1,
        }
        view = self.observe(A)
        self.assertEqual([v["sequence"] for v in view["events"]], list(range(89, 601)))
        self.assertTrue(view["eventsPartial"])
        self.assertNotIn("extra", view["events"][0])
        self.assertEqual(view["events"][0]["attributes"]["source"], "unknown")

    def test_contract_round_trip(self):
        from jsonschema import Draft202012Validator

        event = {
            "event_id": A,
            "trace_id": B,
            "session_id": A,
            "sequence": 3,
            "schema_version": 1,
            "name": "created",
            "category": "session",
            "timestamp_ms": 0,
        }
        self.responses["events"] = {
            "events": [event],
            "last_sequence": 3,
            "oldest_sequence": 3,
        }
        self.responses["resource_accounting"] = {
            "memory_current_bytes": 0,
            "memory_peak_bytes": -1,
            "tasks_current": "2",
            "cpu_stat": {"usage_usec": 3},
            "control_group": "never-export",
        }
        view = self.observe(A)
        self.assertEqual(view["events"][0]["name"], "event_retention_gap")
        self.assertNotIn("never-export", json.dumps(view))
        self.assertEqual(
            view["accounting"],
            {
                "schema_version": 1,
                "memory_current_bytes": 0,
                "cpu_stat": {"usage_usec": 3},
            },
        )
        for name, payload in [
            ("event", view["events"][1]),
            ("telemetry", view["accounting"]),
        ]:
            path = Path(__file__).parents[1] / "schemas" / (name + "-v1.schema.json")
            schema = json.loads(path.read_text())
            Draft202012Validator.check_schema(schema)
            validator = Draft202012Validator(schema)
            validator.validate(json.loads(json.dumps(payload)))
            for bad in [{}, dict(payload, schema_version=2), dict(payload, unknown=1)]:
                self.assertFalse(validator.is_valid(bad))

    def test_oversized_inventory(self):
        self.rows = [session()] * 4097
        self.assertTrue(self.observe()["stale"])
        self.assertEqual(len(self.server.calls), 1)

    def test_ownership_change(self):
        def change(op):
            if op["type"] == "list" and self.server.calls.count(op) > 1:
                return [session(A, owner_uid=os.getuid() + 1), session(B)]
            return self.reply(op)

        self.server.reply = change
        view = self.observe(A, 2650)
        self.assertTrue(view["incompleteSessions"])
        self.assertNotIn(A, json.dumps(view))
        self.assertEqual(view["sessions"][0]["id"], B)

    def test_concurrent_sessions_and_redaction(self):
        import uuid

        self.rows = [session(str(uuid.UUID(int=i))) for i in range(1, 400)]
        self.rows.append(
            session(A, spec={"name": "unsafe\u202ehidden", "harness": "generic_pty"})
        )
        view = self.observe(A)
        self.assertEqual(len(view["sessions"]), 400)
        self.assertEqual(view["sessions"][-1]["spec"]["name"], "[redacted]")
        self.assertTrue(view["eventsPartial"])
        ids = [c["id"] for c in self.server.calls if c["type"] == "events"]
        self.assertIn(A, ids)
        self.assertLessEqual(len(ids), 9)

    def test_resource_privacy_and_zero(self):
        self.responses["resource_view"] = {
            "hierarchy_enabled": False,
            "raw": "never-export",
        }
        self.responses["gpu_jobs"] = {
            "devices": {
                "x": {
                    "name": "Example",
                    "total_bytes": 10,
                    "used_bytes": 0,
                    "utilization_percent": 101,
                    "driver": "never-export",
                }
            },
            "jobs": {
                "one": {
                    "request": {"session_id": A, "memory_bytes": 0, "priority": -2},
                    "state": "queued",
                },
                "two": {"request": {"session_id": B}, "state": "never-export"},
            },
        }
        self.responses["resource_accounting"] = {
            "memory_current_bytes": 0,
            "memory_max_bytes": 2**55,
            "cpu_stat": {"usage_usec": 2500000},
            "tasks_current": 0,
        }
        view = self.observe(A)
        self.assertEqual(view["jobs"][0]["request"]["priority"], -2)
        self.assertEqual(
            view["devices"], [{"name": "Example", "total_bytes": 10, "used_bytes": 0}]
        )
        self.assertEqual(view["accounting"]["tasks_current"], 0)
        self.assertNotIn("memory_max_bytes", view["accounting"])
        self.assertNotIn("never-export", json.dumps(view))

    def test_reconnect(self):
        def disconnect(op):
            if op["type"] == "list" and self.server.calls.count(op) == 1:
                return b"{broken"
            return self.reply(op)

        self.server.reply = disconnect
        view = self.observe("", 2750)
        self.assertFalse(view["stale"])
        self.assertEqual(view["sessions"][0]["id"], A)

    def test_accounting_denied(self):
        self.responses["resource_accounting"] = (
            b'{"version":1,"result":{"Err":"never-export"}}'
        )
        self.responses["gpu_jobs"] = b'{"version":1,"result":{"Err":"never-export"}}'
        view = self.observe(A)
        self.assertFalse(view["stale"])
        self.assertTrue(view["accountingUnavailable"])
        self.assertTrue(view["gpuUnavailable"])
        self.assertNotIn("never-export", json.dumps(view))

    def test_agent_relationships(self):
        import uuid

        missing = str(uuid.UUID(int=99))

        def node(key, parent):
            item = session(key)
            item["spec"]["runtime"] = (
                {"parent_id": parent} if parent is not None else {}
            )
            return item

        self.rows = [
            node(A, B),
            node(B, A),
            node(str(uuid.UUID(int=3)), missing),
            node(str(uuid.UUID(int=4)), 4),
            session(missing, owner_uid=os.getuid() + 1),
        ]
        view = self.observe()
        self.assertNotIn(missing, json.dumps(view))
        tree = view["agents"]
        self.assertEqual(len(tree), 4)
        self.assertEqual(sum(t["missing"] for t in tree), 2)
        self.assertEqual(sum(t["cycle"] for t in tree), 2)
        self.assertEqual(len({t["id"] for t in tree}), 4)
        self.rows = [
            node(str(uuid.UUID(int=i)), str(uuid.UUID(int=i - 1)) if i > 1 else None)
            for i in range(1, 1501)
        ]
        tree = self.observe()["agents"]
        self.assertEqual(len(tree), 1500)
        self.assertEqual(tree[-1]["depth"], 1499)
        self.assertFalse(any(t["cycle"] or t["missing"] for t in tree))

    def test_compare(self):
        self.rows = [session(A), session(B)]
        self.rows[1]["spec"]["runtime"] = {
            "budget": {"gpu_memory_bytes": 0, "memory_max_bytes": 300}
        }

        def accounting(op):
            if op["type"] == "resource_accounting":
                return {
                    "memory_current_bytes": 0 if op["id"] == A else 150,
                    "memory_max_bytes": 100 if op["id"] == A else 200,
                }
            return self.reply(op)

        self.server.reply = accounting
        view = self.observe(A, peer=B)
        self.assertEqual(view["accounting"]["memory_current_bytes"], 0)
        self.assertEqual(view["peerAccounting"]["memory_current_bytes"], 150)
        self.assertEqual(view["peerAccounting"]["memory_max_bytes"], 200)
        self.assertEqual(view["sessions"][1]["budget"]["memory_max_bytes"], 300)
        self.assertEqual(view["sessions"][1]["budget"]["gpu_memory_bytes"], 0)
        self.rows[1]["owner_uid"] += 1
        self.server.calls.clear()
        self.assertNotIn("peerAccounting", self.observe(A, peer=B))
        self.assertNotIn(B, json.dumps(self.server.calls))

    def test_export_rejects_symlink(self):
        original = self.root / "original"
        original.write_text("preserve")
        link = self.root / "link"
        link.symlink_to(original)
        for flag in ["--snapshot-json", "--capture", "--frame-metrics"]:
            run = subprocess.run(
                [
                    BINARY,
                    "--agent-directory",
                    self.root,
                    "--inference-directory",
                    self.root,
                    "--exit-after-ms",
                    "1050",
                    flag,
                    link,
                ],
                timeout=10,
                check=False,
                capture_output=True,
            )
            self.assertIn(run.returncode, [3, 4])
            self.assertEqual(original.read_text(), "preserve")
            self.assertTrue(link.is_symlink())

    def test_guard_disallows_exports(self):
        dest = self.root / "out"
        run = subprocess.run(
            [
                BINARY,
                "--guard-directory",
                self.root,
                "--snapshot-json",
                dest,
                "--exit-after-ms",
                "1050",
            ],
            timeout=10,
            check=False,
            capture_output=True,
        )
        self.assertEqual(run.returncode, 2)
        self.assertFalse(dest.exists())

    def test_sensitive_labels(self):
        import uuid

        names = [
            "name@example.invalid",
            "example://invalid",
            "secret=hidden",
            "modified\nname",
            "x" * 257,
            "authorization: hidden",
            "api-key hidden",
        ]
        self.rows = [
            session(str(uuid.UUID(int=i + 1)), spec={"name": name, "harness": "pty"})
            for i, name in enumerate(names)
        ]
        view = self.observe()
        self.assertEqual(
            [s["spec"]["name"] for s in view["sessions"]], ["[redacted]"] * len(names)
        )

    def test_daemon_directory_defaults_and_prototype_isolation(self):
        env = dict(
            os.environ,
            XDG_STATE_HOME=str(self.root),
            CERYNTH_AGENT_DIR=str(self.root),
            CERYNTH_INFERENCE_DIR=str(self.root),
        )
        command = [BINARY, "--exit-after-ms", "1050"]
        subprocess.run(
            [*command, "--prototype"],
            env=env,
            check=True,
            capture_output=True,
            timeout=10,
        )
        self.assertFalse(self.server.calls)
        subprocess.run(command, env=env, check=True, capture_output=True, timeout=10)
        self.assertIn({"type": "list"}, self.server.calls)
        self.server.calls.clear()
        subprocess.run(
            [*command, "--agent-directory", self.root / "missing"],
            env=env,
            check=True,
            capture_output=True,
            timeout=10,
        )
        self.assertFalse(self.server.calls)
        del env["CERYNTH_AGENT_DIR"]
        state = self.root / "cerynth" / "agentd"
        state.mkdir(parents=True, mode=0o700)
        self.path.rename(state / "agentd.sock")
        subprocess.run(command, env=env, check=True, capture_output=True, timeout=10)
        self.assertIn({"type": "list"}, self.server.calls)

    def test_relative_directory_and_permissions(self):
        command = [
            BINARY,
            "--agent-directory",
            ".",
            "--inference-directory",
            ".",
            "--exit-after-ms",
            "1050",
        ]
        subprocess.run(
            command, cwd=self.root, check=True, capture_output=True, timeout=10
        )
        self.assertIn({"type": "list"}, self.server.calls)
        self.server.calls.clear()
        self.root.chmod(0o755)
        subprocess.run(
            command, cwd=self.root, check=True, capture_output=True, timeout=10
        )
        self.assertFalse(self.server.calls)

    def test_invalid_options_fail_before_connect(self):
        for options in [
            ["--select-session", "../outside"],
            ["--compare-session", B],
            ["--select-session", A, "--compare-session", A],
            ["--snapshot-json", self.root / "out"],
            ["--prototype", "--capture", self.root / "out", "--exit-after-ms", "1100"],
            [
                "--guard-directory",
                self.root,
                "--frame-metrics",
                self.root / "out",
                "--exit-after-ms",
                "1100",
            ],
        ]:
            result = subprocess.run(
                [BINARY, "--agent-directory", self.root, *options],
                check=False,
                capture_output=True,
                timeout=5,
            )
            self.assertEqual(result.returncode, 2)
        self.assertFalse(self.server.calls)
        self.assertFalse((self.root / "out").exists())

    def test_private_noclobber_export(self):
        existing = self.root / "original"
        existing.write_text("preserve")
        public = self.root / "public"
        public.mkdir()
        public.chmod(0o755)
        link = self.root / "alias"
        link.symlink_to(self.root, target_is_directory=True)
        for dest in [existing, public / "out", link / "out"]:
            run = subprocess.run(
                [
                    BINARY,
                    "--agent-directory",
                    self.root,
                    "--inference-directory",
                    self.root,
                    "--exit-after-ms",
                    "1050",
                    "--snapshot-json",
                    dest,
                ],
                check=False,
                capture_output=True,
                timeout=10,
            )
            self.assertEqual(run.returncode, 3)
        self.assertEqual(existing.read_text(), "preserve")
        self.assertFalse((self.root / "out").exists())
        self.assertFalse((public / "out").exists())
        self.assertFalse(list(self.root.glob(".observer-*")))

    def test_conflicting_owners(self):
        self.rows += [session(A, owner_uid=os.getuid() + 1), session(B)]
        view = self.observe(A)
        self.assertEqual([r["id"] for r in view["sessions"]], [B])
        self.assertNotIn(A, json.dumps(self.server.calls))
        self.assertTrue(view["incompleteSessions"])

    def test_optional_data_fails_closed(self):
        self.rows.append(session(B))
        self.responses["gpu_jobs"] = {"jobs": []}

        def wrong(op):
            if op["type"] == "resource_accounting":
                if op["id"] == A:
                    return {"session_id": B, "memory_current_bytes": 123}
                return {"schema_version": 9, "memory_current_bytes": 456}
            return self.reply(op)

        self.server.reply = wrong
        view = self.observe(A, peer=B)
        self.assertFalse(view["stale"])
        self.assertTrue(view["gpuUnavailable"])
        self.assertTrue(view["accountingUnavailable"])
        self.assertTrue(view["peerUnavailable"])
        self.assertNotIn("accounting", view)
        self.assertNotIn("peerAccounting", view)

    def test_revoked_events_are_isolated(self):
        self.rows.append(session(B))

        def revoked(op):
            if op["type"] != "events":
                return self.reply(op)
            if op["after"] and op["id"] == A:
                return b'{"version":1,"result":{"Err":"never-export"}}'
            event = {
                "event_id": op["id"],
                "trace_id": op["id"],
                "session_id": op["id"],
                "sequence": 1,
                "schema_version": 1,
                "category": "session",
                "name": "created",
                "timestamp_ms": 10,
            }
            return {"events": [] if op["after"] else [event], "last_sequence": 1}

        self.server.reply = revoked
        view = self.observe(A, 2700)
        self.assertFalse(view["stale"])
        self.assertTrue(view["eventsPartial"])
        self.assertEqual(view["cursors"], {B: 1})
        self.assertEqual([e["session_id"] for e in view["events"]], [B])
        self.assertNotIn("never-export", json.dumps(view))

    def test_denial_clears_caches(self):
        def revoke(op):
            if op["type"] == "list" and self.server.calls.count(op) > 1:
                return b'{"version":1,"result":{"Err":"never-export"}}'
            return self.reply(op)

        self.server.reply = revoke
        view = self.observe(A, 2800)
        self.assertTrue(view["stale"])
        self.assertFalse(view["sessions"])
        self.assertNotIn(A, json.dumps(view))
        self.assertNotIn("never-export", json.dumps(view))


if __name__ == "__main__":
    unittest.main()
