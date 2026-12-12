#!/usr/bin/env bash
#
# Run the Guard boundary and adversarial suites inside the running Cerynth VM
# (custom kernel), and copy the evidence back to the host.
#
#   ./scripts/vm/run-cerynth-vm.sh            # in another terminal, boot the VM
#   ./scripts/guard/vm-evaluate.sh            # build, copy, run, collect
#
# Uses the same SSH settings as the other VM scripts (CERYNTH_VM_SSH_PORT,
# key in vm/). Installs bubblewrap, python3 and git in the VM if missing
# (needs passwordless sudo in the VM, as provisioning does).
# Evidence: artifacts/security/vm-<run-id>/

set -Eeuo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/vm/cerynth-vm-common.sh
source "$ROOT_DIR/scripts/vm/cerynth-vm-common.sh"

RUN_ID="vm-$(date -u +%Y%m%dT%H%M%SZ)"
OUT="$ROOT_DIR/artifacts/security/$RUN_ID"
REMOTE=/tmp/cerynth-guard-eval
TARGET="${CARGO_TARGET_DIR:-$ROOT_DIR/target}"
mkdir -p "$OUT"

require_vm_key
require_vm_reachable
require_vm_sudo

echo "building Guard binaries on the host"
(cd "$ROOT_DIR" && cargo build -p cerynth-security --bins)

echo "preparing the VM"
vm_ssh 'command -v bwrap >/dev/null && command -v python3 >/dev/null && command -v git >/dev/null' ||
    vm_ssh 'sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q bubblewrap python3 git'
vm_ssh "rm -rf '$REMOTE' && mkdir -p '$REMOTE/bin' '$REMOTE/tests/security' '$REMOTE/scripts/guard'"

echo "copying launcher and suites"
vm_ssh 'command -v rsync >/dev/null' || vm_ssh 'sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q rsync'
rsync -a -e "ssh ${SSH_OPTS[*]}" "$TARGET/debug/cerynth-guard-run" "$TARGET/debug/cerynth-guard-exec" "$VM_TARGET:$REMOTE/bin/"
rsync -a -e "ssh ${SSH_OPTS[*]}" "$ROOT_DIR/tests/security/" "$VM_TARGET:$REMOTE/tests/security/"
rsync -a -e "ssh ${SSH_OPTS[*]}" "$ROOT_DIR/scripts/guard/guard-sandbox.sh" "$VM_TARGET:$REMOTE/scripts/guard/"

echo "running suites in the VM"
set +e
vm_bash "$REMOTE" > "$OUT/vm-run.log" 2>&1 <<'REMOTE_SCRIPT'
cd "$1" || exit 2
echo "== kernel"; uname -a
echo "== landlock"; cat /sys/kernel/security/lsm 2>/dev/null; echo
echo "== sched_ext"; cat /sys/kernel/sched_ext/state 2>/dev/null; cat /sys/kernel/sched_ext/root/ops 2>/dev/null; echo
echo "== bwrap"; bwrap --version
echo "== boundary"
GUARD_LAUNCHER="$PWD/bin/cerynth-guard-run" tests/security/sandbox-boundary.sh; b=$?
echo "== adversarial"
GUARD_LAUNCHER="$PWD/bin/cerynth-guard-run" RESULTS_JSONL="$PWD/adversarial.jsonl" tests/security/adversarial.sh; a=$?
echo "== exit boundary=$b adversarial=$a"
exit $(( b || a ))
REMOTE_SCRIPT
RC=$?
set -e
rsync -a -e "ssh ${SSH_OPTS[*]}" "$VM_TARGET:$REMOTE/adversarial.jsonl" "$OUT/" 2>/dev/null || true
grep -E '^== (kernel|exit)|passed, ' -A1 "$OUT/vm-run.log" | grep -v '^--$' || true
echo "evidence: $OUT  (exit $RC)"
exit "$RC"
