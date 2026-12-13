# Session egress gateway

Two services on one socket: fixed inference endpoints (below) and capability
scoped HTTPS tunnels (`CONNECT`, see "General domain egress").

Guard serves each session on its private `<UUID>.egress.sock`. The launch profile
binds only this socket into the sandbox. The existing confined forwarder exposes
it on sandbox loopback port 8099. The network namespace remains isolated.

Configure trusted endpoints in guard.toml (origin URL, no path/query/userinfo):

```toml
[endpoints.local]
base_url = "http://127.0.0.1:11434/"

[endpoints.cloud]
base_url = "https://api.openai.com/"
credential = "openai"
```

Grant `inference.use` with target `local` or `cloud`. For a credential-backed
endpoint additionally grant `credential.use` for its configured credential name.
Approval-required grants receive denial at the gateway; the gateway never
silently converts an approval requirement into access.

Configure the harness SDK base URL to `http://127.0.0.1:8099/local/v1`, or
`http://127.0.0.1:8099/cloud/v1`. For an Anthropic-compatible client use
`http://127.0.0.1:8099/cloud` as the origin. Harness-specific variables must be
set by the adapter. Only clients with configurable base URLs are supported.
The inference routes are fixed; general domain access is the CONNECT path below.

A vault credential file (0600 in a 0700 directory owned by Guard) contains:

```json
{"kind":"http_header","header":"authorization","value":"Bearer EXAMPLE","base_url":"https://api.openai.com/"}
```

Optional fields: `expires_at` (unix seconds; refused after it), `audience`
(URL prefixes the secret may be sent to), and instead of `value`/`token` a
`helper` (absolute path of a program, run with an empty environment and a 15 s
timeout, that prints the secret or `{"token": …, "expires_at": …}`) with
`helper_cache_secs`. Each use is leased, audited and revocable: see the
contract's "Credentials" section and `cerynth-guardctl credentials`.

Set `vault_dir` in guard.toml. The credential URL must exactly equal the endpoint
URL. Only Authorization, X-Api-Key or Api-Key injection is accepted. Incoming
agent credentials, cookies, Host and forwarding headers are never copied.
Configured upstreams are trusted to handle credentials and not echo them in
response bodies. No live provider credentials were used during validation.

Only GET/POST and explicit inference/model-list paths are accepted. Upstream
redirects are blocked. HTTP is allowed only for explicitly configured loopback
hosts; other origins require validated HTTPS. No environment proxy is inherited.
Requests are limited to 8 MiB, upstream connections to 10 seconds and requests
to 120 seconds. Streaming responses use Axum/reqwest streaming. Audit intent is
written before sending upstream; bodies and credentials are not logged.

Ending a session removes its gateway socket and denies subsequent requests.
A response already being streamed may finish: cancellation of in-flight provider
work and provider charges requires provider-specific support. Host administrators
and the owning Unix user remain trusted. OAuth/subscription auth and full
harness compatibility require separate adapters.

## General domain egress (CONNECT)

The sandbox's `HTTPS_PROXY`/`HTTP_PROXY` point at `127.0.0.1:8099`, so ordinary
tools (curl, pip, git over HTTPS, language SDKs) send `CONNECT host:port`. Guard:

1. decides `net.egress` on `host:port` (deny → 403; approval → 403 with
   `x-cerynth-approval-id`, the request is pending until a person answers, and
   a `session`/`task` grant then lets later CONNECTs through without asking);
2. resolves the name once and refuses loopback, private, link-local (cloud
   metadata), CGNAT, multicast and other non-public addresses, unless the
   `host:port` matches `egress_private_allow` in guard.toml (so DNS rebinding
   to an internal address doesn't work);
3. dials that address and pipes bytes. TLS is end to end: Guard sees the
   destination and byte counts, never the content, and injects no credentials
   on this path.

A tunnel closes when the session is paused or ended (checked every 0.5 s) and
after at most one hour. Plain-HTTP proxying (absolute-form `GET http://…`) is
refused: only HTTPS tunnels. There is no DNS inside the sandbox, so names are
resolved by Guard only for granted destinations. Every CONNECT is a
`guard.decision` plus `guard.egress.connect`/`guard.egress.closed` in the audit
log. Tested by `tests/security/guardd_e2e.py` (exfiltration section).

Implementation references: Axum's UnixListener support
(https://docs.rs/axum/0.8.9/axum/serve/trait.Listener.html) and reqwest's redirect
policy (https://docs.rs/reqwest/0.12.28/reqwest/redirect/struct.Policy.html).
