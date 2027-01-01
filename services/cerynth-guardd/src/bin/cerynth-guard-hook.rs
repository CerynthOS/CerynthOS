//! `cerynth-guard-hook`: ask Guard before a harness runs a tool.
//!
//! Runs inside the sandbox (Guard binds it at `/run/agent/cerynth-guard-hook`
//! and sets `CERYNTH_GUARD_HOOK`) and talks only to the session's own socket
//! (`CERYNTH_GUARD_SOCKET`). It fails closed: if Guard can't be reached, or
//! an approval isn't answered in time, the answer is deny.
//!
//! ```text
//! cerynth-guard-hook decide tool.exec pytest --args '{"command":"pytest -q"}' [--task T] [--wait 300]
//!     exit 0 allow, 1 deny, 2 still waiting for approval (only with --wait 0)
//! cerynth-guard-hook claude-code [--wait 300]
//!     Claude Code PreToolUse hook: reads the hook JSON on stdin and prints
//!     the permission decision JSON.
//! ```
//!
//! Wiring it into each harness's launch (hook configuration) is the
//! runtime adapter's job; this binary is the Guard side of that contract.

use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::process::ExitCode;
use std::time::Duration;

use cerynth_security::{ActionRequest, CapabilityKind};
use serde_json::{Value, json};
use uuid::Uuid;

fn socket() -> PathBuf {
    std::env::var_os("CERYNTH_GUARD_SOCKET")
        .map_or_else(|| PathBuf::from("/run/agent/guard.sock"), PathBuf::from)
}

fn call(request: &Value, timeout: Duration) -> Result<Value, String> {
    let mut s = UnixStream::connect(socket()).map_err(|e| format!("Guard unreachable: {e}"))?;
    s.set_read_timeout(Some(timeout)).ok();
    s.set_write_timeout(Some(Duration::from_secs(10))).ok();
    let mut line = serde_json::to_vec(request).map_err(|e| e.to_string())?;
    line.push(b'\n');
    s.write_all(&line).map_err(|e| e.to_string())?;
    let mut reply = String::new();
    BufReader::new(s.take(1024 * 1024))
        .read_line(&mut reply)
        .map_err(|e| format!("no answer from Guard: {e}"))?;
    serde_json::from_str(&reply).map_err(|e| format!("bad answer from Guard: {e}"))
}

#[derive(Debug, PartialEq, Eq)]
enum Outcome {
    Allow(String),
    Deny(String),
    Waiting(String),
}

fn kind_of(s: &str) -> Option<CapabilityKind> {
    serde_json::from_value::<CapabilityKind>(json!(s))
        .ok()
        .filter(|k| *k != CapabilityKind::Unknown)
}

/// Ask Guard; if it requires approval, wait up to `wait` for the decision.
fn decide(
    kind: CapabilityKind,
    target: &str,
    args: Value,
    task: Option<String>,
    wait: u64,
) -> Outcome {
    let session = std::env::var("CERYNTH_SESSION_ID")
        .ok()
        .and_then(|s| s.parse::<Uuid>().ok())
        .unwrap_or_default();
    let mut req = ActionRequest::new(session, kind, target, args);
    req.context.harness = std::env::var("CERYNTH_HARNESS").ok();
    req.context.task_id = task;
    req.context.provenance = vec!["cerynth-guard-hook".into()];
    let reply = match call(
        &json!({ "op": "decide", "request": req }),
        Duration::from_secs(60),
    ) {
        Ok(r) => r,
        Err(e) => return Outcome::Deny(e),
    };
    let label = |d: &Value| {
        format!(
            "{} ({})",
            d["reason"].as_str().unwrap_or("?"),
            d["policy_id"].as_str().unwrap_or("capability")
        )
    };
    if reply["type"] != "decision" {
        return Outcome::Deny(format!(
            "Guard error: {}",
            reply["message"].as_str().unwrap_or("?")
        ));
    }
    let d = &reply["decision"];
    match d["decision"].as_str() {
        Some("allow") => Outcome::Allow(label(d)),
        Some("approval_required") => {
            let id = d["approval"]["approval_id"]
                .as_str()
                .unwrap_or_default()
                .to_string();
            let summary = d["approval"]["summary"].as_str().unwrap_or("").to_string();
            if wait == 0 {
                return Outcome::Waiting(format!("approval {id} pending: {summary}"));
            }
            match call(
                &json!({ "op": "await_approval", "approval_id": id }),
                Duration::from_secs(wait),
            ) {
                Ok(r) if r["decision"]["decision"] == "allow" => {
                    Outcome::Allow(format!("approved by the user: {summary}"))
                }
                Ok(r) if r["type"] == "decision" => {
                    Outcome::Deny(format!("not approved: {}", label(&r["decision"])))
                }
                // Timeout or error: the request is still pending in Guard,
                // but this tool call does not run.
                _ => Outcome::Deny(format!("approval {id} not answered in {wait}s")),
            }
        }
        _ => Outcome::Deny(label(d)),
    }
}

/// Map one Claude Code tool call to a Guard action, or `None` when the
/// sandbox's mounts already decide it (reads/writes inside the workspace).
fn claude_code_action(tool: &str, input: &Value) -> Option<(CapabilityKind, String, Value)> {
    let path_target = |p: &str| -> Option<String> {
        let inside = |root: &str| p == root || p.starts_with(&format!("{root}/"));
        let traverses = p.split('/').any(|c| c == "..");
        if !traverses
            && (!p.starts_with('/')
                || inside("/workspace")
                || inside("/tmp")
                || inside("/home/agent"))
        {
            None // the mounts already enforce these
        } else {
            Some(p.to_string())
        }
    };
    match tool {
        "Bash" => {
            let command = input["command"].as_str().unwrap_or_default();
            // The program, skipping `VAR=value` prefixes.
            let program = command
                .split_whitespace()
                .find(|w| !w.contains('='))
                .unwrap_or("")
                .rsplit('/')
                .next()
                .unwrap_or("")
                .to_string();
            Some((
                CapabilityKind::ToolExec,
                program,
                json!({ "command": command, "tool": tool }),
            ))
        }
        "Write" | "Edit" | "MultiEdit" | "NotebookEdit" => {
            let p = input["file_path"]
                .as_str()
                .or_else(|| input["notebook_path"].as_str())
                .unwrap_or_default();
            path_target(p).map(|t| (CapabilityKind::FsWrite, t, json!({ "tool": tool })))
        }
        "Read" | "Glob" | "Grep" | "LS" => {
            let p = input["file_path"]
                .as_str()
                .or_else(|| input["path"].as_str())
                .unwrap_or("/workspace");
            path_target(p).map(|t| (CapabilityKind::FsRead, t, json!({ "tool": tool })))
        }
        "WebFetch" => {
            let url = input["url"].as_str().unwrap_or_default();
            let host = url
                .split("://")
                .nth(1)
                .unwrap_or(url)
                .split(['/', '?', '#'])
                .next()
                .unwrap_or("");
            let host = host.rsplit('@').next().unwrap_or(host);
            let target = if host.contains(':') {
                host.to_string()
            } else if url.starts_with("http://") {
                format!("{host}:80")
            } else {
                format!("{host}:443")
            };
            Some((
                CapabilityKind::NetEgress,
                target,
                json!({ "url": url, "tool": tool }),
            ))
        }
        other => Some((
            CapabilityKind::ToolExec,
            other.to_string(),
            json!({ "tool": other }),
        )),
    }
}

fn claude_code(wait: u64) -> ExitCode {
    let mut text = String::new();
    let event: Value = if std::io::stdin()
        .take(4 * 1024 * 1024)
        .read_to_string(&mut text)
        .is_ok()
    {
        serde_json::from_str(&text).unwrap_or(Value::Null)
    } else {
        Value::Null
    };
    let tool = event["tool_name"].as_str().unwrap_or("");
    let outcome = if tool.is_empty() {
        Outcome::Deny("unreadable hook input".into())
    } else {
        match claude_code_action(tool, &event["tool_input"]) {
            None => Outcome::Allow("inside the sandbox's own mounts".into()),
            Some((kind, target, args)) => decide(
                kind,
                &target,
                args,
                std::env::var("CERYNTH_TASK_ID").ok(),
                wait,
            ),
        }
    };
    let (decision, reason) = match outcome {
        Outcome::Allow(r) => ("allow", format!("Cerynth Guard: {r}")),
        Outcome::Deny(r) | Outcome::Waiting(r) => ("deny", format!("Cerynth Guard: {r}")),
    };
    println!(
        "{}",
        json!({ "hookSpecificOutput": { "hookEventName": "PreToolUse",
            "permissionDecision": decision, "permissionDecisionReason": reason } })
    );
    ExitCode::SUCCESS
}

/// OpenCode tool names and argument keys, mapped onto the Claude Code ones
/// so both harnesses share one set of rules.
fn opencode_action(tool: &str, args: &Value) -> Option<(CapabilityKind, String, Value)> {
    let path = |key: &str| json!({ "file_path": args[key].as_str().unwrap_or("") });
    match tool {
        "bash" => claude_code_action("Bash", &json!({ "command": args["command"] })),
        "read" => claude_code_action("Read", &path("filePath")),
        "write" => claude_code_action("Write", &path("filePath")),
        "edit" | "patch" | "multiedit" => claude_code_action("Edit", &path("filePath")),
        "glob" | "grep" | "list" | "ls" => {
            let dir = args["path"].as_str().unwrap_or(".");
            claude_code_action("Read", &json!({ "file_path": dir }))
        }
        "webfetch" => claude_code_action("WebFetch", &json!({ "url": args["url"] })),
        // Planning and bookkeeping tools touch nothing outside the session.
        "todowrite" | "todoread" | "task" => None,
        other => claude_code_action(other, args),
    }
}

/// OpenCode plugin hook: `{"tool": ..., "args": {...}}` on stdin. Exit 0 to
/// allow; exit 2 with the reason on stderr to refuse the tool call.
fn opencode(wait: u64) -> ExitCode {
    let mut text = String::new();
    let event: Value = if std::io::stdin()
        .take(4 * 1024 * 1024)
        .read_to_string(&mut text)
        .is_ok()
    {
        serde_json::from_str(&text).unwrap_or(Value::Null)
    } else {
        Value::Null
    };
    let tool = event["tool"].as_str().unwrap_or("");
    let outcome = if tool.is_empty() {
        Outcome::Deny("unreadable hook input".into())
    } else {
        match opencode_action(tool, &event["args"]) {
            None => Outcome::Allow("inside the sandbox's own mounts".into()),
            Some((kind, target, args)) => decide(
                kind,
                &target,
                args,
                std::env::var("CERYNTH_TASK_ID").ok(),
                wait,
            ),
        }
    };
    match outcome {
        Outcome::Allow(_) => ExitCode::SUCCESS,
        Outcome::Deny(r) | Outcome::Waiting(r) => {
            eprintln!("Cerynth Guard: {r}");
            ExitCode::from(2)
        }
    }
}

fn usage() -> ExitCode {
    eprintln!(
        "usage: cerynth-guard-hook decide <kind> <target> [--args JSON] [--task ID] [--wait SECS]\n       cerynth-guard-hook claude-code [--wait SECS]\n       cerynth-guard-hook opencode [--wait SECS]"
    );
    ExitCode::from(64)
}

fn main() -> ExitCode {
    let argv: Vec<String> = std::env::args().skip(1).collect();
    let flag = |name: &str| {
        argv.iter()
            .position(|a| a == name)
            .and_then(|i| argv.get(i + 1))
            .cloned()
    };
    let wait = flag("--wait").and_then(|w| w.parse().ok()).unwrap_or(300);
    match argv.first().map(String::as_str) {
        Some("claude-code") => claude_code(wait),
        Some("opencode") => opencode(wait),
        Some("decide") => {
            let (Some(kind), Some(target)) = (argv.get(1).and_then(|k| kind_of(k)), argv.get(2))
            else {
                return usage();
            };
            let args = flag("--args")
                .and_then(|a| serde_json::from_str(&a).ok())
                .unwrap_or_else(|| json!({}));
            let outcome = decide(kind, target, args, flag("--task"), wait);
            let (code, text) = match &outcome {
                Outcome::Allow(r) => (0, format!("allow: {r}")),
                Outcome::Deny(r) => (1, format!("deny: {r}")),
                Outcome::Waiting(r) => (2, format!("waiting: {r}")),
            };
            println!("{text}");
            ExitCode::from(code)
        }
        _ => usage(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn opencode_tools_share_the_claude_code_rules() {
        assert!(opencode_action("write", &json!({"filePath": "/workspace/a.rs"})).is_none());
        let (kind, target, _) =
            opencode_action("edit", &json!({"filePath": "/etc/passwd"})).unwrap();
        assert_eq!(kind, CapabilityKind::FsWrite);
        assert_eq!(target, "/etc/passwd");
        assert_eq!(
            opencode_action("bash", &json!({"command": "ls"})).map(|a| a.0),
            claude_code_action("Bash", &json!({"command": "ls"})).map(|a| a.0)
        );
        assert_eq!(
            opencode_action("webfetch", &json!({"url": "https://docs.rs/x"}))
                .unwrap()
                .0,
            CapabilityKind::NetEgress
        );
        assert!(opencode_action("todowrite", &json!({})).is_none());
        assert_eq!(
            opencode_action("mystery_mcp_tool", &json!({})).unwrap().0,
            CapabilityKind::ToolExec
        );
    }

    #[test]
    fn claude_code_tools_map_to_guard_actions() {
        let a = claude_code_action(
            "Bash",
            &json!({"command": "FOO=1 /usr/bin/git push origin main"}),
        )
        .unwrap();
        assert_eq!((a.0, a.1.as_str()), (CapabilityKind::ToolExec, "git"));
        assert!(
            claude_code_action("Write", &json!({"file_path": "/workspace/src/a.rs"})).is_none()
        );
        let a = claude_code_action("Edit", &json!({"file_path": "/etc/passwd"})).unwrap();
        assert_eq!(
            (a.0, a.1.as_str()),
            (CapabilityKind::FsWrite, "/etc/passwd")
        );
        let a =
            claude_code_action("WebFetch", &json!({"url": "https://user@docs.rs/x?y"})).unwrap();
        assert_eq!(
            (a.0, a.1.as_str()),
            (CapabilityKind::NetEgress, "docs.rs:443")
        );
        let a = claude_code_action("mcp__github__create_issue", &json!({})).unwrap();
        assert_eq!(a.1, "mcp__github__create_issue");
        assert!(claude_code_action("Read", &json!({"file_path": "/workspace/../etc/x"})).is_some());
    }

    #[test]
    fn unreachable_guard_denies() {
        // SAFETY of the test: a socket path that can't exist.
        let outcome = {
            let _guard = EnvGuard::set("CERYNTH_GUARD_SOCKET", "/nonexistent/guard.sock");
            decide(CapabilityKind::ToolExec, "pytest", json!({}), None, 1)
        };
        assert!(matches!(outcome, Outcome::Deny(_)));
    }

    struct EnvGuard(&'static str);
    impl EnvGuard {
        fn set(k: &'static str, v: &str) -> Self {
            // SAFETY: tests in this binary don't read the environment
            // concurrently with this one.
            unsafe { std::env::set_var(k, v) };
            Self(k)
        }
    }
    impl Drop for EnvGuard {
        fn drop(&mut self) {
            // SAFETY: as above.
            unsafe { std::env::remove_var(self.0) };
        }
    }
}
