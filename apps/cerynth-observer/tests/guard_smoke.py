"""Two real temporary daemons, a synthetic approval, no workload or egress."""

import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

from runtime_smoke import create

SCHEMA = "cerynth.guard/v1alpha1"


def send(path, **payload):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as stream:
        stream.settimeout(5)
        stream.connect(str(path))
        stream.sendall(json.dumps(payload).encode() + b"\n")
        return json.loads(stream.makefile("rb").readline(4194305))


def smoke(client, agent, guard):
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        state = root / "runtime"
        work = root / "work"
        work.mkdir()
        config = root / "fixture.toml"
        config.write_text(
            f'runtime_dir = "{state}"\nstate_dir = "{root / "guard"}"\n'
            "audit_journald = false\npersist_sessions = false\n"
        )
        env = {"HOME": directory, "XDG_RUNTIME_DIR": directory, "PATH": os.defpath}
        processes = []
        control = state / "guard.sock"
        try:
            for command, path in [
                ([agent, "--directory", state, "serve"], state / "agentd.sock"),
                ([guard, "serve", config], control),
            ]:
                daemon = subprocess.Popen(
                    command, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE
                )
                processes.append(daemon)
                timeout = time.monotonic() + 8
                while not path.exists():
                    if daemon.poll() is not None or time.monotonic() > timeout:
                        raise RuntimeError(path.name + " unavailable")
                    time.sleep(0.05)
            session = create(state, work)
            action = {"kind": "net.egress", "target": "example.invalid"}
            registration = {
                "session_id": session,
                "mode": "managed",
                "workspace": str(work),
                "capabilities": [dict(action, mode="approval")],
            }
            result = send(control, op="register_session", registration=registration)
            assert result["type"] != "error", result.get("reason")
            for choice in ("approve", "deny"):
                request = {
                    "schema": SCHEMA,
                    "request_id": str(uuid.uuid4()),
                    "session_id": session,
                    "action": dict(action, args={}),
                    "context": {},
                }
                reply = send(control, op="decide", request=request)
                assert reply["type"] == "decision", reply.get("reason")
                decision = reply["decision"]
                assert "approval" in decision, decision.get("reason")
                info = decision["approval"]
                output = subprocess.run(
                    [client, state, choice], capture_output=True, timeout=12, check=True
                )
                assert b"Guard confirmed" in output.stdout, output.stdout
                response = {
                    "schema": SCHEMA,
                    "approval_id": info["approval_id"],
                    "digest": info["digest"],
                    "response": choice,
                    "scope": "once",
                }
                again = send(control, op="approve", response=response)
                assert again["type"] == "error", again["type"]
            # A changed digest must fail in the actual authority, regardless of UI validation.
            request["request_id"] = str(uuid.uuid4())
            info = send(control, op="decide", request=request)["decision"]["approval"]
            response.update(
                approval_id=info["approval_id"],
                digest="sha256:" + "0" * 64,
                response="approve",
            )
            assert send(control, op="approve", response=response)["type"] == "error"

            def decide():
                request["request_id"] = str(uuid.uuid4())
                return send(control, op="decide", request=request)["decision"]

            def drive(mode):
                return subprocess.run(
                    [client, state, mode], capture_output=True, timeout=12, check=True
                ).stdout.decode()

            # A session-scoped approval becomes a standing grant in Guard itself.
            assert "approval" in decide()
            assert "approval for this session" in drive("approve-session")
            granted = decide()
            assert granted["decision"] == "allow" and "approval" not in granted, granted
            assert "grants 1" in drive("list")
            assert "revoked" in drive("revoke")
            assert "approval" in decide(), "revoked grant still applied"
            # Pause withdraws the session's authority; resume restores it.
            assert "paused the session" in drive("pause:" + session)
            assert "paused 1" in drive("list")
            assert decide()["decision"] == "deny"
            assert "resumed" in drive("resume:" + session)
            assert "approval" in decide()
            print(
                "Guard and agentd passed approve, deny, replay, digest rejection, "
                "session grant, revoke, pause and resume"
            )
        finally:
            for daemon in reversed(processes):
                daemon.terminate()
                try:
                    daemon.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    daemon.kill()
                    daemon.wait()
                daemon.stderr.close()


if __name__ == "__main__":
    smoke(*(Path(p).resolve() for p in sys.argv[1:]))
