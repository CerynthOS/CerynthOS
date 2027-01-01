# Guard capability templates

Starting points for a session's `capabilities` (the runtime passes them in
`register_session`). Copy and narrow; never widen at runtime: a child session
can only get a subset of its parent's.

| Template | Workspace | Network | Push | Children | GPU |
|---|---|---|---|---|---|
| `reviewer.json` | read-only | none | no | no | no |
| `coder.json` | read-write | package registries, approval | `agent/*`, approval | 2, approval | no |
| `researcher.json` | read-only | any `*:443`, approval | no | no | no |
| `gpu-worker.json` | read-write | none | no | no | yes |

Approvals can be given once, for the task, or for the session (and narrowed
to a smaller target), so an approval-heavy template doesn't mean a prompt on
every request. Cedar guardrails (`../default.cedar`) apply on top of every
template: no force-push, no pushing default branches, sub-agents never push.

`services/cerynth-guardd/tests/templates.rs` checks that each template loads,
builds a valid sandbox profile and gets the decisions described here.
