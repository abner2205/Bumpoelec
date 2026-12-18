//! Caso de uso de registro de reportes ciudadanos de caída y restablecimiento eléctrico.
//!
//! Orquesta en orden estricto:
//! 1. Validación pura de dominio (`domain::validation`).
//! 2. Hashing `HMAC-SHA256` de `device_id` fuera de la transacción de BD (`DeviceHasher`).
//! 3. Resolución geográfica a celda H3 Res 8/7 + jerarquía administrativa (`GeoBoundaryResolver`),
//!    descartando inmediatamente las coordenadas GPS exactas del usuario (RF-16).
//! 4. Persistencia atómica con bloqueo por celda, cooldown de 30 min, TTL inmediato y consenso (`ReportRepository`).
//! 5. Notificación de invalidación de caché si hubo cambio de estado o evento activo (`StateInvalidator`).

use std::fmt;
use std::sync::Arc;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

use crate::application::ports::{
    ApplicationError, Clock, DeviceHasher, GeoBoundaryResolver, NoopStateInvalidator,
    PersistOutageCommand, PersistRestorationCommand, ReportRepository, StateInvalidator,
};
use crate::domain::types::{CellStatus, H3IndexRes7, H3IndexRes8, ResolutionOrigin};
use crate::domain::validation::{
    validate_outage_input, validate_restoration_input, RawOutageReportInput,
    RawRestorationReportInput,
};

/// Respuesta compacta de un reporte de caída eléctrica (sin GPS exacto ni `device_id` crudo).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct OutageReportResult {
    /// Celda Uber H3 de resolución 8 resuelta en formato hexadecimal.
    pub h3_index: H3IndexRes8,
    /// Celda padre Uber H3 de resolución 7 en formato hexadecimal.
    pub h3_res7: H3IndexRes7,
    /// Estado eléctrico resultante de la celda tras procesar el reporte.
    pub estado: CellStatus,
    /// Origen de resolución cuando el estado vigente es `con_luz`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub origen_resolucion: Option<ResolutionOrigin>,
    /// `true` si el reporte retroactivo se guardó solo como antecedente histórico (RF-10).
    pub solo_historico: bool,
    /// Instante de expiración TTL de 12 h vigente si el episodio quedó activo.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub expiracion_ttl: Option<DateTime<Utc>>,
    /// Marca temporal de última actualización de la celda.
    pub ultima_actualizacion: DateTime<Utc>,
}

/// Respuesta compacta de un reporte comunitario de restablecimiento (sin GPS exacto ni `device_id`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct RestorationReportResult {
    /// Celda Uber H3 de resolución 8 resuelta en formato hexadecimal.
    pub h3_index: H3IndexRes8,
    /// Celda padre Uber H3 de resolución 7 en formato hexadecimal.
    pub h3_res7: H3IndexRes7,
    /// Estado eléctrico resultante de la celda tras procesar el reporte.
    pub estado: CellStatus,
    /// Origen de resolución cuando el estado vigente es `con_luz`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub origen_resolucion: Option<ResolutionOrigin>,
    /// Marca temporal de última actualización de la celda.
    pub ultima_actualizacion: DateTime<Utc>,
}

/// Servicio de aplicación que coordina el flujo completo de reportes ciudadanos (RF-03..RF-11, RF-16).
#[derive(Clone)]
pub struct ReportService {
    clock: Arc<dyn Clock>,
    hasher: Arc<dyn DeviceHasher>,
    geo_resolver: Arc<dyn GeoBoundaryResolver>,
    repository: Arc<dyn ReportRepository>,
    invalidator: Arc<dyn StateInvalidator>,
}

impl ReportService {
    /// Construye un [`ReportService`] usando [`NoopStateInvalidator`] por defecto.
    pub fn new(
        clock: Arc<dyn Clock>,
        hasher: Arc<dyn DeviceHasher>,
        geo_resolver: Arc<dyn GeoBoundaryResolver>,
        repository: Arc<dyn ReportRepository>,
    ) -> Self {
        Self::with_invalidator(
            clock,
            hasher,
            geo_resolver,
            repository,
            Arc::new(NoopStateInvalidator),
        )
    }

    /// Construye un [`ReportService`] con un [`StateInvalidator`] explícito (ej. `MapCache` en T8).
    pub fn with_invalidator(
        clock: Arc<dyn Clock>,
        hasher: Arc<dyn DeviceHasher>,
        geo_resolver: Arc<dyn GeoBoundaryResolver>,
        repository: Arc<dyn ReportRepository>,
        invalidator: Arc<dyn StateInvalidator>,
    ) -> Self {
        Self {
            clock,
            hasher,
            geo_resolver,
            repository,
            invalidator,
        }
    }

    /// Valida, anonimiza, resuelve geográficamente y persiste un reporte de caída eléctrica.
    pub async fn submit_outage(
        &self,
        raw: &RawOutageReportInput<'_>,
    ) -> Result<OutageReportResult, ApplicationError> {
        let now = self.clock.now();

        // 1. Validación pura en dominio (RF-04).
        let validated = validate_outage_input(raw, now)?;

        // 2. Hashing criptográfico HMAC-SHA256 fuera de la transacción de BD (RF-16).
        let device_hash = self.hasher.hash(&validated.device_id)?;
        let location_origin = validated.location.origin();

        // 3. Resolución geográfica -> ResolvedCell; las coordenadas exactas del usuario se descartan aquí.
        let resolved_cell = self.geo_resolver.resolve(validated.location).await?;

        // 4. Persistencia atómica con advisory lock, cooldown 30 min, TTL inmediato y consenso.
        let cmd = PersistOutageCommand {
            cell: resolved_cell,
            device_hash,
            location_origin,
            hora_declarada_at: validated.hora_declarada_at,
            received_at: now,
            franja_habitual: validated.franja_habitual,
            tiempo_estimado_horas: validated.tiempo_estimado_horas,
        };
        let persisted = self.repository.record_outage(cmd).await?;

        // 5. Invalidación de caché cuando cambia el estado o se registra un evento activo.
        if persisted.state_changed || !persisted.solo_historico {
            self.invalidator.invalidate_cell(resolved_cell.h3_res8);
        }

        // 6. Respuesta compacta sin GPS ni device_id crudo.
        Ok(OutageReportResult {
            h3_index: resolved_cell.h3_res8,
            h3_res7: resolved_cell.h3_res7,
            estado: persisted.state.estado,
            origen_resolucion: persisted.state.origen_resolucion,
            solo_historico: persisted.solo_historico,
            expiracion_ttl: persisted.state.expiracion_ttl_at,
            ultima_actualizacion: persisted.state.ultima_actualizacion_at,
        })
    }

    /// Valida, anonimiza, resuelve geográficamente y persiste un reporte comunitario de restablecimiento.
    pub async fn submit_restoration(
        &self,
        raw: &RawRestorationReportInput<'_>,
    ) -> Result<RestorationReportResult, ApplicationError> {
        let now = self.clock.now();

        // 1. Validación pura en dominio (RF-04, RF-05 — hora exclusivamente del servidor).
        let validated = validate_restoration_input(raw, now)?;

        // 2. Hashing criptográfico fuera de la transacción de BD (RF-16).
        let device_hash = self.hasher.hash(&validated.device_id)?;
        let location_origin = validated.location.origin();

        // 3. Resolución geográfica -> ResolvedCell; descarte inmediato de GPS exacto.
        let resolved_cell = self.geo_resolver.resolve(validated.location).await?;

        // 4. Persistencia atómica con advisory lock, cooldown 30 min, TTL inmediato y consenso.
        let cmd = PersistRestorationCommand {
            cell: resolved_cell,
            device_hash,
            location_origin,
            received_at: validated.hora_recibida_at,
        };
        let persisted = self.repository.record_restoration(cmd).await?;

        // 5. Invalidación de caché cuando cambia el estado o se confirma restablecimiento.
        if persisted.state_changed || persisted.transitioned_to_con_luz {
            self.invalidator.invalidate_cell(resolved_cell.h3_res8);
        }

        // 6. Respuesta compacta sin GPS ni device_id crudo.
        Ok(RestorationReportResult {
            h3_index: resolved_cell.h3_res8,
            h3_res7: resolved_cell.h3_res7,
            estado: persisted.state.estado,
            origen_resolucion: persisted.state.origen_resolucion,
            ultima_actualizacion: persisted.state.ultima_actualizacion_at,
        })
    }
}

impl fmt::Debug for ReportService {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ReportService").finish_non_exhaustive()
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Mutex;

    use chrono::{Duration, TimeZone};

    use super::*;
    use crate::application::ports::{
        BoxFuture, PersistedOutage, PersistedRestoration, ResolvedCell,
    };
    use crate::domain::consensus::DeviceHash;
    use crate::domain::error::DomainError;
    use crate::domain::ttl::CellStateRecord;
    use crate::domain::types::{EpisodeMetrics, GeoPoint, LocationInput, LocationOrigin};
    use crate::domain::validation::RawLocationInput;
    use crate::infrastructure::crypto::{CryptoError, HmacDeviceHasher};

    struct FixedClock(DateTime<Utc>);

    impl Clock for FixedClock {
        fn now(&self) -> DateTime<Utc> {
            self.0
        }
    }

    struct StubGeoResolver {
        calls: AtomicUsize,
        result: ResolvedCell,
    }

    impl GeoBoundaryResolver for StubGeoResolver {
        fn resolve(
            &self,
            _location: LocationInput,
        ) -> BoxFuture<'_, Result<ResolvedCell, ApplicationError>> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            let cell = self.result;
            Box::pin(async move { Ok(cell) })
        }
    }

    struct RecordingRepo {
        outage_cmds: Mutex<Vec<PersistOutageCommand>>,
        restoration_cmds: Mutex<Vec<PersistRestorationCommand>>,
        outage_outcome: Mutex<Option<Result<PersistedOutage, DomainError>>>,
        restoration_outcome: Mutex<Option<Result<PersistedRestoration, DomainError>>>,
    }

    impl RecordingRepo {
        fn with_outage(res: Result<PersistedOutage, DomainError>) -> Self {
            Self {
                outage_cmds: Mutex::new(Vec::new()),
                restoration_cmds: Mutex::new(Vec::new()),
                outage_outcome: Mutex::new(Some(res)),
                restoration_outcome: Mutex::new(None),
            }
        }

        fn with_restoration(res: Result<PersistedRestoration, DomainError>) -> Self {
            Self {
                outage_cmds: Mutex::new(Vec::new()),
                restoration_cmds: Mutex::new(Vec::new()),
                outage_outcome: Mutex::new(None),
                restoration_outcome: Mutex::new(Some(res)),
            }
        }
    }

    impl ReportRepository for RecordingRepo {
        fn record_outage(
            &self,
            cmd: PersistOutageCommand,
        ) -> BoxFuture<'_, Result<PersistedOutage, ApplicationError>> {
            self.outage_cmds
                .lock()
                .expect("mutex not poisoned")
                .push(cmd);
            let outcome = self
                .outage_outcome
                .lock()
                .expect("mutex not poisoned")
                .take()
                .expect("configured outage outcome");
            Box::pin(async move { outcome.map_err(ApplicationError::from) })
        }

        fn record_restoration(
            &self,
            cmd: PersistRestorationCommand,
        ) -> BoxFuture<'_, Result<PersistedRestoration, ApplicationError>> {
            self.restoration_cmds
                .lock()
                .expect("mutex not poisoned")
                .push(cmd);
            let outcome = self
                .restoration_outcome
                .lock()
                .expect("mutex not poisoned")
                .take()
                .expect("configured restoration outcome");
            Box::pin(async move { outcome.map_err(ApplicationError::from) })
        }
    }

    struct CountingInvalidator {
        invalidated: Mutex<Vec<H3IndexRes8>>,
    }

    impl CountingInvalidator {
        fn new() -> Self {
            Self {
                invalidated: Mutex::new(Vec::new()),
            }
        }

        fn count(&self) -> usize {
            self.invalidated.lock().expect("mutex not poisoned").len()
        }
    }

    impl StateInvalidator for CountingInvalidator {
        fn invalidate_map_state(&self) {}

        fn invalidate_cell(&self, h3_res8: H3IndexRes8) {
            self.invalidated
                .lock()
                .expect("mutex not poisoned")
                .push(h3_res8);
        }
    }

    struct CountingHasher {
        inner: HmacDeviceHasher,
        calls: AtomicUsize,
    }

    impl DeviceHasher for CountingHasher {
        fn hash(&self, device_id: &str) -> Result<DeviceHash, CryptoError> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            self.inner.hash(device_id)
        }
    }

    fn sample_now() -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 6, 15, 16, 0, 0)
            .single()
            .expect("valid timestamp")
    }

    fn sample_cell() -> ResolvedCell {
        let p = GeoPoint::new(10.495, -66.845).expect("valid Chacao point");
        let h3_res8 = H3IndexRes8::from_point(p).expect("res8");
        let h3_res7 = h3_res8.parent_res7().expect("res7");
        ResolvedCell {
            h3_res8,
            h3_res7,
            parroquia_id: 2,
            municipio_id: 2,
            estado_id: 2,
            centroide: h3_res8.centroid(),
        }
    }

    #[tokio::test]
    async fn submit_outage_orchestrates_validation_hashing_geo_persistence_and_invalidation() {
        let now = sample_now();
        let cell = sample_cell();
        let ttl = now + Duration::hours(12);
        let hasher = Arc::new(CountingHasher {
            inner: HmacDeviceHasher::new("unit-test-secret-salt-0001").expect("valid salt"),
            calls: AtomicUsize::new(0),
        });
        let geo = Arc::new(StubGeoResolver {
            calls: AtomicUsize::new(0),
            result: cell,
        });
        let repo = Arc::new(RecordingRepo::with_outage(Ok(PersistedOutage {
            state: CellStateRecord {
                estado: CellStatus::SinLuzProbable,
                origen_resolucion: None,
                episodio_id: 1,
                ultimo_corte_declarado_at: Some(now),
                ultimo_corte_recibido_at: Some(now),
                expiracion_ttl_at: Some(ttl),
                ultimo_restablecimiento_at: None,
                ultima_actualizacion_at: now,
                metrics: EpisodeMetrics::empty(),
            },
            event_episodio_id: 1,
            solo_historico: false,
            state_changed: true,
        })));
        let invalidator = Arc::new(CountingInvalidator::new());

        let service = ReportService::with_invalidator(
            Arc::new(FixedClock(now)),
            hasher.clone(),
            geo.clone(),
            repo.clone(),
            invalidator.clone(),
        );

        let raw_gps_lat = 10.495_123_4;
        let raw_gps_lng = -66.845_987_6;
        let raw_device = "device-anon-id-0123456789";

        let result = service
            .submit_outage(&RawOutageReportInput {
                device_id: raw_device,
                location: RawLocationInput {
                    origen: LocationOrigin::Gps,
                    lat: Some(raw_gps_lat),
                    lng: Some(raw_gps_lng),
                    h3_index: None,
                    sector_id: None,
                    parroquia_id: None,
                },
                hora_declarada: None,
                franja_habitual: Some("mañana"),
                tiempo_estimado_horas: Some(3.5),
            })
            .await
            .expect("submit_outage should succeed");

        assert_eq!(result.h3_index, cell.h3_res8);
        assert_eq!(result.h3_res7, cell.h3_res7);
        assert_eq!(result.estado, CellStatus::SinLuzProbable);
        assert_eq!(result.origen_resolucion, None);
        assert!(!result.solo_historico);
        assert_eq!(result.expiracion_ttl, Some(ttl));
        assert_eq!(result.ultima_actualizacion, now);

        assert_eq!(hasher.calls.load(Ordering::SeqCst), 1);
        assert_eq!(geo.calls.load(Ordering::SeqCst), 1);
        assert_eq!(invalidator.count(), 1);

        // El comando hacia el repositorio jamás recibe las coordenadas GPS del usuario ni el device_id crudo.
        let cmds = repo.outage_cmds.lock().expect("mutex");
        assert_eq!(cmds.len(), 1);
        assert_eq!(cmds[0].cell.centroide, cell.h3_res8.centroid());
        assert_ne!(cmds[0].cell.centroide.lat, raw_gps_lat);
        assert_ne!(cmds[0].cell.centroide.lng, raw_gps_lng);
        assert_eq!(
            cmds[0].device_hash,
            hasher.inner.hash(raw_device).expect("hash")
        );

        // El DTO JSON serializado omite GPS y device_id.
        let json = serde_json::to_string(&result).expect("serialize result");
        assert!(!json.contains(raw_device));
        assert!(!json.contains("lat"));
        assert!(!json.contains("lng"));
    }

    #[tokio::test]
    async fn submit_outage_short_circuits_on_validation_error_before_hashing_or_io() {
        let now = sample_now();
        let cell = sample_cell();
        let hasher = Arc::new(CountingHasher {
            inner: HmacDeviceHasher::new("unit-test-secret-salt-0001").expect("valid salt"),
            calls: AtomicUsize::new(0),
        });
        let geo = Arc::new(StubGeoResolver {
            calls: AtomicUsize::new(0),
            result: cell,
        });
        let repo = Arc::new(RecordingRepo::with_outage(Err(
            DomainError::report_cooldown_active(60),
        )));
        let invalidator = Arc::new(CountingInvalidator::new());

        let service = ReportService::with_invalidator(
            Arc::new(FixedClock(now)),
            hasher.clone(),
            geo.clone(),
            repo.clone(),
            invalidator.clone(),
        );

        let err = service
            .submit_outage(&RawOutageReportInput {
                device_id: "short",
                location: RawLocationInput {
                    origen: LocationOrigin::Gps,
                    lat: Some(10.495),
                    lng: Some(-66.845),
                    h3_index: None,
                    sector_id: None,
                    parroquia_id: None,
                },
                hora_declarada: None,
                franja_habitual: None,
                tiempo_estimado_horas: None,
            })
            .await
            .expect_err("short device_id must fail validation");

        assert!(matches!(
            err,
            ApplicationError::Domain(DomainError::Validation {
                field: "device_id",
                ..
            })
        ));
        assert_eq!(hasher.calls.load(Ordering::SeqCst), 0);
        assert_eq!(geo.calls.load(Ordering::SeqCst), 0);
        assert_eq!(repo.outage_cmds.lock().expect("mutex").len(), 0);
        assert_eq!(invalidator.count(), 0);
    }

    #[tokio::test]
    async fn retroactive_historical_outage_does_not_invalidate_unchanged_cache() {
        let now = sample_now();
        let cell = sample_cell();
        let restored_at = now - Duration::minutes(10);
        let hasher =
            Arc::new(HmacDeviceHasher::new("unit-test-secret-salt-0001").expect("valid salt"));
        let geo = Arc::new(StubGeoResolver {
            calls: AtomicUsize::new(0),
            result: cell,
        });
        let repo = Arc::new(RecordingRepo::with_outage(Ok(PersistedOutage {
            state: CellStateRecord {
                estado: CellStatus::ConLuz,
                origen_resolucion: Some(ResolutionOrigin::Comunitario),
                episodio_id: 2,
                ultimo_corte_declarado_at: Some(now - Duration::hours(2)),
                ultimo_corte_recibido_at: Some(now - Duration::hours(2)),
                expiracion_ttl_at: None,
                ultimo_restablecimiento_at: Some(restored_at),
                ultima_actualizacion_at: restored_at,
                metrics: EpisodeMetrics::empty(),
            },
            event_episodio_id: 2,
            solo_historico: true,
            state_changed: false,
        })));
        let invalidator = Arc::new(CountingInvalidator::new());

        let service = ReportService::with_invalidator(
            Arc::new(FixedClock(now)),
            hasher,
            geo,
            repo,
            invalidator.clone(),
        );

        let result = service
            .submit_outage(&RawOutageReportInput {
                device_id: "device-anon-id-0123456789",
                location: RawLocationInput {
                    origen: LocationOrigin::Manual,
                    lat: None,
                    lng: None,
                    h3_index: None,
                    sector_id: Some(1),
                    parroquia_id: None,
                },
                hora_declarada: Some("2026-06-15T15:30:00Z"),
                franja_habitual: None,
                tiempo_estimado_horas: None,
            })
            .await
            .expect("retroactive outage should succeed");

        assert!(result.solo_historico);
        assert_eq!(result.estado, CellStatus::ConLuz);
        assert_eq!(
            result.origen_resolucion,
            Some(ResolutionOrigin::Comunitario)
        );
        assert_eq!(invalidator.count(), 0);
    }

    #[tokio::test]
    async fn submit_restoration_uses_server_clock_and_invalidates_on_transition() {
        let now = sample_now();
        let cell = sample_cell();
        let hasher =
            Arc::new(HmacDeviceHasher::new("unit-test-secret-salt-0001").expect("valid salt"));
        let geo = Arc::new(StubGeoResolver {
            calls: AtomicUsize::new(0),
            result: cell,
        });
        let repo = Arc::new(RecordingRepo::with_restoration(Ok(PersistedRestoration {
            state: CellStateRecord {
                estado: CellStatus::ConLuz,
                origen_resolucion: Some(ResolutionOrigin::Comunitario),
                episodio_id: 1,
                ultimo_corte_declarado_at: Some(now - Duration::hours(1)),
                ultimo_corte_recibido_at: Some(now - Duration::hours(1)),
                expiracion_ttl_at: None,
                ultimo_restablecimiento_at: Some(now),
                ultima_actualizacion_at: now,
                metrics: EpisodeMetrics::empty(),
            },
            event_episodio_id: 1,
            transitioned_to_con_luz: true,
            state_changed: true,
        })));
        let invalidator = Arc::new(CountingInvalidator::new());

        let service = ReportService::with_invalidator(
            Arc::new(FixedClock(now)),
            hasher,
            geo,
            repo.clone(),
            invalidator.clone(),
        );

        let res = service
            .submit_restoration(&RawRestorationReportInput {
                device_id: "device-anon-id-0123456789",
                location: RawLocationInput {
                    origen: LocationOrigin::Manual,
                    lat: None,
                    lng: None,
                    h3_index: Some(&cell.h3_res8.to_string()),
                    sector_id: None,
                    parroquia_id: None,
                },
            })
            .await
            .expect("submit_restoration should succeed");

        assert_eq!(res.h3_index, cell.h3_res8);
        assert_eq!(res.h3_res7, cell.h3_res7);
        assert_eq!(res.estado, CellStatus::ConLuz);
        assert_eq!(res.origen_resolucion, Some(ResolutionOrigin::Comunitario));
        assert_eq!(res.ultima_actualizacion, now);
        assert_eq!(invalidator.count(), 1);

        let cmds = repo.restoration_cmds.lock().expect("mutex");
        assert_eq!(cmds.len(), 1);
        assert_eq!(cmds[0].received_at, now);
    }
}
