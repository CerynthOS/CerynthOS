# Cerynth shell

The CerynthOS desktop environment. It is a Wayland compositor written in Qt Quick: real applications (Konsole, Dolphin, Firefox, anything that speaks Wayland) open as windows inside it, next to the built-in agent apps. The same desktop can run three ways:

| How | Command | What you get |
|---|---|---|
| Login session | choose **Cerynth** at the login screen (`packaging/desktop/install-system.sh`) | The whole screen. `cerynth-session` starts the shell under cage or KWin, which own the display and input through logind |
| In a window | `cerynth-shell` | The full desktop nested inside your current desktop, hosting its own apps. Good for trying it out |
| Preview | `cerynth-shell --preview` | The desktop without hosting apps (apps you start open on the host). Works without qt6-wayland |

`--demo` swaps the agent services for a synthetic set (five agents, two approval requests, models, a terminal transcript), so the desktop can be shown anywhere. `--fullscreen` fills the screen.

![Desktop](../../docs/desktop/screenshots/desktop.png)

## What is on screen

- **Terrain.** The background is a live contour map. Each running agent raises a hill, higher as it works harder; contours turn gold around an agent that waits for you, and a gold ring breathes on its marker. Click a marker to open the agent. On GPUs it is a fragment shader (`shaders/terrain.frag`); with software rendering the same field is computed once on the CPU.
- **Top bar.** The mark opens the launcher. Workspace pills, the focused window, the time, the agent count with a CPU trace, Guard (gold with a count when requests wait), network, battery and the person's menu.
- **Dock.** Agents, Approvals, Agent terminal, Models, Activity; then a terminal, file manager, browser and editor found on the system; then other running apps; Settings and All apps. A line marks open windows.
- **Launcher** (Meta). One line: type to find an app, or press Shift+Return to hand the words to a new agent.
- **Guard sheet** (Meta+A). Requests in plain words first ("Wants to push to origin/main"), the exact arguments underneath, a choice of how long the answer lasts (once, this task, this session), Allow or Deny; standing permissions with Revoke; paused agents with Resume.
- **Windows.** Server-side title bars for every app, move, resize from any edge, double-click to maximize, drag to an edge to snap, minimize to the dock, four workspaces, Alt+Tab.
- **Notifications** for new requests, failed agents and started agents; do not disturb in the menu.
- **Lock screen** (Meta+L). The windows disappear, the terrain dims, the time takes the screen; PAM checks the account password (`/etc/pam.d/cerynth-shell`, or `vlock`/`login` until it is installed).

Built-in apps: **Agents** (list by what needs you, detail with memory, tasks, CPU time, limits and recent events, Terminal/Pause/Stop/Clean up, and the New agent form with harness, folder, model, task, priority and limits), **Approvals**, **Agent terminal**, **Models** (local models, harnesses, inference queue, GPU), **Activity** and **Settings** (calm motion, contour density, keyboard, about).

Keys: Meta launcher, Meta+A Guard, Meta+N new agent, Meta+T agent terminal, Meta+Return terminal app, Meta+L lock, Meta+Q close, Meta+Up/Down maximize/minimize, Meta+Left/Right snap, Meta+1…4 workspaces, Meta+Shift+Left/Right move window, Alt+Tab. Nested in another desktop, Ctrl+Alt works wherever Meta is listed.

## Design

Night terrain of the Ceryneian highlands. Lichen `#17262B` and moss `#24393B` grounds, jade `#6FB7A1` contours and focus, antler gold `#E3B862` only for what needs the person, heather `#B59AC9` for agent identity, rose `#EE7C86` for refusal and failure, moon `#E8EEF0` text. Schibsted Grotesk for the interface, Instrument Serif for display moments (clock, app titles, the launcher line), JetBrains Mono only in terminals and exact arguments. Fonts are bundled under the SIL Open Font License (`fonts/OFL-*.txt`). Radius follows hierarchy: windows 14, panels 12, controls 8. Motion answers actions; Calm motion in the menu stops the terrain and animations. Tokens live in `qml/Theme.qml`.

## Build

Needs Qt 6.6+ with Quick, Quick Controls 2, ShaderTools, Svg, DBus and Concurrent, plus `pam`. For hosting apps also Qt WaylandCompositor (`qt6-wayland` on Arch); without it the build is preview-only and says so.

~~~sh
cmake -S apps/cerynth-shell -B target/shell -DCMAKE_BUILD_TYPE=Release
cmake --build target/shell -j
target/shell/cerynth-shell --demo            # nested, synthetic agents
~~~

Install for your user: `packaging/desktop/install-user.sh`. Install as a login session with the SDDM theme: `packaging/desktop/install-system.sh`. Stage into the OS image: `packaging/desktop/install-image.sh OVERLAY`.

## How it connects

The shell reuses the observer's clients (`../cerynth-observer/monitor.cpp`, `approvals.cpp`, `controller.cpp`), so it has the same protections: owner-only sockets with peer-credential checks, bounded replies, no automatic retries of decisions or input, exports only for demo data. It finds agentd and inferenced under `$XDG_STATE_HOME/cerynth` and Guard at `$XDG_RUNTIME_DIR/cerynth-guard` or `/run/cerynth-guard`. `native.cpp` adds system status (`/proc`, `/sys`), the application list (XDG desktop entries), launching apps as clients of this compositor (Wayland-only environment, no shell), PAM, global shortcuts (Meta and Alt+Tab never reach clients), logind power actions and the image providers for icons, glyphs and the CPU terrain.

## Tests

~~~sh
bash apps/cerynth-shell/tests/smoke.sh target/shell
~~~

Fifteen demo tours (every app, the launcher, Guard sheet, menu, lock screen, notifications, maximize and snapping) on software and GPU rendering must load without QML warnings; a real Wayland client must connect to the compositor; and, with `target/debug/cerynth-agentd` built (and `GUARDD` set), the shell must run against real daemons without warnings. Screenshots of the demo are in `docs/desktop/screenshots`.

## Limits

- Client windows have square bottom corners; only built-in apps are fully rounded.
- No XWayland: X11-only applications do not start inside the shell.
- No screen sharing, portals, tablet or touch gestures, multi-monitor layout or fractional scaling yet.
- The CPU terrain does not show agent hills; the GPU shader does.
- Direct DRM/KMS (`CERYNTH_DIRECT=1`) needs permission to read input devices; the default session uses cage or KWin for that.
