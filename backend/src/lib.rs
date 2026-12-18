//! Núcleo geoespacial y API REST de Bumpoelec.

pub mod api;
pub mod application;
pub mod config;
pub mod domain;
pub mod infrastructure;

use tracing_subscriber::EnvFilter;

/// Inicializa el subsistema estructurado de trazas (`tracing`).
pub fn init_tracing() {
    let filter = EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info"));
    let _ = tracing_subscriber::fmt()
        .with_env_filter(filter)
        .with_target(false)
        .try_init();
}
