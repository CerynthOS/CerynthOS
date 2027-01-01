# Person 4 status: desktop, terminal UX, observability and evaluation

Updated 2027-01-01. Maps every Person 4 item in the master plan to code and evidence. "Done" means implemented and tested on real daemons where a daemon exists. It does not mean teammate review or user acceptance.

## The Cerynth desktop environment (2027-01-01)

`apps/cerynth-shell` is a full desktop environment, not a single app: a Qt Quick Wayland compositor that hosts real applications next to built-in agent apps, with a top bar, dock, launcher, window management (move, resize, snap, maximize, minimize, four workspaces, Alt+Tab), notifications, a Guard sheet, a lock screen with PAM, a login session (`cerynth-session`) and an SDDM sign-in theme. The background is a live contour map on which every agent stands. See `apps/cerynth-shell/README.md` and `docs/desktop/screenshots/`.

Verified: Konsole and a Qt client ran inside the compositor with Cerynth title bars (offscreen, OpenGL through RHI); 15 demo screens on software and GPU rendering load without QML warnings; the shell runs against real agentd and guardd; the SDDM theme signs in against a stand-in for SDDM's objects. Not yet done on a real login: needs `qt6-wayland` (and `cage` or KWin) installed, then `packaging/desktop/install-system.sh`.

The single-window observer (`apps/cerynth-observer`) stays as the light client and as the source of the service clients the shell reuses.

## Phase 4 deliverables (agent-native desktop alpha)

| Deliverable | Status | Where |
|---|---|---|
| Customized desktop environment | Done: own compositor and shell | `apps/cerynth-shell` (session, dock, launcher, window management, lock, SDDM theme); Plasma colour scheme and defaults kept for Plasma users |
| Agent Home | Done | The terrain with agent markers, and the Agents app |
| Session list and detail view | Done | Home (Hansika), plus actions |
| Integrated agent terminal | Done | Terminal page via agentd `output`/`input`; escape sequences are stripped, not emulated |
| Approval Center | Done | Approvals page: full request, scope once/task/session, grants with revoke, pause/resume |
| Resource Studio | Done | Home resources, Compare page, launcher budgets |
| Model status screen | Done | Models page: models, harnesses, inference queue, GPU |
| Notifications and task timeline | Done | freedesktop notifications for new approvals and failed sessions; Timeline page (Hansika) |
| Keyboard-driven session actions | Done | Ctrl+1…7, Ctrl+N, Ctrl+T, Ctrl+Shift+X, Ctrl+Shift+P, Ctrl+R |

**Exit gate:** "A user can start, supervise, authorize, and stop agents entirely through the new graphical environment." Met in software: the real binary launches, attaches to, approves for and stops sessions through real agentd and guardd (`tests/verify.sh`). Still not proven with real users or on a physical display.

## Weeks 1–4 Person 4 tasks

| Task | Status |
|---|---|
| Desktop experience and navigation; design system; clickable prototype; telemetry and event schemas | Done (Hansika) |
| Session list, details and event timeline; live resource data | Done (Hansika) |
| Approval UI; multi-agent view; resource comparison | Done (Hansika), approval UI extended to scopes and grants |
| Week 4 reference demonstration | Runbook ready (`reference-demo.md`); recording not done: needs a local model and an authenticated cloud harness |

## Other Person 4 responsibilities

| Responsibility | Status |
|---|---|
| Tracing / unified event timeline | Done in the client (per-session sequenced events, partial-history markers). Cross-daemon trace correlation (Guard audit ids next to agentd events) is not built |
| Agent-workload benchmarks | Owned jointly with P3 (`benchmarks/`, `tools/*_smoke.py`); desktop adds an offscreen frame-interval measurement only |
| Usability evaluation | Protocol ready (`usability-study.md`); no sessions run |

## Open, needs people or hardware

1. Usability sessions (5 to 8 participants).
2. Reference demo recording.
3. Physical display: input latency, screen reader (Orca), multi-monitor, HiDPI.
4. ARM VM rerun with the unmodified Guard (the `SYS_iopl`/`SYS_ioperm` fix is on `feat/guard-sandbox`).
5. Teammate review of the client contract reads (P3-010 lists Person 4 as a reviewer).

## Known limits

- The terminal shows text only: no cursor addressing, colours or full-screen programs (vim, top). A VT emulator widget would be the next step.
- Approvals need the person to read JSON arguments; there is no per-kind rendering (for example a diff preview for `fs.write`).
- Shell: no XWayland, screen sharing, portals, multi-monitor layout or touch gestures yet; client windows have square bottom corners.
