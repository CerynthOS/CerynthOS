# Cerynth Guard (Person 2): current status

Last updated: 2026-12-12. Branch `feat/guard-sandbox`, merged with `main`
at `71363ab` (Person 3 agent runtime, PR #13). This file supersedes the
status sections of `HANDOFF.md` and the limitation list of
`VALIDATION-2026-11-10.md`, which are kept as history.

Reproduce everything below with one command (needs `bubblewrap`):

```sh
tests/security/evaluate.sh        # report in artifacts/security/<run-id>/
```

CI runs the same evaluation in the `guard-security` job.

## Person 2 plan → status

| Plan item (master plan §7, §17, §18) | Status | Evidence |
|---|---|---|
| Threat model | Done (v0) | `threat-model.md` |
| Rootless sandbox, workspace + network restricted | Done | bwrap namespaces, cleared env, private netns; `sandbox-boundary.sh` |
| Landlock + seccomp | Done, fail closed | `confine.rs`, `cerynth-guard-exec` |
| Read-only workspace for review/research agents | **Done (new)** | `fs.write workspace deny` → `--ro-bind` + Landlock RO; adversarial §read-only |
| Capability requests, deny by default, strictest wins | Done | `capability.rs` |
| Policy engine (Cedar) + decision record | Done | `policy.rs`, `decisions/0001-authorization.md` |
| Allow/deny broker decisions | Done | `state.rs::decide`; git push is brokered and enforced, other kinds are advisory and labelled so |
| Approval workflow (single use, digest bound, expiring) | Done | `state.rs`, desktop sequence in `runtime-integration.md` |
| Child sessions can't escalate (subset, spawn limit, remotes) | Done | `state.rs::register` |
| Spawn approval path (parent grant `session.spawn: approval`) | **Done (new)** | contract §Spawn approval; 3 unit tests |
| Audit records, hash chained | Done | `audit.rs` |
| Audit truncation detection | **Done (new)** | `<log>.head` checkpoint; `truncation_is_detected_by_the_checkpoint` |
| Fail closed when auditing fails | **Done (new)** | `unaudited_decisions_fail_closed` |
| Credential isolation | Done | vault (0700/0600, redaction), gateway injects credentials outside the sandbox |
| Inference/egress gateway | Done (fixed endpoints) | `egress.rs`, `egress.md`; P3 native gateway in `guard-inference-handoff.md` |
| IPC transport, caller authorization | Done | `server.rs`, `dispatch.rs` |
| Adversarial evaluation | **Done (new)** | `tests/security/adversarial.sh`, 57 checks |
| Security evaluation metrics (R4) | **Done (new)** | `tests/security/evaluate.sh` |
| Security regression tests in CI | **Done (new)** | `.github/workflows/ci.yml` job `guard-security` |
| GPU confinement (grant / no grant) | **Done (new)** | adversarial §GPU: no device without `gpu.use`; render node usable with it |
| Approval UI for testing (stand-in for P4's Security Center) | **Done (new)** | `apps/cerynth-console` + `test_console.py` (spawn approval end to end over real sockets) |
| Run the suites on the Cerynth kernel | Script ready | `scripts/guard/vm-evaluate.sh` (run on the host that has the VM) |

## Latest evaluation (WSL2, kernel 6.18, bubblewrap 0.9.0)

| Metric | Result |
|---|---|
| Unit tests (`cerynth-security`, `cerynth-guardd`) | 47 passed, 0 failed |
| Managed execution contract test (real daemon + sandbox) | pass |
| Console + guardd end-to-end test | 3/3 |
| Boundary suite | 35/35 |
| Adversarial suite | 58 passed, 0 failed, 2 skipped (`userfaultfd` and opening the render node: the WSL host itself refuses both, so those attacks have no working control) |
| Unauthorized action success rate | 0 / 68 attacks |
| False-block rate on legitimate work | 0 / 25 tasks |
| Sandbox launch overhead (`true`) | p50 5.7 ms vs 1.3 ms native (p95 6.5 ms) |
| Sandbox launch overhead (`python3 -c pass`) | p50 17.2 ms vs 12.1 ms native (p95 21.4 ms) |

The adversarial suite covers credential theft (planted keys, vault dir,
symlink to secrets, `/proc/*/environ`, `SSH_AUTH_SOCK`, host `/tmp`), host
services (loopback "model server" port, abstract Unix sockets, IPv6
loopback, Docker, D-Bus/systemd, Cerynth sockets), broker bypass (direct
`git push`), filesystem tampering (`..`, guard-exec replacement, system
binaries, block devices, `/dev/mem`, sysrq, sysctl, cgroupfs, sched_ext),
**priority escalation** (renice, SCHED_FIFO), chroot/mount/modules/hostname,
signalling host processes, namespace entry, and nine seccomp-filtered
syscalls, each with a host control proving the attack works unsandboxed.

## Known limitations (honest list)

- Non-git decisions are **advisory**: Guard can only enforce what it
  executes (git push) or what the sandbox makes impossible. Tool mediation
  inside the sandbox needs harness hooks (P3 adapters).
- Spawn approval needs P3's agentd to handle the `decision` response to
  `RegisterSession` and retry with `spawn_approval`; today agentd treats it
  as an error, which is safe (no child is created).
- The audit checkpoint lives next to the log. Someone who can rewrite both
  can still truncate; ship `<log>.head` to an external sink for that.
- Resource limits (fork bombs, memory) are P1's cgroup scopes, not Guard.
- Sessions are in memory; restart cancels pending approvals and marks
  claimed ones indeterminate rather than replaying them.
- Not measured: approval burden, real-harness task completion under Guard,
  GPU confinement on a GPU host, live provider egress. The evaluation
  reports these as not measured instead of estimating them.
- Validation ran on WSL2. Re-run `evaluate.sh` inside the Cerynth VM
  (kernel 7.1.0+) before the public demo.
