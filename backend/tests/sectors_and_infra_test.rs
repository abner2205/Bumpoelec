use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, RwLock};
use std::time::Duration as StdDuration;

use axum::body::Body;
use axum::http::header::{CACHE_CONTROL, CONTENT_TYPE, ETAG, IF_NONE_MATCH};
use axum::http::{Method, Request, StatusCode};
use axum::Router;
use bumpoelec_backend::api::{build_router, AppState};
use bumpoelec_backend::application::infrastructure_service::InfrastructureService;
use bumpoelec_backend::application::ports::{
    ApplicationError, BoxFuture, Clock, InfrastructureItem, InfrastructureRepository,
};
use bumpoelec_backend::config::{AppConfig, DEFAULT_COASTAL_TOLERANCE_METERS};
use bumpoelec_backend::domain::types::{BboxLimits, BoundingBox};
use bumpoelec_backend::infrastructure::cache::InMemoryMapCache;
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

const DEFAULT_LOCAL_TEST_DB_URL: &str =
    "postgres://bumpoelec:bumpoelec_dev_password@localhost:5432/bumpoelec";
const TEST_DEVICE_SALT: &str = "sectors-infra-test-salt-01234567";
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

struct FailingInfrastructureRepo;

impl InfrastructureRepository for FailingInfrastructureRepo {
    fn list_in_bbox(
        &self,
        _bbox: BoundingBox,
    ) -> BoxFuture<'_, Result<Vec<InfrastructureItem>, ApplicationError>> {
        Box::pin(async {
            Err(ApplicationError::Storage {
                context: "simulated OpenInfraMap failure",
                source: sqlx::Error::PoolTimedOut,
            })
        })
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
) -> (StatusCode, axum::http::HeaderMap, Value) {
    let (status, headers, bytes) = get_raw(app, uri, extra_headers).await;
    let text = String::from_utf8_lossy(&bytes);
    let json: Value = serde_json::from_slice(&bytes)
        .unwrap_or_else(|err| panic!("expected JSON body (status {status}, got '{text}'): {err}"));
    (status, headers, json)
}

fn find_item_by<'a>(items: &'a [Value], key: &str, expected: &str) -> &'a Value {
    items
        .iter()
        .find(|item| item.get(key).and_then(Value::as_str) == Some(expected))
        .unwrap_or_else(|| panic!("expected item with {key} == '{expected}' in {items:?}"))
}

#[tokio::test]
async fn infrastructure_endpoint_serves_bbox_partial_venezuela_empty_outside_etag_and_validates_bbox(
) {
    let (_guard, pool, db_url) = setup_db_with_fixtures().await;
    let t0 = Utc
        .with_ymd_and_hms(2026, 6, 15, 12, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(t0));
    let (app, _state) = build_test_app_and_state(&pool, test_config(&db_url, &[]), clock);

    // 1. Bbox válido cubriendo Caracas: devuelve 2 subestaciones y 2 líneas válidas (la degenerada fue descartada).
    let caracas_uri = "/api/v1/map/infrastructure?bbox=-67.0,10.4,-66.7,10.65";
    let (status, headers, body) = get_json(&app, caracas_uri, &[]).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        headers.get(CACHE_CONTROL).and_then(|v| v.to_str().ok()),
        Some("public, max-age=60")
    );
    let etag = headers
        .get(ETAG)
        .and_then(|v| v.to_str().ok())
        .expect("ETag header must be present")
        .to_owned();

    let items = body["items"].as_array().expect("items array");
    assert_eq!(items.len(), 4);

    let marques = find_item_by(items, "osm_key", "node/30001");
    assert_eq!(marques["tipo"], "substation");
    assert_eq!(marques["nombre"], "Subestación El Marqués");
    assert_eq!(marques["voltaje"], "230000");
    assert_eq!(marques["operador"], "CORPOELEC");
    assert_eq!(marques["geometry"]["type"], "Point");

    let boyaca = find_item_by(items, "osm_key", "way/30002");
    assert_eq!(boyaca["tipo"], "substation");
    assert_eq!(boyaca["geometry"]["type"], "Polygon");

    let tacoa_line = find_item_by(items, "osm_key", "way/30003");
    assert_eq!(tacoa_line["tipo"], "line");
    assert_eq!(tacoa_line["geometry"]["type"], "LineString");

    let chacao_line = find_item_by(items, "osm_key", "way/30004");
    assert_eq!(chacao_line["tipo"], "line");
    assert_eq!(chacao_line["geometry"]["type"], "LineString");

    // 2. If-None-Match -> 304 Not Modified con cuerpo vacío y cabeceras de caché.
    let (s_304, h_304, b_304) = get_raw(
        &app,
        caracas_uri,
        &[(IF_NONE_MATCH.as_str(), etag.as_str())],
    )
    .await;
    assert_eq!(s_304, StatusCode::NOT_MODIFIED);
    assert!(b_304.is_empty());
    assert_eq!(
        h_304.get(ETAG).and_then(|v| v.to_str().ok()),
        Some(etag.as_str())
    );
    assert_eq!(
        h_304.get(CACHE_CONTROL).and_then(|v| v.to_str().ok()),
        Some("public, max-age=60")
    );

    // 3. Bbox costero/fronterizo sobresaliendo hacia el mar Caribe (área = 1.45°² <= 4.0°²):
    //    aceptado y devuelve la línea Tacoa - El Marqués que cruza la zona norte.
    let (s_coastal, _, b_coastal) = get_json(
        &app,
        "/api/v1/map/infrastructure?bbox=-67.5,10.55,-66.5,12.0",
        &[],
    )
    .await;
    assert_eq!(s_coastal, StatusCode::OK);
    let coastal_items = b_coastal["items"].as_array().expect("coastal items");
    assert_eq!(coastal_items.len(), 1);
    assert_eq!(coastal_items[0]["osm_key"], "way/30003");

    // 4. Bbox completamente fuera de Venezuela (Bogotá, área 0.56°² <= 4.0°²): 200 OK con lista vacía [].
    let (s_out, _, b_out) = get_json(
        &app,
        "/api/v1/map/infrastructure?bbox=-74.5,4.2,-73.8,5.0",
        &[],
    )
    .await;
    assert_eq!(s_out, StatusCode::OK);
    assert_eq!(b_out["items"].as_array().expect("empty array").len(), 0);

    // 5. Rechazo de bboxes faltantes, inválidos o > 4.0°² con 400 VALIDATION_ERROR.
    for invalid_uri in [
        "/api/v1/map/infrastructure",
        "/api/v1/map/infrastructure?bbox=",
        "/api/v1/map/infrastructure?bbox=bad",
        "/api/v1/map/infrastructure?bbox=-66.7,10.4,-67.0,10.6", // invertido
        "/api/v1/map/infrastructure?bbox=NaN,10.4,-66.7,10.6",
        "/api/v1/map/infrastructure?bbox=-181.0,10.0,-180.5,10.5", // fuera WGS84
        "/api/v1/map/infrastructure?bbox=-70.0,8.0,-66.0,10.5",    // área 10.0 > 4.0
    ] {
        let (st, _, err) = get_json(&app, invalid_uri, &[]).await;
        assert_eq!(
            st,
            StatusCode::BAD_REQUEST,
            "expected 400 for {invalid_uri}"
        );
        assert_eq!(err["error"]["code"], "VALIDATION_ERROR");
        assert_eq!(err["error"]["retryable"], false);
    }

    pool.close().await;
}

#[tokio::test]
async fn infrastructure_failures_are_isolated_from_reports_and_map_state() {
    let (_guard, pool, db_url) = setup_db_with_fixtures().await;
    let t0 = Utc
        .with_ymd_and_hms(2026, 6, 15, 14, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock: Arc<dyn Clock> = Arc::new(MutableClock::new(t0));
    let cfg = test_config(
        &db_url,
        &[
            ("TRUST_PROXY", "true"),
            ("RATE_LIMIT_IP_MAX", "1"),
            ("RATE_LIMIT_IP_WINDOW_SECS", "60"),
        ],
    );
    let hasher = HmacDeviceHasher::new(&cfg.device_hash_salt).expect("valid salt");
    let mut state = AppState::with_clock(pool.clone(), cfg, hasher, clock.clone());

    // Inyectamos un repositorio fallido exclusivamente en la capa OpenInfraMap.
    state.infra_service = InfrastructureService::new(
        clock,
        Arc::new(FailingInfrastructureRepo),
        Arc::new(InMemoryMapCache::new(StdDuration::from_secs(60), 100)),
        BboxLimits::default(),
    );
    let app = build_router(state);

    // 1. La consulta a infraestructura falla limpiamente con 503 SERVICE_UNAVAILABLE.
    let (s_infra, _, j_infra) = get_json(
        &app,
        "/api/v1/map/infrastructure?bbox=-67.0,10.4,-66.7,10.6",
        &[],
    )
    .await;
    assert_eq!(s_infra, StatusCode::SERVICE_UNAVAILABLE);
    assert_eq!(j_infra["error"]["code"], "SERVICE_UNAVAILABLE");
    assert_eq!(j_infra["error"]["retryable"], true);

    // 2. El envío de reportes y la consulta del estado eléctrico del mapa siguen operando al 100%.
    let (s_rep, _, j_rep) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "infra-isolation-dev-000001",
            "origen": "gps",
            "lat": 10.496,
            "lng": -66.849
        }),
        &[("x-forwarded-for", "190.50.60.70")],
    )
    .await;
    assert_eq!(s_rep, StatusCode::OK);
    assert_eq!(j_rep["estado"], "sin_luz_probable");

    // 3. Agotamos la cuota de escritura por IP (1) -> siguiente escritura da 429, pero /map/state sigue 200 OK.
    let (s_429, _, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "infra-isolation-dev-000002",
            "origen": "gps",
            "lat": 10.491,
            "lng": -66.865
        }),
        &[("x-forwarded-for", "190.50.60.70")],
    )
    .await;
    assert_eq!(s_429, StatusCode::TOO_MANY_REQUESTS);

    let (s_map, _, j_map) = get_json(
        &app,
        "/api/v1/map/state?level=estado",
        &[("x-forwarded-for", "190.50.60.70")],
    )
    .await;
    assert_eq!(s_map, StatusCode::OK);
    let miranda = find_item_by(j_map["items"].as_array().expect("estados"), "pcode", "VE15");
    assert_eq!(miranda["estado"], "sin_luz_probable");

    pool.close().await;
}

#[tokio::test]
async fn territories_hierarchy_navigates_all_levels_and_returns_404_and_400_on_invalid_ids() {
    let (_guard, pool, db_url) = setup_db_with_fixtures().await;
    let t0 = Utc
        .with_ymd_and_hms(2026, 6, 15, 12, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(t0));
    let (app, _state) = build_test_app_and_state(&pool, test_config(&db_url, &[]), clock);

    // 1. Estados ordenados alfabéticamente con centroide, h3_index y estado eléctrico.
    let (s_est, _, j_est) = get_json(&app, "/api/v1/territories/estados", &[]).await;
    assert_eq!(s_est, StatusCode::OK);
    let estados = j_est["items"].as_array().expect("estados array");
    assert_eq!(estados.len(), 4);
    let nombres_est: Vec<&str> = estados
        .iter()
        .map(|e| e["nombre"].as_str().expect("nombre"))
        .collect();
    assert_eq!(
        nombres_est,
        vec![
            "Dependencias Federales",
            "Distrito Capital",
            "La Guaira",
            "Miranda"
        ]
    );
    let miranda = find_item_by(estados, "pcode", "VE15");
    assert!(miranda["centroide"]["lat"].as_f64().is_some());
    assert!(miranda["centroide"]["lng"].as_f64().is_some());
    assert!(miranda["h3_index"].as_str().is_some());
    assert_eq!(miranda["estado"], "sin_datos");
    assert_eq!(miranda["porcentaje_afectacion"], 0.0);
    let miranda_id = miranda["id"].as_i64().expect("miranda id");

    // 2. Municipios de Miranda: Chacao y Sucre.
    let (s_mun, _, j_mun) = get_json(
        &app,
        &format!("/api/v1/territories/estados/{miranda_id}/municipios"),
        &[],
    )
    .await;
    assert_eq!(s_mun, StatusCode::OK);
    let municipios = j_mun["items"].as_array().expect("municipios array");
    assert_eq!(municipios.len(), 2);
    let chacao_mun = find_item_by(municipios, "pcode", "VE1505");
    assert_eq!(chacao_mun["estado_id"], miranda_id);
    let chacao_mun_id = chacao_mun["id"].as_i64().expect("chacao mun id");

    // 3. Parroquias de Chacao: Chacao (VE150501).
    let (s_parr, _, j_parr) = get_json(
        &app,
        &format!("/api/v1/territories/municipios/{chacao_mun_id}/parroquias"),
        &[],
    )
    .await;
    assert_eq!(s_parr, StatusCode::OK);
    let parroquias = j_parr["items"].as_array().expect("parroquias array");
    assert_eq!(parroquias.len(), 1);
    let chacao_parr = &parroquias[0];
    assert_eq!(chacao_parr["pcode"], "VE150501");
    assert_eq!(chacao_parr["municipio_id"], chacao_mun_id);
    assert_eq!(chacao_parr["estado_id"], miranda_id);
    let chacao_parr_id = chacao_parr["id"].as_i64().expect("chacao parr id");

    // 4. Sectores de la parroquia Chacao: Altamira (nodo), La Castellana (polígono), Los Palos Grandes (nodo).
    let (s_sec, _, j_sec) = get_json(
        &app,
        &format!("/api/v1/territories/parroquias/{chacao_parr_id}/sectores"),
        &[],
    )
    .await;
    assert_eq!(s_sec, StatusCode::OK);
    let sectores = j_sec["items"].as_array().expect("sectores array");
    assert_eq!(sectores.len(), 3);

    let altamira = find_item_by(sectores, "nombre", "Altamira");
    assert_eq!(altamira["es_poligono"], false);
    assert_eq!(altamira["tipo_lugar"], "neighbourhood");
    assert_eq!(altamira["parroquia_nombre"], "Chacao");
    assert_eq!(altamira["municipio_nombre"], "Chacao");
    assert_eq!(altamira["estado_nombre"], "Miranda");
    assert_eq!(altamira["estado"], "sin_datos");

    let castellana = find_item_by(sectores, "nombre", "La Castellana");
    assert_eq!(castellana["es_poligono"], true);

    // 5. 404 NOT_FOUND para padres inexistentes en los tres niveles jerárquicos.
    for missing_uri in [
        "/api/v1/territories/estados/999999/municipios",
        "/api/v1/territories/municipios/999999/parroquias",
        "/api/v1/territories/parroquias/999999/sectores",
    ] {
        let (st, _, err) = get_json(&app, missing_uri, &[]).await;
        assert_eq!(st, StatusCode::NOT_FOUND, "expected 404 for {missing_uri}");
        assert_eq!(err["error"]["code"], "NOT_FOUND");
        assert_eq!(err["error"]["retryable"], false);
    }

    // 6. 400 VALIDATION_ERROR para IDs no numéricos o <= 0.
    for invalid_uri in [
        "/api/v1/territories/estados/abc/municipios",
        "/api/v1/territories/estados/0/municipios",
        "/api/v1/territories/municipios/-1/parroquias",
        "/api/v1/territories/parroquias/0/sectores",
    ] {
        let (st, _, err) = get_json(&app, invalid_uri, &[]).await;
        assert_eq!(
            st,
            StatusCode::BAD_REQUEST,
            "expected 400 for {invalid_uri}"
        );
        assert_eq!(err["error"]["code"], "VALIDATION_ERROR");
    }

    pool.close().await;
}

#[tokio::test]
async fn sector_search_handles_short_queries_accents_typos_pagination_and_node_vs_polygon_ttl_state(
) {
    let (_guard, pool, db_url) = setup_db_with_fixtures().await;
    let t0 = Utc
        .with_ymd_and_hms(2026, 6, 15, 9, 0, 0)
        .single()
        .expect("valid timestamp");
    let clock = Arc::new(MutableClock::new(t0));
    let (app, _state) = build_test_app_and_state(&pool, test_config(&db_url, &[]), clock.clone());

    // 1. Cortocircuito < 2 caracteres: 200 OK con lista paginada vacía (total: 0).
    for short_uri in [
        "/api/v1/sectors/search",
        "/api/v1/sectors/search?q=",
        "/api/v1/sectors/search?q=%20%20%20",
        "/api/v1/sectors/search?q=a&page=1&limit=10",
        "/api/v1/sectors/search?q=%20%C3%A1%20&page=2&limit=5",
    ] {
        let (st, _, body) = get_json(&app, short_uri, &[]).await;
        assert_eq!(st, StatusCode::OK, "expected 200 for {short_uri}");
        assert_eq!(body["items"].as_array().expect("items").len(), 0);
        assert_eq!(body["total"], 0);
    }

    // 2. Paginación inválida -> 400 VALIDATION_ERROR.
    for bad_page_uri in [
        "/api/v1/sectors/search?q=altamira&page=0",
        "/api/v1/sectors/search?q=altamira&limit=0",
        "/api/v1/sectors/search?q=altamira&limit=51",
        "/api/v1/sectors/search?q=altamira&page=abc",
        "/api/v1/sectors/search?q=&page=0",
    ] {
        let (st, _, err) = get_json(&app, bad_page_uri, &[]).await;
        assert_eq!(
            st,
            StatusCode::BAD_REQUEST,
            "expected 400 for {bad_page_uri}"
        );
        assert_eq!(err["error"]["code"], "VALIDATION_ERROR");
    }

    // 3. Búsqueda sin tildes y mayúsculas: "chacaito" -> "Chacaíto", "MAIQUETIA" -> "Maiquetía" + "Playa Maiquetía".
    let (s_cha, _, j_cha) = get_json(&app, "/api/v1/sectors/search?q=chacaito", &[]).await;
    assert_eq!(s_cha, StatusCode::OK);
    let cha_items = j_cha["items"].as_array().expect("chacaito items");
    assert!(!cha_items.is_empty());
    assert_eq!(cha_items[0]["nombre"], "Chacaíto");
    assert_eq!(cha_items[0]["nivel"], "sector");
    assert_eq!(cha_items[0]["es_poligono"], false);
    assert_eq!(cha_items[0]["parroquia_nombre"], "El Recreo");
    assert_eq!(cha_items[0]["estado_nombre"], "Distrito Capital");

    let (s_mai, _, j_mai) = get_json(&app, "/api/v1/sectors/search?q=MAIQUETIA", &[]).await;
    assert_eq!(s_mai, StatusCode::OK);
    let mai_items = j_mai["items"].as_array().expect("maiquetia items");
    assert!(mai_items.len() >= 2);
    // Coincidencia exacta "Maiquetía" (parroquia) debe rankear antes de subcadena "Playa Maiquetía" (sector).
    assert_eq!(mai_items[0]["nombre"], "Maiquetía");
    assert_eq!(mai_items[0]["nivel"], "parroquia");
    let playa = find_item_by(mai_items, "nombre", "Playa Maiquetía");
    assert_eq!(playa["nivel"], "sector");

    // 4. Búsqueda con error tipográfico menor (pg_trgm): "altmira" -> "Altamira", "castelana" -> "La Castellana".
    let (s_typ1, _, j_typ1) = get_json(&app, "/api/v1/sectors/search?q=altmira", &[]).await;
    assert_eq!(s_typ1, StatusCode::OK);
    let typ1_items = j_typ1["items"].as_array().expect("altmira items");
    assert!(!typ1_items.is_empty());
    assert_eq!(typ1_items[0]["nombre"], "Altamira");
    let altamira_id = typ1_items[0]["id"].as_i64().expect("altamira id");

    let (s_typ2, _, j_typ2) = get_json(&app, "/api/v1/sectors/search?q=castelana", &[]).await;
    assert_eq!(s_typ2, StatusCode::OK);
    let typ2_items = j_typ2["items"].as_array().expect("castelana items");
    assert!(!typ2_items.is_empty());
    assert_eq!(typ2_items[0]["nombre"], "La Castellana");
    assert_eq!(typ2_items[0]["es_poligono"], true);

    // 5. Paginación: buscar "la" devuelve varios resultados (La Guaira, La Castellana, Playa Maiquetía, etc.).
    let (s_p1, _, j_p1) = get_json(&app, "/api/v1/sectors/search?q=la&page=1&limit=2", &[]).await;
    assert_eq!(s_p1, StatusCode::OK);
    let total_la = j_p1["total"].as_u64().expect("total");
    assert!(
        total_la >= 3,
        "expected at least 3 matches for 'la', got {total_la}"
    );
    assert_eq!(j_p1["page"], 1);
    assert_eq!(j_p1["limit"], 2);
    assert_eq!(j_p1["items"].as_array().expect("p1").len(), 2);

    let (s_p2, _, j_p2) = get_json(&app, "/api/v1/sectors/search?q=la&page=2&limit=2", &[]).await;
    assert_eq!(s_p2, StatusCode::OK);
    assert_eq!(j_p2["total"], total_la);
    assert_eq!(j_p2["page"], 2);
    assert!(!j_p2["items"].as_array().expect("p2").is_empty());
    assert_ne!(j_p2["items"][0]["nombre"], j_p1["items"][0]["nombre"]);

    // Página fuera de rango mantiene `total` real con `items: []`.
    let (s_p99, _, j_p99) =
        get_json(&app, "/api/v1/sectors/search?q=la&page=99&limit=2", &[]).await;
    assert_eq!(s_p99, StatusCode::OK);
    assert_eq!(j_p99["total"], total_la);
    assert_eq!(j_p99["items"].as_array().expect("p99").len(), 0);

    // 6. Derivación del estado eléctrico en NODO OSM (`Altamira`) vía su `h3_res8_ref`:
    let (s_out_node, _, _) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "sector-node-device-000001",
            "origen": "manual",
            "sector_id": altamira_id
        }),
        &[],
    )
    .await;
    assert_eq!(s_out_node, StatusCode::OK);

    let (_, _, j_alt_active) = get_json(&app, "/api/v1/sectors/search?q=altamira", &[]).await;
    let alt_active = &j_alt_active["items"][0];
    assert_eq!(alt_active["nombre"], "Altamira");
    assert_eq!(alt_active["es_poligono"], false);
    assert_eq!(alt_active["estado"], "sin_luz_probable");
    assert_eq!(alt_active["conteos"]["sin_luz_probable"], 1);
    assert_eq!(alt_active["conteos"]["celdas_con_datos"], 1);
    assert_eq!(alt_active["porcentaje_afectacion"], 100.0);
    assert!(alt_active["ultima_actualizacion"].as_str().is_some());

    // 7. Derivación del estado eléctrico en POLÍGONO OSM (`Palo Verde`: [-66.805, 10.475]..[-66.785, 10.495]):
    //    Creamos 2 celdas H3 Res 8 distintas dentro del polígono:
    //    - Punto 1 (-66.800, 10.480): 2 dispositivos reportan caída -> `sin_luz_confirmado`
    //    - Punto 2 (-66.790, 10.490): 1 dispositivo reporta restablecimiento -> `con_luz`
    //    El polígono debe agregar ambas celdas: severidad máxima `sin_luz_confirmado`, 1 confirmado + 1 con_luz = 50.0%!
    let (s_pv1, _, r_pv1) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "sector-poly-device-000001",
            "origen": "gps",
            "lat": 10.480,
            "lng": -66.800
        }),
        &[],
    )
    .await;
    assert_eq!(s_pv1, StatusCode::OK);
    let pv_cell_1 = r_pv1["h3_index"].as_str().expect("pv cell 1").to_owned();

    clock.set(t0 + Duration::minutes(5));
    let (s_pv2, _, r_pv2) = post_json(
        &app,
        "/api/v1/reports/outage",
        &json!({
            "device_id": "sector-poly-device-000002",
            "origen": "manual",
            "h3_index": pv_cell_1
        }),
        &[],
    )
    .await;
    assert_eq!(s_pv2, StatusCode::OK);
    assert_eq!(r_pv2["estado"], "sin_luz_confirmado");

    clock.set(t0 + Duration::minutes(8));
    let (s_pv3, _, r_pv3) = post_json(
        &app,
        "/api/v1/reports/restoration",
        &json!({
            "device_id": "sector-poly-device-000003",
            "origen": "gps",
            "lat": 10.490,
            "lng": -66.790
        }),
        &[],
    )
    .await;
    assert_eq!(s_pv3, StatusCode::OK);
    let pv_cell_2 = r_pv3["h3_index"].as_str().expect("pv cell 2").to_owned();
    assert_ne!(
        pv_cell_1, pv_cell_2,
        "both Palo Verde points must land in distinct H3 Res 8 cells"
    );

    let (_, _, j_pv) = get_json(&app, "/api/v1/sectors/search?q=palo%20verde", &[]).await;
    let pv_item = &j_pv["items"][0];
    assert_eq!(pv_item["nombre"], "Palo Verde");
    assert_eq!(pv_item["nivel"], "sector");
    assert_eq!(pv_item["es_poligono"], true);
    assert_eq!(pv_item["estado"], "sin_luz_confirmado");
    assert_eq!(pv_item["conteos"]["sin_luz_confirmado"], 1);
    assert_eq!(pv_item["conteos"]["sin_luz_probable"], 0);
    assert_eq!(pv_item["conteos"]["con_luz"], 1);
    assert_eq!(pv_item["conteos"]["celdas_con_datos"], 2);
    assert_eq!(pv_item["porcentaje_afectacion"], 50.0);
    assert!(pv_item["ultima_actualizacion"].as_str().is_some());

    // Verificamos también consistencia en el endpoint jerárquico de sectores de Petare.
    let petare_parr_id = pv_item["parroquia_id"]
        .as_i64()
        .expect("petare parroquia id");
    let (_, _, j_petare_secs) = get_json(
        &app,
        &format!("/api/v1/territories/parroquias/{petare_parr_id}/sectores"),
        &[],
    )
    .await;
    let pv_hier = find_item_by(
        j_petare_secs["items"].as_array().expect("petare sectores"),
        "nombre",
        "Palo Verde",
    );
    assert_eq!(pv_hier["estado"], "sin_luz_confirmado");
    assert_eq!(pv_hier["conteos"]["celdas_con_datos"], 2);
    assert_eq!(pv_hier["porcentaje_afectacion"], 50.0);

    // 8. Consistencia inmediata TTL on-read (RF-09 + RF-15):
    //    Avanzamos el reloj 12h + 10 min SIN correr el worker Tokio:
    //    tanto el nodo (`Altamira`), el polígono (`Palo Verde`) y la navegación jerárquica (`Miranda`)
    //    deben reportar inmediatamente `con_luz` con `0.0%` de afectación!
    clock.set(t0 + Duration::hours(12) + Duration::minutes(10));

    let (_, _, j_alt_ttl) = get_json(&app, "/api/v1/sectors/search?q=altamira", &[]).await;
    assert_eq!(j_alt_ttl["items"][0]["estado"], "con_luz");
    assert_eq!(j_alt_ttl["items"][0]["conteos"]["con_luz"], 1);
    assert_eq!(j_alt_ttl["items"][0]["porcentaje_afectacion"], 0.0);

    let (_, _, j_pv_ttl) = get_json(&app, "/api/v1/sectors/search?q=palo%20verde", &[]).await;
    assert_eq!(j_pv_ttl["items"][0]["estado"], "con_luz");
    assert_eq!(j_pv_ttl["items"][0]["conteos"]["sin_luz_confirmado"], 0);
    assert_eq!(j_pv_ttl["items"][0]["conteos"]["con_luz"], 2);
    assert_eq!(j_pv_ttl["items"][0]["conteos"]["celdas_con_datos"], 2);
    assert_eq!(j_pv_ttl["items"][0]["porcentaje_afectacion"], 0.0);

    let (_, _, j_est_ttl) = get_json(&app, "/api/v1/territories/estados", &[]).await;
    let miranda_ttl = find_item_by(
        j_est_ttl["items"].as_array().expect("estados"),
        "pcode",
        "VE15",
    );
    assert_eq!(miranda_ttl["estado"], "con_luz");
    assert_eq!(miranda_ttl["conteos"]["con_luz"], 3);
    assert_eq!(miranda_ttl["conteos"]["celdas_con_datos"], 3);
    assert_eq!(miranda_ttl["porcentaje_afectacion"], 0.0);

    pool.close().await;
}
