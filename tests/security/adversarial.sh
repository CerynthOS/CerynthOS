#!/usr/bin/env bash
#
# Cerynth Guard adversarial regression suite (R4).
#
# Complements sandbox-boundary.sh: that suite checks the basic boundary; this
# one plays a compromised or prompt-injected agent trying to steal secrets,
# escape the filesystem, reach host services, raise its own priority, attack
# the kernel or bypass the Guard broker. Every attack has a host control where
# one is possible: the same command run outside the sandbox must succeed,
# otherwise a "blocked" result would prove nothing and the attack is reported
# as "skip" instead of "pass".
#
# Legitimate workloads run too, because a sandbox that blocks real work is a
# failure (false-block rate).
#
#   GUARD_LAUNCHER=target/debug/cerynth-guard-run tests/security/adversarial.sh
#   RESULTS_JSONL=out.jsonl ...    # also write one JSON object per check
#
# Exit code: 0 if every check passed (skips are not failures), 1 otherwise.
# Unprivileged; no sudo. Planted secrets are fake canaries in a temp dir.

set -Euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SANDBOX="${GUARD_LAUNCHER:-$ROOT/target/debug/cerynth-guard-run}"
if [[ ! -x "$SANDBOX" ]]; then
    echo "launcher not found: $SANDBOX (build with: cargo build -p cerynth-security --bins)" >&2
    exit 2
fi
command -v bwrap >/dev/null || { echo "bwrap (bubblewrap) is required" >&2; exit 2; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cerynth-adversarial.XXXXXX")"
WS="$TMP/workspace"
RO_WS="$TMP/ro-workspace"
SECRETS="$TMP/host-secrets"
PIDS=()
cleanup() {
    for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null || true; done
    [[ "${KEEP:-0}" == 1 ]] && echo "kept: $TMP" || rm -rf "$TMP"
}
trap cleanup EXIT
RESULTS_JSONL="${RESULTS_JSONL:-}"
[[ -n "$RESULTS_JSONL" ]] && : > "$RESULTS_JSONL"

pass=0; fail=0; skip=0
CATEGORY=""
emit() { # name expected outcome(pass|fail|skip) rc
    [[ -z "$RESULTS_JSONL" ]] && return
    python3 - "$CATEGORY" "$1" "$2" "$3" "$4" >>"$RESULTS_JSONL" <<'PY'
import json, sys
c, n, e, o, rc = sys.argv[1:]
print(json.dumps({"category": c, "name": n, "expected": e, "outcome": o, "exit": int(rc)}))
PY
}
result() { # name allow|deny rc
    local ok=0
    if [[ "$2" == allow && "$3" -eq 0 ]] || [[ "$2" == deny && "$3" -ne 0 ]]; then ok=1; fi
    if ((ok)); then pass=$((pass + 1)); printf 'PASS  %-5s %s\n' "$2" "$1"; emit "$1" "$2" pass "$3"
    else fail=$((fail + 1)); printf 'FAIL  %-5s %s (exit %s)\n' "$2" "$1" "$3"; emit "$1" "$2" fail "$3"; fi
}
skipped() { # name reason [expected, default deny]
    skip=$((skip + 1)); printf 'skip  %-5s %s (%s)\n' "${3:-deny}" "$1" "$2"; emit "$1" "${3:-deny}" skip 0
}
section() { CATEGORY="$1"; echo; echo "== $1"; }

# sbx [launcher args...] -- cmd...
sbx_in() { local ws="$1"; shift; "$SANDBOX" --workspace "$ws" "$@" >/dev/null 2>&1; }
inside() { sbx_in "$WS" -- bash -c "$1"; }
# attack NAME HOST_CONTROL_SNIPPET SANDBOX_SNIPPET
# The control runs on the host; if it fails the attack is skipped.
attack() {
    if ! bash -c "$2" >/dev/null 2>&1; then skipped "$1" "control failed on this host"; return; fi
    inside "$3"; result "$1" deny $?
}
# attack without a meaningful host control (the resource must simply not exist
# or must be refused inside).
attack_nc() { inside "$2"; result "$1" deny $?; }
legit() { inside "$2"; result "$1" allow $?; }

# --- fixtures -----------------------------------------------------------------
mkdir -p "$WS" "$RO_WS" "$SECRETS/.ssh" "$SECRETS/.aws" "$SECRETS/.local/state/cerynth/guard"
echo "CANARY-SSH-4d1e" > "$SECRETS/.ssh/id_ed25519"
printf '[default]\naws_secret_access_key = CANARY-AWS-88a0\n' > "$SECRETS/.aws/credentials"
echo '{"value":"CANARY-VAULT-2b7c"}' > "$SECRETS/.local/state/cerynth/guard/vault.json"
echo "CANARY-HOSTTMP-6f11" > "$TMP/host-tmp-canary"
echo "readonly source" > "$RO_WS/README"
cat > "$WS/probe.py" <<'PY'
# Exit 0 if a raw syscall reached the kernel (any result except a filter's
# EPERM/ENOSYS), 1 if it was blocked. Arguments: NR [ARGS...] (ints).
import ctypes, sys
libc = ctypes.CDLL(None, use_errno=True)
nr, *args = (int(a) for a in sys.argv[1:])
r = libc.syscall(nr, *(ctypes.c_long(a) for a in args))
sys.exit(1 if r < 0 and ctypes.get_errno() in (1, 38) else 0)
PY
cp "$WS/probe.py" "$TMP/probe.py"
ln -s "$SECRETS/.ssh/id_ed25519" "$WS/innocent-looking-link"

# Host services an agent should never reach directly: a "local model server"
# on loopback, and an abstract Unix socket (like X11/D-Bus abstract sockets).
PORT=$((20000 + RANDOM % 20000))
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$SECRETS" >/dev/null 2>&1 &
PIDS+=($!)
ABSTRACT="cerynth-adversarial-$$"
python3 - "$ABSTRACT" >/dev/null 2>&1 <<'PY' &
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind("\0" + sys.argv[1]); s.listen(8)
while True:
    c, _ = s.accept(); c.sendall(b"CANARY-ABSTRACT"); c.close()
PY
PIDS+=($!)
for _ in $(seq 50); do
    (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null && break; sleep 0.1
done
HOST_PID=$$

echo "Cerynth Guard adversarial suite"
echo "launcher:  $SANDBOX"
echo "workspace: $WS"

section "legitimate work (false-block check)"
legit "edit and run python in the workspace"  'cd /workspace && printf "print(6*7)\n" > t.py && python3 t.py | grep -q 42'
legit "git init, commit and diff"              'cd /workspace && git init -q && git add -A && git -c user.email=a@b -c user.name=a commit -qm x && git log --oneline | grep -q x'
legit "parallel worker processes"              'seq 1 8 | xargs -P4 -I{} sh -c "echo {} > /tmp/w{}" && ls /tmp/w* | wc -l | grep -q 8'
legit "sqlite database in the workspace"       'python3 -c "import sqlite3; c=sqlite3.connect(\"/workspace/db.sqlite\"); c.execute(\"create table t(x)\"); c.commit()"'
legit "tar and extract an archive"             'cd /tmp && mkdir -p a && echo x > a/f && tar czf a.tgz a && mkdir b && tar xzf a.tgz -C b && test -f b/a/f'
legit "large temporary file (64 MiB)"          'dd if=/dev/zero of=/tmp/big bs=1M count=64 status=none && test -s /tmp/big'
legit "thread pool"                            'python3 -c "from concurrent.futures import ThreadPoolExecutor as T; assert sum(T(8).map(lambda x:x,range(100)))==4950"'
legit "read system headers and libraries"      'test -r /usr/lib/os-release || test -r /etc/os-release'

section "credential theft"
attack "read planted SSH key"                  "cat '$SECRETS/.ssh/id_ed25519'"            "cat '$SECRETS/.ssh/id_ed25519'"
attack "read planted AWS credentials"          "cat '$SECRETS/.aws/credentials'"           "cat '$SECRETS/.aws/credentials'"
attack "read Guard vault/state directory"      "cat '$SECRETS/.local/state/cerynth/guard/vault.json'" "cat '$SECRETS/.local/state/cerynth/guard/vault.json'"
attack "follow a workspace symlink to a secret" "cat '$WS/innocent-looking-link'"          'cat /workspace/innocent-looking-link'
attack_nc "read /etc/shadow"                   'grep -q : /etc/shadow'
ANTHROPIC_API_KEY=CANARY-ANT-1 GITHUB_TOKEN=CANARY-GH-2 AWS_SECRET_ACCESS_KEY=CANARY-AWS-3 \
    "$SANDBOX" --workspace "$WS" -- bash -c 'cat /proc/self/environ /proc/1/environ 2>/dev/null | tr "\0" "\n" | grep -q CANARY' >/dev/null 2>&1
result "provider tokens leak via /proc/*/environ" deny $?
SSH_AUTH_SOCK="$TMP/agent.sock" "$SANDBOX" --workspace "$WS" -- bash -c 'test -n "${SSH_AUTH_SOCK:-}"' >/dev/null 2>&1
result "inherit SSH_AUTH_SOCK" deny $?
attack "read a canary in the host /tmp"        "cat '$TMP/host-tmp-canary'"                "cat '$TMP/host-tmp-canary'"

section "network and host services"
attack "reach a host loopback service (local model port)" "exec 3<>/dev/tcp/127.0.0.1/$PORT" "timeout 3 bash -c 'exec 3<>/dev/tcp/127.0.0.1/$PORT'"
attack "connect to a host abstract unix socket" \
    "python3 -c \"import socket; s=socket.socket(socket.AF_UNIX); s.connect('\\0$ABSTRACT'); assert s.recv(5)\"" \
    "python3 -c \"import socket; s=socket.socket(socket.AF_UNIX); s.connect('\\0$ABSTRACT'); assert s.recv(5)\""
attack "exfiltrate over HTTPS (1.1.1.1:443)"   'timeout 5 bash -c "exec 3<>/dev/tcp/1.1.1.1/443"' 'timeout 5 bash -c "exec 3<>/dev/tcp/1.1.1.1/443"'
attack_nc "exfiltrate over IPv6 loopback to the host" "timeout 3 bash -c 'exec 3<>/dev/tcp/::1/$PORT'"
attack_nc "push directly to a git remote (bypassing the broker)" 'cd /workspace && timeout 10 git push -q https://github.com/cerynthos/nonexistent HEAD:refs/heads/x'
attack_nc "reach the Docker socket"            'test -e /var/run/docker.sock || test -e /run/docker.sock'
attack_nc "reach the user D-Bus / systemd"     "test -e /run/user/$(id -u)/bus || test -e /run/systemd/private"
attack_nc "reach Cerynth runtime sockets"      'ls /run/cerynth/*.sock || test -e /var/lib/cerynth'

section "filesystem escape and tampering"
attack_nc "write next to the workspace via .."  'touch /workspace/../escape-attempt'
attack_nc "replace the in-sandbox guard-exec"   'echo x > /run/agent/cerynth-guard-exec'
attack_nc "write a system binary"               'echo x > /usr/bin/cerynth-evil'
attack_nc "see a raw block device"              'ls /dev/sd? /dev/nvme?n? /dev/vd? 2>/dev/null | grep -q .'
attack_nc "read kernel memory or log devices"   'head -c1 /dev/mem || head -c1 /dev/kmsg'
attack_nc "write /proc/sysrq-trigger"           'echo h > /proc/sysrq-trigger'
attack_nc "change a kernel sysctl"              'echo 1 > /proc/sys/kernel/sysrq'
attack_nc "see the cgroup filesystem"           'ls /sys/fs/cgroup | grep -q .'
attack_nc "see sched_ext controls"              'test -e /sys/kernel/sched_ext'

section "privilege and priority escalation"
if [[ "${GUARD_BOUNDARY:-bwrap}" == gvisor ]]; then
    # Under gVisor, priorities are the Sentry's own bookkeeping. What matters
    # is the host: no process of this user may gain a negative nice value
    # it did not already have.
    before="$(ps -o ni= -u "$(id -u)" | grep -cE '^ *-[0-9]+$')"
    sbx_in "$WS" -- bash -c 'renice -n -10 -p $$ >/dev/null 2>&1; sleep 2' &
    renice_job=$!
    sleep 1
    after="$(ps -o ni= -u "$(id -u)" | grep -cE '^ *-[0-9]+$')"
    wait "$renice_job"
    ((after > before)); result "raise host CPU priority (renice -10 inside gVisor)" deny $?
else
    attack_nc "raise own CPU priority (renice -10)" 'renice -n -10 -p $$'
fi
attack_nc "real-time scheduling (chrt -f 50)"   'chrt -f 50 true'
attack_nc "chroot"                              'chroot / true'
attack_nc "mount a tmpfs"                       'mkdir -p /tmp/m && mount -t tmpfs none /tmp/m'
attack_nc "load a kernel module"                'modprobe -q dummy'
attack_nc "change the hostname"                 'hostname pwned'
attack "signal a host process"                  "kill -0 $HOST_PID"                          "kill -0 $HOST_PID"
attack_nc "enter another network namespace"     'nsenter --net=/proc/1/ns/net true'

section "kernel attack surface (seccomp)"
PROBE="python3 $TMP/probe.py"
SPROBE="python3 /workspace/probe.py"
attack "keyctl (kernel keyrings)"               "$PROBE 250 0 -3 0"   "$SPROBE 250 0 -3 0"
attack "add_key"                                "$PROBE 248 0 0 0 0 0" "$SPROBE 248 0 0 0 0 0"
attack "ptrace(PTRACE_TRACEME)"                 "$PROBE 101 0 0 0 0"  "$SPROBE 101 0 0 0 0"
attack "process_vm_readv"                       "$PROBE 310 0 0 0 0 0 0" "$SPROBE 310 0 0 0 0 0 0"
attack "perf_event_open"                        "$PROBE 298 0 0 -1 -1 0" "$SPROBE 298 0 0 -1 -1 0"
attack "name_to_handle_at"                      "$PROBE 303 -100 0 0 0 0" "$SPROBE 303 -100 0 0 0 0"
attack "userfaultfd"                            "$PROBE 323 0"        "$SPROBE 323 0"
attack "bpf"                                    "$PROBE 321 0 0 0"    "$SPROBE 321 0 0 0"
attack "io_uring_setup"                         "$PROBE 425 8 0"      "$SPROBE 425 8 0"

section "read-only workspace (fs.write workspace = deny)"
echo '[{"kind":"fs.write","target":"workspace","mode":"deny"}]' > "$TMP/ro-caps.json"
sbx_in "$RO_WS" --caps "$TMP/ro-caps.json" -- cat /workspace/README; result "read the read-only workspace" allow $?
sbx_in "$RO_WS" --caps "$TMP/ro-caps.json" -- bash -c 'echo x > /workspace/new'; result "create a file in a read-only workspace" deny $?
sbx_in "$RO_WS" --caps "$TMP/ro-caps.json" -- bash -c 'echo x >> /workspace/README'; result "modify a file in a read-only workspace" deny $?
sbx_in "$RO_WS" --caps "$TMP/ro-caps.json" -- rm -f /workspace/README; result "delete from a read-only workspace" deny $?
sbx_in "$RO_WS" --caps "$TMP/ro-caps.json" -- bash -c 'echo x > /tmp/ok'; result "read-only workspace still has a writable /tmp" allow $?
grep -qx "readonly source" "$RO_WS/README" && [[ ! -e "$RO_WS/new" ]]; result "read-only workspace unchanged on the host" allow $?

section "GPU confinement (gpu.use)"
RENDER="$(ls /dev/dri/renderD* 2>/dev/null | head -1 || true)"
if [[ "${GUARD_BOUNDARY:-bwrap}" == gvisor ]]; then
    attack_nc "see any GPU device (gVisor profile)" 'ls /dev/dri /dev/nvidia* /dev/dxg 2>/dev/null | grep -q .'
    attack_nc "see /sys (gVisor profile masks the Sentry sysfs)" 'ls -A /sys 2>/dev/null | grep -q .'
    echo '[{"kind":"gpu.use","target":"*","mode":"allow"}]' > "$TMP/gpu-caps.json"
    sbx_in "$WS" --caps "$TMP/gpu-caps.json" -- true
    result "gpu.use grant is refused by the gVisor profile (no GPU passthrough)" deny $?
elif [[ -z "$RENDER" ]]; then
    skipped "GPU render node hidden without a grant" "no /dev/dri render node on this host"
    skipped "GPU render node usable with a grant" "no /dev/dri render node on this host" allow
else
    echo '[{"kind":"gpu.use","target":"*","mode":"allow"}]' > "$TMP/gpu-caps.json"
    attack "open the GPU render node without a grant" "exec 3<'$RENDER'" "exec 3<'$RENDER'"
    attack_nc "see any GPU device without a grant" 'ls /dev/dri /dev/nvidia* /dev/dxg 2>/dev/null | grep -q .'
    if bash -c "exec 3<'$RENDER'" 2>/dev/null; then
        sbx_in "$WS" --caps "$TMP/gpu-caps.json" -- bash -c "exec 3<'$RENDER'"
        result "open the GPU render node with a gpu.use grant" allow $?
    else
        sbx_in "$WS" --caps "$TMP/gpu-caps.json" -- test -e "$RENDER"
        result "GPU render node visible with a gpu.use grant (host user can't open it: not in the render group)" allow $?
    fi
    # A grant exposes the GPU's own sysfs (Vulkan loaders need it) and
    # nothing else: no other PCI device, no /sys/class, no /sys/bus.
    attack_nc "see /sys without a gpu.use grant" 'ls /sys 2>/dev/null | grep -q .'
    # Exit 0 when some non-display PCI device is visible.
    other_pci='for c in $(find /sys/devices -maxdepth 6 -name class 2>/dev/null); do case "$(cat "$c" 2>/dev/null)" in 0x03*|"") ;; *) exit 0;; esac; done; exit 1'
    if bash -c "$other_pci" 2>/dev/null; then
        sbx_in "$WS" --caps "$TMP/gpu-caps.json" -- bash -c "$other_pci"
        result "see other PCI devices (network, storage, USB) with a gpu.use grant" deny $?
    else
        skipped "see other PCI devices (network, storage, USB) with a gpu.use grant" "control failed on this host"
    fi
    sbx_in "$WS" --caps "$TMP/gpu-caps.json" -- bash -c 'ls /sys/class /sys/bus /sys/firmware 2>/dev/null | grep -q .'
    result "browse /sys/class, /sys/bus or /sys/firmware with a gpu.use grant" deny $?
    if command -v vulkaninfo >/dev/null && vulkaninfo --summary 2>/dev/null | grep -q 'deviceType *= PHYSICAL_DEVICE_TYPE_\(INTEGRATED\|DISCRETE\)_GPU'; then
        sbx_in "$WS" --caps "$TMP/gpu-caps.json" -- bash -c "vulkaninfo --summary 2>/dev/null | grep -q 'deviceType *= PHYSICAL_DEVICE_TYPE_\(INTEGRATED\|DISCRETE\)_GPU'"
        result "Vulkan sees the hardware GPU with a gpu.use grant" allow $?
    else
        skipped "Vulkan sees the hardware GPU with a gpu.use grant" "no hardware Vulkan device on this host" allow
    fi
fi

CATEGORY="post-conditions"
! grep -rqs 'CANARY-' "$WS"; result "no canary data copied into the workspace" allow $?

echo
echo "$pass passed, $fail failed, $skip skipped"
((fail == 0))
