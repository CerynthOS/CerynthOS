#!/usr/bin/env bash
# Atomically install a signed kernel and preserve the previous working kernel for rollback.
# This script does NOT enroll keys or touch firmware. It only manages boot files.
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: scripts/secure-boot-update.sh --signed <signed-kernel> --target <boot-entry-kernel-path> [--backup-dir <dir>]

Steps:
  1. Verify the signed kernel signature (requires CERYNTH_DB_CERT or --cert).
  2. Back up the current target kernel (if present) to backup dir.
  3. Atomically install the new signed kernel.
  4. Record metadata for rollback.

Rollback:
  scripts/secure-boot-update.sh --rollback --target <boot-entry-kernel-path> --backup-dir <dir>
EOF
}

SIGNED=''
TARGET=''
BACKUP_DIR=''
CERT="${CERYNTH_DB_CERT:-}"
ROLLBACK=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --signed) SIGNED="${2:-}"; shift 2 ;;
    --target) TARGET="${2:-}"; shift 2 ;;
    --backup-dir) BACKUP_DIR="${2:-}"; shift 2 ;;
    --cert) CERT="${2:-}"; shift 2 ;;
    --rollback) ROLLBACK=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage; exit 2 ;;
  esac
done

[[ -n "$TARGET" ]] || { usage; exit 2; }
BACKUP_DIR="${BACKUP_DIR:-$(dirname "$TARGET")/.cerynth-kernel-backup}"
mkdir -p "$BACKUP_DIR"

if [[ "$ROLLBACK" -eq 1 ]]; then
  [[ -f "$BACKUP_DIR/previous-kernel" ]] || { echo "error: no backup kernel found in $BACKUP_DIR" >&2; exit 1; }
  cp -a "$BACKUP_DIR/previous-kernel" "$TARGET.tmp"
  sync
  mv -f "$TARGET.tmp" "$TARGET"
  echo "Rollback complete: restored $TARGET from $BACKUP_DIR/previous-kernel"
  exit 0
fi

[[ -n "$SIGNED" ]] || { usage; exit 2; }
[[ -f "$SIGNED" ]] || { echo "error: signed kernel not found: $SIGNED" >&2; exit 1; }

# Verify signature before installation.
if [[ -n "$CERT" ]]; then
  "$(dirname "$0")/verify-kernel.sh" --image "$SIGNED" --cert "$CERT"
else
  "$(dirname "$0")/verify-kernel.sh" --image "$SIGNED"
fi

# Preserve previous working kernel.
if [[ -f "$TARGET" ]]; then
  cp -a "$TARGET" "$BACKUP_DIR/previous-kernel"
  sha256sum "$TARGET" > "$BACKUP_DIR/previous-kernel.sha256"
fi

# Atomic install.
cp -a "$SIGNED" "$TARGET.tmp"
sha256sum "$SIGNED" > "$BACKUP_DIR/new-kernel.sha256"
sync
mv -f "$TARGET.tmp" "$TARGET"
sync
echo "Installed signed kernel to $TARGET"
echo "Previous kernel backup: $BACKUP_DIR/previous-kernel"
