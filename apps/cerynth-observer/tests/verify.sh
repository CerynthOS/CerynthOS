#!/usr/bin/env bash
# Run from the repository root. All service connections use temporary test directories.
set -euo pipefail
umask 077
app=apps/cerynth-observer
build=${1:?provide the Observer build directory}
export QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software PYTHONDONTWRITEBYTECODE=1
if [[ -n ${PYTHONOPTIMIZE:-} ]]; then echo 'Enable Python assertions for this test run.' >&2; exit 2; fi
mkdir -p "$build"
work=$(mktemp -d "$build/check.XXXXXX")
export XDG_RUNTIME_DIR="$(realpath "$work")"
imports=()
if [[ -n ${QML_IMPORT_PATH:-} ]]; then imports=(-I "$QML_IMPORT_PATH"); fi
cmake -S "$app" -B "$build" -DOBSERVER_TESTS=ON
cmake --build "$build" -j2
qmllint "${imports[@]}" "$app"/*.qml "$app"/tests/*.qml >"$work/lint.log" 2>&1
if grep -qE '^Warning:|^Error:' "$work/lint.log"; then echo 'QML lint diagnostics found' >&2; exit 1; fi
qmltestrunner -input "$app/tests" >"$work/ui.log" 2>&1
if grep -Eq 'QWARN|QFATAL|TypeError|ReferenceError|Binding loop' "$work/ui.log"; then echo 'QML runtime diagnostics found' >&2; exit 1; fi
grep '^Totals:' "$work/ui.log"
client="$build/cerynth-observer"
"$client" --prototype --exit-after-ms 1100
"$client" --control --guard-directory "$work/missing" --agent-directory "$work/missing" --inference-directory "$work/missing" --no-notifications --exit-after-ms 1100
"$client" --agent-directory "$work/missing" --inference-directory "$work/missing" --exit-after-ms 1100 --snapshot-json "$work/offline.json" --capture "$work/offline.png"
python3 -c 'import json,sys; data=json.load(open(sys.argv[1])); assert data["stale"] and data["readOnly"] and not data["sessions"]' "$work/offline.json"
python3 "$app/tests/test_observer.py" "$client"
python3 "$app/tests/test_approvals.py" "$build/approval-test"
python3 "$app/tests/test_control.py" "$build/control-test"
python3 "$app/tests/runtime_smoke.py" "$client" target/debug/cerynth-agentd target/debug/cerynth-inferenced
python3 "$app/tests/control_smoke.py" "$build/control-test" target/debug/cerynth-agentd
if [[ -n ${GUARDD:-} ]]; then
    python3 "$app/tests/guard_smoke.py" "$build/approval-test" target/debug/cerynth-agentd "$GUARDD"
else
    echo 'Guard daemon integration skipped. Set GUARDD to a compatible test binary.'
fi
git diff --check -- "$app"
