# Cerynth Console (barebones test UI)

A purely functional local web UI for testing the runtime until the real
desktop (Person 4) exists. Standard-library Python, one HTML page, no build.

| Tab | What it does |
|---|---|
| Overview | Health of cerynthd, Guard, agentd and the boot marker; scheduler and shadow-policy status files; set profile, pause/resume adaptation, start/stop the scheduler |
| Approvals | Guard's pending approvals (git push, egress, child-session spawn, …) with the exact action, digest and expiry; approve once, for this task or for this session (optionally narrowed to a target pattern, with a TTL), or deny |
| Agents | agentd sessions; status, events, output, process tree, resources, tool effects, worktree, input, stop/cancel; resource view, GPU jobs, models, adapters, inventory, diagnostics |
| Guard | Guard sessions with pause/resume (freezes the agent's processes); standing grants with revoke; credentials (metadata, leases, never values) with revoke/reinstate and vault reload; "explain" a decision without side effects |
| Guard events | Live Guard event stream; verify the audit log |
| Raw | Send any request to guardd, agentd or cerynthd |

## Run

```sh
python3 apps/cerynth-console/cerynth_console.py
# open the printed http://127.0.0.1:8765/#token=… link
```

It finds the daemons at their default locations; override with
`--guard-socket`, `--agentd-dir`, `--cerynthd-socket`, `--run-dir` (or
`CERYNTH_GUARD_SOCKET`, `CERYNTH_AGENTD_DIR`, `CERYNTH_SOCKET`,
`CERYNTH_RUN_DIR`). Run it as the user that owns the daemon sockets; for the
system cerynthd socket that may need `sudo -E`.

To use it inside the Cerynth VM (Guard runs there after
`scripts/guard/vm-install-guardd.sh`), forward the port over the VM's SSH:

```sh
ssh -i ~/.ssh/cerynth_vm -p 2222 -L 8765:127.0.0.1:8765 <vm-user>@localhost \
    python3 /path/to/cerynth_console.py
```

## Security

The console is a trusted client: whoever can use it can approve Guard
actions. It binds to loopback only (refuses anything else), rejects requests
whose `Host` isn't localhost (DNS rebinding), and requires a random per-run
token on every API call. The token is in the URL fragment, which browsers
don't send to servers or in `Referer`. Never expose it to sandboxed agents.

## Test

```sh
cargo build -p cerynth-security -p cerynth-guardd --bins
python3 -m unittest apps/cerynth-console/test_console.py -v
```

Starts a real guardd, checks the token/Host checks, runs a child-session
spawn approval end to end through the console, and drives every Guard-tab
operation (explain, session grant + revoke, pause/resume, credentials) the
way the page sends them. Also part of
`tests/security/evaluate.sh` and CI.
