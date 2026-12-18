use std::collections::{HashMap, HashSet};
use std::path::PathBuf;

use bumpoelec_backend::config::DEFAULT_COASTAL_TOLERANCE_METERS;
use bumpoelec_backend::domain::types::{GeoPoint, H3IndexRes8};
use bumpoelec_backend::infrastructure::db::{
    create_pool_with_options, run_migrations, DbPoolConfig,
};
use bumpoelec_backend::infrastructure::ingestion::{ingest_from_directory, IngestionError};
use sqlx::{Connection, PgConnection, PgPool};
use tokio::sync::Mutex;

const DEFAULT_LOCAL_TEST_DB_URL: &str =
    "postgres://bumpoelec:bumpoelec_dev_password@localhost:5432/bumpoelec";
/// Clave compartida de advisory lock de sesión entre binarios de integración (`ingestion_test`, `concurrency_and_geo_test`).
const INTEGRATION_DB_ADVISORY_LOCK_KEY: i64 = 88_442_211;

static INGESTION_TEST_LOCK: Mutex<()> = Mutex::const_new(());

struct CrossBinaryDbGuard {
    _in_proc: tokio::sync::MutexGuard<'static, ()>,
    _lock_conn: PgConnection,
}

impl CrossBinaryDbGuard {
    async fn acquire(db_url: &str) -> Self {
        let in_proc = INGESTION_TEST_LOCK.lock().await;
        let mut lock_conn = PgConnection::connect(db_url)
            .await
            .expect("should connect dedicated advisory lock session");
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

async fn setup_clean_db() -> PgPool {
    let db_url = test_database_url();
    let pool = create_pool_with_options(&db_url, DbPoolConfig::default())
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
    .expect("should truncate tables before ingestion test");
    pool
}

async fn count_table(pool: &PgPool, table: &str) -> i64 {
    let sql = format!("SELECT COUNT(*) FROM {table}");
    sqlx::query_scalar(&sql)
        .fetch_one(pool)
        .await
        .expect("count query should succeed")
}

#[tokio::test]
async fn ingestion_is_idempotent_across_repeated_runs_and_records_exact_audit() {
    let _guard = CrossBinaryDbGuard::acquire(&test_database_url()).await;
    let pool = setup_clean_db().await;
    let dir = fixtures_dir();

    // Primera ejecución sobre los fixtures locales sin acceso a internet.
    let report1 = ingest_from_directory(&pool, &dir, DEFAULT_COASTAL_TOLERANCE_METERS)
        .await
        .expect("first ingestion run should succeed");

    assert_eq!(report1.estados, 4);
    assert_eq!(report1.municipios, 5);
    assert_eq!(report1.parroquias, 6);
    assert_eq!(report1.sectores_osm, 8);
    assert_eq!(report1.infraestructura_electrica, 4);
    assert_eq!(report1.reparadas, 1);
    assert_eq!(report1.descartadas_geometria, 2);
    assert_eq!(report1.descartadas_sin_nombre, 2);
    assert_eq!(report1.descartadas_fuera_pais, 1);

    // Verificar conteos exactos en las 5 tablas tras la 1ª corrida.
    assert_eq!(count_table(&pool, "estados").await, 4);
    assert_eq!(count_table(&pool, "municipios").await, 5);
    assert_eq!(count_table(&pool, "parroquias").await, 6);
    assert_eq!(count_table(&pool, "sectores_osm").await, 8);
    assert_eq!(count_table(&pool, "infraestructura_electrica").await, 4);

    // Segunda ejecución inmediata para validar idempotencia total (0 duplicados).
    let report2 = ingest_from_directory(&pool, &dir, DEFAULT_COASTAL_TOLERANCE_METERS)
        .await
        .expect("second ingestion run should succeed");

    assert_ne!(report1.ejecucion_id, report2.ejecucion_id);
    assert_eq!(report1.estados, report2.estados);
    assert_eq!(report1.municipios, report2.municipios);
    assert_eq!(report1.parroquias, report2.parroquias);
    assert_eq!(report1.sectores_osm, report2.sectores_osm);
    assert_eq!(
        report1.infraestructura_electrica,
        report2.infraestructura_electrica
    );
    assert_eq!(report1.reparadas, report2.reparadas);
    assert_eq!(report1.descartadas_geometria, report2.descartadas_geometria);
    assert_eq!(
        report1.descartadas_sin_nombre,
        report2.descartadas_sin_nombre
    );
    assert_eq!(
        report1.descartadas_fuera_pais,
        report2.descartadas_fuera_pais
    );

    // Mismo conteo exacto tras la 2ª corrida (cero duplicados).
    assert_eq!(count_table(&pool, "estados").await, 4);
    assert_eq!(count_table(&pool, "municipios").await, 5);
    assert_eq!(count_table(&pool, "parroquias").await, 6);
    assert_eq!(count_table(&pool, "sectores_osm").await, 8);
    assert_eq!(count_table(&pool, "infraestructura_electrica").await, 4);

    // Verificar auditoría de la primera ejecución en ingesta_auditoria.
    let audit_rows: Vec<(String, String, String)> = sqlx::query_as(
        "SELECT fuente, clave_origen, accion \
         FROM ingesta_auditoria \
         WHERE ejecucion_id = $1",
    )
    .bind(report1.ejecucion_id)
    .fetch_all(&pool)
    .await
    .expect("query ingesta_auditoria for run 1");

    let audit_set: HashSet<(String, String, String)> = audit_rows.into_iter().collect();
    let expected_audit: HashSet<(String, String, String)> = [
        ("hdx_parroquias", "VE151902", "reparada"),
        ("hdx_parroquias", "VE010199", "descartada_geometria"),
        ("osm_sectores", "node/10098", "descartada_sin_nombre"),
        ("osm_sectores", "node/10099", "descartada_sin_nombre"),
        ("osm_sectores", "node/10097", "descartada_fuera_pais"),
        ("openinframap", "way/30099", "descartada_geometria"),
    ]
    .into_iter()
    .map(|(f, k, a)| (f.to_owned(), k.to_owned(), a.to_owned()))
    .collect();

    assert_eq!(audit_set, expected_audit);

    // Verificar que la segunda ejecución también dejó su propia traza de auditoría.
    let audit_run2_count: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM ingesta_auditoria WHERE ejecucion_id = $1")
            .bind(report2.ejecucion_id)
            .fetch_one(&pool)
            .await
            .expect("query audit count for run 2");
    assert_eq!(audit_run2_count, 6);

    // Verificar que la parroquia reparada existe, es válida y es MultiPolygon, y la degenerada no existe.
    let repaired_check: (bool, String) = sqlx::query_as(
        "SELECT ST_IsValid(geom), GeometryType(geom) FROM parroquias WHERE pcode = 'VE151902'",
    )
    .fetch_one(&pool)
    .await
    .expect("repaired parroquia VE151902 should exist");
    assert!(
        repaired_check.0,
        "repaired parroquia geometry must be valid"
    );
    assert_eq!(repaired_check.1, "MULTIPOLYGON");

    let discarded_exists: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM parroquias WHERE pcode = 'VE010199'")
            .fetch_one(&pool)
            .await
            .expect("query discarded parroquia");
    assert_eq!(discarded_exists, 0);

    pool.close().await;
}

#[tokio::test]
async fn ingestion_computes_valid_reference_points_h3_res8_normalization_and_coastal_links() {
    let _guard = CrossBinaryDbGuard::acquire(&test_database_url()).await;
    let pool = setup_clean_db().await;
    let dir = fixtures_dir();

    ingest_from_directory(&pool, &dir, DEFAULT_COASTAL_TOLERANCE_METERS)
        .await
        .expect("ingestion should succeed");

    // 1. Verificar punto_referencia (SRID 4326, no nulo) y h3_res8_ref válido de Res 8 en las 4 tablas territoriales.
    for table in ["estados", "municipios", "parroquias", "sectores_osm"] {
        let sql = format!(
            "SELECT ST_X(punto_referencia), ST_Y(punto_referencia), ST_SRID(punto_referencia), h3_res8_ref \
             FROM {table}"
        );
        let rows: Vec<(f64, f64, i32, i64)> = sqlx::query_as(&sql)
            .fetch_all(&pool)
            .await
            .expect("query reference points");
        assert!(!rows.is_empty(), "{table} must not be empty");

        for (lng, lat, srid, h3_ref) in rows {
            assert_eq!(srid, 4326, "{table}.punto_referencia must use SRID 4326");
            let parsed_h3 = H3IndexRes8::try_from_i64(h3_ref)
                .expect("h3_res8_ref must be a valid H3 Resolution 8 index");
            let expected_h3 = H3IndexRes8::from_point(
                GeoPoint::new(lat, lng).expect("reference point must be valid WGS84"),
            )
            .expect("reference point must resolve to H3 Res 8");
            assert_eq!(
                parsed_h3, expected_h3,
                "h3_res8_ref in {table} must match punto_referencia"
            );
        }
    }

    // 2. Verificar normalización sin tildes en minúsculas (`lower(unaccent(...))`).
    let normalized_parroquias: HashMap<String, String> =
        sqlx::query_as("SELECT pcode, nombre_normalizado FROM parroquias")
            .fetch_all(&pool)
            .await
            .expect("query parroquias nombre_normalizado")
            .into_iter()
            .collect();
    assert_eq!(
        normalized_parroquias.get("VE230106").map(String::as_str),
        Some("maiquetia")
    );
    assert_eq!(
        normalized_parroquias.get("VE240101").map(String::as_str),
        Some("archipielago los roques")
    );
    assert_eq!(
        normalized_parroquias.get("VE151902").map(String::as_str),
        Some("leoncio martinez")
    );

    let normalized_sectores: HashMap<String, (String, bool, String)> = sqlx::query_as(
        "SELECT s.osm_key, s.nombre_normalizado, s.es_poligono, p.pcode \
         FROM sectores_osm s \
         JOIN parroquias p ON p.id = s.parroquia_id",
    )
    .fetch_all(&pool)
    .await
    .expect("query sectores_osm with parroquia")
    .into_iter()
    .map(|(k, n, poly, pcode)| (k, (n, poly, pcode)))
    .collect();

    assert_eq!(
        normalized_sectores.get("node/10002"),
        Some(&("chacaito".to_owned(), false, "VE010110".to_owned()))
    );
    // Sector costero vinculado mediante respaldo ST_DWithin (<15 km) a Maiquetía.
    assert_eq!(
        normalized_sectores.get("node/10006"),
        Some(&("playa maiquetia".to_owned(), false, "VE230106".to_owned()))
    );
    // Sectores poligonales marcados con es_poligono = true.
    assert_eq!(
        normalized_sectores.get("way/20001"),
        Some(&("la castellana".to_owned(), true, "VE150501".to_owned()))
    );
    assert_eq!(
        normalized_sectores.get("way/20002"),
        Some(&("palo verde".to_owned(), true, "VE151904".to_owned()))
    );

    pool.close().await;
}

#[tokio::test]
async fn ingestion_rejects_invalid_tolerance_and_missing_directory() {
    let _guard = CrossBinaryDbGuard::acquire(&test_database_url()).await;
    let pool = setup_clean_db().await;
    let dir = fixtures_dir();

    let neg_err = ingest_from_directory(&pool, &dir, -10.0)
        .await
        .expect_err("negative coastal tolerance should fail");
    assert!(matches!(neg_err, IngestionError::InvalidParameter { .. }));

    let nan_err = ingest_from_directory(&pool, &dir, f64::NAN)
        .await
        .expect_err("NaN coastal tolerance should fail");
    assert!(matches!(nan_err, IngestionError::InvalidParameter { .. }));

    let missing_dir = dir.join("does-not-exist-subdir");
    let io_err = ingest_from_directory(&pool, &missing_dir, DEFAULT_COASTAL_TOLERANCE_METERS)
        .await
        .expect_err("missing directory should fail with IO error");
    assert!(matches!(io_err, IngestionError::Io { .. }));

    pool.close().await;
}
