#!/usr/bin/env bash
# Build the Cerynth desktop client and install it for the current user:
# binary and launcher in ~/.local/bin, menu entry (Meta+A), autostart and
# the Cerynth colour scheme. Run from the repository root.
#   --no-autostart   do not start Cerynth at login
#   --apply-theme    switch Plasma to the Cerynth colour scheme now
set -euo pipefail
autostart=1 theme=0
for arg in "$@"; do
    case $arg in
        --no-autostart) autostart=0 ;;
        --apply-theme) theme=1 ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
build=$repo/target/observer-release
data=${XDG_DATA_HOME:-$HOME/.local/share}
config=${XDG_CONFIG_HOME:-$HOME/.config}
cmake -S "$repo/apps/cerynth-observer" -B "$build" -DCMAKE_BUILD_TYPE=Release -DOBSERVER_TESTS=OFF >/dev/null
cmake --build "$build" -j"$(nproc)"
install -Dm755 "$build/cerynth-observer" "$HOME/.local/bin/cerynth-observer"
install -Dm755 "$here/bin/cerynth-desktop" "$HOME/.local/bin/cerynth-desktop"
install -Dm644 "$here/applications/io.cerynth.Desktop.desktop" "$data/applications/io.cerynth.Desktop.desktop"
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
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "Add ~/.local/bin to PATH to run cerynth-desktop from a shell." ;; esac
echo "Installed. Open Cerynth from the launcher or press Meta+A (after re-login)."
