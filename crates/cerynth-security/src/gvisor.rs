//! Strong isolation profile: the same `SandboxProfile`, run under gVisor
//! (`runsc`) instead of bubblewrap.
//!
//! With bubblewrap the agent's system calls reach the host kernel, filtered
//! by seccomp and Landlock. Under gVisor they reach the Sentry, a user-space
//! kernel; the host kernel sees only the Sentry's own small, filtered set.
//! That removes most of the host kernel's attack surface, at the cost of
//! start-up time (~60 ms more) and compatibility (no GPU, no Landlock inside).
//!
//! Runs rootless (`runsc --rootless`): the host user maps to uid 0 *inside*
//! the Sentry, with an empty capability set. Files the agent writes in the
//! workspace stay owned by the host user.
//!
//! The mounts mirror `SandboxProfile::command_line` exactly: system
//! directories read-only, the workspace read-write (or read-only), private
//! `/tmp` and `/home/agent`, Guard's sockets under `/run/agent`. No network
//! (`--network=none`): egress works only through the Guard egress socket,
//! forwarded by `cerynth-guard-exec` as with bubblewrap.

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

/// Which boundary a session's sandbox uses.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Isolation {
    /// bubblewrap + Landlock + seccomp on the host kernel.
    #[default]
    Bwrap,
    /// gVisor (runsc): a user-space kernel between the agent and the host.
    Gvisor,
}

use crate::profile::{
    AGENT_RUN_DIR, EGRESS_PORT, EGRESS_SOCKET_IN_SANDBOX, GUARD_EXEC_IN_SANDBOX,
    GUARD_HOOK_IN_SANDBOX, GUARD_SOCKET_IN_SANDBOX, HostPaths, SYSTEM_RO_DIRS, SandboxProfile,
};

fn bind(src: &Path, dst: &str, rw: bool) -> Value {
    json!({"destination": dst, "type": "bind", "source": src,
           "options": ["rbind", if rw { "rw" } else { "ro" }, "nosuid", "nodev"]})
}

/// Create the mount point `dst` (inside `rootfs`) for a bind of `src`.
fn mount_point(rootfs: &Path, dst: &str, src: &Path) -> std::io::Result<()> {
    let p = rootfs.join(dst.trim_start_matches('/'));
    if src.is_dir() {
        std::fs::create_dir_all(&p)
    } else {
        if let Some(parent) = p.parent() {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(&p)
            .map(drop)
    }
}

/// Write an OCI bundle (`config.json` + a skeleton root filesystem made only
/// of mount points) for `cmd` into `bundle`, which must be a new, private,
/// empty directory.
///
/// # Errors
/// The profile asks for something gVisor can't confine the same way (GPU
/// devices), or the bundle can't be written.
pub fn write_bundle(
    profile: &SandboxProfile,
    host: &HostPaths,
    cmd: &[String],
    bundle: &Path,
) -> anyhow::Result<()> {
    anyhow::ensure!(
        profile.gpu_devices.is_empty(),
        "the gVisor profile has no GPU access (gpu.use): use the bubblewrap profile"
    );
    let rootfs = bundle.join("rootfs");
    std::fs::create_dir_all(&rootfs)?;
    let mut mounts = vec![
        json!({"destination": "/proc", "type": "proc", "source": "proc"}),
        json!({"destination": "/tmp", "type": "tmpfs", "source": "tmpfs", "options": ["nosuid", "nodev", "mode=1777"]}),
        json!({"destination": "/home/agent", "type": "tmpfs", "source": "tmpfs", "options": ["nosuid", "nodev", "mode=700"]}),
        // The Sentry's sysfs reflects host facts (DMI product name, CPU
        // topology). Same rule as bubblewrap: no /sys.
        json!({"destination": "/sys", "type": "tmpfs", "source": "tmpfs", "options": ["ro", "nosuid", "nodev", "noexec", "mode=555"]}),
    ];
    for d in ["proc", "tmp", "home/agent", "dev", "sys"] {
        std::fs::create_dir_all(rootfs.join(d))?;
    }
    for d in SYSTEM_RO_DIRS {
        let host_path = Path::new(d);
        let Ok(meta) = std::fs::symlink_metadata(host_path) else {
            continue;
        };
        if meta.file_type().is_symlink() {
            // /bin -> usr/bin and friends: same link, no mount.
            std::os::unix::fs::symlink(std::fs::read_link(host_path)?, rootfs.join(&d[1..]))?;
        } else {
            mount_point(&rootfs, d, host_path)?;
            mounts.push(bind(host_path, d, false));
        }
    }
    for (paths, rw) in [(&profile.extra_ro, false), (&profile.extra_rw, true)] {
        for p in paths.iter().filter(|p| p.exists()) {
            let dst = p.display().to_string();
            mount_point(&rootfs, &dst, p)?;
            mounts.push(bind(p, &dst, rw));
        }
    }
    let mut run = |src: &Path, dst: &str, rw: bool| -> anyhow::Result<()> {
        mount_point(&rootfs, dst, src)?;
        mounts.push(bind(src, dst, rw));
        Ok(())
    };
    run(
        &profile.workspace,
        "/workspace",
        !profile.workspace_readonly,
    )?;
    std::fs::create_dir_all(rootfs.join(&AGENT_RUN_DIR[1..]))?;
    run(&host.guard_exec, GUARD_EXEC_IN_SANDBOX, false)?;
    if let Some(s) = &host.guard_socket {
        run(s, GUARD_SOCKET_IN_SANDBOX, true)?;
    }
    let mut env: Vec<String> = profile
        .env
        .iter()
        .map(|(k, v)| format!("{k}={v}"))
        .collect();
    if let Some(h) = &host.guard_hook {
        run(h, GUARD_HOOK_IN_SANDBOX, false)?;
        env.push(format!("CERYNTH_GUARD_HOOK={GUARD_HOOK_IN_SANDBOX}"));
    }
    let egress = host.egress_socket.as_ref().filter(|_| profile.egress);
    if let Some(s) = egress {
        run(s, EGRESS_SOCKET_IN_SANDBOX, true)?;
    }
    env.push("CERYNTH_BOUNDARY=gvisor".into());

    let mut args = vec![GUARD_EXEC_IN_SANDBOX.to_string(), "--gvisor".into()];
    if let Some(_s) = egress {
        args.extend([
            "--egress-socket".into(),
            EGRESS_SOCKET_IN_SANDBOX.into(),
            "--egress-port".into(),
            EGRESS_PORT.to_string(),
        ]);
    }
    args.push("--".into());
    args.extend(cmd.iter().cloned());

    let spec = json!({
        "ociVersion": "1.0.2",
        "hostname": "cerynth-agent",
        "root": {"path": rootfs, "readonly": true},
        "process": {
            "terminal": false,
            "user": {"uid": 0, "gid": 0},
            "args": args,
            "env": env,
            "cwd": "/workspace",
            "noNewPrivileges": true,
            "capabilities": {"bounding": [], "effective": [], "permitted": [], "inheritable": [], "ambient": []},
            "rlimits": [{"type": "RLIMIT_NOFILE", "hard": 4096, "soft": 4096}]
        },
        "mounts": mounts,
        "linux": {
            "namespaces": [{"type": "pid"}, {"type": "network"}, {"type": "ipc"}, {"type": "uts"}, {"type": "mount"}],
            "maskedPaths": ["/proc/kcore", "/proc/keys", "/proc/timer_list", "/sys/firmware"],
            "readonlyPaths": ["/proc/sys", "/proc/sysrq-trigger", "/proc/irq", "/proc/bus"]
        }
    });
    std::fs::write(
        bundle.join("config.json"),
        serde_json::to_vec_pretty(&spec)?,
    )?;
    Ok(())
}

/// `runsc` argv for a bundle written by [`write_bundle`].
#[must_use]
pub fn command_line(runsc: &Path, state_dir: &Path, bundle: &Path, id: &str) -> Vec<String> {
    vec![
        runsc.display().to_string(),
        "--rootless".into(),
        "--network=none".into(),
        // Lets the agent connect to the Guard sockets bound in, nothing else:
        // only sockets mounted into the sandbox are reachable by path.
        "--host-uds=open".into(),
        "--ignore-cgroups".into(),
        format!("--root={}", state_dir.display()),
        "run".into(),
        format!("--bundle={}", bundle.display()),
        id.into(),
    ]
}

/// `runsc` on `PATH`, or `CERYNTH_RUNSC`.
#[must_use]
pub fn find_runsc() -> Option<PathBuf> {
    if let Some(p) = std::env::var_os("CERYNTH_RUNSC") {
        return Some(PathBuf::from(p)).filter(|p| p.is_file());
    }
    std::env::var_os("PATH").and_then(|path| {
        std::env::split_paths(&path)
            .map(|d| d.join("runsc"))
            .find(|p| p.is_file())
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{CapabilitySet, GuardSession, SessionMode};

    #[test]
    fn bundle_mirrors_the_bubblewrap_mounts() {
        let ws = tempfile::tempdir().unwrap();
        let bundle = tempfile::tempdir().unwrap();
        let caps: CapabilitySet = serde_json::from_value(json!([
            {"kind": "fs.write", "target": "workspace", "mode": "deny"},
            {"kind": "net.egress", "target": "example.com:443", "mode": "allow"}
        ]))
        .unwrap();
        let profile = SandboxProfile::for_session(&GuardSession {
            session_id: uuid::Uuid::new_v4(),
            parent_session_id: None,
            mode: SessionMode::Managed,
            workspace: ws.path().into(),
            capabilities: caps,
            harness: None,
        })
        .unwrap();
        let host = HostPaths {
            guard_exec: PathBuf::from("/bin/true"),
            guard_socket: None,
            egress_socket: Some(PathBuf::from("/bin/false")),
            guard_hook: None,
        };
        write_bundle(&profile, &host, &["id".into()], bundle.path()).unwrap();
        let spec: Value =
            serde_json::from_slice(&std::fs::read(bundle.path().join("config.json")).unwrap())
                .unwrap();
        let mounts = spec["mounts"].as_array().unwrap();
        let ws_mount = mounts
            .iter()
            .find(|m| m["destination"] == "/workspace")
            .unwrap();
        assert!(
            ws_mount["options"]
                .as_array()
                .unwrap()
                .contains(&json!("ro"))
        );
        assert!(
            mounts
                .iter()
                .all(|m| m["destination"] != "/home" && m["source"] != "/home")
        );
        assert!(spec["root"]["readonly"].as_bool().unwrap());
        assert_eq!(spec["process"]["capabilities"]["effective"], json!([]));
        let args = spec["process"]["args"].as_array().unwrap();
        assert!(args.contains(&json!("--egress-socket")));
        assert_eq!(args.last().unwrap(), "id");
        let cl = command_line(Path::new("/r"), Path::new("/s"), bundle.path(), "x");
        assert!(cl.contains(&"--network=none".to_string()));
    }
}
