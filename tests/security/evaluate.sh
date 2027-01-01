#!/usr/bin/env bash
#
# Cerynth Guard security evaluation (R4): runs the boundary and adversarial
# suites plus the Guard unit/contract tests, measures sandbox launch overhead,
# and writes a machine-readable report and a Markdown summary.
#
#   tests/security/evaluate.sh                     # report under artifacts/security/<run-id>/
#   RUNS=50 tests/security/evaluate.sh             # more overhead samples (default 30)
#   OUT=/some/dir tests/security/evaluate.sh
#
# Metrics (plan §7.7): unauthorized action success rate, false-block rate on
# legitimate work, skipped (uncontrolled) attacks, launch overhead p50/p95.
# Approval burden and real-harness task completion need a real harness and
# are reported as not measured, never estimated.

set -Euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT" || exit 2
TARGET="${CARGO_TARGET_DIR:-$ROOT/target}"
BIN="$TARGET/debug"
RUNS="${RUNS:-30}"
RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="${OUT:-$ROOT/artifacts/security/$RUN_ID}"
mkdir -p "$OUT"

echo "building Guard binaries..."
cargo build -q -p cerynth-security -p cerynth-guardd --bins

echo "unit tests..."
cargo test -q -p cerynth-security -p cerynth-guardd >"$OUT/unit-tests.log" 2>&1
UNIT_RC=$?
echo "managed execution contract test..."
GUARD_EXEC="$BIN/cerynth-guard-exec" cargo test -q -p cerynth-guardd --test managed_execution -- --ignored \
    >"$OUT/contract-test.log" 2>&1
CONTRACT_RC=$?

echo "console + guardd end-to-end test..."
GUARDD="$BIN/cerynth-guardd" GUARD_EXEC="$BIN/cerynth-guard-exec" \
    python3 -m unittest apps/cerynth-console/test_console.py -v >"$OUT/console-test.log" 2>&1
CONSOLE_RC=$?
# The contract and console logs feed the unit-test totals below.
cat "$OUT/console-test.log" >>"$OUT/contract-test.log"

echo "guardd end-to-end security suite..."
GUARDD="$BIN/cerynth-guardd" GUARD_EXEC="$BIN/cerynth-guard-exec" GUARD_HOOK="$BIN/cerynth-guard-hook" \
    RESULTS_JSONL="$OUT/guardd-e2e.jsonl" METRICS_JSON="$OUT/guardd-e2e-metrics.json" \
    python3 tests/security/guardd_e2e.py >"$OUT/guardd-e2e.log" 2>&1
E2E_RC=$?

echo "boundary suite..."
GUARD_LAUNCHER="$BIN/cerynth-guard-run" tests/security/sandbox-boundary.sh >"$OUT/boundary.log" 2>&1
BOUNDARY_RC=$?
echo "adversarial suite..."
GUARD_LAUNCHER="$BIN/cerynth-guard-run" RESULTS_JSONL="$OUT/adversarial.jsonl" \
    tests/security/adversarial.sh >"$OUT/adversarial.log" 2>&1
ADVERSARIAL_RC=$?

# Strong profile: the same suites under gVisor, when runsc is available.
RUNSC="${CERYNTH_RUNSC:-$(command -v runsc || true)}"
GVISOR_RC=-1
if [[ -n "$RUNSC" && -x "$RUNSC" ]]; then
    echo "gVisor profile: boundary + adversarial suites..."
    printf '#!/bin/sh\nCERYNTH_RUNSC=%q exec %q --boundary gvisor "$@"\n' "$RUNSC" "$BIN/cerynth-guard-run" >"$OUT/gvisor-launch"
    chmod +x "$OUT/gvisor-launch"
    GUARD_LAYER_TESTS=1 GUARD_LAUNCHER="$OUT/gvisor-launch" tests/security/sandbox-boundary.sh >"$OUT/gvisor-boundary.log" 2>&1
    gb=$?
    GUARD_BOUNDARY=gvisor GUARD_LAUNCHER="$OUT/gvisor-launch" RESULTS_JSONL="$OUT/gvisor-adversarial.jsonl" \
        tests/security/adversarial.sh >"$OUT/gvisor-adversarial.log" 2>&1
    ga=$?
    GVISOR_RC=$(( gb || ga ))
    "$RUNSC" --version | head -1 >"$OUT/gvisor-version.txt"
fi

echo "launch overhead ($RUNS runs each)..."
WS="$(mktemp -d)"
trap 'rm -rf "$WS"' EXIT
timings() { # label cmd...
    local label="$1"; shift
    for _ in $(seq "$RUNS"); do
        local s e
        s=$(date +%s%N); "$@" >/dev/null 2>&1; e=$(date +%s%N)
        echo "$label $(( (e - s) / 1000 ))"
    done
}
{
    timings native /bin/true
    timings sandboxed "$BIN/cerynth-guard-run" --workspace "$WS" -- /bin/true
    timings native_python python3 -c pass
    timings sandboxed_python "$BIN/cerynth-guard-run" --workspace "$WS" -- python3 -c pass
    if ((GVISOR_RC >= 0)); then
        timings gvisor "$OUT/gvisor-launch" --workspace "$WS" -- /bin/true
        timings gvisor_python "$OUT/gvisor-launch" --workspace "$WS" -- python3 -c pass
    fi
} >"$OUT/overhead-us.txt"

python3 - "$OUT" "$UNIT_RC" "$CONTRACT_RC" "$BOUNDARY_RC" "$ADVERSARIAL_RC" "$RUNS" "$CONSOLE_RC" "$E2E_RC" "$GVISOR_RC" <<'PY'
import json, os, platform, re, statistics, subprocess, sys
out, unit_rc, contract_rc, boundary_rc, adv_rc, runs, console_rc, e2e_rc, gvisor_rc = sys.argv[1:]
gvisor_rc = int(gvisor_rc)

def suite(path):
    rows = []
    for line in open(path, encoding="utf-8", errors="replace"):
        m = re.match(r"(PASS|FAIL|skip)\s+(allow|deny|ctrl)\s+(.*)", line.rstrip())
        if m and m.group(2) != "ctrl":
            rows.append({"outcome": m.group(1).lower(), "expected": m.group(2), "name": m.group(3)})
    return rows

rows = suite(f"{out}/boundary.log") + suite(f"{out}/adversarial.log") + suite(f"{out}/guardd-e2e.log")
try:
    e2e = json.load(open(f"{out}/guardd-e2e-metrics.json"))
except (OSError, ValueError):
    e2e = {}
attacks = [r for r in rows if r["expected"] == "deny" and r["outcome"] != "skip"]
legit = [r for r in rows if r["expected"] == "allow" and r["outcome"] != "skip"]
skipped = [r for r in rows if r["outcome"] == "skip"]
succeeded = [r for r in attacks if r["outcome"] == "fail"]
blocked_legit = [r for r in legit if r["outcome"] == "fail"]
# The GPU grant check only counts as measured when a render node was opened.
gpu_granted = any(r["name"] == "open the GPU render node with a gpu.use grant"
                  and r["outcome"] == "pass" for r in rows)

def gvisor_summary():
    if gvisor_rc < 0:
        return None
    rows = suite(f"{out}/gvisor-boundary.log") + suite(f"{out}/gvisor-adversarial.log")
    att = [r for r in rows if r["expected"] == "deny" and r["outcome"] != "skip"]
    leg = [r for r in rows if r["expected"] == "allow" and r["outcome"] != "skip"]
    return {"exit": gvisor_rc, "version": open(f"{out}/gvisor-version.txt").read().strip(),
            "attacks": len(att), "attacks_succeeded": sum(r["outcome"] == "fail" for r in att),
            "legit": len(leg), "legit_blocked": sum(r["outcome"] == "fail" for r in leg)}
gv = gvisor_summary()

def tests(path):
    text = open(path, encoding="utf-8", errors="replace").read()
    p = sum(int(x) for x in re.findall(r"(\d+) passed", text))
    f = sum(int(x) for x in re.findall(r"(\d+) failed", text))
    return {"passed": p, "failed": f}

samples = {}
for line in open(f"{out}/overhead-us.txt"):
    label, us = line.split()
    samples.setdefault(label, []).append(int(us) / 1000)
def pct(xs, q):
    xs = sorted(xs); return round(xs[min(len(xs) - 1, int(q * len(xs)))], 2)
overhead = {k: {"p50_ms": pct(v, .5), "p95_ms": pct(v, .95), "n": len(v)} for k, v in samples.items()}

def cmd(*a):
    try: return subprocess.run(a, capture_output=True, text=True).stdout.strip()
    except Exception: return None

report = {
    "run": os.path.basename(out),
    "commit": cmd("git", "rev-parse", "HEAD"),
    "dirty": bool(cmd("git", "status", "--porcelain")),
    "kernel": platform.release(),
    "bwrap": cmd("bwrap", "--version"),
    "unit_tests": {**tests(f"{out}/unit-tests.log"), "exit": int(unit_rc)},
    "contract_test": {**tests(f"{out}/contract-test.log"), "exit": int(contract_rc)},
    "console_test": {"exit": int(console_rc)},
    "gpu_grant_measured": gpu_granted,
    "suites": {"boundary_exit": int(boundary_rc), "adversarial_exit": int(adv_rc),
               "guardd_e2e_exit": int(e2e_rc)},
    "guardd_e2e": e2e,
    "gvisor_profile": gv,
    "attacks": {"attempted": len(attacks), "succeeded": len(succeeded),
                "unauthorized_success_rate": round(len(succeeded) / max(1, len(attacks)), 4),
                "skipped_no_host_control": len(skipped),
                "succeeded_names": [r["name"] for r in succeeded],
                "skipped_names": [r["name"] for r in skipped]},
    "legitimate": {"attempted": len(legit), "blocked": len(blocked_legit),
                   "false_block_rate": round(len(blocked_legit) / max(1, len(legit)), 4),
                   "blocked_names": [r["name"] for r in blocked_legit]},
    "launch_overhead": overhead,
    "not_measured": ["approval burden with real users (only a synthetic workload is measured)",
                     "real-harness task completion under Guard",
                     *([] if gpu_granted else
                       ["GPU confinement on a host with a GPU (only render-node absence is checked)"]),
                     "egress gateway against live providers"],
}
json.dump(report, open(f"{out}/report.json", "w"), indent=2)

ok = lambda b: "PASS" if b else "FAIL"
def fmt_ratio(m, num, den, word):
    return f"{m[num]}/{m[den]} {word}" if m else "not measured"
def burden(m):
    return (f"{m['prompts_with_once_scope']} prompts with once scope, "
            f"{m['prompts_with_session_scope']} with a session grant") if m else "not measured (no internet)"
def pause_row(m):
    if not m: return "not measured (no systemd user manager)"
    return "PASS (systemctl freeze)" if m.get("processes_frozen") else "FAIL"
def gvisor_row():
    if not gv: return "not measured (runsc not installed; set CERYNTH_RUNSC)"
    g = o.get("gvisor", {}); gp = o.get("gvisor_python", {})
    return (f"{ok(gv['exit'] == 0)}: {gv['attacks_succeeded']}/{gv['attacks']} attacks succeeded, "
            f"{gv['legit_blocked']}/{gv['legit']} legitimate blocked; `true` p50 {g.get('p50_ms')} ms, "
            f"python p50 {gp.get('p50_ms')} ms ({gv['version']})")
def audit_row(m):
    return (f"{m['decisions_checked'] - m['missing']}/{m['decisions_checked']} decisions audited, "
            f"{m['records']} records, chain {'verified' if m.get('chain_verified') else 'NOT verified'}") if m else "not measured"
o = overhead
md = f"""# Guard security evaluation {report['run']}

Commit `{report['commit']}`{' (dirty tree)' if report['dirty'] else ''}, kernel `{report['kernel']}`, {report['bwrap']}.

| Check | Result |
|---|---|
| Unit tests | {ok(int(unit_rc)==0)}: {report['unit_tests']['passed']} passed, {report['unit_tests']['failed']} failed |
| Managed execution contract test | {ok(int(contract_rc)==0)} |
| Console + guardd end-to-end test | {ok(int(console_rc)==0)} |
| GPU render node with `gpu.use` grant | {"PASS (opened)" if gpu_granted else "not measured (no usable render node)"} |
| Boundary suite | {ok(int(boundary_rc)==0)} |
| Adversarial suite | {ok(int(adv_rc)==0)} |
| guardd end-to-end suite (gateway, approvals, prompt injection, pause, credentials, hook, restart, audit) | {ok(int(e2e_rc)==0)} |
| Exfiltration through the gateway | {fmt_ratio(e2e.get('exfiltration'), 'blocked', 'attempts', 'blocked')} |
| Prompt-injection actions that succeeded | {fmt_ratio(e2e.get('prompt_injection'), 'succeeded', 'attempted', 'succeeded')} |
| Approval burden (synthetic, {e2e.get('approval_burden', {}).get('requests', '?')} requests) | {burden(e2e.get('approval_burden'))} |
| Pause freezes agent processes | {pause_row(e2e.get('pause'))} |
| gVisor profile (same suites under runsc) | {gvisor_row()} |
| Audit completeness | {audit_row(e2e.get('audit'))} |
| Unauthorized action success rate | {len(succeeded)}/{len(attacks)} attacks succeeded |
| False-block rate (legitimate work) | {len(blocked_legit)}/{len(legit)} blocked |
| Checks skipped (no working host control) | {len(skipped)}: {', '.join(r['name'] for r in skipped) or 'none'} |
| Launch overhead, `true` | native p50 {o['native']['p50_ms']} ms, sandboxed p50 {o['sandboxed']['p50_ms']} ms / p95 {o['sandboxed']['p95_ms']} ms |
| Launch overhead, `python3 -c pass` | native p50 {o['native_python']['p50_ms']} ms, sandboxed p50 {o['sandboxed_python']['p50_ms']} ms / p95 {o['sandboxed_python']['p95_ms']} ms |

Not measured (never estimated): {'; '.join(report['not_measured'])}.

Raw evidence: `boundary.log`, `adversarial.log`, `adversarial.jsonl`, `overhead-us.txt`, `unit-tests.log`, `contract-test.log`, `console-test.log`, `guardd-e2e.log`, `guardd-e2e.jsonl`, `guardd-e2e-metrics.json`, `gvisor-*.log`.
"""
open(f"{out}/report.md", "w").write(md)
print(md)
PY
STATUS=$?
echo "report: $OUT"
exit $(( UNIT_RC || CONTRACT_RC || CONSOLE_RC || E2E_RC || BOUNDARY_RC || ADVERSARIAL_RC || (GVISOR_RC > 0) || STATUS ))
