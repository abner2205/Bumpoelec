//! Capa HTTP (`Axum`) de Bumpoelec: estado compartido, enrutador, salud, reportes,
//! rate limiting tolerante a CGNAT y middleware de trazas con privacidad por diseño.

pub mod error;
pub mod health;
pub mod infrastructure;
pub mod map;
pub mod privacy_layer;
pub mod rate_limit;
pub mod reports;
pub mod sectors;

use std::fmt;
use std::sync::Arc;
use std::time::Duration as StdDuration;

use axum::routing::{get, post};
use axum::Router;
use sqlx::PgPool;
use tower_http::compression::CompressionLayer;

use crate::api::privacy_layer::PrivacyTraceLayer;
use crate::api::rate_limit::WriteRateLimiter;
use crate::application::infrastructure_service::InfrastructureService;
use crate::application::map_service::MapService;
use crate::application::ports::{Clock, SystemClock};
use crate::application::report_service::ReportService;
use crate::application::sector_service::SectorService;
use crate::application::ttl_service::TtlService;
use crate::config::AppConfig;
use crate::domain::consensus::ConsensusConfig;
use crate::domain::types::BboxLimits;
use crate::infrastructure::cache::InMemoryMapCache;
use crate::infrastructure::crypto::HmacDeviceHasher;
use crate::infrastructure::geo_resolver::PgGeoBoundaryResolver;
use crate::infrastructure::infra_repo::PgInfrastructureRepository;
use crate::infrastructure::map_repo::PgMapQueryRepository;
use crate::infrastructure::report_repo::PgReportRepository;
use crate::infrastructure::sector_repo::PgSectorSearchRepository;
use crate::infrastructure::ttl_job::PgTtlExpirationRepository;

/// Duración por defecto de caché para la capa referencial OpenInfraMap (60 segundos).
const DEFAULT_INFRA_CACHE_TTL_SECS: u64 = 60;
/// Capacidad máxima acotada para entradas cacheadas de infraestructura referencial.
const DEFAULT_INFRA_CACHE_MAX_CAPACITY: u64 = 5_000;

/// Estado compartido e inmutable inyectado en los handlers HTTP de `Axum`.
#[derive(Clone)]
pub struct AppState {
    /// Pool de conexiones PostgreSQL/PostGIS.
    pub pool: PgPool,
    /// Configuración tipada de ejecución.
    pub config: Arc<AppConfig>,
    /// Hasheador `HMAC-SHA256` con sal de servidor para `device_id`.
    pub device_hasher: HmacDeviceHasher,
    /// Servicio de aplicación para registro de reportes ciudadanos.
    pub report_service: ReportService,
    /// Caché versionada del mapa (`moka`) compartida como invalidator de reportes y TTL.
    pub map_cache: Arc<InMemoryMapCache>,
    /// Servicio de aplicación para consultas agregadas del mapa (`GET /api/v1/map/state`).
    pub map_service: MapService,
    /// Caché dedicada e independiente para la capa referencial OpenInfraMap (`max-age=60`).
    pub infra_cache: Arc<InMemoryMapCache>,
    /// Servicio desacoplado para consultas de infraestructura eléctrica (`GET /api/v1/map/infrastructure`).
    pub infra_service: InfrastructureService,
    /// Servicio de navegación jerárquica territorial y búsqueda difusa de sectores (RF-15).
    pub sector_service: SectorService,
    /// Servicio de aplicación para expiración por lotes de celdas TTL vencidas.
    pub ttl_service: TtlService,
    /// Limitador de tasa en memoria exclusivo para rutas de escritura (RF-12).
    pub write_rate_limiter: WriteRateLimiter,
}

impl AppState {
    /// Construye un nuevo [`AppState`] productivo con reloj del sistema (`SystemClock`).
    pub fn new(pool: PgPool, config: AppConfig, device_hasher: HmacDeviceHasher) -> Self {
        Self::with_clock(pool, config, device_hasher, Arc::new(SystemClock))
    }

    /// Construye un [`AppState`] con un [`Clock`] inyectado (útil para pruebas deterministas).
    pub fn with_clock(
        pool: PgPool,
        config: AppConfig,
        device_hasher: HmacDeviceHasher,
        clock: Arc<dyn Clock>,
    ) -> Self {
        let ttl_hours = u32::try_from(config.ttl_hours).unwrap_or(u32::MAX);
        let consensus_config = ConsensusConfig {
            ttl_hours,
            ..ConsensusConfig::default()
        };
        let bbox_limits = BboxLimits {
            max_area_h3_res8: config.bbox_max_area_h3_res8,
            max_area_h3_res7: config.bbox_max_area_h3_res7,
            max_area_infrastructure: config.bbox_max_area_infra,
        };

        let map_cache = Arc::new(InMemoryMapCache::default());
        let geo_resolver = Arc::new(PgGeoBoundaryResolver::from_config(pool.clone(), &config));
        let report_repo = Arc::new(PgReportRepository::new(pool.clone(), consensus_config));
        let report_service = ReportService::with_invalidator(
            clock.clone(),
            Arc::new(device_hasher.clone()),
            geo_resolver,
            report_repo,
            map_cache.clone(),
        );

        let map_repo = Arc::new(PgMapQueryRepository::new(pool.clone()));
        let map_service = MapService::new(clock.clone(), map_repo, map_cache.clone(), bbox_limits);

        let infra_cache = Arc::new(InMemoryMapCache::new(
            StdDuration::from_secs(DEFAULT_INFRA_CACHE_TTL_SECS),
            DEFAULT_INFRA_CACHE_MAX_CAPACITY,
        ));
        let infra_repo = Arc::new(PgInfrastructureRepository::new(pool.clone()));
        let infra_service =
            InfrastructureService::new(clock.clone(), infra_repo, infra_cache.clone(), bbox_limits);

        let sector_repo = Arc::new(PgSectorSearchRepository::new(pool.clone()));
        let sector_service = SectorService::new(clock.clone(), sector_repo);

        let ttl_repo = Arc::new(PgTtlExpirationRepository::new(pool.clone()));
        let ttl_service = TtlService::new(clock, ttl_repo, map_cache.clone());

        let write_rate_limiter = WriteRateLimiter::from_config(&config);

        Self {
            pool,
            config: Arc::new(config),
            device_hasher,
            report_service,
            map_cache,
            map_service,
            infra_cache,
            infra_service,
            sector_service,
            ttl_service,
            write_rate_limiter,
        }
    }
}

impl fmt::Debug for AppState {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("AppState")
            .field("config", &self.config)
            .field("device_hasher", &self.device_hasher)
            .field("report_service", &self.report_service)
            .field("map_cache", &self.map_cache)
            .field("map_service", &self.map_service)
            .field("infra_cache", &self.infra_cache)
            .field("infra_service", &self.infra_service)
            .field("sector_service", &self.sector_service)
            .field("ttl_service", &self.ttl_service)
            .field("write_rate_limiter", &self.write_rate_limiter)
            .finish_non_exhaustive()
    }
}

/// Construye el enrutador HTTP principal de Bumpoelec con el estado provisto.
///
/// - `GET /health`, `GET /api/v1/map/state`, `GET /api/v1/map/infrastructure`,
///   `GET /api/v1/territories/*` y `GET /api/v1/sectors/search` quedan siempre exentos
///   de rate limiting de escritura.
/// - `POST /api/v1/reports/outage` y `POST /api/v1/reports/restoration` aplican
///   [`WriteRateLimiter`] (por `device_id_hash` y por IP CGNAT).
/// - Todas las respuestas soportan compresión HTTP (`gzip`/`br`) y trazas sanitizadas
///   vía [`PrivacyTraceLayer`].
pub fn build_router(state: AppState) -> Router {
    let reports_router = Router::new()
        .route("/outage", post(reports::submit_outage_handler))
        .route("/restoration", post(reports::submit_restoration_handler));

    let territories_router = Router::new()
        .route("/estados", get(sectors::list_estados_handler))
        .route(
            "/estados/{estado_id}/municipios",
            get(sectors::list_municipios_handler),
        )
        .route(
            "/municipios/{municipio_id}/parroquias",
            get(sectors::list_parroquias_handler),
        )
        .route(
            "/parroquias/{parroquia_id}/sectores",
            get(sectors::list_sectores_handler),
        );

    Router::new()
        .route("/health", get(health::health_handler))
        .route("/api/v1/map/state", get(map::get_map_state_handler))
        .route(
            "/api/v1/map/infrastructure",
            get(infrastructure::get_infrastructure_handler),
        )
        .route(
            "/api/v1/sectors/search",
            get(sectors::search_sectors_handler),
        )
        .nest("/api/v1/territories", territories_router)
        .nest("/api/v1/reports", reports_router)
        .layer(CompressionLayer::new())
        .layer(PrivacyTraceLayer::new())
        .with_state(state)
}
