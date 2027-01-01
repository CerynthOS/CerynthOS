#!/usr/bin/env bash
# Install Cerynth as a login session (needs sudo):
#   /usr/local/bin/cerynth-shell, cerynth-observer, cerynth-desktop, cerynth-session
#   /usr/share/wayland-sessions/cerynth.desktop   (pick "Cerynth" at the login screen)
#   /etc/pam.d/cerynth-shell                      (lock screen unlocking)
#   /usr/share/sddm/themes/cerynth                (login theme, if SDDM is used)
# Run it as yourself; it builds first, then asks sudo to copy files.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"
out=$repo/target/desktop-release
if [[ $(id -u) -eq 0 ]]; then
    echo "Run as your user; the script uses sudo only to copy files." >&2
    exit 2
fi
build_all "$out"
qsb=$(terrain_qsb "$out")
sudo install -Dm755 "$out/shell/cerynth-shell" /usr/local/bin/cerynth-shell
sudo install -Dm755 "$out/observer/cerynth-observer" /usr/local/bin/cerynth-observer
sudo install -Dm755 "$here/bin/cerynth-desktop" /usr/local/bin/cerynth-desktop
sudo install -Dm755 "$here/session/cerynth-session" /usr/local/bin/cerynth-session
sudo install -Dm644 "$here/session/cerynth.desktop" /usr/share/wayland-sessions/cerynth.desktop
sudo install -Dm644 "$here/pam/cerynth-shell" /etc/pam.d/cerynth-shell
theme=/usr/share/sddm/themes/cerynth
sudo install -d "$theme/fonts"
sudo install -m644 "$here/sddm/cerynth/Main.qml" "$here/sddm/cerynth/metadata.desktop" "$here/sddm/cerynth/theme.conf" "$theme/"
sudo install -m644 "$here"/sddm/cerynth/fonts/* "$theme/fonts/"
[[ -n $qsb ]] && sudo install -m644 "$qsb" "$theme/terrain.frag.qsb"
echo "Installed. Log out and choose the Cerynth session at the login screen."
command -v cage >/dev/null || echo "Tip: install cage (sudo pacman -S cage) for the lightest session host; KWin is used otherwise."
