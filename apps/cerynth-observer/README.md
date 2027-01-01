# Cerynth agent desktop (Observer)

Observer is the Person 4 Qt desktop client, shipped to users as **Cerynth**. It reads the local session, resource, GPU and inference services. By default the client only observes. Two explicit options add control:

- `--control` lets the user start, stop and clean up managed sessions and use the agent terminal, all through agentd.
- `--guard-directory` opens the Approval Center: pending requests, scoped decisions (once, task or session), standing grants with revoke, and pause/resume.

The `cerynth-desktop` launcher in `packaging/desktop` turns on both. The daemons keep ownership of authorization, policy, scheduling, enforcement and execution. The client only asks, shows the daemon's answer, and never retries a decision or an input automatically.

## Build on Linux

Run from the repository root. Use CMake 3.21+, a C++20 compiler, Qt 6.6+ with Quick, Quick Controls 2, Network and Concurrent, and the runtime QML modules for Quick, Controls, Templates, Layouts and Window. Testing also needs QtTest, qmltestrunner, qmllint, Python 3 with jsonschema, and the workspace Rust toolchain. The tested environment used Qt 6.10.2. Keep the Qt tools on PATH. No web service or model download is necessary for the prototype.

~~~sh
app=apps/cerynth-observer
cmake -S "$app" -B target/observer-release -DCMAKE_BUILD_TYPE=Release -DOBSERVER_TESTS=OFF
cmake --build target/observer-release -j2
target/observer-release/cerynth-observer --prototype
~~~

Use a graphical session for interactive viewing. In a headless terminal, set QT_QPA_PLATFORM=offscreen and QT_QUICK_BACKEND=software and add --exit-after-ms 1100. The synthetic prototype opens no service connections.

## Launch on the existing ARM VM

Use the VM's graphical terminal or an SSH session with X11 forwarding and a working local X server. From VS Code on macOS, start XQuartz first if using X11, then reconnect with the same SSH destination and the `-X` option. A regular headless SSH session cannot show a window. No scheduler change is needed.

The existing staged Qt setup selects offscreen rendering and a test state path. These commands restore graphical platform detection and the original service state path. They use the verified Release build directory. Run the setup and build block once in the shell where you plan to launch.

~~~sh
cd ~/CerynthOS
umask 077
export P4LOG=target/p4.gJKb6s
state_home=${XDG_STATE_HOME:-"$HOME/.local/state"}
. "$P4LOG/setup.sh"
export XDG_STATE_HOME="$state_home"
unset QT_QPA_PLATFORM
export QT_QUICK_BACKEND=software QT_X11_NO_MITSHM=1
app=apps/cerynth-observer
build=target/p4.review.FtAuym/release
cmake -S "$app" -B "$build" -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_FIND_ROOT_PATH="$PWD/$P4LOG/qt" -DOBSERVER_TESTS=OFF
cmake --build "$build" -j2
~~~

Launch the synthetic preview first. Close its window before running the second command for the live, read-only client.

~~~sh
"$build/cerynth-observer" --prototype
"$build/cerynth-observer"
~~~

For an offline check without a graphical display, run the following instead.

~~~sh
QT_QPA_PLATFORM=offscreen "$build/cerynth-observer" --prototype --exit-after-ms 1100
~~~

## Install on a Plasma desktop

~~~sh
packaging/desktop/install-user.sh            # build, install to ~/.local, menu entry, autostart
packaging/desktop/install-user.sh --apply-theme --no-autostart
~~~

This installs `cerynth-observer` and the `cerynth-desktop` launcher to `~/.local/bin`. It also adds a **Cerynth** menu entry (global shortcut Meta+A), a login autostart entry and the Cerynth Plasma colour scheme. `cerynth-desktop` connects to Guard when `$XDG_RUNTIME_DIR/cerynth-guard/guard.sock` (the user service from `scripts/guard/install-user.sh`) or `/run/cerynth-guard/guard.sock` is owned by the user. For the OS image, `packaging/desktop/install-image.sh OVERLAY` stages the binary, launcher, menu and autostart entries, colour scheme and `/etc/xdg` Plasma defaults into P1's desktop overlay tree.

## Pages and keys

| Page | Key | What it does |
|---|---|---|
| Home | Ctrl+1 | Summary (active, awaiting approval, failed, paused), session list, details. With control: **New agent** (Ctrl+N), **Terminal** (Ctrl+T), **Stop** with confirmation (Ctrl+Shift+X), **Clean up** for ended sessions. With Guard: **Pause/Resume** (Ctrl+Shift+P) |
| Timeline | Ctrl+2 | Per-session event timeline |
| Models | Ctrl+3 | Installed local models, harness install and login state, inference queue, GPU devices and queued GPU requests |
| Approvals | Ctrl+4 | Approval Center: action, exact target, full arguments, task, risk and expiry; Deny, Approve once, or approve for this task or session; standing grants with Revoke |
| Agents | Ctrl+5 | Parent/child hierarchy |
| Compare | Ctrl+6 | Side-by-side accounting for two sessions |
| Terminal | Ctrl+7 | Live output of the selected session, a line input and Ctrl+C. Attached only while the page is shown |

New agent starts either a command in a PTY (`generic_pty`, for example `bash -i`) or a harness (OpenCode, Hermes, Codex, Claude Code) with a model and a task. It also sets a CPU priority (background, normal or high: cgroup weight 50, 100 or 400), an optional memory limit (high watermark at 75 %), an optional CPU cap in percent of one CPU, and a time limit (default 60 minutes; agentd's own default is 5). agentd creates the session, applies the sandbox and budgets, and registers it with Guard. The dialog shows agentd's own error when it refuses. Commands use shell-style quoting without expansion. The program is resolved on PATH before it is sent.

New approval requests (with Guard connected) and sessions that turn failed raise a desktop notification (`org.freedesktop.Notifications`), unless `--no-notifications` is given. Requests, grants and pause states refresh every 5 s.

## Walkthrough

1. In Sessions, select Workspace review. Use Ctrl+R to toggle its simulated state. In live mode this shortcut refreshes the view.
2. Use Ctrl+2 to inspect its timeline. Click an event or press Return or Space on the focused row to return to the corresponding session. This clears any list filter that could hide it. Show all sessions removes the timeline filter.
3. Use Ctrl+5 to inspect the child agent. Select it to see the completed session.
4. Use Ctrl+6 and choose Workspace review as A and Documentation check as B. The synthetic RAM difference is +64.0 MiB. The denominator for each percentage is that session's kernel maximum.
5. Ctrl+3 shows a synthetic GPU and a queued 512 MiB request. Ctrl+4 shows that approvals are disabled in the preview. The Demo badge and synthetic banner remain visible on every page. The prototype never connects to a service.

Ctrl+1 returns to Sessions. Tab and Shift+Tab move focus. Use the view picker below 880 px. The minimum window is 400 × 500 px. The shared palette, focus outlines, plain text captions, wrapping labels and text status indicators are in Main.qml. The accent denotes the current selection and amber calls attention to caveats. Connection state is always named.

## Connecting to services

The live client follows the daemon defaults. Explicit `--agent-directory` and `--inference-directory` take precedence over `CERYNTH_AGENT_DIR` and `CERYNTH_INFERENCE_DIR`. Otherwise it uses the agentd and inferenced directories under `$XDG_STATE_HOME/cerynth`, with `~/.local/state` as the default state root. Connecting indicates the initial read. Offline means the client cleared the old snapshot and is retrying. Live indicates a current owner inventory. Individual services can still be unavailable.

Use `--select-session` for A and optionally `--compare-session` for B. The IDs must be distinct canonical session UUIDs. Use --help for all options. Treat snapshots as private even when labels have been filtered. Only use --capture, --snapshot-json and --frame-metrics with synthetic data in an owner-only directory. Each export requires --exit-after-ms and a fresh file path in a private directory on a filesystem supporting hard links. Existing paths, linked directories, preview exports and all Guard exports are rejected. Never supply credentials in command arguments.

Only supply --guard-directory when intentionally reviewing pending requests on a trusted private Guard service. Inspect the action, target, arguments, session, risk and expiry. Cancel leaves the request unchanged. Every Approve and Deny requires confirmation. A task or session approval creates a Guard grant for later requests of the same kind and target. Guard caps its lifetime and never widens it beyond the session's capabilities. Spawn requests and requests without a task cannot be approved for a task. The grant list shows each grant's use count and expiry, with Revoke. Pause withdraws the session's and its children's authority in Guard and freezes their processes when agentd supplied the systemd unit. The adapter checks visible ownership, expiry, digest and the fresh pending record. Unsupported or incomplete previews cannot be approved. A lost response has an uncertain outcome. Check the authority before acting again. The app does not automatically resend a decision. A decision already submitted in this process stays unavailable even if Guard lists it again. The client stops accepting decisions after 4,096 submissions.

## Architecture and data handling

- main.cpp selects the prototype or live adapters, routes options and writes explicit fixture exports atomically with owner-only permissions. Prototype.qml supplies synthetic data to the same Main.qml window.
- transport.h resolves relative service directories before connecting. It checks the real directory, socket ownership, permissions and Linux peer credentials. Use owner-only directories and sockets without symlinks. Bounded requests use local sockets and a 4 MiB reply limit. Other processes running under the same user remain in the trust boundary.
- monitor.cpp collects snapshots on a QtConcurrent worker. The 2 s timer allows one collection at a time. A 3.5 s budget plus bounded socket waits limits slow calls. A changed selection invalidates older results. A failed inventory clears sensitive state and the next refresh retries. Optional services can be unavailable independently.
- projection.h accepts at most 4,096 inventory rows. It filters for the current owner, limits display fields, drops arbitrary attributes, and builds an iterative hierarchy. Missing parents and cycles are marked. Indentation is capped at six levels. The real depth remains visible. Label filtering is heuristic. Keep secrets out of names.
- schemas/event-v1.schema.json and schemas/telemetry-v1.schema.json describe the reduced event and per-session accounting records the UI consumes. Upstream payloads can include additional fields. Unrecognized fields stay outside the projection. Missing event source becomes unknown. Unsupported event versions, invalid identifiers and unsafe numeric values are dropped or marked incomplete. Diagnostic gap rows are local display markers outside the service schema.
- Sequence cursors are per session. Each pass rotates through eight sessions and includes the selected session. Batches above 1,024 entries are rejected. The timeline retains 512 rows across sessions, orders a batch by sequence, suppresses duplicates and reports partial history. A denied event read removes that session’s history and cursor and marks the timeline partial. Cross-session order reflects collection order. Use the backend for complete audit history.
- Comparison reads up to two eligible sessions sequentially in one refresh. It reports RAM in binary units, cumulative CPU time, task counts and requested budgets. Unsupported accounting versions and conflicting session IDs are rejected. Missing values stay unavailable. Ratios require a positive kernel maximum. Nested totals may overlap. GPU budgets describe cooperative allocation. They provide no proof of hardware isolation.
- approvals.cpp reviews pending Guard v1alpha1 requests on a separate worker. The service owns the final decision. An eligible approval needs a supported action kind, a target without control or bidirectional-formatting characters (at most 512 characters), and arguments shown in full: compact JSON up to 2,000 characters, rendered as indented plain text. Larger or disguised requests can only be denied. The client checks the returned decision against the request. Grants and pause states are optional reads; an older Guard without them still lists requests.
- controller.cpp sends create, start or harness_start, stop, cleanup, input and output to agentd on a worker. It shows the daemon's error text (bounded, control characters removed). It polls output in 32 KiB chunks from a per-session offset while the terminal page is shown, and strips terminal escape sequences, including ones split across chunks. It keeps the last 200 KiB. Input is sent once per request and never resent. Exports are refused while control is on.

## Verification

~~~sh
export CARGO_PROFILE_DEV_DEBUG=0 CARGO_PROFILE_TEST_DEBUG=0 CARGO_INCREMENTAL=0 CARGO_BUILD_JOBS=2
cargo build --workspace --locked
bash apps/cerynth-observer/tests/verify.sh target/observer-check
~~~

The runner also runs `tests/test_control.py` (controller request shapes, quoting, errors, terminal and escape handling on a fixture socket) and `tests/control_smoke.py` (a real agentd: desktop launch inside bubblewrap, terminal round trip, stop, cleanup). The Guard smoke now also checks a session-scoped grant, its effect on the next request, revoke, and pause/resume against the real guardd. Set GUARDD to a compatible **test** daemon to include the Guard smoke. The runner reports a skip when omitted. The test-only approval-test binary is excluded by default. Use it only with the isolated fixtures. The runner starts temporary services and a loopback model fixture and renders with offscreen software Qt. See [VALIDATION.md](VALIDATION.md) for measured results, VM-specific reproduction and unresolved dependencies.
