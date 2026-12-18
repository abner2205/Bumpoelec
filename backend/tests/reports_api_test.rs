use std::collections::HashMap;
use std::io;
use std::path::PathBuf;
use std::sync::{Arc, Mutex as StdMutex, RwLock};
use std::time::Duration as StdDuration;

use axum::body::Body;
use axum::http::header::{CONTENT_TYPE, RETRY_AFTER};
use axum::http::{Method, Request, StatusCode};
use axum::Router;
use bumpoelec_backend::api::privacy_layer::REQUEST_ID_HEADER;
use bumpoelec_backend::api::{build_router, AppState};
use bumpoelec_backend::application::ports::Clock;
use bumpoelec_backend::config::{AppConfig, DEFAULT_COASTAL_TOLERANCE_METERS};
use bumpoelec_backend::domain::types::{GeoPoint, H3IndexRes8};
use bumpoelec_backend::infrastructure::crypto::HmacDeviceHasher;
use bumpoelec_backend::infrastructure::db::{
    create_pool_with_options, run_migrations, DbPoolConfig,
};
use bumpoelec_backend::infrastructure::ingestion::ingest_from_directory;
use chrono::{DateTime, Duration, TimeZone, Utc};
use http_body_util::BodyExt;
use serde_json::{json, Value};
use sqlx::{Connection, PgConnection, PgPool};
use tokio::sync::Mutex;
use tower::ServiceExt;
use tracing::instrument::WithSubscriber;
use tracing_subscriber::fmt::MakeWriter;

const DEFAULT_LOCAL_TEST_DB_URL: &str =
    "postgres://bumpoelec:bumpoelec_dev_password@localhost:5432/bumpoelec";
const TEST_DEVICE_SALT: &str = "reports-api-test-salt-0123456789";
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

#[derive(Clone, Default)]
struct CapturedLogs {
    bytes: Arc<StdMutex<Vec<u8>>>,
}

impl CapturedLogs {
    fn as_string(&self) -> String {
        let guard = self
            .bytes
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        String::from_utf8_lossy(&guard).into_owned()
    }
}

struct CapturedWriter {
    bytes: Arc<StdMutex<Vec<u8>>>,
}

impl io::Write for CapturedWriter {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        let mut guard = self
            .bytes
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        guard.extend_from_slice(buf);
        Ok(buf.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

impl<'a> MakeWriter<'a> for CapturedLogs {
    type Writer = CapturedWriter;

    fn make_writer(&'a self) -> Self::Writer {
        CapturedWriter {
            bytes: Arc::clone(&self.bytes),
        }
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

fn build_test_app(pool: &PgPool, config: AppConfig, clock: Arc<dyn Clock>) -> Router {
    let hasher = HmacDeviceHasher::new(&config.device_hash_salt).expect("valid salt");
    let state = AppState::with_clock(pool.clone(), config, hasher, clock);
    build_router(state)
}

async fn post_json(
    app: &Router,
    uri: &str,
    payload: &Value,
    extra_headers: &[(&str, &str)],
) -> (StatusCode, axum::http::HeaderMap, Value, String) {
    let body = serde_json::to_string(payload).expect("serialize json");
    post_raw(app, uri, body, Some("application/json"), extra_headers).await
}

async fn post_raw(
    app: &Router,
    uri: &str,
    raw_body: String,
    content_type: Option<&str>,
    extra_headers: &[(&str, &str)],
) -> (StatusCode, axum::http::HeaderMap, Value, String) {
    let mut builder = Request::builder().method(Method::POST).uri(uri);
    if let Some(ct) = content_type {
        builder = builder.header(CONTENT_TYPE, ct);
    }
    for (k, v) in extra_headers {
        builder = builder.header(*k, *v);
    }
    let req = builder.body(Body::from(raw_body)).expect("valid request");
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
    let text = String::from_utf8_lossy(&bytes).into_owned();
    let json: Value = serde_json::from_slice(&bytes)
        .unwrap_or_else(|err| panic!("expected JSON response body (got '{text}'): {err}"));
    (status, headers, json, text)
}

#[tokio::test]
async fn outage_and_restoration_http_flow_respects_compact_contract_privacy_and_consensus() {
    let (_guard, pool, db_url) = setup_db_with_fixtures().await;
    let t0 = Utc
        .with_ymd_and_hms(2026, 6, 15, 12, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(t0));
    let app = build_test_app(&pool, test_config(&db_url, &[]), clock.clone());

    let user_lat = 10.495_432_1;
    let user_lng = -66.845_876_5;
    let device_1 = "http-device-alpha-0000000001";
    let device_2 = "http-device-bravo-0000000002";

    // 1. Primer reporte de caída GPS -> 200 OK, sin_luz_probable, sin GPS ni device_id en respuesta.
    let (status1, headers1, json1, raw1) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": device_1,
            "origen": "gps",
            "lat": user_lat,
            "lng": user_lng,
            "franja_habitual": "mañana",
            "tiempo_estimado_horas": 3.5
        }),
        &[],
    )
    .await;

    assert_eq!(status1, StatusCode::OK);
    assert!(headers1.contains_key(REQUEST_ID_HEADER));
    assert_eq!(json1["estado"], "sin_luz_probable");
    assert_eq!(json1["solo_historico"], false);
    assert!(json1.get("origen_resolucion").is_none());
    assert!(json1["h3_index"].as_str().is_some());
    assert!(json1["h3_res7"].as_str().is_some());
    assert!(json1["expiracion_ttl"].as_str().is_some());
    assert!(json1["ultima_actualizacion"].as_str().is_some());
    // Privacidad RF-16: cero GPS del usuario ni device_id crudo en el JSON de salida.
    assert!(!raw1.contains(device_1));
    assert!(!raw1.contains("10.4954321"));
    assert!(!raw1.contains("-66.8458765"));
    assert!(json1.get("lat").is_none());
    assert!(json1.get("lng").is_none());
    assert!(json1.get("device_id").is_none());

    let cell_h3 = json1["h3_index"]
        .as_str()
        .expect("h3_index string")
        .to_owned();

    // 2. Segundo dispositivo distinto en modalidad manual (h3_index) dentro de 45 min -> sin_luz_confirmado.
    clock.set(t0 + Duration::minutes(10));
    let (status2, _, json2, raw2) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": device_2,
            "origen": "manual",
            "h3_index": cell_h3,
            "franja_habitual": "tarde",
            "tiempo_estimado_horas": 5.0
        }),
        &[],
    )
    .await;

    assert_eq!(status2, StatusCode::OK);
    assert_eq!(json2["h3_index"], cell_h3);
    assert_eq!(json2["estado"], "sin_luz_confirmado");
    assert_eq!(json2["solo_historico"], false);
    assert!(!raw2.contains(device_2));

    // 3. Restablecimiento comunitario en sin_luz_confirmado exige 2 dispositivos distintos posteriores al último corte.
    clock.set(t0 + Duration::minutes(20));
    let (status_r1, _, json_r1, _) = post_json(
        &app,
        "/api/v1/reports/restoration",
        &json!({
            "device_id": "http-device-rest-0000000001",
            "origen": "manual",
            "h3_index": cell_h3
        }),
        &[],
    )
    .await;
    assert_eq!(status_r1, StatusCode::OK);
    assert_eq!(json_r1["estado"], "sin_luz_confirmado");
    assert!(json_r1.get("origen_resolucion").is_none());

    clock.set(t0 + Duration::minutes(25));
    let (status_r2, _, json_r2, raw_r2) = post_json(
        &app,
        "/api/v1/reports/restoration",
        &json!({
            "device_id": "http-device-rest-0000000002",
            "origen": "gps",
            "lat": user_lat,
            "lng": user_lng
        }),
        &[],
    )
    .await;
    assert_eq!(status_r2, StatusCode::OK);
    assert_eq!(json_r2["h3_index"], cell_h3);
    assert_eq!(json_r2["estado"], "con_luz");
    assert_eq!(json_r2["origen_resolucion"], "comunitario");
    assert!(json_r2["ultima_actualizacion"].as_str().is_some());
    assert!(!raw_r2.contains("http-device-rest-0000000002"));
    assert!(json_r2.get("lat").is_none());
    assert!(json_r2.get("lng").is_none());

    // 4. Reporte manual por sector_id y por parroquia_id operan determinísticamente.
    let sector_id: i64 =
        sqlx::query_scalar("SELECT id FROM sectores_osm WHERE osm_key = 'node/10001'")
            .fetch_one(&pool)
            .await
            .expect("Altamira fixture sector");
    let (status_sec, _, json_sec, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "http-device-sector-00000001",
            "origen": "manual",
            "sector_id": sector_id
        }),
        &[],
    )
    .await;
    assert_eq!(status_sec, StatusCode::OK);
    assert!(json_sec["h3_index"].as_str().is_some());

    let parroquia_id: i64 =
        sqlx::query_scalar("SELECT id FROM parroquias WHERE pcode = 'VE240101'")
            .fetch_one(&pool)
            .await
            .expect("Los Roques parroquia");
    let (status_parr, _, json_parr, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "http-device-parr-0000000001",
            "origen": "manual",
            "parroquia_id": parroquia_id
        }),
        &[],
    )
    .await;
    assert_eq!(status_parr, StatusCode::OK);
    assert_eq!(json_parr["estado"], "sin_luz_probable");

    pool.close().await;
}

#[tokio::test]
async fn validation_and_malformed_json_return_structured_400_without_leaking_body_values() {
    let (_guard, pool, db_url) = setup_db_with_fixtures().await;
    let now = Utc
        .with_ymd_and_hms(2026, 6, 15, 16, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(now));
    let app = build_test_app(&pool, test_config(&db_url, &[]), clock);

    let chacao_h3 = H3IndexRes8::from_point(GeoPoint::new(10.495, -66.845).expect("coords"))
        .expect("res8")
        .to_string();

    // 1. gps + campo extra -> 400 INVALID_LOCATION_COMBINATION.
    let (s, _, j, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "valid-device-id-00000000001",
            "origen": "gps",
            "lat": 10.495,
            "lng": -66.845,
            "sector_id": 1
        }),
        &[],
    )
    .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    assert_eq!(j["error"]["code"], "INVALID_LOCATION_COMBINATION");
    assert_eq!(j["error"]["retryable"], false);

    // 2. manual ambiguo (0 referencias y 2 referencias) -> 400 INVALID_LOCATION_COMBINATION.
    let (s, _, j, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "valid-device-id-00000000002",
            "origen": "manual"
        }),
        &[],
    )
    .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    assert_eq!(j["error"]["code"], "INVALID_LOCATION_COMBINATION");

    let (s, _, j, _) = post_json(
        &app,
        "/api/v1/reports/restoration",
        &json!({
            "device_id": "valid-device-id-00000000003",
            "origen": "manual",
            "h3_index": chacao_h3,
            "sector_id": 1
        }),
        &[],
    )
    .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    assert_eq!(j["error"]["code"], "INVALID_LOCATION_COMBINATION");

    // 3. Coordenadas fuera de Venezuela (Bogotá) -> 400 OUTSIDE_VENEZUELA.
    let (s, _, j, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "valid-device-id-00000000004",
            "origen": "gps",
            "lat": 4.711,
            "lng": -74.072
        }),
        &[],
    )
    .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    assert_eq!(j["error"]["code"], "OUTSIDE_VENEZUELA");
    assert_eq!(j["error"]["retryable"], false);

    // 4. Timestamp sin zona horaria -> 400 VALIDATION_ERROR.
    let (s, _, j, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "valid-device-id-00000000005",
            "origen": "gps",
            "lat": 10.495,
            "lng": -66.845,
            "hora_declarada": "2026-06-15T15:00:00"
        }),
        &[],
    )
    .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    assert_eq!(j["error"]["code"], "VALIDATION_ERROR");

    // 5. tiempo_estimado_horas fuera de [1, 24] -> 400 VALIDATION_ERROR.
    for bad_hours in [0.5_f64, 24.5_f64] {
        let (s, _, j, _) = post_json(
            &app,
            "/api/v1/reports/outage",
            &json!({
                "device_id": "valid-device-id-00000000006",
                "origen": "gps",
                "lat": 10.495,
                "lng": -66.845,
                "tiempo_estimado_horas": bad_hours
            }),
            &[],
        )
        .await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
        assert_eq!(j["error"]["code"], "VALIDATION_ERROR");
    }

    // 6. origen inválido -> 400 VALIDATION_ERROR.
    let (s, _, j, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "valid-device-id-00000000007",
            "origen": "satelite",
            "lat": 10.495,
            "lng": -66.845
        }),
        &[],
    )
    .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    assert_eq!(j["error"]["code"], "VALIDATION_ERROR");

    // 7. JSON malformado y JSON con tipos inválidos -> 400 VALIDATION_ERROR sin exponer valores sensibles del body!
    let secret_canary = "secret-malformed-device-canary-987654";
    let (s_syntax, _, j_syntax, raw_syntax) = post_raw(
        &app,
        "/api/v1/reports/outage",
        format!(r#"{{"device_id":"{secret_canary}","lat":10.495111,"#),
        Some("application/json"),
        &[],
    )
    .await;
    assert_eq!(s_syntax, StatusCode::BAD_REQUEST);
    assert_eq!(j_syntax["error"]["code"], "VALIDATION_ERROR");
    assert_eq!(j_syntax["error"]["retryable"], false);
    assert!(!raw_syntax.contains(secret_canary));
    assert!(!raw_syntax.contains("10.495111"));

    let (s_type, _, j_type, raw_type) = post_raw(
        &app,
        "/api/v1/reports/outage",
        format!(
            r#"{{"device_id":"{secret_canary}","origen":"gps","lat":"not-a-float-10.495222","lng":-66.845}}"#
        ),
        Some("application/json"),
        &[],
    )
    .await;
    assert_eq!(s_type, StatusCode::BAD_REQUEST);
    assert_eq!(j_type["error"]["code"], "VALIDATION_ERROR");
    assert_eq!(j_type["error"]["retryable"], false);
    assert!(!raw_type.contains(secret_canary));
    assert!(!raw_type.contains("10.495222"));

    pool.close().await;
}

#[tokio::test]
async fn distinguishes_409_report_cooldown_active_from_429_rate_limit_exceeded() {
    let (_guard, pool, db_url) = setup_db_with_fixtures().await;
    let t0 = Utc
        .with_ymd_and_hms(2026, 6, 15, 14, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(t0));

    // Configura límite estricto de 3 escrituras por dispositivo para probar ambos códigos limpiamente.
    let cfg = test_config(
        &db_url,
        &[
            ("RATE_LIMIT_DEVICE_MAX", "3"),
            ("RATE_LIMIT_DEVICE_WINDOW_SECS", "900"),
            ("RATE_LIMIT_IP_MAX", "300"),
            ("RATE_LIMIT_IP_WINDOW_SECS", "60"),
        ],
    );
    let app = build_test_app(&pool, cfg, clock.clone());

    let dev = "cooldown-vs-ratelimit-dev-0001";

    // 1. Primera caída en Chacao -> 200 OK (consumo dispositivo: 1/3).
    let (s1, _, _, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": dev,
            "origen": "gps",
            "lat": 10.495,
            "lng": -66.845
        }),
        &[],
    )
    .await;
    assert_eq!(s1, StatusCode::OK);

    // 2. Segunda caída del mismo dispositivo en la misma celda 5 min después -> 409 REPORT_COOLDOWN_ACTIVE
    //    (retryable: false, cooldown_remaining_seconds == 1500, SIN cabecera Retry-After) (consumo: 2/3).
    clock.set(t0 + Duration::minutes(5));
    let (s_cd, h_cd, j_cd, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": dev,
            "origen": "gps",
            "lat": 10.495,
            "lng": -66.845
        }),
        &[],
    )
    .await;
    assert_eq!(s_cd, StatusCode::CONFLICT);
    assert!(!h_cd.contains_key(RETRY_AFTER));
    assert_eq!(j_cd["error"]["code"], "REPORT_COOLDOWN_ACTIVE");
    assert_eq!(j_cd["error"]["retryable"], false);
    assert_eq!(j_cd["error"]["cooldown_remaining_seconds"], 25 * 60);
    assert!(j_cd["error"].get("retry_after_seconds").is_none());

    // 3. Tercera escritura válida en otra celda (El Recreo) -> 200 OK (consumo dispositivo: 3/3).
    let (s3, _, _, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": dev,
            "origen": "gps",
            "lat": 10.495,
            "lng": -66.885
        }),
        &[],
    )
    .await;
    assert_eq!(s3, StatusCode::OK);

    // 4. Cuarta escritura del mismo dispositivo (en otra celda, Maiquetía) excede cuota estricta ->
    //    429 RATE_LIMIT_EXCEEDED (retryable: true, cabecera Retry-After presente, retry_after_seconds).
    let (s_rl, h_rl, j_rl, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": dev,
            "origen": "gps",
            "lat": 10.60,
            "lng": -66.95
        }),
        &[],
    )
    .await;
    assert_eq!(s_rl, StatusCode::TOO_MANY_REQUESTS);
    let retry_after_header = h_rl
        .get(RETRY_AFTER)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.parse::<u64>().ok())
        .expect("Retry-After integer header must be present on 429");
    assert!(retry_after_header >= 1);
    assert_eq!(j_rl["error"]["code"], "RATE_LIMIT_EXCEEDED");
    assert_eq!(j_rl["error"]["retryable"], true);
    assert_eq!(j_rl["error"]["retry_after_seconds"], retry_after_header);
    assert!(j_rl["error"].get("cooldown_remaining_seconds").is_none());

    pool.close().await;
}

#[tokio::test]
async fn cgnat_allows_many_distinct_devices_on_shared_ip_while_limiting_abusive_device_and_preserving_health(
) {
    let (_guard, pool, db_url) = setup_db_with_fixtures().await;
    let t0 = Utc
        .with_ymd_and_hms(2026, 6, 15, 15, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(t0));

    // Escenario A: CGNAT venezolano (trust_proxy=true, IP=300/min, dispositivo=10/15min).
    let cfg_cgnat = test_config(
        &db_url,
        &[
            ("TRUST_PROXY", "true"),
            ("RATE_LIMIT_IP_MAX", "300"),
            ("RATE_LIMIT_IP_WINDOW_SECS", "60"),
            ("RATE_LIMIT_DEVICE_MAX", "10"),
            ("RATE_LIMIT_DEVICE_WINDOW_SECS", "900"),
        ],
    );
    let app_cgnat = build_test_app(&pool, cfg_cgnat, clock.clone());
    let shared_cgnat_ip = "190.200.42.10, 10.0.0.1";

    // 15 dispositivos distintos bajo la misma IP pública CGNAT -> todos 200 OK.
    for idx in 1..=15_u32 {
        let (status, _, _, _) = post_json(
            &app_cgnat,
            "/api/v1/reports/outage",
            &json!({
                "device_id": format!("cgnat-legit-device-{idx:06}"),
                "origen": "gps",
                "lat": 10.495,
                "lng": -66.845
            }),
            &[("x-forwarded-for", shared_cgnat_ip)],
        )
        .await;
        assert_eq!(
            status,
            StatusCode::OK,
            "CGNAT distinct device #{idx} must succeed"
        );
    }

    // Un único dispositivo abusivo bajo la misma IP realiza 10 intentos (consumiendo su cuota estricta de 10)
    // y al 11º recibe 429 RATE_LIMIT_EXCEEDED con Retry-After.
    let abusive_dev = "cgnat-abusive-device-999999";
    for attempt in 1..=10_u32 {
        let (status, _, _, _) = post_json(
            &app_cgnat,
            "/api/v1/reports/outage",
            &json!({
                "device_id": abusive_dev,
                "origen": "gps",
                "lat": 10.495,
                "lng": -66.885
            }),
            &[("x-forwarded-for", shared_cgnat_ip)],
        )
        .await;
        // Primer intento 200 OK; intentos 2..=10 golpean cooldown 409 pero consumen cuota del dispositivo.
        let expected = if attempt == 1 {
            StatusCode::OK
        } else {
            StatusCode::CONFLICT
        };
        assert_eq!(status, expected, "unexpected status on attempt {attempt}");
    }

    let (abusive_status, abusive_headers, abusive_json, _) = post_json(
        &app_cgnat,
        "/api/v1/reports/outage",
        &json!({
            "device_id": abusive_dev,
            "origen": "gps",
            "lat": 10.60,
            "lng": -66.95
        }),
        &[("x-forwarded-for", shared_cgnat_ip)],
    )
    .await;
    assert_eq!(abusive_status, StatusCode::TOO_MANY_REQUESTS);
    assert!(abusive_headers.contains_key(RETRY_AFTER));
    assert_eq!(abusive_json["error"]["code"], "RATE_LIMIT_EXCEEDED");
    assert_eq!(abusive_json["error"]["retryable"], true);

    // Otro dispositivo legítimo bajo la misma IP CGNAT sigue pasando 200 OK sin verse afectado.
    let (other_status, _, _, _) = post_json(
        &app_cgnat,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "cgnat-legit-device-000016",
            "origen": "gps",
            "lat": 10.495,
            "lng": -66.845
        }),
        &[("x-forwarded-for", shared_cgnat_ip)],
    )
    .await;
    assert_eq!(other_status, StatusCode::OK);

    // Escenario B: Cuando una IP excede su límite global de escritura (ej. 3/min),
    // la 4ª escritura recibe 429 pero GET /health sigue devolviendo 200 OK.
    let cfg_tight_ip = test_config(
        &db_url,
        &[
            ("TRUST_PROXY", "true"),
            ("RATE_LIMIT_IP_MAX", "3"),
            ("RATE_LIMIT_IP_WINDOW_SECS", "60"),
            ("RATE_LIMIT_DEVICE_MAX", "10"),
            ("RATE_LIMIT_DEVICE_WINDOW_SECS", "900"),
        ],
    );
    let app_tight_ip = build_test_app(&pool, cfg_tight_ip, clock.clone());
    let flooded_ip = "200.8.99.77";

    for idx in 1..=3_u32 {
        let (s, _, _, _) = post_json(
            &app_tight_ip,
            "/api/v1/reports/outage",
            &json!({
                "device_id": format!("tight-ip-device-000000{idx}"),
                "origen": "gps",
                "lat": 10.495,
                "lng": -66.845
            }),
            &[("x-forwarded-for", flooded_ip)],
        )
        .await;
        assert_eq!(s, StatusCode::OK);
    }

    let (s_blocked, h_blocked, j_blocked, _) = post_json(
        &app_tight_ip,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "tight-ip-device-0000004",
            "origen": "gps",
            "lat": 10.495,
            "lng": -66.845
        }),
        &[("x-forwarded-for", flooded_ip)],
    )
    .await;
    assert_eq!(s_blocked, StatusCode::TOO_MANY_REQUESTS);
    assert!(h_blocked.contains_key(RETRY_AFTER));
    assert_eq!(j_blocked["error"]["code"], "RATE_LIMIT_EXCEEDED");

    // GET /health NO está sujeto a rate limit de escritura y responde 200 OK desde la misma IP.
    let health_resp = app_tight_ip
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::GET)
                .uri("/health")
                .header("x-forwarded-for", flooded_ip)
                .body(Body::empty())
                .expect("valid health request"),
        )
        .await
        .expect("health route responds");
    assert_eq!(health_resp.status(), StatusCode::OK);

    // Escenario C: Con trust_proxy = false, distintos X-Forwarded-For falsificados se ignoran
    // y comparten la cuota de la IP real de conexión (127.0.0.1 en oneshot).
    let cfg_untrusted = test_config(
        &db_url,
        &[
            ("TRUST_PROXY", "false"),
            ("RATE_LIMIT_IP_MAX", "2"),
            ("RATE_LIMIT_IP_WINDOW_SECS", "60"),
        ],
    );
    let app_untrusted = build_test_app(&pool, cfg_untrusted, clock);
    for (idx, spoofed_ip) in [(1, "198.51.100.1"), (2, "198.51.100.2")] {
        let (s, _, _, _) = post_json(
            &app_untrusted,
            "/api/v1/reports/outage",
            &json!({
                "device_id": format!("spoof-test-device-00000{idx}"),
                "origen": "gps",
                "lat": 10.495,
                "lng": -66.845
            }),
            &[("x-forwarded-for", spoofed_ip)],
        )
        .await;
        assert_eq!(s, StatusCode::OK);
    }
    let (s_spoof_blocked, _, j_spoof, _) = post_json(
        &app_untrusted,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "spoof-test-device-000003",
            "origen": "gps",
            "lat": 10.495,
            "lng": -66.845
        }),
        &[("x-forwarded-for", "198.51.100.3")],
    )
    .await;
    assert_eq!(s_spoof_blocked, StatusCode::TOO_MANY_REQUESTS);
    assert_eq!(j_spoof["error"]["code"], "RATE_LIMIT_EXCEEDED");

    pool.close().await;
}

#[tokio::test]
async fn privacy_trace_layer_audit_proves_zero_canary_gps_or_device_id_in_logs() {
    let (_guard, pool, db_url) = setup_db_with_fixtures().await;
    let now = Utc
        .with_ymd_and_hms(2026, 6, 15, 17, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(now));
    let app = build_test_app(&pool, test_config(&db_url, &[]), clock);

    let captured_logs = CapturedLogs::default();
    let subscriber = tracing_subscriber::fmt()
        .with_ansi(false)
        .with_max_level(tracing::Level::DEBUG)
        .with_writer(captured_logs.clone())
        .finish();

    let canary_lat_str = "10.4957319";
    let canary_lng_str = "-66.8452817";
    let canary_device_id = "canary-secret-device-id-9988776655";
    let canary_query = "canary_secret_query_token";

    let body = format!(
        r#"{{"device_id":"{canary_device_id}","origen":"gps","lat":{canary_lat_str},"lng":{canary_lng_str},"franja_habitual":"noche","tiempo_estimado_horas":2.5}}"#
    );

    let req = Request::builder()
        .method(Method::POST)
        .uri(format!("/api/v1/reports/outage?debug={canary_query}"))
        .header(CONTENT_TYPE, "application/json")
        .body(Body::from(body))
        .expect("valid request");

    let response = app
        .oneshot(req)
        .with_subscriber(subscriber)
        .await
        .expect("router should respond");

    assert_eq!(response.status(), StatusCode::OK);
    let request_id = response
        .headers()
        .get(REQUEST_ID_HEADER)
        .and_then(|v| v.to_str().ok())
        .expect("x-request-id header must be set")
        .to_owned();

    let logs = captured_logs.as_string();
    assert!(!logs.is_empty(), "expected PrivacyTraceLayer log output");
    assert!(
        logs.contains(&request_id),
        "request_id must be logged: {logs}"
    );
    assert!(logs.contains("POST"), "method must be logged: {logs}");
    assert!(
        logs.contains("/api/v1/reports/outage"),
        "normalized path must be logged: {logs}"
    );
    assert!(logs.contains("200"), "status must be logged: {logs}");
    assert!(
        logs.contains("latency_ms="),
        "latency_ms must be logged: {logs}"
    );

    // Auditoría estricta RF-16: ninguno de los valores canarios puede aparecer en los logs capturados.
    assert!(
        !logs.contains(canary_lat_str),
        "canary lat leaked into logs: {logs}"
    );
    assert!(
        !logs.contains(canary_lng_str),
        "canary lng leaked into logs: {logs}"
    );
    assert!(
        !logs.contains(canary_device_id),
        "canary device_id leaked into logs: {logs}"
    );
    assert!(
        !logs.contains(canary_query),
        "query string leaked into logs: {logs}"
    );

    pool.close().await;
}
