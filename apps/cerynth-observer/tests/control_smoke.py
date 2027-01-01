"""A real temporary agentd: launch, terminal round trip, stop and cleanup
through the desktop's session controller. No model or network is used."""

import json
import os
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def call(state, operation):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as stream:
        stream.settimeout(5)
        stream.connect(str(state / "agentd.sock"))
        stream.sendall(
            json.dumps({"version": 1, "operation": operation}).encode() + b"\n"
        )
        return json.loads(stream.makefile("rb").readline(4194305))["result"]


def smoke(driver, agent):
    # Short path: Unix socket names are limited to 108 bytes.
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="cx-") as directory:
        root = Path(directory)
        state = root / "a"
        work = root / "w"
        work.mkdir()
        env = {"HOME": directory, "XDG_RUNTIME_DIR": directory, "PATH": os.defpath}
        daemon = subprocess.Popen(
            [agent, "--directory", state, "serve"],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )
        try:
            deadline = time.monotonic() + 8
            while not (state / "agentd.sock").exists():
                if daemon.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("agentd unavailable")
                time.sleep(0.05)

            def drive(*args):
                return subprocess.run(
                    [driver, state, *map(str, args)],
                    capture_output=True,
                    timeout=40,
                    check=True,
                ).stdout.decode()

            budget = json.dumps(
                {"priority": "high", "memoryMiB": "512", "minutes": "30"}
            )
            out = drive(
                "launch", "Desktop shell", "generic_pty", work, "sh -i", "", "", budget
            )
            assert "Started Desktop shell" in out, out
            session = next(
                line.split()[1]
                for line in out.splitlines()
                if line.startswith("session ")
            )
            record = call(state, {"type": "status", "id": session})["Ok"]
            assert record["state"] == "running", record["state"]
            applied = record["spec"]["runtime"]["budget"]
            assert applied["cpu_weight"] == 400, applied
            assert applied["memory_max_bytes"] == 512 << 20, applied
            assert applied["timeout_seconds"] == 1800, applied
            terminal = drive("terminal", session, "echo desk-$((6*7))")
            assert "desk-42" in terminal, terminal
            assert "\x1b" not in terminal
            assert "Stopped" in drive("stop", session)
            record = call(state, {"type": "status", "id": session})["Ok"]
            assert record["state"] == "cancelled", record["state"]
            assert "Cleaned up" in drive("cleanup", session)
            refused = drive("stop", session)
            assert refused.startswith("Stop failed:"), refused
            print(
                "Real agentd passed desktop launch with a budget ("
                + record["boundary"]
                + "), terminal round trip, "
                "stop, cleanup and a refused second stop"
            )
        finally:
            daemon.terminate()
            try:
                daemon.wait(timeout=4)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait()
            daemon.stderr.close()


if __name__ == "__main__":
    smoke(*(Path(p).resolve() for p in sys.argv[1:]))
