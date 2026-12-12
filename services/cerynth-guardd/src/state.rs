//! Guard's state and decision logic: sessions, approvals, audit, events.

use std::collections::{HashMap, HashSet};
use std::os::unix::fs::DirBuilderExt;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use cerynth_security::audit::AuditLog;
use cerynth_security::decision::now_secs;
use cerynth_security::policy::PolicyEngine;
use cerynth_security::{
    ActionRequest, ApprovalAnswer, ApprovalInfo, ApprovalResponse, CapabilityKind, Enforcement,
    HostPaths, Mode, Reason, Risk, SandboxProfile, SecurityDecision, SessionMode, Verdict,
};
use serde_json::json;
use tokio::sync::{Notify, broadcast};
use uuid::Uuid;

use crate::git;
use crate::protocol::{PendingView, Registration};
use crate::vault::Vault;

pub struct Config {
    pub endpoints: std::collections::BTreeMap<String, crate::egress::Endpoint>,
    pub runtime_dir: PathBuf,
    pub mirror_dir: PathBuf,
    pub guard_exec: PathBuf,
    pub approval_ttl: Duration,
    pub allow_file_remotes: bool,
    pub policy_source: String,
}

struct SessionEntry {
    reg: Registration,
    children: HashSet<Uuid>,
}

#[derive(Clone)]
enum PendingState {
    Waiting,
    Executing,
    // Boxed: the resolved decision is far larger than `Waiting`, and most
    // pending entries are waiting.
    Resolved(Box<SecurityDecision>),
}

struct Pending {
    request: ActionRequest,
    info: ApprovalInfo,
    state: PendingState,
}

#[derive(Default)]
struct Inner {
    sessions: HashMap<Uuid, SessionEntry>,
    approvals: HashMap<Uuid, Pending>,
}

pub struct Guard {
    pub cfg: Config,
    policy: PolicyEngine,
    pub vault: Vault,
    audit: Mutex<AuditLog>,
    inner: Mutex<Inner>,
    approval_notify: Notify,
    pub events: broadcast::Sender<serde_json::Value>,
}

fn risk_of(kind: CapabilityKind) -> Risk {
    match kind {
        CapabilityKind::GitPush | CapabilityKind::CredentialUse | CapabilityKind::FsWrite => {
            Risk::High
        }
        CapabilityKind::NetEgress | CapabilityKind::GpuUse | CapabilityKind::SessionSpawn => {
            Risk::Medium
        }
        _ => Risk::Low,
    }
}

fn summary(req: &ActionRequest) -> String {
    match req.action.kind {
        CapabilityKind::GitPush => {
            let commit = req
                .action
                .args
                .get("commit")
                .and_then(|c| c.as_str())
                .unwrap_or("?");
            format!(
                "Push commit {} to {}",
                commit.chars().take(12).collect::<String>(),
                req.action.target
            )
        }
        CapabilityKind::SessionSpawn => {
            let caps = req
                .action
                .args
                .get("capabilities")
                .and_then(|c| c.as_array())
                .map_or(0, Vec::len);
            let harness = req
                .action
                .args
                .get("harness")
                .and_then(|h| h.as_str())
                .unwrap_or("agent");
            format!("Spawn a child {harness} session with {caps} capabilities")
        }
        CapabilityKind::NetEgress => format!("Connect to {}", req.action.target),
        CapabilityKind::FsWrite => format!("Write to {}", req.action.target),
        CapabilityKind::CredentialUse => format!("Use credential {}", req.action.target),
        k => format!("{} {}", k.as_str(), req.action.target),
    }
}

/// Outcome of a successful `RegisterSession`.
#[derive(Debug)]
pub enum Registered {
    Registered,
    /// The parent's `session.spawn` grant requires approval. Nothing was
    /// registered. After the user approves, send the same registration again
    /// with `spawn_approval` set to the approval id.
    NeedsApproval(Box<SecurityDecision>),
}

/// The spawn action a child registration asks its parent's authority for.
/// The digest binds the approval to this exact child: its id, harness,
/// workspace, capabilities and remotes.
fn spawn_request(parent: Uuid, reg: &Registration) -> ActionRequest {
    let mut unbound = reg.clone();
    unbound.spawn_approval = None;
    let registration_digest = format!(
        "sha256:{}",
        hex::encode(<sha2::Sha256 as sha2::Digest>::digest(
            cerynth_security::decision::canonical_json(
                &serde_json::to_value(&unbound).unwrap_or_default()
            )
        ))
    );
    ActionRequest::new(
        parent,
        CapabilityKind::SessionSpawn,
        "child",
        json!({
            "child_session_id": reg.session.session_id,
            "harness": reg.session.harness,
            "workspace": reg.session.workspace,
            "capabilities": reg.session.capabilities,
            "remotes": reg.remotes,
            "registration_digest": registration_digest,
        }),
    )
}

impl Guard {
    /// # Errors
    /// The audit log can't be opened or doesn't verify.
    pub fn new(
        cfg: Config,
        policy: PolicyEngine,
        vault: Vault,
        mut audit: AuditLog,
    ) -> anyhow::Result<Arc<Self>> {
        std::fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(cfg.runtime_dir.join("sessions"))?;
        std::fs::create_dir_all(&cfg.mirror_dir)?;
        // Sessions are not yet persisted across restarts. Recover the audit
        // history by explicitly invalidating unresolved approvals, never by
        // silently replaying an operation with a possible external effect.
        let mut unresolved = HashMap::<String, bool>::new();
        use std::io::BufRead as _;
        for line in std::io::BufReader::new(std::fs::File::open(audit.path())?).lines() {
            let record: cerynth_security::audit::AuditRecord = serde_json::from_str(&line?)?;
            if let Some(id) = record.data.get("approval_id").and_then(|v| v.as_str()) {
                match record.event.as_str() {
                    "guard.approval.requested" => {
                        unresolved.insert(id.to_owned(), false);
                    }
                    "guard.approval.claimed" => {
                        if let Some(claimed) = unresolved.get_mut(id) {
                            *claimed = true;
                        }
                    }
                    "guard.approval.resolved" | "guard.approval.invalidated_restart" => {
                        unresolved.remove(id);
                    }
                    _ => {}
                }
            }
        }
        for (id, claimed) in unresolved {
            audit.append("guard.approval.invalidated_restart", json!({
                "approval_id": id,
                "outcome": if claimed { "indeterminate_do_not_retry_automatically" } else { "cancelled" }
            }))?;
        }
        let (events, _) = broadcast::channel(1024);
        Ok(Arc::new(Self {
            cfg,
            policy,
            vault,
            audit: Mutex::new(audit),
            inner: Mutex::new(Inner::default()),
            approval_notify: Notify::new(),
            events,
        }))
    }

    /// Audit and broadcast. Audit failures are fatal for the decision path:
    /// callers turn them into deny.
    pub(crate) fn record(&self, event: &str, data: serde_json::Value) -> anyhow::Result<()> {
        fn redact(value: &mut serde_json::Value, vault: &Vault) {
            match value {
                serde_json::Value::String(s) => *s = vault.redact(s),
                serde_json::Value::Array(items) => {
                    for item in items {
                        redact(item, vault);
                    }
                }
                serde_json::Value::Object(items) => {
                    for item in items.values_mut() {
                        redact(item, vault);
                    }
                }
                _ => {}
            }
        }
        let mut data = data;
        redact(&mut data, &self.vault);
        self.audit
            .lock()
            .map_err(|_| anyhow::anyhow!("audit lock poisoned"))?
            .append(event, data.clone())?;
        let _ = self
            .events
            .send(json!({ "type": event, "ts": now_secs(), "data": data }));
        Ok(())
    }

    pub fn session_socket(&self, id: Uuid) -> PathBuf {
        self.cfg
            .runtime_dir
            .join("sessions")
            .join(format!("{id}.sock"))
    }
    pub fn has_session(&self, id: Uuid) -> bool {
        self.inner
            .lock()
            .is_ok_and(|i| i.sessions.contains_key(&id))
    }

    /// Register a session. Children must name a known parent, stay within its
    /// spawn limit, and ask for a subset of its capabilities. If the parent's
    /// spawn grant requires approval, the first call creates a pending
    /// approval and registers nothing; the call repeated with that approved
    /// `spawn_approval` registers the child, once.
    ///
    /// # Errors
    /// A `Reason` code and message.
    pub fn register(&self, reg: Registration) -> Result<Registered, (Reason, String)> {
        let id = reg.session.session_id;
        let mut spawn_pending: Option<(ActionRequest, ApprovalInfo)> = None;
        {
            let mut inner = self
                .inner
                .lock()
                .map_err(|_| (Reason::GuardUnavailable, "state lock".into()))?;
            if inner.sessions.contains_key(&id) {
                return Err((
                    Reason::PolicyDeny,
                    format!("session {id} already registered"),
                ));
            }
            let mut spawn_needs_approval = false;
            if let Some(parent_id) = reg.session.parent_session_id {
                let parent = inner.sessions.get(&parent_id).ok_or((
                    Reason::SessionUnknown,
                    format!("parent {parent_id} unknown"),
                ))?;
                match parent
                    .reg
                    .session
                    .capabilities
                    .grant(CapabilityKind::SessionSpawn, "child")
                {
                    Some(Mode::Allow) => {}
                    Some(Mode::Approval) => spawn_needs_approval = true,
                    _ => {
                        return Err((
                            Reason::NoMatchingCapability,
                            "parent may not spawn sessions".into(),
                        ));
                    }
                }
                if parent.children.len() >= parent.reg.session.capabilities.spawn_limit() as usize {
                    return Err((
                        Reason::SpawnLimitReached,
                        format!("parent already has {} children", parent.children.len()),
                    ));
                }
                if let Err(c) = parent
                    .reg
                    .session
                    .capabilities
                    .check_subset(&reg.session.capabilities)
                {
                    return Err((
                        Reason::CapabilityExceedsParent,
                        format!(
                            "child asks for {} {} beyond its parent",
                            c.kind.as_str(),
                            c.target
                        ),
                    ));
                }
                if parent.reg.session.mode != SessionMode::Managed
                    || reg.session.mode != SessionMode::Managed
                {
                    return Err((
                        Reason::SessionNotManaged,
                        "only managed sessions can delegate".into(),
                    ));
                }
                // Remotes too: a child can't push anywhere its parent couldn't.
                for (name, url) in &reg.remotes {
                    if parent.reg.remotes.get(name) != Some(url) {
                        return Err((
                            Reason::CapabilityExceedsParent,
                            format!("remote {name} not available to the parent"),
                        ));
                    }
                }
            }
            if let Err(e) = SandboxProfile::for_session(&reg.session) {
                return Err((Reason::PolicyDeny, e));
            }
            if let (true, Some(parent_id)) = (spawn_needs_approval, reg.session.parent_session_id) {
                let req = spawn_request(parent_id, &reg);
                match reg.spawn_approval {
                    None => {
                        let info = ApprovalInfo {
                            approval_id: Uuid::new_v4(),
                            digest: req.digest(),
                            summary: summary(&req),
                            risk: risk_of(req.action.kind),
                            expires_at: now_secs() + self.cfg.approval_ttl.as_secs(),
                        };
                        inner.approvals.insert(
                            info.approval_id,
                            Pending {
                                request: req.clone(),
                                info: info.clone(),
                                state: PendingState::Waiting,
                            },
                        );
                        spawn_pending = Some((req, info));
                    }
                    Some(approval_id) => {
                        // Single use: consumed here, only after every other
                        // check above passed.
                        let usable = inner.approvals.get(&approval_id).is_some_and(|p| {
                            matches!(&p.state, PendingState::Resolved(d) if d.decision == Verdict::Allow)
                                && p.request.session_id == parent_id
                                && p.request.action.kind == CapabilityKind::SessionSpawn
                                && p.info.digest == req.digest()
                                && now_secs()
                                    <= p.info.expires_at + self.cfg.approval_ttl.as_secs()
                        });
                        if !usable {
                            return Err((
                                Reason::ApprovalMismatch,
                                "spawn approval is unknown, not approved, used, expired or for a different child".into(),
                            ));
                        }
                        inner.approvals.remove(&approval_id);
                    }
                }
            }
            if spawn_pending.is_none() {
                if let Some(parent_id) = reg.session.parent_session_id {
                    if let Some(p) = inner.sessions.get_mut(&parent_id) {
                        p.children.insert(id);
                    }
                }
                inner.sessions.insert(
                    id,
                    SessionEntry {
                        reg: reg.clone(),
                        children: HashSet::new(),
                    },
                );
            }
        }
        if let Some((req, info)) = spawn_pending {
            if self.record("guard.approval.requested", json!({ "approval_id": info.approval_id, "session_id": req.session_id,
                "summary": info.summary, "risk": info.risk, "expires_at": info.expires_at, "digest": info.digest,
                "child_session_id": id })).is_err()
            {
                if let Ok(mut inner) = self.inner.lock() {
                    inner.approvals.remove(&info.approval_id);
                }
                return Err((Reason::GuardUnavailable, "audit unavailable".into()));
            }
            let mut d = SecurityDecision::new(
                &req,
                Verdict::ApprovalRequired,
                Reason::PolicyRequiresApproval,
                Enforcement::Enforced,
            );
            d.approval = Some(info);
            return Ok(Registered::NeedsApproval(Box::new(d)));
        }
        // No authority without an audit record of it.
        if self
            .record(
                "guard.session.registered",
                json!({ "session_id": id, "parent": reg.session.parent_session_id, "mode": reg.session.mode,
                        "harness": reg.session.harness, "capabilities": reg.session.capabilities,
                        "spawn_approval": reg.spawn_approval }),
            )
            .is_err()
        {
            if let Ok(mut inner) = self.inner.lock() {
                inner.sessions.remove(&id);
                if let Some(parent_id) = reg.session.parent_session_id {
                    if let Some(p) = inner.sessions.get_mut(&parent_id) {
                        p.children.remove(&id);
                    }
                }
            }
            return Err((Reason::GuardUnavailable, "audit unavailable".into()));
        }
        Ok(Registered::Registered)
    }

    pub fn end_session(&self, id: Uuid) -> bool {
        let removed =
            {
                let Ok(mut inner) = self.inner.lock() else {
                    return false;
                };
                // Do not orphan descendants with authority granted by a parent
                // that no longer exists. The runtime must end children first.
                if inner
                    .sessions
                    .get(&id)
                    .is_some_and(|s| !s.children.is_empty())
                {
                    return false;
                }
                if inner.approvals.values().any(|p| {
                    p.request.session_id == id && matches!(p.state, PendingState::Executing)
                }) {
                    return false;
                }
                let removed = inner.sessions.remove(&id);
                if let Some(entry) = &removed {
                    if let Some(p) = entry.reg.session.parent_session_id {
                        if let Some(parent) = inner.sessions.get_mut(&p) {
                            parent.children.remove(&id);
                        }
                    }
                    // Pending approvals of an ended session can never execute.
                    for p in inner.approvals.values_mut() {
                        if p.request.session_id == id && matches!(p.state, PendingState::Waiting) {
                            p.state = PendingState::Resolved(Box::new(SecurityDecision::new(
                                &p.request,
                                Verdict::Deny,
                                Reason::SessionUnknown,
                                Enforcement::Enforced,
                            )));
                        }
                    }
                }
                removed.is_some()
            };
        if removed {
            let _ = std::fs::remove_file(self.session_socket(id));
            let _ = std::fs::remove_file(
                self.cfg
                    .runtime_dir
                    .join("sessions")
                    .join(format!("{id}.egress.sock")),
            );
            let _ = self.record("guard.session.ended", json!({ "session_id": id }));
            self.approval_notify.notify_waiters();
        }
        removed
    }

    /// The sandbox argv for a registered session.
    ///
    /// # Errors
    /// Unknown session or invalid profile.
    pub fn launch_argv(&self, id: Uuid, cmd: &[String]) -> Result<Vec<String>, String> {
        let session = {
            let inner = self.inner.lock().map_err(|_| "state lock".to_string())?;
            inner
                .sessions
                .get(&id)
                .map(|s| s.reg.session.clone())
                .ok_or("unknown session")?
        };
        if session.mode != SessionMode::Managed {
            return Err("only managed sessions are launched by Guard".into());
        }
        let profile = SandboxProfile::for_session(&session)?;
        let host = HostPaths {
            guard_exec: self.cfg.guard_exec.clone(),
            guard_socket: Some(self.session_socket(id)),
            // Bind only the session gateway; the sandbox has no host networking.
            egress_socket: {
                let path = self
                    .cfg
                    .runtime_dir
                    .join("sessions")
                    .join(format!("{id}.egress.sock"));
                path.exists().then_some(path)
            },
        };
        let argv = profile.command_line(&host, cmd);
        self.record("guard.session.confined", json!({ "session_id": id, "mode": "managed",
            "layers": ["namespaces", "clearenv", "netns", "landlock", "seccomp"], "egress": profile.egress,
            "workspace_readonly": profile.workspace_readonly }))
            .map_err(|_| "audit unavailable: refusing to launch".to_string())?;
        Ok(argv)
    }

    /// Decide a request. Brokered actions that are allowed are executed here.
    pub async fn decide(&self, req: ActionRequest) -> SecurityDecision {
        let found = self
            .inner
            .lock()
            .ok()
            .and_then(|i| i.sessions.get(&req.session_id).map(|s| s.reg.clone()));
        let Some(reg) = found else {
            let d = SecurityDecision::new(
                &req,
                Verdict::Deny,
                Reason::SessionUnknown,
                Enforcement::Enforced,
            );
            self.log_decision(&req, &d);
            return d;
        };
        let outcome = self.policy.evaluate(&reg.session, &req);
        let mut d =
            SecurityDecision::new(&req, outcome.verdict, outcome.reason, Enforcement::Enforced);
        // A decision alone does not mediate arbitrary commands in the
        // sandbox. Only the broker can enforce its own executed operation.
        if req.action.kind != CapabilityKind::GitPush {
            d.enforcement = Enforcement::Advisory;
        }
        d.policy_id = outcome.policy_id;

        match outcome.verdict {
            Verdict::Allow => {
                if req.action.kind == CapabilityKind::GitPush {
                    d = self.execute_brokered(&req, &reg, d).await;
                }
            }
            Verdict::ApprovalRequired => {
                let info = ApprovalInfo {
                    approval_id: Uuid::new_v4(),
                    digest: req.digest(),
                    summary: summary(&req),
                    risk: risk_of(req.action.kind),
                    expires_at: now_secs() + self.cfg.approval_ttl.as_secs(),
                };
                if self.record("guard.approval.requested", json!({ "approval_id": info.approval_id, "session_id": req.session_id,
                    "summary": info.summary, "risk": info.risk, "expires_at": info.expires_at, "digest": info.digest })).is_err() {
                    d.decision = Verdict::Deny;
                    d.reason = Reason::GuardUnavailable;
                    return d;
                }
                d.approval = Some(info.clone());
                if let Ok(mut inner) = self.inner.lock() {
                    inner.approvals.insert(
                        info.approval_id,
                        Pending {
                            request: req.clone(),
                            info: info.clone(),
                            state: PendingState::Waiting,
                        },
                    );
                } else {
                    d.approval = None;
                    d.decision = Verdict::Deny;
                    d.reason = Reason::GuardUnavailable;
                }
            }
            Verdict::Deny => {}
        }
        if !self.log_decision(&req, &d) && d.result.is_none() {
            // Fail closed: an unaudited allow or pending approval becomes a
            // deny. A brokered action that already ran can't be undone; its
            // started record was written before the side effect.
            if let Some(info) = d.approval.take() {
                if let Ok(mut inner) = self.inner.lock() {
                    inner.approvals.remove(&info.approval_id);
                }
            }
            d.decision = Verdict::Deny;
            d.reason = Reason::GuardUnavailable;
        }
        d
    }

    /// Returns whether the decision was audited.
    fn log_decision(&self, req: &ActionRequest, d: &SecurityDecision) -> bool {
        let data = json!({ "request_id": req.request_id, "session_id": req.session_id, "kind": req.action.kind,
            "target": req.action.target, "decision": d.decision, "reason": d.reason, "policy_id": d.policy_id });
        if self.record("guard.decision", data).is_err() {
            eprintln!(
                "cerynth-guardd: AUDIT WRITE FAILED for request {}",
                req.request_id
            );
            return false;
        }
        true
    }

    async fn execute_brokered(
        &self,
        req: &ActionRequest,
        reg: &Registration,
        mut d: SecurityDecision,
    ) -> SecurityDecision {
        let fail = |mut d: SecurityDecision, msg: String| {
            d.decision = Verdict::Deny;
            d.reason = Reason::BrokerFailed;
            d.result = Some(json!({ "error": msg }));
            d
        };
        let spec = match git::parse(&req.action.target, &req.action.args) {
            Ok(s) => s,
            Err(e) => return fail(d, e),
        };
        let Some(url) = reg.remotes.get(&spec.remote) else {
            return fail(
                d,
                format!("remote {} is not registered for this session", spec.remote),
            );
        };
        // Do not perform an external side effect if its intent cannot first
        // be durably recorded. A later completion record can still fail.
        if self
            .record(
                "guard.broker.git_push.started",
                json!({
                    "request_id": req.request_id, "session_id": req.session_id,
                    "target": req.action.target, "digest": req.digest()
                }),
            )
            .is_err()
        {
            return fail(d, "audit unavailable".into());
        }
        // A git credential named like the remote, if the session may use it.
        let cred_name = format!("git-{}", spec.remote);
        let credential = reg
            .session
            .capabilities
            .grant(CapabilityKind::CredentialUse, &cred_name)
            // A git push approval is not an approval to use a separate
            // credential capability. Until combined approvals are supported,
            // only an explicit allow can release the credential.
            .filter(|m| *m == Mode::Allow)
            .and_then(|_| self.vault.get(&cred_name));
        match git::push(
            &spec,
            url,
            &reg.session.workspace,
            &self.cfg.mirror_dir,
            &req.session_id.to_string(),
            credential,
            &self.vault,
            git::UrlPolicy {
                allow_file: self.cfg.allow_file_remotes,
            },
        )
        .await
        {
            Ok(result) => {
                d.result = Some(result);
                d
            }
            Err(e) => fail(d, e),
        }
    }

    /// Resolve an approval from the desktop. Single-use, digest-bound, expiring.
    pub async fn approve(
        &self,
        resp: ApprovalResponse,
    ) -> Result<SecurityDecision, (Reason, String)> {
        let (req, info) = {
            let mut inner = self
                .inner
                .lock()
                .map_err(|_| (Reason::GuardUnavailable, "state lock".into()))?;
            let p = inner
                .approvals
                .get_mut(&resp.approval_id)
                .ok_or((Reason::ApprovalUnknown, "no such approval".into()))?;
            if !matches!(p.state, PendingState::Waiting) {
                return Err((
                    Reason::ApprovalUnknown,
                    "approval already claimed or resolved".into(),
                ));
            }
            if now_secs() > p.info.expires_at {
                let d = SecurityDecision::new(
                    &p.request,
                    Verdict::Deny,
                    Reason::ApprovalExpired,
                    Enforcement::Enforced,
                );
                p.state = PendingState::Resolved(Box::new(d));
                drop(inner);
                self.approval_notify.notify_waiters();
                return Err((Reason::ApprovalExpired, "approval expired".into()));
            }
            if resp.digest != p.info.digest || p.request.digest() != p.info.digest {
                drop(inner);
                let _ = self.record(
                    "guard.approval.mismatch",
                    json!({ "approval_id": resp.approval_id }),
                );
                return Err((
                    Reason::ApprovalMismatch,
                    "digest does not match the pending operation".into(),
                ));
            }
            if self.record("guard.approval.claimed", json!({"approval_id": resp.approval_id, "session_id": p.request.session_id, "digest": p.info.digest})).is_err() {
                return Err((Reason::GuardUnavailable, "cannot record approval claim".into()));
            }
            // Claim under the lock before awaiting execution. Concurrent
            // approvers must never execute the same external operation twice.
            p.state = PendingState::Executing;
            (p.request.clone(), p.info.clone())
        };

        let mut d = match resp.response {
            ApprovalAnswer::Deny => SecurityDecision::new(
                &req,
                Verdict::Deny,
                Reason::ApprovalDenied,
                Enforcement::Enforced,
            ),
            ApprovalAnswer::Approve => {
                let reg = self
                    .inner
                    .lock()
                    .ok()
                    .and_then(|i| i.sessions.get(&req.session_id).map(|s| s.reg.clone()));
                match reg {
                    None => SecurityDecision::new(
                        &req,
                        Verdict::Deny,
                        Reason::SessionUnknown,
                        Enforcement::Enforced,
                    ),
                    Some(reg) => {
                        let d = SecurityDecision::new(
                            &req,
                            Verdict::Allow,
                            Reason::PolicyAllow,
                            Enforcement::Enforced,
                        );
                        if req.action.kind == CapabilityKind::GitPush {
                            self.execute_brokered(&req, &reg, d).await
                        } else {
                            d
                        }
                    }
                }
            }
        };
        d.approval = Some(info.clone());
        // Git push is executed by the broker and a spawn is gated by
        // registration; anything else relies on the harness.
        if !matches!(
            req.action.kind,
            CapabilityKind::GitPush | CapabilityKind::SessionSpawn
        ) {
            d.enforcement = Enforcement::Advisory;
        }
        if let Ok(mut inner) = self.inner.lock() {
            if let Some(p) = inner.approvals.get_mut(&resp.approval_id) {
                p.state = PendingState::Resolved(Box::new(d.clone()));
            }
        }
        let _ = self.record("guard.approval.resolved", json!({ "approval_id": info.approval_id, "session_id": req.session_id,
            "response": resp.response, "responder": resp.responder, "executed": d.result.is_some(), "decision": d.decision, "reason": d.reason }));
        self.approval_notify.notify_waiters();
        Ok(d)
    }

    /// Wait until an approval of `session` is resolved (or expires).
    pub async fn await_approval(
        &self,
        approval_id: Uuid,
        session: Option<Uuid>,
    ) -> Result<SecurityDecision, (Reason, String)> {
        loop {
            let notified = self.approval_notify.notified();
            {
                let mut inner = self
                    .inner
                    .lock()
                    .map_err(|_| (Reason::GuardUnavailable, "state lock".into()))?;
                let p = inner
                    .approvals
                    .get_mut(&approval_id)
                    .ok_or((Reason::ApprovalUnknown, "no such approval".into()))?;
                if session.is_some_and(|s| s != p.request.session_id) {
                    return Err((Reason::ApprovalUnknown, "no such approval".into()));
                }
                match &p.state {
                    PendingState::Resolved(d) => return Ok((**d).clone()),
                    PendingState::Waiting if now_secs() > p.info.expires_at => {
                        let d = SecurityDecision::new(
                            &p.request,
                            Verdict::Deny,
                            Reason::ApprovalExpired,
                            Enforcement::Enforced,
                        );
                        p.state = PendingState::Resolved(Box::new(d.clone()));
                        return Ok(d);
                    }
                    PendingState::Waiting | PendingState::Executing => {}
                }
            }
            let _ = tokio::time::timeout(Duration::from_secs(1), notified).await;
        }
    }

    pub fn pending(&self) -> Vec<PendingView> {
        let Ok(inner) = self.inner.lock() else {
            return vec![];
        };
        let now = now_secs();
        inner
            .approvals
            .values()
            .filter(|p| matches!(p.state, PendingState::Waiting) && p.info.expires_at >= now)
            .map(|p| PendingView {
                session_id: p.request.session_id,
                approval: p.info.clone(),
                action: p.request.action.clone(),
            })
            .collect()
    }

    pub fn counts(&self) -> (usize, usize) {
        self.inner.lock().map_or((0, 0), |i| {
            (
                i.sessions.len(),
                i.approvals
                    .values()
                    .filter(|p| matches!(p.state, PendingState::Waiting))
                    .count(),
            )
        })
    }

    pub fn audit_path(&self) -> PathBuf {
        self.audit
            .lock()
            .map(|a| a.path().to_path_buf())
            .unwrap_or_default()
    }
}

#[cfg(test)]
mod security_regressions {
    use super::*;
    use cerynth_security::{Capability, CapabilitySet, GuardSession};
    use std::collections::BTreeMap;

    fn setup() -> (tempfile::TempDir, Arc<Guard>) {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::GuardConfig {
            runtime_dir: dir.path().join("run"),
            state_dir: dir.path().join("state"),
            ..Default::default()
        };
        let guard = cfg.build().unwrap();
        (dir, guard)
    }

    fn registration(
        dir: &std::path::Path,
        id: Uuid,
        parent: Option<Uuid>,
        caps: Vec<Capability>,
    ) -> Registration {
        Registration {
            session: GuardSession {
                session_id: id,
                parent_session_id: parent,
                mode: SessionMode::Managed,
                workspace: dir.to_path_buf(),
                capabilities: CapabilitySet(caps),
                harness: None,
            },
            remotes: BTreeMap::new(),
            spawn_approval: None,
        }
    }

    fn needs_approval(r: Result<Registered, (Reason, String)>) -> ApprovalInfo {
        match r {
            Ok(Registered::NeedsApproval(d)) => {
                assert_eq!(d.decision, Verdict::ApprovalRequired);
                d.approval.unwrap()
            }
            other => panic!("expected an approval request, got {other:?}"),
        }
    }

    fn answer(info: &ApprovalInfo, response: ApprovalAnswer) -> ApprovalResponse {
        ApprovalResponse {
            schema: cerynth_security::decision::SCHEMA.into(),
            approval_id: info.approval_id,
            digest: info.digest.clone(),
            response,
            responder: None,
        }
    }

    #[tokio::test]
    async fn delegation_requiring_approval_is_not_silently_allowed() {
        let (dir, guard) = setup();
        let parent = Uuid::new_v4();
        let cap = Capability {
            limit: Some(1),
            ..Capability::new(CapabilityKind::SessionSpawn, "child", Mode::Approval)
        };
        guard
            .register(registration(dir.path(), parent, None, vec![cap]))
            .unwrap();
        let child = Uuid::new_v4();
        let mut reg = registration(dir.path(), child, Some(parent), vec![]);
        // First attempt: nothing registered, an approval is pending.
        let info = needs_approval(guard.register(reg.clone()));
        assert!(!guard.has_session(child));
        assert_eq!(guard.pending().len(), 1);
        // Retrying with an unresolved approval is refused.
        reg.spawn_approval = Some(info.approval_id);
        assert!(guard.register(reg.clone()).is_err());
        guard
            .approve(answer(&info, ApprovalAnswer::Approve))
            .await
            .unwrap();
        // The approval can't be redeemed for a different child.
        let mut other = registration(dir.path(), Uuid::new_v4(), Some(parent), vec![]);
        other.spawn_approval = Some(info.approval_id);
        assert!(guard.register(other).is_err());
        // ...nor for wider capabilities than were approved.
        let mut wider = reg.clone();
        wider.session.harness = Some("different".into());
        assert!(guard.register(wider).is_err());
        // The approved child registers, exactly once.
        assert!(matches!(
            guard.register(reg.clone()),
            Ok(Registered::Registered)
        ));
        assert!(guard.has_session(child));
        assert!(guard.end_session(child));
        assert!(guard.register(reg).is_err());
    }

    #[tokio::test]
    async fn denied_spawn_approval_registers_nothing() {
        let (dir, guard) = setup();
        let parent = Uuid::new_v4();
        let cap = Capability {
            limit: Some(1),
            ..Capability::new(CapabilityKind::SessionSpawn, "child", Mode::Approval)
        };
        guard
            .register(registration(dir.path(), parent, None, vec![cap]))
            .unwrap();
        let mut reg = registration(dir.path(), Uuid::new_v4(), Some(parent), vec![]);
        let info = needs_approval(guard.register(reg.clone()));
        guard
            .approve(answer(&info, ApprovalAnswer::Deny))
            .await
            .unwrap();
        reg.spawn_approval = Some(info.approval_id);
        assert!(guard.register(reg).is_err());
    }

    #[test]
    fn spawn_approval_still_enforces_subset_rule() {
        let (dir, guard) = setup();
        let parent = Uuid::new_v4();
        let cap = Capability {
            limit: Some(1),
            ..Capability::new(CapabilityKind::SessionSpawn, "child", Mode::Approval)
        };
        guard
            .register(registration(dir.path(), parent, None, vec![cap]))
            .unwrap();
        // A child asking for more than its parent never even reaches approval.
        let wider = registration(
            dir.path(),
            Uuid::new_v4(),
            Some(parent),
            vec![Capability::new(
                CapabilityKind::GitPush,
                "origin:*",
                Mode::Allow,
            )],
        );
        assert!(guard.register(wider).is_err());
        assert_eq!(guard.pending().len(), 0);
    }

    #[tokio::test]
    async fn unaudited_decisions_fail_closed() {
        let (dir, guard) = setup();
        let id = Uuid::new_v4();
        guard
            .register(registration(
                dir.path(),
                id,
                None,
                vec![Capability::new(
                    CapabilityKind::ToolExec,
                    "pytest",
                    Mode::Allow,
                )],
            ))
            .unwrap();
        let req = ActionRequest::new(id, CapabilityKind::ToolExec, "pytest", json!({}));
        assert_eq!(guard.decide(req.clone()).await.decision, Verdict::Allow);
        // Break auditing: swap in a log whose directory is read-only, so the
        // checkpoint after each record can't be written.
        let broken = dir.path().join("broken");
        std::fs::create_dir(&broken).unwrap();
        *guard.audit.lock().unwrap() = AuditLog::open(broken.join("audit.jsonl")).unwrap();
        let mut perms = std::fs::metadata(&broken).unwrap().permissions();
        std::os::unix::fs::PermissionsExt::set_mode(&mut perms, 0o500);
        std::fs::set_permissions(&broken, perms.clone()).unwrap();
        let d = guard.decide(req).await;
        assert_eq!(d.decision, Verdict::Deny);
        assert_eq!(d.reason, Reason::GuardUnavailable);
        assert!(
            guard
                .register(registration(dir.path(), Uuid::new_v4(), None, vec![]))
                .is_err()
        );
        assert!(guard.launch_argv(id, &["true".into()]).is_err());
        std::os::unix::fs::PermissionsExt::set_mode(&mut perms, 0o700);
        std::fs::set_permissions(&broken, perms).unwrap();
    }

    #[test]
    fn parent_cannot_end_before_child() {
        let (dir, guard) = setup();
        let parent = Uuid::new_v4();
        let child = Uuid::new_v4();
        let cap = Capability {
            limit: Some(1),
            ..Capability::new(CapabilityKind::SessionSpawn, "child", Mode::Allow)
        };
        guard
            .register(registration(dir.path(), parent, None, vec![cap]))
            .unwrap();
        guard
            .register(registration(dir.path(), child, Some(parent), vec![]))
            .unwrap();
        assert!(!guard.end_session(parent));
        assert!(guard.end_session(child));
        assert!(guard.end_session(parent));
    }

    #[tokio::test]
    async fn claimed_approval_cannot_be_replayed() {
        let (_dir, guard) = setup();
        let req = ActionRequest::new(
            Uuid::new_v4(),
            CapabilityKind::GitPush,
            "origin:refs/heads/a",
            json!({}),
        );
        let info = ApprovalInfo {
            approval_id: Uuid::new_v4(),
            digest: req.digest(),
            summary: String::new(),
            risk: Risk::High,
            expires_at: now_secs() + 60,
        };
        guard.inner.lock().unwrap().approvals.insert(
            info.approval_id,
            Pending {
                request: req,
                info: info.clone(),
                state: PendingState::Executing,
            },
        );
        let response = ApprovalResponse {
            schema: cerynth_security::decision::SCHEMA.into(),
            approval_id: info.approval_id,
            digest: info.digest,
            response: ApprovalAnswer::Approve,
            responder: None,
        };
        assert!(guard.approve(response).await.is_err());
    }

    #[test]
    fn malformed_unicode_commit_does_not_panic() {
        let req = ActionRequest::new(
            Uuid::new_v4(),
            CapabilityKind::GitPush,
            "origin:x",
            json!({"commit": "ééééééééééééé"}),
        );
        assert!(summary(&req).contains('é'));
    }

    #[test]
    fn restart_invalidates_pending_and_marks_claimed_indeterminate() {
        let (dir, guard) = setup();
        let pending = Uuid::new_v4();
        let claimed = Uuid::new_v4();
        guard
            .record("guard.approval.requested", json!({"approval_id": pending}))
            .unwrap();
        guard
            .record("guard.approval.requested", json!({"approval_id": claimed}))
            .unwrap();
        guard
            .record("guard.approval.claimed", json!({"approval_id": claimed}))
            .unwrap();
        drop(guard);
        let cfg = crate::config::GuardConfig {
            runtime_dir: dir.path().join("run"),
            state_dir: dir.path().join("state"),
            ..Default::default()
        };
        let restarted = cfg.build().unwrap();
        let text = std::fs::read_to_string(restarted.audit_path()).unwrap();
        assert!(
            text.lines()
                .any(|line| line.contains(&pending.to_string()) && line.contains("cancelled"))
        );
        assert!(text.lines().any(|line| line.contains(&claimed.to_string())
            && line.contains("indeterminate_do_not_retry_automatically")));
        assert_eq!(restarted.pending().len(), 0);
    }
}
