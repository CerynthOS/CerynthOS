# Person 4 validation record

## Continuation · 2027-01-01 (Arch x86-64 host, Qt 6.12.1)

This continuation turns the read-only observer into the desktop the Phase 4 gate asks for: a user can start, supervise, approve and stop agents from the graphical environment. All previous behaviour and tests are kept. Changes stay in `apps/cerynth-observer` and the new `packaging/desktop`. No daemon, contract or lockfile changed.

### Added

| Plan item | Implementation | Evidence |
|---|---|---|
| Start and stop agents from the GUI | `controller.cpp`: New agent dialog (PTY command or harness with model and task), Stop with confirmation, Clean up | `test_control.py` (11), `control_smoke.py` against real agentd: launch with a budget (weight 400, 512 MiB, 30 min stored by agentd) ran inside `bubblewrap_systemd`, stop reached `cancelled`, cleanup, refused second stop |
| Integrated agent terminal | Terminal page: incremental output, escape stripping across chunk boundaries, line input, Ctrl+C | fixture terminal test; real round trip `echo desk-$((6*7))` → `desk-42` |
| Approval Center | Full arguments shown (so `git.push`, `credential.use`, `session.spawn` can be decided), scope once/task/session, standing grants with Revoke, Pause/Resume | `test_approvals.py` (15, incl. scopes, oversized and bidi-disguised requests); `guard_smoke.py` against real guardd: session grant skips the next prompt, revoke restores it, pause makes Guard deny, resume restores |
| Model status screen | Models page: local models, harness install/login state, inference queue, GPU | `test_model_and_harness_catalog`, `test_model_backend_error_is_shown`; models and harnesses are read on a 30 s cadence with a short budget so a slow model backend never stalls the view |
| Notifications | freedesktop notification for each new approval request and each session that turns failed; 5 s Guard refresh | manual; skipped under offscreen and with `--no-notifications` |
| Agent Home, keyboard session actions | Home summary and New agent; Ctrl+N, Ctrl+T, Ctrl+7, Ctrl+Shift+X, Ctrl+Shift+P | 7 new QML tests (`tst_Desktop.qml`) |
| Customized Plasma environment | `packaging/desktop`: `cerynth-desktop` launcher (finds Guard), menu entry with Meta+A, autostart, Cerynth colour scheme, `/etc/xdg` defaults, user and image installers | shellcheck, desktop-file-validate, staged overlay tree checked |

### Fresh execution

- `tests/verify.sh` with `GUARDD` set to the unmodified Guard build (`feat/guard-sandbox`): **26 QML, 31 client, 15 Guard adapter, 11 controller tests pass**, plus the runtime smoke, the control smoke and the Guard smoke. Offscreen repaint: 169 frames, 16.7 ms p95 (synthetic repaint timer, no display-latency claim).
- The real binary with `--control --guard-directory` against live agentd and guardd ran 4 s offscreen with no QML diagnostics.
- qmllint, qmlformat, clang-format (LLVM, 4, 110), ruff check and format, shellcheck: clean.
- Screenshots of Home, Approvals, Models, Terminal and the launcher were inspected at 1120 × 760.

### Changed behaviour (deliberate)

- A request whose arguments fit on screen (compact JSON ≤ 2,000 characters, no bidi/format characters) can now be approved. Before, any non-empty arguments blocked approval, which made `git.push` and most real requests undecidable. Larger arguments still allow only Deny. The test that encoded the old rule is replaced by `test_arguments_shown_in_full_can_be_approved`, `test_oversized_arguments_cannot_be_approved` and `test_disguised_target_cannot_be_approved`.
- Approval targets use a narrower check than exported labels. The label filter hides paths, addresses and emails, which made `fs.read /home/...` impossible to approve. Targets are shown only in the live window, and exports are refused while Guard or control is on.
- The ARM Guard build failure recorded below (`SYS_iopl`, `SYS_ioperm`) is fixed on `feat/guard-sandbox`: they are now x86-64 only. `cerynth-security` was cross-checked for aarch64 (check and clippy). A rerun on the ARM VM with the unmodified Guard is still needed to close that item.

### Still needs people or hardware

- Usability sessions with real users (protocol in `docs/desktop/usability-study.md`).
- A physical-display run: input latency, screen reader, multi-monitor.
- The recorded reference demonstration (`docs/desktop/reference-demo.md`), which needs a local model and an authenticated cloud harness.
- ARM VM rerun with the unmodified Guard.

## Previous review · 2027-01-01 (ARM64 VM)

**Ready for teammate review and client integration.** All ten client tasks have test coverage. Unmodified ARM Guard integration, the nested accounting demonstration and two workspace gates remain open. The verification below ran on the Linux ARM64 VM over SSH with Qt 6.10.2. All working changes remain unstaged in `apps/cerynth-observer`. The private evidence directory is `target/p4.review.FtAuym`. See [README.md](README.md) for the production build and graphical launch commands.

### Branches and scope

A fetch of all configured remotes and tags succeeded. `feat/person4-observer` and `origin/main` are both at `71363ab`. The runtime branch `71c8f6b` is already an ancestor. The platform branch `bf427ae` adds optional workspace and platform limits and telemetry. The client reads a restricted set of fields and requires no changes for these additions. The Guard branch `884ecf8` supplies the v1alpha1 service and adds a unit field to agent registration. Neither branch changes the observer directory. No merge, shared contract edit, lockfile change, scheduler change, commit or push was needed. No pre-existing observer files were removed. The original tree and the full diff including additions were recorded privately before edits.

The final Git inventory contains five modified tracked files and 17 untracked files, all in the observer directory. Of those, 13 changed during this continuation. The private `before.patch` and `final.patch` include untracked additions. Release binaries, coverage data, test-only render harnesses, screenshots and logs stay outside the proposed changes. The temporary unmodified Guard build copy was removed after its errors were recorded.

### Results by task

| Task | Current result | Evidence |
|---|---|---|
| 1. Desktop navigation | Passed offscreen | All six pages, compact picker, shortcuts, filter clearing and returning to a selected session by keyboard |
| 2. Design system | Passed offscreen | Contrast and focus checks, corrected search hint and restored selectable list height at 400 × 500 |
| 3. Clickable prototype | Passed | Simulated state changes, timestamps, budgets, GPU device and queued request. Approval controls stay off. Launch bypasses the service adapters |
| 4. Telemetry and event schemas | Passed with fixtures | Schema round trip, version and ID checks, ordered events, duplicate handling, retention limits and diagnostic gaps |
| 5. Session list | Passed | Real daemon inventory plus fixture tests for filters, oversize input, revocation and conflicting owners |
| 6. Details and timeline | Passed | Real session events and fixture checks for selection, partial history, isolated read rejection and cursor removal |
| 7. Live resources | Partial integration | Real inference coordinator with synthetic input. Kernel accounting and GPU values tested on private fixtures. Nested accounting and physical GPU admission remain unverified |
| 8. Approval UI | Partial integration | QML confirmation and stale cancellation, private sockets, and real agentd with an ARM-adjusted Guard test daemon. Unmodified Guard does not build on this VM |
| 9. Multi-agent view | Passed | Navigation and two real registry entries. Cycles, missing parents, hidden owners and 1,500 levels tested with fixtures |
| 10. Resource comparison | Passed with fixtures | Both pickers operated by keyboard. Separate maxima, signed RAM delta, zero values and mismatched accounting checked. A real nested pair remains unverified |

### Fresh execution

- **57 named observer tests passed** with no skips. The 17 QML tests use a synthetic backend. Qt reports 19 passes including initialization and cleanup. The remaining 29 native client and 11 Guard adapter tests use local socket fixtures. The two service smokes are separate. See `verify.log` and `verified/check.*/ui.log`.
- GCC/gcov counted **658 of 699 native lines (94.1%)** in the fresh `verified` build. Counts include hand-written client C++ and headers only. See `lines.log`. The independent historical recount produced 609 of 647 (94.1%).
- Release built with test binaries disabled. The preview and disconnected client launched offscreen. A production smoke with real temporary agentd and inferenced used two synthetic sessions and a loopback model. It checked actual session events, inference metrics, a rendered screenshot and private exports. The isolated pressure sample and model reply are synthetic. The forced repaint run reported 171 frames and 18.35 ms p95. This is a VM measurement, with no claim about display latency.
- Offscreen screenshots were inspected for all six pages at 400 × 500 and 1120 × 760. Separate synthetic pending and confirmation dialogs and the disconnected Release window were inspected. Physical display, X11 forwarding, screen-reader behavior, long-duration memory and hardware isolation remain unverified.
- `qmllint`, runtime diagnostic checks, `qmlformat`, clang-format 21, Ruff lint and format, shell syntax and whitespace checks passed. The locked workspace build and check and Rust format passed. Rust passed 272 with 3 ignored. Python tools passed 36 with 1 skipped.
- The existing adjusted Guard fixture passed approve, deny, replay and incorrect digest rejection with agentd. Five separate filtered approval tests from that fixture passed, with 29 filtered out. No target action ran. An independent, unmodified archive of the Guard branch with the pinned scx source failed the locked offline check in `cerynth-security` on `SYS_iopl` and `SYS_ioperm`. See `guard-arm.log`. This needs a Guard owner fix.
- The legacy smoke failed before Observer started at `tools/observer_runtime_smoke.py:38`. A separate temporary agentd launch confirmed the nested CPU accounting scheduler check. The VM retained its enabled sched_ext scheduler. Platform and runtime owners need to qualify that path. No scheduler override was tried.
- Strict Clippy failed with five missing error-documentation diagnostics and one identical match-arm diagnostic in unchanged `cerynth-ipc`. The current Cargo audit reported **9 advisories and 13 warnings** on unchanged `Cargo.lock`. In addition to the five historical IDs below, it reported RUSTSEC-2026-0752, RUSTSEC-2026-0740 and RUSTSEC-2026-0724 for zbus 5.15.0 and RUSTSEC-2026-0741 for zvariant 5.11.0. Workspace dependency owners need to resolve these. The audit does not cover Qt or Python.

### Security disposition

The original scanner found 18 pre-existing matches outside the observer. Three provider patterns came from task names, three address patterns from package versions, and four home paths from fixed sandbox locations. Eight credential-pattern matches were references, generated values, test data or command syntax. The one observer match is a label-filtering regular expression. No actual secret or personal path was identified in the 22 proposed files. All 22 were included. A second check for key formats, long strings, contact details and authorization literals matched only two relative build or dependency paths, two test function names, the same filter expression and a reserved example domain. The full repository scan excluded four other entries. Matches were classified without printing matched values. Pattern scanning cannot guarantee that arbitrary free text is safe to share.

The client checks owner-only real directories, socket type and mode, and same-UID Linux peer credentials. The tests exercise positive peer checks and unsafe permission rejection. No second user or privileged identity switch was used. Same-UID processes remain inside the trust boundary. Conflicting owner rows are excluded. A denied history removes only its own events and cursor. A failed inventory clears the full visible snapshot. Malformed GPU reports are unavailable. Versioned or session-tagged accounting must match the expected version and session. Current agentd accounting is untagged and relies on the request-specific socket exchange.

Guard decisions require a fresh matching request and owner, the exact action digest, expiry and an explicit one-time choice. Duplicate IDs across sessions fail closed. Hidden arguments prevent approval even with a correct digest. The response must match risk and expiry as well as ID, digest, session and verdict. Repeated submissions remain suppressed after refresh. Guard is the authority for replay enforcement. The smoke test checked replay against a running daemon. Persistence across daemon restarts was not tested. Exports require a new path in a private directory and publish a completed owner-only file without replacing an existing destination. Guard and preview modes reject exports.

## Historical baseline and milestones

### Scope and baseline

Work used the existing authenticated Linux VM terminal and the existing repository. The clean original main at 05b61be lacked the native application and required services. Its build and check passed, with 101 Rust tests passing and 3 ignored. Formatting and strict lint already failed there. The implementation branch feat/person4-observer starts at the previously fetched origin/main (71363ab). It preserves the original local main. All source changes are under apps/cerynth-observer. No backend, policy, lockfile or system scheduler changes were made in the workspace.

On 71363ab, locked build, check and formatting passed. An initial Rust run encountered a busy authority transaction during the persisted binding test. A full rerun passed 272 and ignored 3. The baseline tools suite passed 35 and skipped 2. The existing Qt client built and started offscreen. The original accounting smoke failed before the client launched. Strict Clippy also failed before the client changes.

### Incremental results

Counts are cumulative per checkpoint. UI counts exclude Qt initialization and cleanup. Client refers to Python tests that launch the native observer on private socket fixtures. Guard refers to separate decision adapter tests. The directory labels identify VM test logs. Initial list and detail work preceded receipt of the exact weekly grouping. Those tasks were revisited and tested under Week 2 after the Week 1 contracts.

| Week / task | Evidence and checks | UI / client / Guard | Log |
|---|---|---|---|
| 1 / 1. Desktop navigation | Keyboard shortcuts, refresh, invalid page and focusable controls | 1 / – / – | nav2 |
| 1 / 2. Design system | Compact and wide layouts, service states, text contrast ≥4.5 against the panel | 3 / – / – | theme |
| 1 / 3. Clickable prototype | Two synthetic sessions, selection and state transitions. Two of eight socket cases still failed pending task 4 | 6 / 6 of 8 / – | prototype |
| 1 / 4. Telemetry and events | Fixed retention and projection issues. Versioned round trip, malformed and oversize input, ordering, duplicates, gaps and 600 records bounded to 512 | 6 / 10 / – | schemas |
| 2 / 5. Session list | Search, 400-row sample, excessive inventory, revoked ownership, control characters and removal | 6 / 13 / – | sessions2 |
| 2 / 6. Details and timeline | Selection changes, session-scoped history, missing sessions and removal of old events | 7 / 13 / – | timeline |
| 2 / 7. Live resources | 1,000 synthetic UI updates, missing and zero values, denied accounting, disconnection and recovery | 8 / 16 / – | live |
| 3 / 8. Approval UI | Confirmation, denial, expiry, changed and duplicate requests, hidden data, busy state, endpoint permissions and authority rejection | 9 / 16 / 6 | approval3 |
| 3 / 9. Multi-agent view | Missing, invalid and cyclic ancestry, filtered parent identifiers and a 1,500-node chain | 10 / 17 / 6 | agents2 |
| 3 / 10. Comparison | Same refresh, different limits, zero GPU budget, signed RAM difference, unavailable ratios and foreign peer exclusion | 11 / 18 / 6 | compare |
| 4 / Integration | Export permissions, symlink rejection, Guard export restrictions, sensitive labels and cache clearing. Added a prototype event-to-comparison test | 12 / 22 / 6 | integration5 and verify3.log |

The prior run passed **40 named tests**. Qt reports 14 including two lifecycle hooks. Prototype and offline launches also passed. The Release build launched the prototype with OBSERVER_TESTS disabled. C++ warnings are errors. QML lint, runtime diagnostics, clang-format, qmlformat, Ruff checks and formatting passed. GCC line instrumentation covered 609/647 (94.1%) across hand-written Observer C++ and project headers. This excludes Qt, generated files, QML, Python and Rust. No claim of branch coverage.

### Earlier integration evidence and limits

- tests/runtime_smoke.py starts real agentd and inferenced with two created synthetic sessions and a loopback model fixture. It verifies session events, agent visibility, inference samples, pressure version, a rendered PNG, private file modes and exclusion of the fixture grant, prompt and workspace path. The fixture supplies pressure data. No model weights or user workloads are required.
- In one 2.6 s offscreen software-rendering run, 170 frames were reported with a 17.74 ms p95 interval (verify2.log). This measures forced repaints in a VM. Physical display latency, screen reader behavior, long-duration resident memory, real GPU enforcement and kernel-level isolation were not measured. Buffer limits and repeated updates were tested separately.
- tests/guard_smoke.py exercises the native decision adapter with agentd and a test build of Guard. An unmanaged request was rejected. A synthetic managed target exercised one-time approval, denial, replay rejection and rejection of a modified digest. No target action was executed. QML confirmation is tested separately. Guard validated the response independently. Five filtered Guard approval tests passed. Peer and owner checks remain in the daemon and registry. No cross-user login was used.
- Guard is absent at 71363ab. The locally available Guard revision 884ecf8 uses two x86-only syscall constants that fail to compile on this ARM VM. Only an isolated test archive was adjusted, with its workspace limited to the two required members and x86-only constants conditionally compiled. The integration result applies to that build. An upstream ARM fix and a rerun against an unmodified service are outstanding.
- tools/observer_runtime_smoke.py failed at the daemon readiness assertion on line 38 on the baseline and final build. The experimental nested CPU accounting path requires sched_ext to be disabled (services/cerynth-agentd/src/resources.rs). It is enabled on this VM. The original nested accounting and associated queued/admitted GPU demonstration remain unverified. The isolated daemon check covers a smaller workflow.

### Earlier workspace gates and security review

At each of the four milestones, Rust passed 272 with 3 ignored, and Python tools passed 36 with 1 skipped. Locked check, Rust formatting, QML lint and whitespace checks passed. The locked workspace build passed. Two gates remained red throughout.

- Strict Clippy failed in cerynth-ipc with six existing diagnostics involving missing error documentation and identical match arms.
- cargo-audit reported five advisories against the unchanged workspace lockfile and 13 warnings. The findings were RUSTSEC-2026-0344 (ruzstd 0.8.3), RUSTSEC-2026-0649, RUSTSEC-2026-0650 and RUSTSEC-2026-0659 (serde_json 1.0.151), and RUSTSEC-2026-0592 (url 2.5.8). Dependency owners need to review and update these packages. This audit covers Rust dependencies. It does not establish system Qt or Python package security.

The review covered modified and untracked files, input validation, permissions, denial and reconnection, stale decisions, output paths, bounded collection and backend ownership. No changes to other owners' code are included. A local regular-expression scan of tracked and non-ignored untracked text found 18 pre-existing hits and one additional hit in the label redaction expression in projection.h. Manual inspection identified the new hit as pattern text. Four entries were excluded. This is a heuristic check, with no guarantee for arbitrary labels, ignored artifacts or binary data. Logs stay in the VM. Avoid publishing fixture output.

## Reproduce from the VM repository root

The following paths use the existing staged tools and a fresh private verification directory. The staged Qt environment supplies tool, import and library paths. For a fresh machine with system packages use the README instead. The test runner configures and builds the native targets, runs QML, disconnected and prototype checks, both Python suites, service checks and whitespace validation. The Rust, style, scan and legacy checks below are independent. Run each separately so that an inherited failure does not mask later results.

~~~sh
umask 077
export P4LOG=target/p4.gJKb6s
run=$(mktemp -d target/p4.check.XXXXXX)
app=apps/cerynth-observer
. "$P4LOG/setup.sh"
B="$run/build"
export PATH="$HOME/.cargo/bin:$PATH" PYTHONDONTWRITEBYTECODE=1
export PYTHONPATH="$P4LOG/json/usr/lib/python3/dist-packages"
export GUARDD="$P4LOG/guard/target/debug/cerynth-guardd"
export CARGO_PROFILE_DEV_DEBUG=0 CARGO_PROFILE_TEST_DEBUG=0 CARGO_INCREMENTAL=0 CARGO_BUILD_JOBS=2
cargo build --workspace --locked
cmake -S "$app" -B "$B" -DCMAKE_FIND_ROOT_PATH="$PWD/$P4LOG/qt" -DOBSERVER_TESTS=ON
bash "$app/tests/verify.sh" "$B"
cargo test --workspace --locked --no-fail-fast -- --test-threads=1
cargo check --workspace --all-targets --locked
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --all-features --locked -- -D warnings
python3 -m unittest discover -s tools -p 'test_*.py'
"$P4LOG/audit/bin/cargo-audit" audit
python3 "$P4LOG/scan.py" > "$run/scan.log"
tail -1 "$run/scan.log"
git diff --check
export RUFF_CACHE_DIR="$run/ruff-cache"
"$P4LOG/format/tool/bin/ruff" check "$app/tests"
"$P4LOG/format/tool/bin/ruff" format --check "$app/tests"
clang-format-21 --dry-run -Werror -style='{BasedOnStyle: LLVM, IndentWidth: 4, ColumnLimit: 110}' "$app"/*.cpp "$app"/*.h "$app/tests"/*.cpp
for f in "$app"/*.qml "$app/tests"/*.qml
do
    qmlformat "$f" | cmp - "$f"
done
python3 -B tools/observer_runtime_smoke.py --observer "$B/cerynth-observer" --output "$run/observer-final.json"
~~~

For native line coverage use GCC and gcov. The helper reads the instrumented build tree. A new build directory gives a fresh set of counters.

~~~sh
cov="$run/coverage"
cmake -S "$app" -B "$cov" -DCMAKE_FIND_ROOT_PATH="$PWD/$P4LOG/qt" -DOBSERVER_TESTS=ON -DCMAKE_CXX_FLAGS=--coverage -DCMAKE_EXE_LINKER_FLAGS=--coverage
bash "$app/tests/verify.sh" "$cov"
python3 "$app/tests/native_coverage.py" "$cov"
~~~

### Isolated Guard fixture on ARM

Only use this archived adjustment for a test fixture. The existing adjusted daemon was reused for this review. To reconstruct it from the already available Git object on this VM, use a fresh temporary directory. The adjustment below applies only to the archived test copy. Do not deploy the resulting binary. This build needs the Rust dependency cache or registry access.

~~~sh
fixture=$(mktemp -d "$P4LOG/guard-test.XXXXXX")
git archive 884ecf8 Cargo.toml Cargo.lock crates/cerynth-security services/cerynth-guardd packaging/guard | tar -x -C "$fixture"
(
    set -e
    cd "$fixture"
    sed -i '/^members = /,/^]/c members = ["crates/cerynth-security", "services/cerynth-guardd"]' Cargo.toml
    sed -i '/libc::SYS_iopl,\|libc::SYS_ioperm,/i        #[cfg(target_arch = "x86_64")]' crates/cerynth-security/src/confine.rs
    cargo test -p cerynth-guardd --lib approval -- --test-threads=1
    cargo build -p cerynth-guardd --bin cerynth-guardd
)
GUARDD="$fixture/target/debug/cerynth-guardd" bash "$app/tests/verify.sh" "$B"
~~~

The VM evidence directory contains per-task logs, week1 through week4, the final workspace rerun, verify3.log, production.log, coverage-test and legacy-final.log. Use the sanitized summaries above when sharing results.
