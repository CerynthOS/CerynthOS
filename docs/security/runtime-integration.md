# Guard runtime and desktop integration

The service trusts its own Unix user. A host process running as that user can
use the control socket. Sandbox isolation must expose only the requesting
session's socket, never the control socket or the runtime directory. This is a
single-user trust model. The dedicated system account service is an alternative
packaging example, not a multi-user authorization implementation.

Install a per-user development instance using `scripts/guard/install-user.sh`.
It preserves existing configuration and does not activate the service.
Start using the printed command. The default config uses a private directory
under XDG_RUNTIME_DIR and stores state under ~/.local/state/cerynth/guard.

The Rust integration API is `cerynth_guardd::client::Client`. Each request has an
explicit deadline; timeout or disconnect gives no authorization. The wire API is
newline JSON defined in `protocol.rs`. `cerynth-guardctl --socket PATH` has a
subcommand per operation: `status`, `pending`, `approve ID [--deny] [--scope
once|task|session] [--target PATTERN] [--ttl SECS]`, `sessions`, `pause ID
[--reason]`, `resume ID`, `grants`, `revoke-grant`, `credentials`,
`revoke-credential NAME [--session ID]`, `reinstate-credential`,
`reload-credentials`, `explain SESSION KIND TARGET`, `verify-audit`, and
`request FILE` for anything else.

Runtime sequence:

1. Create a UUID and an isolated workspace that the agent may fully modify.
2. RegisterSession on the trusted socket with GuardSession and trusted remotes,
   and `systemd_unit` (the agent's scope, e.g. `cerynth-agent-<id>.scope`) so a
   user's pause also freezes its processes. agentd sends it.
3. Request LaunchProfile. Only a Launch response supplies the sandbox argv.
4. Launch the argv as a child of the P1 resource scope. Guard does not create
   cgroups or own the child process lifecycle.
5. Give the sandbox only its own socket. Agent-side Decide cannot approve or
   register sessions. Generic decisions are advisory; Git push is brokered.
6. Stop and reap the sandbox process tree before EndSession. End children before
   parents. Session-end is authorization cleanup, not process termination.

Desktop sequence: query PendingApprovals on the trusted socket, display the
immutable action and digest, then submit Approve with that digest. Never let an
agent submit the trusted request on behalf of the user. Subscribe provides live
events; after disconnect or a lagged stream, query current state and inspect the
audit log. Audit events can contain sensitive target metadata: restrict access.

Process contract validation:

```sh
cargo build -p cerynth-security --bins
GUARD_EXEC="$PWD/target/debug/cerynth-guard-exec" cargo test -p cerynth-guardd --test managed_execution -- --ignored
```

This validates a real daemon and sandbox. A real harness, resource scope and
Qt desktop integration require their respective implementations; none are
substituted by this contract test. Network access remains disabled until the
egress gateway is implemented and tested.

Spawn approval: when a parent's `session.spawn` grant is `approval`, a child
RegisterSession returns a `decision` (approval_required) instead of `ok` and
registers nothing. Show it in the desktop like any pending approval; after it
is approved, repeat the identical registration with `spawn_approval` set to
the approval id. See the contract's "Spawn approval" section.

Read-only workspaces: grant `fs.write` on `workspace` with mode `deny` for
review or research sessions; the sandbox then mounts the workspace read-only.

## In the runtime (agentd): what is wired up

- **Spawn approval retry**: on a `decision` answer to a child RegisterSession,
  agentd waits on `await_approval` and repeats the identical registration with
  `spawn_approval` (see the contract's "Spawn approval" section).
- **Tool mediation through harness hooks**: every sandbox has
  `$CERYNTH_GUARD_HOOK` (`/run/agent/cerynth-guard-hook`). agentd configures
  the harness to call it when Guard manages the session:
  - Claude Code: started with `--settings` holding a `PreToolUse` hook that
    runs `/run/agent/cerynth-guard-hook claude-code` for every tool. It reads
    the hook JSON and prints the `permissionDecision`, waiting up to 300 s for
    a person to answer an approval.
  - OpenCode: a plugin mounted read-only at
    `/home/agent/.config/opencode/plugin/cerynth-guard.js` calls
    `cerynth-guard-hook opencode` in `tool.execute.before`; a refusal aborts
    the tool call with Guard's reason.
  - Codex and Hermes expose no pre-tool hook, so tool decisions stay advisory
    for them; the sandbox, egress gateway and brokered pushes still apply.
  - Any other harness or script: `"$CERYNTH_GUARD_HOOK" decide <kind>
    <target> [--args JSON] [--task ID] [--wait SECS]`, which exits 0 allow,
    1 deny, 2 still pending.
- **Task id**: a session created for a delegated task gets
  `CERYNTH_TASK_ID=<task id>` in its sandbox, so "allow for this task"
  approvals apply to that task only.

  Set `CERYNTH_TASK_ID` in the sandbox environment, or pass `--task`, so
  task-scoped grants apply. Hook decisions on `tool.exec` are advisory (the
  harness must honour them); mounts, seccomp, egress and brokered pushes
  stay enforced either way.
- **Pause**: the Approval Center / console calls `pause_session`. agentd
  should show the `guard.session.paused` event in its session state; the
  frozen processes resume on `resume_session`.
- **Restart**: guardd restores registered sessions and re-creates their
  sockets on start, so running sandboxes reconnect; pending approvals and
  grants are not restored and must be asked again.

## For the desktop (P4)

The Approval Center uses the same trusted-socket operations as
`apps/cerynth-console` (the reference UI): `pending_approvals` + `approve`
with a scope selector (once / this task / this session, optional narrowed
target and TTL), `grants` + `revoke_grant`, `sessions` + `pause_session` /
`resume_session`, `credentials` + revoke/reinstate/reload, and `explain` for
"why was this blocked?".
