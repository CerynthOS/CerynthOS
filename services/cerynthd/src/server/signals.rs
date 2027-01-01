use tokio::signal;

/// A future that resolves on SIGTERM or SIGINT.
///
/// # Errors
///
/// Returns an error if the signal handlers cannot be installed.
pub fn wait_for_shutdown() -> std::io::Result<impl std::future::Future<Output = std::io::Result<()>>>
{
    let mut terminate = signal::unix::signal(signal::unix::SignalKind::terminate())?;
    Ok(async move {
        tokio::select! {
            result = signal::ctrl_c() => result?,
            _ = terminate.recv() => {},
        }

        println!("\nShutdown signal received.");

        Ok(())
    })
}
