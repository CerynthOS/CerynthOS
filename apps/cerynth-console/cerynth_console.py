#!/usr/bin/env python3
"""Cerynth Console: a barebones, purely functional local web UI for testing.

It is a trusted client of the local daemons (the same trust as running
cerynthctl / cerynth-guardctl / cerynth-agentd by hand) and serves one page:

  * cerynthd     status, profile, adaptation (Unix socket, newline JSON)
  * guardd       status, pending approvals, approve/deny, audit, live events
  * agentd       sessions, status, events, output, stop/cancel, raw operations
  * /run/cerynth scheduler.json, policy.json, boot marker (read only)

Security: binds to loopback only, checks the Host header (DNS rebinding) and
requires a random per-run token on every API call (sent in a header, which a
cross-site page cannot set without a CORS preflight that this server never
answers). Open the printed URL; the token travels in the URL fragment, which
browsers never send to servers or in Referer headers.

Standard library only:  python3 apps/cerynth-console/cerynth_console.py
"""

from __future__ import annotations

import argparse
import hmac
import ipaddress
import json
import os
import secrets
import socket
import sys
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
MAX_BODY = 256 * 1024
MAX_REPLY = 8 * 1024 * 1024


def first_existing(*paths: Path | None) -> Path | None:
    for p in paths:
        if p and p.exists():
            return p
    return next((p for p in paths if p), None)


def default_paths() -> dict[str, Path | None]:
    home = Path.home()
    runtime = Path(os.environ["XDG_RUNTIME_DIR"]) if os.environ.get("XDG_RUNTIME_DIR") else None
    state = Path(os.environ.get("XDG_STATE_HOME", home / ".local/state"))
    return {
        "guard": first_existing(
            Path(os.environ["CERYNTH_GUARD_SOCKET"]) if os.environ.get("CERYNTH_GUARD_SOCKET") else None,
            runtime / "cerynth-guard/guard.sock" if runtime else None,
            Path("/run/cerynth-guard/guard.sock"),
        ),
        "agentd": first_existing(
            Path(os.environ["CERYNTH_AGENTD_DIR"]) if os.environ.get("CERYNTH_AGENTD_DIR") else None,
            state / "cerynth/agentd",
        ),
        "cerynthd": Path(os.environ.get("CERYNTH_SOCKET", "/run/cerynth/cerynthd.sock")),
        "run": Path(os.environ.get("CERYNTH_RUN_DIR", "/run/cerynth")),
    }


class DaemonError(Exception):
    pass


def unix_lines(path: Path, payload: dict, timeout: float = 15.0) -> dict:
    """Send one newline-JSON request, read one newline-JSON reply."""
    if not path or not path.exists():
        raise DaemonError(f"socket not found: {path}")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(timeout)
        try:
            s.connect(str(path))
        except OSError as e:
            raise DaemonError(f"cannot connect to {path}: {e}") from e
        s.sendall(json.dumps(payload).encode() + b"\n")
        buf = b""
        while b"\n" not in buf:
            chunk = s.recv(65536)
            if not chunk:
                break
            buf += chunk
            if len(buf) > MAX_REPLY:
                raise DaemonError("reply too large")
    line = buf.split(b"\n", 1)[0]
    if not line:
        raise DaemonError("daemon closed the connection without replying")
    return json.loads(line)


class Console:
    def __init__(self, paths: dict[str, Path | None]):
        self.paths = paths

    def guard(self, request: dict) -> dict:
        if request.get("op") == "subscribe":
            raise DaemonError("use /api/guard/events for subscriptions")
        return unix_lines(self.paths["guard"], request, timeout=30)

    def agentd(self, operation: dict) -> dict:
        directory = self.paths["agentd"]
        reply = unix_lines(directory / "agentd.sock" if directory else None,
                           {"version": 1, "operation": operation}, timeout=190)
        result = reply.get("result", {})
        if isinstance(result, dict) and "Err" in result:
            raise DaemonError(result["Err"])
        return result.get("Ok", result) if isinstance(result, dict) else result

    def cerynthd(self, request: dict) -> dict:
        return unix_lines(self.paths["cerynthd"], {"version": 2, "request": request})

    def runtime_files(self) -> dict:
        run = self.paths["run"]
        out = {}
        for name in ("scheduler.json", "policy.json"):
            p = run / name
            try:
                out[name] = json.loads(p.read_text())
            except FileNotFoundError:
                out[name] = None
            except (OSError, ValueError) as e:
                out[name] = {"error": str(e)}
        out["boot-ok"] = (run / "boot-ok").exists()
        return out

    def overview(self) -> dict:
        def attempt(fn):
            try:
                return {"ok": True, "value": fn()}
            except Exception as e:  # report every subsystem independently
                return {"ok": False, "error": str(e)}
        return {
            "paths": {k: str(v) if v else None for k, v in self.paths.items()},
            "cerynthd": attempt(lambda: self.cerynthd({"type": "status"})),
            "guard": attempt(lambda: self.guard({"op": "status"})),
            "agentd_sessions": attempt(lambda: self.agentd({"type": "list"})),
            "runtime_files": attempt(self.runtime_files),
        }


def make_handler(console: Console, token: str, port: int):
    allowed_hosts = {f"127.0.0.1:{port}", f"localhost:{port}", f"[::1]:{port}"}

    class Handler(BaseHTTPRequestHandler):
        server_version = "CerynthConsole/0.1"

        def log_message(self, fmt, *args):  # quieter: method + path only
            sys.stderr.write(f"{self.command} {self.path.split('?')[0]}\n")

        def send(self, status: int, body: bytes, ctype: str):
            self.send_response(status)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("X-Frame-Options", "DENY")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("Content-Security-Policy",
                             "default-src 'self'; script-src 'self' 'unsafe-inline'; "
                             "style-src 'self' 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'")
            self.end_headers()
            self.wfile.write(body)

        def json_reply(self, status: int, value) -> None:
            self.send(status, json.dumps(value, indent=1).encode(), "application/json")

        def authorized(self) -> bool:
            if self.headers.get("Host", "") not in allowed_hosts:
                self.json_reply(HTTPStatus.FORBIDDEN, {"error": "bad Host header"})
                return False
            supplied = self.headers.get("X-Cerynth-Token", "")
            if not hmac.compare_digest(supplied.encode(), token.encode()):
                self.json_reply(HTTPStatus.UNAUTHORIZED, {"error": "missing or wrong token"})
                return False
            return True

        def body(self) -> dict:
            n = int(self.headers.get("Content-Length", "0"))
            if n > MAX_BODY:
                raise DaemonError("request too large")
            data = json.loads(self.rfile.read(n) or b"{}")
            if not isinstance(data, dict):
                raise DaemonError("request body must be a JSON object")
            return data

        def do_GET(self):
            path = self.path.split("?")[0]
            if path == "/favicon.ico":
                self.send_response(HTTPStatus.NO_CONTENT)
                self.end_headers()
                return
            if path in ("/", "/index.html"):
                if self.headers.get("Host", "") not in allowed_hosts:
                    return self.json_reply(HTTPStatus.FORBIDDEN, {"error": "bad Host header"})
                return self.send(200, (HERE / "index.html").read_bytes(), "text/html; charset=utf-8")
            if not self.authorized():
                return
            try:
                if path == "/api/overview":
                    return self.json_reply(200, console.overview())
                if path == "/api/guard/events":
                    return self.guard_events()
            except Exception as e:
                return self.json_reply(HTTPStatus.BAD_GATEWAY, {"error": str(e)})
            self.json_reply(HTTPStatus.NOT_FOUND, {"error": "not found"})

        def do_POST(self):
            if not self.authorized():
                return
            path = self.path.split("?")[0]
            try:
                data = self.body()
                if path == "/api/guard":
                    return self.json_reply(200, console.guard(data))
                if path == "/api/agentd":
                    return self.json_reply(200, console.agentd(data))
                if path == "/api/cerynthd":
                    return self.json_reply(200, console.cerynthd(data))
            except (DaemonError, ValueError, OSError) as e:
                return self.json_reply(HTTPStatus.BAD_GATEWAY, {"error": str(e)})
            self.json_reply(HTTPStatus.NOT_FOUND, {"error": "not found"})

        def guard_events(self):
            """Relay guardd's Subscribe stream as server-sent events. EventSource
            can't set headers, so this one endpoint takes the token as ?t=."""
            path = console.paths["guard"]
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            try:
                s.connect(str(path))
                s.sendall(b'{"op":"subscribe"}\n')
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                f = s.makefile("rb")
                for line in f:
                    self.wfile.write(b"data: " + line.rstrip(b"\n") + b"\n\n")
                    self.wfile.flush()
            except (OSError, BrokenPipeError):
                pass
            finally:
                s.close()

        def parse_request(self):
            ok = super().parse_request()
            # EventSource can't send headers: accept ?t= on the SSE path only.
            if ok and self.path.startswith("/api/guard/events?t="):
                self.headers["X-Cerynth-Token"] = self.path.split("?t=", 1)[1].split("&")[0]
            return ok

    return Handler


def main() -> int:
    d = default_paths()
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--host", default="127.0.0.1", help="loopback address to bind (default 127.0.0.1)")
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--guard-socket", type=Path, default=d["guard"])
    ap.add_argument("--agentd-dir", type=Path, default=d["agentd"])
    ap.add_argument("--cerynthd-socket", type=Path, default=d["cerynthd"])
    ap.add_argument("--run-dir", type=Path, default=d["run"])
    ap.add_argument("--token", default=os.environ.get("CERYNTH_CONSOLE_TOKEN"),
                    help="fixed token (default: random per run)")
    a = ap.parse_args()
    if not ipaddress.ip_address(a.host).is_loopback:
        print("refusing to bind a non-loopback address: the console can approve actions", file=sys.stderr)
        return 2
    token = a.token or secrets.token_urlsafe(24)
    console = Console({"guard": a.guard_socket, "agentd": a.agentd_dir,
                       "cerynthd": a.cerynthd_socket, "run": a.run_dir})
    server = ThreadingHTTPServer((a.host, a.port), make_handler(console, token, a.port))
    server.daemon_threads = True
    print(f"Cerynth Console: http://127.0.0.1:{a.port}/#token={token}", flush=True)
    for k, v in console.paths.items():
        print(f"  {k:9} {v}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
