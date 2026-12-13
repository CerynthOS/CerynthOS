//! Local trusted control client. Request files use the versioned Guard protocol.
use cerynth_guardd::{
    client::Client,
    protocol::{Request, Response},
};
use cerynth_security::{
    ActionRequest, ApprovalAnswer, ApprovalResponse, ApprovalScope, CapabilityKind,
};
use clap::{Parser, Subcommand, ValueEnum};
use std::path::PathBuf;
use uuid::Uuid;

#[derive(Parser)]
struct Cli {
    #[arg(long, default_value = "/run/cerynth/guard/guard.sock")]
    socket: PathBuf,
    #[command(subcommand)]
    command: Command,
}

#[derive(Clone, Copy, ValueEnum)]
enum Scope {
    Once,
    Task,
    Session,
}

#[derive(Subcommand)]
enum Command {
    Status,
    /// Pending approvals.
    Pending,
    /// Answer a pending approval (shown by `pending`).
    Approve {
        approval_id: Uuid,
        /// Deny instead of approving.
        #[arg(long)]
        deny: bool,
        /// How long the approval lasts: this request, the task, or the session.
        #[arg(long, value_enum, default_value = "once")]
        scope: Scope,
        /// Narrow (never widen) what a task/session grant covers.
        #[arg(long)]
        target: Option<String>,
        /// Grant lifetime in seconds (capped by `grant_max_ttl_secs`).
        #[arg(long)]
        ttl: Option<u64>,
    },
    VerifyAudit,
    Sessions,
    Pause {
        session_id: Uuid,
        #[arg(long)]
        reason: Option<String>,
    },
    Resume {
        session_id: Uuid,
    },
    Grants {
        session_id: Option<Uuid>,
    },
    RevokeGrant {
        grant_id: Uuid,
    },
    Credentials,
    /// Revoke for one session (`--session`) or everywhere.
    RevokeCredential {
        name: String,
        #[arg(long)]
        session: Option<Uuid>,
    },
    ReinstateCredential {
        name: String,
    },
    ReloadCredentials,
    /// What Guard would decide for an action, and why. Changes nothing.
    Explain {
        session_id: Uuid,
        /// Capability kind, e.g. git.push, net.egress, tool.exec.
        kind: String,
        target: String,
        #[arg(long)]
        args: Option<String>,
    },
    /// Send a raw protocol request from a JSON file.
    Request {
        file: PathBuf,
    },
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let cli = Cli::parse();
    let client = Client::new(cli.socket);
    let timeout = std::time::Duration::from_secs(30);
    let request = match cli.command {
        Command::Status => Request::Status,
        Command::Pending => Request::PendingApprovals,
        Command::VerifyAudit => Request::VerifyAudit,
        Command::Sessions => Request::Sessions,
        Command::Pause { session_id, reason } => Request::PauseSession { session_id, reason },
        Command::Resume { session_id } => Request::ResumeSession { session_id },
        Command::Grants { session_id } => Request::Grants { session_id },
        Command::RevokeGrant { grant_id } => Request::RevokeGrant { grant_id },
        Command::Credentials => Request::Credentials,
        Command::RevokeCredential { name, session } => Request::RevokeCredential {
            name,
            session_id: session,
        },
        Command::ReinstateCredential { name } => Request::ReinstateCredential { name },
        Command::ReloadCredentials => Request::ReloadCredentials,
        Command::Explain {
            session_id,
            kind,
            target,
            args,
        } => {
            let kind: CapabilityKind = serde_json::from_value(serde_json::json!(kind))?;
            anyhow::ensure!(kind != CapabilityKind::Unknown, "unknown capability kind");
            let args = match args {
                Some(a) => serde_json::from_str(&a)?,
                None => serde_json::json!({}),
            };
            Request::Explain {
                request: ActionRequest::new(session_id, kind, &target, args),
            }
        }
        Command::Approve {
            approval_id,
            deny,
            scope,
            target,
            ttl,
        } => {
            // The digest binds the answer to exactly what was shown.
            let Response::Pending { approvals } =
                client.request(&Request::PendingApprovals, timeout).await?
            else {
                anyhow::bail!("could not list pending approvals");
            };
            let info = approvals
                .into_iter()
                .map(|p| p.approval)
                .find(|a| a.approval_id == approval_id)
                .ok_or_else(|| anyhow::anyhow!("no pending approval {approval_id}"))?;
            let mut response = ApprovalResponse::once(
                &info,
                if deny {
                    ApprovalAnswer::Deny
                } else {
                    ApprovalAnswer::Approve
                },
            );
            response.responder = Some(format!(
                "cerynth-guardctl:{}",
                std::env::var("USER").unwrap_or_default()
            ));
            response.scope = match scope {
                Scope::Once => ApprovalScope::Once,
                Scope::Task => ApprovalScope::Task,
                Scope::Session => ApprovalScope::Session,
            };
            response.grant_target = target;
            response.grant_ttl_secs = ttl;
            Request::Approve { response }
        }
        Command::Request { file } => serde_json::from_slice(&std::fs::read(file)?)?,
    };
    let response = client.request(&request, timeout).await?;
    println!("{}", serde_json::to_string_pretty(&response)?);
    if matches!(response, Response::Error { .. }) {
        std::process::exit(1);
    }
    Ok(())
}
