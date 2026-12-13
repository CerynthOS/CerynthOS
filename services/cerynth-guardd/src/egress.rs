//! The session's only way off the machine. Two services on one socket:
//!
//! 1. Fixed inference endpoints: `/<endpoint>/<provider-path>` on sandbox
//!    loopback (`inference.use`). Clients cannot supply an upstream host;
//!    Guard attaches the endpoint's credential itself.
//! 2. HTTPS `CONNECT host:port` tunnels (`net.egress host:port`). Each
//!    connection is a Guard decision: deny, allow, or 403 with an approval id
//!    (a task/session-scoped approval then lets later connections through).
//!    The name is resolved once by guardd and only public addresses are
//!    dialed (no DNS rebinding into the host or LAN) unless the target is in
//!    `egress_private_allow`. Tunnels close when the session is paused or
//!    ended. Plain-HTTP proxying is refused: Guard never sees TLS contents.
//!
//! The sandbox has no network namespace route of its own, so this is the
//! enforcement point, not advice.
use crate::{state::Guard, vault::Credential};
use axum::{
    Router,
    body::{Body, to_bytes},
    extract::{Request, State},
    http::{Method, StatusCode},
    response::{IntoResponse, Response},
};
use cerynth_security::{ActionRequest, CapabilityKind, Verdict};
use serde::Deserialize;
use std::{collections::BTreeMap, sync::Arc, time::Duration};
use tokio::net::UnixListener;
use uuid::Uuid;

#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Endpoint {
    pub base_url: String,
    #[serde(default)]
    pub credential: Option<String>,
}
impl Endpoint {
    pub fn validate(&self) -> anyhow::Result<()> {
        let u = reqwest::Url::parse(&self.base_url)?;
        anyhow::ensure!(
            u.username().is_empty()
                && u.password().is_none()
                && u.query().is_none()
                && u.fragment().is_none(),
            "endpoint URL cannot contain credentials, query or fragment"
        );
        let local = u
            .host_str()
            .is_some_and(|h| h == "127.0.0.1" || h == "[::1]" || h == "localhost");
        anyhow::ensure!(
            u.scheme() == "https" || (u.scheme() == "http" && local),
            "endpoint requires HTTPS, except explicit loopback HTTP"
        );
        anyhow::ensure!(
            u.host_str().is_some() && u.path() == "/",
            "endpoint must be an origin URL; put provider paths in requests"
        );
        Ok(())
    }
}
#[derive(Clone)]
struct Gateway {
    guard: Arc<Guard>,
    session: Uuid,
    client: reqwest::Client,
}
async fn forward(State(g): State<Gateway>, request: Request) -> Response {
    match perform(g, request).await {
        Ok(r) => r,
        Err((s, m)) => (s, m).into_response(),
    }
}
async fn perform(g: Gateway, request: Request) -> Result<Response, (StatusCode, &'static str)> {
    let deny = || (StatusCode::FORBIDDEN, "endpoint access denied");
    if request.method() == Method::CONNECT {
        return Ok(connect(g, request).await);
    }
    if request.method() != Method::POST && request.method() != Method::GET {
        return Err(deny());
    }
    // Only origin-form requests. CONNECT and absolute-form proxy targets fail.
    if request.uri().authority().is_some() {
        return Err(deny());
    }
    let path = request.uri().path();
    let (name, suffix) = path
        .strip_prefix('/')
        .and_then(|p| p.split_once('/'))
        .ok_or_else(deny)?;
    let endpoint = g.guard.cfg.endpoints.get(name).ok_or_else(deny)?.clone();
    let decision = g
        .guard
        .decide(ActionRequest::new(
            g.session,
            CapabilityKind::InferenceUse,
            name,
            serde_json::json!({}),
        ))
        .await;
    if decision.decision != Verdict::Allow {
        return Err(deny());
    }
    let mut url = reqwest::Url::parse(&endpoint.base_url).map_err(|_| deny())?;
    url.set_path(&format!("/{suffix}"));
    // Inference permission does not grant model deletion, package download,
    // provider administration, or arbitrary web access.
    if !matches!(
        url.path(),
        "/v1/chat/completions"
            | "/v1/completions"
            | "/v1/embeddings"
            | "/v1/models"
            | "/v1/messages"
            | "/v1/responses"
            | "/api/chat"
            | "/api/generate"
            | "/api/embeddings"
            | "/api/tags"
    ) {
        return Err(deny());
    }
    url.set_query(request.uri().query());
    let mut upstream = g.client.request(request.method().clone(), url.clone());
    for name in [
        "content-type",
        "accept",
        "anthropic-version",
        "anthropic-beta",
    ] {
        if let Some(value) = request.headers().get(name) {
            upstream = upstream.header(name, value);
        }
    }
    if let Some(name) = endpoint.credential {
        let decision = g
            .guard
            .decide(ActionRequest::new(
                g.session,
                CapabilityKind::CredentialUse,
                &name,
                serde_json::json!({}),
            ))
            .await;
        if decision.decision != Verdict::Allow {
            return Err(deny());
        }
        match g
            .guard
            .use_credential(g.session, &name, &endpoint.base_url)
            .await
        {
            Ok(Credential::HttpHeader {
                header,
                value,
                base_url,
            }) if base_url == endpoint.base_url => {
                let key = reqwest::header::HeaderName::from_bytes(header.as_bytes())
                    .map_err(|_| deny())?;
                // Credentials cannot alter routing or HTTP framing.
                if key != "authorization" && key != "x-api-key" && key != "api-key" {
                    return Err(deny());
                }
                upstream = upstream.header(key, value);
            }
            _ => return Err(deny()),
        }
    }
    let name = name.to_owned();
    let body = to_bytes(request.into_body(), 8 * 1024 * 1024)
        .await
        .map_err(|_| (StatusCode::PAYLOAD_TOO_LARGE, "request too large"))?;
    g.guard
        .record(
            "guard.egress.started",
            serde_json::json!({"session_id":g.session,"endpoint":name}),
        )
        .map_err(|_| (StatusCode::SERVICE_UNAVAILABLE, "audit unavailable"))?;
    let reply = upstream
        .body(body)
        .send()
        .await
        .map_err(|_| (StatusCode::BAD_GATEWAY, "upstream unavailable"))?;
    // Never forward redirects or sensitive response headers to the sandbox.
    if reply.status().is_redirection() {
        return Err((StatusCode::BAD_GATEWAY, "upstream redirect blocked"));
    }
    let mut response = Response::builder().status(reply.status());
    if let Some(value) = reply.headers().get("content-type") {
        response = response.header("content-type", value);
    }
    response
        .body(Body::from_stream(reply.bytes_stream()))
        .map_err(|_| (StatusCode::BAD_GATEWAY, "invalid upstream response"))
}
/// Is this address reachable on the public internet? (`IpAddr::is_global`
/// is unstable; this follows the IANA special-purpose registries.)
#[must_use]
pub fn is_public(ip: std::net::IpAddr) -> bool {
    use std::net::IpAddr;
    match ip {
        IpAddr::V4(v4) => {
            let o = v4.octets();
            !(v4.is_private()
                || v4.is_loopback()
                || v4.is_link_local()
                || v4.is_broadcast()
                || v4.is_documentation()
                || v4.is_unspecified()
                || v4.is_multicast()
                || o[0] == 0
                || (o[0] == 100 && (o[1] & 0xc0) == 64) // 100.64/10 shared
                || (o[0] == 192 && o[1] == 0 && o[2] == 0) // 192.0.0/24
                || (o[0] == 198 && (o[1] & 0xfe) == 18) // 198.18/15 benchmarking
                || o[0] >= 240)
        }
        IpAddr::V6(v6) => {
            if let Some(v4) = v6.to_ipv4_mapped() {
                return is_public(IpAddr::V4(v4));
            }
            let s = v6.segments();
            !(v6.is_loopback()
                || v6.is_unspecified()
                || v6.is_multicast()
                || (s[0] & 0xfe00) == 0xfc00 // unique local
                || (s[0] & 0xffc0) == 0xfe80 // link local
                || (s[0] == 0x2001 && s[1] == 0x0db8) // documentation
                || (s[0] == 0x64 && s[1] == 0xff9b) // NAT64 (maps to v4)
                || s[0] == 0x0100) // discard
        }
    }
}

fn tunnel_refused(status: StatusCode, message: &str, approval: Option<Uuid>) -> Response {
    let mut r = Response::builder()
        .status(status)
        .header("content-type", "text/plain");
    if let Some(id) = approval {
        r = r.header("x-cerynth-approval-id", id.to_string());
    }
    r.body(Body::from(format!("{message}\n")))
        .unwrap_or_else(|_| status.into_response())
}

/// `CONNECT host:port`: decide, resolve, dial, then splice bytes.
async fn connect(g: Gateway, request: Request) -> Response {
    let Some(authority) = request.uri().authority().cloned() else {
        return tunnel_refused(StatusCode::BAD_REQUEST, "CONNECT needs host:port", None);
    };
    let Some(port) = authority.port_u16() else {
        return tunnel_refused(
            StatusCode::BAD_REQUEST,
            "CONNECT needs an explicit port",
            None,
        );
    };
    let host = authority
        .host()
        .trim_start_matches('[')
        .trim_end_matches(']')
        .to_ascii_lowercase();
    let target = if host.contains(':') {
        format!("[{host}]:{port}")
    } else {
        format!("{host}:{port}")
    };
    let decision = g
        .guard
        .decide(ActionRequest::new(
            g.session,
            CapabilityKind::NetEgress,
            &target,
            serde_json::json!({ "via": "connect" }),
        ))
        .await;
    match decision.decision {
        Verdict::Allow => {}
        Verdict::ApprovalRequired => {
            return tunnel_refused(
                StatusCode::FORBIDDEN,
                &format!("approval required to connect to {target}"),
                decision.approval.map(|a| a.approval_id),
            );
        }
        Verdict::Deny => {
            let reason = serde_json::to_value(decision.reason)
                .ok()
                .and_then(|v| v.as_str().map(str::to_string))
                .unwrap_or_default();
            return tunnel_refused(
                StatusCode::FORBIDDEN,
                &format!("egress to {target} denied: {reason}"),
                None,
            );
        }
    }
    // Resolve once, here; dial only the address we checked.
    let private_ok = g
        .guard
        .cfg
        .egress_private_allow
        .iter()
        .any(|p| cerynth_security::capability::pattern_matches(p, &target));
    let addrs: Vec<std::net::SocketAddr> = match host.parse::<std::net::IpAddr>() {
        Ok(ip) => vec![std::net::SocketAddr::new(ip, port)],
        Err(_) => match tokio::time::timeout(
            Duration::from_secs(10),
            tokio::net::lookup_host((host.as_str(), port)),
        )
        .await
        {
            Ok(Ok(a)) => a.collect(),
            _ => return tunnel_refused(StatusCode::BAD_GATEWAY, "name resolution failed", None),
        },
    };
    let usable: Vec<_> = addrs
        .into_iter()
        .filter(|a| private_ok || is_public(a.ip()))
        .collect();
    if usable.is_empty() {
        let _ = g.guard.record(
            "guard.egress.blocked_private",
            serde_json::json!({ "session_id": g.session, "target": target }),
        );
        return tunnel_refused(
            StatusCode::FORBIDDEN,
            &format!("{target} resolves only to private or local addresses"),
            None,
        );
    }
    let mut upstream = None;
    for addr in &usable {
        if let Ok(Ok(s)) = tokio::time::timeout(
            Duration::from_secs(10),
            tokio::net::TcpStream::connect(addr),
        )
        .await
        {
            upstream = Some((s, *addr));
            break;
        }
    }
    let Some((mut upstream, addr)) = upstream else {
        return tunnel_refused(StatusCode::BAD_GATEWAY, "upstream unreachable", None);
    };
    if g
        .guard
        .record(
            "guard.egress.connect",
            serde_json::json!({ "session_id": g.session, "target": target, "address": addr.ip().to_string(),
                                "request_id": decision.request_id }),
        )
        .is_err()
    {
        return tunnel_refused(StatusCode::SERVICE_UNAVAILABLE, "audit unavailable", None);
    }
    let guard = g.guard.clone();
    let session = g.session;
    tokio::spawn(async move {
        let Ok(upgraded) = hyper::upgrade::on(request).await else {
            return;
        };
        let mut client = hyper_util::rt::TokioIo::new(upgraded);
        let splice = tokio::io::copy_bidirectional(&mut client, &mut upstream);
        tokio::pin!(splice);
        // Stop when the session is paused or ended, or after an hour.
        let deadline = tokio::time::sleep(Duration::from_secs(3600));
        tokio::pin!(deadline);
        let mut tick = tokio::time::interval(Duration::from_millis(500));
        let (outcome, bytes) = loop {
            tokio::select! {
                r = &mut splice => break ("closed", r.unwrap_or((0, 0))),
                () = &mut deadline => break ("time_limit", (0, 0)),
                _ = tick.tick() => {
                    if !guard.is_active(session) {
                        break ("session_paused_or_ended", (0, 0));
                    }
                }
            }
        };
        let _ = guard.record(
            "guard.egress.closed",
            serde_json::json!({ "session_id": session, "target": target, "outcome": outcome,
                                "bytes_up": bytes.0, "bytes_down": bytes.1 }),
        );
    });
    Response::builder()
        .status(StatusCode::OK)
        .body(Body::empty())
        .unwrap_or_else(|_| StatusCode::OK.into_response())
}

pub async fn serve(listener: UnixListener, guard: Arc<Guard>, session: Uuid) -> anyhow::Result<()> {
    let client = reqwest::Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(120))
        .connect_timeout(Duration::from_secs(10))
        .build()?;
    let app = Router::new().fallback(forward).with_state(Gateway {
        guard,
        session,
        client,
    });
    axum::serve(listener, app).await?;
    Ok(())
}
pub fn validate(endpoints: &BTreeMap<String, Endpoint>) -> anyhow::Result<()> {
    for (name, endpoint) in endpoints {
        anyhow::ensure!(
            !name.is_empty()
                && name
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_'),
            "invalid endpoint name"
        );
        endpoint.validate()?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{config::GuardConfig, protocol::Registration};
    use cerynth_security::{Capability, CapabilitySet, GuardSession, Mode, SessionMode};
    #[tokio::test]
    async fn fixed_endpoint_strips_client_auth_blocks_unknown_endpoints_and_redirects() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let origin = format!("http://{}/", listener.local_addr().unwrap());
        let backend = tokio::spawn(async move {
            let app = Router::new().fallback(|req: Request| async move {
                if req.uri().path() == "/v1/models" {
                    return (
                        StatusCode::FOUND,
                        [("location", "http://evil.invalid/")],
                        "",
                    )
                        .into_response();
                }
                assert_eq!(
                    req.headers().get("authorization").unwrap(),
                    "Bearer vault-canary"
                );
                assert!(req.headers().get("x-api-key").is_none());
                "model-response".into_response()
            });
            axum::serve(listener, app).await.unwrap();
        });
        let dir = tempfile::tempdir().unwrap();
        let mut endpoints = BTreeMap::new();
        endpoints.insert(
            "local".into(),
            Endpoint {
                base_url: origin,
                credential: Some("provider".into()),
            },
        );
        let vault = dir.path().join("vault");
        use std::os::unix::fs::PermissionsExt;
        std::fs::create_dir(&vault).unwrap();
        std::fs::set_permissions(&vault, std::fs::Permissions::from_mode(0o700)).unwrap();
        let secret_file = vault.join("provider.json");
        std::fs::write(&secret_file, serde_json::json!({"kind":"http_header", "header":"authorization", "value":"Bearer vault-canary", "base_url":endpoints["local"].base_url}).to_string()).unwrap();
        std::fs::set_permissions(&secret_file, std::fs::Permissions::from_mode(0o600)).unwrap();
        let guard = GuardConfig {
            runtime_dir: dir.path().join("run"),
            state_dir: dir.path().join("state"),
            endpoints,
            vault_dir: Some(vault),
            ..Default::default()
        }
        .build()
        .unwrap();
        let id = Uuid::new_v4();
        guard
            .register(Registration {
                session: GuardSession {
                    session_id: id,
                    parent_session_id: None,
                    mode: SessionMode::Managed,
                    workspace: dir.path().to_owned(),
                    capabilities: CapabilitySet(vec![
                        Capability::new(CapabilityKind::InferenceUse, "local", Mode::Allow),
                        Capability::new(CapabilityKind::CredentialUse, "provider", Mode::Allow),
                    ]),
                    harness: None,
                },
                remotes: Default::default(),
                spawn_approval: None,
                systemd_unit: None,
                isolation: None,
            })
            .unwrap();
        let gateway = Gateway {
            guard: guard.clone(),
            session: id,
            client: reqwest::Client::builder()
                .redirect(reqwest::redirect::Policy::none())
                .no_proxy()
                .build()
                .unwrap(),
        };
        let req = Request::builder()
            .method("POST")
            .uri("/local/v1/chat/completions")
            .header("authorization", "Bearer agent-key")
            .header("x-api-key", "agent-key")
            .body(Body::from("{}"))
            .unwrap();
        let response = perform(gateway.clone(), req).await.unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(
            to_bytes(response.into_body(), 1024).await.unwrap(),
            "model-response"
        );
        for path in ["/unknown/v1/models", "/local/v1/models"] {
            let result = perform(
                gateway.clone(),
                Request::builder().uri(path).body(Body::empty()).unwrap(),
            )
            .await;
            assert!(result.is_err());
        }
        guard.end_session(id);
        assert!(
            perform(
                gateway,
                Request::builder()
                    .uri("/local/v1/models")
                    .body(Body::empty())
                    .unwrap()
            )
            .await
            .is_err()
        );
        backend.abort();
    }
    async fn connect_via(sock: &std::path::Path, target: &str) -> (String, tokio::net::UnixStream) {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let mut s = tokio::net::UnixStream::connect(sock).await.unwrap();
        s.write_all(format!("CONNECT {target} HTTP/1.1\r\nHost: {target}\r\n\r\n").as_bytes())
            .await
            .unwrap();
        let mut head = Vec::new();
        let mut b = [0u8; 1];
        while !head.ends_with(b"\r\n\r\n") {
            if s.read(&mut b).await.unwrap() == 0 {
                break;
            }
            head.push(b[0]);
        }
        (String::from_utf8_lossy(&head).into_owned(), s)
    }

    #[tokio::test]
    async fn connect_tunnels_are_capability_scoped_and_block_private_addresses() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        // A local "upstream" that echoes.
        let upstream = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = upstream.local_addr().unwrap().port();
        tokio::spawn(async move {
            while let Ok((mut s, _)) = upstream.accept().await {
                tokio::spawn(async move {
                    let mut buf = [0u8; 64];
                    while let Ok(n) = s.read(&mut buf).await {
                        if n == 0 || s.write_all(&buf[..n]).await.is_err() {
                            break;
                        }
                    }
                });
            }
        });
        let allowed = format!("127.0.0.1:{port}");
        let dir = tempfile::tempdir().unwrap();
        let build = |private: Vec<String>| {
            GuardConfig {
                runtime_dir: dir.path().join(format!("run{}", private.len())),
                state_dir: dir.path().join(format!("state{}", private.len())),
                egress_private_allow: private,
                persist_sessions: false,
                ..Default::default()
            }
            .build()
            .unwrap()
        };
        for private in [vec![], vec!["127.0.0.1:*".to_string()]] {
            let guard = build(private.clone());
            let id = Uuid::new_v4();
            guard
                .register(Registration {
                    session: GuardSession {
                        session_id: id,
                        parent_session_id: None,
                        mode: SessionMode::Managed,
                        workspace: dir.path().to_owned(),
                        capabilities: CapabilitySet(vec![
                            Capability::new(CapabilityKind::NetEgress, &allowed, Mode::Allow),
                            Capability::new(
                                CapabilityKind::NetEgress,
                                "approve.example:443",
                                Mode::Approval,
                            ),
                        ]),
                        harness: None,
                    },
                    remotes: Default::default(),
                    spawn_approval: None,
                    systemd_unit: None,
                    isolation: None,
                })
                .unwrap();
            let sock = dir.path().join(format!("egress{}.sock", private.len()));
            let listener = UnixListener::bind(&sock).unwrap();
            let server = tokio::spawn(serve(listener, guard.clone(), id));

            // Not granted at all.
            let (head, _) = connect_via(&sock, "example.com:443").await;
            assert!(head.starts_with("HTTP/1.1 403"), "{head}");
            // Granted with approval: 403 carrying an approval id.
            let (head, _) = connect_via(&sock, "approve.example:443").await;
            assert!(
                head.starts_with("HTTP/1.1 403")
                    && head.to_ascii_lowercase().contains("x-cerynth-approval-id"),
                "{head}"
            );

            let (head, mut s) = connect_via(&sock, &allowed).await;
            if private.is_empty() {
                // Granted, but loopback: refused (no rebinding into the host).
                assert!(head.starts_with("HTTP/1.1 403"), "{head}");
            } else {
                assert!(head.starts_with("HTTP/1.1 200"), "{head}");
                s.write_all(b"ping").await.unwrap();
                let mut buf = [0u8; 4];
                s.read_exact(&mut buf).await.unwrap();
                assert_eq!(&buf, b"ping");
                // Pausing the session closes the open tunnel.
                guard.pause(id, None).await.unwrap();
                let mut rest = Vec::new();
                let n = tokio::time::timeout(Duration::from_secs(5), s.read_to_end(&mut rest))
                    .await
                    .expect("tunnel must close after pause")
                    .unwrap_or(0);
                assert_eq!(n, 0);
                let (head, _) = connect_via(&sock, &allowed).await;
                assert!(head.starts_with("HTTP/1.1 403"), "paused: {head}");
            }
            server.abort();
        }
    }

    #[test]
    fn public_address_classification() {
        for ip in [
            "127.0.0.1",
            "10.1.2.3",
            "192.168.1.1",
            "172.16.0.1",
            "169.254.169.254",
            "100.64.0.1",
            "0.0.0.0",
            "::1",
            "fe80::1",
            "fd00::1",
            "::ffff:127.0.0.1",
            "224.0.0.1",
        ] {
            assert!(!is_public(ip.parse().unwrap()), "{ip}");
        }
        for ip in ["1.1.1.1", "93.184.216.34", "2606:4700:4700::1111"] {
            assert!(is_public(ip.parse().unwrap()), "{ip}");
        }
    }

    #[test]
    fn rejects_unsafe_endpoint_configuration() {
        for url in [
            "http://example.com/",
            "https://user:password@example.com/",
            "https://example.com/path",
            "file:///tmp/x",
            "https://example.com/?secret=x",
        ] {
            assert!(
                Endpoint {
                    base_url: url.into(),
                    credential: None
                }
                .validate()
                .is_err(),
                "{url}"
            );
        }
    }
}
