"""Smoke the built Observer against a temporary real agentd, without starting a workload."""

import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class SyntheticModel(BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        body = (
            json.dumps(
                {
                    "model": "fixture",
                    "message": {"role": "assistant", "content": "4"},
                    "done": True,
                    "eval_count": 1,
                    "prompt_eval_count": 4,
                    "total_duration": 1000000,
                    "eval_duration": 500000,
                }
            ).encode()
            + b"\n"
        )
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def simulate(inference, session):
    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tools"))
    from inference_runtime_smoke import rpc

    with ThreadingHTTPServer(("127.0.0.1", 0), SyntheticModel) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            endpoint = {
                "kind": "ollama",
                "id": "local",
                "url": f"http://127.0.0.1:{server.server_port}",
            }
            rpc(inference, True, {"type": "configure", "endpoint": endpoint})
            grant = rpc(
                inference,
                True,
                {
                    "type": "register",
                    "grant": {
                        "session_id": session,
                        "endpoint_id": "local",
                        "trust_domain": "fixture",
                        "allowed_models": ["fixture"],
                        "concurrency_limits": [["session:" + session, 1]],
                        "max_priority": 0,
                    },
                },
            )
            rpc(
                inference,
                False,
                {
                    "session_id": session,
                    "token": grant["token"],
                    "model": "fixture",
                    "prompt": "public fixture 2+2",
                    "max_output_tokens": 4,
                    "priority": 0,
                },
            )
            rpc(
                inference,
                True,
                {
                    "type": "pressure",
                    "sample": {
                        "version": 1,
                        "observed_at_ms": int(time.time() * 1000),
                        "available_memory_bytes": 8 * 1024**3,
                        "memory_some_avg10": 0.0,
                        "memory_full_avg10": 0.0,
                        "cpu_some_avg10": 0.0,
                        "io_full_avg10": 0.0,
                    },
                },
            )
            return grant["token"]
        except (OSError, RuntimeError, ValueError, KeyError):
            raise RuntimeError("Synthetic inference operation failed") from None
        finally:
            server.shutdown()
            thread.join()


def create(state, workspace):
    spec = {
        "name": "Example <b>plain text</b>",
        "harness": "generic_pty",
        "workspace": str(workspace),
        "model": {"name": "none"},
        "runtime": {"budget": {"timeout_seconds": 10}},
    }
    request = {"version": 1, "operation": {"type": "create", "spec": spec}}
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as stream:
        stream.settimeout(4)
        stream.connect(str(state / "agentd.sock"))
        stream.sendall(json.dumps(request).encode() + b"\n")
        response = json.loads(stream.makefile("rb").readline(4194305))
        return response["result"]["Ok"]["id"]


def smoke(binary, agent, coordinator):
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        state = root / "agent"
        workspace = root / "work"
        workspace.mkdir()
        env = {"HOME": directory, "XDG_RUNTIME_DIR": directory, "PATH": os.defpath}
        daemon = subprocess.Popen(
            [agent, "--directory", state, "serve"],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )
        inference = root / "inference"
        service = None
        try:
            service = subprocess.Popen(
                [coordinator, "--directory", inference, "serve"],
                env=env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE,
            )
            deadline = time.monotonic() + 8
            while not (
                (state / "agentd.sock").exists()
                and (inference / "control.sock").exists()
            ):
                if (
                    daemon.poll() is not None
                    or service.poll() is not None
                    or time.monotonic() > deadline
                ):
                    raise RuntimeError("Isolated daemon did not become ready")
                time.sleep(0.04)
            ids = [create(state, workspace) for _ in range(2)]
            value = simulate(inference, ids[1])
            snapshot = root / "view.json"
            capture = root / "screen.png"
            run = subprocess.run(
                [
                    binary,
                    "--agent-directory",
                    state,
                    "--inference-directory",
                    inference,
                    "--select-session",
                    ids[1],
                    "--compare-session",
                    ids[0],
                    "--frame-metrics",
                    root / "frames.json",
                    "--snapshot-json",
                    snapshot,
                    "--capture",
                    capture,
                    "--exit-after-ms",
                    "2600",
                ],
                timeout=15,
                check=True,
                capture_output=True,
            )
            assert not any(
                word in run.stderr
                for word in (
                    b"TypeError",
                    b"ReferenceError",
                    b"Binding loop",
                    b"Unable to assign",
                )
            )
            view = json.loads(snapshot.read_bytes())
            assert not view["stale"], view.get("agentError")
            assert {s["id"] for s in view["sessions"]} == set(ids)
            assert all(s["state"] == "created" for s in view["sessions"])
            assert directory not in snapshot.read_text()
            assert value not in snapshot.read_text()
            assert "public fixture" not in snapshot.read_text()
            assert view["metrics"]["samples"]
            assert view["inference"]["active_requests"] == 0
            assert view["inference"]["admission_pressure"]["version"] == 1
            assert len(view["agents"]) == 2
            assert {e["session_id"] for e in view["events"]} == set(ids)
            assert all(e.get("category") == "session" for e in view["events"])
            metrics = json.loads((root / "frames.json").read_text())
            for artifact in (snapshot, capture, root / "frames.json"):
                assert artifact.stat().st_mode & 0o077 == 0
            intervals = sorted(metrics["frame_intervals_ms"])
            if intervals:
                print(
                    "Synthetic repaint intervals, frames and p95 ms",
                    metrics["frames"],
                    round(intervals[int(len(intervals) * 0.95)], 2),
                )
            assert capture.read_bytes().startswith(b"\x89PNG")
            print(
                "Real daemon smoke passed with two synthetic sessions and a rendered window"
            )
        finally:
            if service is not None:
                service.terminate()
                try:
                    service.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    service.kill()
                    service.wait()
                service.stderr.close()
            daemon.terminate()
            try:
                daemon.wait(timeout=4)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait()
            daemon.stderr.close()


if __name__ == "__main__":
    smoke(*(Path(p).resolve() for p in sys.argv[1:]))
