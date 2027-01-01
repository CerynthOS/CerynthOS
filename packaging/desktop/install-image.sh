#!/usr/bin/env bash
# Stage the Cerynth desktop into an image overlay tree (P1's mkosi desktop
# profile copies artifacts/person1/os-image-overlay-desktop).
# Usage: install-image.sh OVERLAY_DIR
set -euo pipefail
root=${1:?overlay directory}
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"
out=$repo/target/desktop-release
build_all "$out"
qsb=$(terrain_qsb "$out")
install -Dm755 "$out/shell/cerynth-shell" "$root/usr/bin/cerynth-shell"
install -Dm755 "$out/observer/cerynth-observer" "$root/usr/bin/cerynth-observer"
install -Dm755 "$here/bin/cerynth-desktop" "$root/usr/bin/cerynth-desktop"
install -Dm755 "$here/session/cerynth-session" "$root/usr/bin/cerynth-session"
install -Dm644 "$here/session/cerynth.desktop" "$root/usr/share/wayland-sessions/cerynth.desktop"
install -Dm644 "$here/pam/cerynth-shell" "$root/etc/pam.d/cerynth-shell"
for entry in io.cerynth.Desktop io.cerynth.Shell; do
    install -Dm644 "$here/applications/$entry.desktop" "$root/usr/share/applications/$entry.desktop"
done
install -Dm644 "$here/color-schemes/Cerynth.colors" "$root/usr/share/color-schemes/Cerynth.colors"
install -Dm644 "$here/xdg/kdeglobals" "$root/etc/xdg/kdeglobals"
install -Dm644 "$here/xdg/ksplashrc" "$root/etc/xdg/ksplashrc"
theme=$root/usr/share/sddm/themes/cerynth
install -d "$theme/fonts"
install -m644 "$here/sddm/cerynth/Main.qml" "$here/sddm/cerynth/metadata.desktop" "$here/sddm/cerynth/theme.conf" "$theme/"
install -m644 "$here"/sddm/cerynth/fonts/* "$theme/fonts/"
[[ -n $qsb ]] && install -m644 "$qsb" "$theme/terrain.frag.qsb"
# SDDM shows the Cerynth sign-in theme.
install -Dm644 /dev/stdin "$root/etc/sddm.conf.d/cerynth.conf" <<'CONF'
[Theme]
Current=cerynth
CONF
echo "Staged the Cerynth desktop, session and login theme into $root"
