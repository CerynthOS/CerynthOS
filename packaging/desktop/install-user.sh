#!/usr/bin/env bash
# Build and install the Cerynth desktop for the current user (no root):
#   ~/.local/bin/cerynth-shell      the desktop (compositor, or --preview)
#   ~/.local/bin/cerynth-observer   the single-window observer
#   ~/.local/bin/cerynth-desktop    opens the observer with control and Guard
#   menu entries, the Cerynth colour scheme and, unless --no-autostart, the
#   observer at login. For the login session and SDDM theme see install-system.sh.
set -euo pipefail
autostart=1 theme=0
for arg in "$@"; do
    case $arg in
        --no-autostart) autostart=0 ;;
        --apply-theme) theme=1 ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"
out=$repo/target/desktop-release
data=${XDG_DATA_HOME:-$HOME/.local/share}
config=${XDG_CONFIG_HOME:-$HOME/.config}
build_all "$out"
install -Dm755 "$out/shell/cerynth-shell" "$HOME/.local/bin/cerynth-shell"
install -Dm755 "$out/observer/cerynth-observer" "$HOME/.local/bin/cerynth-observer"
install -Dm755 "$here/bin/cerynth-desktop" "$HOME/.local/bin/cerynth-desktop"
install -Dm755 "$here/session/cerynth-session" "$HOME/.local/bin/cerynth-session"
for entry in io.cerynth.Desktop io.cerynth.Shell; do
    install -Dm644 "$here/applications/$entry.desktop" "$data/applications/$entry.desktop"
done
install -Dm644 "$here/color-schemes/Cerynth.colors" "$data/color-schemes/Cerynth.colors"
if ((autostart)); then
    install -Dm644 "$here/autostart/io.cerynth.Desktop.desktop" "$config/autostart/io.cerynth.Desktop.desktop"
else
    rm -f "$config/autostart/io.cerynth.Desktop.desktop"
fi
if ((theme)) && command -v plasma-apply-colorscheme >/dev/null; then
    plasma-apply-colorscheme Cerynth
fi
command -v update-desktop-database >/dev/null && update-desktop-database "$data/applications" || true
if ! "$HOME/.local/bin/cerynth-shell" --help >/dev/null 2>&1; then
    echo "cerynth-shell does not start; check the Qt packages" >&2
fi
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "Add ~/.local/bin to PATH." ;; esac
echo "Installed. Open 'Cerynth desktop (in a window)' from your launcher, or run: cerynth-shell"
