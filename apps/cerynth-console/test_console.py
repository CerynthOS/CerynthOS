"""End-to-end test: a real cerynth-guardd behind the Cerynth Console.

Exercises the console's security checks and the Guard spawn-approval flow
over real sockets:  parent registered → child registration returns an
approval → approved through the console → child registers once.

    GUARDD=target/debug/cerynth-guardd GUARD_EXEC=target/debug/cerynth-guard-exec \
        python3 -m unittest apps/cerynth-console/test_console.py -v
"""

import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
TARGET = Path(os.environ.get("CARGO_TARGET_DIR", ROOT / "target"))
GUARDD = Path(os.environ.get("GUARDD", TARGET / "debug/cerynth-guardd"))
GUARD_EXEC = Path(os.environ.get("GUARD_EXEC", TARGET / "debug/cerynth-guard-exec"))
TOKEN = "test-token-" + uuid.uuid4().hex


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@unittest.skipUnless(GUARDD.exists() and GUARD_EXEC.exists(), "build cerynth-guardd and cerynth-guard-exec first")
class ConsoleEndToEnd(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        t = Path(cls.tmp.name)
        (t / "run").mkdir(mode=0o700)
        (t / "state").mkdir(mode=0o700)
        cls.workspace = t / "workspace"
        cls.workspace.mkdir()
        cfg = t / "guard.toml"
        cfg.write_text(f'runtime_dir = "{t / "run"}"\nstate_dir = "{t / "state"}"\n'
                       f'guard_exec = "{GUARD_EXEC}"\napproval_ttl_secs = 120\n')
        cls.guard_sock = t / "run/guard.sock"
        cls.guardd = subprocess.Popen([str(GUARDD), "serve", str(cfg)],
                                      stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        cls.port = free_port()
        cls.console = subprocess.Popen(
            [sys.executable, str(HERE / "cerynth_console.py"), "--port", str(cls.port),
             "--guard-socket", str(cls.guard_sock), "--agentd-dir", str(t / "no-agentd"),
             "--cerynthd-socket", str(t / "no-cerynthd.sock"), "--run-dir", str(t / "no-run"),
             "--token", TOKEN],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        deadline = time.time() + 15
        while time.time() < deadline:
            if cls.guard_sock.exists():
                try:
                    with socket.create_connection(("127.0.0.1", cls.port), timeout=0.5):
                        break
                except OSError:
                    pass
            if cls.guardd.poll() is not None:
                raise RuntimeError("guardd exited: " + cls.guardd.stderr.read().decode())
            time.sleep(0.1)
        else:
            raise RuntimeError("guardd or console did not start")

    @classmethod
    def tearDownClass(cls):
        for p in (cls.console, cls.guardd):
            p.terminate()
            p.wait(timeout=10)
        cls.tmp.cleanup()

    def call(self, path, body=None, token=TOKEN, host=None):
        req = urllib.request.Request(
            f"http://127.0.0.1:{self.port}{path}",
            data=None if body is None else json.dumps(body).encode(),
            headers={"X-Cerynth-Token": token, "Content-Type": "application/json",
                     **({"Host": host} if host else {})},
            method="GET" if body is None else "POST")
        try:
            with urllib.request.urlopen(req, timeout=20) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read() or b"{}")

    def registration(self, sid, parent=None, caps=(), spawn_approval=None):
        reg = {"session_id": sid, "mode": "managed", "workspace": str(self.workspace),
               "capabilities": list(caps), "harness": "console-test"}
        if parent:
            reg["parent_session_id"] = parent
        if spawn_approval:
            reg["spawn_approval"] = spawn_approval
        return {"op": "register_session", "registration": reg}

    def test_rejects_missing_token_and_foreign_host(self):
        self.assertEqual(self.call("/api/overview", token="wrong")[0], 401)
        self.assertEqual(self.call("/api/overview", host="evil.example:80")[0], 403)
        self.assertEqual(self.call("/api/guard", {"op": "status"}, token="")[0], 401)

    def test_overview_reports_each_subsystem(self):
        status, o = self.call("/api/overview")
        self.assertEqual(status, 200)
        self.assertTrue(o["guard"]["ok"], o["guard"])
        self.assertFalse(o["cerynthd"]["ok"])  # not running in this test: reported, not fatal
        self.assertFalse(o["agentd_sessions"]["ok"])

    def test_spawn_approval_through_console(self):
        events = []
        stop = threading.Event()

        def listen():
            with urllib.request.urlopen(
                    f"http://127.0.0.1:{self.port}/api/guard/events?t={TOKEN}", timeout=30) as r:
                for raw in r:
                    if raw.startswith(b"data: "):
                        events.append(json.loads(raw[6:]))
                    if stop.is_set():
                        return
        threading.Thread(target=listen, daemon=True).start()
        time.sleep(0.5)

        parent, child = str(uuid.uuid4()), str(uuid.uuid4())
        spawn = {"kind": "session.spawn", "target": "child", "mode": "approval", "limit": 1}
        self.assertEqual(self.call("/api/guard", self.registration(parent, caps=[spawn]))[1]["type"], "ok")

        status, r = self.call("/api/guard", self.registration(child, parent=parent))
        self.assertEqual(r["type"], "decision", r)
        self.assertEqual(r["decision"]["decision"], "approval_required")
        approval = r["decision"]["approval"]

        pending = [p for p in self.call("/api/guard", {"op": "pending_approvals"})[1]["approvals"]
                   if p["session_id"] == parent]
        self.assertEqual([p["approval"]["approval_id"] for p in pending], [approval["approval_id"]])
        self.assertEqual(pending[0]["action"]["kind"], "session.spawn")

        # A tampered digest is refused.
        bad = self.call("/api/guard", {"op": "approve", "response": {
            "schema": "cerynth.guard/v1alpha1", "approval_id": approval["approval_id"],
            "digest": "sha256:" + "0" * 64, "response": "approve"}})[1]
        self.assertEqual(bad["type"], "error", bad)

        ok = self.call("/api/guard", {"op": "approve", "response": {
            "schema": "cerynth.guard/v1alpha1", "approval_id": approval["approval_id"],
            "digest": approval["digest"], "response": "approve", "responder": "test"}})[1]
        self.assertEqual(ok["decision"]["decision"], "allow", ok)

        r = self.call("/api/guard", self.registration(child, parent=parent,
                                                       spawn_approval=approval["approval_id"]))[1]
        self.assertEqual(r["type"], "ok", r)
        status = self.call("/api/guard", {"op": "status"})[1]
        self.assertGreaterEqual(status["sessions"], 2)

        audit = self.call("/api/guard", {"op": "verify_audit"})[1]
        self.assertEqual(audit["type"], "audit", audit)
        self.assertGreater(audit["records"], 3)

        time.sleep(0.5)
        stop.set()
        kinds = [e.get("event", {}).get("type") for e in events if e.get("type") == "event"]
        self.assertIn("guard.approval.requested", kinds)
        self.assertIn("guard.approval.resolved", kinds)
        self.assertIn("guard.session.registered", kinds)

    def test_guard_controls_as_the_ui_sends_them(self):
        g = lambda body: self.call("/api/guard", body)[1]
        sid = str(uuid.uuid4())
        caps = [{"kind": "net.egress", "target": "*.example.org:443", "mode": "approval"}]
        self.assertEqual(g(self.registration(sid, caps=caps))["type"], "ok")
        req = lambda target: {"schema": "cerynth.guard/v1alpha1", "request_id": str(uuid.uuid4()),
                              "session_id": sid, "action": {"kind": "net.egress", "target": target, "args": {}},
                              "context": {"origin": "user"}}
        # Explain: plain-language answer, nothing queued.
        e = g({"op": "explain", "request": req("a.example.org:443")})
        self.assertEqual(e["explanation"]["decision"], "approval_required", e)
        self.assertFalse([p for p in g({"op": "pending_approvals"})["approvals"] if p["session_id"] == sid])
        # Session-scoped approval with a narrowed target creates a revocable grant.
        d = g({"op": "decide", "request": req("a.example.org:443")})["decision"]
        pend = [p for p in g({"op": "pending_approvals"})["approvals"] if p["session_id"] == sid][0]
        self.assertTrue(pend["grantable"])
        r = g({"op": "approve", "response": {"schema": "cerynth.guard/v1alpha1",
              "approval_id": d["approval"]["approval_id"], "digest": d["approval"]["digest"],
              "response": "approve", "responder": "cerynth-console", "scope": "session",
              "grant_target": "a.example.org:443", "grant_ttl_secs": 600}})
        self.assertEqual(r["decision"]["decision"], "allow", r)
        grants = g({"op": "grants"})["grants"]
        self.assertEqual([(x["session_id"], x["target"]) for x in grants], [(sid, "a.example.org:443")])
        self.assertEqual(g({"op": "decide", "request": req("a.example.org:443")})["decision"]["decision"], "allow")
        self.assertEqual(g({"op": "revoke_grant", "grant_id": grants[0]["grant_id"]})["type"], "ok")
        self.assertEqual(g({"op": "decide", "request": req("a.example.org:443")})["decision"]["decision"],
                         "approval_required")
        # Pause and resume.
        r = g({"op": "pause_session", "session_id": sid, "reason": "console test"})
        self.assertEqual(r["type"], "paused", r)
        view = [s for s in g({"op": "sessions"})["sessions"] if s["session_id"] == sid][0]
        self.assertEqual(view["paused"]["reason"], "console test")
        self.assertEqual(g({"op": "decide", "request": req("a.example.org:443")})["decision"]["reason"],
                         "session_paused")
        self.assertEqual(g({"op": "resume_session", "session_id": sid})["type"], "paused")
        self.assertNotIn("paused", [s for s in g({"op": "sessions"})["sessions"] if s["session_id"] == sid][0])
        # Credentials: listing works without a vault; unknown names are errors.
        self.assertEqual(g({"op": "credentials"})["credentials"], [])
        self.assertEqual(g({"op": "revoke_credential", "name": "nope"})["type"], "error")
        self.assertEqual(g({"op": "reload_credentials"})["type"], "ok")
        self.assertEqual(g({"op": "end_session", "session_id": sid})["type"], "ok")


if __name__ == "__main__":
    unittest.main()
