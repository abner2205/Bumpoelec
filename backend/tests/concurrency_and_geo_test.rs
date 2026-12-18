use std::path::PathBuf;
use std::sync::{Arc, RwLock};
use std::time::Duration as StdDuration;

use bumpoelec_backend::application::ports::{
    ApplicationError, Clock, DeviceHasher, GeoBoundaryResolver,
};
use bumpoelec_backend::application::report_service::ReportService;
use bumpoelec_backend::config::DEFAULT_COASTAL_TOLERANCE_METERS;
use bumpoelec_backend::domain::consensus::ConsensusConfig;
use bumpoelec_backend::domain::error::DomainError;
use bumpoelec_backend::domain::types::{
    CellStatus, GeoPoint, H3IndexRes8, LocationInput, LocationOrigin, ResolutionOrigin,
};
use bumpoelec_backend::domain::validation::{
    RawLocationInput, RawOutageReportInput, RawRestorationReportInput,
};
use bumpoelec_backend::infrastructure::crypto::HmacDeviceHasher;
use bumpoelec_backend::infrastructure::db::{
    create_pool_with_options, run_migrations, DbPoolConfig,
};
use bumpoelec_backend::infrastructure::geo_resolver::PgGeoBoundaryResolver;
use bumpoelec_backend::infrastructure::ingestion::ingest_from_directory;
use bumpoelec_backend::infrastructure::report_repo::PgReportRepository;
use chrono::{DateTime, Duration, TimeZone, Utc};
use rust_decimal::prelude::ToPrimitive;
use rust_decimal::Decimal;
use sqlx::{Connection, PgConnection, PgPool};
use tokio::sync::Mutex;
use tokio::task::JoinSet;

const DEFAULT_LOCAL_TEST_DB_URL: &str =
    "postgres://bumpoelec:bumpoelec_dev_password@localhost:5432/bumpoelec";
const TEST_DEVICE_SALT: &str = "concurrency-geo-test-salt-0123456789";
/// Clave compartida de advisory lock de sesión entre binarios de integración (`ingestion_test`, `concurrency_and_geo_test`).
const INTEGRATION_DB_ADVISORY_LOCK_KEY: i64 = 88_442_211;

static SUITE_LOCK: Mutex<()> = Mutex::const_new(());

struct CrossBinaryDbGuard {
    _in_proc: tokio::sync::MutexGuard<'static, ()>,
    _lock_conn: PgConnection,
}

impl CrossBinaryDbGuard {
    async fn acquire(db_url: &str) -> Self {
        let in_proc = SUITE_LOCK.lock().await;
        let mut lock_conn = PgConnection::connect(db_url)
            .await
            .expect("should open dedicated advisory lock connection");
        sqlx::query("SELECT pg_advisory_lock($1)")
            .bind(INTEGRATION_DB_ADVISORY_LOCK_KEY)
            .execute(&mut lock_conn)
            .await
            .expect("should acquire shared integration DB advisory lock");
        Self {
            _in_proc: in_proc,
            _lock_conn: lock_conn,
        }
    }
}

struct MutableClock {
    now: RwLock<DateTime<Utc>>,
}

impl MutableClock {
    fn new(initial: DateTime<Utc>) -> Self {
        Self {
            now: RwLock::new(initial),
        }
    }

    fn set(&self, next: DateTime<Utc>) {
        *self.now.write().expect("clock write lock") = next;
    }
}

impl Clock for MutableClock {
    fn now(&self) -> DateTime<Utc> {
        *self.now.read().expect("clock read lock")
    }
}

fn test_database_url() -> String {
    std::env::var("TEST_DATABASE_URL")
        .ok()
        .map(|v| v.trim().to_owned())
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| DEFAULT_LOCAL_TEST_DB_URL.to_owned())
}

fn fixtures_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("data-pipeline")
        .join("fixtures")
}

async fn setup_db_with_fixtures(max_connections: u32) -> (CrossBinaryDbGuard, PgPool) {
    let db_url = test_database_url();
    let guard = CrossBinaryDbGuard::acquire(&db_url).await;

    let pool = create_pool_with_options(
        &db_url,
        DbPoolConfig {
            max_connections,
            acquire_timeout: StdDuration::from_secs(10),
            idle_timeout: StdDuration::from_secs(60),
        },
    )
    .await
    .expect("should connect to local PostGIS container");

    run_migrations(&pool)
        .await
        .expect("migrations should succeed");

    sqlx::query(
        "TRUNCATE TABLE reportes_eventos, celdas_h3_estado, sectores_osm, \
         infraestructura_electrica, parroquias, municipios, estados, ingesta_auditoria \
         RESTART IDENTITY CASCADE",
    )
    .execute(&pool)
    .await
    .expect("should truncate tables before test");

    ingest_from_directory(&pool, &fixtures_dir(), DEFAULT_COASTAL_TOLERANCE_METERS)
        .await
        .expect("fixtures ingestion should succeed");

    (guard, pool)
}

async fn parroquia_pcode(pool: &PgPool, parroquia_id: i64) -> String {
    sqlx::query_scalar("SELECT pcode FROM parroquias WHERE id = $1")
        .bind(parroquia_id)
        .fetch_one(pool)
        .await
        .expect("parroquia pcode should exist")
}

#[tokio::test]
async fn geo_resolution_handles_continental_coastal_insular_manual_and_outside_venezuela() {
    let (_guard, pool) = setup_db_with_fixtures(8).await;
    let resolver = PgGeoBoundaryResolver::new(pool.clone(), DEFAULT_COASTAL_TOLERANCE_METERS)
        .expect("valid tolerance");

    // 1. Punto continental en Caracas / Chacao (VE150501).
    let chacao_pt = GeoPoint::new(10.495, -66.845).expect("valid coords");
    let chacao_cell = resolver
        .resolve(LocationInput::GpsCoords(chacao_pt))
        .await
        .expect("continental Chacao point should resolve");
    assert_eq!(
        parroquia_pcode(&pool, chacao_cell.parroquia_id).await,
        "VE150501"
    );
    assert_eq!(chacao_cell.centroide, chacao_cell.h3_res8.centroid());
    assert_eq!(
        chacao_cell.h3_res7,
        chacao_cell.h3_res8.parent_res7().expect("res7 parent")
    );

    // 2. Punto continental en El Recreo (VE010110) vía coordenadas manuales.
    let recreo_pt = GeoPoint::new(10.495, -66.885).expect("valid coords");
    let recreo_cell = resolver
        .resolve(LocationInput::ManualCoords(recreo_pt))
        .await
        .expect("continental El Recreo manual coords should resolve");
    assert_eq!(
        parroquia_pcode(&pool, recreo_cell.parroquia_id).await,
        "VE010110"
    );

    // 3. Punto costero sobre agua (< 15 km al norte de Maiquetía VE230106; ~3.3 km fuera del polígono).
    let coastal_pt = GeoPoint::new(10.65, -66.94).expect("valid coastal coords");
    let coastal_cell = resolver
        .resolve(LocationInput::GpsCoords(coastal_pt))
        .await
        .expect("coastal point within 15 km of Maiquetía should resolve");
    assert_eq!(
        parroquia_pcode(&pool, coastal_cell.parroquia_id).await,
        "VE230106"
    );

    // 4. Punto insular dentro de Los Roques (VE240101) y punto costero insular (< 15 km).
    let insular_pt = GeoPoint::new(11.90, -66.68).expect("valid insular coords");
    let insular_cell = resolver
        .resolve(LocationInput::GpsCoords(insular_pt))
        .await
        .expect("Los Roques insular point should resolve");
    assert_eq!(
        parroquia_pcode(&pool, insular_cell.parroquia_id).await,
        "VE240101"
    );

    let insular_coastal_pt = GeoPoint::new(11.98, -66.68).expect("valid insular coastal coords");
    let insular_coastal_cell = resolver
        .resolve(LocationInput::GpsCoords(insular_coastal_pt))
        .await
        .expect("Los Roques coastal water point within 15 km should resolve");
    assert_eq!(
        parroquia_pcode(&pool, insular_coastal_cell.parroquia_id).await,
        "VE240101"
    );

    // 5. Rechazo fuera de Venezuela: Colombia (Bogotá) y mar abierto (> 15 km de costa e islas).
    let bogota_pt = GeoPoint::new(4.711, -74.072).expect("valid Bogotá coords");
    let err_colombia = resolver
        .resolve(LocationInput::GpsCoords(bogota_pt))
        .await
        .expect_err("Bogotá must be rejected as OUTSIDE_VENEZUELA");
    assert!(matches!(
        err_colombia,
        ApplicationError::Domain(DomainError::OutsideVenezuela { .. })
    ));

    let open_sea_pt = GeoPoint::new(11.20, -66.94).expect("valid open sea coords");
    let err_sea = resolver
        .resolve(LocationInput::ManualCoords(open_sea_pt))
        .await
        .expect_err("open sea >15 km must be rejected as OUTSIDE_VENEZUELA");
    assert!(matches!(
        err_sea,
        ApplicationError::Domain(DomainError::OutsideVenezuela { .. })
    ));

    // 6. Resolución determinista por h3_index válido (dentro de Venezuela) e inválido (fuera de Venezuela).
    let h3_resolved = resolver
        .resolve(LocationInput::ManualH3(chacao_cell.h3_res8))
        .await
        .expect("valid Venezuelan h3_index should resolve");
    assert_eq!(h3_resolved, chacao_cell);

    let bogota_h3 = H3IndexRes8::from_point(bogota_pt).expect("Bogotá H3 cell");
    let err_bogota_h3 = resolver
        .resolve(LocationInput::ManualH3(bogota_h3))
        .await
        .expect_err("h3_index outside Venezuela must be rejected");
    assert!(matches!(
        err_bogota_h3,
        ApplicationError::Domain(DomainError::OutsideVenezuela { .. })
    ));

    // 7. Resolución determinista por sector_id (nodo y polígono OSM) y rechazo si no existe.
    let (altamira_id, altamira_h3_ref): (i64, i64) =
        sqlx::query_as("SELECT id, h3_res8_ref FROM sectores_osm WHERE osm_key = 'node/10001'")
            .fetch_one(&pool)
            .await
            .expect("Altamira fixture sector should exist");
    let altamira_resolved = resolver
        .resolve(LocationInput::ManualSector(altamira_id))
        .await
        .expect("sector_id should resolve deterministically");
    assert_eq!(altamira_resolved.h3_res8.as_i64(), altamira_h3_ref);
    assert_eq!(
        parroquia_pcode(&pool, altamira_resolved.parroquia_id).await,
        "VE150501"
    );

    let (castellana_id, castellana_h3_ref): (i64, i64) =
        sqlx::query_as("SELECT id, h3_res8_ref FROM sectores_osm WHERE osm_key = 'way/20001'")
            .fetch_one(&pool)
            .await
            .expect("La Castellana polygon sector should exist");
    let castellana_resolved = resolver
        .resolve(LocationInput::ManualSector(castellana_id))
        .await
        .expect("polygon sector_id should resolve deterministically");
    assert_eq!(castellana_resolved.h3_res8.as_i64(), castellana_h3_ref);
    assert_eq!(
        parroquia_pcode(&pool, castellana_resolved.parroquia_id).await,
        "VE150501"
    );

    let err_missing_sector = resolver
        .resolve(LocationInput::ManualSector(999_999))
        .await
        .expect_err("non-existent sector_id must return NotFound");
    assert!(matches!(
        err_missing_sector,
        ApplicationError::Domain(DomainError::NotFound {
            resource: "sector",
            ..
        })
    ));

    // 8. Resolución determinista por parroquia_id y rechazo si no existe.
    let (roques_id, roques_h3_ref): (i64, i64) =
        sqlx::query_as("SELECT id, h3_res8_ref FROM parroquias WHERE pcode = 'VE240101'")
            .fetch_one(&pool)
            .await
            .expect("Los Roques parroquia should exist");
    let roques_resolved = resolver
        .resolve(LocationInput::ManualParroquia(roques_id))
        .await
        .expect("parroquia_id should resolve deterministically");
    assert_eq!(roques_resolved.h3_res8.as_i64(), roques_h3_ref);
    assert_eq!(roques_resolved.parroquia_id, roques_id);

    let err_missing_parroquia = resolver
        .resolve(LocationInput::ManualParroquia(999_999))
        .await
        .expect_err("non-existent parroquia_id must return NotFound");
    assert!(matches!(
        err_missing_parroquia,
        ApplicationError::Domain(DomainError::NotFound {
            resource: "parroquia",
            ..
        })
    ));

    pool.close().await;
}

#[tokio::test]
async fn consensus_cooldown_retroactive_and_ttl_immediate_on_write_in_postgis() {
    let (_guard, pool) = setup_db_with_fixtures(8).await;

    let t0 = Utc
        .with_ymd_and_hms(2026, 6, 15, 10, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(t0));
    let hasher = Arc::new(HmacDeviceHasher::new(TEST_DEVICE_SALT).expect("valid salt"));
    let geo_resolver = Arc::new(
        PgGeoBoundaryResolver::new(pool.clone(), DEFAULT_COASTAL_TOLERANCE_METERS)
            .expect("valid tolerance"),
    );
    let repository = Arc::new(PgReportRepository::new(
        pool.clone(),
        ConsensusConfig::default(),
    ));
    let service = ReportService::new(clock.clone(), hasher, geo_resolver, repository);

    let chacao_location = RawLocationInput {
        origen: LocationOrigin::Gps,
        lat: Some(10.495),
        lng: Some(-66.845),
        h3_index: None,
        sector_id: None,
        parroquia_id: None,
    };

    // 1. Primera caída (device_01 a las 10:00:00Z) -> sin_luz_probable, TTL = 22:00:00Z.
    let r1 = service
        .submit_outage(&RawOutageReportInput {
            device_id: "device-postgis-00000001",
            location: chacao_location,
            hora_declarada: None,
            franja_habitual: Some("mañana"),
            tiempo_estimado_horas: Some(3.0),
        })
        .await
        .expect("first outage should succeed");
    assert_eq!(r1.estado, CellStatus::SinLuzProbable);
    assert_eq!(r1.origen_resolucion, None);
    assert!(!r1.solo_historico);
    assert_eq!(r1.expiracion_ttl, Some(t0 + Duration::hours(12)));

    // 2. Reenvío del MISMO dispositivo y MISMO tipo a los 5 min (<30 min) -> REPORT_COOLDOWN_ACTIVE.
    let t_plus_5m = t0 + Duration::minutes(5);
    clock.set(t_plus_5m);
    let err_cooldown = service
        .submit_outage(&RawOutageReportInput {
            device_id: "device-postgis-00000001",
            location: chacao_location,
            hora_declarada: None,
            franja_habitual: None,
            tiempo_estimado_horas: None,
        })
        .await
        .expect_err("same device + same type within 30 min must hit cooldown");
    match err_cooldown {
        ApplicationError::Domain(DomainError::ReportCooldownActive {
            cooldown_remaining_seconds,
        }) => {
            assert_eq!(cooldown_remaining_seconds, 25 * 60);
        }
        other => panic!("expected ReportCooldownActive, got {other:?}"),
    }

    // 3. Mismo dispositivo a los 5 min envía TIPO DISTINTO (restablecimiento) -> PERMITIDO -> con_luz (comunitario).
    let rest1 = service
        .submit_restoration(&RawRestorationReportInput {
            device_id: "device-postgis-00000001",
            location: chacao_location,
        })
        .await
        .expect("different report kind from same device must be allowed");
    assert_eq!(rest1.h3_index, r1.h3_index);
    assert_eq!(rest1.estado, CellStatus::ConLuz);
    assert_eq!(rest1.origen_resolucion, Some(ResolutionOrigin::Comunitario));
    assert_eq!(rest1.ultima_actualizacion, t_plus_5m);

    // 4. Reporte retroactivo con hora_declarada <= ultimo_restablecimiento_at -> solo_historico = true y mantiene con_luz.
    let t_plus_15m = t0 + Duration::minutes(15);
    clock.set(t_plus_15m);
    let retro = service
        .submit_outage(&RawOutageReportInput {
            device_id: "device-postgis-00000002",
            location: chacao_location,
            hora_declarada: Some("2026-06-15T10:02:00Z"),
            franja_habitual: Some("manana"),
            tiempo_estimado_horas: Some(2.0),
        })
        .await
        .expect("retroactive outage should be accepted as historical");
    assert!(retro.solo_historico);
    assert_eq!(retro.estado, CellStatus::ConLuz);
    assert_eq!(retro.origen_resolucion, Some(ResolutionOrigin::Comunitario));
    assert_eq!(retro.expiracion_ttl, None);
    assert_eq!(retro.ultima_actualizacion, t_plus_5m);

    let historical_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM reportes_eventos WHERE h3_res8 = $1 AND solo_historico = TRUE",
    )
    .bind(r1.h3_index.as_i64())
    .fetch_one(&pool)
    .await
    .expect("query solo_historico count");
    assert_eq!(historical_count, 1);

    // 5. Dos dispositivos distintos en <45 min abren episodio 2 y escalan a sin_luz_confirmado.
    let t_ep2_1 = t0 + Duration::minutes(40);
    clock.set(t_ep2_1);
    let ep2_first = service
        .submit_outage(&RawOutageReportInput {
            device_id: "device-postgis-00000003",
            location: chacao_location,
            hora_declarada: None,
            franja_habitual: Some("tarde"),
            tiempo_estimado_horas: Some(4.0),
        })
        .await
        .expect("episode 2 first outage should succeed");
    assert!(!ep2_first.solo_historico);
    assert_eq!(ep2_first.estado, CellStatus::SinLuzProbable);

    let t_ep2_2 = t0 + Duration::minutes(50);
    clock.set(t_ep2_2);
    let ep2_second = service
        .submit_outage(&RawOutageReportInput {
            device_id: "device-postgis-00000004",
            location: chacao_location,
            hora_declarada: None,
            franja_habitual: Some("tarde"),
            tiempo_estimado_horas: Some(6.0),
        })
        .await
        .expect("episode 2 second distinct device should confirm outage");
    assert!(!ep2_second.solo_historico);
    assert_eq!(ep2_second.estado, CellStatus::SinLuzConfirmado);
    let ep2_ttl = t_ep2_2 + Duration::hours(12);
    assert_eq!(ep2_second.expiracion_ttl, Some(ep2_ttl));

    // Un solo restablecimiento en sin_luz_confirmado no cierra el episodio todavía.
    clock.set(t0 + Duration::minutes(55));
    let partial_rest = service
        .submit_restoration(&RawRestorationReportInput {
            device_id: "device-postgis-00000005",
            location: chacao_location,
        })
        .await
        .expect("first restoration on confirmed cell should succeed");
    assert_eq!(partial_rest.estado, CellStatus::SinLuzConfirmado);

    // 6. Expiración TTL inmediata on-write sin ejecutar ningún worker periódico:
    // al llegar exactamente a ep2_ttl, un nuevo reporte de caída abre episodio 3 en sin_luz_probable.
    clock.set(ep2_ttl);
    let ep3_first = service
        .submit_outage(&RawOutageReportInput {
            device_id: "device-postgis-00000006",
            location: chacao_location,
            hora_declarada: None,
            franja_habitual: Some("noche"),
            tiempo_estimado_horas: Some(2.5),
        })
        .await
        .expect("outage at exact TTL expiration must open a new probable episode");
    assert!(!ep3_first.solo_historico);
    assert_eq!(ep3_first.estado, CellStatus::SinLuzProbable);
    assert_eq!(ep3_first.origen_resolucion, None);
    assert_eq!(
        ep3_first.expiracion_ttl,
        Some(ep2_ttl + Duration::hours(12))
    );

    let db_cell: (String, i64, i32, Option<String>, Option<Decimal>, i32) = sqlx::query_as(
        "SELECT estado, episodio_id, reportes_episodio_count, franja_predominante, \
                tiempo_estimado_mediana, tiempo_estimado_muestras \
         FROM celdas_h3_estado WHERE h3_res8 = $1",
    )
    .bind(r1.h3_index.as_i64())
    .fetch_one(&pool)
    .await
    .expect("cell row should exist");
    assert_eq!(db_cell.0, "sin_luz_probable");
    assert_eq!(db_cell.1, 3);
    assert_eq!(db_cell.2, 1);
    assert_eq!(db_cell.3.as_deref(), Some("noche"));
    assert_eq!(db_cell.4.and_then(|d| d.to_f64()), Some(2.5));
    assert_eq!(db_cell.5, 1);

    pool.close().await;
}

#[tokio::test]
async fn twenty_concurrent_outage_reports_on_same_cell_serialize_without_race_conditions() {
    let (_guard, pool) = setup_db_with_fixtures(24).await;

    let base_time = Utc
        .with_ymd_and_hms(2026, 6, 15, 14, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(base_time));
    let hasher = Arc::new(HmacDeviceHasher::new(TEST_DEVICE_SALT).expect("valid salt"));
    let geo_resolver = Arc::new(
        PgGeoBoundaryResolver::new(pool.clone(), DEFAULT_COASTAL_TOLERANCE_METERS)
            .expect("valid tolerance"),
    );
    let repository = Arc::new(PgReportRepository::new(
        pool.clone(),
        ConsensusConfig::default(),
    ));
    let service = Arc::new(ReportService::new(clock, hasher, geo_resolver, repository));

    // Usar el centroide exacto de la celda H3 Res 8 de Chacao para garantizar que las 20 tareas
    // caigan exactamente sobre la misma celda H3 Res 8 simultáneamente.
    let target_cell = H3IndexRes8::from_point(GeoPoint::new(10.495, -66.845).expect("coords"))
        .expect("valid H3 Res 8");
    let target_centroid = target_cell.centroid();

    let mut join_set = JoinSet::new();
    for idx in 1..=20_u32 {
        let svc = Arc::clone(&service);
        let device_id = format!("concurrent-device-{idx:06}");
        // Pequeña perturbación de pocos metros alrededor del centroide para seguir en la misma celda H3 Res 8.
        let offset = (f64::from(idx) - 10.5) * 0.000_05;
        let lat = target_centroid.lat + offset;
        let lng = target_centroid.lng + offset;
        let est_hours = f64::from(idx); // 1.0 ..= 20.0 -> mediana exacta = (10 + 11)/2 = 10.5

        join_set.spawn(async move {
            svc.submit_outage(&RawOutageReportInput {
                device_id: &device_id,
                location: RawLocationInput {
                    origen: LocationOrigin::Gps,
                    lat: Some(lat),
                    lng: Some(lng),
                    h3_index: None,
                    sector_id: None,
                    parroquia_id: None,
                },
                hora_declarada: None,
                franja_habitual: Some("tarde"),
                tiempo_estimado_horas: Some(est_hours),
            })
            .await
        });
    }

    let mut succeeded = 0_usize;
    while let Some(task_res) = join_set.join_next().await {
        let report_res = task_res
            .expect("concurrent task should not panic")
            .expect("concurrent outage report should succeed without lock/serialization error");
        assert_eq!(report_res.h3_index, target_cell);
        assert!(!report_res.solo_historico);
        succeeded += 1;
    }
    assert_eq!(succeeded, 20);

    // Exactamente 1 fila en celdas_h3_estado, estado sin_luz_confirmado y conteo exacto == 20.
    let cell_rows: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM celdas_h3_estado WHERE h3_res8 = $1")
            .bind(target_cell.as_i64())
            .fetch_one(&pool)
            .await
            .expect("count celdas_h3_estado");
    assert_eq!(cell_rows, 1);

    let cell_summary: (String, i64, i32, Option<Decimal>, i32) = sqlx::query_as(
        "SELECT estado, episodio_id, reportes_episodio_count, tiempo_estimado_mediana, \
                tiempo_estimado_muestras \
         FROM celdas_h3_estado WHERE h3_res8 = $1",
    )
    .bind(target_cell.as_i64())
    .fetch_one(&pool)
    .await
    .expect("query celdas_h3_estado summary");
    assert_eq!(cell_summary.0, "sin_luz_confirmado");
    assert_eq!(cell_summary.1, 1);
    assert_eq!(cell_summary.2, 20);
    assert_eq!(cell_summary.3.and_then(|d| d.to_f64()), Some(10.5));
    assert_eq!(cell_summary.4, 20);

    let event_rows: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM reportes_eventos WHERE h3_res8 = $1 AND NOT solo_historico",
    )
    .bind(target_cell.as_i64())
    .fetch_one(&pool)
    .await
    .expect("count reportes_eventos");
    assert_eq!(event_rows, 20);

    pool.close().await;
}

#[tokio::test]
async fn database_stores_zero_user_gps_and_hashes_device_id_to_32_bytes() {
    let (_guard, pool) = setup_db_with_fixtures(8).await;

    let now = Utc
        .with_ymd_and_hms(2026, 6, 15, 18, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(now));
    let hasher = Arc::new(HmacDeviceHasher::new(TEST_DEVICE_SALT).expect("valid salt"));
    let geo_resolver = Arc::new(
        PgGeoBoundaryResolver::new(pool.clone(), DEFAULT_COASTAL_TOLERANCE_METERS)
            .expect("valid tolerance"),
    );
    let repository = Arc::new(PgReportRepository::new(
        pool.clone(),
        ConsensusConfig::default(),
    ));
    let service = ReportService::new(clock, hasher.clone(), geo_resolver, repository);

    let exact_user_lat = 10.495_321_9;
    let exact_user_lng = -66.845_765_4;
    let raw_device_id = "privacy-sensitive-device-id-987654321";

    let res = service
        .submit_outage(&RawOutageReportInput {
            device_id: raw_device_id,
            location: RawLocationInput {
                origen: LocationOrigin::Gps,
                lat: Some(exact_user_lat),
                lng: Some(exact_user_lng),
                h3_index: None,
                sector_id: None,
                parroquia_id: None,
            },
            hora_declarada: None,
            franja_habitual: Some("noche"),
            tiempo_estimado_horas: Some(3.25),
        })
        .await
        .expect("privacy test report should succeed");

    // 1. El centroide guardado en celdas_h3_estado corresponde al hexágono H3, jamás al GPS del usuario.
    let (stored_lng, stored_lat): (f64, f64) = sqlx::query_as(
        "SELECT ST_X(centroide), ST_Y(centroide) FROM celdas_h3_estado WHERE h3_res8 = $1",
    )
    .bind(res.h3_index.as_i64())
    .fetch_one(&pool)
    .await
    .expect("query stored centroide");

    let expected_centroid = res.h3_index.centroid();
    assert!((stored_lat - expected_centroid.lat).abs() < 1e-9);
    assert!((stored_lng - expected_centroid.lng).abs() < 1e-9);
    assert!(
        (stored_lat - exact_user_lat).abs() > 1e-4 || (stored_lng - exact_user_lng).abs() > 1e-4
    );

    // 2. El device_id almacenado en reportes_eventos es estrictamente el digest HMAC-SHA256 de 32 bytes.
    let stored_hash: Vec<u8> =
        sqlx::query_scalar("SELECT device_id_hash FROM reportes_eventos WHERE h3_res8 = $1")
            .bind(res.h3_index.as_i64())
            .fetch_one(&pool)
            .await
            .expect("query stored device_id_hash");

    let expected_hash = hasher.hash(raw_device_id).expect("hash device_id");
    assert_eq!(stored_hash.len(), 32);
    assert_eq!(stored_hash.as_slice(), expected_hash.as_bytes());
    assert_ne!(stored_hash.as_slice(), raw_device_id.as_bytes());

    pool.close().await;
}
