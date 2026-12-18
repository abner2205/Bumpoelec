//! Repositorio PostgreSQL de expiración TTL por lotes y worker periódico en Tokio (RF-09).

use std::time::Duration as StdDuration;

use chrono::{DateTime, Utc};
use sqlx::PgPool;
use tokio::sync::watch;
use tokio::task::JoinHandle;
use tokio::time::MissedTickBehavior;

use crate::application::ports::{ApplicationError, BoxFuture, TtlExpirationRepository};
use crate::application::ttl_service::TtlService;

/// Adaptador PostgreSQL/PostGIS de [`TtlExpirationRepository`].
///
/// Utiliza el índice parcial `idx_celdas_h3_ttl_activas` junto con `FOR UPDATE SKIP LOCKED`
/// en una transacción corta para materializar celdas vencidas sin bloquear escrituras concurrentes.
#[derive(Debug, Clone)]
pub struct PgTtlExpirationRepository {
    pool: PgPool,
}

impl PgTtlExpirationRepository {
    /// Crea un nuevo repositorio de expiración TTL respaldado por `pool`.
    pub fn new(pool: PgPool) -> Self {
        Self { pool }
    }

    async fn expire_batch_impl(
        &self,
        now: DateTime<Utc>,
        limit: u32,
    ) -> Result<u64, ApplicationError> {
        let effective_limit = i64::from(limit.max(1));

        let mut tx = self
            .pool
            .begin()
            .await
            .map_err(|source| ApplicationError::Storage {
                context: "begin ttl expiration batch transaction",
                source,
            })?;

        sqlx::query("SET LOCAL statement_timeout = '5s'")
            .execute(&mut *tx)
            .await
            .map_err(|source| ApplicationError::Storage {
                context: "set statement_timeout for ttl expiration batch",
                source,
            })?;

        let result = sqlx::query(
            "WITH expired AS ( \
                 SELECT h3_res8 \
                 FROM celdas_h3_estado \
                 WHERE estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                   AND expiracion_ttl_at <= $1 \
                 ORDER BY expiracion_ttl_at ASC \
                 LIMIT $2 \
                 FOR UPDATE SKIP LOCKED \
             ) \
             UPDATE celdas_h3_estado AS c \
             SET estado = 'con_luz', \
                 origen_resolucion = 'ttl_automatico', \
                 ultimo_restablecimiento_at = c.expiracion_ttl_at, \
                 ultima_actualizacion_at = GREATEST(c.expiracion_ttl_at, c.ultima_actualizacion_at), \
                 expiracion_ttl_at = NULL, \
                 reportes_episodio_count = 0, \
                 franja_predominante = NULL, \
                 tiempo_estimado_mediana = NULL, \
                 tiempo_estimado_muestras = 0 \
             FROM expired \
             WHERE c.h3_res8 = expired.h3_res8",
        )
        .bind(now)
        .bind(effective_limit)
        .execute(&mut *tx)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "updating expired celdas_h3_estado batch",
            source,
        })?;

        tx.commit()
            .await
            .map_err(|source| ApplicationError::Storage {
                context: "commit ttl expiration batch transaction",
                source,
            })?;

        Ok(result.rows_affected())
    }
}

impl TtlExpirationRepository for PgTtlExpirationRepository {
    fn expire_batch(
        &self,
        now: DateTime<Utc>,
        limit: u32,
    ) -> BoxFuture<'_, Result<u64, ApplicationError>> {
        Box::pin(self.expire_batch_impl(now, limit))
    }
}

/// Lanza una tarea Tokio periódica que ejecuta [`TtlService::run_once`] cada `interval`
/// y realiza *graceful shutdown* inmediato al recibir señal en `shutdown_rx`.
pub fn spawn_ttl_worker(
    ttl_service: TtlService,
    interval: StdDuration,
    mut shutdown_rx: watch::Receiver<bool>,
) -> JoinHandle<()> {
    let effective_interval = if interval.is_zero() {
        StdDuration::from_millis(1)
    } else {
        interval
    };

    tokio::spawn(async move {
        if *shutdown_rx.borrow() {
            tracing::info!(
                "TTL expiration worker skipped start because shutdown was already requested"
            );
            return;
        }

        let mut ticker = tokio::time::interval(effective_interval);
        ticker.set_missed_tick_behavior(MissedTickBehavior::Delay);

        loop {
            tokio::select! {
                biased;
                changed = shutdown_rx.changed() => {
                    if changed.is_err() || *shutdown_rx.borrow() {
                        tracing::info!("TTL expiration worker stopping cleanly");
                        break;
                    }
                }
                _ = ticker.tick() => {
                    if *shutdown_rx.borrow() {
                        tracing::info!("TTL expiration worker stopping cleanly");
                        break;
                    }
                    match ttl_service.run_once().await {
                        Ok(expired) if expired > 0 => {
                            tracing::info!(
                                expired_cells = expired,
                                "TTL worker materialized expired cells to con_luz"
                            );
                        }
                        Ok(_) => {}
                        Err(err) => {
                            tracing::error!(%err, "TTL worker batch execution failed");
                        }
                    }
                }
            }
        }
    })
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;

    use chrono::TimeZone;

    use super::*;
    use crate::application::ports::{Clock, NoopStateInvalidator};

    struct FixedClock(DateTime<Utc>);

    impl Clock for FixedClock {
        fn now(&self) -> DateTime<Utc> {
            self.0
        }
    }

    struct CountingTtlRepo {
        runs: Arc<AtomicUsize>,
    }

    impl TtlExpirationRepository for CountingTtlRepo {
        fn expire_batch(
            &self,
            _now: DateTime<Utc>,
            _limit: u32,
        ) -> BoxFuture<'_, Result<u64, ApplicationError>> {
            self.runs.fetch_add(1, Ordering::SeqCst);
            Box::pin(async { Ok(0) })
        }
    }

    #[tokio::test]
    async fn spawn_ttl_worker_executes_periodically_and_stops_on_shutdown() {
        let runs = Arc::new(AtomicUsize::new(0));
        let repo = Arc::new(CountingTtlRepo {
            runs: Arc::clone(&runs),
        });
        let clock = Arc::new(FixedClock(
            Utc.with_ymd_and_hms(2026, 6, 15, 22, 0, 0)
                .single()
                .expect("valid timestamp"),
        ));
        let service = TtlService::new(clock, repo, Arc::new(NoopStateInvalidator));

        let (tx, rx) = watch::channel(false);
        let handle = spawn_ttl_worker(service, StdDuration::from_millis(10), rx);

        // Esperamos al menos 2 ejecuciones del worker con timeout acotado.
        tokio::time::timeout(StdDuration::from_secs(2), async {
            while runs.load(Ordering::SeqCst) < 2 {
                tokio::time::sleep(StdDuration::from_millis(5)).await;
            }
        })
        .await
        .expect("worker should execute at least twice");

        tx.send(true).expect("shutdown signal should send");
        tokio::time::timeout(StdDuration::from_secs(2), handle)
            .await
            .expect("worker should exit promptly on shutdown")
            .expect("worker task should not panic");
    }
}
