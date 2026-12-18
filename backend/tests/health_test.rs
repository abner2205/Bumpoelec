use std::collections::{HashMap, HashSet};
use std::time::Duration;

use axum::body::Body;
use axum::http::{Request, StatusCode};
use bumpoelec_backend::api::health::HealthResponse;
use bumpoelec_backend::api::{build_router, AppState};
use bumpoelec_backend::config::AppConfig;
use bumpoelec_backend::infrastructure::crypto::HmacDeviceHasher;
use bumpoelec_backend::infrastructure::db::{
    create_pool_with_options, run_migrations, DbPoolConfig,
};
use http_body_util::BodyExt;
use sqlx::postgres::PgPoolOptions;
use tower::ServiceExt;

const DEFAULT_LOCAL_TEST_DB_URL: &str =
    "postgres://bumpoelec:bumpoelec_dev_password@localhost:5432/bumpoelec";
const TEST_DEVICE_SALT: &str = "integration-test-salt-0123456789";

fn test_database_url() -> String {
    std::env::var("TEST_DATABASE_URL")
        .ok()
        .map(|v| v.trim().to_owned())
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| DEFAULT_LOCAL_TEST_DB_URL.to_owned())
}

fn test_config(database_url: &str) -> AppConfig {
    let env = HashMap::from([
        ("DATABASE_URL", database_url),
        ("DEVICE_HASH_SALT", TEST_DEVICE_SALT),
    ]);
    AppConfig::from_getter(|key| env.get(key).map(|v| (*v).to_owned()))
        .expect("test AppConfig should load")
}

#[tokio::test]
async fn migrations_create_schema_indexes_and_enforce_privacy_columns() {
    let db_url = test_database_url();
    let pool = create_pool_with_options(&db_url, DbPoolConfig::default())
        .await
        .expect("should connect to local PostGIS container");

    // Ejecutar dos veces para verificar idempotencia de migraciones SQLx.
    run_migrations(&pool)
        .await
        .expect("initial migrations should succeed");
    run_migrations(&pool)
        .await
        .expect("re-running migrations should be idempotent");

    // 1. Verificar extensiones requeridas.
    let extensions: HashSet<String> = sqlx::query_scalar(
        "SELECT extname FROM pg_extension WHERE extname IN ('postgis', 'pg_trgm', 'unaccent')",
    )
    .fetch_all(&pool)
    .await
    .expect("query pg_extension")
    .into_iter()
    .collect();
    for expected_ext in ["postgis", "pg_trgm", "unaccent"] {
        assert!(
            extensions.contains(expected_ext),
            "missing PostgreSQL extension: {expected_ext}"
        );
    }

    // 2. Verificar existencia de las 8 tablas del esquema inicial.
    let tables: HashSet<String> = sqlx::query_scalar(
        "SELECT table_name FROM information_schema.tables WHERE table_schema = 'public'",
    )
    .fetch_all(&pool)
    .await
    .expect("query information_schema.tables")
    .into_iter()
    .collect();

    let expected_tables = [
        "estados",
        "municipios",
        "parroquias",
        "sectores_osm",
        "infraestructura_electrica",
        "celdas_h3_estado",
        "reportes_eventos",
        "ingesta_auditoria",
    ];
    for table in expected_tables {
        assert!(tables.contains(table), "missing table: {table}");
    }

    // 3. Verificar índices críticos (espaciales GIST, geography 15 km, GIN trigram, TTL parcial y cooldown/consenso).
    let indexes: HashSet<String> =
        sqlx::query_scalar("SELECT indexname FROM pg_indexes WHERE schemaname = 'public'")
            .fetch_all(&pool)
            .await
            .expect("query pg_indexes")
            .into_iter()
            .collect();

    let expected_indexes = [
        "idx_estados_geom",
        "idx_estados_nombre_trgm",
        "idx_municipios_estado_id",
        "idx_municipios_geom",
        "idx_municipios_nombre_trgm",
        "idx_parroquias_municipio_id",
        "idx_parroquias_estado_id",
        "idx_parroquias_geom",
        "idx_parroquias_geom_geog",
        "idx_parroquias_nombre_trgm",
        "idx_sectores_osm_parroquia_id",
        "idx_sectores_osm_municipio_id",
        "idx_sectores_osm_estado_id",
        "idx_sectores_osm_h3_res8_ref",
        "idx_sectores_osm_geom",
        "idx_sectores_osm_nombre_trgm",
        "idx_infraestructura_electrica_geom",
        "idx_infraestructura_electrica_tipo",
        "idx_celdas_h3_estado_centroide",
        "idx_celdas_h3_estado_h3_res7",
        "idx_celdas_h3_estado_parroquia_id",
        "idx_celdas_h3_estado_municipio_id",
        "idx_celdas_h3_estado_estado_id",
        "idx_celdas_h3_ttl_activas",
        "idx_reportes_eventos_cooldown",
        "idx_reportes_eventos_consenso",
        "idx_ingesta_auditoria_ejecucion_id",
    ];
    for idx in expected_indexes {
        assert!(indexes.contains(idx), "missing index: {idx}");
    }

    // 4. Auditoría de privacidad (RF-16): reportes_eventos no debe tener GPS exacto ni device_id crudo.
    let report_columns: HashMap<String, String> = sqlx::query_as(
        "SELECT column_name, data_type FROM information_schema.columns \
         WHERE table_schema = 'public' AND table_name = 'reportes_eventos'",
    )
    .fetch_all(&pool)
    .await
    .expect("query reportes_eventos columns")
    .into_iter()
    .collect();

    for forbidden_col in [
        "lat",
        "lng",
        "lon",
        "latitude",
        "longitude",
        "geom",
        "coords",
        "gps",
        "device_id",
    ] {
        assert!(
            !report_columns.contains_key(forbidden_col),
            "reportes_eventos must not contain privacy-violating column: {forbidden_col}"
        );
    }
    assert_eq!(
        report_columns.get("device_id_hash").map(String::as_str),
        Some("bytea"),
        "reportes_eventos.device_id_hash must be BYTEA"
    );

    pool.close().await;
}

#[tokio::test]
async fn health_endpoint_returns_200_ok_when_postgis_is_healthy() {
    let db_url = test_database_url();
    let pool = create_pool_with_options(&db_url, DbPoolConfig::default())
        .await
        .expect("should connect to local PostGIS container");

    let config = test_config(&db_url);
    let hasher = HmacDeviceHasher::new(&config.device_hash_salt).expect("valid salt");
    let app = build_router(AppState::new(pool.clone(), config, hasher));

    let response = app
        .oneshot(
            Request::builder()
                .uri("/health")
                .body(Body::empty())
                .expect("valid request"),
        )
        .await
        .expect("router should respond");

    assert_eq!(response.status(), StatusCode::OK);

    let body_bytes = response
        .into_body()
        .collect()
        .await
        .expect("body collects")
        .to_bytes();
    let payload: HealthResponse =
        serde_json::from_slice(&body_bytes).expect("valid HealthResponse JSON");

    assert_eq!(
        payload,
        HealthResponse {
            status: "ok".to_owned(),
            db: "ok".to_owned(),
        }
    );

    pool.close().await;
}

#[tokio::test]
async fn health_endpoint_returns_503_when_database_is_unavailable() {
    let unreachable_url = "postgres://bumpoelec:invalid@127.0.0.1:1/bumpoelec";
    let pool = PgPoolOptions::new()
        .max_connections(1)
        .acquire_timeout(Duration::from_millis(300))
        .connect_lazy(unreachable_url)
        .expect("connect_lazy should construct pool without immediate connection");

    let config = test_config(unreachable_url);
    let hasher = HmacDeviceHasher::new(&config.device_hash_salt).expect("valid salt");
    let app = build_router(AppState::new(pool.clone(), config, hasher));

    let response = app
        .oneshot(
            Request::builder()
                .uri("/health")
                .body(Body::empty())
                .expect("valid request"),
        )
        .await
        .expect("router should respond");

    assert_eq!(response.status(), StatusCode::SERVICE_UNAVAILABLE);

    let body_bytes = response
        .into_body()
        .collect()
        .await
        .expect("body collects")
        .to_bytes();
    let payload: HealthResponse =
        serde_json::from_slice(&body_bytes).expect("valid HealthResponse JSON");

    assert_eq!(
        payload,
        HealthResponse {
            status: "degraded".to_owned(),
            db: "error".to_owned(),
        }
    );

    pool.close().await;
}
