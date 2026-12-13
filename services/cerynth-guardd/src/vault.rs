//! Credential vault: secrets live here, outside every sandbox, and are only
//! ever attached to outgoing requests by guardd. Agents get a credential's
//! *name* in their capabilities (`credential.use`), never its value.
//!
//! Layout: one JSON file per credential in the vault directory.
//!
//! ```json
//! { "kind": "http_header", "header": "x-api-key", "value": "…",
//!   "base_url": "https://api.anthropic.com" }
//! { "kind": "git_https", "username": "x-access-token", "token": "…",
//!   "audience": ["https://github.com/CerynthOS/"], "expires_at": 1767225600 }
//! { "kind": "git_https", "username": "x-access-token",
//!   "helper": ["/usr/bin/gh", "auth", "token"], "helper_cache_secs": 300 }
//! ```
//!
//! Optional fields (all additive):
//! - `expires_at` (Unix seconds): the credential is refused afterwards.
//! - `audience`: URL prefixes the credential may be sent to. A git token is
//!   only attached to pushes whose remote URL starts with one of them; an HTTP
//!   header is only attached to an endpoint whose origin starts with one.
//! - `helper`: instead of a stored value, an absolute command guardd runs
//!   (outside every sandbox, with a cleared environment) to mint a
//!   short-lived secret. It prints either the secret on one line or JSON
//!   `{"token": "…", "expires_at": 1767225600}` (`value` is accepted for
//!   `token`). The result is cached until it expires or for
//!   `helper_cache_secs` (default 300), whichever is sooner.
//!
//! The directory must be 0700 and each file 0600, owned by guardd's user;
//! otherwise loading fails (a world-readable vault isn't a vault).
//! [`Vault::reload`] re-reads the directory (rotation) with the same checks.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, RwLock};
use std::time::Duration;

use cerynth_security::decision::now_secs;
use serde::{Deserialize, Serialize};

/// A resolved secret, ready to attach. Never serialized, never logged.
#[derive(Clone)]
pub enum Credential {
    HttpHeader {
        header: String,
        value: String,
        base_url: String,
    },
    GitHttps {
        username: String,
        token: String,
    },
}

impl std::fmt::Debug for Credential {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // Never print secret values, even in debug output.
        match self {
            Self::HttpHeader {
                header, base_url, ..
            } => write!(f, "HttpHeader({header} → {base_url}, value=<redacted>)"),
            Self::GitHttps { username, .. } => write!(f, "GitHttps({username}, token=<redacted>)"),
        }
    }
}

impl Credential {
    /// Every secret string in this credential, for redaction.
    pub fn secrets(&self) -> Vec<&str> {
        match self {
            Self::HttpHeader { value, .. } => vec![value.as_str()],
            Self::GitHttps { token, .. } => vec![token.as_str()],
        }
    }
}

/// The on-disk form. `value`/`token` or `helper`, never both.
#[derive(Clone, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
enum StoredSecret {
    HttpHeader {
        header: String,
        #[serde(default)]
        value: Option<String>,
        base_url: String,
        #[serde(default)]
        helper: Option<Vec<String>>,
        #[serde(default)]
        expires_at: Option<u64>,
        #[serde(default)]
        audience: Vec<String>,
        #[serde(default)]
        helper_cache_secs: Option<u64>,
    },
    GitHttps {
        username: String,
        #[serde(default)]
        token: Option<String>,
        #[serde(default)]
        helper: Option<Vec<String>>,
        #[serde(default)]
        expires_at: Option<u64>,
        #[serde(default)]
        audience: Vec<String>,
        #[serde(default)]
        helper_cache_secs: Option<u64>,
    },
}

#[derive(Clone)]
struct Stored {
    kind: &'static str,
    /// `HttpHeader` template (value filled at resolution) or `GitHttps`.
    template: Credential,
    static_secret: Option<String>,
    helper: Option<Vec<String>>,
    expires_at: Option<u64>,
    audience: Vec<String>,
    helper_cache_secs: u64,
}

impl Stored {
    fn from_secret(s: StoredSecret) -> anyhow::Result<Self> {
        let (kind, template, static_secret, helper, expires_at, audience, cache) = match s {
            StoredSecret::HttpHeader {
                header,
                value,
                base_url,
                helper,
                expires_at,
                audience,
                helper_cache_secs,
            } => (
                "http_header",
                Credential::HttpHeader {
                    header,
                    value: String::new(),
                    base_url,
                },
                value,
                helper,
                expires_at,
                audience,
                helper_cache_secs,
            ),
            StoredSecret::GitHttps {
                username,
                token,
                helper,
                expires_at,
                audience,
                helper_cache_secs,
            } => (
                "git_https",
                Credential::GitHttps {
                    username,
                    token: String::new(),
                },
                token,
                helper,
                expires_at,
                audience,
                helper_cache_secs,
            ),
        };
        match (&static_secret, &helper) {
            (Some(_), None) => {}
            (None, Some(cmd)) => {
                anyhow::ensure!(
                    cmd.first()
                        .is_some_and(|p| Path::new(p).is_absolute() && Path::new(p).is_file()),
                    "helper must start with the absolute path of an existing program"
                );
            }
            _ => anyhow::bail!("exactly one of a stored secret or `helper` is required"),
        }
        anyhow::ensure!(
            audience.iter().all(|a| a.starts_with("https://")
                || a.starts_with("http://127.0.0.1")
                || a.starts_with("http://localhost")
                || a.starts_with("file://")
                || a.starts_with('/')),
            "audience entries must be URL prefixes"
        );
        Ok(Self {
            kind,
            template,
            static_secret,
            helper,
            expires_at,
            audience,
            helper_cache_secs: cache.unwrap_or(300).clamp(1, 86_400),
        })
    }

    fn with_secret(&self, secret: String) -> Credential {
        match &self.template {
            Credential::HttpHeader {
                header, base_url, ..
            } => Credential::HttpHeader {
                header: header.clone(),
                value: secret,
                base_url: base_url.clone(),
            },
            Credential::GitHttps { username, .. } => Credential::GitHttps {
                username: username.clone(),
                token: secret,
            },
        }
    }
}

/// What the user may see about a credential: never the secret.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CredentialInfo {
    pub name: String,
    pub kind: String,
    /// `stored` or `helper` (minted on demand, short-lived).
    pub source: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expires_at: Option<u64>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub audience: Vec<String>,
    /// For `http_header`: the endpoint origin it is bound to.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base_url: Option<String>,
}

/// Why a credential couldn't be resolved. Messages never contain secrets.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Unavailable {
    Unknown,
    Expired,
    WrongAudience,
    HelperFailed(String),
}

impl std::fmt::Display for Unavailable {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Unknown => write!(f, "no such credential"),
            Self::Expired => write!(f, "credential expired"),
            Self::WrongAudience => write!(f, "credential is not valid for this target"),
            Self::HelperFailed(m) => write!(f, "credential helper failed: {m}"),
        }
    }
}

#[derive(Default)]
pub struct Vault {
    dir: Option<PathBuf>,
    stored: RwLock<BTreeMap<String, Stored>>,
    /// Helper-minted secrets: name → (secret, valid until).
    minted: Mutex<HashMap<String, (String, u64)>>,
    /// Every secret ever handed out by this process, for redaction. Minted
    /// secrets stay here after they expire: a log line may still contain one.
    seen: Mutex<HashSet<String>>,
}

impl std::fmt::Debug for Vault {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Vault({} credentials)", self.names().len())
    }
}

fn check_private(p: &Path, max_mode: u32) -> anyhow::Result<()> {
    let me = nix::unistd::geteuid().as_raw();
    let m = std::fs::metadata(p)?;
    if m.uid() != me {
        anyhow::bail!("{} is owned by uid {}, expected {me}", p.display(), m.uid());
    }
    if m.permissions().mode() & 0o077 != 0 || m.permissions().mode() & 0o777 > max_mode {
        anyhow::bail!(
            "{} has mode {:o}; must not be accessible to group/others",
            p.display(),
            m.permissions().mode() & 0o777
        );
    }
    Ok(())
}

fn read_dir(dir: &Path) -> anyhow::Result<BTreeMap<String, Stored>> {
    if !dir.exists() {
        return Ok(BTreeMap::new());
    }
    check_private(dir, 0o700)?;
    let mut creds = BTreeMap::new();
    for entry in std::fs::read_dir(dir)? {
        let path = entry?.path();
        if path.extension().and_then(|e| e.to_str()) != Some("json") {
            continue;
        }
        check_private(&path, 0o600)?;
        let name = path
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or_default()
            .to_string();
        let secret: StoredSecret = serde_json::from_slice(&std::fs::read(&path)?)
            .map_err(|e| anyhow::anyhow!("{}: {e}", path.display()))?;
        let stored =
            Stored::from_secret(secret).map_err(|e| anyhow::anyhow!("{}: {e}", path.display()))?;
        creds.insert(name, stored);
    }
    Ok(creds)
}

impl Vault {
    /// # Errors
    /// Bad permissions, wrong owner, or unreadable / malformed files.
    pub fn load(dir: &Path) -> anyhow::Result<Self> {
        let stored = read_dir(dir)?;
        let seen = stored
            .values()
            .filter_map(|s| s.static_secret.clone())
            .collect();
        Ok(Self {
            dir: Some(dir.to_path_buf()),
            stored: RwLock::new(stored),
            minted: Mutex::default(),
            seen: Mutex::new(seen),
        })
    }

    /// Re-read the vault directory (credential rotation). On any error the
    /// old contents stay in place and nothing changes. Returns the number
    /// of credentials now loaded.
    ///
    /// # Errors
    /// The same as [`Vault::load`].
    pub fn reload(&self) -> anyhow::Result<usize> {
        let Some(dir) = &self.dir else {
            return Ok(0);
        };
        let fresh = read_dir(dir)?;
        let n = fresh.len();
        if let Ok(mut seen) = self.seen.lock() {
            seen.extend(fresh.values().filter_map(|s| s.static_secret.clone()));
        }
        if let Ok(mut minted) = self.minted.lock() {
            minted.clear();
        }
        *self
            .stored
            .write()
            .map_err(|_| anyhow::anyhow!("vault lock poisoned"))? = fresh;
        Ok(n)
    }

    pub fn names(&self) -> Vec<String> {
        self.stored
            .read()
            .map(|s| s.keys().cloned().collect())
            .unwrap_or_default()
    }

    pub fn contains(&self, name: &str) -> bool {
        self.stored.read().is_ok_and(|s| s.contains_key(name))
    }

    pub fn info(&self) -> Vec<CredentialInfo> {
        let Ok(stored) = self.stored.read() else {
            return vec![];
        };
        stored
            .iter()
            .map(|(name, s)| CredentialInfo {
                name: name.clone(),
                kind: s.kind.into(),
                source: if s.helper.is_some() {
                    "helper"
                } else {
                    "stored"
                }
                .into(),
                expires_at: s.expires_at,
                audience: s.audience.clone(),
                base_url: match &s.template {
                    Credential::HttpHeader { base_url, .. } => Some(base_url.clone()),
                    Credential::GitHttps { .. } => None,
                },
            })
            .collect()
    }

    /// Resolve a credential for sending to `target_url`. Checks expiry and
    /// audience; runs the helper if the credential has one.
    ///
    /// # Errors
    /// [`Unavailable`], never containing secret material.
    pub async fn resolve(
        &self,
        name: &str,
        target_url: &str,
    ) -> Result<(Credential, Option<u64>), Unavailable> {
        let stored = self
            .stored
            .read()
            .map_err(|_| Unavailable::Unknown)?
            .get(name)
            .cloned()
            .ok_or(Unavailable::Unknown)?;
        let now = now_secs();
        if stored.expires_at.is_some_and(|e| now >= e) {
            return Err(Unavailable::Expired);
        }
        if !stored.audience.is_empty() && !stored.audience.iter().any(|a| target_url.starts_with(a))
        {
            return Err(Unavailable::WrongAudience);
        }
        if let Some(secret) = &stored.static_secret {
            return Ok((stored.with_secret(secret.clone()), stored.expires_at));
        }
        if let Some((secret, until)) = self
            .minted
            .lock()
            .ok()
            .and_then(|m| m.get(name).cloned())
            .filter(|(_, until)| now < *until)
        {
            return Ok((stored.with_secret(secret), Some(until)));
        }
        let cmd = stored.helper.clone().ok_or(Unavailable::Unknown)?;
        let (secret, minted_expiry) = run_helper(&cmd).await?;
        if let Ok(mut seen) = self.seen.lock() {
            seen.insert(secret.clone());
        }
        // Treat a helper's expiry with a margin, and never cache longer than
        // the configured window or the stored expiry.
        let mut until = now + stored.helper_cache_secs;
        if let Some(e) = minted_expiry {
            if e <= now + 5 {
                return Err(Unavailable::Expired);
            }
            until = until.min(e.saturating_sub(30).max(now + 1));
        }
        if let Some(e) = stored.expires_at {
            until = until.min(e);
        }
        if let Ok(mut m) = self.minted.lock() {
            m.insert(name.to_string(), (secret.clone(), until));
        }
        Ok((stored.with_secret(secret), Some(until)))
    }

    /// Drop cached helper output so the next use mints a fresh secret.
    pub fn forget_minted(&self, name: &str) {
        if let Ok(mut m) = self.minted.lock() {
            m.remove(name);
        }
    }

    /// Replace every secret value in `text` with `<redacted>`.
    pub fn redact(&self, text: &str) -> String {
        let mut out = text.to_string();
        if let Ok(seen) = self.seen.lock() {
            for s in seen.iter() {
                if s.len() >= 4 {
                    out = out.replace(s.as_str(), "<redacted>");
                }
            }
        }
        out
    }
}

async fn run_helper(cmd: &[String]) -> Result<(String, Option<u64>), Unavailable> {
    let fail = |m: &str| Unavailable::HelperFailed(m.into());
    let (prog, args) = cmd.split_first().ok_or_else(|| fail("empty command"))?;
    let child = tokio::process::Command::new(prog)
        .args(args)
        .env_clear()
        .env("PATH", "/usr/local/bin:/usr/bin:/bin")
        .env("HOME", std::env::var_os("HOME").unwrap_or_default())
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .kill_on_drop(true)
        .output();
    let out = tokio::time::timeout(Duration::from_secs(15), child)
        .await
        .map_err(|_| fail("timed out"))?
        .map_err(|_| fail("could not run"))?;
    if !out.status.success() {
        return Err(fail("exited with an error"));
    }
    if out.stdout.len() > 64 * 1024 {
        return Err(fail("output too large"));
    }
    let text = String::from_utf8(out.stdout).map_err(|_| fail("output is not UTF-8"))?;
    let text = text.trim();
    let (secret, expires) = if text.starts_with('{') {
        let v: serde_json::Value = serde_json::from_str(text).map_err(|_| fail("bad JSON"))?;
        let secret = v
            .get("token")
            .or_else(|| v.get("value"))
            .and_then(|t| t.as_str())
            .ok_or_else(|| fail("JSON without token"))?
            .to_string();
        (
            secret,
            v.get("expires_at").and_then(serde_json::Value::as_u64),
        )
    } else {
        (text.to_string(), None)
    };
    if secret.is_empty() || secret.contains('\n') || secret.len() > 16 * 1024 {
        return Err(fail("empty or malformed secret"));
    }
    Ok((secret, expires))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn write(dir: &Path, name: &str, body: &str, mode: u32) {
        let p = dir.join(name);
        std::fs::write(&p, body).unwrap();
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(mode)).unwrap();
    }

    fn private_dir() -> tempfile::TempDir {
        let d = tempfile::tempdir().unwrap();
        std::fs::set_permissions(d.path(), std::fs::Permissions::from_mode(0o700)).unwrap();
        d
    }

    #[tokio::test]
    async fn loads_strict_vault_and_redacts() {
        let d = private_dir();
        write(
            d.path(),
            "anthropic.json",
            r#"{"kind":"http_header","header":"x-api-key","value":"sk-test-123456","base_url":"https://api.anthropic.com"}"#,
            0o600,
        );
        let v = Vault::load(d.path()).unwrap();
        assert!(v.contains("anthropic"));
        assert_eq!(v.redact("key=sk-test-123456!"), "key=<redacted>!");
        let (c, _) = v
            .resolve("anthropic", "https://api.anthropic.com/")
            .await
            .unwrap();
        assert!(!format!("{c:?}").contains("sk-test"));
        assert!(
            !serde_json::to_string(&v.info())
                .unwrap()
                .contains("sk-test")
        );
    }

    #[test]
    fn refuses_loose_permissions() {
        let d = tempfile::tempdir().unwrap();
        std::fs::set_permissions(d.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        assert!(Vault::load(d.path()).is_err(), "world-readable directory");
        std::fs::set_permissions(d.path(), std::fs::Permissions::from_mode(0o700)).unwrap();
        write(
            d.path(),
            "x.json",
            r#"{"kind":"git_https","username":"u","token":"tttttt"}"#,
            0o644,
        );
        assert!(
            Vault::load(d.path()).is_err(),
            "world-readable credential file"
        );
    }

    #[tokio::test]
    async fn expiry_and_audience_are_enforced() {
        let d = private_dir();
        write(
            d.path(),
            "old.json",
            r#"{"kind":"git_https","username":"u","token":"expired-token","expires_at":1}"#,
            0o600,
        );
        write(
            d.path(),
            "scoped.json",
            r#"{"kind":"git_https","username":"u","token":"scoped-token","audience":["https://github.com/CerynthOS/"]}"#,
            0o600,
        );
        let v = Vault::load(d.path()).unwrap();
        assert_eq!(
            v.resolve("old", "https://x/").await.unwrap_err(),
            Unavailable::Expired
        );
        assert!(
            v.resolve("scoped", "https://github.com/CerynthOS/CerynthOS.git")
                .await
                .is_ok()
        );
        assert_eq!(
            v.resolve("scoped", "https://github.com/attacker/repo.git")
                .await
                .unwrap_err(),
            Unavailable::WrongAudience
        );
        assert_eq!(
            v.resolve("missing", "https://x/").await.unwrap_err(),
            Unavailable::Unknown
        );
    }

    #[tokio::test]
    async fn helper_mints_short_lived_secrets_and_they_are_redacted() {
        let d = private_dir();
        let script = d.path().join("mint.sh");
        let counter = d.path().join("count");
        std::fs::write(
            &script,
            format!(
                "#!/bin/sh\necho x >> {c}\nn=$(wc -l < {c})\nprintf '{{\"token\":\"minted-%s-secret\",\"expires_at\":%s}}' \"$n\" \"$(( $(date +%s) + 3600 ))\"\n",
                c = counter.display()
            ),
        )
        .unwrap();
        std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o700)).unwrap();
        write(
            d.path(),
            "gh.json",
            &format!(
                r#"{{"kind":"git_https","username":"x-access-token","helper":["{}"],"helper_cache_secs":60}}"#,
                script.display()
            ),
            0o600,
        );
        let v = Vault::load(d.path()).unwrap();
        let (c1, until) = v.resolve("gh", "https://github.com/x").await.unwrap();
        let (c2, _) = v.resolve("gh", "https://github.com/x").await.unwrap();
        let token = |c: &Credential| match c {
            Credential::GitHttps { token, .. } => token.clone(),
            Credential::HttpHeader { .. } => unreachable!(),
        };
        assert_eq!(token(&c1), "minted-1-secret");
        assert_eq!(token(&c1), token(&c2), "cached within the window");
        assert!(until.unwrap() <= now_secs() + 60);
        assert_eq!(v.redact("leak minted-1-secret"), "leak <redacted>");
        v.forget_minted("gh");
        let (c3, _) = v.resolve("gh", "https://github.com/x").await.unwrap();
        assert_eq!(token(&c3), "minted-2-secret");
        assert!(!v.info()[0].source.is_empty());
    }

    #[test]
    fn rejects_both_or_neither_secret_source() {
        let d = private_dir();
        write(
            d.path(),
            "bad.json",
            r#"{"kind":"git_https","username":"u"}"#,
            0o600,
        );
        assert!(Vault::load(d.path()).is_err());
        let d = private_dir();
        write(
            d.path(),
            "bad.json",
            r#"{"kind":"git_https","username":"u","token":"t","helper":["/bin/true"]}"#,
            0o600,
        );
        assert!(Vault::load(d.path()).is_err());
    }

    #[tokio::test]
    async fn reload_rotates_and_keeps_old_contents_on_error() {
        let d = private_dir();
        write(
            d.path(),
            "a.json",
            r#"{"kind":"git_https","username":"u","token":"first-token"}"#,
            0o600,
        );
        let v = Vault::load(d.path()).unwrap();
        write(
            d.path(),
            "a.json",
            r#"{"kind":"git_https","username":"u","token":"second-token"}"#,
            0o600,
        );
        assert_eq!(v.reload().unwrap(), 1);
        let (c, _) = v.resolve("a", "https://x").await.unwrap();
        assert!(matches!(c, Credential::GitHttps { token, .. } if token == "second-token"));
        // Old secrets stay redacted after rotation.
        assert_eq!(v.redact("first-token"), "<redacted>");
        write(d.path(), "b.json", "not json", 0o600);
        assert!(v.reload().is_err());
        assert!(v.contains("a"));
    }
}
