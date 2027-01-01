#!/usr/bin/env bash
# Cerynth shell smoke test. Run from the repository root:
#   bash apps/cerynth-shell/tests/smoke.sh BUILD_DIR
# 1. Every screen in demo mode, software and GPU (RHI) rendering: no QML warnings.
# 2. If the build hosts Wayland clients: a real Qt client maps as a window.
# 3. Against real temporary agentd and guardd: loads and stays quiet.
set -euo pipefail
build=${1:?build directory}
shell=$build/cerynth-shell
[[ -x $shell ]] || { echo "no $shell" >&2; exit 2; }
work=$(mktemp -d /tmp/cerynth-shell-smoke.XXXXXX)
trap 'kill ${pids[*]:-} 2>/dev/null || true; rm -rf "$work"' EXIT
pids=()
export QT_QPA_PLATFORM=offscreen QT_FORCE_STDERR_LOGGING=1
fail=0
problems() { grep -E 'qrc:|TypeError|ReferenceError|Binding loop|is not a type|unavailable|Cannot|failed to load' "$1" | grep -v 'hardwareintegration' || true; }

tours=("" "agents" "agents:Fix the tests" "approvals" "terminal" "models" "activity" "settings" "launcher" "sheet" "menu" "lock" "toast" "agents,max" "agents,snap:left,terminal,snap:right")
for backend in software rhi; do
    for tour in "${tours[@]}"; do
        log=$work/tour.log
        if [[ $backend == rhi ]]; then
            QT_QUICK_BACKEND=rhi QSG_RHI_BACKEND=opengl "$shell" --preview --demo --tour "$tour" --exit-after-ms 1800 \
                --screenshot "$work/shot.png" >"$log" 2>&1 || { echo "FAIL [$backend] '$tour' exit $?"; fail=1; }
        else
            QT_QUICK_BACKEND=software "$shell" --preview --demo --tour "$tour" --exit-after-ms 1800 \
                --screenshot "$work/shot.png" >"$log" 2>&1 || { echo "FAIL [$backend] '$tour' exit $?"; fail=1; }
        fi
        if [[ -n $(problems "$log") ]]; then
            echo "FAIL [$backend] '$tour':"
            problems "$log" | head -5
            fail=1
        fi
    done
done
echo "Demo screens: ${#tours[@]} tours x 2 renderers checked"

# Real clients, when the compositor is built in.
if ! grep -q -- '--preview' <<<"$("$shell" --help)"; then
    echo "unexpected --help output" >&2
    exit 1
fi
cat >"$work/client.qml" <<'EOF'
import QtQuick
import QtQuick.Window
Window { width: 400; height: 260; visible: true; title: "smoke-client" }
EOF
comp_log=$work/comp.log
QT_QUICK_BACKEND=rhi QSG_RHI_BACKEND=opengl "$shell" --demo --exit-after-ms 6000 >"$comp_log" 2>&1 &
comp=$!
pids+=("$comp")
sleep 1.5
if grep -q 'Cerynth compositor listening on socket=' "$comp_log"; then
    sock=$(grep -o 'socket=cerynth-[0-9x]*' "$comp_log" | head -1 | cut -d= -f2)
    WAYLAND_DISPLAY=$sock QT_QPA_PLATFORM=wayland QT_WAYLAND_RECONNECT=0 /usr/lib/qt6/bin/qml "$work/client.qml" \
        >"$work/client.log" 2>&1 &
    pids+=("$!")
    sleep 2
    if grep -q 'smoke-client' "$work/client.log" || ! kill -0 "${pids[-1]}" 2>/dev/null; then
        echo "FAIL client did not stay connected"
        fail=1
    else
        echo "Compositor: a real Wayland client connected to $sock"
    fi
    wait "$comp" || { echo "FAIL compositor exit $?"; fail=1; }
    if [[ -n $(problems "$comp_log") ]]; then
        echo "FAIL compositor:"
        problems "$comp_log" | head -5
        fail=1
    fi
else
    wait "$comp" || true
    echo "Compositor: not built in (install qt6-wayland); skipped"
fi

# Real daemons.
repo=$(pwd)
if [[ -x $repo/target/debug/cerynth-agentd ]]; then
    state=$work/s
    mkdir -p "$state" "$work/w"
    chmod 700 "$work"
    HOME=$work XDG_RUNTIME_DIR=$work "$repo/target/debug/cerynth-agentd" --directory "$state" serve >/dev/null 2>&1 &
    pids+=("$!")
    guardd=${GUARDD:-}
    if [[ -n $guardd ]]; then
        printf 'runtime_dir = "%s/g"\nstate_dir = "%s/gs"\naudit_journald = false\npersist_sessions = false\n' "$work" "$work" >"$work/g.toml"
        HOME=$work XDG_RUNTIME_DIR=$work "$guardd" serve "$work/g.toml" >/dev/null 2>&1 &
        pids+=("$!")
    fi
    sleep 1.5
    live_log=$work/live.log
    HOME=$work XDG_RUNTIME_DIR=$work QT_QUICK_BACKEND=software "$shell" --preview --agent-directory "$state" \
        ${guardd:+--guard-directory "$work/g"} --exit-after-ms 4000 >"$live_log" 2>&1 || { echo "FAIL live exit $?"; fail=1; }
    if [[ -n $(problems "$live_log") ]]; then
        echo "FAIL live:"
        problems "$live_log" | head -5
        fail=1
    else
        echo "Live: loaded against real agentd${guardd:+ and guardd} without warnings"
    fi
fi
exit $fail
