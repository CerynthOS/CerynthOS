//! Append-only, hash-chained audit log (JSON Lines).
//!
//! Each record stores `prev` (the previous record's hash) and `hash` =
//! SHA-256(prev || canonical JSON of the record without `hash`). Editing,
//! deleting an interior record or reordering records breaks later hashes, which
//! [`verify`] detects. The log lives outside every sandbox, written only by
//! guardd.
//!
//! Truncation: after every append the writer atomically replaces a separate
//! checkpoint file (`<log>.head`) with the record count and last hash.
//! [`verify`] rejects a log that is shorter than its checkpoint or whose
//! record at the checkpoint position has a different hash. This detects a
//! removed valid suffix (and a deleted log) as long as the checkpoint itself
//! survives; an attacker able to rewrite both files can still truncate.
//!
//! External sink: [`AuditLog::with_sink`] also appends every checkpoint to a
//! second file, meant to live where the log's writer can only append (a
//! separate mount, `chattr +a`, or a file shipped off the machine), and
//! optionally to the systemd journal. [`verify_with_sink`] then checks the
//! log against the newest sink checkpoint as well, so rewriting the log and
//! its `.head` together is no longer enough to hide a truncation.

use std::fs::{File, OpenOptions};
use std::io::{BufRead, BufReader, Write};
use std::os::fd::AsRawFd;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

pub const GENESIS: &str = "sha256:0000000000000000000000000000000000000000000000000000000000000000";

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AuditRecord {
    pub seq: u64,
    pub ts: u64,
    pub event: String,
    pub data: serde_json::Value,
    pub prev: String,
    pub hash: String,
}

fn record_hash(seq: u64, ts: u64, event: &str, data: &serde_json::Value, prev: &str) -> String {
    let body =
        serde_json::json!({ "seq": seq, "ts": ts, "event": event, "data": data, "prev": prev });
    let mut h = Sha256::new();
    h.update(prev.as_bytes());
    h.update(crate::decision::canonical_json(&body));
    format!("sha256:{}", hex::encode(h.finalize()))
}

pub struct AuditLog {
    path: PathBuf,
    file: File,
    next_seq: u64,
    last_hash: String,
    sink: Option<(PathBuf, File)>,
    journald: bool,
}

impl AuditLog {
    /// Open (or create) the log and resume the chain. Refuses to append to a
    /// log whose chain doesn't verify, so tampering can't be papered over.
    ///
    /// # Errors
    /// I/O errors, or a broken chain.
    pub fn open(path: impl AsRef<Path>) -> anyhow::Result<Self> {
        let path = path.as_ref().to_path_buf();
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let file = OpenOptions::new().create(true).append(true).open(&path)?;
        // SAFETY: file owns a valid fd for the duration of the call; flock
        // doesn't retain a pointer. Hold the exclusive lock until drop.
        if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
            return Err(std::io::Error::last_os_error().into());
        }
        // The file was just created if missing, so a NotFound here can't
        // happen; an empty log with a non-empty checkpoint fails `verify`.
        let (next_seq, last_hash) = match verify(&path) {
            Ok(v) => (v.records, v.last_hash),
            Err(e) => anyhow::bail!("audit log {} does not verify: {e}", path.display()),
        };
        Ok(Self {
            path,
            file,
            next_seq,
            last_hash,
            sink: None,
            journald: false,
        })
    }

    /// Also append every checkpoint to `sink` (created 0600 if missing) and,
    /// if `journald`, send it to the systemd journal. The log must already
    /// verify against the sink, so a log truncated while guardd was down is
    /// refused here.
    ///
    /// # Errors
    /// The sink can't be opened, or the log doesn't match it.
    pub fn with_sink(mut self, sink: Option<PathBuf>, journald: bool) -> anyhow::Result<Self> {
        if let Some(sink) = sink {
            use std::os::unix::fs::OpenOptionsExt as _;
            let file = OpenOptions::new()
                .create(true)
                .append(true)
                .mode(0o600)
                .open(&sink)?;
            verify_with_sink(&self.path, Some(&sink)).map_err(|e| {
                anyhow::anyhow!(
                    "audit log {} does not match its sink {}: {e}",
                    self.path.display(),
                    sink.display()
                )
            })?;
            self.sink = Some((sink, file));
        }
        self.journald = journald;
        Ok(self)
    }

    #[must_use]
    pub fn sink_path(&self) -> Option<PathBuf> {
        self.sink.as_ref().map(|(p, _)| p.clone())
    }

    /// Append one record and flush it to disk.
    ///
    /// # Errors
    /// I/O errors.
    pub fn append(&mut self, event: &str, data: serde_json::Value) -> anyhow::Result<AuditRecord> {
        let ts = crate::decision::now_secs();
        let hash = record_hash(self.next_seq, ts, event, &data, &self.last_hash);
        let rec = AuditRecord {
            seq: self.next_seq,
            ts,
            event: event.into(),
            data,
            prev: self.last_hash.clone(),
            hash,
        };
        let mut line = serde_json::to_vec(&rec)?;
        line.push(b'\n');
        self.file.write_all(&line)?;
        self.file.sync_data()?;
        self.next_seq += 1;
        self.last_hash.clone_from(&rec.hash);
        let cp = Checkpoint {
            records: self.next_seq,
            last_hash: self.last_hash.clone(),
        };
        write_checkpoint(&self.path, &cp)?;
        if let Some((_, sink)) = &mut self.sink {
            let mut line = serde_json::to_vec(&cp)?;
            line.push(b'\n');
            sink.write_all(&line)?;
            sink.sync_data()?;
        }
        if self.journald {
            journald_checkpoint(&cp);
        }
        Ok(rec)
    }

    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Verified {
    pub records: u64,
    pub last_hash: String,
}

#[derive(Debug, thiserror::Error)]
pub enum VerifyError {
    #[error("{0}")]
    Io(#[from] std::io::Error),
    #[error("line {line}: not a valid record: {msg}")]
    Malformed { line: u64, msg: String },
    #[error("record {seq}: chain broken (expected prev {expected}, found {found})")]
    BrokenChain {
        seq: u64,
        expected: String,
        found: String,
    },
    #[error("record {seq}: hash mismatch (record was modified)")]
    HashMismatch { seq: u64 },
    #[error("record {found}: out of sequence (expected {expected})")]
    Sequence { expected: u64, found: u64 },
    #[error("log has {found} records but its checkpoint records {expected}: the log was truncated")]
    Truncated { expected: u64, found: u64 },
    #[error("record {seq}: hash differs from the checkpoint (log was rewritten)")]
    CheckpointMismatch { seq: u64 },
    #[error("checkpoint is unreadable: {0}")]
    BadCheckpoint(String),
}

/// The last record count and hash, stored beside the log as `<log>.head`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Checkpoint {
    pub records: u64,
    pub last_hash: String,
}

#[must_use]
pub fn checkpoint_path(log: &Path) -> PathBuf {
    let mut name = log.file_name().unwrap_or_default().to_os_string();
    name.push(".head");
    log.with_file_name(name)
}

/// Read a log's checkpoint, `None` if it has none (a log from before
/// checkpoints existed).
///
/// # Errors
/// The checkpoint exists but can't be read or parsed.
pub fn read_checkpoint(log: &Path) -> Result<Option<Checkpoint>, VerifyError> {
    match std::fs::read(checkpoint_path(log)) {
        Ok(bytes) => serde_json::from_slice(&bytes)
            .map(Some)
            .map_err(|e| VerifyError::BadCheckpoint(e.to_string())),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(VerifyError::Io(e)),
    }
}

fn write_checkpoint(log: &Path, cp: &Checkpoint) -> std::io::Result<()> {
    let path = checkpoint_path(log);
    let tmp = path.with_extension("head.tmp");
    let mut f = File::create(&tmp)?;
    f.write_all(&serde_json::to_vec(cp)?)?;
    f.sync_data()?;
    drop(f);
    std::fs::rename(&tmp, &path)
}

/// Best effort: the journal is a second witness, never a reason to stop.
fn journald_checkpoint(cp: &Checkpoint) {
    let msg = format!(
        "MESSAGE=cerynth guard audit checkpoint {} {}\nSYSLOG_IDENTIFIER=cerynth-guardd\nCERYNTH_AUDIT_RECORDS={}\nCERYNTH_AUDIT_HASH={}\n",
        cp.records, cp.last_hash, cp.records, cp.last_hash
    );
    if let Ok(sock) = std::os::unix::net::UnixDatagram::unbound() {
        let _ = sock.send_to(msg.as_bytes(), "/run/systemd/journal/socket");
    }
}

/// The newest checkpoint in an external sink, `None` if it is empty or
/// missing.
///
/// # Errors
/// The sink exists but a line is not a checkpoint.
pub fn read_sink(sink: &Path) -> Result<Option<Checkpoint>, VerifyError> {
    let text = match std::fs::read_to_string(sink) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(VerifyError::Io(e)),
    };
    let mut newest: Option<Checkpoint> = None;
    for line in text.lines().filter(|l| !l.trim().is_empty()) {
        let cp: Checkpoint = serde_json::from_str(line)
            .map_err(|e| VerifyError::BadCheckpoint(format!("sink: {e}")))?;
        if newest.as_ref().is_none_or(|n| cp.records >= n.records) {
            newest = Some(cp);
        }
    }
    Ok(newest)
}

/// [`verify`], plus the newest checkpoint of an external sink.
///
/// # Errors
/// The first problem found.
pub fn verify_with_sink(
    path: impl AsRef<Path>,
    sink: Option<&Path>,
) -> Result<Verified, VerifyError> {
    let extra = match sink {
        Some(s) => read_sink(s)?,
        None => None,
    };
    verify_against(path.as_ref(), extra)
}

/// Verify a whole log file, and its checkpoint if it has one.
///
/// # Errors
/// The first problem found.
pub fn verify(path: impl AsRef<Path>) -> Result<Verified, VerifyError> {
    verify_against(path.as_ref(), None)
}

fn verify_against(path: &Path, sink: Option<Checkpoint>) -> Result<Verified, VerifyError> {
    let checkpoint = read_checkpoint(path)?;
    let checkpoints: Vec<Checkpoint> = checkpoint.iter().cloned().chain(sink).collect();
    let file = match File::open(path) {
        Ok(f) => f,
        // A deleted log whose checkpoint survives is a truncation to zero.
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            return match checkpoints.iter().map(|c| c.records).max() {
                Some(records) if records > 0 => Err(VerifyError::Truncated {
                    expected: records,
                    found: 0,
                }),
                _ => Err(VerifyError::Io(e)),
            };
        }
        Err(e) => return Err(VerifyError::Io(e)),
    };
    let reader = BufReader::new(file);
    let mut prev = GENESIS.to_string();
    let mut n = 0u64;
    for (i, line) in reader.lines().enumerate() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let rec: AuditRecord = serde_json::from_str(&line).map_err(|e| VerifyError::Malformed {
            line: i as u64 + 1,
            msg: e.to_string(),
        })?;
        if rec.seq != n {
            return Err(VerifyError::Sequence {
                expected: n,
                found: rec.seq,
            });
        }
        if rec.prev != prev {
            return Err(VerifyError::BrokenChain {
                seq: rec.seq,
                expected: prev,
                found: rec.prev,
            });
        }
        if record_hash(rec.seq, rec.ts, &rec.event, &rec.data, &rec.prev) != rec.hash {
            return Err(VerifyError::HashMismatch { seq: rec.seq });
        }
        prev = rec.hash;
        n += 1;
        for cp in &checkpoints {
            if n == cp.records && prev != cp.last_hash {
                return Err(VerifyError::CheckpointMismatch { seq: n - 1 });
            }
        }
    }
    for cp in checkpoints {
        // A log longer than its checkpoint is fine: a crash can land between
        // the record's fsync and the checkpoint rename.
        if n < cp.records || (cp.records == 0 && cp.last_hash != GENESIS) {
            return Err(VerifyError::Truncated {
                expected: cp.records,
                found: n,
            });
        }
    }
    Ok(Verified {
        records: n,
        last_hash: prev,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmp(name: &str) -> PathBuf {
        let p = std::env::temp_dir().join(format!(
            "cerynth-audit-{name}-{}.jsonl",
            uuid::Uuid::new_v4()
        ));
        let _ = std::fs::remove_file(&p);
        p
    }

    #[test]
    fn chain_verifies_and_resumes() {
        let p = tmp("ok");
        {
            let mut log = AuditLog::open(&p).unwrap();
            log.append("guard.decision", serde_json::json!({"decision":"deny"}))
                .unwrap();
            log.append("guard.decision", serde_json::json!({"decision":"allow"}))
                .unwrap();
        }
        let mut log = AuditLog::open(&p).unwrap(); // reopen: chain continues
        log.append("guard.approval.resolved", serde_json::json!({}))
            .unwrap();
        assert_eq!(verify(&p).unwrap().records, 3);
        let _ = std::fs::remove_file(p);
    }

    #[test]
    fn only_one_writer_can_own_a_log() {
        let p = tmp("lock");
        let log = AuditLog::open(&p).unwrap();
        assert!(AuditLog::open(&p).is_err());
        drop(log);
        assert!(AuditLog::open(&p).is_ok());
        let _ = std::fs::remove_file(p);
    }

    #[test]
    fn tampering_is_detected() {
        let p = tmp("tamper");
        let mut log = AuditLog::open(&p).unwrap();
        for i in 0..3 {
            log.append(
                "guard.decision",
                serde_json::json!({"i": i, "decision": "deny"}),
            )
            .unwrap();
        }
        drop(log);
        let text = std::fs::read_to_string(&p).unwrap();

        // Edit a field.
        std::fs::write(
            &p,
            text.replacen(r#""decision":"deny""#, r#""decision":"allow""#, 1),
        )
        .unwrap();
        assert!(matches!(
            verify(&p),
            Err(VerifyError::HashMismatch { seq: 0 })
        ));
        // A tampered log refuses to be appended to.
        assert!(AuditLog::open(&p).is_err());

        // Delete a record.
        let lines: Vec<&str> = text.lines().collect();
        std::fs::write(&p, format!("{}\n{}\n", lines[0], lines[2])).unwrap();
        assert!(verify(&p).is_err());

        // Reorder.
        std::fs::write(&p, format!("{}\n{}\n{}\n", lines[1], lines[0], lines[2])).unwrap();
        assert!(verify(&p).is_err());
        let _ = std::fs::remove_file(checkpoint_path(&p));
        let _ = std::fs::remove_file(p);
    }

    #[test]
    fn sink_detects_truncation_even_when_head_is_rewritten() {
        let p = tmp("sink");
        let sink = p.with_extension("sink");
        let mut log = AuditLog::open(&p)
            .unwrap()
            .with_sink(Some(sink.clone()), false)
            .unwrap();
        for i in 0..3 {
            log.append("guard.decision", serde_json::json!({ "i": i }))
                .unwrap();
        }
        drop(log);
        assert_eq!(read_sink(&sink).unwrap().unwrap().records, 3);
        assert_eq!(verify_with_sink(&p, Some(&sink)).unwrap().records, 3);
        // Attacker truncates the log AND rewrites the local checkpoint.
        let text = std::fs::read_to_string(&p).unwrap();
        let lines: Vec<&str> = text.lines().collect();
        std::fs::write(&p, format!("{}\n", lines[0])).unwrap();
        write_checkpoint(
            &p,
            &Checkpoint {
                records: 1,
                last_hash: serde_json::from_str::<AuditRecord>(lines[0]).unwrap().hash,
            },
        )
        .unwrap();
        assert!(verify(&p).is_ok(), "the local checkpoint alone is fooled");
        assert!(matches!(
            verify_with_sink(&p, Some(&sink)),
            Err(VerifyError::Truncated {
                expected: 3,
                found: 1
            })
        ));
        // And guardd refuses to resume writing such a log.
        assert!(
            AuditLog::open(&p)
                .unwrap()
                .with_sink(Some(sink.clone()), false)
                .is_err()
        );
        for f in [checkpoint_path(&p), sink, p] {
            let _ = std::fs::remove_file(f);
        }
    }

    #[test]
    fn truncation_is_detected_by_the_checkpoint() {
        let p = tmp("truncate");
        let mut log = AuditLog::open(&p).unwrap();
        for i in 0..3 {
            log.append("guard.decision", serde_json::json!({ "i": i }))
                .unwrap();
        }
        drop(log);
        let text = std::fs::read_to_string(&p).unwrap();
        let lines: Vec<&str> = text.lines().collect();
        assert_eq!(read_checkpoint(&p).unwrap().unwrap().records, 3);

        // Remove a valid suffix: the chain alone still verifies.
        std::fs::write(&p, format!("{}\n{}\n", lines[0], lines[1])).unwrap();
        assert!(matches!(
            verify(&p),
            Err(VerifyError::Truncated {
                expected: 3,
                found: 2
            })
        ));
        // A truncated log refuses further appends.
        assert!(AuditLog::open(&p).is_err());

        // Deleting the whole log is detected too.
        std::fs::remove_file(&p).unwrap();
        assert!(matches!(verify(&p), Err(VerifyError::Truncated { .. })));

        // A log longer than its checkpoint (crash before the rename) is valid.
        std::fs::write(&p, &text).unwrap();
        write_checkpoint(
            &p,
            &Checkpoint {
                records: 2,
                last_hash: serde_json::from_str::<AuditRecord>(lines[1]).unwrap().hash,
            },
        )
        .unwrap();
        assert_eq!(verify(&p).unwrap().records, 3);

        // A rewritten log that matches the length but not the hash fails.
        write_checkpoint(
            &p,
            &Checkpoint {
                records: 2,
                last_hash: GENESIS.into(),
            },
        )
        .unwrap();
        assert!(matches!(
            verify(&p),
            Err(VerifyError::CheckpointMismatch { seq: 1 })
        ));
        let _ = std::fs::remove_file(checkpoint_path(&p));
        let _ = std::fs::remove_file(p);
    }
}
