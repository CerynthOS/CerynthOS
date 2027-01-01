//! Optional integration with Person 2's existing Guard protocol; no policy fallback.
use crate::{AgentService, process::PreparedLaunch, registry::Registry};
use anyhow::{Context, Result, ensure};
use cerynth_agent_api::{LaunchRequest, Session};
use cerynth_agent_protocols::guard::GuardClient;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{collections::BTreeSet, path::PathBuf, sync::Arc};
use uuid::Uuid;

/// Where Guard mounts its hook client inside every Guard sandbox.
const GUARD_HOOK_IN_SANDBOX: &str = "/run/agent/cerynth-guard-hook";
/// `OpenCode` loads global plugins from here (the sandbox home is `/home/agent`).
const OPENCODE_PLUGIN_IN_SANDBOX: &str = "/home/agent/.config/opencode/plugin/cerynth-guard.js";
/// Asks Guard before every `OpenCode` tool call; a refusal aborts the call.
const OPENCODE_GUARD_PLUGIN: &str = r#"// Cerynth Guard for OpenCode: every tool call is checked by Guard first.
import { spawnSync } from "node:child_process";
export const CerynthGuard = async () => ({
  "tool.execute.before": async (input, output) => {
    const hook = process.env.CERYNTH_GUARD_HOOK;
    if (!hook) throw new Error("Cerynth Guard is unavailable; tool call refused");
    const run = spawnSync(hook, ["opencode"], {
      input: JSON.stringify({ tool: input.tool, args: output.args ?? {} }),
      encoding: "utf8",
      timeout: 330000,
    });
    if (run.status !== 0) {
      throw new Error((run.stderr || "").trim() || "Cerynth Guard refused this tool call");
    }
  },
});
"#;

/// Claude Code settings that route every tool call through Guard first.
fn claude_guard_settings() -> String {
    json!({"hooks":{"PreToolUse":[{"matcher":"*","hooks":[
        {"type":"command","command":format!("{GUARD_HOOK_IN_SANDBOX} claude-code"),"timeout":330}]}]}})
    .to_string()
}

/// Harness arguments that make the harness ask Guard before each tool call.
/// Codex and Hermes offer no pre-tool hook, so for them Guard's decisions on
/// tool calls stay advisory; the sandbox, egress gateway and broker still apply.
fn hook_arguments(harness: cerynth_agent_api::HarnessKind) -> Vec<String> {
    match harness {
        cerynth_agent_api::HarnessKind::ClaudeCode => {
            vec!["--settings".into(), claude_guard_settings()]
        }
        _ => Vec::new(),
    }
}

/// Extra sandbox options placed before the bwrap payload separator: the
/// `OpenCode` plugin, and the task id for task-scoped approvals.
fn insert_sandbox_options(argv: &mut Vec<String>, options: Vec<String>) -> Result<()> {
    if options.is_empty() {
        return Ok(());
    }
    let separator = argv
        .iter()
        .skip(1)
        .position(|a| a == "--")
        .map(|i| i + 1)
        .context("Guard launch argv has no payload separator")?;
    argv.splice(separator..separator, options);
    Ok(())
}

fn accepted(response: &Value) -> bool {
    response["type"] == "ok"
}

fn profile_arguments(response: &Value) -> Result<Vec<String>> {
    ensure!(
        response["type"] == "launch",
        "Guard denied the launch profile"
    );
    let mut argv: Vec<String> = serde_json::from_value(response["argv"].clone())?;
    ensure!(
        !argv.is_empty()
            && argv.len() <= 512
            && argv.iter().all(|a| a.len() <= 8192 && !a.contains('\0')),
        "invalid Guard launch argv"
    );
    ensure!(
        matches!(argv[0].as_str(), "bwrap" | "/usr/bin/bwrap")
            && argv.iter().any(|a| a == "/run/agent/cerynth-guard-exec"),
        "unsupported Guard launcher"
    );
    argv[0] = "/usr/bin/bwrap".into();
    Ok(argv)
}

fn native_command(plan: &PreparedLaunch, command: Vec<String>) -> Vec<String> {
    let mut configured = vec!["/usr/bin/env".into()];
    for (key, value) in &plan.environment {
        if matches!(
            key.as_str(),
            "OPENCODE_CONFIG_CONTENT"
                | "OPENCODE_DISABLE_AUTOUPDATE"
                | "OPENCODE_DISABLE_MODELS_FETCH"
                | "DO_NOT_TRACK"
        ) {
            configured.push(format!("{key}={value}"));
        }
    }
    configured.extend(command);
    configured
}

impl AgentService {
    pub(crate) fn check_control_workspace(&self, workspace: &std::path::Path) -> Result<()> {
        let mut protected = vec![self.directory.canonicalize()?];
        protected.push(crate::effects::root());
        if let Some(client) = &self.shared_resources {
            protected.push(client.authority.directory().into());
        }
        if let Some(control) = &self.inference_control {
            protected.push(control.directory().canonicalize()?);
        }
        if let Some(control) = &self.guard_control {
            protected.push(
                control
                    .socket()
                    .parent()
                    .context("Guard control parent missing")?
                    .canonicalize()?,
            );
        }
        let native = crate::native_guard::runtime_root();
        if native.exists() {
            protected.push(native.canonicalize()?);
        }
        ensure!(
            !protected.iter().any(|path| path.starts_with(workspace)),
            "workspace would expose a management control directory"
        );
        Ok(())
    }
    pub(crate) async fn bind_guard(
        &self,
        session: &Session,
        launch: &LaunchRequest,
        plan: &mut PreparedLaunch,
    ) -> Result<()> {
        let Some(policy) = &session.spec.runtime.guard else {
            return Ok(());
        };
        ensure!(
            !policy.capabilities.iter().any(|cap| cap.kind == "gpu.use")
                || session.execution.gpu_job_id.is_some(),
            "GPU device profiles require an admitted supervised job"
        );
        let client = if policy.native_inference {
            let current = self.runtime.lock().await.registry.get(session.id)?;
            GuardClient::new(
                current
                    .execution
                    .guard_socket
                    .context("native Guard gateway was not prepared")?,
            )?
        } else {
            self.guard_control
                .clone()
                .context("Guard is required; configure CERYNTH_GUARD_SOCKET")?
        };
        ensure!(
            plan.unit.is_some(),
            "Guard launch requires an owned systemd scope"
        );
        self.check_guard_paths(session, &client)?;
        self.runtime.lock().await.registry.update(session.id, |s| {
            s.execution.guard_socket = Some(client.socket().into());
            s.execution.guard_cleanup_pending = true;
            Registry::record_event(s, "guard_registration_requested");
            Ok(())
        })?;
        let registration = json!({"op":"register_session","registration":{
            "session_id":session.id,"parent_session_id":session.spec.runtime.parent_id,
            "mode":"managed","workspace":session.spec.workspace,"capabilities":policy.capabilities,
            "harness":session.spec.harness,"remotes":policy.remotes,
            // Lets Guard freeze the agent's processes when the user pauses it.
            "systemd_unit":plan.unit}});
        let mut response = client.request(registration.clone()).await?;
        if response["type"] == "decision" {
            // The parent's spawn grant needs the person: nothing is registered
            // yet. Wait for the answer, then register once with the approval.
            response = self
                .await_spawn_approval(session, &client, &response, registration)
                .await?;
        }
        if !accepted(&response) {
            // Explicit denial of this new UUID grants no authority. Transport
            // failure instead leaves cleanup pending because registration is unknown.
            ensure!(
                response["type"] == "error",
                "invalid Guard registration response"
            );
            self.runtime.lock().await.registry.update(session.id, |s| {
                s.execution.guard_cleanup_pending = s.execution.native_guard_unit.is_some();
                Registry::record_event(s, "guard_registration_denied");
                Ok(())
            })?;
            let code = response["code"]
                .as_str()
                .filter(|code| {
                    code.len() <= 128 && code.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
                })
                .unwrap_or("unknown_reason");
            anyhow::bail!("Guard denied session registration: {code}");
        }
        self.authorize_gpu(session, launch, &client).await?;
        let program = launch.program.canonicalize()?;
        let program = program.strip_prefix(&session.spec.workspace).map_or_else(
            |_| program.clone(),
            |relative| PathBuf::from("/workspace").join(relative),
        );
        let mut cmd = vec![program.to_string_lossy().into_owned()];
        cmd.extend(hook_arguments(session.spec.harness));
        cmd.extend(launch.args.clone());
        if policy.native_inference {
            cmd = native_command(plan, cmd);
        }
        let response = client
            .request(json!({"op":"launch_profile","session_id":session.id,"cmd":cmd}))
            .await?;
        let mut argv = profile_arguments(&response)?;
        insert_sandbox_options(&mut argv, self.sandbox_options(session)?)?;
        self.journal_guard_socket(session.id, &client, &mut argv)
            .await?;
        let digest = format!("{:x}", Sha256::digest(serde_json::to_vec(&argv)?));
        let separator = plan
            .args
            .iter()
            .position(|arg| arg == "--")
            .context("resource wrapper is missing")?;
        plan.args.truncate(separator + 1);
        plan.args.extend(argv);
        self.runtime.lock().await.registry.update(session.id, |s| {
            s.execution.guard_profile_digest = Some(digest);
            Registry::record_event(s, "guard_profile_selected");
            Ok(())
        })?;
        Ok(())
    }

    /// Sandbox options for the harness's Guard hook and the session's task.
    fn sandbox_options(&self, session: &Session) -> Result<Vec<String>> {
        let mut options = Vec::new();
        if session.spec.harness == cerynth_agent_api::HarnessKind::OpenCode {
            let plugin = self.opencode_guard_plugin()?;
            options.extend([
                "--dir".into(),
                "/home/agent/.config/opencode/plugin".into(),
                "--ro-bind".into(),
                plugin.to_string_lossy().into_owned(),
                OPENCODE_PLUGIN_IN_SANDBOX.into(),
            ]);
        }
        if let Some(task) = &session.spec.runtime.task {
            options.extend([
                "--setenv".into(),
                "CERYNTH_TASK_ID".into(),
                task.id.to_string(),
            ]);
        }
        Ok(options)
    }

    /// The `OpenCode` Guard plugin, written once, owner-only, outside any workspace.
    fn opencode_guard_plugin(&self) -> Result<PathBuf> {
        use std::{
            io::Write,
            os::unix::fs::{DirBuilderExt, MetadataExt, PermissionsExt},
        };
        let directory = self.directory.join("harness-profiles");
        std::fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&directory)?;
        let path = directory.join("opencode-guard.js");
        if path.exists() {
            let metadata = std::fs::symlink_metadata(&path)?;
            ensure!(
                metadata.is_file()
                    && metadata.uid() == nix::unistd::getuid().as_raw()
                    && metadata.mode() & 0o777 == 0o600
                    && std::fs::read(&path)? == OPENCODE_GUARD_PLUGIN.as_bytes(),
                "OpenCode Guard plugin changed"
            );
        } else {
            let mut file = tempfile::NamedTempFile::new_in(&directory)?;
            file.as_file()
                .set_permissions(std::fs::Permissions::from_mode(0o600))?;
            file.write_all(OPENCODE_GUARD_PLUGIN.as_bytes())?;
            file.as_file().sync_all()?;
            file.persist_noclobber(&path)?;
        }
        Ok(path)
    }

    async fn await_spawn_approval(
        &self,
        session: &Session,
        client: &GuardClient,
        pending: &Value,
        mut registration: Value,
    ) -> Result<Value> {
        let decision = &pending["decision"];
        let approval_id: Uuid = serde_json::from_value(decision["approval"]["approval_id"].clone())
            .context("Guard asked for spawn approval without an approval id")?;
        // The spawn is the parent's action, so Guard's decision names the parent.
        let parent = session
            .spec
            .runtime
            .parent_id
            .context("Guard asked a session without a parent for spawn approval")?;
        ensure!(
            decision["session_id"] == parent.to_string()
                && decision["decision"] == "approval_required",
            "invalid Guard spawn approval response"
        );
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)?
            .as_secs();
        let expires = decision["approval"]["expires_at"].as_u64().unwrap_or(now);
        // Guard resolves the wait at the approval's expiry at the latest.
        let wait = std::time::Duration::from_secs(expires.saturating_sub(now).clamp(1, 900) + 5);
        self.runtime.lock().await.registry.update(session.id, |s| {
            Registry::record_event(s, "guard_spawn_approval_requested");
            Ok(())
        })?;
        let answer = client
            .request_within(
                json!({"op":"await_approval","approval_id":approval_id}),
                wait,
            )
            .await?;
        let approved = answer["type"] == "decision"
            && answer["decision"]["decision"] == "allow"
            && answer["decision"]["approval"]["approval_id"] == approval_id.to_string();
        self.runtime.lock().await.registry.update(session.id, |s| {
            if approved {
                Registry::record_event(s, "guard_spawn_approved");
            } else {
                // Guard registered nothing for this child, so nothing needs releasing.
                s.execution.guard_cleanup_pending = s.execution.native_guard_unit.is_some();
                Registry::record_event(s, "guard_spawn_denied");
            }
            Ok(())
        })?;
        ensure!(
            approved,
            "the person denied starting this agent, or the request expired"
        );
        registration["registration"]["spawn_approval"] = json!(approval_id);
        client.request(registration).await
    }

    async fn journal_guard_socket(
        &self,
        id: Uuid,
        client: &GuardClient,
        argv: &mut [String],
    ) -> Result<()> {
        let socket = client
            .socket()
            .parent()
            .context("Guard runtime missing")?
            .join("sessions")
            .join(format!("{id}.sock"));
        let gateway =
            crate::effects::gateway(id, self.effects.clone(), GuardClient::new(socket.clone())?)?;
        let proxy = crate::effects::root().join(format!("{id}.sock"));
        let mut replaced = false;
        for index in 0..argv.len().saturating_sub(2) {
            if matches!(argv[index].as_str(), "--bind" | "--ro-bind")
                && argv[index + 1] == socket.to_string_lossy()
                && argv[index + 2] == "/run/agent/guard.sock"
            {
                argv[index + 1] = proxy.to_string_lossy().into_owned();
                replaced = true;
            }
        }
        ensure!(
            replaced,
            "Guard profile did not expose the expected session broker socket"
        );
        self.effect_gateways.lock().await.insert(id, gateway);
        Ok(())
    }

    async fn authorize_gpu(
        &self,
        session: &Session,
        launch: &LaunchRequest,
        client: &GuardClient,
    ) -> Result<()> {
        let Some(job_id) = session.execution.gpu_job_id else {
            return Ok(());
        };
        let job = self
            .gpu
            .lock()
            .await
            .jobs
            .get(&job_id)
            .cloned()
            .context("GPU lease unavailable")?;
        ensure!(
            job.supervised && job.cleanup_pending && job.request.session_id == session.id,
            "GPU execution lease mismatch"
        );
        let request_id = Uuid::new_v4();
        let fingerprint = format!("{:x}", Sha256::digest(serde_json::to_vec(launch)?));
        let response=client.request(json!({"op":"decide","request":{
            "schema":"cerynth.guard/v1alpha1","request_id":request_id,"session_id":session.id,
            "action":{"kind":"gpu.use","target":job.request.device_id,
                "args":{"job_id":job_id,"memory_bytes":job.request.memory_bytes,"launch_sha256":fingerprint}},
            "context":{"origin":"system","provenance":["cerynth-agentd-owned-gpu-job"]}}})).await?;
        ensure!(
            response["type"] == "decision"
                && response["decision"]["request_id"] == request_id.to_string()
                && response["decision"]["session_id"] == session.id.to_string()
                && response["decision"]["decision"] == "allow"
                && matches!(
                    response["decision"]["enforcement"].as_str(),
                    Some("advisory" | "enforced")
                ),
            "Guard did not authorize the GPU launch"
        );
        self.runtime.lock().await.registry.update(session.id, |s| {
            s.execution.gpu_authorization = Some(cerynth_agent_api::GpuAuthorizationReceipt {
                request_id,
                job_id,
                launch_sha256: fingerprint,
                policy_enforcement: response["decision"]["enforcement"]
                    .as_str()
                    .context("Guard enforcement missing")?
                    .into(),
            });
            Registry::record_event(s, "guard_gpu_authorized");
            Ok(())
        })?;
        Ok(())
    }

    fn check_guard_paths(&self, session: &Session, client: &GuardClient) -> Result<()> {
        ensure!(
            session.execution.worktree.is_none(),
            "provide the final isolated workspace before Guard registration"
        );
        let mut protected = vec![
            crate::effects::root(),
            self.directory.canonicalize()?,
            client
                .socket()
                .parent()
                .context("Guard socket directory missing")?
                .canonicalize()?,
        ];
        if let Some(client) = &self.shared_resources {
            protected.push(client.authority.directory().into());
        }
        if let Some(path) = std::env::var_os("CERYNTH_INFERENCE_DIR") {
            protected.push(PathBuf::from(path).canonicalize()?);
        }
        let native_root = crate::native_guard::runtime_root();
        if native_root.exists() {
            protected.push(native_root.canonicalize()?);
        }
        ensure!(
            !protected
                .iter()
                .any(|path| path.starts_with(&session.spec.workspace)),
            "workspace would expose a control directory"
        );
        for capability in &session
            .spec
            .runtime
            .guard
            .as_ref()
            .context("Guard policy missing")?
            .capabilities
        {
            if matches!(capability.kind.as_str(), "fs.read" | "fs.write")
                && capability.target != "workspace"
            {
                let path = PathBuf::from(capability.target.trim_end_matches('*')).canonicalize()?;
                ensure!(
                    !protected
                        .iter()
                        .any(|p| p.starts_with(&path) || path.starts_with(p)),
                    "Guard grants must not expose control directories"
                );
            }
        }
        Ok(())
    }

    /// End leaf authorizations only after their process boundary is empty. A
    /// Guard failure remains visible and blocks archival; it never means success.
    pub(crate) async fn release_guard_sessions(&self) -> Result<()> {
        let _cleanup = self.guard_cleanup_lock.lock().await;
        let mut unavailable = BTreeSet::new();
        loop {
            let sessions = self.runtime.lock().await.registry.list();
            let eligible: Vec<_> = sessions
                .iter()
                .filter(|s| {
                    s.state.is_terminal()
                        && !s.execution.cleanup_pending
                        && s.execution.guard_cleanup_pending
                        && !sessions.iter().any(|child| {
                            child.spec.runtime.parent_id == Some(s.id)
                                && (child.execution.guard_cleanup_pending
                                    || child.execution.cleanup_pending
                                    || !child.state.is_terminal())
                        })
                })
                .cloned()
                .collect();
            let mut progress = false;
            for session in eligible {
                let Some(socket) = session.execution.guard_socket.clone() else {
                    continue;
                };
                if unavailable.contains(&socket) {
                    continue;
                }
                let client = GuardClient::new(socket.clone())?;
                let response = client
                    .request(json!({"op":"end_session","session_id":session.id}))
                    .await;
                let ended = match response {
                    Ok(response) if accepted(&response) => true,
                    Ok(response)
                        if response["type"] == "error" && response["code"] == "session_unknown" =>
                    {
                        // The same code also means a busy parent. Only an empty
                        // Guard registry proves there is no remaining authority.
                        client
                            .request(json!({"op":"status"}))
                            .await
                            .is_ok_and(|s| s["type"] == "status" && s["sessions"] == 0)
                    }
                    _ => false,
                };
                let private_gateway = session.execution.native_guard_unit.is_some();
                if private_gateway {
                    // This service holds only this root's authority. Stopping
                    // its exact owned scope destroys that authority even if its
                    // control API failed or registration never completed.
                    self.stop_native_guard(&session).await?;
                }
                if ended || private_gateway {
                    self.effect_gateways.lock().await.remove(&session.id);
                    self.runtime.lock().await.registry.update(session.id, |s| {
                        s.execution.guard_cleanup_pending = false;
                        Registry::record_event(
                            s,
                            if ended {
                                "guard_session_ended"
                            } else {
                                "native_guard_gateway_terminated"
                            },
                        );
                        Ok(())
                    })?;
                    progress = true;
                } else {
                    unavailable.insert(socket);
                }
            }
            if !progress {
                return Ok(());
            }
        }
    }

    pub(crate) async fn cleanup_session(self: &Arc<Self>, id: Uuid) -> Result<Value> {
        let session = {
            let mut runtime = self.runtime.lock().await;
            let session = runtime.registry.get(id)?;
            ensure!(
                session.state.is_terminal(),
                "stop the session before retrying cleanup"
            );
            crate::orchestration::cancel_tree(&mut runtime, id, false, "parent_cleanup")?;
            session
        };
        if session.execution.cleanup_pending {
            tokio::task::spawn_blocking(move || crate::process::recover(&session)).await??;
            self.runtime.lock().await.registry.update(id, |s| {
                s.execution.cleanup_pending = false;
                s.execution.workspace_preparing = false;
                Ok(())
            })?;
        }
        self.release_guard_sessions().await?;
        self.finish_gpu(id, false).await?;
        self.release_model_residency().await?;
        self.release_resources().await?;
        self.session_records(Some(id)).await
    }
}

#[cfg(test)]
mod hook_tests {
    use super::*;

    #[test]
    fn claude_code_gets_a_pre_tool_hook_and_others_do_not() {
        let args = hook_arguments(cerynth_agent_api::HarnessKind::ClaudeCode);
        assert_eq!(args[0], "--settings");
        let settings: Value = serde_json::from_str(&args[1]).unwrap();
        assert_eq!(
            settings["hooks"]["PreToolUse"][0]["hooks"][0]["command"],
            "/run/agent/cerynth-guard-hook claude-code"
        );
        assert_eq!(
            hook_arguments(cerynth_agent_api::HarnessKind::Codex),
            Vec::<String>::new()
        );
        assert_eq!(
            hook_arguments(cerynth_agent_api::HarnessKind::OpenCode),
            Vec::<String>::new()
        );
    }

    #[test]
    fn sandbox_options_go_before_the_payload() {
        let mut argv: Vec<String> = [
            "/usr/bin/bwrap",
            "--ro-bind",
            "/a",
            "/a",
            "--",
            "/run/agent/cerynth-guard-exec",
            "--",
            "x",
        ]
        .map(String::from)
        .to_vec();
        insert_sandbox_options(
            &mut argv,
            vec!["--setenv".into(), "CERYNTH_TASK_ID".into(), "t".into()],
        )
        .unwrap();
        assert_eq!(argv[4..8], ["--setenv", "CERYNTH_TASK_ID", "t", "--"]);
        assert_eq!(argv.last().unwrap(), "x");
        let mut no_separator: Vec<String> = vec!["/usr/bin/bwrap".into()];
        assert!(insert_sandbox_options(&mut no_separator, vec!["--dir".into()]).is_err());
        assert!(OPENCODE_GUARD_PLUGIN.contains("tool.execute.before"));
    }
}
