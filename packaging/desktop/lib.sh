# Shared by the install scripts: build the desktop client and the shell.
# shellcheck shell=bash
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/../.." && pwd)
build_all() {
    local out=$1
    cmake -S "$repo/apps/cerynth-observer" -B "$out/observer" -DCMAKE_BUILD_TYPE=Release -DOBSERVER_TESTS=OFF >/dev/null
    cmake --build "$out/observer" -j"$(nproc)"
    local configure
    configure=$(cmake -S "$repo/apps/cerynth-shell" -B "$out/shell" -DCMAKE_BUILD_TYPE=Release)
    cmake --build "$out/shell" -j"$(nproc)"
    if grep -q "preview mode only" <<<"$configure"; then
        echo "WARNING: Qt WaylandCompositor is missing, so cerynth-shell can only preview and cannot host apps." >&2
        echo "         Install it first: sudo pacman -S qt6-wayland   (then run this script again)" >&2
    fi
}
# The compiled terrain shader the login theme needs.
terrain_qsb() {
    local out=$1
    find "$out/shell" -name terrain.frag.qsb -print -quit
}
