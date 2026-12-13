//! Guard's state and decision logic: sessions, approvals, grants, pause,
//! credential leases, audit, events.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::os::unix::fs::DirBuilderExt;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use cerynth_security::audit::AuditLog;
use cerynth_security::capability::{pattern_covers, pattern_matches};
use cerynth_security::decision::now_secs;
use cerynth_security::gvisor::Isolation;
use cerynth_security::policy::PolicyEngine;
use cerynth_security::{
    ActionRequest, ApprovalAnswer, ApprovalInfo, ApprovalResponse, ApprovalScope, CapabilityKind,
    Enforcement, HostPaths, Mode, Reason, Risk, SandboxProfile, SecurityDecision, SessionMode,
    Verdict,
};
use serde::{Deserialize, Serialize};
use serde_json::json;
use tokio::sync::{Notify, broadcast};
use uuid::Uuid;

use crate::git;
use crate::protocol::{
    CredentialStatus, Explanation, Grant, Lease, PauseInfo, PendingView, Registration, SessionView,
};
use crate::vault::{Credential, Unavailable, Vault};

pub struct Config {
    pub endpoints: std::collections::BTreeMap<String, crate::egress::Endpoint>,
    pub runtime_dir: PathBuf,
    pub mirror_dir: PathBuf,
    pub guard_exec: PathBuf,
    /// In-sandbox Guard hook client, bound at `/run/agent/cerynth-guard-hook`.
    pub guard_hook: Option<PathBuf>,
    pub approval_ttl: Duration,
    pub allow_file_remotes: bool,
    pub policy_source: String,
    /// Where registered sessions are persisted. `None`: memory only.
    pub state_file: Option<PathBuf>,
    /// Upper bound for `task`/`session` grants.
    pub grant_max_ttl: Duration,
    /// How long one credential lease lasts before it is re-checked.
    pub credential_lease: Duration,
    /// `host:port` patterns the egress proxy may reach even though they
    /// resolve to loopback/private addresses (local mirrors, tests).
    pub egress_private_allow: Vec<String>,
    /// gVisor's `runsc`, for sessions registered with `isolation: gvisor`.
    pub runsc: Option<PathBuf>,
}

struct SessionEntry {
    reg: Registration,
    children: HashSet<Uuid>,
    paused: Option<PauseInfo>,
    revoked_credentials: BTreeSet<String>,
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
    grants: HashMap<Uuid, Grant>,
    leases: HashMap<(Uuid, String), Lease>,
    revoked_credentials: BTreeSet<String>,
}

/// What survives a guardd restart. Pending approvals and grants do not: a
/// restart withdraws every temporary authority, never replays it.
#[derive(Default, Serialize, Deserialize)]
struct Persisted {
    version: u32,
    sessions: Vec<PersistedSession>,
    #[serde(default)]
    revoked_credentials: BTreeSet<String>,
}

#[derive(Serialize, Deserialize)]
struct PersistedSession {
    registration: Registration,
    #[serde(default)]
    paused: Option<PauseInfo>,
    #[serde(default)]
    revoked_credentials: BTreeSet<String>,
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

/// Whether Guard can make a decision of this kind stick on its own:
/// - git push and session spawn are executed / gated by Guard itself;
/// - network, inference and credentials only exist through Guard's gateway
///   (the sandbox has no network and never sees a secret);
/// - filesystem and GPU access are fixed by the sandbox's mounts.
///
/// `tool.exec` happens inside the sandbox: Guard relies on the harness
/// (or the Guard hook it calls) to honour the decision.
#[must_use]
pub fn enforcement_of(kind: CapabilityKind) -> Enforcement {
    match kind {
        CapabilityKind::ToolExec | CapabilityKind::Unknown => Enforcement::Advisory,
        _ => Enforcement::Enforced,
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
        CapabilityKind::ToolExec => {
            let detail = req
                .action
                .args
                .get("command")
                .and_then(|c| c.as_str())
                .map(|c| format!(": {}", c.chars().take(160).collect::<String>()))
                .unwrap_or_default();
            format!("Run tool {}{detail}", req.action.target)
        }
        k => format!("{} {}", k.as_str(), req.action.target),
    }
}

/// systemd unit names Guard will pass to `systemctl`: no options, no paths.
fn valid_unit(unit: &str) -> bool {
    !unit.is_empty()
        && unit.len() <= 255
        && !unit.starts_with('-')
        && (unit.ends_with(".scope") || unit.ends_with(".service") || unit.ends_with(".slice"))
        && unit
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b":_.@-\\".contains(&c))
}

/// Freeze or thaw a unit in guardd's own service manager. Returns the
/// outcome label shown to the user.
async fn systemctl_freezer(unit: &str, freeze: bool) -> String {
    let mut cmd = tokio::process::Command::new("systemctl");
    if !nix::unistd::geteuid().is_root() {
        cmd.arg("--user");
    }
    cmd.arg(if freeze { "freeze" } else { "thaw" })
        .arg("--")
        .arg(unit)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .kill_on_drop(true);
    match tokio::time::timeout(Duration::from_secs(10), cmd.status()).await {
        Ok(Ok(s)) if s.success() => if freeze { "frozen" } else { "thawed" }.into(),
        Ok(Ok(_)) => "systemctl_failed".into(),
        Ok(Err(_)) => "systemctl_unavailable".into(),
        Err(_) => "systemctl_timed_out".into(),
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
    // The unit is runtime plumbing, not authority; it may be assigned
    // between the first attempt and the approved retry.
    unbound.systemd_unit = None;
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

fn deny_with(req: &ActionRequest, reason: Reason) -> SecurityDecision {
    SecurityDecision::new(req, Verdict::Deny, reason, Enforcement::Enforced)
}

impl Inner {
    fn is_paused(&self, id: Uuid) -> bool {
        self.sessions.get(&id).is_some_and(|s| s.paused.is_some())
    }

    fn descendants(&self, id: Uuid) -> Vec<Uuid> {
        let mut out = vec![id];
        let mut i = 0;
        while i < out.len() {
            if let Some(s) = self.sessions.get(&out[i]) {
                let mut kids: Vec<Uuid> = s.children.iter().copied().collect();
                kids.sort();
                out.extend(kids);
            }
            i += 1;
        }
        out
    }

    /// A live grant that turns this approval-required request into allow.
    fn matching_grant(&self, req: &ActionRequest, now: u64) -> Option<Uuid> {
        self.grants
            .values()
            .filter(|g| {
                g.session_id == req.session_id
                    && g.kind == req.action.kind
                    && g.expires_at > now
                    && pattern_matches(&g.target, &req.action.target)
                    && match g.scope {
                        ApprovalScope::Task => {
                            g.task_id.is_some() && g.task_id == req.context.task_id
                        }
                        ApprovalScope::Session => true,
                        ApprovalScope::Once => false,
                    }
            })
            .min_by_key(|g| g.grant_id)
            .map(|g| g.grant_id)
    }

    fn snapshot(&self) -> Persisted {
        let mut sessions: Vec<PersistedSession> = self
            .sessions
            .values()
            .map(|s| PersistedSession {
                registration: s.reg.clone(),
                paused: s.paused.clone(),
                revoked_credentials: s.revoked_credentials.clone(),
            })
            .collect();
        // Parents before children, so a restore can re-link them in order.
        sessions.sort_by_key(|s| {
            let mut depth = 0;
            let mut cur = s.registration.session.parent_session_id;
            while let Some(p) = cur {
                depth += 1;
                cur = self
                    .sessions
                    .get(&p)
                    .and_then(|e| e.reg.session.parent_session_id);
                if depth > 64 {
                    break;
                }
            }
            (depth, s.registration.session.session_id)
        });
        Persisted {
            version: 1,
            sessions,
            revoked_credentials: self.revoked_credentials.clone(),
        }
    }
}

impl Guard {
    /// # Errors
    /// The audit log can't be opened or doesn't verify, or the session
    /// state file is unreadable.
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
        // Recover the audit history by explicitly invalidating unresolved
        // approvals, never by silently replaying an operation with a possible
        // external effect.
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

        // Restore sessions. A session whose workspace or profile no longer
        // validates is dropped (with an audit record), never loosened.
        let mut inner = Inner::default();
        if let Some(path) = &cfg.state_file {
            match std::fs::read(path) {
                Ok(bytes) => {
                    let saved: Persisted = serde_json::from_slice(&bytes)
                        .map_err(|e| anyhow::anyhow!("session state {}: {e}", path.display()))?;
                    inner.revoked_credentials = saved.revoked_credentials;
                    for s in saved.sessions {
                        let id = s.registration.session.session_id;
                        let parent = s.registration.session.parent_session_id;
                        let parent_ok = parent.is_none_or(|p| inner.sessions.contains_key(&p));
                        let profile_ok =
                            SandboxProfile::for_session(&s.registration.session).is_ok();
                        if !parent_ok || !profile_ok {
                            audit.append(
                                "guard.session.dropped_on_restore",
                                json!({ "session_id": id, "parent_known": parent_ok, "profile_valid": profile_ok }),
                            )?;
                            continue;
                        }
                        if let Some(p) = parent {
                            if let Some(pe) = inner.sessions.get_mut(&p) {
                                pe.children.insert(id);
                            }
                        }
                        audit.append(
                            "guard.session.restored",
                            json!({ "session_id": id, "parent": parent, "paused": s.paused.is_some() }),
                        )?;
                        inner.sessions.insert(
                            id,
                            SessionEntry {
                                reg: s.registration,
                                children: HashSet::new(),
                                paused: s.paused,
                                revoked_credentials: s.revoked_credentials,
                            },
                        );
                    }
                }
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                Err(e) => anyhow::bail!("session state {}: {e}", path.display()),
            }
        }
        let (events, _) = broadcast::channel(1024);
        let guard = Arc::new(Self {
            cfg,
            policy,
            vault,
            audit: Mutex::new(audit),
            inner: Mutex::new(inner),
            approval_notify: Notify::new(),
            events,
        });
        // Write back what was actually restored (drops invalid entries).
        if let Ok(inner) = guard.inner.lock() {
            guard.persist(&inner)?;
        }
        Ok(guard)
    }

    /// Atomically write the session state. Called with the state lock held.
    fn persist(&self, inner: &Inner) -> anyhow::Result<()> {
        let Some(path) = &self.cfg.state_file else {
            return Ok(());
        };
        use std::io::Write as _;
        use std::os::unix::fs::OpenOptionsExt as _;
        let tmp = path.with_extension("json.tmp");
        let mut f = std::fs::OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(true)
            .mode(0o600)
            .open(&tmp)?;
        f.write_all(&serde_json::to_vec_pretty(&inner.snapshot())?)?;
        f.sync_all()?;
        drop(f);
        std::fs::rename(&tmp, path)?;
        Ok(())
    }

    /// Sessions restored from the state file at startup, whose sockets the
    /// transport must re-create.
    pub fn session_ids(&self) -> Vec<Uuid> {
        self.inner
            .lock()
            .map(|i| i.sessions.keys().copied().collect())
            .unwrap_or_default()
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

    /// Where this session's gVisor OCI bundles live (removed at session end).
    fn gvisor_bundles(&self, id: Uuid) -> PathBuf {
        self.cfg
            .runtime_dir
            .join("sessions")
            .join(format!("{id}.gvisor"))
    }

    pub fn session_socket(&self, id: Uuid) -> PathBuf {
        self.cfg
            .runtime_dir
            .join("sessions")
            .join(format!("{id}.sock"))
    }
    /// Registered and not paused.
    pub fn is_active(&self, id: Uuid) -> bool {
        self.inner
            .lock()
            .is_ok_and(|i| i.sessions.get(&id).is_some_and(|s| s.paused.is_none()))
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
        if reg.systemd_unit.as_deref().is_some_and(|u| !valid_unit(u)) {
            return Err((Reason::PolicyDeny, "invalid systemd unit name".into()));
        }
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
                if parent.paused.is_some() {
                    return Err((
                        Reason::SessionPaused,
                        "a paused session can't spawn children".into(),
                    ));
                }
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
                if parent.reg.isolation.unwrap_or_default() == Isolation::Gvisor
                    && reg.isolation.unwrap_or_default() != Isolation::Gvisor
                {
                    return Err((
                        Reason::CapabilityExceedsParent,
                        "a child of a gVisor session must use gVisor too".into(),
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
                        paused: None,
                        revoked_credentials: BTreeSet::new(),
                    },
                );
                if self.persist(&inner).is_err() {
                    inner.sessions.remove(&id);
                    if let Some(parent_id) = reg.session.parent_session_id {
                        if let Some(p) = inner.sessions.get_mut(&parent_id) {
                            p.children.remove(&id);
                        }
                    }
                    return Err((
                        Reason::GuardUnavailable,
                        "session state can't be saved".into(),
                    ));
                }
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
                        "spawn_approval": reg.spawn_approval, "systemd_unit": reg.systemd_unit }),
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
                let _ = self.persist(&inner);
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
                let Some(entry) = inner.sessions.remove(&id) else {
                    return false;
                };
                // An ended session must not come back after a restart: if the
                // state can't be saved, keep it registered and report failure.
                if self.persist(&inner).is_err() {
                    inner.sessions.insert(id, entry);
                    return false;
                }
                if let Some(p) = entry.reg.session.parent_session_id {
                    if let Some(parent) = inner.sessions.get_mut(&p) {
                        parent.children.remove(&id);
                    }
                }
                // Pending approvals of an ended session can never execute.
                for p in inner.approvals.values_mut() {
                    if p.request.session_id == id && matches!(p.state, PendingState::Waiting) {
                        p.state = PendingState::Resolved(Box::new(deny_with(
                            &p.request,
                            Reason::SessionUnknown,
                        )));
                    }
                }
                inner.grants.retain(|_, g| g.session_id != id);
                inner.leases.retain(|(s, _), _| *s != id);
                true
            };
        if removed {
            let _ = std::fs::remove_dir_all(self.gvisor_bundles(id));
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
    /// Unknown or paused session, or invalid profile.
    pub fn launch_argv(&self, id: Uuid, cmd: &[String]) -> Result<Vec<String>, String> {
        let (session, isolation) = {
            let inner = self.inner.lock().map_err(|_| "state lock".to_string())?;
            let entry = inner.sessions.get(&id).ok_or("unknown session")?;
            if entry.paused.is_some() {
                return Err("session is paused".into());
            }
            (
                entry.reg.session.clone(),
                entry.reg.isolation.unwrap_or_default(),
            )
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
            guard_hook: self.cfg.guard_hook.clone().filter(|p| p.is_file()),
        };
        let (argv, layers) = match isolation {
            Isolation::Bwrap => (
                profile.command_line(&host, cmd),
                json!(["namespaces", "clearenv", "netns", "landlock", "seccomp"]),
            ),
            Isolation::Gvisor => {
                // Fail closed: a session that asked for gVisor never falls
                // back to the weaker boundary.
                let runsc = self
                    .cfg
                    .runsc
                    .clone()
                    .ok_or("isolation gvisor requested but runsc is not available")?;
                let n = Uuid::new_v4().simple().to_string();
                let bundle = self.gvisor_bundles(id).join(&n);
                std::fs::create_dir_all(&bundle).map_err(|e| format!("gVisor bundle: {e}"))?;
                cerynth_security::gvisor::write_bundle(&profile, &host, cmd, &bundle)
                    .map_err(|e| format!("gVisor bundle: {e:#}"))?;
                let state = self.cfg.runtime_dir.join("gvisor-state");
                std::fs::create_dir_all(&state).map_err(|e| format!("gVisor state: {e}"))?;
                (
                    cerynth_security::gvisor::command_line(
                        &runsc,
                        &state,
                        &bundle,
                        &format!("cerynth-{}-{}", id.simple(), &n[..8]),
                    ),
                    json!(["gvisor", "namespaces", "clearenv", "netns", "seccomp"]),
                )
            }
        };
        self.record(
            "guard.session.confined",
            json!({ "session_id": id, "mode": "managed",
            "layers": layers, "egress": profile.egress,
            "workspace_readonly": profile.workspace_readonly, "gpu_devices": profile.gpu_devices,
            "gpu_sysfs": profile.gpu_sysfs }),
        )
        .map_err(|_| "audit unavailable: refusing to launch".to_string())?;
        Ok(argv)
    }

    /// Decide a request. Brokered actions that are allowed are executed here.
    pub async fn decide(&self, req: ActionRequest) -> SecurityDecision {
        let found = self.inner.lock().ok().and_then(|i| {
            i.sessions
                .get(&req.session_id)
                .map(|s| (s.reg.clone(), s.paused.is_some()))
        });
        let Some((reg, paused)) = found else {
            let d = deny_with(&req, Reason::SessionUnknown);
            self.log_decision(&req, &d);
            return d;
        };
        if paused {
            let d = deny_with(&req, Reason::SessionPaused);
            self.log_decision(&req, &d);
            return d;
        }
        let outcome = self.policy.evaluate(&reg.session, &req);
        let mut d = SecurityDecision::new(
            &req,
            outcome.verdict,
            outcome.reason,
            enforcement_of(req.action.kind),
        );
        d.policy_id = outcome.policy_id;

        // A task/session grant the user created earlier turns an
        // approval-required outcome into allow. Deny outcomes never change.
        if d.decision == Verdict::ApprovalRequired
            && req.action.kind != CapabilityKind::SessionSpawn
        {
            let grant = self.inner.lock().ok().and_then(|mut i| {
                let g = i.matching_grant(&req, now_secs())?;
                if let Some(entry) = i.grants.get_mut(&g) {
                    entry.uses += 1;
                }
                Some(g)
            });
            if let Some(g) = grant {
                if self
                    .record(
                        "guard.grant.used",
                        json!({ "grant_id": g, "request_id": req.request_id, "session_id": req.session_id,
                                "kind": req.action.kind, "target": req.action.target }),
                    )
                    .is_ok()
                {
                    d.decision = Verdict::Allow;
                    d.reason = Reason::ApprovedByGrant;
                    d.policy_id = Some(format!("grant:{g}"));
                }
            }
        }

        match d.decision {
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
                    "summary": info.summary, "risk": info.risk, "expires_at": info.expires_at, "digest": info.digest,
                    "task_id": req.context.task_id })).is_err() {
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
            "target": req.action.target, "decision": d.decision, "reason": d.reason, "policy_id": d.policy_id,
            "enforcement": d.enforcement, "task_id": req.context.task_id });
        if self.record("guard.decision", data).is_err() {
            eprintln!(
                "cerynth-guardd: AUDIT WRITE FAILED for request {}",
                req.request_id
            );
            return false;
        }
        true
    }

    /// Hand a credential to one of Guard's own brokers (git, egress) for
    /// `target_url`. Checks pause, revocation, expiry and audience, issues
    /// or reuses a lease, and audits every use. Policy (`credential.use`)
    /// is the caller's job.
    ///
    /// # Errors
    /// The reason it is unavailable. Messages never contain secrets.
    pub async fn use_credential(
        &self,
        session: Uuid,
        name: &str,
        target_url: &str,
    ) -> Result<Credential, (Reason, String)> {
        let audience = reqwest::Url::parse(target_url).map_or_else(
            |_| target_url.to_string(),
            |u| u.origin().ascii_serialization(),
        );
        let refuse = |reason: Reason, why: String| {
            let _ = self.record(
                "guard.credential.denied",
                json!({ "session_id": session, "credential": name, "target": audience, "why": why }),
            );
            Err((reason, why))
        };
        {
            let inner = self
                .inner
                .lock()
                .map_err(|_| (Reason::GuardUnavailable, "state lock".to_string()))?;
            let Some(entry) = inner.sessions.get(&session) else {
                return refuse(Reason::SessionUnknown, "unknown session".into());
            };
            if entry.paused.is_some() {
                return refuse(Reason::SessionPaused, "session is paused".into());
            }
            if inner.revoked_credentials.contains(name) || entry.revoked_credentials.contains(name)
            {
                return refuse(Reason::CredentialUnavailable, "credential revoked".into());
            }
        }
        let (credential, cred_expiry) = match self.vault.resolve(name, target_url).await {
            Ok(c) => c,
            Err(Unavailable::Unknown) => {
                return refuse(Reason::CredentialUnavailable, "no such credential".into());
            }
            Err(e) => return refuse(Reason::CredentialUnavailable, e.to_string()),
        };
        let now = now_secs();
        let (lease, fresh) = {
            let mut inner = self
                .inner
                .lock()
                .map_err(|_| (Reason::GuardUnavailable, "state lock".to_string()))?;
            // Re-check: a revoke may have raced the helper.
            let revoked = inner.revoked_credentials.contains(name)
                || inner
                    .sessions
                    .get(&session)
                    .is_none_or(|e| e.revoked_credentials.contains(name) || e.paused.is_some());
            if revoked {
                drop(inner);
                return refuse(Reason::CredentialUnavailable, "credential revoked".into());
            }
            let key = (session, name.to_string());
            let fresh = inner.leases.get(&key).is_none_or(|l| l.expires_at <= now);
            if fresh {
                let mut expires = now + self.cfg.credential_lease.as_secs();
                if let Some(e) = cred_expiry {
                    expires = expires.min(e);
                }
                inner.leases.insert(
                    key.clone(),
                    Lease {
                        lease_id: Uuid::new_v4(),
                        session_id: session,
                        credential: name.to_string(),
                        issued_at: now,
                        expires_at: expires,
                        uses: 0,
                        last_used: now,
                    },
                );
            }
            let lease = inner
                .leases
                .get_mut(&key)
                .ok_or((Reason::GuardUnavailable, "lease lost".to_string()))?;
            lease.uses += 1;
            lease.last_used = now;
            (lease.clone(), fresh)
        };
        if fresh
            && self
                .record(
                    "guard.credential.leased",
                    json!({ "session_id": session, "credential": name, "lease_id": lease.lease_id,
                            "expires_at": lease.expires_at }),
                )
                .is_err()
        {
            return Err((Reason::GuardUnavailable, "audit unavailable".into()));
        }
        if self
            .record(
                "guard.credential.used",
                json!({ "session_id": session, "credential": name, "lease_id": lease.lease_id,
                        "target": audience }),
            )
            .is_err()
        {
            return Err((Reason::GuardUnavailable, "audit unavailable".into()));
        }
        Ok(credential)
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
        // A git credential named like the remote, if the session may use it.
        // A git push approval is not an approval to use a separate
        // credential capability; only an explicit allow releases it.
        let cred_name = format!("git-{}", spec.remote);
        let credential = if reg
            .session
            .capabilities
            .grant(CapabilityKind::CredentialUse, &cred_name)
            == Some(Mode::Allow)
            && self.vault.contains(&cred_name)
        {
            match self.use_credential(req.session_id, &cred_name, url).await {
                Ok(c) => Some(c),
                Err((reason, msg)) => {
                    let mut d = fail(d, format!("credential {cred_name}: {msg}"));
                    d.reason = reason;
                    return d;
                }
            }
        } else {
            None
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
        match git::push(
            &spec,
            url,
            &reg.session.workspace,
            &self.cfg.mirror_dir,
            &req.session_id.to_string(),
            credential.as_ref(),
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

    /// Validate the standing grant a scoped approval asks for.
    fn grant_for(
        &self,
        req: &ActionRequest,
        reg: &Registration,
        resp: &ApprovalResponse,
    ) -> Result<Option<Grant>, (Reason, String)> {
        if resp.scope == ApprovalScope::Once || resp.response == ApprovalAnswer::Deny {
            if resp.grant_target.is_some() || resp.grant_ttl_secs.is_some() {
                return Err((
                    Reason::ApprovalMismatch,
                    "grant_target and grant_ttl_secs need a task or session scope".into(),
                ));
            }
            return Ok(None);
        }
        if req.action.kind == CapabilityKind::SessionSpawn {
            return Err((
                Reason::ApprovalMismatch,
                "spawn approvals are single-use; approve each child".into(),
            ));
        }
        let task_id = match resp.scope {
            ApprovalScope::Task => Some(req.context.task_id.clone().ok_or((
                Reason::ApprovalMismatch,
                "this request carries no task id; use once or session scope".to_string(),
            ))?),
            _ => None,
        };
        let target = resp
            .grant_target
            .clone()
            .unwrap_or_else(|| req.action.target.clone());
        // Modified scope may only narrow: it must cover the approved target
        // and lie inside a capability the session already holds.
        let inside_capability = reg
            .session
            .capabilities
            .of_kind(req.action.kind)
            .any(|c| pattern_covers(&c.target, &target));
        if !pattern_matches(&target, &req.action.target) || !inside_capability {
            return Err((
                Reason::CapabilityExceedsParent,
                format!(
                    "grant target {target} must match {} and stay within the session's capabilities",
                    req.action.target
                ),
            ));
        }
        let max = self.cfg.grant_max_ttl.as_secs();
        let ttl = resp.grant_ttl_secs.unwrap_or(max).clamp(1, max);
        let now = now_secs();
        Ok(Some(Grant {
            grant_id: Uuid::new_v4(),
            session_id: req.session_id,
            kind: req.action.kind,
            target,
            scope: resp.scope,
            task_id,
            created_at: now,
            expires_at: now + ttl,
            from_approval: resp.approval_id,
            responder: resp.responder.clone(),
            uses: 0,
        }))
    }

    /// Resolve an approval from the desktop. Single-use, digest-bound,
    /// expiring. A `task`/`session` scope also creates a standing grant.
    pub async fn approve(
        &self,
        resp: ApprovalResponse,
    ) -> Result<SecurityDecision, (Reason, String)> {
        let (req, info, grant) = {
            let mut inner = self
                .inner
                .lock()
                .map_err(|_| (Reason::GuardUnavailable, "state lock".into()))?;
            let paused = {
                let p = inner
                    .approvals
                    .get(&resp.approval_id)
                    .ok_or((Reason::ApprovalUnknown, "no such approval".into()))?;
                inner.is_paused(p.request.session_id)
            };
            let reg = inner.approvals.get(&resp.approval_id).and_then(|p| {
                inner
                    .sessions
                    .get(&p.request.session_id)
                    .map(|s| s.reg.clone())
            });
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
                let d = deny_with(&p.request, Reason::ApprovalExpired);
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
            if paused && resp.response == ApprovalAnswer::Approve {
                return Err((
                    Reason::SessionPaused,
                    "resume the session before approving its requests".into(),
                ));
            }
            // Validate the grant before claiming, so a bad scope leaves the
            // approval pending and the user can answer again.
            let grant = match &reg {
                Some(reg) => self.grant_for(&p.request, reg, &resp)?,
                None => None,
            };
            if self.record("guard.approval.claimed", json!({"approval_id": resp.approval_id, "session_id": p.request.session_id, "digest": p.info.digest})).is_err() {
                return Err((Reason::GuardUnavailable, "cannot record approval claim".into()));
            }
            // Claim under the lock before awaiting execution. Concurrent
            // approvers must never execute the same external operation twice.
            p.state = PendingState::Executing;
            (p.request.clone(), p.info.clone(), grant)
        };

        if let Some(g) = &grant {
            let recorded = self.record(
                "guard.grant.created",
                json!({ "grant_id": g.grant_id, "session_id": g.session_id, "kind": g.kind, "target": g.target,
                        "scope": g.scope, "task_id": g.task_id, "expires_at": g.expires_at,
                        "approval_id": g.from_approval, "responder": g.responder }),
            );
            if recorded.is_ok() {
                if let Ok(mut inner) = self.inner.lock() {
                    inner.grants.insert(g.grant_id, g.clone());
                }
            }
        }

        let mut d = match resp.response {
            ApprovalAnswer::Deny => deny_with(&req, Reason::ApprovalDenied),
            ApprovalAnswer::Approve => {
                let reg = self
                    .inner
                    .lock()
                    .ok()
                    .and_then(|i| i.sessions.get(&req.session_id).map(|s| s.reg.clone()));
                match reg {
                    None => deny_with(&req, Reason::SessionUnknown),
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
        if d.decision == Verdict::Allow {
            d.enforcement = enforcement_of(req.action.kind);
        }
        if let Some(g) = &grant {
            d.policy_id = Some(format!("grant:{}", g.grant_id));
        }
        if let Ok(mut inner) = self.inner.lock() {
            if let Some(p) = inner.approvals.get_mut(&resp.approval_id) {
                p.state = PendingState::Resolved(Box::new(d.clone()));
            }
        }
        let _ = self.record("guard.approval.resolved", json!({ "approval_id": info.approval_id, "session_id": req.session_id,
            "response": resp.response, "scope": resp.scope, "responder": resp.responder, "executed": d.result.is_some(),
            "decision": d.decision, "reason": d.reason, "grant_id": grant.as_ref().map(|g| g.grant_id) }));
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
                        let d = deny_with(&p.request, Reason::ApprovalExpired);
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
                task_id: p.request.context.task_id.clone(),
                grantable: inner
                    .sessions
                    .get(&p.request.session_id)
                    .map(|s| {
                        s.reg
                            .session
                            .capabilities
                            .of_kind(p.request.action.kind)
                            .filter(|c| pattern_matches(&c.target, &p.request.action.target))
                            .map(|c| c.target.clone())
                            .collect()
                    })
                    .unwrap_or_default(),
            })
            .collect()
    }

    /// Pause a session and all its descendants: every Guard-mediated action
    /// is denied, pending approvals can't be approved, launches and
    /// credential use stop, and their processes are frozen when the runtime
    /// gave Guard their systemd unit.
    ///
    /// # Errors
    /// Unknown session or state that can't be saved.
    pub async fn pause(
        &self,
        id: Uuid,
        reason: Option<String>,
    ) -> Result<(Vec<Uuid>, BTreeMap<Uuid, String>), (Reason, String)> {
        let reason = reason.map(|r| r.chars().take(500).collect::<String>());
        let (affected, units) = {
            let mut inner = self
                .inner
                .lock()
                .map_err(|_| (Reason::GuardUnavailable, "state lock".into()))?;
            if !inner.sessions.contains_key(&id) {
                return Err((Reason::SessionUnknown, "no such session".into()));
            }
            let affected = inner.descendants(id);
            let now = now_secs();
            let mut units = Vec::new();
            for s in &affected {
                if let Some(e) = inner.sessions.get_mut(s) {
                    if e.paused.is_none() {
                        e.paused = Some(PauseInfo {
                            since: now,
                            reason: reason.clone(),
                            inherited: *s != id,
                        });
                    }
                    units.push((*s, e.reg.systemd_unit.clone()));
                }
            }
            // Credentials stop with the session: drop its leases.
            inner.leases.retain(|(s, _), _| !affected.contains(s));
            if self.persist(&inner).is_err() {
                // Still paused in memory (the safe direction); report it.
                eprintln!("cerynth-guardd: could not save paused state");
            }
            (affected, units)
        };
        let mut processes = BTreeMap::new();
        for (s, unit) in units {
            let outcome = match unit {
                Some(u) => systemctl_freezer(&u, true).await,
                None => "not_supplied".into(),
            };
            processes.insert(s, outcome);
        }
        let _ = self.record(
            "guard.session.paused",
            json!({ "session_id": id, "affected": affected, "reason": reason, "processes": processes }),
        );
        self.approval_notify.notify_waiters();
        Ok((affected, processes))
    }

    /// Resume a paused session and the descendants paused with it. A child
    /// can't be resumed while its parent is paused.
    ///
    /// # Errors
    /// Unknown or not paused session, or a paused ancestor.
    pub async fn resume(
        &self,
        id: Uuid,
    ) -> Result<(Vec<Uuid>, BTreeMap<Uuid, String>), (Reason, String)> {
        let (affected, units) = {
            let mut inner = self
                .inner
                .lock()
                .map_err(|_| (Reason::GuardUnavailable, "state lock".into()))?;
            let entry = inner
                .sessions
                .get(&id)
                .ok_or((Reason::SessionUnknown, "no such session".into()))?;
            if entry.paused.is_none() {
                return Err((Reason::PolicyDeny, "session is not paused".into()));
            }
            if entry
                .reg
                .session
                .parent_session_id
                .is_some_and(|p| inner.is_paused(p))
            {
                return Err((
                    Reason::SessionPaused,
                    "its parent is paused; resume the parent".into(),
                ));
            }
            // Resume this session and descendants paused only because of it.
            let mut affected = vec![id];
            for s in inner.descendants(id).into_iter().skip(1) {
                if inner
                    .sessions
                    .get(&s)
                    .and_then(|e| e.paused.as_ref())
                    .is_some_and(|p| p.inherited)
                {
                    affected.push(s);
                }
            }
            let mut units = Vec::new();
            for s in &affected {
                if let Some(e) = inner.sessions.get_mut(s) {
                    e.paused = None;
                    units.push((*s, e.reg.systemd_unit.clone()));
                }
            }
            let _ = self.persist(&inner);
            (affected, units)
        };
        let mut processes = BTreeMap::new();
        for (s, unit) in units {
            let outcome = match unit {
                Some(u) => systemctl_freezer(&u, false).await,
                None => "not_supplied".into(),
            };
            processes.insert(s, outcome);
        }
        let _ = self.record(
            "guard.session.resumed",
            json!({ "session_id": id, "affected": affected, "processes": processes }),
        );
        Ok((affected, processes))
    }

    pub fn grants(&self, session: Option<Uuid>) -> Vec<Grant> {
        let now = now_secs();
        let Ok(mut inner) = self.inner.lock() else {
            return vec![];
        };
        inner.grants.retain(|_, g| g.expires_at > now);
        let mut v: Vec<Grant> = inner
            .grants
            .values()
            .filter(|g| session.is_none_or(|s| s == g.session_id))
            .cloned()
            .collect();
        v.sort_by_key(|g| (g.created_at, g.grant_id));
        v
    }

    pub fn revoke_grant(&self, grant_id: Uuid) -> bool {
        let removed = self
            .inner
            .lock()
            .ok()
            .and_then(|mut i| i.grants.remove(&grant_id));
        if let Some(g) = &removed {
            let _ = self.record(
                "guard.grant.revoked",
                json!({ "grant_id": grant_id, "session_id": g.session_id }),
            );
        }
        removed.is_some()
    }

    pub fn credentials(&self) -> Vec<CredentialStatus> {
        let now = now_secs();
        let Ok(inner) = self.inner.lock() else {
            return vec![];
        };
        self.vault
            .info()
            .into_iter()
            .map(|info| {
                let mut leases: Vec<Lease> = inner
                    .leases
                    .values()
                    .filter(|l| l.credential == info.name && l.expires_at > now)
                    .cloned()
                    .collect();
                leases.sort_by_key(|l| (l.issued_at, l.lease_id));
                let mut revoked_for: Vec<Uuid> = inner
                    .sessions
                    .iter()
                    .filter(|(_, e)| e.revoked_credentials.contains(&info.name))
                    .map(|(id, _)| *id)
                    .collect();
                revoked_for.sort();
                CredentialStatus {
                    revoked: inner.revoked_credentials.contains(&info.name),
                    revoked_for,
                    leases,
                    info,
                }
            })
            .collect()
    }

    /// # Errors
    /// Unknown session, or revocation state that can't be saved.
    pub fn revoke_credential(&self, name: &str, session: Option<Uuid>) -> Result<(), String> {
        // A typo must not look like a successful revocation.
        if !self.vault.contains(name) {
            return Err(format!("no credential named {name:?} in the vault"));
        }
        {
            let mut inner = self.inner.lock().map_err(|_| "state lock".to_string())?;
            match session {
                Some(s) => {
                    inner
                        .sessions
                        .get_mut(&s)
                        .ok_or("no such session")?
                        .revoked_credentials
                        .insert(name.to_string());
                    inner.leases.remove(&(s, name.to_string()));
                }
                None => {
                    inner.revoked_credentials.insert(name.to_string());
                    inner.leases.retain(|(_, n), _| n != name);
                }
            }
            self.persist(&inner)
                .map_err(|e| format!("revocation not saved: {e}"))?;
        }
        if session.is_none() {
            self.vault.forget_minted(name);
        }
        let _ = self.record(
            "guard.credential.revoked",
            json!({ "credential": name, "session_id": session }),
        );
        Ok(())
    }

    /// # Errors
    /// The credential is not globally revoked, or state can't be saved.
    pub fn reinstate_credential(&self, name: &str) -> Result<(), String> {
        {
            let mut inner = self.inner.lock().map_err(|_| "state lock".to_string())?;
            if !inner.revoked_credentials.remove(name) {
                return Err("credential is not revoked".into());
            }
            self.persist(&inner)
                .map_err(|e| format!("not saved: {e}"))?;
        }
        let _ = self.record("guard.credential.reinstated", json!({ "credential": name }));
        Ok(())
    }

    /// # Errors
    /// The vault failed to load; the old contents stay in use.
    pub fn reload_credentials(&self) -> anyhow::Result<usize> {
        let n = self.vault.reload()?;
        if let Ok(mut inner) = self.inner.lock() {
            inner.leases.clear();
        }
        let _ = self.record("guard.credential.reloaded", json!({ "credentials": n }));
        Ok(n)
    }

    pub fn sessions(&self) -> Vec<SessionView> {
        let Ok(inner) = self.inner.lock() else {
            return vec![];
        };
        let mut v: Vec<SessionView> = inner
            .sessions
            .iter()
            .map(|(id, e)| {
                let mut children: Vec<Uuid> = e.children.iter().copied().collect();
                children.sort();
                SessionView {
                    session_id: *id,
                    parent_session_id: e.reg.session.parent_session_id,
                    mode: e.reg.session.mode,
                    harness: e.reg.session.harness.clone(),
                    workspace: e.reg.session.workspace.clone(),
                    capabilities: e.reg.session.capabilities.0.clone(),
                    children,
                    paused: e.paused.clone(),
                    systemd_unit: e.reg.systemd_unit.clone(),
                    isolation: e.reg.isolation.unwrap_or_default(),
                    revoked_credentials: e.revoked_credentials.iter().cloned().collect(),
                }
            })
            .collect();
        v.sort_by_key(|s| s.session_id);
        v
    }

    /// What `decide` would answer, and why, without side effects.
    pub fn explain(&self, req: &ActionRequest) -> Explanation {
        let enforcement = enforcement_of(req.action.kind);
        let found = self.inner.lock().ok().and_then(|i| {
            i.sessions.get(&req.session_id).map(|s| {
                (
                    s.reg.clone(),
                    s.paused.is_some(),
                    i.matching_grant(req, now_secs()),
                )
            })
        });
        let Some((reg, paused, grant)) = found else {
            return Explanation {
                decision: Verdict::Deny,
                reason: Reason::SessionUnknown,
                policy_id: None,
                enforcement: Enforcement::Enforced,
                matching_capabilities: vec![],
                grant_id: None,
                explanation: "Guard has no session with this id; register it first.".into(),
            };
        };
        let matching: Vec<_> = reg
            .session
            .capabilities
            .0
            .iter()
            .filter(|c| c.matches(req.action.kind, &req.action.target))
            .cloned()
            .collect();
        if paused {
            return Explanation {
                decision: Verdict::Deny,
                reason: Reason::SessionPaused,
                policy_id: None,
                enforcement: Enforcement::Enforced,
                matching_capabilities: matching,
                grant_id: None,
                explanation: "The session is paused. Resume it to restore its authority.".into(),
            };
        }
        let o = self.policy.evaluate(&reg.session, req);
        let kind = req.action.kind.as_str();
        let target = &req.action.target;
        let (decision, reason, policy_id, grant_id) =
            if o.verdict == Verdict::ApprovalRequired && grant.is_some() {
                (
                    Verdict::Allow,
                    Reason::ApprovedByGrant,
                    grant.map(|g| format!("grant:{g}")),
                    grant,
                )
            } else {
                (o.verdict, o.reason, o.policy_id.clone(), None)
            };
        let held: Vec<String> = reg
            .session
            .capabilities
            .of_kind(req.action.kind)
            .map(|c| c.target.clone())
            .collect();
        let explanation = match reason {
            Reason::UnknownActionKind => "Guard doesn't know this action kind; unknown kinds are always denied.".to_string(),
            Reason::SessionNotManaged => "Guard only brokers actions for sessions it confines (managed mode). Observed and integrated sessions get visibility, not authority.".to_string(),
            Reason::NoMatchingCapability if held.is_empty() => format!(
                "Denied by default: the session holds no {kind} capability. Grant one at registration (e.g. {{\"kind\":\"{kind}\",\"target\":\"{target}\",\"mode\":\"approval\"}})."
            ),
            Reason::NoMatchingCapability => format!(
                "Denied by default: none of the session's {kind} capabilities ({}) matches {target}.",
                held.join(", ")
            ),
            Reason::PolicyDeny if policy_id.as_deref() == Some("capability") => format!(
                "A {kind} capability with mode deny matches {target}; deny always wins over allow and approval."
            ),
            Reason::PolicyDeny => format!(
                "The Cedar guardrail {} forbids this, whatever the session's capabilities. Guardrails can only be changed in guardd's policy file.",
                policy_id.as_deref().unwrap_or("?")
            ),
            Reason::PolicyRequiresApproval => format!(
                "Allowed only after a person approves it ({}). Approving with task or session scope lets later {kind} requests to the same target through without asking again.",
                policy_id.as_deref().unwrap_or("policy")
            ),
            Reason::ApprovedByGrant => "A standing task/session grant created by an earlier approval allows it.".to_string(),
            _ => format!("Allowed by the session's {kind} capability."),
        };
        let enforcement_note = if enforcement == Enforcement::Advisory {
            " Guard can't stop this inside the sandbox by itself: the harness must honour the decision (e.g. through the cerynth-guard-hook PreToolUse hook)."
        } else {
            ""
        };
        Explanation {
            decision,
            reason,
            policy_id,
            enforcement,
            matching_capabilities: matching,
            grant_id,
            explanation: format!("{explanation}{enforcement_note}"),
        }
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

    /// (paused sessions, live grants)
    pub fn extra_counts(&self) -> (usize, usize) {
        let now = now_secs();
        self.inner.lock().map_or((0, 0), |i| {
            (
                i.sessions.values().filter(|s| s.paused.is_some()).count(),
                i.grants.values().filter(|g| g.expires_at > now).count(),
            )
        })
    }

    pub fn audit_path(&self) -> PathBuf {
        self.audit
            .lock()
            .map(|a| a.path().to_path_buf())
            .unwrap_or_default()
    }

    /// Verify the audit log, its checkpoint and the external sink if one is
    /// configured.
    ///
    /// # Errors
    /// The first integrity problem.
    pub fn verify_audit(&self) -> anyhow::Result<cerynth_security::audit::Verified> {
        let sink = self.audit.lock().ok().and_then(|a| a.sink_path());
        Ok(cerynth_security::audit::verify_with_sink(
            self.audit_path(),
            sink.as_deref(),
        )?)
    }
}

#[cfg(test)]
mod security_regressions {
    use super::*;
    use cerynth_security::Enforcement;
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
            systemd_unit: None,
            isolation: None,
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
        ApprovalResponse::once(info, response)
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
        let response = ApprovalResponse::once(&info, ApprovalAnswer::Approve);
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

    fn approval_cap(kind: CapabilityKind, target: &str) -> Capability {
        Capability::new(kind, target, Mode::Approval)
    }

    async fn ask(guard: &Guard, id: Uuid, target: &str, task: Option<&str>) -> SecurityDecision {
        let mut req = ActionRequest::new(id, CapabilityKind::NetEgress, target, json!({}));
        req.context.task_id = task.map(str::to_string);
        guard.decide(req).await
    }

    #[tokio::test]
    async fn session_and_task_grants_reduce_prompts_but_never_widen() {
        let (dir, guard) = setup();
        let id = Uuid::new_v4();
        guard
            .register(registration(
                dir.path(),
                id,
                None,
                vec![
                    approval_cap(CapabilityKind::NetEgress, "*.pypi.org:443"),
                    Capability::new(CapabilityKind::NetEgress, "evil.pypi.org:443", Mode::Deny),
                ],
            ))
            .unwrap();
        // Once: every request asks again.
        let d = ask(&guard, id, "files.pypi.org:443", None).await;
        let info = d.approval.unwrap();
        guard
            .approve(answer(&info, ApprovalAnswer::Approve))
            .await
            .unwrap();
        assert_eq!(
            ask(&guard, id, "files.pypi.org:443", None).await.decision,
            Verdict::ApprovalRequired
        );
        // Session scope, widened by the user to *.pypi.org:443 (inside the
        // capability): later requests pass without a prompt.
        let info = guard.pending()[0].approval.clone();
        let mut r = answer(&info, ApprovalAnswer::Approve);
        r.scope = ApprovalScope::Session;
        r.grant_target = Some("*.pypi.org:443".into());
        guard.approve(r).await.unwrap();
        let d = ask(&guard, id, "upload.pypi.org:443", None).await;
        assert_eq!(
            (d.decision, d.reason),
            (Verdict::Allow, Reason::ApprovedByGrant)
        );
        // A deny capability still wins over the grant.
        assert_eq!(
            ask(&guard, id, "evil.pypi.org:443", None).await.decision,
            Verdict::Deny
        );
        assert_eq!(guard.grants(Some(id)).len(), 1);
        assert_eq!(guard.grants(Some(id))[0].uses, 1);
        // Revoked: back to asking.
        assert!(guard.revoke_grant(guard.grants(None)[0].grant_id));
        assert_eq!(
            ask(&guard, id, "upload.pypi.org:443", None).await.decision,
            Verdict::ApprovalRequired
        );
        // A grant can't reach beyond the session's capability.
        let info = guard.pending().into_iter().next().unwrap().approval;
        let mut r = answer(&info, ApprovalAnswer::Approve);
        r.scope = ApprovalScope::Session;
        r.grant_target = Some("*".into());
        assert!(guard.approve(r).await.is_err());
        // ...and the rejected scope left the approval answerable.
        assert_eq!(guard.pending().len(), 1);
    }

    #[tokio::test]
    async fn task_grants_only_cover_their_task() {
        let (dir, guard) = setup();
        let id = Uuid::new_v4();
        guard
            .register(registration(
                dir.path(),
                id,
                None,
                vec![approval_cap(
                    CapabilityKind::NetEgress,
                    "api.github.com:443",
                )],
            ))
            .unwrap();
        // No task id on the request: a task scope is refused.
        let info = ask(&guard, id, "api.github.com:443", None)
            .await
            .approval
            .unwrap();
        let mut r = answer(&info, ApprovalAnswer::Approve);
        r.scope = ApprovalScope::Task;
        assert!(guard.approve(r).await.is_err());
        let info = ask(&guard, id, "api.github.com:443", Some("t1"))
            .await
            .approval
            .unwrap();
        let mut r = answer(&info, ApprovalAnswer::Approve);
        r.scope = ApprovalScope::Task;
        guard.approve(r).await.unwrap();
        assert_eq!(
            ask(&guard, id, "api.github.com:443", Some("t1"))
                .await
                .decision,
            Verdict::Allow
        );
        assert_eq!(
            ask(&guard, id, "api.github.com:443", Some("t2"))
                .await
                .decision,
            Verdict::ApprovalRequired
        );
        assert_eq!(
            ask(&guard, id, "api.github.com:443", None).await.decision,
            Verdict::ApprovalRequired
        );
    }

    #[tokio::test]
    async fn spawn_approvals_cannot_become_grants() {
        let (dir, guard) = setup();
        let parent = Uuid::new_v4();
        let cap = Capability {
            limit: Some(2),
            ..Capability::new(CapabilityKind::SessionSpawn, "child", Mode::Approval)
        };
        guard
            .register(registration(dir.path(), parent, None, vec![cap]))
            .unwrap();
        let reg = registration(dir.path(), Uuid::new_v4(), Some(parent), vec![]);
        let info = needs_approval(guard.register(reg));
        let mut r = answer(&info, ApprovalAnswer::Approve);
        r.scope = ApprovalScope::Session;
        assert!(guard.approve(r).await.is_err());
    }

    #[tokio::test]
    async fn pause_withdraws_authority_from_the_whole_subtree() {
        let (dir, guard) = setup();
        let parent = Uuid::new_v4();
        let child = Uuid::new_v4();
        let caps = vec![
            Capability {
                limit: Some(1),
                ..Capability::new(CapabilityKind::SessionSpawn, "child", Mode::Allow)
            },
            Capability::new(CapabilityKind::NetEgress, "a.example:443", Mode::Allow),
            approval_cap(CapabilityKind::NetEgress, "b.example:443"),
        ];
        guard
            .register(registration(dir.path(), parent, None, caps))
            .unwrap();
        guard
            .register(registration(
                dir.path(),
                child,
                Some(parent),
                vec![Capability::new(
                    CapabilityKind::NetEgress,
                    "a.example:443",
                    Mode::Allow,
                )],
            ))
            .unwrap();
        let pending = ask(&guard, parent, "b.example:443", None)
            .await
            .approval
            .unwrap();
        let (affected, processes) = guard.pause(parent, Some("checking".into())).await.unwrap();
        assert_eq!(affected, vec![parent, child]);
        assert!(processes.values().all(|p| p == "not_supplied"));
        for id in [parent, child] {
            let d = ask(&guard, id, "a.example:443", None).await;
            assert_eq!(
                (d.decision, d.reason),
                (Verdict::Deny, Reason::SessionPaused)
            );
            assert!(guard.launch_argv(id, &["true".into()]).is_err());
        }
        assert!(
            guard
                .approve(answer(&pending, ApprovalAnswer::Approve))
                .await
                .is_err()
        );
        // A child can't be resumed while its parent is paused.
        assert!(guard.resume(child).await.is_err());
        let (resumed, _) = guard.resume(parent).await.unwrap();
        assert_eq!(resumed, vec![parent, child]);
        assert_eq!(
            ask(&guard, child, "a.example:443", None).await.decision,
            Verdict::Allow
        );
        guard
            .approve(answer(&pending, ApprovalAnswer::Approve))
            .await
            .unwrap();
    }

    #[tokio::test]
    async fn credentials_are_leased_revocable_and_audited() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let vault = dir.path().join("vault");
        std::fs::create_dir(&vault).unwrap();
        std::fs::set_permissions(&vault, std::fs::Permissions::from_mode(0o700)).unwrap();
        let f = vault.join("git-origin.json");
        std::fs::write(&f, r#"{"kind":"git_https","username":"u","token":"secret-token-value","audience":["https://git.example/"]}"#).unwrap();
        std::fs::set_permissions(&f, std::fs::Permissions::from_mode(0o600)).unwrap();
        let guard = crate::config::GuardConfig {
            runtime_dir: dir.path().join("run"),
            state_dir: dir.path().join("state"),
            vault_dir: Some(vault),
            ..Default::default()
        }
        .build()
        .unwrap();
        let (a, b) = (Uuid::new_v4(), Uuid::new_v4());
        for id in [a, b] {
            guard
                .register(registration(dir.path(), id, None, vec![]))
                .unwrap();
        }
        let url = "https://git.example/repo.git";
        assert!(guard.use_credential(a, "git-origin", url).await.is_ok());
        assert!(guard.use_credential(a, "git-origin", url).await.is_ok());
        // Wrong audience.
        assert!(
            guard
                .use_credential(a, "git-origin", "https://attacker.example/x")
                .await
                .is_err()
        );
        let status = &guard.credentials()[0];
        assert_eq!(status.leases.len(), 1);
        assert_eq!(status.leases[0].uses, 2);
        // Revoke for one session only.
        guard.revoke_credential("git-origin", Some(a)).unwrap();
        assert_eq!(
            guard
                .use_credential(a, "git-origin", url)
                .await
                .unwrap_err()
                .0,
            Reason::CredentialUnavailable
        );
        assert!(guard.use_credential(b, "git-origin", url).await.is_ok());
        // Revoke everywhere; it survives a restart until reinstated.
        guard.revoke_credential("git-origin", None).unwrap();
        assert!(guard.use_credential(b, "git-origin", url).await.is_err());
        let audit = std::fs::read_to_string(guard.audit_path()).unwrap();
        assert!(
            audit.contains("guard.credential.used") && audit.contains("guard.credential.revoked")
        );
        assert!(
            !audit.contains("secret-token-value"),
            "secrets never reach the audit log"
        );
        drop(guard);
        let restarted = crate::config::GuardConfig {
            runtime_dir: dir.path().join("run"),
            state_dir: dir.path().join("state"),
            vault_dir: Some(dir.path().join("vault")),
            ..Default::default()
        }
        .build()
        .unwrap();
        assert!(restarted.credentials()[0].revoked);
        assert!(
            restarted
                .use_credential(b, "git-origin", url)
                .await
                .is_err()
        );
        restarted.reinstate_credential("git-origin").unwrap();
        assert!(restarted.use_credential(b, "git-origin", url).await.is_ok());
        assert!(
            restarted
                .use_credential(a, "git-origin", url)
                .await
                .is_err(),
            "per-session revocation persisted"
        );
    }

    #[tokio::test]
    async fn sessions_survive_a_restart_without_their_grants() {
        let (dir, guard) = setup();
        let parent = Uuid::new_v4();
        let child = Uuid::new_v4();
        guard
            .register(registration(
                dir.path(),
                parent,
                None,
                vec![
                    Capability {
                        limit: Some(1),
                        ..Capability::new(CapabilityKind::SessionSpawn, "child", Mode::Allow)
                    },
                    approval_cap(CapabilityKind::NetEgress, "x.example:443"),
                ],
            ))
            .unwrap();
        guard
            .register(registration(dir.path(), child, Some(parent), vec![]))
            .unwrap();
        let info = ask(&guard, parent, "x.example:443", None)
            .await
            .approval
            .unwrap();
        let mut r = answer(&info, ApprovalAnswer::Approve);
        r.scope = ApprovalScope::Session;
        guard.approve(r).await.unwrap();
        guard.pause(child, None).await.unwrap();
        drop(guard);
        let restarted = crate::config::GuardConfig {
            runtime_dir: dir.path().join("run"),
            state_dir: dir.path().join("state"),
            ..Default::default()
        }
        .build()
        .unwrap();
        assert!(restarted.has_session(parent) && restarted.has_session(child));
        assert!(!restarted.is_active(child), "pause survives");
        assert!(!restarted.end_session(parent), "still has its child");
        assert_eq!(
            ask(&restarted, parent, "x.example:443", None)
                .await
                .decision,
            Verdict::ApprovalRequired,
            "grants don't survive a restart"
        );
        assert!(restarted.end_session(child) && restarted.end_session(parent));
        drop(restarted);
        let again = crate::config::GuardConfig {
            runtime_dir: dir.path().join("run"),
            state_dir: dir.path().join("state"),
            ..Default::default()
        }
        .build()
        .unwrap();
        assert!(!again.has_session(parent), "ended sessions don't come back");
    }

    #[test]
    fn explain_says_why_without_side_effects() {
        let (dir, guard) = setup();
        let id = Uuid::new_v4();
        guard
            .register(registration(
                dir.path(),
                id,
                None,
                vec![
                    Capability::new(CapabilityKind::GitPush, "origin:*", Mode::Allow),
                    Capability::new(CapabilityKind::ToolExec, "pytest", Mode::Allow),
                ],
            ))
            .unwrap();
        let before = std::fs::read_to_string(guard.audit_path()).unwrap();
        let push_main = ActionRequest::new(
            id,
            CapabilityKind::GitPush,
            "origin:refs/heads/main",
            json!({}),
        );
        let e = guard.explain(&push_main);
        assert_eq!(
            (e.decision, e.policy_id.as_deref()),
            (Verdict::Deny, Some("protect-default-branches"))
        );
        assert!(e.explanation.contains("protect-default-branches"));
        let e = guard.explain(&ActionRequest::new(
            id,
            CapabilityKind::NetEgress,
            "x:443",
            json!({}),
        ));
        assert_eq!(e.reason, Reason::NoMatchingCapability);
        assert!(e.explanation.contains("no net.egress capability"));
        let e = guard.explain(&ActionRequest::new(
            id,
            CapabilityKind::ToolExec,
            "pytest",
            json!({}),
        ));
        assert_eq!(
            (e.decision, e.enforcement),
            (Verdict::Allow, Enforcement::Advisory)
        );
        assert_eq!(
            before,
            std::fs::read_to_string(guard.audit_path()).unwrap(),
            "no audit records"
        );
        assert!(guard.pending().is_empty());
    }

    #[test]
    fn invalid_unit_names_are_rejected() {
        let (dir, guard) = setup();
        for unit in ["--now", "../x.scope", "a b.scope", "x.timer", ""] {
            let mut reg = registration(dir.path(), Uuid::new_v4(), None, vec![]);
            reg.systemd_unit = Some(unit.into());
            assert!(guard.register(reg).is_err(), "{unit}");
        }
        let mut reg = registration(dir.path(), Uuid::new_v4(), None, vec![]);
        reg.systemd_unit = Some("cerynth-agent-1234.scope".into());
        assert!(guard.register(reg).is_ok());
    }
}
