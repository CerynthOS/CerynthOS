//! Wire protocol of `/run/cerynth/guard.sock` and the per-session sockets.
//! Newline-delimited JSON, one request per line, one response per line
//! (`Subscribe` keeps streaming events).
//!
//! Trusted callers (runtime, desktop) use the control socket. A sandboxed
//! agent's own session socket accepts only `decide` and `await_approval`.

use std::collections::BTreeMap;

use cerynth_security::{
    ActionRequest, ApprovalInfo, ApprovalResponse, Capability, Enforcement, GuardSession, Reason,
    SecurityDecision, Verdict,
};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

/// Registration from the runtime (P3's agentd). The agent never sends this.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Registration {
    #[serde(flatten)]
    pub session: GuardSession,
    /// Git remotes Guard may push to for this session: name → URL. Set by the
    /// runtime/user, never read from the agent's repository config.
    #[serde(default)]
    pub remotes: BTreeMap<String, String>,
    /// For a child whose parent's `session.spawn` grant requires approval:
    /// the approved approval id from the first `RegisterSession` attempt.
    /// Optional and additive; absent means "no approval presented".
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub spawn_approval: Option<uuid::Uuid>,
    /// The systemd unit (in guardd's own service manager) that contains the
    /// agent's processes. With it, pausing the session also freezes those
    /// processes (`systemctl freeze`); without it, pause only withdraws
    /// Guard-mediated authority.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub systemd_unit: Option<String>,
    /// Sandbox boundary. Absent: bubblewrap. `gvisor` needs `runsc` on the
    /// Guard host; a child of a gVisor session must use gVisor too.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub isolation: Option<cerynth_security::gvisor::Isolation>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum Request {
    RegisterSession {
        registration: Registration,
    },
    EndSession {
        session_id: Uuid,
    },
    /// Ask for a decision. On the per-session socket `session_id` is forced
    /// to that socket's session.
    Decide {
        request: ActionRequest,
    },
    /// Block until an approval is resolved; returns the final decision.
    AwaitApproval {
        approval_id: Uuid,
    },
    Approve {
        response: ApprovalResponse,
    },
    PendingApprovals,
    /// The sandbox command line for a registered session.
    LaunchProfile {
        session_id: Uuid,
        cmd: Vec<String>,
    },
    Subscribe,
    VerifyAudit,
    Status,
    /// Registered sessions and their state.
    Sessions,
    /// Withdraw a session's (and its descendants') authority until resumed,
    /// and freeze its processes when the runtime told Guard its unit.
    PauseSession {
        session_id: Uuid,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        reason: Option<String>,
    },
    ResumeSession {
        session_id: Uuid,
    },
    /// Standing grants created by `task`/`session`-scoped approvals.
    Grants {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        session_id: Option<Uuid>,
    },
    RevokeGrant {
        grant_id: Uuid,
    },
    /// Credential names, metadata, leases and revocations. Never secrets.
    Credentials,
    /// Revoke a credential for one session, or for all sessions when
    /// `session_id` is absent (persists across restarts until reinstated).
    RevokeCredential {
        name: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        session_id: Option<Uuid>,
    },
    ReinstateCredential {
        name: String,
    },
    /// Re-read the vault directory (rotation). Drops cached helper tokens.
    ReloadCredentials,
    /// What Guard would decide for this request, and why. No side effects:
    /// nothing is executed, recorded or approved.
    Explain {
        request: ActionRequest,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Response {
    Ok,
    Decision {
        decision: SecurityDecision,
    },
    Pending {
        approvals: Vec<PendingView>,
    },
    Launch {
        argv: Vec<String>,
    },
    Audit {
        records: u64,
        last_hash: String,
    },
    Status {
        sessions: usize,
        pending_approvals: usize,
        policy: String,
        audit: String,
        #[serde(default)]
        paused_sessions: usize,
        #[serde(default)]
        grants: usize,
        #[serde(default)]
        credentials: usize,
    },
    Event {
        event: serde_json::Value,
    },
    Sessions {
        sessions: Vec<SessionView>,
    },
    Paused {
        sessions: Vec<Uuid>,
        /// Per session: whether its processes are frozen (`frozen`), the
        /// runtime gave no unit (`not_supplied`), or freezing failed.
        processes: BTreeMap<Uuid, String>,
    },
    Grants {
        grants: Vec<Grant>,
    },
    Credentials {
        credentials: Vec<CredentialStatus>,
    },
    Explanation {
        explanation: Explanation,
    },
    Error {
        code: String,
        message: String,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PendingView {
    pub session_id: Uuid,
    pub approval: ApprovalInfo,
    pub action: cerynth_security::Action,
    /// Task the request belongs to, for a `task`-scoped approval.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task_id: Option<String>,
    /// The capability patterns the session holds for this kind: the widest
    /// a modified-scope grant may be.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub grantable: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SessionView {
    pub session_id: Uuid,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parent_session_id: Option<Uuid>,
    pub mode: cerynth_security::SessionMode,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub harness: Option<String>,
    pub workspace: std::path::PathBuf,
    pub capabilities: Vec<Capability>,
    pub children: Vec<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub paused: Option<PauseInfo>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub systemd_unit: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub revoked_credentials: Vec<String>,
    #[serde(default)]
    pub isolation: cerynth_security::gvisor::Isolation,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PauseInfo {
    pub since: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
    /// Paused because an ancestor was paused.
    #[serde(default)]
    pub inherited: bool,
}

/// A standing grant from a `task`/`session`-scoped approval. It can only
/// turn an `approval_required` outcome into `allow`; capability denies and
/// Cedar `forbid`s still apply first.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Grant {
    pub grant_id: Uuid,
    pub session_id: Uuid,
    pub kind: cerynth_security::CapabilityKind,
    /// Exact target or `prefix*`.
    pub target: String,
    pub scope: cerynth_security::decision::ApprovalScope,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task_id: Option<String>,
    pub created_at: u64,
    pub expires_at: u64,
    pub from_approval: Uuid,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub responder: Option<String>,
    pub uses: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Lease {
    pub lease_id: Uuid,
    pub session_id: Uuid,
    pub credential: String,
    pub issued_at: u64,
    pub expires_at: u64,
    pub uses: u64,
    pub last_used: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CredentialStatus {
    #[serde(flatten)]
    pub info: crate::vault::CredentialInfo,
    /// Revoked for every session.
    pub revoked: bool,
    /// Sessions it is revoked for individually.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub revoked_for: Vec<Uuid>,
    pub leases: Vec<Lease>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Explanation {
    pub decision: Verdict,
    pub reason: Reason,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub policy_id: Option<String>,
    pub enforcement: Enforcement,
    /// The session's capabilities of this kind that match the target.
    pub matching_capabilities: Vec<Capability>,
    /// A standing grant that would allow it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub grant_id: Option<Uuid>,
    /// Plain-language explanation and what would change the outcome.
    pub explanation: String,
}

impl Response {
    pub fn error(code: &str, message: impl Into<String>) -> Self {
        Self::Error {
            code: code.into(),
            message: message.into(),
        }
    }
}
