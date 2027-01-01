//! High-level worktree-to-volume service.
//!
//! Orchestrates validation, volume creation, mounting, unmounting, and
//! crash recovery for agent worktrees.

use anyhow::{Context, Result, ensure};
use std::path::{Path, PathBuf};
use uuid::Uuid;

use crate::storage::mount::{MountManager, MountState};
use crate::storage::validation::WorktreeValidator;
use crate::storage::volume::{VolumeManager, VolumeRecord, VolumeStatus};
use crate::storage::worktree::{DiscoveredWorktree, WorktreeDiscovery};

/// Outcome of mapping a worktree.
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct MapResult {
    pub volume: VolumeRecord,
    pub mount_state: MountStateName,
    pub formatted: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MountStateName {
    Unmounted,
    Mounted,
    Stale,
}

impl From<MountState> for MountStateName {
    fn from(value: MountState) -> Self {
        match value {
            MountState::Unmounted => Self::Unmounted,
            MountState::Mounted => Self::Mounted,
            MountState::Stale => Self::Stale,
        }
    }
}

/// Manages the full worktree-to-volume lifecycle.
#[derive(Debug, Clone)]
pub struct StorageService {
    root: PathBuf,
    discovery: WorktreeDiscovery,
    validator: WorktreeValidator,
}

impl StorageService {
    /// Create a service rooted at `root` and permitting worktrees under `permitted_roots`.
    ///
    /// # Errors
    ///
    /// Returns an error if the permitted roots cannot be resolved.
    pub fn new(root: PathBuf, permitted_roots: Vec<PathBuf>) -> Result<Self> {
        let uid = nix::unistd::Uid::current().as_raw();
        let discovery = WorktreeDiscovery::new(permitted_roots.clone())?;
        let validator =
            WorktreeValidator::new(permitted_roots.into_iter().map(|p| (p, uid)).collect())?;
        Ok(Self {
            root,
            discovery,
            validator,
        })
    }

    /// Initialize the volume authority if needed.
    ///
    /// # Errors
    ///
    /// Returns an error if the volume journal cannot be read or created.
    pub fn ensure_initialized(&self, capacity_bytes: u64) -> Result<()> {
        let journal = self.root.join("volumes.json");
        if journal.exists() {
            let _ = VolumeManager::load(&self.root)?;
            return Ok(());
        }
        VolumeManager::init(&self.root, capacity_bytes)?;
        Ok(())
    }

    fn volumes(&self) -> Result<VolumeManager> {
        VolumeManager::load(&self.root)
    }

    fn mounts(&self) -> MountManager {
        MountManager::new(&self.root)
    }

    /// Validate and discover a worktree.
    ///
    /// # Errors
    ///
    /// Returns an error if the path is not a permitted, valid worktree.
    pub fn discover_worktree(&self, path: &Path) -> Result<DiscoveredWorktree> {
        let discovered = self.discovery.discover(path)?;
        self.validator.validate_path(&discovered.resolved_path)?;
        Ok(discovered)
    }

    /// Map a worktree to a managed volume. Creates the volume if missing.
    ///
    /// # Errors
    ///
    /// Returns an error if the worktree is invalid or the volume cannot be created or mounted.
    pub fn map_worktree(
        &self,
        worktree_path: &Path,
        image_bytes: u64,
        subtree_bytes_max: u64,
        persistence_enabled: bool,
    ) -> Result<MapResult> {
        let worktree = self.discover_worktree(worktree_path)?;
        self.ensure_initialized(subtree_bytes_max.max(16 * 1024 * 1024))?;
        let mut volumes = self.volumes()?;

        let mut record =
            if let Some(existing) = volumes.find_by_worktree(&worktree.resolved_path)? {
                existing
            } else {
                let id = stable_volume_id(&worktree.resolved_path);
                volumes.create_volume(
                    id,
                    &worktree,
                    image_bytes,
                    subtree_bytes_max,
                    persistence_enabled,
                )?
            };

        let mounts = self.mounts();
        let mount_path = mounts.mount_path(&record.volume_id);
        let image_path = mounts.image_path(&record.volume_id);

        let mut formatted = false;
        if record.status == VolumeStatus::Preparing {
            format_image(&image_path, image_bytes)?;
            formatted = true;
            record = volumes.mark_ready(record.volume_id)?;
        }

        // Ensure mountpoint exists and is private.
        std::fs::create_dir_all(&mount_path)
            .with_context(|| format!("failed to create mount point {}", mount_path.display()))?;

        // Mount the backing image when fuse2fs is available; otherwise bind-mount the
        // worktree directory itself as a managed mapping (no fixed-size quota in that mode).
        let mount_state = if MountManager::is_mounted(&mount_path) {
            MountState::Mounted
        } else {
            match mounts.mount_volume(&record.volume_id, image_bytes) {
                Ok(state) => state,
                Err(fuse_err) => {
                    // Fallback: bind-mount the worktree into the managed mountpoint.
                    match bind_mount(&worktree.resolved_path, &mount_path) {
                        Ok(()) => MountState::Mounted,
                        Err(bind_err) => {
                            // Record remains Ready (formatted, tracked, ownership known) but unmounted.
                            // This is expected in unprivileged environments.
                            eprintln!(
                                "warning: volume {} created but not mounted (fuse: {fuse_err}; bind: {bind_err})",
                                record.volume_id
                            );
                            MountState::Unmounted
                        }
                    }
                }
            }
        };

        if record.status == VolumeStatus::Ready && mount_state == MountState::Mounted {
            record = volumes.mark_mounted(record.volume_id)?;
        }

        Ok(MapResult {
            volume: record,
            mount_state: mount_state.into(),
            formatted,
        })
    }

    /// Unmount a mapped worktree volume.
    ///
    /// # Errors
    ///
    /// Returns an error if the worktree is invalid, has no volume, or cannot be unmounted.
    pub fn unmount_worktree(&self, worktree_path: &Path) -> Result<VolumeRecord> {
        let worktree = self.discover_worktree(worktree_path)?;
        let mut volumes = self.volumes()?;
        let record = volumes
            .find_by_worktree(&worktree.resolved_path)?
            .context("no volume mapped for worktree")?;
        let mounts = self.mounts();
        let mount_path = mounts.mount_path(&record.volume_id);
        if MountManager::is_mounted(&mount_path) {
            unmount_path(&mount_path)?;
        }
        if record.status == VolumeStatus::Mounted {
            return volumes.mark_unmounted(record.volume_id);
        }
        Ok(record)
    }

    /// Unmount and remove a volume mapping.
    ///
    /// # Errors
    ///
    /// Returns an error if unmounting fails or the mapping cannot be removed.
    pub fn remove_worktree(&self, worktree_path: &Path) -> Result<VolumeRecord> {
        let record = self.unmount_worktree(worktree_path)?;
        let mut volumes = self.volumes()?;
        if record.status != VolumeStatus::Removing {
            let _ = volumes.mark_removing(record.volume_id);
        }
        volumes.remove_volume(record.volume_id)
    }

    /// Recover stale mounts after interruption.
    ///
    /// # Errors
    ///
    /// Returns an error if stale mounts cannot be scanned.
    pub fn recover(&self) -> Result<Vec<Uuid>> {
        let mounts = self.mounts();
        let recovered = mounts.recover_stale_mounts()?;
        if let Ok(mut volumes) = self.volumes() {
            for id in &recovered {
                if let Ok(record) = volumes.get_volume(*id)
                    && record.status == VolumeStatus::Mounted
                {
                    let _ = volumes.mark_unmounted(*id);
                }
            }
        }
        Ok(recovered)
    }

    /// List known volume mappings.
    ///
    /// # Errors
    ///
    /// Returns an error if the volume journal cannot be read.
    pub fn list(&self) -> Result<Vec<VolumeRecord>> {
        self.volumes()?.list_volumes()
    }
}

fn stable_volume_id(worktree: &Path) -> Uuid {
    // Deterministic ID so the same worktree maps to the same volume.
    Uuid::new_v5(&Uuid::NAMESPACE_URL, worktree.to_string_lossy().as_bytes())
}

fn format_image(image: &Path, _image_bytes: u64) -> Result<()> {
    let status = std::process::Command::new("mkfs.ext4")
        .arg("-F")
        .arg("-q")
        .arg(image)
        .status()
        .context("failed to execute mkfs.ext4")?;
    ensure!(status.success(), "mkfs.ext4 failed with status {status}");
    Ok(())
}

fn bind_mount(source: &Path, target: &Path) -> Result<()> {
    let status = std::process::Command::new("mount")
        .arg("--bind")
        .arg(source)
        .arg(target)
        .status()
        .context("failed to execute mount --bind")?;
    ensure!(status.success(), "mount --bind failed with status {status}");
    Ok(())
}

fn unmount_path(path: &Path) -> Result<()> {
    // Try fusermount first (for FUSE mounts), then umount.
    let fuse = std::process::Command::new("fusermount3")
        .arg("-u")
        .arg(path)
        .status();
    if matches!(fuse, Ok(s) if s.success()) {
        return Ok(());
    }
    let status = std::process::Command::new("umount")
        .arg(path)
        .status()
        .context("failed to execute umount")?;
    ensure!(status.success(), "umount failed with status {status}");
    Ok(())
}
