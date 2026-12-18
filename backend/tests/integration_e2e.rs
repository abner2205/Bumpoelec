use std::collections::{HashMap, HashSet};
use std::io;
use std::path::PathBuf;
use std::sync::{Arc, Mutex as StdMutex, RwLock};
use std::time::Duration as StdDuration;

use axum::body::Body;
use axum::http::header::{CACHE_CONTROL, CONTENT_TYPE, ETAG, IF_NONE_MATCH, RETRY_AFTER};
use axum::http::{Method, Request, StatusCode};
use axum::Router;
use bumpoelec_backend::api::privacy_layer::REQUEST_ID_HEADER;
use bumpoelec_backend::api::{build_router, AppState};
use bumpoelec_backend::application::ports::Clock;
use bumpoelec_backend::config::{AppConfig, DEFAULT_COASTAL_TOLERANCE_METERS};
use bumpoelec_backend::domain::types::GeoPoint;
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
use uuid::Uuid;

const DEFAULT_LOCAL_TEST_DB_URL: &str =
    "postgres://bumpoelec:bumpoelec_dev_password@localhost:5432/bumpoelec";
const TEST_DEVICE_SALT: &str = "e2e-integration-secret-salt-987654321";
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

async fn count_table(pool: &PgPool, table: &str) -> i64 {
    let sql = format!("SELECT COUNT(*) FROM {table}");
    sqlx::query_scalar(&sql)
        .fetch_one(pool)
        .await
        .expect("count query should succeed")
}

async fn send_request(
    app: &Router,
    method: Method,
    uri: &str,
    body: Option<String>,
    extra_headers: &[(&str, &str)],
) -> (StatusCode, axum::http::HeaderMap, Vec<u8>) {
    let mut builder = Request::builder().method(method).uri(uri);
    if body.is_some() {
        builder = builder.header(CONTENT_TYPE, "application/json");
    }
    for (k, v) in extra_headers {
        builder = builder.header(*k, *v);
    }
    let req = builder
        .body(Body::from(body.unwrap_or_default()))
        .expect("valid request");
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

async fn post_json(
    app: &Router,
    uri: &str,
    payload: &Value,
    extra_headers: &[(&str, &str)],
    recorded_responses: &mut Vec<String>,
) -> (StatusCode, axum::http::HeaderMap, Value) {
    let raw = serde_json::to_string(payload).expect("serialize request json");
    let (status, headers, bytes) =
        send_request(app, Method::POST, uri, Some(raw), extra_headers).await;
    let text = String::from_utf8_lossy(&bytes).into_owned();
    recorded_responses.push(text.clone());
    let json: Value = serde_json::from_slice(&bytes).unwrap_or_else(|err| {
        panic!("expected JSON response (status {status}, got '{text}'): {err}")
    });
    (status, headers, json)
}

async fn get_json(
    app: &Router,
    uri: &str,
    extra_headers: &[(&str, &str)],
    recorded_responses: &mut Vec<String>,
) -> (StatusCode, axum::http::HeaderMap, Value) {
    let (status, headers, bytes) = send_request(app, Method::GET, uri, None, extra_headers).await;
    let text = String::from_utf8_lossy(&bytes).into_owned();
    recorded_responses.push(text.clone());
    let json: Value = serde_json::from_slice(&bytes).unwrap_or_else(|err| {
        panic!("expected JSON response (status {status}, got '{text}'): {err}")
    });
    (status, headers, json)
}

fn find_item_by<'a>(items: &'a [Value], key: &str, expected: &str) -> &'a Value {
    items
        .iter()
        .find(|item| item.get(key).and_then(Value::as_str) == Some(expected))
        .unwrap_or_else(|| panic!("expected item with {key} == '{expected}' in {items:?}"))
}

#[tokio::test]
async fn end_to_end_venezuela_outage_consensus_ttl_cgnat_search_and_privacy_audit() {
    let db_url = test_database_url();
    let _guard = CrossBinaryDbGuard::acquire(&db_url).await;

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
    .expect("should truncate tables before E2E test");

    // -------------------------------------------------------------------------
    // 1. Ingesta idempotente de data-pipeline/fixtures/ (2 corridas -> 0 duplicados)
    // -------------------------------------------------------------------------
    let fixtures = fixtures_dir();
    let ingest_1 = ingest_from_directory(&pool, &fixtures, DEFAULT_COASTAL_TOLERANCE_METERS)
        .await
        .expect("first fixture ingestion should succeed");
    assert_eq!(ingest_1.estados, 4);
    assert_eq!(ingest_1.municipios, 5);
    assert_eq!(ingest_1.parroquias, 6);
    assert_eq!(ingest_1.sectores_osm, 8);
    assert_eq!(ingest_1.infraestructura_electrica, 4);
    assert_eq!(ingest_1.reparadas, 1);
    assert_eq!(ingest_1.descartadas_geometria, 2);
    assert_eq!(ingest_1.descartadas_sin_nombre, 2);
    assert_eq!(ingest_1.descartadas_fuera_pais, 1);

    let ingest_2 = ingest_from_directory(&pool, &fixtures, DEFAULT_COASTAL_TOLERANCE_METERS)
        .await
        .expect("second fixture ingestion should succeed");
    assert_ne!(ingest_1.ejecucion_id, ingest_2.ejecucion_id);
    assert_eq!(count_table(&pool, "estados").await, 4);
    assert_eq!(count_table(&pool, "municipios").await, 5);
    assert_eq!(count_table(&pool, "parroquias").await, 6);
    assert_eq!(count_table(&pool, "sectores_osm").await, 8);
    assert_eq!(count_table(&pool, "infraestructura_electrica").await, 4);

    // Reloj controlable + captura de trazas de PrivacyTraceLayer.
    let t0 = Utc
        .with_ymd_and_hms(2026, 6, 15, 10, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(t0));
    let config = test_config(
        &db_url,
        &[
            ("TRUST_PROXY", "true"),
            ("RATE_LIMIT_DEVICE_MAX", "4"),
            ("RATE_LIMIT_DEVICE_WINDOW_SECS", "900"),
            ("RATE_LIMIT_IP_MAX", "50"),
            ("RATE_LIMIT_IP_WINDOW_SECS", "60"),
        ],
    );
    let hasher = HmacDeviceHasher::new(&config.device_hash_salt).expect("valid salt");
    let state = AppState::with_clock(pool.clone(), config, hasher, clock.clone());
    let app = build_router(state);

    let logs = CapturedLogs::default();
    let subscriber = tracing_subscriber::fmt()
        .with_ansi(false)
        .with_max_level(tracing::Level::INFO)
        .with_writer(logs.clone())
        .finish();

    // Valores canarios para auditoría estricta de privacidad (Step 9).
    let canary_lat: f64 = 10.496_123_4;
    let canary_lng: f64 = -66.849_234_5;
    let canary_lat_str = "10.4961234";
    let canary_lng_str = "-66.8492345";
    let dev_alpha = "e2e-canary-device-alpha-0001";
    let dev_bravo = "e2e-canary-device-bravo-0002";
    let dev_charlie = "e2e-canary-device-charlie-03";
    let dev_delta = "e2e-canary-device-delta-0004";
    let dev_abusive = "e2e-canary-abusive-device-05";
    let dev_echo = "e2e-canary-device-echo-00006";
    let dev_foxtrot = "e2e-canary-device-foxtrot-06";
    let dev_golf = "e2e-canary-device-golf-0007";
    let cgnat_ip = "190.202.45.10";

    let mut recorded_responses: Vec<String> = Vec::new();
    let mut altamira_h3 = String::new();
    let mut altamira_h3_res7 = String::new();
    let mut palo_verde_h3 = String::new();

    async {
        // ---------------------------------------------------------------------
        // 2. GET /health -> 200 OK
        // ---------------------------------------------------------------------
        let (s_health, h_health, j_health) =
            get_json(&app, "/health", &[], &mut recorded_responses).await;
        assert_eq!(s_health, StatusCode::OK);
        assert_eq!(j_health["status"], "ok");
        assert_eq!(j_health["db"], "ok");
        let req_id = h_health
            .get(REQUEST_ID_HEADER)
            .and_then(|v| v.to_str().ok())
            .expect("x-request-id header");
        assert!(Uuid::parse_str(req_id).is_ok());

        // Obtenemos los IDs reales de Altamira (nodo) y Palo Verde (polígono) vía API.
        let (_, _, j_alt_init) = get_json(
            &app,
            "/api/v1/sectors/search?q=Altamira",
            &[],
            &mut recorded_responses,
        )
        .await;
        let altamira_id = j_alt_init["items"][0]["id"]
            .as_i64()
            .expect("Altamira sector_id");
        let altamira_expected_h3 = j_alt_init["items"][0]["h3_index"]
            .as_str()
            .expect("Altamira h3_index")
            .to_owned();

        let (_, _, j_pv_init) = get_json(
            &app,
            "/api/v1/sectors/search?q=Palo%20Verde",
            &[],
            &mut recorded_responses,
        )
        .await;
        let palo_verde_id = j_pv_init["items"][0]["id"]
            .as_i64()
            .expect("Palo Verde sector_id");

        // ---------------------------------------------------------------------
        // 3. Reporte 1 de caída (gps, franja "mañana" -> "manana", tiempo 4h) -> sin_luz_probable
        //    Reenvío < 30 min mismo dispositivo -> 409 REPORT_COOLDOWN_ACTIVE (retryable: false, sin Retry-After)
        // ---------------------------------------------------------------------
        let (s_out1, _, j_out1) = post_json(
            &app,
            "/api/v1/reports/outage",
            &json!({
                "device_id": dev_alpha,
                "origen": "gps",
                "lat": canary_lat,
                "lng": canary_lng,
                "franja_habitual": "mañana",
                "tiempo_estimado_horas": 4
            }),
            &[("x-forwarded-for", cgnat_ip)],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_out1, StatusCode::OK);
        assert_eq!(j_out1["estado"], "sin_luz_probable");
        assert_eq!(j_out1["solo_historico"], false);
        assert!(j_out1["expiracion_ttl"].as_str().is_some());
        assert!(j_out1.get("origen_resolucion").is_none());
        altamira_h3 = j_out1["h3_index"]
            .as_str()
            .expect("altamira h3_index")
            .to_owned();
        altamira_h3_res7 = j_out1["h3_res7"]
            .as_str()
            .expect("altamira h3_res7")
            .to_owned();
        assert_eq!(altamira_h3, altamira_expected_h3);

        // Reenvío del mismo dispositivo a los +5 min (< 30 min cooldown).
        clock.set(t0 + Duration::minutes(5));
        let (s_cd, h_cd, j_cd) = post_json(
            &app,
            "/api/v1/reports/outage",
            &json!({
                "device_id": dev_alpha,
                "origen": "gps",
                "lat": canary_lat,
                "lng": canary_lng
            }),
            &[("x-forwarded-for", cgnat_ip)],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_cd, StatusCode::CONFLICT);
        assert!(!h_cd.contains_key(RETRY_AFTER));
        assert_eq!(j_cd["error"]["code"], "REPORT_COOLDOWN_ACTIVE");
        assert_eq!(j_cd["error"]["retryable"], false);
        assert!(
            j_cd["error"]["cooldown_remaining_seconds"]
                .as_u64()
                .expect("cooldown_remaining_seconds")
                >= 1
        );

        // ---------------------------------------------------------------------
        // 4. Reporte 2 (manual por sector_id) de 2º dispositivo en <45 min -> sin_luz_confirmado
        //    + confirmación en polígono Palo Verde + múltiples dispositivos en CGNAT vs 429 dispositivo abusivo
        // ---------------------------------------------------------------------
        clock.set(t0 + Duration::minutes(10));
        let (s_out2, _, j_out2) = post_json(
            &app,
            "/api/v1/reports/outage",
            &json!({
                "device_id": dev_bravo,
                "origen": "manual",
                "sector_id": altamira_id,
                "franja_habitual": "manana",
                "tiempo_estimado_horas": 6.0
            }),
            &[("x-forwarded-for", cgnat_ip)],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_out2, StatusCode::OK);
        assert_eq!(j_out2["h3_index"], altamira_h3);
        assert_eq!(j_out2["estado"], "sin_luz_confirmado");
        assert_eq!(j_out2["solo_historico"], false);

        // Confirmamos también el sector poligonal Palo Verde con otros 2 dispositivos en la misma IP CGNAT.
        clock.set(t0 + Duration::minutes(12));
        let (s_pv1, _, j_pv1) = post_json(
            &app,
            "/api/v1/reports/outage",
            &json!({
                "device_id": dev_charlie,
                "origen": "manual",
                "sector_id": palo_verde_id,
                "franja_habitual": "tarde",
                "tiempo_estimado_horas": 2.0
            }),
            &[("x-forwarded-for", cgnat_ip)],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_pv1, StatusCode::OK);
        assert_eq!(j_pv1["estado"], "sin_luz_probable");
        palo_verde_h3 = j_pv1["h3_index"]
            .as_str()
            .expect("palo verde h3")
            .to_owned();

        clock.set(t0 + Duration::minutes(14));
        let (s_pv2, _, j_pv2) = post_json(
            &app,
            "/api/v1/reports/outage",
            &json!({
                "device_id": dev_delta,
                "origen": "manual",
                "h3_index": palo_verde_h3,
                "franja_habitual": "tarde",
                "tiempo_estimado_horas": 4.0
            }),
            &[("x-forwarded-for", cgnat_ip)],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_pv2, StatusCode::OK);
        assert_eq!(j_pv2["estado"], "sin_luz_confirmado");

        // Dispositivo abusivo excede cuota estricta (RATE_LIMIT_DEVICE_MAX=4) en la misma IP CGNAT -> 429 + Retry-After.
        for _ in 0..4 {
            let (st, _, _) = post_json(
                &app,
                "/api/v1/reports/outage",
                &json!({
                    "device_id": dev_abusive,
                    "origen": "gps",
                    "lat": 0.0,
                    "lng": 0.0
                }),
                &[("x-forwarded-for", cgnat_ip)],
                &mut recorded_responses,
            )
            .await;
            assert_eq!(st, StatusCode::BAD_REQUEST);
        }
        let (s_rl, h_rl, j_rl) = post_json(
            &app,
            "/api/v1/reports/outage",
            &json!({
                "device_id": dev_abusive,
                "origen": "gps",
                "lat": 0.0,
                "lng": 0.0
            }),
            &[("x-forwarded-for", cgnat_ip)],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_rl, StatusCode::TOO_MANY_REQUESTS);
        assert_eq!(j_rl["error"]["code"], "RATE_LIMIT_EXCEEDED");
        assert_eq!(j_rl["error"]["retryable"], true);
        assert!(
            j_rl["error"]["retry_after_seconds"]
                .as_u64()
                .expect("retry_after_seconds")
                >= 1
        );
        let retry_after_hdr: u64 = h_rl
            .get(RETRY_AFTER)
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.parse().ok())
            .expect("Retry-After header must be present on 429");
        assert!(retry_after_hdr >= 1);

        // Otro dispositivo distinto en la misma IP CGNAT sigue operando sin bloqueo (por ej. en Gran Roque).
        let (s_cgnat_ok, _, j_cgnat_ok) = post_json(
            &app,
            "/api/v1/reports/outage",
            &json!({
                "device_id": dev_echo,
                "origen": "gps",
                "lat": 11.945,
                "lng": -66.678
            }),
            &[("x-forwarded-for", cgnat_ip)],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_cgnat_ok, StatusCode::OK);
        assert_eq!(j_cgnat_ok["estado"], "sin_luz_probable");

        // ---------------------------------------------------------------------
        // 5. GET /api/v1/map/state en los 5 niveles + ETag -> 304 Not Modified
        // ---------------------------------------------------------------------
        let (s_m8, h_m8, j_m8) = get_json(
            &app,
            "/api/v1/map/state?level=h3_res8&bbox=-66.95,10.44,-66.75,10.55",
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_m8, StatusCode::OK);
        let etag_m8 = h_m8
            .get(ETAG)
            .and_then(|v| v.to_str().ok())
            .expect("ETag header")
            .to_owned();
        assert!(h_m8.get(CACHE_CONTROL).is_some());
        let items_m8 = j_m8["items"].as_array().expect("h3_res8 items");
        assert_eq!(items_m8.len(), 2);
        assert!(items_m8.iter().all(|i| i["estado"] != "sin_datos"));
        let alt_cell = find_item_by(items_m8, "id", &altamira_h3);
        assert_eq!(alt_cell["estado"], "sin_luz_confirmado");
        assert_eq!(alt_cell["h3_res7"], altamira_h3_res7);
        assert_eq!(alt_cell["reportes_episodio_count"], 2);
        assert_eq!(alt_cell["franja_habitual_predominante"], "manana");
        assert_eq!(alt_cell["tiempo_estimado_mediana"], 5.0);
        assert_eq!(alt_cell["tiempo_estimado_muestras"], 2);
        assert!(alt_cell["expiracion_ttl"].as_str().is_some());
        assert!(alt_cell.get("origen_resolucion").is_none());

        let (s_m8_304, _, b_m8_304) = send_request(
            &app,
            Method::GET,
            "/api/v1/map/state?level=h3_res8&bbox=-66.95,10.44,-66.75,10.55",
            None,
            &[(IF_NONE_MATCH.as_str(), &etag_m8)],
        )
        .await;
        assert_eq!(s_m8_304, StatusCode::NOT_MODIFIED);
        assert!(b_m8_304.is_empty());

        // Nivel h3_res7
        let (s_m7, h_m7, j_m7) = get_json(
            &app,
            "/api/v1/map/state?level=h3_res7&bbox=-66.95,10.44,-66.75,10.55",
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_m7, StatusCode::OK);
        let etag_m7 = h_m7.get(ETAG).and_then(|v| v.to_str().ok()).expect("ETag");
        let items_m7 = j_m7["items"].as_array().expect("h3_res7 items");
        assert!(items_m7.iter().all(|i| i["estado"] != "sin_datos"));
        let alt_res7 = find_item_by(items_m7, "id", &altamira_h3_res7);
        assert_eq!(alt_res7["estado"], "sin_luz_confirmado");
        assert_eq!(alt_res7["conteos"]["sin_luz_confirmado"], 1);
        assert_eq!(alt_res7["porcentaje_afectacion"], 100.0);
        let (s_m7_304, _, _) = send_request(
            &app,
            Method::GET,
            "/api/v1/map/state?level=h3_res7&bbox=-66.95,10.44,-66.75,10.55",
            None,
            &[(IF_NONE_MATCH.as_str(), etag_m7)],
        )
        .await;
        assert_eq!(s_m7_304, StatusCode::NOT_MODIFIED);

        // Nivel parroquia
        let (s_parr, h_parr, j_parr) = get_json(
            &app,
            "/api/v1/map/state?level=parroquia",
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_parr, StatusCode::OK);
        let etag_parr = h_parr
            .get(ETAG)
            .and_then(|v| v.to_str().ok())
            .expect("ETag");
        let chacao_parr = find_item_by(
            j_parr["items"].as_array().expect("parroquias"),
            "pcode",
            "VE150501",
        );
        assert_eq!(chacao_parr["estado"], "sin_luz_confirmado");
        assert_eq!(chacao_parr["conteos"]["sin_luz_confirmado"], 1);
        assert_eq!(chacao_parr["porcentaje_afectacion"], 100.0);
        let (s_parr_304, _, _) = send_request(
            &app,
            Method::GET,
            "/api/v1/map/state?level=parroquia",
            None,
            &[(IF_NONE_MATCH.as_str(), etag_parr)],
        )
        .await;
        assert_eq!(s_parr_304, StatusCode::NOT_MODIFIED);

        // Nivel municipio
        let (s_mun, h_mun, j_mun) = get_json(
            &app,
            "/api/v1/map/state?level=municipio",
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_mun, StatusCode::OK);
        let etag_mun = h_mun.get(ETAG).and_then(|v| v.to_str().ok()).expect("ETag");
        let chacao_mun = find_item_by(
            j_mun["items"].as_array().expect("municipios"),
            "pcode",
            "VE1505",
        );
        assert_eq!(chacao_mun["estado"], "sin_luz_confirmado");
        assert_eq!(chacao_mun["porcentaje_afectacion"], 100.0);
        let (s_mun_304, _, _) = send_request(
            &app,
            Method::GET,
            "/api/v1/map/state?level=municipio",
            None,
            &[(IF_NONE_MATCH.as_str(), etag_mun)],
        )
        .await;
        assert_eq!(s_mun_304, StatusCode::NOT_MODIFIED);

        // Nivel estado
        let (s_est, h_est, j_est) = get_json(
            &app,
            "/api/v1/map/state?level=estado",
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_est, StatusCode::OK);
        let etag_est = h_est.get(ETAG).and_then(|v| v.to_str().ok()).expect("ETag");
        let miranda_est =
            find_item_by(j_est["items"].as_array().expect("estados"), "pcode", "VE15");
        assert_eq!(miranda_est["estado"], "sin_luz_confirmado");
        assert_eq!(miranda_est["conteos"]["sin_luz_confirmado"], 2);
        assert_eq!(miranda_est["conteos"]["celdas_con_datos"], 2);
        assert_eq!(miranda_est["porcentaje_afectacion"], 100.0);
        let (s_est_304, _, _) = send_request(
            &app,
            Method::GET,
            "/api/v1/map/state?level=estado",
            None,
            &[(IF_NONE_MATCH.as_str(), etag_est)],
        )
        .await;
        assert_eq!(s_est_304, StatusCode::NOT_MODIFIED);

        // ---------------------------------------------------------------------
        // 6. Infraestructura (bbox parcial) + Territorios jerárquicos + Búsqueda difusa
        // ---------------------------------------------------------------------
        let (s_inf, h_inf, j_inf) = get_json(
            &app,
            "/api/v1/map/infrastructure?bbox=-66.96,10.45,-66.80,10.70",
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_inf, StatusCode::OK);
        let inf_items = j_inf["items"].as_array().expect("infra items");
        assert!(inf_items.len() >= 3);
        assert!(inf_items.iter().any(|i| i["tipo"] == "substation"));
        assert!(inf_items.iter().any(|i| i["tipo"] == "line"));
        let etag_inf = h_inf.get(ETAG).and_then(|v| v.to_str().ok()).expect("ETag");
        let (s_inf_304, _, _) = send_request(
            &app,
            Method::GET,
            "/api/v1/map/infrastructure?bbox=-66.96,10.45,-66.80,10.70",
            None,
            &[(IF_NONE_MATCH.as_str(), etag_inf)],
        )
        .await;
        assert_eq!(s_inf_304, StatusCode::NOT_MODIFIED);

        // Navegación jerárquica completa: Estado -> Municipio -> Parroquia -> Sector.
        let (s_t_est, _, j_t_est) = get_json(
            &app,
            "/api/v1/territories/estados",
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_t_est, StatusCode::OK);
        let miranda_t = find_item_by(j_t_est["items"].as_array().expect("t_est"), "pcode", "VE15");
        assert_eq!(miranda_t["estado"], "sin_luz_confirmado");
        let miranda_id = miranda_t["id"].as_i64().expect("miranda_id");

        let (s_t_mun, _, j_t_mun) = get_json(
            &app,
            &format!("/api/v1/territories/estados/{miranda_id}/municipios"),
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_t_mun, StatusCode::OK);
        let chacao_mun_t = find_item_by(
            j_t_mun["items"].as_array().expect("t_mun"),
            "pcode",
            "VE1505",
        );
        assert_eq!(chacao_mun_t["estado"], "sin_luz_confirmado");
        let chacao_mun_id = chacao_mun_t["id"].as_i64().expect("chacao_mun_id");

        let (s_t_parr, _, j_t_parr) = get_json(
            &app,
            &format!("/api/v1/territories/municipios/{chacao_mun_id}/parroquias"),
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_t_parr, StatusCode::OK);
        let chacao_parr_t = find_item_by(
            j_t_parr["items"].as_array().expect("t_parr"),
            "pcode",
            "VE150501",
        );
        let chacao_parr_id = chacao_parr_t["id"].as_i64().expect("chacao_parr_id");

        let (s_t_sec, _, j_t_sec) = get_json(
            &app,
            &format!("/api/v1/territories/parroquias/{chacao_parr_id}/sectores"),
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_t_sec, StatusCode::OK);
        let alt_hier = find_item_by(
            j_t_sec["items"].as_array().expect("t_sec"),
            "nombre",
            "Altamira",
        );
        assert_eq!(alt_hier["estado"], "sin_luz_confirmado");

        // Búsqueda difusa: <2 chars lista vacía, tildes, typos, nodo y polígono en sin_luz_confirmado.
        let (s_short, _, j_short) = get_json(
            &app,
            "/api/v1/sectors/search?q=a",
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_short, StatusCode::OK);
        assert_eq!(j_short["total"], 0);
        assert!(j_short["items"].as_array().expect("items").is_empty());

        let (s_tilde, _, j_tilde) = get_json(
            &app,
            "/api/v1/sectors/search?q=chacaito",
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_tilde, StatusCode::OK);
        assert_eq!(j_tilde["items"][0]["nombre"], "Chacaíto");

        let (s_typo_node, _, j_typo_node) = get_json(
            &app,
            "/api/v1/sectors/search?q=altmira",
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_typo_node, StatusCode::OK);
        assert_eq!(j_typo_node["items"][0]["nombre"], "Altamira");
        assert_eq!(j_typo_node["items"][0]["es_poligono"], false);
        assert_eq!(j_typo_node["items"][0]["estado"], "sin_luz_confirmado");

        let (s_poly, _, j_poly) = get_json(
            &app,
            "/api/v1/sectors/search?q=palo%20vrde",
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_poly, StatusCode::OK);
        assert_eq!(j_poly["items"][0]["nombre"], "Palo Verde");
        assert_eq!(j_poly["items"][0]["es_poligono"], true);
        assert_eq!(j_poly["items"][0]["estado"], "sin_luz_confirmado");

        // ---------------------------------------------------------------------
        // 7. Restablecimiento comunitario con 2 dispositivos en <45 min -> con_luz (comunitario)
        //    + Reporte retroactivo con hora_declarada <= ultimo_restablecimiento_at -> solo_historico = true
        // ---------------------------------------------------------------------
        clock.set(t0 + Duration::minutes(20));
        let (s_res1, _, j_res1) = post_json(
            &app,
            "/api/v1/reports/restoration",
            &json!({
                "device_id": dev_alpha,
                "origen": "manual",
                "sector_id": altamira_id
            }),
            &[("x-forwarded-for", cgnat_ip)],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_res1, StatusCode::OK);
        assert_eq!(j_res1["estado"], "sin_luz_confirmado");

        let restored_at = t0 + Duration::minutes(25);
        clock.set(restored_at);
        let (s_res2, _, j_res2) = post_json(
            &app,
            "/api/v1/reports/restoration",
            &json!({
                "device_id": dev_bravo,
                "origen": "manual",
                "h3_index": altamira_h3
            }),
            &[("x-forwarded-for", cgnat_ip)],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_res2, StatusCode::OK);
        assert_eq!(j_res2["estado"], "con_luz");
        assert_eq!(j_res2["origen_resolucion"], "comunitario");

        // Reporte retroactivo con hora_declarada anterior al restablecimiento comunitario.
        clock.set(t0 + Duration::minutes(30));
        let retro_declared = (t0 + Duration::minutes(18)).to_rfc3339();
        let (s_retro, _, j_retro) = post_json(
            &app,
            "/api/v1/reports/outage",
            &json!({
                "device_id": dev_foxtrot,
                "origen": "manual",
                "sector_id": altamira_id,
                "hora_declarada": retro_declared
            }),
            &[("x-forwarded-for", cgnat_ip)],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_retro, StatusCode::OK);
        assert_eq!(j_retro["solo_historico"], true);
        assert_eq!(j_retro["estado"], "con_luz");
        assert_eq!(j_retro["origen_resolucion"], "comunitario");

        // ---------------------------------------------------------------------
        // 8. Nuevo episodio de caída + avance reloj >= 12h SIN correr worker -> TTL inmediato
        // ---------------------------------------------------------------------
        let new_episode_at = t0 + Duration::minutes(40);
        clock.set(new_episode_at);
        let (s_new_ep, _, j_new_ep) = post_json(
            &app,
            "/api/v1/reports/outage",
            &json!({
                "device_id": dev_golf,
                "origen": "manual",
                "sector_id": altamira_id,
                "franja_habitual": "noche",
                "tiempo_estimado_horas": 3.0
            }),
            &[("x-forwarded-for", cgnat_ip)],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_new_ep, StatusCode::OK);
        assert_eq!(j_new_ep["estado"], "sin_luz_probable");
        assert_eq!(j_new_ep["solo_historico"], false);

        // Avanzamos el reloj >= 12h desde new_episode_at sin ejecutar TtlExpirationWorker.
        clock.set(new_episode_at + Duration::hours(12) + Duration::minutes(1));
        let (s_ttl_read, _, j_ttl_read) = get_json(
            &app,
            "/api/v1/map/state?level=h3_res8&bbox=-66.95,10.44,-66.75,10.55",
            &[],
            &mut recorded_responses,
        )
        .await;
        assert_eq!(s_ttl_read, StatusCode::OK);
        let alt_after_ttl = find_item_by(
            j_ttl_read["items"].as_array().expect("items"),
            "id",
            &altamira_h3,
        );
        assert_eq!(alt_after_ttl["estado"], "con_luz");
        assert_eq!(alt_after_ttl["origen_resolucion"], "ttl_automatico");
        assert_eq!(alt_after_ttl["reportes_episodio_count"], 0);
        assert_eq!(alt_after_ttl["tiempo_estimado_muestras"], 0);
        assert!(alt_after_ttl.get("expiracion_ttl").is_none());
        assert!(alt_after_ttl.get("franja_habitual_predominante").is_none());
        assert!(alt_after_ttl.get("tiempo_estimado_mediana").is_none());
    }
    .with_subscriber(subscriber)
    .await;

    // -------------------------------------------------------------------------
    // 9. Auditoría integral de privacidad (BD + respuestas JSON + logs PrivacyTraceLayer)
    // -------------------------------------------------------------------------
    let sensitive_canaries = [
        canary_lat_str,
        canary_lng_str,
        dev_alpha,
        dev_bravo,
        dev_charlie,
        dev_delta,
        dev_abusive,
        dev_echo,
        dev_foxtrot,
        dev_golf,
    ];

    // 9a. Verificar ausencia de columnas GPS o device_id crudo en BD.
    let rep_cols: HashSet<String> = sqlx::query_scalar::<_, String>(
        "SELECT column_name::text FROM information_schema.columns \
         WHERE table_schema = 'public' AND table_name = 'reportes_eventos'",
    )
    .fetch_all(&pool)
    .await
    .expect("columns reportes_eventos")
    .into_iter()
    .collect();
    for forbidden_col in ["lat", "lng", "latitude", "longitude", "device_id", "geom"] {
        assert!(
            !rep_cols.contains(forbidden_col),
            "forbidden column '{forbidden_col}' found in reportes_eventos"
        );
    }

    let cell_cols: HashSet<String> = sqlx::query_scalar::<_, String>(
        "SELECT column_name::text FROM information_schema.columns \
         WHERE table_schema = 'public' AND table_name = 'celdas_h3_estado'",
    )
    .fetch_all(&pool)
    .await
    .expect("columns celdas_h3_estado")
    .into_iter()
    .collect();
    for forbidden_col in [
        "lat",
        "lng",
        "latitude",
        "longitude",
        "device_id",
        "device_id_hash",
    ] {
        assert!(
            !cell_cols.contains(forbidden_col),
            "forbidden column '{forbidden_col}' found in celdas_h3_estado"
        );
    }

    // 9b. Verificar contenido almacenado en reportes_eventos y celdas_h3_estado.
    let stored_hashes: Vec<Vec<u8>> =
        sqlx::query_scalar("SELECT device_id_hash FROM reportes_eventos")
            .fetch_all(&pool)
            .await
            .expect("fetch device_id_hash");
    assert!(!stored_hashes.is_empty());
    for hash_bytes in &stored_hashes {
        assert_eq!(hash_bytes.len(), 32);
        for raw_dev in [
            dev_alpha,
            dev_bravo,
            dev_charlie,
            dev_delta,
            dev_abusive,
            dev_echo,
            dev_foxtrot,
            dev_golf,
        ] {
            assert_ne!(hash_bytes.as_slice(), raw_dev.as_bytes());
        }
    }

    let stored_centroids: Vec<(f64, f64)> =
        sqlx::query_as("SELECT ST_Y(centroide), ST_X(centroide) FROM celdas_h3_estado")
            .fetch_all(&pool)
            .await
            .expect("fetch centroids");
    assert!(!stored_centroids.is_empty());
    let canary_point = GeoPoint::new(canary_lat, canary_lng).expect("valid canary point");
    for (c_lat, c_lng) in stored_centroids {
        assert!(
            (c_lat - canary_point.lat).abs() > 1e-6 || (c_lng - canary_point.lng).abs() > 1e-6,
            "stored centroid ({c_lat}, {c_lng}) must not match user's exact GPS coordinates"
        );
    }

    // 9c. Verificar que ninguna respuesta JSON expuso valores canarios.
    for (idx, body) in recorded_responses.iter().enumerate() {
        for canary in sensitive_canaries {
            assert!(
                !body.contains(canary),
                "sensitive canary '{canary}' leaked in HTTP response #{idx}: {body}"
            );
        }
    }

    // 9d. Verificar trazas capturadas de PrivacyTraceLayer.
    let captured_log_text = logs.as_string();
    assert!(
        captured_log_text.contains("http request completed"),
        "expected PrivacyTraceLayer HTTP logs, got: {captured_log_text}"
    );
    assert!(captured_log_text.contains("/api/v1/reports/outage"));
    assert!(captured_log_text.contains("/api/v1/map/state"));
    for canary in sensitive_canaries {
        assert!(
            !captured_log_text.contains(canary),
            "sensitive canary '{canary}' leaked into logs: {captured_log_text}"
        );
    }
    assert!(
        !captured_log_text.contains(cgnat_ip),
        "client IP leaked into PrivacyTraceLayer logs: {captured_log_text}"
    );

    pool.close().await;
}
