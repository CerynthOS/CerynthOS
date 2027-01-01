#!/usr/bin/env bash
# Stage the desktop integration into an image overlay tree (for P1's mkosi
# desktop profile, which copies artifacts/person1/os-image-overlay-desktop).
# Usage: install-image.sh OVERLAY_DIR [BUILD_DIR]
set -euo pipefail
root=${1:?overlay directory}
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
build=${2:-$repo/target/observer-release}
if [[ ! -x $build/cerynth-observer ]]; then
    cmake -S "$repo/apps/cerynth-observer" -B "$build" -DCMAKE_BUILD_TYPE=Release -DOBSERVER_TESTS=OFF >/dev/null
    cmake --build "$build" -j"$(nproc)"
fi
install -Dm755 "$build/cerynth-observer" "$root/usr/bin/cerynth-observer"
install -Dm755 "$here/bin/cerynth-desktop" "$root/usr/bin/cerynth-desktop"
install -Dm644 "$here/applications/io.cerynth.Desktop.desktop" "$root/usr/share/applications/io.cerynth.Desktop.desktop"
install -Dm644 "$here/color-schemes/Cerynth.colors" "$root/usr/share/color-schemes/Cerynth.colors"
install -Dm644 "$here/autostart/io.cerynth.Desktop.desktop" "$root/etc/xdg/autostart/io.cerynth.Desktop.desktop"
install -Dm644 "$here/xdg/kdeglobals" "$root/etc/xdg/kdeglobals"
install -Dm644 "$here/xdg/ksplashrc" "$root/etc/xdg/ksplashrc"
echo "Staged the Cerynth desktop into $root"
