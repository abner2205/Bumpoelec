use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, RwLock};
use std::time::Duration as StdDuration;

use axum::body::Body;
use axum::http::header::{
    ACCEPT_ENCODING, CACHE_CONTROL, CONTENT_ENCODING, CONTENT_TYPE, ETAG, IF_NONE_MATCH,
};
use axum::http::{Method, Request, StatusCode};
use axum::Router;
use bumpoelec_backend::api::{build_router, AppState};
use bumpoelec_backend::application::ports::Clock;
use bumpoelec_backend::config::{AppConfig, DEFAULT_COASTAL_TOLERANCE_METERS};
use bumpoelec_backend::infrastructure::crypto::HmacDeviceHasher;
use bumpoelec_backend::infrastructure::db::{
    create_pool_with_options, run_migrations, DbPoolConfig,
};
use bumpoelec_backend::infrastructure::ingestion::ingest_from_directory;
use bumpoelec_backend::infrastructure::ttl_job::spawn_ttl_worker;
use chrono::{DateTime, Duration, TimeZone, Utc};
use http_body_util::BodyExt;
use serde_json::{json, Value};
use sqlx::{Connection, PgConnection, PgPool};
use tokio::sync::{watch, Mutex};
use tower::ServiceExt;

const DEFAULT_LOCAL_TEST_DB_URL: &str =
    "postgres://bumpoelec:bumpoelec_dev_password@localhost:5432/bumpoelec";
const TEST_DEVICE_SALT: &str = "map-state-test-salt-012345678901";
/// Clave compartida de advisory lock de sesión entre binarios de integración.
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

fn test_config(database_url: &str, overrides: &[(&str, &str)]) -> AppConfig {
    let mut env = HashMap::from([
        ("DATABASE_URL", database_url),
        ("DEVICE_HASH_SALT", TEST_DEVICE_SALT),
    ]);
    for (k, v) in overrides {
        env.insert(*k, *v);
    }
    AppConfig::from_getter(|key| env.get(key).map(|v| (*v).to_owned()))
        .expect("test AppConfig should load")
}

async fn setup_db_with_fixtures() -> (CrossBinaryDbGuard, PgPool, String) {
    let db_url = test_database_url();
    let guard = CrossBinaryDbGuard::acquire(&db_url).await;

    let pool = create_pool_with_options(
        &db_url,
        DbPoolConfig {
            max_connections: 12,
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

    (guard, pool, db_url)
}

fn build_test_app_and_state(
    pool: &PgPool,
    config: AppConfig,
    clock: Arc<dyn Clock>,
) -> (Router, AppState) {
    let hasher = HmacDeviceHasher::new(&config.device_hash_salt).expect("valid salt");
    let state = AppState::with_clock(pool.clone(), config, hasher, clock);
    let router = build_router(state.clone());
    (router, state)
}

async fn post_json(
    app: &Router,
    uri: &str,
    payload: &Value,
    extra_headers: &[(&str, &str)],
) -> (StatusCode, axum::http::HeaderMap, Value) {
    let body = serde_json::to_string(payload).expect("serialize json");
    let mut builder = Request::builder()
        .method(Method::POST)
        .uri(uri)
        .header(CONTENT_TYPE, "application/json");
    for (k, v) in extra_headers {
        builder = builder.header(*k, *v);
    }
    let req = builder.body(Body::from(body)).expect("valid request");
    let response = app
        .clone()
        .oneshot(req)
        .await
        .expect("router should respond");
    let status = response.status();
    let headers = response.headers().clone();
    let bytes = response
        .into_body()
        .collect()
        .await
        .expect("body collects")
        .to_bytes();
    let json: Value = serde_json::from_slice(&bytes).expect("valid JSON response");
    (status, headers, json)
}

async fn get_raw(
    app: &Router,
    uri: &str,
    extra_headers: &[(&str, &str)],
) -> (StatusCode, axum::http::HeaderMap, Vec<u8>) {
    let mut builder = Request::builder().method(Method::GET).uri(uri);
    for (k, v) in extra_headers {
        builder = builder.header(*k, *v);
    }
    let req = builder.body(Body::empty()).expect("valid request");
    let response = app
        .clone()
        .oneshot(req)
        .await
        .expect("router should respond");
    let status = response.status();
    let headers = response.headers().clone();
    let bytes = response
        .into_body()
        .collect()
        .await
        .expect("body collects")
        .to_bytes()
        .to_vec();
    (status, headers, bytes)
}

async fn get_json(
    app: &Router,
    uri: &str,
    extra_headers: &[(&str, &str)],
) -> (StatusCode, axum::http::HeaderMap, Value, String) {
    let (status, headers, bytes) = get_raw(app, uri, extra_headers).await;
    let text = String::from_utf8_lossy(&bytes).into_owned();
    let json: Value = serde_json::from_slice(&bytes)
        .unwrap_or_else(|err| panic!("expected JSON body (status {status}, got '{text}'): {err}"));
    (status, headers, json, text)
}

fn find_item_by<'a>(items: &'a [Value], key: &str, expected: &str) -> &'a Value {
    items
        .iter()
        .find(|item| item.get(key).and_then(Value::as_str) == Some(expected))
        .unwrap_or_else(|| panic!("expected item with {key} == '{expected}' in {items:?}"))
}

#[tokio::test]
async fn map_state_supports_all_five_levels_metrics_reset_percentages_and_omits_sin_datos_in_h3() {
    let (_guard, pool, db_url) = setup_db_with_fixtures().await;
    let t0 = Utc
        .with_ymd_and_hms(2026, 6, 15, 12, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(t0));
    let (app, _state) = build_test_app_and_state(&pool, test_config(&db_url, &[]), clock.clone());

    // 0. Con BD territorial sin reportes todavía:
    //    - Niveles H3 devuelven lista vacía (omitiendo `sin_datos`).
    //    - Niveles administrativos devuelven todo el país en `sin_datos` con 0.0%.
    let (s_h8_empty, _, j_h8_empty, _) = get_json(
        &app,
        "/api/v1/map/state?level=h3_res8&bbox=-66.95,10.44,-66.72,10.55",
        &[],
    )
    .await;
    assert_eq!(s_h8_empty, StatusCode::OK);
    assert_eq!(j_h8_empty["level"], "h3_res8");
    assert_eq!(
        j_h8_empty["items"].as_array().expect("items array").len(),
        0
    );

    let (s_h7_empty, _, j_h7_empty, _) = get_json(
        &app,
        "/api/v1/map/state?level=h3_res7&bbox=-67.1,10.3,-66.5,10.7",
        &[],
    )
    .await;
    assert_eq!(s_h7_empty, StatusCode::OK);
    assert_eq!(
        j_h7_empty["items"].as_array().expect("items array").len(),
        0
    );

    let (s_est_empty, _, j_est_empty, _) =
        get_json(&app, "/api/v1/map/state?level=estado", &[]).await;
    assert_eq!(s_est_empty, StatusCode::OK);
    let est_empty_items = j_est_empty["items"].as_array().expect("estados array");
    assert_eq!(est_empty_items.len(), 4);
    for est in est_empty_items {
        assert_eq!(est["estado"], "sin_datos");
        assert_eq!(est["conteos"]["celdas_con_datos"], 0);
        assert_eq!(est["porcentaje_afectacion"], 0.0);
        assert!(est.get("ultima_actualizacion").is_none());
        assert!(est.get("origen_resolucion").is_none());
    }

    // 1. Creamos 3 celdas distintas en Miranda (VE15):
    //    - Celda A (Chacao, 10.495, -66.845): 2 dispositivos -> `sin_luz_confirmado`
    //      con franja `mañana` (normalizada a `manana`) y mediana de [3.0, 5.0] = 4.0 (2 muestras).
    //    - Celda B (Petare, 10.485, -66.780): 1 dispositivo -> `sin_luz_probable`
    //    - Celda C (Petare este, 10.505, -66.760): restablecimiento -> `con_luz` (`comunitario`)
    //    Esto da en Miranda: 1 confirmado + 1 probable + 1 con_luz = 3 celdas -> 66.67% afectación!
    let dev_a1 = "map-test-device-alpha-00001";
    let dev_a2 = "map-test-device-bravo-00002";
    let (s, _, r_a1) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": dev_a1,
            "origen": "gps",
            "lat": 10.4951234,
            "lng": -66.8456789,
            "franja_habitual": "mañana",
            "tiempo_estimado_horas": 3.0
        }),
        &[],
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    let cell_a = r_a1["h3_index"].as_str().expect("h3_index").to_owned();
    let cell_a_res7 = r_a1["h3_res7"].as_str().expect("h3_res7").to_owned();

    clock.set(t0 + Duration::minutes(10));
    let (s, _, r_a2) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": dev_a2,
            "origen": "manual",
            "h3_index": cell_a,
            "franja_habitual": "manana",
            "tiempo_estimado_horas": 5.0
        }),
        &[],
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(r_a2["estado"], "sin_luz_confirmado");

    clock.set(t0 + Duration::minutes(12));
    let (s, _, r_b) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "map-test-device-charlie-003",
            "origen": "gps",
            "lat": 10.485,
            "lng": -66.780,
            "franja_habitual": "tarde",
            "tiempo_estimado_horas": 2.5
        }),
        &[],
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    let cell_b = r_b["h3_index"].as_str().expect("h3_index B").to_owned();
    assert_ne!(cell_b, cell_a);

    clock.set(t0 + Duration::minutes(15));
    let (s, _, r_c) = post_json(
        &app,
        "/api/v1/reports/restoration",
        &json!({
            "device_id": "map-test-device-delta-00004",
            "origen": "gps",
            "lat": 10.505,
            "lng": -66.760
        }),
        &[],
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    let cell_c = r_c["h3_index"].as_str().expect("h3_index C").to_owned();
    assert_ne!(cell_c, cell_b);

    // 2. Nivel `h3_res8`: verifica métricas activas, omisión de sin_datos y cero GPS/device_id.
    let (s_h8, _, j_h8, raw_h8) = get_json(
        &app,
        "/api/v1/map/state?level=h3_res8&bbox=-66.90,10.45,-66.72,10.54",
        &[],
    )
    .await;
    assert_eq!(s_h8, StatusCode::OK);
    assert_eq!(j_h8["level"], "h3_res8");
    assert!(!raw_h8.contains(dev_a1));
    assert!(!raw_h8.contains("10.4951234"));
    assert!(!raw_h8.contains("-66.8456789"));

    let h8_items = j_h8["items"].as_array().expect("h3_res8 items");
    assert_eq!(h8_items.len(), 3);

    let item_a = find_item_by(h8_items, "id", &cell_a);
    assert_eq!(item_a["h3_res7"], cell_a_res7);
    assert_eq!(item_a["estado"], "sin_luz_confirmado");
    assert!(item_a.get("origen_resolucion").is_none());
    assert_eq!(item_a["reportes_episodio_count"], 2);
    assert_eq!(item_a["franja_habitual_predominante"], "manana");
    assert_eq!(item_a["tiempo_estimado_mediana"], 4.0);
    assert_eq!(item_a["tiempo_estimado_muestras"], 2);
    assert!(item_a["expiracion_ttl"].as_str().is_some());
    assert!(item_a["ultima_actualizacion"].as_str().is_some());

    let item_c = find_item_by(h8_items, "id", &cell_c);
    assert_eq!(item_c["estado"], "con_luz");
    assert_eq!(item_c["origen_resolucion"], "comunitario");
    assert_eq!(item_c["reportes_episodio_count"], 0);
    assert_eq!(item_c["tiempo_estimado_muestras"], 0);
    assert!(item_c.get("franja_habitual_predominante").is_none());
    assert!(item_c.get("tiempo_estimado_mediana").is_none());
    assert!(item_c.get("expiracion_ttl").is_none());

    // 3. Nivel `h3_res7`: agrega sin colapsar `origen_resolucion`, omite hexágonos sin datos.
    let (s_h7, _, j_h7, _) = get_json(
        &app,
        "/api/v1/map/state?level=h3_res7&bbox=-66.95,10.44,-66.70,10.55",
        &[],
    )
    .await;
    assert_eq!(s_h7, StatusCode::OK);
    let h7_items = j_h7["items"].as_array().expect("h3_res7 items");
    assert!(!h7_items.is_empty());
    let h7_a = find_item_by(h7_items, "id", &cell_a_res7);
    assert_eq!(h7_a["estado"], "sin_luz_confirmado");
    assert!(h7_a["conteos"]["sin_luz_confirmado"].as_u64().unwrap_or(0) >= 1);
    assert!(h7_a.get("origen_resolucion").is_none());
    assert!(h7_a["ultima_actualizacion"].as_str().is_some());

    // 4. Nivel `estado` (país completo sin bbox): Miranda = 66.67%, Dependencias Federales = sin_datos 0.0%.
    let (s_est, _, j_est, _) = get_json(&app, "/api/v1/map/state?level=estado", &[]).await;
    assert_eq!(s_est, StatusCode::OK);
    let est_items = j_est["items"].as_array().expect("estados");
    assert_eq!(est_items.len(), 4);

    let miranda = find_item_by(est_items, "pcode", "VE15");
    assert_eq!(miranda["nombre"], "Miranda");
    assert_eq!(miranda["estado"], "sin_luz_confirmado");
    assert_eq!(miranda["conteos"]["sin_luz_confirmado"], 1);
    assert_eq!(miranda["conteos"]["sin_luz_probable"], 1);
    assert_eq!(miranda["conteos"]["con_luz"], 1);
    assert_eq!(miranda["conteos"]["celdas_con_datos"], 3);
    assert_eq!(miranda["porcentaje_afectacion"], 66.67);
    assert!(miranda["ultima_actualizacion"].as_str().is_some());
    assert!(miranda.get("origen_resolucion").is_none());

    let dep_fed = find_item_by(est_items, "pcode", "VE24");
    assert_eq!(dep_fed["estado"], "sin_datos");
    assert_eq!(dep_fed["conteos"]["celdas_con_datos"], 0);
    assert_eq!(dep_fed["porcentaje_afectacion"], 0.0);
    assert!(dep_fed.get("ultima_actualizacion").is_none());

    // 5. Nivel `estado` filtrado por `bbox` (solo Los Roques -> devuelve únicamente VE24).
    let (s_est_bbox, _, j_est_bbox, _) = get_json(
        &app,
        "/api/v1/map/state?level=estado&bbox=-66.75,11.80,-66.60,11.98",
        &[],
    )
    .await;
    assert_eq!(s_est_bbox, StatusCode::OK);
    let est_bbox_items = j_est_bbox["items"].as_array().expect("filtered estados");
    assert_eq!(est_bbox_items.len(), 1);
    assert_eq!(est_bbox_items[0]["pcode"], "VE24");

    // 6. Nivel `municipio` (país completo): Chacao = 100%, Sucre = 50% (1 probable + 1 con_luz).
    let (s_mun, _, j_mun, _) = get_json(&app, "/api/v1/map/state?level=municipio", &[]).await;
    assert_eq!(s_mun, StatusCode::OK);
    let mun_items = j_mun["items"].as_array().expect("municipios");
    assert_eq!(mun_items.len(), 5);

    let chacao_mun = find_item_by(mun_items, "pcode", "VE1505");
    assert_eq!(chacao_mun["estado"], "sin_luz_confirmado");
    assert_eq!(chacao_mun["conteos"]["celdas_con_datos"], 1);
    assert_eq!(chacao_mun["porcentaje_afectacion"], 100.0);
    assert!(chacao_mun.get("origen_resolucion").is_none());

    let sucre_mun = find_item_by(mun_items, "pcode", "VE1519");
    assert_eq!(sucre_mun["estado"], "sin_luz_probable");
    assert_eq!(sucre_mun["conteos"]["sin_luz_probable"], 1);
    assert_eq!(sucre_mun["conteos"]["con_luz"], 1);
    assert_eq!(sucre_mun["conteos"]["celdas_con_datos"], 2);
    assert_eq!(sucre_mun["porcentaje_afectacion"], 50.0);

    // 7. Nivel `parroquia`: Petare (VE151904) = sin_luz_probable, 50.0%; Chacao (VE150501) = sin_luz_confirmado, 100.0%.
    let (s_parr, _, j_parr, _) = get_json(&app, "/api/v1/map/state?level=parroquia", &[]).await;
    assert_eq!(s_parr, StatusCode::OK);
    let parr_items = j_parr["items"].as_array().expect("parroquias");
    assert_eq!(parr_items.len(), 6);
    let petare = find_item_by(parr_items, "pcode", "VE151904");
    assert_eq!(petare["estado"], "sin_luz_probable");
    assert_eq!(petare["porcentaje_afectacion"], 50.0);
    assert!(petare.get("origen_resolucion").is_none());

    // 8. Al restablecer la celda B (1 dispositivo en `sin_luz_probable`), sus métricas se reinician a cero.
    clock.set(t0 + Duration::minutes(20));
    let (s_rb, _, _) = post_json(
        &app,
        "/api/v1/reports/restoration",
        &json!({
            "device_id": "map-test-device-echo-000005",
            "origen": "manual",
            "h3_index": cell_b
        }),
        &[],
    )
    .await;
    assert_eq!(s_rb, StatusCode::OK);

    let (s_h8_after, _, j_h8_after, _) = get_json(
        &app,
        "/api/v1/map/state?level=h3_res8&bbox=-66.90,10.45,-66.72,10.54",
        &[],
    )
    .await;
    assert_eq!(s_h8_after, StatusCode::OK);
    let item_b_after = find_item_by(
        j_h8_after["items"].as_array().expect("items"),
        "id",
        &cell_b,
    );
    assert_eq!(item_b_after["estado"], "con_luz");
    assert_eq!(item_b_after["origen_resolucion"], "comunitario");
    assert_eq!(item_b_after["reportes_episodio_count"], 0);
    assert_eq!(item_b_after["tiempo_estimado_muestras"], 0);
    assert!(item_b_after.get("franja_habitual_predominante").is_none());
    assert!(item_b_after.get("tiempo_estimado_mediana").is_none());
    assert!(item_b_after.get("expiracion_ttl").is_none());

    // Y en Miranda ahora 1 confirmado + 2 con_luz = 33.33% afectación!
    let (_, _, j_est_after, _) = get_json(&app, "/api/v1/map/state?level=estado", &[]).await;
    let miranda_after = find_item_by(
        j_est_after["items"].as_array().expect("estados"),
        "pcode",
        "VE15",
    );
    assert_eq!(miranda_after["porcentaje_afectacion"], 33.33);

    pool.close().await;
}

#[tokio::test]
async fn map_state_rejects_invalid_level_and_invalid_or_excessive_bbox_with_400() {
    let (_guard, pool, db_url) = setup_db_with_fixtures().await;
    let t0 = Utc
        .with_ymd_and_hms(2026, 6, 15, 12, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(t0));
    let (app, _state) = build_test_app_and_state(&pool, test_config(&db_url, &[]), clock);

    let invalid_uris = [
        // Falta level o level desconocido.
        "/api/v1/map/state",
        "/api/v1/map/state?level=pais",
        // Falta bbox en niveles H3.
        "/api/v1/map/state?level=h3_res8",
        "/api/v1/map/state?level=h3_res7",
        // bbox malformado o no numérico o NaN.
        "/api/v1/map/state?level=h3_res8&bbox=invalid",
        "/api/v1/map/state?level=h3_res8&bbox=-66.9,10.4,-66.8",
        "/api/v1/map/state?level=h3_res8&bbox=NaN,10.4,-66.8,10.5",
        // bbox invertido (min >= max).
        "/api/v1/map/state?level=h3_res8&bbox=-66.8,10.4,-66.9,10.5",
        "/api/v1/map/state?level=estado&bbox=-66.9,10.5,-66.8,10.5",
        // bbox fuera de WGS84.
        "/api/v1/map/state?level=h3_res8&bbox=-181.0,10.4,-180.5,10.5",
        "/api/v1/map/state?level=estado&bbox=-67.0,-95.0,-66.0,10.0",
        // Área excesiva para h3_res8 (area = 1.0 > 0.5).
        "/api/v1/map/state?level=h3_res8&bbox=-67.0,10.0,-66.0,11.0",
        // Área excesiva para h3_res7 (area = 20.0 > 12.0).
        "/api/v1/map/state?level=h3_res7&bbox=-70.0,6.0,-66.0,11.0",
    ];

    for uri in invalid_uris {
        let (status, _, json, _) = get_json(&app, uri, &[]).await;
        assert_eq!(
            status,
            StatusCode::BAD_REQUEST,
            "expected 400 Bad Request for {uri}"
        );
        assert_eq!(
            json["error"]["code"], "VALIDATION_ERROR",
            "expected VALIDATION_ERROR for {uri}"
        );
        assert_eq!(json["error"]["retryable"], false);
    }

    pool.close().await;
}

#[tokio::test]
async fn map_state_supports_etag_304_invalidation_on_write_gzip_and_is_exempt_from_write_rate_limit(
) {
    let (_guard, pool, db_url) = setup_db_with_fixtures().await;
    let t0 = Utc
        .with_ymd_and_hms(2026, 6, 15, 13, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(t0));
    let cfg = test_config(
        &db_url,
        &[
            ("TRUST_PROXY", "true"),
            ("RATE_LIMIT_IP_MAX", "2"),
            ("RATE_LIMIT_IP_WINDOW_SECS", "60"),
        ],
    );
    let (app, state) = build_test_app_and_state(&pool, cfg, clock.clone());

    let uri = "/api/v1/map/state?level=estado";
    let version_initial = state.map_cache.current_version();

    // 1. Primera consulta: 200 OK con ETag y Cache-Control: public, max-age=5.
    let (s1, h1, _, _) = get_json(&app, uri, &[]).await;
    assert_eq!(s1, StatusCode::OK);
    let etag1 = h1
        .get(ETAG)
        .and_then(|v| v.to_str().ok())
        .expect("ETag header must be present")
        .to_owned();
    assert_eq!(
        h1.get(CACHE_CONTROL).and_then(|v| v.to_str().ok()),
        Some("public, max-age=5")
    );

    // 2. If-None-Match exacto, lista separada por comas y comodín '*' -> 304 Not Modified con cuerpo vacío.
    for inm in [
        etag1.as_str(),
        &format!("\"v0-deadbeef\", {etag1}, \"v9-cafebabe\""),
        "*",
    ] {
        let (s_304, h_304, body_304) = get_raw(&app, uri, &[(IF_NONE_MATCH.as_str(), inm)]).await;
        assert_eq!(
            s_304,
            StatusCode::NOT_MODIFIED,
            "expected 304 for If-None-Match={inm}"
        );
        assert!(body_304.is_empty(), "304 response body must be empty");
        assert_eq!(
            h_304.get(ETAG).and_then(|v| v.to_str().ok()),
            Some(etag1.as_str())
        );
    }

    // 3. Un nuevo reporte invalida automáticamente la caché y avanza state_version -> 200 OK con nuevo ETag.
    let (s_rep, _, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "etag-writer-device-00000001",
            "origen": "gps",
            "lat": 10.495,
            "lng": -66.845
        }),
        &[("x-forwarded-for", "190.10.20.30")],
    )
    .await;
    assert_eq!(s_rep, StatusCode::OK);
    assert!(state.map_cache.current_version() > version_initial);

    let (s2, h2, j2, _) = get_json(&app, uri, &[(IF_NONE_MATCH.as_str(), etag1.as_str())]).await;
    assert_eq!(s2, StatusCode::OK);
    let etag2 = h2
        .get(ETAG)
        .and_then(|v| v.to_str().ok())
        .expect("new ETag must be present")
        .to_owned();
    assert_ne!(etag2, etag1);
    let miranda = find_item_by(j2["items"].as_array().expect("estados"), "pcode", "VE15");
    assert_eq!(miranda["estado"], "sin_luz_probable");

    // 4. Agotamos el límite de escritura de la IP (max 2) y verificamos que GET /api/v1/map/state sigue 200 OK.
    let _ = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "etag-writer-device-00000002",
            "origen": "gps",
            "lat": 10.495,
            "lng": -66.885
        }),
        &[("x-forwarded-for", "190.10.20.30")],
    )
    .await;
    let (s_429, _, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "etag-writer-device-00000003",
            "origen": "gps",
            "lat": 10.60,
            "lng": -66.95
        }),
        &[("x-forwarded-for", "190.10.20.30")],
    )
    .await;
    assert_eq!(s_429, StatusCode::TOO_MANY_REQUESTS);

    let (s_read_ok, _, _, _) = get_json(&app, uri, &[("x-forwarded-for", "190.10.20.30")]).await;
    assert_eq!(s_read_ok, StatusCode::OK);

    // 5. Compresión HTTP gzip disponible en /api/v1/map/state.
    let (s_gz, h_gz, gz_bytes) = get_raw(&app, uri, &[(ACCEPT_ENCODING.as_str(), "gzip")]).await;
    assert_eq!(s_gz, StatusCode::OK);
    assert_eq!(
        h_gz.get(CONTENT_ENCODING).and_then(|v| v.to_str().ok()),
        Some("gzip")
    );
    // Firma mágica gzip: 0x1f, 0x8b.
    assert!(gz_bytes.len() >= 2 && gz_bytes[0] == 0x1f && gz_bytes[1] == 0x8b);

    pool.close().await;
}

#[tokio::test]
async fn ttl_on_read_consistency_and_ttl_worker_batch_materialization_work_end_to_end() {
    let (_guard, pool, db_url) = setup_db_with_fixtures().await;
    let t0 = Utc
        .with_ymd_and_hms(2026, 6, 15, 8, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(t0));
    let (app, state) = build_test_app_and_state(&pool, test_config(&db_url, &[]), clock.clone());

    // 1. Creamos una celda confirmada con métricas activas y TTL = t0 + 12h.
    let (s1, _, r1) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "ttl-e2e-device-alpha-000001",
            "origen": "gps",
            "lat": 10.495,
            "lng": -66.845,
            "franja_habitual": "noche",
            "tiempo_estimado_horas": 6.0
        }),
        &[],
    )
    .await;
    assert_eq!(s1, StatusCode::OK);
    let cell_h3 = r1["h3_index"].as_str().expect("h3_index").to_owned();
    let expected_ttl = t0 + Duration::hours(12);

    clock.set(t0 + Duration::minutes(5));
    let (s2, _, r2) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "ttl-e2e-device-bravo-000002",
            "origen": "manual",
            "h3_index": cell_h3,
            "franja_habitual": "noche",
            "tiempo_estimado_horas": 8.0
        }),
        &[],
    )
    .await;
    assert_eq!(s2, StatusCode::OK);
    assert_eq!(r2["estado"], "sin_luz_confirmado");
    let updated_ttl = t0 + Duration::minutes(5) + Duration::hours(12);
    assert_ne!(updated_ttl, expected_ttl);

    // 2. Calentamos la caché en h3_res8, h3_res7 y estado antes del vencimiento TTL.
    let uri_h8 = "/api/v1/map/state?level=h3_res8&bbox=-66.90,10.45,-66.80,10.55";
    let uri_h7 = "/api/v1/map/state?level=h3_res7&bbox=-66.95,10.44,-66.75,10.55";
    let uri_est = "/api/v1/map/state?level=estado";

    let (s_warm8, h_warm8, j_warm8, _) = get_json(&app, uri_h8, &[]).await;
    assert_eq!(s_warm8, StatusCode::OK);
    assert_eq!(j_warm8["items"][0]["estado"], "sin_luz_confirmado");
    assert_eq!(j_warm8["items"][0]["reportes_episodio_count"], 2);
    let etag_warm8 = h_warm8
        .get(ETAG)
        .and_then(|v| v.to_str().ok())
        .expect("etag h8")
        .to_owned();

    let (_, h_warm7, j_warm7, _) = get_json(&app, uri_h7, &[]).await;
    assert_eq!(j_warm7["items"][0]["estado"], "sin_luz_confirmado");
    let etag_warm7 = h_warm7
        .get(ETAG)
        .and_then(|v| v.to_str().ok())
        .expect("etag h7")
        .to_owned();

    let (_, h_warm_est, j_warm_est, _) = get_json(&app, uri_est, &[]).await;
    let miranda_warm = find_item_by(
        j_warm_est["items"].as_array().expect("estados"),
        "pcode",
        "VE15",
    );
    assert_eq!(miranda_warm["estado"], "sin_luz_confirmado");
    assert_eq!(miranda_warm["porcentaje_afectacion"], 100.0);
    let etag_warm_est = h_warm_est
        .get(ETAG)
        .and_then(|v| v.to_str().ok())
        .expect("etag est")
        .to_owned();

    // 3. Avanzamos el reloj más allá de 12 h SIN correr el worker Tokio y con la caché caliente (<5s reales)!
    clock.set(updated_ttl + Duration::seconds(1));

    // Confirmamos que en BD la fila aún sigue en `sin_luz_confirmado` (el worker no ha corrido).
    let db_estado_before: String =
        sqlx::query_scalar("SELECT estado FROM celdas_h3_estado LIMIT 1")
            .fetch_one(&pool)
            .await
            .expect("cell exists");
    assert_eq!(db_estado_before, "sin_luz_confirmado");

    // 3a. h3_res8: responde inmediatamente 200 OK (NO 304 obsoleto!), con `con_luz`, `ttl_automatico`,
    //     métricas reiniciadas y nuevo ETag.
    let (s_exp8, h_exp8, j_exp8, _) = get_json(
        &app,
        uri_h8,
        &[(IF_NONE_MATCH.as_str(), etag_warm8.as_str())],
    )
    .await;
    assert_eq!(s_exp8, StatusCode::OK);
    let etag_exp8 = h_exp8
        .get(ETAG)
        .and_then(|v| v.to_str().ok())
        .expect("new etag h8");
    assert_ne!(etag_exp8, etag_warm8);
    let cell_exp = &j_exp8["items"][0];
    assert_eq!(cell_exp["estado"], "con_luz");
    assert_eq!(cell_exp["origen_resolucion"], "ttl_automatico");
    assert_eq!(cell_exp["reportes_episodio_count"], 0);
    assert_eq!(cell_exp["tiempo_estimado_muestras"], 0);
    assert!(cell_exp.get("franja_habitual_predominante").is_none());
    assert!(cell_exp.get("tiempo_estimado_mediana").is_none());
    assert!(cell_exp.get("expiracion_ttl").is_none());

    // 3b. h3_res7 y estado: también reflejan inmediatamente `con_luz` y 0.0% afectación con nuevo ETag.
    let (s_exp7, h_exp7, j_exp7, _) = get_json(
        &app,
        uri_h7,
        &[(IF_NONE_MATCH.as_str(), etag_warm7.as_str())],
    )
    .await;
    assert_eq!(s_exp7, StatusCode::OK);
    assert_ne!(
        h_exp7.get(ETAG).and_then(|v| v.to_str().ok()),
        Some(etag_warm7.as_str())
    );
    assert_eq!(j_exp7["items"][0]["estado"], "con_luz");
    assert_eq!(j_exp7["items"][0]["conteos"]["con_luz"], 1);
    assert_eq!(j_exp7["items"][0]["porcentaje_afectacion"], 0.0);

    let (s_exp_est, h_exp_est, j_exp_est, _) = get_json(
        &app,
        uri_est,
        &[(IF_NONE_MATCH.as_str(), etag_warm_est.as_str())],
    )
    .await;
    assert_eq!(s_exp_est, StatusCode::OK);
    assert_ne!(
        h_exp_est.get(ETAG).and_then(|v| v.to_str().ok()),
        Some(etag_warm_est.as_str())
    );
    let miranda_exp = find_item_by(
        j_exp_est["items"].as_array().expect("estados"),
        "pcode",
        "VE15",
    );
    assert_eq!(miranda_exp["estado"], "con_luz");
    assert_eq!(miranda_exp["conteos"]["con_luz"], 1);
    assert_eq!(miranda_exp["porcentaje_afectacion"], 0.0);

    // 4. Ejecutamos `TtlService::run_once()`: materializa en BD e incrementa `state_version`.
    let version_before_worker = state.map_cache.current_version();
    let expired_count = state
        .ttl_service
        .run_once()
        .await
        .expect("TtlService::run_once should succeed");
    assert_eq!(expired_count, 1);
    assert_eq!(state.map_cache.current_version(), version_before_worker + 1);

    #[derive(sqlx::FromRow)]
    struct PersistedExpiredCellRow {
        estado: String,
        origen_resolucion: Option<String>,
        expiracion_ttl_at: Option<DateTime<Utc>>,
        ultimo_restablecimiento_at: Option<DateTime<Utc>>,
        reportes_episodio_count: i32,
        franja_predominante: Option<String>,
        mediana_is_null: bool,
        tiempo_estimado_muestras: i32,
    }

    let persisted: PersistedExpiredCellRow = sqlx::query_as(
        "SELECT estado, origen_resolucion, expiracion_ttl_at, ultimo_restablecimiento_at, \
                reportes_episodio_count, franja_predominante, \
                tiempo_estimado_mediana IS NULL AS mediana_is_null, \
                tiempo_estimado_muestras \
         FROM celdas_h3_estado LIMIT 1",
    )
    .fetch_one(&pool)
    .await
    .expect("expired cell row");

    assert_eq!(persisted.estado, "con_luz");
    assert_eq!(
        persisted.origen_resolucion.as_deref(),
        Some("ttl_automatico")
    );
    assert_eq!(persisted.expiracion_ttl_at, None);
    assert_eq!(persisted.ultimo_restablecimiento_at, Some(updated_ttl));
    assert_eq!(persisted.reportes_episodio_count, 0);
    assert_eq!(persisted.franja_predominante, None);
    assert!(persisted.mediana_is_null);
    assert_eq!(persisted.tiempo_estimado_muestras, 0);

    // Una segunda corrida inmediata no expira nada ni incrementa `state_version`.
    let version_after_first = state.map_cache.current_version();
    let expired_second = state
        .ttl_service
        .run_once()
        .await
        .expect("second run_once should succeed");
    assert_eq!(expired_second, 0);
    assert_eq!(state.map_cache.current_version(), version_after_first);

    // 5. Verificamos `spawn_ttl_worker` con otra celda vencida y shutdown limpio.
    let t_new = updated_ttl + Duration::minutes(10);
    clock.set(t_new);
    let (s_new, _, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "ttl-worker-device-charlie-03",
            "origen": "gps",
            "lat": 10.60,
            "lng": -66.95
        }),
        &[],
    )
    .await;
    assert_eq!(s_new, StatusCode::OK);

    // Avanzamos reloj 12h + 1s para que el worker Tokio la expire en segundo plano.
    clock.set(t_new + Duration::hours(12) + Duration::seconds(1));
    let (shutdown_tx, shutdown_rx) = watch::channel(false);
    let handle = spawn_ttl_worker(
        state.ttl_service.clone(),
        StdDuration::from_millis(20),
        shutdown_rx,
    );

    tokio::time::timeout(StdDuration::from_secs(3), async {
        loop {
            let active_remaining: i64 = sqlx::query_scalar(
                "SELECT COUNT(*) FROM celdas_h3_estado WHERE estado IN ('sin_luz_probable', 'sin_luz_confirmado')",
            )
            .fetch_one(&pool)
            .await
            .expect("count active");
            if active_remaining == 0 {
                break;
            }
            tokio::time::sleep(StdDuration::from_millis(15)).await;
        }
    })
    .await
    .expect("spawn_ttl_worker should materialize expired cell promptly");

    shutdown_tx.send(true).expect("send shutdown");
    tokio::time::timeout(StdDuration::from_secs(2), handle)
        .await
        .expect("worker should stop promptly")
        .expect("worker should not panic");

    pool.close().await;
}
