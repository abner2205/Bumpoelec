use std::net::SocketAddr;
use std::time::Duration;

use anyhow::Context;
use bumpoelec_backend::api::{build_router, AppState};
use bumpoelec_backend::config::AppConfig;
use bumpoelec_backend::infrastructure::crypto::HmacDeviceHasher;
use bumpoelec_backend::infrastructure::db::{create_pool, run_migrations};
use bumpoelec_backend::infrastructure::ttl_job::spawn_ttl_worker;
use bumpoelec_backend::init_tracing;
use tokio::net::TcpListener;
use tokio::sync::watch;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let _ = dotenvy::dotenv();
    init_tracing();

    let config = AppConfig::from_env()
        .context("failed to load backend configuration (see infra/.env.example)")?;
    let bind_addr = config.bind_address();
    let ttl_job_interval = Duration::from_secs(config.ttl_job_interval_secs);

    let device_hasher = HmacDeviceHasher::new(&config.device_hash_salt)
        .context("failed to initialize HMAC device hasher")?;

    tracing::info!(?config, %bind_addr, "starting bumpoelec-backend");

    let pool = create_pool(&config)
        .await
        .context("failed to establish PostgreSQL/PostGIS connection pool")?;

    run_migrations(&pool)
        .await
        .context("failed to run SQLx database migrations")?;

    let state = AppState::new(pool.clone(), config, device_hasher);
    let (shutdown_tx, shutdown_rx) = watch::channel(false);
    let ttl_worker_handle =
        spawn_ttl_worker(state.ttl_service.clone(), ttl_job_interval, shutdown_rx);

    let router = build_router(state);

    let listener = TcpListener::bind(&bind_addr)
        .await
        .with_context(|| format!("failed to bind TCP listener on {bind_addr}"))?;

    let shutdown_tx_for_server = shutdown_tx.clone();
    let serve_result = axum::serve(
        listener,
        router.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(async move {
        shutdown_signal().await;
        let _ = shutdown_tx_for_server.send(true);
    })
    .await
    .context("HTTP server terminated with error");

    // Garantiza detención limpia del worker TTL incluso si el servidor terminó con error.
    let _ = shutdown_tx.send(true);
    if let Err(err) = ttl_worker_handle.await {
        tracing::warn!(%err, "TTL worker join handle terminated with error");
    }

    pool.close().await;
    serve_result
}

async fn shutdown_signal() {
    if let Err(err) = tokio::signal::ctrl_c().await {
        tracing::warn!(%err, "failed to install Ctrl+C signal handler");
    }
    tracing::info!("shutdown signal received");
}
