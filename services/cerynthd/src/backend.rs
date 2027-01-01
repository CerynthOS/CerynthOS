use std::sync::Arc;

use tokio::sync::Mutex;

use cerynth_ipc::{AdaptationMode, Profile, SchedulerStatus};

/// Shared backend type used by the daemon.
pub type SharedBackend = Arc<Mutex<Box<dyn Backend + Send + Sync>>>;

/// Every scheduler backend (Mock, SCX, etc.) must implement this.
pub trait Backend {
    /// Current scheduler state.
    ///
    /// # Errors
    ///
    /// Returns an error if the backend cannot read the scheduler's state.
    fn status(&mut self) -> Result<SchedulerStatus, String>;

    /// The active scheduling profile.
    ///
    /// # Errors
    ///
    /// Returns an error if the profile cannot be determined.
    fn get_profile(&self) -> Result<Profile, String>;

    /// Switch to `profile`.
    ///
    /// # Errors
    ///
    /// Returns an error if the backend refuses or fails the switch.
    fn set_profile(&mut self, profile: Profile) -> Result<(), String>;

    /// The current adaptation mode.
    ///
    /// # Errors
    ///
    /// Returns an error if the mode cannot be read.
    fn get_adaptation_mode(&self) -> Result<AdaptationMode, String>;

    /// Change the adaptation mode.
    ///
    /// # Errors
    ///
    /// Returns an error if the mode cannot be applied.
    fn set_adaptation_mode(&mut self, mode: AdaptationMode) -> Result<(), String>;

    /// Pause automatic profile adaptation.
    ///
    /// # Errors
    ///
    /// Returns an error if adaptation cannot be paused.
    fn pause_adaptation(&mut self) -> Result<(), String>;

    /// Resume automatic profile adaptation.
    ///
    /// # Errors
    ///
    /// Returns an error if adaptation cannot be resumed.
    fn resume_adaptation(&mut self) -> Result<(), String>;

    /// Start the scheduler.
    ///
    /// # Errors
    ///
    /// Returns an error if the scheduler does not start.
    fn start(&mut self) -> Result<(), String>;

    /// Stop the scheduler and return to the kernel default.
    ///
    /// # Errors
    ///
    /// Returns an error if the scheduler cannot be stopped cleanly.
    fn stop(&mut self) -> Result<(), String>;

    /// Stop and start the scheduler.
    ///
    /// # Errors
    ///
    /// Returns an error if either step fails.
    fn restart(&mut self) -> Result<(), String>;

    /// Verifies the scheduler is healthy after a profile switch.
    ///
    /// Returns `Ok(())` if the scheduler is healthy (process alive, `sched_ext` active,
    /// heartbeat fresh, and profile matches). Returns `Err` with a reason if unhealthy.
    ///
    /// # Errors
    ///
    /// Returns an error with the reason when the scheduler is not healthy.
    fn verify_post_switch_health(&mut self, expected_profile: Profile) -> Result<(), String>;

    /// Attempts a full rollback to a previous known-good profile.
    ///
    /// This stops the current scheduler, then attempts to start the previous good profile.
    /// Returns `RollbackResult` indicating success or failure.
    fn rollback(&mut self, previous_good_profile: Profile) -> crate::backends::RollbackResult;
}
