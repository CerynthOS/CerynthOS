# Person 1 Sprint 5 — system-level acceptance & validation

Date: 2026-12-14  
Environment: WSL2 Linux 6.6.87.2-microsoft-standard-WSL2 (Ubuntu 24.04), non-root user, cgroup v2 present (`cpu io memory pids cpuset ...` controllers).  
Scope: validation of Sprint Tasks 1–4 (storage, resource accounting/enforcement, Secure Boot, operation lifecycle).

## Summary

| Area | Result | Notes |
|---|---:|---|
| Storage (Task 1) | PASS (local) | Validation/mapping/journal/formatting/recovery smoke passed; privileged bind/FUSE mount not exercisable as non-root in this session (fallback handled). |
| Resource accounting (Task 2) | PASS (local) | Unit tests + live kernel cgroup interface reads verified (`cpu.stat`/`memory.current`/`pids.current`). |
| Enforcement (Task 2) | PARTIAL | Enforcement code paths implemented/tested; live cgroup write/delegation enforcement not executed in this unprivileged WSL session. |
| Secure Boot (Task 3) | PASS (QEMU/OVMF) | Real bzImage signed/verified; OVMF matrix passed (signed accepted, unsigned/wrong/revoked rejected); update/rollback script verified. See `secure-boot-validation.md`. |
| Updates/rollback (Task 3) | PASS (local + script) | Bad update rejected, signed update installed atomically, rollback restored previous kernel (SHA256 match). |
| Harness ops (Task 4) | PASS (local) | `list/describe/execute/status/resume/cancel/recover` verified via `cerynth-ops`; persistence and crash-recovery (RUNNING->RESUMABLE, COMPLETED preserved) verified. |
| System integration/restart recovery | PARTIAL | Ops persistence/recovery verified; full cerynthd+workload restart/power-cut/overlay recovery not executed. |

## Evidence

### Automated tests
- `cargo test -p cerynthd` — **PASS** (79 unit + 13 integration, 0 failed).

### Task 1 — Storage smoke
Command (via `cerynth-ops`):
- `execute storage.map_worktree` on `/tmp/cerynth-sprint-test/worktree` (permitted `/tmp`, 16MiB image)

Observed:
- worktree validated/resolved
- volume created with deterministic ID and journal
- ext4 image formatted (`formatted: true`)
- volume state persisted as `ready`
- mount attempt fell back gracefully in unprivileged env (no fuse2fs / bind-mount permission denied); no unmanaged state left behind
- `storage.list_volumes` returned persisted volume
- operation record persisted and queryable (`status`)

### Task 2 — Resource accounting
- Live cgroup v2 interfaces present: `cgroup2fs`, controllers include `cpu memory pids ...`
- Live kernel reads from `/sys/fs/cgroup/init.scope/`: `cpu.stat` (usage_usec present), `memory.current=1369833472`, `pids.current=69`.
- `resources.snapshot` operation executed successfully (kernel-backed snapshot path).

### Task 3 — Secure Boot / update
See `docs/platform/secure-boot-validation.md` for full matrix. Key outcomes:
- signed bzImage accepted/started by OVMF
- unsigned / wrong-key / dbx-revoked rejected (`Access Denied`)
- rollback restored previous working kernel (SHA256 match)

### Task 4 — Harness discovery/resume
- `cerynth-ops list` returned registered operations (storage/resources).
- `describe/execute/status` worked.
- Recovery test: injected RUNNING `storage.recover` record -> startup recovery reported `interrupted=1 resumable=1 terminal_preserved=1`; state became `RESUMABLE`, completed record preserved.

## Blocked / external (not closed in this session)
- Live cgroup enforcement writes (cpu.max/memory.max attach) on a delegated cgroup target / VM with required privileges.
- FUSE bind-mount isolation under real mount permissions (requires root/capable mount setup).
- Full CerynthOS VM boot (signed kernel + initramfs/rootfs disk) — no VM disk/initrd artifacts present.
- Physical boot + physical Secure Boot key enrollment.
- Power-cut recovery / persistent storage overlay recovery on real disk image.
- Full end-to-end daemon workload restart recovery across real managed workloads.

## Conclusion
Core Task 1–4 implementations are present and locally validated (tests + smoke + QEMU Secure Boot matrix). Task 5 is **partially closed** in this environment; remaining items are privileged/VM-image/physical-hardware validation gates.
