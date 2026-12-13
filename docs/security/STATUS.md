# Cerynth Guard (Person 2): current status

Last updated: 2026-12-13. Branch `feat/guard-sandbox`, merged with `main`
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
| GPU confinement (grant / no grant) | **Done (new)** | adversarial §GPU: no device without `gpu.use`; render node opened with it on an Intel Arc host |
| Approval UI for testing (stand-in for P4's Security Center) | **Done (new)** | `apps/cerynth-console` + `test_console.py` (spawn approval end to end over real sockets) |
| Run the suites on the Cerynth kernel | **Done** | `scripts/guard/vm-evaluate.sh`; Cerynth VM, kernel 7.1.0+, see below |
| Security regression job proven on GitHub | **Done** | PR #14, `guard-security` pass (Ubuntu 24.04, kernel 7.0 azure, bwrap 0.9.0) |

## Latest evaluation (2026-12-13, commit `5d09aea` + report fixes)

Four environments, same suites. Counts differ because the suites skip
attacks whose host control fails (the attack doesn't work unsandboxed
either) and GPU checks need a render node.

| Metric | Arch host | Cerynth VM | GitHub CI | WSL2 (2026-12-12) |
|---|---|---|---|---|
| Kernel | 7.2.15-arch1-1 | **7.1.0+ (Cerynth, sched_ext enabled, Landlock LSM)** | 7.0.0-1020-azure | 6.18 |
| bubblewrap | 0.13.1 | 0.9.0 (Ubuntu 24.04) | 0.9.0 | 0.9.0 |
| Unit tests (`cerynth-security`, `cerynth-guardd`) | 47/47 | n/a (host-built) | pass | 47/47 |
| Managed execution contract test | pass | n/a | pass | pass |
| Console + guardd end-to-end | 3/3 | 3/3 | pass | 3/3 |
| Boundary suite | 35/35 | 34/34 (GPU check skipped) | pass | 35/35 |
| Unauthorized action success rate | **0 / 69** | **0 / 66** | 0 / 66 | 0 / 68 |
| False-block rate on legitimate work | **0 / 25** | **0 / 24** | 0 / 24 | 0 / 25 |
| GPU render node opened with `gpu.use` | **pass (Intel Arc, `renderD128`)** | skipped (no render node in VM) | skipped | skipped |
| Skipped | userfaultfd | userfaultfd, 2× GPU | userfaultfd, 2× GPU | userfaultfd, render node |
| Launch overhead `true` (p50 sandboxed vs native) | 7.9 ms vs 1.5 ms | n/m | n/m | 5.7 ms vs 1.3 ms |
| Launch overhead `python3 -c pass` | 34.0 ms vs 18.2 ms | n/m | n/m | 17.2 ms vs 12.1 ms |

Full workspace `cargo test` on Arch: 319 passed, 0 failed. The console
was also checked by hand against the VM over the SSH tunnel: it refuses
requests without the token (401) and shows live cerynthd status (scx
backend, sched_ext enabled). guardd and agentd are not installed as VM
services yet, so those panels report their sockets as missing there.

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
  live provider egress. The evaluation reports these as not measured
  instead of estimating them. GPU confinement is measured only on a
  render node (Intel Arc); NVIDIA `/dev/nvidia*` grants are untested.
- The VM run covers the boundary and adversarial suites on the Cerynth
  kernel; unit and contract tests run on the build host. guardd is not
  yet provisioned as a service in the VM.
