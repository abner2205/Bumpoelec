//! Servicio de aplicación para materialización periódica de expiraciones TTL de 12 h (RF-09).

use std::fmt;
use std::sync::Arc;

use crate::application::ports::{
    ApplicationError, Clock, StateInvalidator, TtlExpirationRepository,
};

/// Tamaño de lote por defecto para el barrido periódico de celdas H3 Res 8 vencidas.
pub const DEFAULT_TTL_BATCH_SIZE: u32 = 500;

/// Caso de uso invocado por el worker periódico de Tokio para expirar celdas vencidas en lotes.
#[derive(Clone)]
pub struct TtlService {
    clock: Arc<dyn Clock>,
    repository: Arc<dyn TtlExpirationRepository>,
    invalidator: Arc<dyn StateInvalidator>,
    batch_size: u32,
}

impl TtlService {
    /// Crea un [`TtlService`] con el tamaño de lote por defecto (`500` celdas por iteración).
    pub fn new(
        clock: Arc<dyn Clock>,
        repository: Arc<dyn TtlExpirationRepository>,
        invalidator: Arc<dyn StateInvalidator>,
    ) -> Self {
        Self::with_batch_size(clock, repository, invalidator, DEFAULT_TTL_BATCH_SIZE)
    }

    /// Crea un [`TtlService`] con un tamaño de lote configurable (mínimo `1`).
    pub fn with_batch_size(
        clock: Arc<dyn Clock>,
        repository: Arc<dyn TtlExpirationRepository>,
        invalidator: Arc<dyn StateInvalidator>,
        batch_size: u32,
    ) -> Self {
        Self {
            clock,
            repository,
            invalidator,
            batch_size: batch_size.max(1),
        }
    }

    /// Ejecuta un lote de expiración TTL usando el reloj del servidor e invalida la caché del mapa
    /// únicamente cuando se materializó al menos una transición (`expired > 0`).
    pub async fn run_once(&self) -> Result<u64, ApplicationError> {
        let now = self.clock.now();
        let expired = self.repository.expire_batch(now, self.batch_size).await?;
        if expired > 0 {
            self.invalidator.invalidate_map_state();
        }
        Ok(expired)
    }
}

impl fmt::Debug for TtlService {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TtlService")
            .field("batch_size", &self.batch_size)
            .finish_non_exhaustive()
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Mutex;

    use chrono::{DateTime, TimeZone, Utc};

    use super::*;
    use crate::application::ports::BoxFuture;

    struct FixedClock(DateTime<Utc>);

    impl Clock for FixedClock {
        fn now(&self) -> DateTime<Utc> {
            self.0
        }
    }

    struct StubTtlRepo {
        result: Mutex<Option<Result<u64, ApplicationError>>>,
        calls: Mutex<Vec<(DateTime<Utc>, u32)>>,
    }

    impl StubTtlRepo {
        fn returning(res: Result<u64, ApplicationError>) -> Self {
            Self {
                result: Mutex::new(Some(res)),
                calls: Mutex::new(Vec::new()),
            }
        }
    }

    impl TtlExpirationRepository for StubTtlRepo {
        fn expire_batch(
            &self,
            now: DateTime<Utc>,
            limit: u32,
        ) -> BoxFuture<'_, Result<u64, ApplicationError>> {
            self.calls.lock().expect("mutex").push((now, limit));
            let res = self
                .result
                .lock()
                .expect("mutex")
                .take()
                .expect("configured result");
            Box::pin(async move { res })
        }
    }

    struct CountingInvalidator(AtomicUsize);

    impl CountingInvalidator {
        fn new() -> Self {
            Self(AtomicUsize::new(0))
        }

        fn count(&self) -> usize {
            self.0.load(Ordering::SeqCst)
        }
    }

    impl StateInvalidator for CountingInvalidator {
        fn invalidate_map_state(&self) {
            self.0.fetch_add(1, Ordering::SeqCst);
        }
    }

    fn sample_now() -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 6, 15, 22, 0, 0)
            .single()
            .expect("valid timestamp")
    }

    #[tokio::test]
    async fn run_once_invalidates_map_state_when_cells_expire() {
        let now = sample_now();
        let repo = Arc::new(StubTtlRepo::returning(Ok(7)));
        let invalidator = Arc::new(CountingInvalidator::new());
        let service = TtlService::new(Arc::new(FixedClock(now)), repo.clone(), invalidator.clone());

        let expired = service.run_once().await.expect("run_once should succeed");
        assert_eq!(expired, 7);
        assert_eq!(invalidator.count(), 1);
        assert_eq!(
            *repo.calls.lock().expect("mutex"),
            vec![(now, DEFAULT_TTL_BATCH_SIZE)]
        );
    }

    #[tokio::test]
    async fn run_once_does_not_invalidate_when_zero_cells_expired() {
        let now = sample_now();
        let repo = Arc::new(StubTtlRepo::returning(Ok(0)));
        let invalidator = Arc::new(CountingInvalidator::new());
        let service = TtlService::with_batch_size(
            Arc::new(FixedClock(now)),
            repo.clone(),
            invalidator.clone(),
            125,
        );

        let expired = service.run_once().await.expect("run_once should succeed");
        assert_eq!(expired, 0);
        assert_eq!(invalidator.count(), 0);
        assert_eq!(*repo.calls.lock().expect("mutex"), vec![(now, 125)]);
    }

    #[tokio::test]
    async fn run_once_propagates_errors_without_invalidating() {
        let now = sample_now();
        let repo = Arc::new(StubTtlRepo::returning(Err(ApplicationError::Internal {
            message: "simulated failure".to_owned(),
        })));
        let invalidator = Arc::new(CountingInvalidator::new());
        let service = TtlService::new(Arc::new(FixedClock(now)), repo, invalidator.clone());

        let err = service.run_once().await.expect_err("should propagate");
        assert!(matches!(err, ApplicationError::Internal { .. }));
        assert_eq!(invalidator.count(), 0);
    }
}
