# Interface review: Person 2 (Guard) and Person 4 (desktop)

For P3-010. Reviewer: the Person 2 owner, who also owns the Person 4 desktop since 2027-01-01. Date: 2027-01-01.

**Candidate:** `docs/contracts/schemas/agent-protocol-v1alpha1.manifest.json`, contract id `42c4810f785d74c73dcdb272f87cf0d2ed2601983edaa9455e05e730b6de3617` (session specification v1alpha1).

**Decision: accepted, with the conditions below.** Person 1's review is still needed to close P3-010.

## Scope reviewed

| Interface | Direction | How it was checked |
|---|---|---|
| Guard control protocol (`register_session`, `launch_profile`, `decide`, `await_approval`, `approve`, `end_session`) | agentd → Guard | `tools/guard_runtime_smoke.py` against real agentd and guardd: sandboxed launch, child escalation denied, spawn approval approved and denied, no fallback when Guard is down, cleanup |
| Security decision v1alpha1 (`docs/contracts/security-decision-v1alpha1.md`) | Guard → agentd, desktop | Guard unit tests; `tests/security/guardd_e2e.py` (50 checks) |
| In-sandbox hook contract (`CERYNTH_GUARD_HOOK`, `CERYNTH_GUARD_SOCKET`, `CERYNTH_SESSION_ID`, `CERYNTH_TASK_ID`) | Guard sandbox → harness | e2e hook section, Claude Code and OpenCode modes |
| Agent session API: `list`, `status`, `events`, `create`, `start`, `harness_start`, `input`, `output`, `stop`, `cleanup`, `resource_accounting`, `resource_view`, `gpu_jobs`, `models`, `adapters` | desktop → agentd | Observer and shell tests on fixtures; real-daemon smokes (`control_smoke.py`, `runtime_smoke.py`, shell `smoke.sh`) |
| Inference control: `health`, `metrics` | desktop → inferenced | `runtime_smoke.py` with a real coordinator |
| Guard owner plane: `pending_approvals`, `approve` (scopes), `grants`, `revoke_grant`, `sessions`, `pause_session`, `resume_session` | desktop → Guard | `guard_smoke.py` against real guardd |
| Resource budget v1 (fields the desktop sets: `cpu_weight`, `memory_max_bytes`, `memory_high_bytes`, `cpu_quota_micros_per_second`, `timeout_seconds`) | desktop → agentd | real agentd stored the launcher's budget exactly |

## Conditions

1. **Guard revision pin.** `contract.rs` and `cerynth-agent-protocols/src/guard.rs` name Guard commit `e592fa4`. Guard has since added only optional fields and operations (`spawn_approval`, `systemd_unit`, `isolation`, approval `scope`, grants, pause). When PR 14 merges, Person 3 regenerates the manifest with the merged Guard revision. Until then the old pin is compatible.
2. **Spawn approval names the parent.** A child's registration can answer with a `decision` whose `session_id` is the parent's (the spawn is the parent's action). agentd now waits on `await_approval` and registers once with `spawn_approval`; this is now part of the contract and is recorded in the security decision document.
3. **Error codes from agentd.** agentd errors are free text (`Err(String)`). The desktop shows them bounded and stripped of control characters, which is safe, but clients cannot act on them. Request: stable codes, as Guard has, in the next session version.
4. **Session-tagged accounting.** `resource_accounting` replies carry no session id; clients rely on the request they sent. Request: include the id (the desktop already rejects a mismatching one when present).
5. **Event names.** Event `category` and `name` are open strings. The desktop treats them as opaque and never as commands. Request: a documented list of stable names, so timelines can be translated.
6. **Harness coverage.** Claude Code and OpenCode now ask Guard before each tool call. Codex and Hermes have no pre-tool hook; for them Guard's tool decisions stay advisory and the sandbox, egress gateway and brokered pushes are the enforcement.

None of these blocks the alpha.
