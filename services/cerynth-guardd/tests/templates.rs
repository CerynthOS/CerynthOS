//! The packaged capability templates load, build a valid sandbox and get
//! the decisions their README promises.

use cerynth_security::policy::PolicyEngine;
use cerynth_security::{
    ActionRequest, CapabilityKind, CapabilitySet, GuardSession, SandboxProfile, SessionMode,
    Verdict,
};
use serde_json::json;
use uuid::Uuid;

fn template(name: &str) -> GuardSession {
    let path = format!(
        "{}/../../packaging/guard/templates/{name}.json",
        env!("CARGO_MANIFEST_DIR")
    );
    let v: serde_json::Value = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
    assert!(v["description"].as_str().is_some_and(|d| !d.is_empty()));
    let caps: CapabilitySet = serde_json::from_value(v["capabilities"].clone()).unwrap();
    assert!(
        caps.0.iter().all(|c| c.kind != CapabilityKind::Unknown),
        "{name}: unknown capability kind"
    );
    GuardSession {
        session_id: Uuid::new_v4(),
        parent_session_id: None,
        mode: SessionMode::Managed,
        workspace: std::env::temp_dir(),
        capabilities: caps,
        harness: None,
    }
}

fn verdict(s: &GuardSession, kind: CapabilityKind, target: &str) -> Verdict {
    PolicyEngine::with_defaults()
        .unwrap()
        .evaluate(
            s,
            &ActionRequest::new(s.session_id, kind, target, json!({})),
        )
        .verdict
}

#[test]
fn every_template_builds_a_sandbox() {
    for name in ["reviewer", "coder", "researcher", "gpu-worker"] {
        let s = template(name);
        let p = SandboxProfile::for_session(&s).unwrap_or_else(|e| panic!("{name}: {e}"));
        match name {
            "reviewer" | "researcher" => assert!(p.workspace_readonly, "{name}"),
            _ => assert!(!p.workspace_readonly, "{name}"),
        }
        assert_eq!(p.egress, name != "gpu-worker", "{name}");
    }
}

#[test]
fn templates_decide_as_documented() {
    use CapabilityKind as K;
    let reviewer = template("reviewer");
    assert_eq!(
        verdict(&reviewer, K::GitPush, "origin:refs/heads/agent/x"),
        Verdict::Deny
    );
    assert_eq!(
        verdict(&reviewer, K::NetEgress, "example.com:443"),
        Verdict::Deny
    );

    let coder = template("coder");
    assert_eq!(
        verdict(&coder, K::GitPush, "origin:refs/heads/agent/fix"),
        Verdict::ApprovalRequired
    );
    assert_eq!(
        verdict(&coder, K::GitPush, "origin:refs/heads/main"),
        Verdict::Deny
    );
    assert_eq!(
        verdict(&coder, K::NetEgress, "files.pypi.org:443"),
        Verdict::ApprovalRequired
    );
    assert_eq!(
        verdict(&coder, K::NetEgress, "evil.example:443"),
        Verdict::Deny
    );
    assert_eq!(verdict(&coder, K::ToolExec, "cargo"), Verdict::Allow);

    let researcher = template("researcher");
    assert_eq!(
        verdict(&researcher, K::NetEgress, "docs.rs:443"),
        Verdict::ApprovalRequired
    );
    assert_eq!(
        verdict(&researcher, K::NetEgress, "docs.rs:80"),
        Verdict::Deny
    );

    let gpu = template("gpu-worker");
    assert_eq!(verdict(&gpu, K::GpuUse, "renderD128"), Verdict::Allow);
    assert_eq!(
        verdict(&gpu, K::NetEgress, "example.com:443"),
        Verdict::Deny
    );
}
