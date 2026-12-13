#!/usr/bin/env bash
#
# Install and start Guard (cerynth-guardd) as a systemd user service for the
# VM user, the same layout as scripts/guard/install-user.sh on a host:
#   ~/.local/bin/cerynth-{guardd,guardctl,guard-exec,guard-run,guard-hook}
#   ~/.config/cerynth/guard.toml (kept if it exists)
#   socket: $XDG_RUNTIME_DIR/cerynth-guard/guard.sock (the console's default)
#
#   ./scripts/vm/run-cerynth-vm.sh        # in another terminal
#   ./scripts/guard/vm-install-guardd.sh  # build on the host, install, start
#
# Enables lingering so the service runs without an interactive login.

set -Eeuo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/vm/cerynth-vm-common.sh
source "$ROOT_DIR/scripts/vm/cerynth-vm-common.sh"
TARGET="${CARGO_TARGET_DIR:-$ROOT_DIR/target}"
STAGE=/tmp/cerynth-guardd-install

require_vm_key
require_vm_reachable
require_vm_sudo

echo "building Guard binaries on the host"
(cd "$ROOT_DIR" && cargo build -p cerynth-security -p cerynth-guardd --bins)

vm_ssh 'command -v bwrap >/dev/null && command -v rsync >/dev/null' ||
    vm_ssh 'sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q bubblewrap rsync'
vm_ssh "rm -rf '$STAGE' && mkdir -p '$STAGE'"
rsync -a -e "ssh ${SSH_OPTS[*]}" \
    "$TARGET/debug/cerynth-guardd" "$TARGET/debug/cerynth-guardctl" "$TARGET/debug/cerynth-guard-exec" \
    "$TARGET/debug/cerynth-guard-run" "$TARGET/debug/cerynth-guard-hook" \
    "$ROOT_DIR/packaging/systemd/cerynth-guardd-user.service" "$VM_TARGET:$STAGE/"

vm_bash "$STAGE" <<'REMOTE_SCRIPT'
set -euo pipefail
umask 077
stage="$1"
sudo loginctl enable-linger "$USER"
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/bus" ] && break; sleep 0.1; done
install -d -m 700 "$HOME/.local/bin" "$HOME/.config/cerynth" "$HOME/.local/state/cerynth/guard" "$HOME/.config/systemd/user"
for b in cerynth-guardd cerynth-guardctl cerynth-guard-exec cerynth-guard-run cerynth-guard-hook; do
    install -m 700 "$stage/$b" "$HOME/.local/bin/$b"
done
install -m 600 "$stage/cerynth-guardd-user.service" "$HOME/.config/systemd/user/cerynth-guardd.service"
cfg="$HOME/.config/cerynth/guard.toml"
if [ ! -e "$cfg" ]; then
    cat > "$cfg" <<CFG
runtime_dir = "$XDG_RUNTIME_DIR/cerynth-guard"
state_dir = "$HOME/.local/state/cerynth/guard"
guard_exec = "$HOME/.local/bin/cerynth-guard-exec"
guard_hook = "$HOME/.local/bin/cerynth-guard-hook"
CFG
    echo "created $cfg"
fi
# The running service holds the audit log's lock; stop it to check the config.
systemctl --user stop cerynth-guardd.service 2>/dev/null || true
"$HOME/.local/bin/cerynth-guardd" check-config "$cfg"
systemctl --user daemon-reload
systemctl --user enable cerynth-guardd.service >/dev/null
systemctl --user restart cerynth-guardd.service
for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/cerynth-guard/guard.sock" ] && break; sleep 0.1; done
systemctl --user --no-pager --lines=0 status cerynth-guardd.service
"$HOME/.local/bin/cerynth-guardctl" --socket "$XDG_RUNTIME_DIR/cerynth-guard/guard.sock" status
rm -rf "$stage"
REMOTE_SCRIPT
echo "Guard runs in the VM. Console: copy apps/cerynth-console and run cerynth_console.py there; it finds the socket by default."
