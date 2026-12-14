//! Cerynth daemon library modules.
//!
//! Includes scheduler backend/IPC handlers and experimental owner-side platform APIs
//! (storage, resources, operations). No new privileged IPC is exposed by the platform
//! modules; callers own execution boundaries and authorization.
pub mod backend;
pub mod backends;
pub mod handlers;
pub mod operations;
pub mod paths;
pub mod resources;
pub mod server;
pub mod state;
pub mod storage;
