//! Gestión del pool `SQLx` PostgreSQL/PostGIS, migraciones y verificación de salud (RF-01, RF-17).

use std::time::Duration;

use sqlx::postgres::PgPoolOptions;
use sqlx::PgPool;
use thiserror::Error;

use crate::config::AppConfig;

/// Máximo de conexiones simultáneas por defecto en el pool `SQLx`.
pub const DEFAULT_DB_MAX_CONNECTIONS: u32 = 20;
/// Timeout por defecto para adquirir una conexión del pool (segundos).
pub const DEFAULT_DB_ACQUIRE_TIMEOUT_SECS: u64 = 5;
/// Tiempo máximo de inactividad antes de reciclar una conexión del pool (segundos).
pub const DEFAULT_DB_IDLE_TIMEOUT_SECS: u64 = 300;
/// Timeout máximo permitido para el chequeo de salud `SELECT 1` (segundos).
pub const HEALTH_CHECK_TIMEOUT_SECS: u64 = 2;

/// Parámetros de configuración del pool de conexiones PostgreSQL.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DbPoolConfig {
    /// Número máximo de conexiones activas en el pool.
    pub max_connections: u32,
    /// Timeout para adquirir una conexión antes de fallar.
    pub acquire_timeout: Duration,
    /// Tiempo de inactividad tras el cual una conexión ociosa se cierra.
    pub idle_timeout: Duration,
}

impl Default for DbPoolConfig {
    fn default() -> Self {
        Self {
            max_connections: DEFAULT_DB_MAX_CONNECTIONS,
            acquire_timeout: Duration::from_secs(DEFAULT_DB_ACQUIRE_TIMEOUT_SECS),
            idle_timeout: Duration::from_secs(DEFAULT_DB_IDLE_TIMEOUT_SECS),
        }
    }
}

/// Errores de conectividad, migración y verificación de salud en PostgreSQL/PostGIS.
#[derive(Debug, Error)]
pub enum DbError {
    /// Fallo al abrir el pool de conexiones hacia PostgreSQL/PostGIS.
    #[error("failed to connect to PostgreSQL pool: {0}")]
    PoolConnect(#[source] sqlx::Error),

    /// Fallo al ejecutar las migraciones embebidas en `backend/migrations/`.
    #[error("failed to apply database migrations: {0}")]
    Migration(#[from] sqlx::migrate::MigrateError),

    /// Fallo al ejecutar `SELECT 1` durante la verificación de salud.
    #[error("database health check query failed: {0}")]
    HealthCheckQuery(#[source] sqlx::Error),

    /// La verificación de salud excedió el timeout configurado.
    #[error("database health check timed out after {timeout_secs}s")]
    HealthCheckTimeout {
        /// Timeout aplicado en segundos.
        timeout_secs: u64,
    },
}

/// Crea un [`PgPool`] configurado con los parámetros por defecto a partir de [`AppConfig`].
pub async fn create_pool(config: &AppConfig) -> Result<PgPool, DbError> {
    create_pool_with_options(&config.database_url, DbPoolConfig::default()).await
}

/// Crea un [`PgPool`] usando una URL de conexión y opciones explícitas de pool.
pub async fn create_pool_with_options(
    database_url: &str,
    options: DbPoolConfig,
) -> Result<PgPool, DbError> {
    PgPoolOptions::new()
        .max_connections(options.max_connections)
        .acquire_timeout(options.acquire_timeout)
        .idle_timeout(Some(options.idle_timeout))
        .connect(database_url)
        .await
        .map_err(DbError::PoolConnect)
}

/// Ejecuta todas las migraciones SQL embebidas en `backend/migrations/` de forma idempotente.
pub async fn run_migrations(pool: &PgPool) -> Result<(), DbError> {
    sqlx::migrate!("./migrations").run(pool).await?;
    Ok(())
}

/// Verifica la conectividad con PostgreSQL/PostGIS ejecutando `SELECT 1` con timeout de 2 segundos.
pub async fn check_db_health(pool: &PgPool) -> Result<(), DbError> {
    check_db_health_with_timeout(pool, Duration::from_secs(HEALTH_CHECK_TIMEOUT_SECS)).await
}

/// Verifica la conectividad con PostgreSQL/PostGIS ejecutando `SELECT 1` con un timeout explícito.
pub async fn check_db_health_with_timeout(pool: &PgPool, timeout: Duration) -> Result<(), DbError> {
    let query_future = sqlx::query_scalar::<_, i32>("SELECT 1").fetch_one(pool);
    match tokio::time::timeout(timeout, query_future).await {
        Ok(Ok(_)) => Ok(()),
        Ok(Err(err)) => Err(DbError::HealthCheckQuery(err)),
        Err(_) => Err(DbError::HealthCheckTimeout {
            timeout_secs: timeout.as_secs(),
        }),
    }
}
