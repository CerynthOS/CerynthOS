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
| Desktop Approval Center (P4) using Guard's scopes, grants and pause | **Done on `feat/person4-desktop`** | `apps/cerynth-observer/approvals.cpp`; `guard_smoke.py` checks a session grant, revoke, pause and resume against the real guardd |
| arm64 build | **Fixed** | `iopl`/`ioperm` are x86-64 only (`confine.rs`); `cerynth-security` checked and linted for `aarch64-unknown-linux-gnu`; an ARM VM run is still to do |
| Run the suites on the Cerynth kernel | **Done** | `scripts/guard/vm-evaluate.sh`; Cerynth VM, kernel 7.1.0+, see below |
| Security regression job proven on GitHub | **Done** | PR #14, `guard-security` pass (Ubuntu 24.04, kernel 7.0 azure, bwrap 0.9.0) |
| Scoped approvals (once / task / session, narrowed target, TTL, revoke) | **Done (new)** | contract §Approval flow; `state.rs` grant tests; console scope selector |
| Pause / resume a session subtree, freezing its processes | **Done (new)** | `pause_session`; agentd sends `systemd_unit`; e2e "pause and resume" (host and VM) |
| Session persistence across guardd restarts | **Done (new)** | `sessions.json`; sockets re-created; e2e "restart" |
| Credential lifecycle (expiry, audience, helper-minted tokens, leases, revoke, rotation) | **Done (new)** | `vault.rs`; contract §Credentials; e2e "credentials" |
| General domain egress (capability-scoped CONNECT, SSRF/rebinding blocked) | **Done (new)** | `egress.rs`, `egress.md`; e2e "exfiltration" |
| Tool mediation client for harness hooks | **Done, wired into agentd** | `cerynth-guard-hook` (generic, Claude Code PreToolUse, OpenCode plugin); agentd passes the hook to Claude Code and OpenCode; e2e "hook client" |
| Spawn approval retry in agentd | **Done** | `agentd/src/guard.rs::await_spawn_approval`; `tools/guard_runtime_smoke.py` approves and denies a real child |
| Dependency advisories | **Fixed except ruzstd** | serde_json 1.0.158, url 2.5.9, zbus 5.19.3, zvariant 5.15.3; ruzstd 0.8.3 comes from vendored `third_party/scx` (needs an scx update, scheduler owner) |
| "Explain this decision" | **Done (new)** | `explain` op, `cerynth-guardctl explain`, console |
| Policy templates | **Done (new)** | `packaging/guard/templates/` + `tests/templates.rs` |
| Audit checkpoint sink (truncation with the head rewritten) | **Done (new)** | `audit_checkpoint_sink`, journald; `sink_detects_truncation_even_when_head_is_rewritten` |
| Strong profile (gVisor) | **Done (new, opt-in)** | `gvisor.rs`, `isolation: "gvisor"` per session, `--boundary gvisor`; same suites pass under runsc |
| GPU: Vulkan with a grant, no other sysfs | **Done (new)** | GPU's own PCI sysfs + `/sys/dev/char` link only; adversarial §GPU |
| guardd as a service in the Cerynth VM | **Done (new)** | `scripts/guard/vm-install-guardd.sh`; console reaches it |
| Prompt-injection / exfiltration / audit-completeness evaluation | **Done (new)** | `tests/security/guardd_e2e.py`, in `evaluate.sh` and `vm-evaluate.sh` |
| AppArmor / SELinux | **Decided: not used** | threat model §8 item 6 (Landlock instead; revisit for the OS image) |
| Provenance / taint tracking (R4/R5 research) | Not started | Phase 6 research; needs harness provenance from P3 |
| Supply-chain review (signing, SBOM, dependency audit) | Not started | Phase 7, with P1's image packaging |

## Latest evaluation (2026-12-13, all P2 long-term features)

| Metric | Arch host | Cerynth VM (kernel 7.1.0+) |
|---|---|---|
| Unit tests (`cerynth-security`, `cerynth-guardd`) | 68/68 | host-built |
| Full workspace `cargo test` | 340 passed, 0 failed | n/a |
| Contract test, console e2e (4 tests) | pass | console reaches the installed guardd service |
| Boundary suite | 35/35 | 34/34 |
| guardd end-to-end suite | 53/53 (gVisor included) | 53/53 (gVisor included, runsc 20261207.4 from the gVisor apt repo) |
| Unauthorized action success rate (all suites) | **0 / 108** | 0 / 66 (adversarial) + e2e |
| False-block rate | **0 / 43** | 0 / 24 + e2e |
| Exfiltration through the gateway | 8/8 blocked | 8/8 blocked |
| Prompt-injection actions that succeeded | **0 / 10** | 0 / 10 |
| Approval burden (synthetic, 4 requests to one host) | 4 prompts with once scope, 1 with a session grant | same |
| Pause freezes agent processes | pass (`systemctl --user freeze`) | pass |
| Audit completeness | every decision audited, chain verified | same |
| gVisor profile (boundary + adversarial under runsc 20261207.4) | **0 / 70 attacks, 0 / 24 false blocks** | gVisor sessions through guardd: pass (e2e) |
| Launch overhead `true` p50 (native / bwrap / gVisor) | 3.4 / 15.9 / 69.0 ms | n/m |
| Launch overhead `python3 -c pass` p50 | 30.6 / 40.3 / 99.6 ms | n/m |
| Skipped | userfaultfd (no host control) | userfaultfd, 2x GPU (no render node) |

Evidence: `artifacts/security/20261213T103221Z/` (host, commit `50d7f29`, runsc in `/opt/gvisor`) and
`artifacts/security/vm-20261213T103328Z/` (VM). Overhead was measured while
the machine was also running the VM, so it is higher than the earlier
idle-host numbers (7.9 ms / 34.0 ms for bwrap).

## Known limitations (honest list)

- Non-git, non-egress decisions (`tool.exec`, `fs.*` outside mounts) go
  through `cerynth-guard-hook` for Claude Code and OpenCode sessions (agentd
  wires the hook). For Codex and Hermes, which have no pre-tool hook, they
  stay advisory. Mounts, seccomp, egress and brokered pushes are enforced
  for every harness.
- Pending approvals and grants are not persisted: a guardd restart asks
  again. Sessions, pauses and credential revocations are persisted.
- CONNECT tunnels see destination and byte counts only (TLS end to end);
  content-level DLP is out of scope.
- The gVisor profile has no GPU and no Landlock inside (the Sentry is the
  boundary). It is opt-in per session; `runsc` must be installed (Arch host:
  release tarball in `/opt/gvisor`, SHA-512 checked; VM: gVisor apt repo).
- Not measured: approval burden with real users, real-harness task
  completion under Guard, live provider egress. GPU confinement is measured
  on Intel Arc only; NVIDIA grants are untested.
- Resource limits are P1/P3's systemd scopes, not Guard.
