use anyhow::{Context, Result};
use cerynthd::operations::discovery::{describe_operation, list_operations};
use cerynthd::operations::executor::Executor;
use cerynthd::operations::persistence::OperationStateStore;
use cerynthd::operations::recovery;
use cerynthd::operations::registry::OperationRegistry;
use cerynthd::storage::StorageService;
use std::path::{Path, PathBuf};
use uuid::Uuid;

// One flat dispatch over the CLI commands; splitting it would only move the match.
#[allow(clippy::too_many_lines)]
fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let cmd = args.next().unwrap_or_else(|| "help".to_string());
    let state_path = std::env::var_os("CERYNTH_OPS_STATE").map_or_else(
        || PathBuf::from("/tmp/cerynth-ops-state.json"),
        PathBuf::from,
    );
    let storage_root = std::env::var_os("CERYNTH_STORAGE_ROOT")
        .map_or_else(|| PathBuf::from("/tmp/cerynth-storage"), PathBuf::from);

    let mut registry = OperationRegistry::new();
    for op in builtin_operations() {
        registry.register(op)?;
    }

    let mut store = if state_path.exists() {
        match OperationStateStore::load(state_path.clone()) {
            Ok(s) => s,
            Err(e) => {
                eprintln!(
                    "warning: failed to load ops state {}: {e}; starting fresh",
                    state_path.display()
                );
                OperationStateStore::with_path(state_path.clone())
            }
        }
    } else {
        OperationStateStore::with_path(state_path.clone())
    };
    let report = recovery::recover(&mut store, &registry)?;
    let mut executor = Executor::new(registry, store);
    if !report.interrupted.is_empty() || !report.resumable.is_empty() {
        eprintln!(
            "recovery: interrupted={} resumable={} terminal_preserved={}",
            report.interrupted.len(),
            report.resumable.len(),
            report.terminal_preserved
        );
    }

    match cmd.as_str() {
        "list" => {
            let resp = list_operations(executor.registry());
            println!("{}", serde_json::to_string_pretty(&resp)?);
        }
        "describe" => {
            let id = args
                .next()
                .context("usage: cerynth-ops describe <operation-id>")?;
            let op = describe_operation(executor.registry(), &id)
                .map_err(|e| anyhow::anyhow!(e.to_string()))?;
            println!("{}", serde_json::to_string_pretty(&op)?);
        }
        "execute" => {
            let id = args
                .next()
                .context("usage: cerynth-ops execute <operation-id> <json-input>")?;
            let input_raw = args.next().unwrap_or_else(|| "{}".to_string());
            let input: serde_json::Value =
                serde_json::from_str(&input_raw).context("input must be JSON")?;
            let handler = handler_for(&id, &storage_root);
            let instance = executor
                .start(&id, input, nix::unistd::Uid::current().is_root(), None)
                .map_err(|e| anyhow::anyhow!(e.to_string()))?;
            match handler {
                Some(h) => {
                    let out = executor
                        .execute(instance, h.as_ref())
                        .map_err(|e| anyhow::anyhow!(e.to_string()))?;
                    println!(
                        "{}",
                        serde_json::to_string_pretty(
                            &serde_json::json!({"instance_id": instance, "state": "completed", "output": out})
                        )?
                    );
                }
                None => {
                    println!(
                        "{}",
                        serde_json::to_string_pretty(
                            &serde_json::json!({"instance_id": instance, "state": "running", "note": "no built-in handler; execution tracked"})
                        )?
                    );
                }
            }
        }
        "status" => {
            let id = args
                .next()
                .context("usage: cerynth-ops status <instance-id>")?;
            let uuid = Uuid::parse_str(&id).context("invalid instance id")?;
            let record = executor.store().get(uuid).context("unknown instance")?;
            println!("{}", serde_json::to_string_pretty(record)?);
        }
        "resume" => {
            let id = args
                .next()
                .context("usage: cerynth-ops resume <instance-id>")?;
            let uuid = Uuid::parse_str(&id).context("invalid instance id")?;
            let op_id = executor
                .store()
                .get(uuid)
                .context("unknown instance")?
                .operation_id
                .clone();
            let handler = handler_for(&op_id, &storage_root).context("no handler for operation")?;
            let out = executor
                .resume(uuid, handler.as_ref())
                .map_err(|e| anyhow::anyhow!(e.to_string()))?;
            println!(
                "{}",
                serde_json::to_string_pretty(
                    &serde_json::json!({"instance_id": uuid, "state": "completed", "output": out})
                )?
            );
        }
        "cancel" => {
            let id = args
                .next()
                .context("usage: cerynth-ops cancel <instance-id>")?;
            let uuid = Uuid::parse_str(&id).context("invalid instance id")?;
            executor
                .cancel(uuid)
                .map_err(|e| anyhow::anyhow!(e.to_string()))?;
            println!(
                "{}",
                serde_json::to_string_pretty(
                    &serde_json::json!({"instance_id": uuid, "state": "cancelled"})
                )?
            );
        }
        "recover" => {
            println!(
                "{}",
                serde_json::to_string_pretty(
                    &serde_json::json!({"interrupted": report.interrupted, "resumable": report.resumable, "terminal_preserved": report.terminal_preserved})
                )?
            );
        }
        _ => {
            eprintln!("usage: cerynth-ops <list|describe|execute|status|resume|cancel|recover>");
            std::process::exit(2);
        }
    }
    Ok(())
}

fn builtin_operations() -> Vec<cerynthd::operations::registry::Operation> {
    use cerynthd::operations::registry::Operation;
    vec![
        Operation::new(
            "storage.map_worktree",
            "Map worktree to volume",
            "Validate worktree and map it to a managed volume",
            false,
            true,
        ),
        Operation::new(
            "storage.unmount_worktree",
            "Unmount worktree volume",
            "Unmount a mapped worktree volume",
            false,
            true,
        ),
        Operation::new(
            "storage.list_volumes",
            "List volumes",
            "List managed volume mappings",
            false,
            false,
        ),
        Operation::new(
            "storage.recover",
            "Recover storage mounts",
            "Recover stale mounts after interruption",
            false,
            true,
        ),
        Operation::new(
            "resources.snapshot",
            "Resource snapshot",
            "Collect machine-wide kernel resource accounting snapshot",
            false,
            false,
        ),
        Operation::new(
            "resources.list_registrations",
            "List registrations",
            "List registered agent workloads",
            false,
            false,
        ),
    ]
}

fn handler_for(
    id: &str,
    storage_root: &Path,
) -> Option<Box<dyn cerynthd::operations::executor::ExecutionHandler>> {
    match id {
        "storage.map_worktree" => Some(Box::new(StorageMapHandler {
            root: storage_root.to_path_buf(),
        })),
        "storage.unmount_worktree" => Some(Box::new(StorageUnmountHandler {
            root: storage_root.to_path_buf(),
        })),
        "storage.list_volumes" => Some(Box::new(StorageListHandler {
            root: storage_root.to_path_buf(),
        })),
        "storage.recover" => Some(Box::new(StorageRecoverHandler {
            root: storage_root.to_path_buf(),
        })),
        "resources.snapshot" => Some(Box::new(ResourcesSnapshotHandler)),
        "resources.list_registrations" => Some(Box::new(ResourcesListHandler)),
        _ => None,
    }
}

struct StorageMapHandler {
    root: PathBuf,
}
impl cerynthd::operations::executor::ExecutionHandler for StorageMapHandler {
    fn execute(&self, input: &serde_json::Value) -> std::result::Result<serde_json::Value, String> {
        let worktree = input
            .get("worktree")
            .and_then(|v| v.as_str())
            .ok_or("missing worktree")?;
        let image_bytes = input
            .get("image_bytes")
            .and_then(serde_json::Value::as_u64)
            .unwrap_or(64 * 1024 * 1024);
        let subtree_max = input
            .get("subtree_bytes_max")
            .and_then(serde_json::Value::as_u64)
            .unwrap_or(image_bytes);
        let persistent = input
            .get("persistent")
            .and_then(serde_json::Value::as_bool)
            .unwrap_or(true);
        let permitted = input
            .get("permitted_root")
            .and_then(|v| v.as_str())
            .map_or_else(|| PathBuf::from("/"), PathBuf::from);
        let svc =
            StorageService::new(self.root.clone(), vec![permitted]).map_err(|e| e.to_string())?;
        let result = svc
            .map_worktree(
                std::path::Path::new(worktree),
                image_bytes,
                subtree_max,
                persistent,
            )
            .map_err(|e| e.to_string())?;
        serde_json::to_value(result).map_err(|e| e.to_string())
    }
}

struct StorageUnmountHandler {
    root: PathBuf,
}
impl cerynthd::operations::executor::ExecutionHandler for StorageUnmountHandler {
    fn execute(&self, input: &serde_json::Value) -> std::result::Result<serde_json::Value, String> {
        let worktree = input
            .get("worktree")
            .and_then(|v| v.as_str())
            .ok_or("missing worktree")?;
        let permitted = input
            .get("permitted_root")
            .and_then(|v| v.as_str())
            .map_or_else(|| PathBuf::from("/"), PathBuf::from);
        let svc =
            StorageService::new(self.root.clone(), vec![permitted]).map_err(|e| e.to_string())?;
        let result = svc
            .unmount_worktree(std::path::Path::new(worktree))
            .map_err(|e| e.to_string())?;
        serde_json::to_value(result).map_err(|e| e.to_string())
    }
}

struct StorageListHandler {
    root: PathBuf,
}
impl cerynthd::operations::executor::ExecutionHandler for StorageListHandler {
    fn execute(
        &self,
        _input: &serde_json::Value,
    ) -> std::result::Result<serde_json::Value, String> {
        let svc = StorageService::new(self.root.clone(), vec![PathBuf::from("/")])
            .map_err(|e| e.to_string())?;
        let list = svc.list().unwrap_or_default();
        serde_json::to_value(list).map_err(|e| e.to_string())
    }
}

struct StorageRecoverHandler {
    root: PathBuf,
}
impl cerynthd::operations::executor::ExecutionHandler for StorageRecoverHandler {
    fn execute(
        &self,
        _input: &serde_json::Value,
    ) -> std::result::Result<serde_json::Value, String> {
        let svc = StorageService::new(self.root.clone(), vec![PathBuf::from("/")])
            .map_err(|e| e.to_string())?;
        let recovered = svc.recover().map_err(|e| e.to_string())?;
        Ok(serde_json::json!({"recovered": recovered}))
    }
}

struct ResourcesSnapshotHandler;
impl cerynthd::operations::executor::ExecutionHandler for ResourcesSnapshotHandler {
    fn execute(
        &self,
        _input: &serde_json::Value,
    ) -> std::result::Result<serde_json::Value, String> {
        let svc = cerynthd::resources::accounting::AccountingService::new(
            cerynthd::resources::registration::RegistrationStore::new(),
        );
        let snap = svc.snapshot().map_err(|e| e.to_string())?;
        serde_json::to_value(snap).map_err(|e| e.to_string())
    }
}

struct ResourcesListHandler;
impl cerynthd::operations::executor::ExecutionHandler for ResourcesListHandler {
    fn execute(
        &self,
        _input: &serde_json::Value,
    ) -> std::result::Result<serde_json::Value, String> {
        let svc = cerynthd::resources::accounting::AccountingService::new(
            cerynthd::resources::registration::RegistrationStore::new(),
        );
        let list = svc.registrations().list();
        serde_json::to_value(list).map_err(|e| e.to_string())
    }
}
