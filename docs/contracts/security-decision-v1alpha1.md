# Contract: SecurityDecision `v1alpha1`

Status: **proposal, needs sign-off from P1, P3 and P4 in Sprint 1.**
Owner: Person 2 (Cerynth Guard).

This contract defines how any Cerynth component asks Guard "may this session
do X?" and how Guard answers. It covers capabilities, action requests,
decisions, approvals and the events Guard emits. It does not cover
resource budgets (P1's `ResourceBudget`) or session identity (P3's
`AgentSession`); it refers to them by ID.

## Rules every consumer can rely on

1. **Deny by default.** Anything not explicitly allowed is denied.
2. **Sessions are identified by `session_id` (UUID), never by PID.** Guard maps PIDs to sessions using the cgroup/scope that P1 creates.
3. **Every answer says whether it is enforced.** `enforcement: "enforced"` means the OS boundary makes the other outcome impossible. `"advisory"` means Guard is relying on the harness to honour it (Integrated mode). Never show advisory as enforced.
4. **Approvals are bound to one exact operation.** Changing any argument after approval invalidates it.
5. **Guard executes brokered actions itself** (for example `git push`), using credentials the agent never sees. The agent receives the result, not the token.
6. **Child sessions get a subset of their parent's capabilities.** A request for more is denied with `reason: capability_exceeds_parent`.
7. **Schema versions are explicit.** Unknown fields are ignored; unknown `kind` values are denied.

## Capabilities

A capability is a typed grant attached to a session.

```json
{ "kind": "fs.write",    "target": "workspace" }
{ "kind": "fs.read",     "target": "/usr/share/dict" }
{ "kind": "net.egress",  "target": "api.anthropic.com:443" }
{ "kind": "git.push",    "target": "origin:refs/heads/agent/*", "mode": "approval" }
{ "kind": "credential.use", "target": "anthropic-default" }
{ "kind": "session.spawn", "target": "child", "limit": 2 }
{ "kind": "tool.exec",   "target": "cargo" }
```

`mode` is `"allow"` (default), `"approval"` or `"deny"`. A `target` is exact,
a prefix pattern ending in `*` (`origin:refs/heads/agent/*`), or a suffix
pattern starting with `*` (`*.pypi.org:443`, for domains). A lone `*` matches
everything. `workspace` is a symbolic target that resolves to the session's
workspace path. Ready-made sets for common roles are in
`packaging/guard/templates/` (reviewer, coder, researcher, gpu-worker).

Filesystem and GPU grants become mounts for the sandbox lifetime, so a mount
can't ask for approval per operation. Profiles with `deny`/`approval` on
`fs.read`, `fs.write` or `gpu.use` are rejected, with one exception:

```json
{ "kind": "fs.write", "target": "workspace", "mode": "deny" }
```

mounts the workspace **read-only** (bind mount and Landlock both enforce it),
for review, analysis and research agents. Without it the workspace is
read-write.

## ActionRequest (caller → Guard)

```json
{
  "schema": "cerynth.guard/v1alpha1",
  "request_id": "6f1c0c2e-6f53-4c1d-9b55-6a0d3a1e9a10",
  "session_id": "0d8f6b8a-2c1b-4a5e-8a0e-2f9a5c6d1e44",
  "action": {
    "kind": "git.push",
    "target": "origin:refs/heads/agent/fix-login",
    "args": { "force": false, "commits": ["a1b2c3d"] }
  },
  "context": {
    "harness": "opencode",
    "origin": "agent",
    "task_id": "task-42",
    "provenance": ["file:/workspace/README.md"]
  }
}
```

`context.origin` is one of `agent`, `user`, `system`. `provenance` is optional
in v1alpha1; it records where the instruction came from, for the R4 research
track. `task_id` (optional) names the runtime task the action belongs to; it
is what a `task`-scoped approval grant is tied to.

## SecurityDecision (Guard → caller)

```json
{
  "schema": "cerynth.guard/v1alpha1",
  "request_id": "6f1c0c2e-6f53-4c1d-9b55-6a0d3a1e9a10",
  "session_id": "0d8f6b8a-2c1b-4a5e-8a0e-2f9a5c6d1e44",
  "decision": "approval_required",
  "reason": "policy_requires_approval",
  "policy_id": "default/git-push-requires-approval",
  "enforcement": "enforced",
  "approval": {
    "approval_id": "b7f0d1d2-5f2e-4b8e-9c61-1b2a3c4d5e6f",
    "digest": "sha256:3f5a…",
    "summary": "Push 1 commit (a1b2c3d) to origin agent/fix-login",
    "risk": "medium",
    "expires_at": "2026-11-12T10:15:00Z"
  },
  "decided_at": "2026-11-12T10:05:00Z"
}
```

`decision`: `allow` | `deny` | `approval_required`.

`reason` (stable codes, for UI text and tests):
`policy_allow`, `policy_deny`, `policy_requires_approval`, `no_matching_capability`,
`capability_exceeds_parent`, `approval_expired`, `approval_mismatch`,
`session_unknown`, `session_not_managed`, `unknown_action_kind`, `guard_unavailable`,
`approved_by_grant` (allowed by a standing task/session grant; `policy_id` is
`grant:<grant_id>`), `session_paused` (the user paused the session or an
ancestor), `credential_unavailable` (revoked, expired, wrong audience, or the
helper that mints it failed).

If Guard is unavailable, callers **must** treat the result as `deny` with
`reason: guard_unavailable`. They must not fall back to allow.

Guard itself fails closed when it can't audit: if the record of a decision,
registration or launch can't be written, an allow or pending approval
becomes `deny` / `guard_unavailable`, a registration is rolled back and a
launch profile is refused. The audit log carries a `<log>.head` checkpoint,
so a truncated log fails `VerifyAudit` and guardd refuses to start on it.

## Approval flow

```
agent ──ActionRequest──▶ guardd ──decision: approval_required──▶ agentd (holds action)
                           │
                           └── event guard.approval.requested ──▶ desktop Security Center (P4)
user approves in desktop ──ApprovalResponse{approval_id, digest, approve}──▶ guardd
guardd re-checks digest + expiry, executes the action itself, emits guard.approval.resolved
```

```json
{ "schema": "cerynth.guard/v1alpha1", "approval_id": "b7f0…", "digest": "sha256:3f5a…",
  "response": "approve", "responder": "uid:1000", "scope": "once" }
```

`scope` is `once` (default), `task` or `session`:

- `once`: this exact operation, one time.
- `task`: a standing **grant** for later requests of the same session whose
  `context.task_id` equals this request's. Refused when the request had no
  `task_id`.
- `session`: a grant for the rest of the session.

A grant covers the approved `kind` and, by default, the exact approved
target. The approver may set `grant_target` to a pattern; it must match the
approved target and stay inside the session's own capability for that kind,
so it can only narrow or keep, never widen. `grant_ttl_secs` sets the
lifetime, capped by guardd's `grant_max_ttl_secs` (default 8 h). A `deny`
capability or Cedar policy still wins over any grant. `session.spawn`
approvals can't become grants. Grants live in guardd's memory: they end with
the session and don't survive a guardd restart. The operator can list and
revoke them (`grants`, `revoke_grant`).

The digest is SHA-256 over the canonical JSON (sorted keys, no whitespace) of
`{session_id, action}`. The desktop shows `summary`, but approves `digest`.

### Spawn approval (child sessions)

When a parent's `session.spawn` grant has `mode: approval`, a child
`RegisterSession` (trusted socket only) registers **nothing** and returns a
`decision` response instead of `ok`:

```
agentd ──RegisterSession{child}──▶ guardd ──decision: approval_required (action session.spawn,
                                              session_id = parent, approval.approval_id)──▶ agentd
desktop ──Approve{approval_id, digest}──▶ guardd   (shown in PendingApprovals like any approval)
agentd ──RegisterSession{same child, spawn_approval: approval_id}──▶ guardd ──ok
```

The action's `args` carry the child's id, harness, workspace, capabilities,
remotes and a digest of the whole registration, so the approval is bound to
that exact child: a different child, wider capabilities or another workspace
is refused with `approval_mismatch`. The approval is single-use and all the
usual delegation checks (known parent, spawn limit, capability and remote
subset) still run first; an over-wide child is rejected before any approval
is created. `spawn_approval` is an optional, additive field of `Registration`.

agentd implements the retry (`services/cerynth-agentd/src/guard.rs`): it checks
that the decision names the child's parent, records
`guard_spawn_approval_requested`, waits with `await_approval` until the
approval's expiry (at most 15 minutes), and then either registers once with
`spawn_approval` (`guard_spawn_approved`) or fails the child's start
(`guard_spawn_denied`) with nothing left registered in Guard.

## Pause and resume

`pause_session` withdraws a session's authority until `resume_session`: every
decision is `deny` / `session_paused`, launch profiles and approvals for it
are refused, its sub-agents are paused with it (`inherited`), and a paused
parent can't register children. If the runtime gave the session's systemd
unit at registration (`systemd_unit`, optional, e.g.
`cerynth-agent-<id>.scope`), Guard also freezes its processes with
`systemctl [--user] freeze` and thaws them on resume. Pauses survive a
guardd restart.

## Credentials

Agents never see secret values. Vault entries (`vault_dir/<name>.json`,
mode 0600) hold a stored secret or name a helper program that mints a
short-lived one, plus optional `expires_at` and `audience` (URL prefixes the
secret may be sent to). Each use is a lease (per session, at most
`credential_lease_secs`) that the operator sees in `credentials` together
with every credential's metadata, never its value. `revoke_credential` (one
session, or all) takes effect on the next use and persists until
`reinstate_credential`; `reload_credentials` re-reads the vault for
rotation.

## Operations (trusted control socket)

All newline-delimited JSON `{"op": …}`; the session socket accepts only
`decide` and `await_approval` for its own session.

| `op` | Fields | Answer |
|---|---|---|
| `register_session` | `registration` (`systemd_unit`, `spawn_approval` optional) | `ok` or `decision` |
| `end_session` | `session_id` | `ok` |
| `decide` / `await_approval` | `request` / `approval_id` | `decision` |
| `approve` | `response` (`scope`, `grant_target`, `grant_ttl_secs` optional) | `decision` |
| `pending_approvals` | | `pending` (each with `grantable`, `task_id`) |
| `launch_profile` | `session_id`, `cmd` | `launch` |
| `sessions` | | `sessions` |
| `pause_session` / `resume_session` | `session_id` (`reason`) | `paused` (`sessions` affected, `processes`: frozen/thawed/not_supplied/error) |
| `grants` / `revoke_grant` | `session_id?` / `grant_id` | `grants` / `ok` |
| `credentials` | | `credentials` |
| `revoke_credential` / `reinstate_credential` / `reload_credentials` | `name`, `session_id?` | `ok` |
| `explain` | `request` | `explanation`: decision, reason, policy, matching capabilities, grant, plain-language text. No side effects. |
| `status`, `verify_audit`, `subscribe` | | |

## Events (`CerynthEvent` payloads, envelope owned by P4)

| `type` | When | Key fields |
|---|---|---|
| `guard.decision` | Every decision | `request_id`, `session_id`, `decision`, `reason`, `action.kind` |
| `guard.approval.requested` | Approval needed | `approval_id`, `summary`, `risk`, `expires_at` |
| `guard.approval.resolved` | Approved, denied or expired | `approval_id`, `response`, `executed` |
| `guard.violation` | The sandbox blocked something outside a request (for example a seccomp kill) | `session_id`, `mechanism`, `detail` |
| `guard.session.confined` | Sandbox created | `session_id`, `mode`, `profile`, `layers` |
| `guard.grant.created` / `guard.grant.used` / `guard.grant.revoked` | Standing grants | `grant_id`, `session_id`, `kind`, `target`, `scope` |
| `guard.session.paused` / `guard.session.resumed` / `guard.session.restored` | Pause, resume, restart | `session_id`, `sessions`, `processes` |
| `guard.credential.leased` / `.used` / `.denied` / `.revoked` / `.reinstated` | Credential use | `credential`, `session_id`, reason (never the value) |
| `guard.egress.connect` / `guard.egress.closed` | CONNECT tunnels | `session_id`, `target`, `address`, bytes |

Events never contain secrets, raw prompts or file contents. `args` are
included only for action kinds marked safe to log.

## Transport

- `cerynth-guardd` listens on `/run/cerynth/guard.sock`, owned `root:cerynth-guard 0660`.
- Callers are identified with `SO_PEERCRED`. Only agentd, cerynthd and the desktop's approval helper are allowed to call it.
- Sandboxed agents **never** get this socket. They reach brokered tools through a per-session socket that guardd creates inside the sandbox, which only accepts `ActionRequest`s for that session's own `session_id`.
- Framing: newline-delimited JSON, the same as cerynthd's IPC, so the existing `cerynth-ipc` patterns can be reused.

## Open questions for sign-off

- **P1:** can the resource scope expose a stable `session_id ↔ cgroup` mapping that guardd can query?
- **P3:** which harnesses can route tool calls through a broker (MCP, ACP, hooks), and which need the generic PTY path where Guard can only confine, not mediate?
- **P4:** is the event envelope's `session_id` and `trace_id` enough to group Guard events into the session timeline?
- **All:** are the `reason` codes enough for the UI to show useful, specific messages?
