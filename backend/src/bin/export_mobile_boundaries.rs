//! CLI de exportación de límites administrativos simplificados y comprimidos (`gzip`)
//! para los assets locales de la app móvil Bumpoelec (RF-06.1).
//!
//! Uso:
//! `cargo run --manifest-path backend/Cargo.toml --bin export_mobile_boundaries -- --output-dir mobile/assets/boundaries`

use std::io::Write;
use std::path::{Path, PathBuf};

use anyhow::{bail, Context};
use bumpoelec_backend::config::AppConfig;
use bumpoelec_backend::infrastructure::db::create_pool;
use bumpoelec_backend::init_tracing;
use flate2::{Compression, GzBuilder};
use serde_json::{json, Value};
use sqlx::{FromRow, PgPool};

/// Presupuesto máximo por defecto para los 3 archivos `.geojson.gz` combinados (`2,5 MiB`).
const DEFAULT_MAX_TOTAL_BYTES: usize = 2_621_440;
/// Tolerancia de simplificación topológica por defecto para Estados (grados WGS84).
const DEFAULT_TOL_ESTADO: f64 = 0.005;
/// Tolerancia de simplificación topológica por defecto para Municipios (grados WGS84).
const DEFAULT_TOL_MUNICIPIO: f64 = 0.002;
/// Tolerancia de simplificación topológica por defecto para Parroquias (grados WGS84).
const DEFAULT_TOL_PARROQUIA: f64 = 0.001;
/// Precisión decimal de coordenadas WGS84 emitidas por `ST_AsGeoJSON`.
const GEOJSON_DECIMAL_DIGITS: i32 = 5;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum BoundaryLevel {
    Estados,
    Municipios,
    Parroquias,
}

impl BoundaryLevel {
    fn table_name(self) -> &'static str {
        match self {
            Self::Estados => "estados",
            Self::Municipios => "municipios",
            Self::Parroquias => "parroquias",
        }
    }

    fn output_file_name(self) -> &'static str {
        match self {
            Self::Estados => "estados.geojson.gz",
            Self::Municipios => "municipios.geojson.gz",
            Self::Parroquias => "parroquias.geojson.gz",
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
struct CliConfig {
    output_dir: PathBuf,
    max_total_bytes: usize,
    tol_estado: f64,
    tol_municipio: f64,
    tol_parroquia: f64,
}

impl CliConfig {
    fn tolerance_for(&self, level: BoundaryLevel) -> f64 {
        match level {
            BoundaryLevel::Estados => self.tol_estado,
            BoundaryLevel::Municipios => self.tol_municipio,
            BoundaryLevel::Parroquias => self.tol_parroquia,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
enum CliAction {
    Run(CliConfig),
    Help,
}

#[derive(Debug, Clone, PartialEq, Eq, FromRow)]
struct BoundaryRow {
    pcode: String,
    nombre: String,
    geojson: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct ExportBundle {
    estados: Vec<u8>,
    municipios: Vec<u8>,
    parroquias: Vec<u8>,
}

impl ExportBundle {
    fn total_bytes(&self) -> anyhow::Result<usize> {
        self.estados
            .len()
            .checked_add(self.municipios.len())
            .and_then(|sum| sum.checked_add(self.parroquias.len()))
            .context("compressed bundle size overflow")
    }
}

fn next_flag_value<I>(flag: &str, iter: &mut I) -> anyhow::Result<String>
where
    I: Iterator<Item = String>,
{
    let Some(val) = iter.next() else {
        bail!("missing value after {flag}");
    };
    if val.trim().is_empty() {
        bail!("{flag} value must not be empty");
    }
    Ok(val)
}

fn parse_positive_usize(flag: &str, raw: &str) -> anyhow::Result<usize> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        bail!("{flag} value must not be empty");
    }
    let parsed = trimmed
        .parse::<usize>()
        .with_context(|| format!("invalid integer for {flag}: '{trimmed}'"))?;
    if parsed == 0 {
        bail!("{flag} must be greater than 0");
    }
    Ok(parsed)
}

fn parse_non_negative_f64(flag: &str, raw: &str) -> anyhow::Result<f64> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        bail!("{flag} value must not be empty");
    }
    let parsed = trimmed
        .parse::<f64>()
        .with_context(|| format!("invalid float for {flag}: '{trimmed}'"))?;
    if !parsed.is_finite() || parsed < 0.0 {
        bail!("{flag} must be a finite number >= 0");
    }
    Ok(parsed)
}

fn parse_args<I, S>(args: I) -> anyhow::Result<CliAction>
where
    I: IntoIterator<Item = S>,
    S: Into<String>,
{
    let mut iter = args.into_iter().map(Into::into);
    // Ignorar el nombre del ejecutable (argv[0]).
    let _program = iter.next();

    let mut output_dir: Option<PathBuf> = None;
    let mut max_total_bytes = DEFAULT_MAX_TOTAL_BYTES;
    let mut tol_estado = DEFAULT_TOL_ESTADO;
    let mut tol_municipio = DEFAULT_TOL_MUNICIPIO;
    let mut tol_parroquia = DEFAULT_TOL_PARROQUIA;

    while let Some(arg) = iter.next() {
        if matches!(arg.as_str(), "-h" | "--help") {
            return Ok(CliAction::Help);
        }

        if arg == "--output-dir" {
            output_dir = Some(PathBuf::from(next_flag_value("--output-dir", &mut iter)?));
        } else if let Some(val) = arg.strip_prefix("--output-dir=") {
            if val.trim().is_empty() {
                bail!("--output-dir value must not be empty");
            }
            output_dir = Some(PathBuf::from(val));
        } else if arg == "--max-total-bytes" {
            let val = next_flag_value("--max-total-bytes", &mut iter)?;
            max_total_bytes = parse_positive_usize("--max-total-bytes", &val)?;
        } else if let Some(val) = arg.strip_prefix("--max-total-bytes=") {
            max_total_bytes = parse_positive_usize("--max-total-bytes", val)?;
        } else if arg == "--tol-estado" {
            let val = next_flag_value("--tol-estado", &mut iter)?;
            tol_estado = parse_non_negative_f64("--tol-estado", &val)?;
        } else if let Some(val) = arg.strip_prefix("--tol-estado=") {
            tol_estado = parse_non_negative_f64("--tol-estado", val)?;
        } else if arg == "--tol-municipio" {
            let val = next_flag_value("--tol-municipio", &mut iter)?;
            tol_municipio = parse_non_negative_f64("--tol-municipio", &val)?;
        } else if let Some(val) = arg.strip_prefix("--tol-municipio=") {
            tol_municipio = parse_non_negative_f64("--tol-municipio", val)?;
        } else if arg == "--tol-parroquia" {
            let val = next_flag_value("--tol-parroquia", &mut iter)?;
            tol_parroquia = parse_non_negative_f64("--tol-parroquia", &val)?;
        } else if let Some(val) = arg.strip_prefix("--tol-parroquia=") {
            tol_parroquia = parse_non_negative_f64("--tol-parroquia", val)?;
        } else {
            bail!(
                "unrecognized argument '{arg}' (expected --output-dir <path> and optional budget/tolerance flags)"
            );
        }
    }

    let Some(output_dir) = output_dir else {
        bail!("missing required argument: --output-dir <path>");
    };

    Ok(CliAction::Run(CliConfig {
        output_dir,
        max_total_bytes,
        tol_estado,
        tol_municipio,
        tol_parroquia,
    }))
}

fn usage_text() -> &'static str {
    "Usage: export_mobile_boundaries --output-dir <path> [options]\n\
     \n\
     Options:\n\
       --output-dir <path>        Destination directory for {estados,municipios,parroquias}.geojson.gz\n\
       --max-total-bytes <bytes>  Max combined gzip budget in bytes (default: 2621440 = 2.5 MiB)\n\
       --tol-estado <deg>         ST_SimplifyPreserveTopology tolerance for estados (default: 0.005)\n\
       --tol-municipio <deg>      ST_SimplifyPreserveTopology tolerance for municipios (default: 0.002)\n\
       --tol-parroquia <deg>      ST_SimplifyPreserveTopology tolerance for parroquias (default: 0.001)\n\
       -h, --help                 Show this help message"
}

fn validate_polygon_geometry(pcode: &str, raw_geojson: &str) -> anyhow::Result<Value> {
    let geometry: Value = serde_json::from_str(raw_geojson)
        .with_context(|| format!("invalid GeoJSON geometry for pcode '{pcode}'"))?;

    let geom_type = geometry
        .get("type")
        .and_then(Value::as_str)
        .with_context(|| format!("missing geometry.type for pcode '{pcode}'"))?;

    if !matches!(geom_type, "Polygon" | "MultiPolygon") {
        bail!(
            "unsupported geometry type '{geom_type}' for pcode '{pcode}' (expected Polygon or MultiPolygon)"
        );
    }

    let coords_empty = geometry
        .get("coordinates")
        .and_then(Value::as_array)
        .is_none_or(Vec::is_empty);

    if coords_empty {
        bail!("empty coordinates array for pcode '{pcode}'");
    }

    Ok(geometry)
}

fn build_feature_collection(rows: &[BoundaryRow]) -> anyhow::Result<Value> {
    let mut features = Vec::with_capacity(rows.len());

    for row in rows {
        let pcode = row.pcode.trim();
        let nombre = row.nombre.trim();
        if pcode.is_empty() {
            bail!("encountered administrative boundary with empty pcode");
        }
        if nombre.is_empty() {
            bail!("encountered administrative boundary with empty nombre for pcode '{pcode}'");
        }

        let geometry = validate_polygon_geometry(pcode, &row.geojson)?;
        features.push(json!({
            "type": "Feature",
            "properties": {
                "pcode": pcode,
                "nombre": nombre,
            },
            "geometry": geometry,
        }));
    }

    Ok(json!({
        "type": "FeatureCollection",
        "features": features,
    }))
}

fn compress_gzip(raw: &[u8]) -> anyhow::Result<Vec<u8>> {
    // Usar mtime(0) para que la salida gzip sea reproducible byte a byte.
    let mut encoder = GzBuilder::new()
        .mtime(0)
        .write(Vec::new(), Compression::best());
    encoder
        .write_all(raw)
        .context("failed to compress GeoJSON payload with gzip")?;
    encoder
        .finish()
        .context("failed to finalize gzip encoder stream")
}

fn encode_level_gzip(rows: &[BoundaryRow]) -> anyhow::Result<Vec<u8>> {
    let collection = build_feature_collection(rows)?;
    let raw_json =
        serde_json::to_vec(&collection).context("failed to serialize compact FeatureCollection")?;
    compress_gzip(&raw_json)
}

fn validate_total_budget(bundle: &ExportBundle, max_total_bytes: usize) -> anyhow::Result<usize> {
    let total = bundle.total_bytes()?;
    if total > max_total_bytes {
        bail!(
            "compressed boundary assets exceed budget: {total} bytes > max {max_total_bytes} bytes \
             (estados={}, municipios={}, parroquias={})",
            bundle.estados.len(),
            bundle.municipios.len(),
            bundle.parroquias.len()
        );
    }
    Ok(total)
}

fn write_atomic_file(target_path: &Path, bytes: &[u8]) -> anyhow::Result<()> {
    let file_name = target_path
        .file_name()
        .and_then(|name| name.to_str())
        .context("target path has invalid file name")?;
    let tmp_path = target_path.with_file_name(format!(".{file_name}.tmp"));

    if let Err(err) = std::fs::write(&tmp_path, bytes) {
        let _ = std::fs::remove_file(&tmp_path);
        return Err(err)
            .with_context(|| format!("failed to write temporary file '{}'", tmp_path.display()));
    }

    if let Err(err) = std::fs::rename(&tmp_path, target_path) {
        let _ = std::fs::remove_file(&tmp_path);
        return Err(err).with_context(|| {
            format!(
                "failed to move temporary file '{}' to '{}'",
                tmp_path.display(),
                target_path.display()
            )
        });
    }

    Ok(())
}

fn write_bundle_if_within_budget(
    output_dir: &Path,
    bundle: &ExportBundle,
    max_total_bytes: usize,
) -> anyhow::Result<usize> {
    let total_bytes = validate_total_budget(bundle, max_total_bytes)?;

    std::fs::create_dir_all(output_dir).with_context(|| {
        format!(
            "failed to create output directory '{}'",
            output_dir.display()
        )
    })?;

    for (level, payload) in [
        (BoundaryLevel::Estados, bundle.estados.as_slice()),
        (BoundaryLevel::Municipios, bundle.municipios.as_slice()),
        (BoundaryLevel::Parroquias, bundle.parroquias.as_slice()),
    ] {
        let path = output_dir.join(level.output_file_name());
        write_atomic_file(&path, payload)?;
    }

    Ok(total_bytes)
}

async fn fetch_level_rows(
    pool: &PgPool,
    level: BoundaryLevel,
    tolerance: f64,
) -> anyhow::Result<Vec<BoundaryRow>> {
    // El nombre de tabla proviene únicamente de BoundaryLevel (lista blanca estática).
    let query = format!(
        "SELECT
            pcode,
            nombre,
            ST_AsGeoJSON(
                CASE
                    WHEN simplified IS NULL
                         OR ST_IsEmpty(simplified)
                         OR ST_GeometryType(simplified) NOT IN ('ST_Polygon', 'ST_MultiPolygon')
                    THEN ST_Multi(geom)
                    ELSE ST_Multi(simplified)
                END,
                $2
            ) AS geojson
         FROM (
             SELECT
                 pcode,
                 nombre,
                 geom,
                 ST_SimplifyPreserveTopology(geom, $1) AS simplified
             FROM {table}
         ) AS t
         WHERE NOT ST_IsEmpty(geom)
         ORDER BY pcode ASC",
        table = level.table_name()
    );

    let rows = sqlx::query_as::<_, BoundaryRow>(&query)
        .bind(tolerance)
        .bind(GEOJSON_DECIMAL_DIGITS)
        .fetch_all(pool)
        .await
        .with_context(|| format!("failed to query {} from PostGIS", level.table_name()))?;

    Ok(rows)
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let _ = dotenvy::dotenv();
    init_tracing();

    let cli = match parse_args(std::env::args())? {
        CliAction::Help => {
            tracing::info!("{}", usage_text());
            return Ok(());
        }
        CliAction::Run(cli) => cli,
    };

    let app_config = AppConfig::from_env()
        .context("failed to load backend configuration (see infra/.env.example)")?;

    tracing::info!(
        output_dir = %cli.output_dir.display(),
        max_total_bytes = cli.max_total_bytes,
        tol_estado = cli.tol_estado,
        tol_municipio = cli.tol_municipio,
        tol_parroquia = cli.tol_parroquia,
        "exporting simplified mobile boundary assets"
    );

    let pool = create_pool(&app_config)
        .await
        .context("failed to establish PostgreSQL/PostGIS connection pool")?;

    let estados_rows = fetch_level_rows(
        &pool,
        BoundaryLevel::Estados,
        cli.tolerance_for(BoundaryLevel::Estados),
    )
    .await?;
    let municipios_rows = fetch_level_rows(
        &pool,
        BoundaryLevel::Municipios,
        cli.tolerance_for(BoundaryLevel::Municipios),
    )
    .await?;
    let parroquias_rows = fetch_level_rows(
        &pool,
        BoundaryLevel::Parroquias,
        cli.tolerance_for(BoundaryLevel::Parroquias),
    )
    .await?;

    pool.close().await;

    let bundle = ExportBundle {
        estados: encode_level_gzip(&estados_rows)?,
        municipios: encode_level_gzip(&municipios_rows)?,
        parroquias: encode_level_gzip(&parroquias_rows)?,
    };

    let total_bytes = write_bundle_if_within_budget(&cli.output_dir, &bundle, cli.max_total_bytes)?;

    tracing::info!(
        estados_count = estados_rows.len(),
        estados_bytes = bundle.estados.len(),
        municipios_count = municipios_rows.len(),
        municipios_bytes = bundle.municipios.len(),
        parroquias_count = parroquias_rows.len(),
        parroquias_bytes = bundle.parroquias.len(),
        total_bytes,
        max_total_bytes = cli.max_total_bytes,
        "mobile boundary assets exported successfully"
    );

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::read::GzDecoder;
    use std::io::Read;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn sample_polygon_row(pcode: &str, nombre: &str) -> BoundaryRow {
        BoundaryRow {
            pcode: pcode.to_owned(),
            nombre: nombre.to_owned(),
            geojson: r#"{"type":"MultiPolygon","coordinates":[[[[-66.95,10.45],[-66.85,10.45],[-66.85,10.55],[-66.95,10.55],[-66.95,10.45]]]]}"#.to_owned(),
        }
    }

    fn unique_temp_dir(label: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("system clock should be after epoch")
            .as_nanos();
        std::env::temp_dir().join(format!("bumpoelec-export-test-{label}-{nanos}"))
    }

    #[test]
    fn parses_defaults_and_custom_cli_flags() {
        let default_action = parse_args([
            "export_mobile_boundaries",
            "--output-dir",
            "mobile/assets/boundaries",
        ])
        .expect("default flags should parse");
        assert_eq!(
            default_action,
            CliAction::Run(CliConfig {
                output_dir: PathBuf::from("mobile/assets/boundaries"),
                max_total_bytes: DEFAULT_MAX_TOTAL_BYTES,
                tol_estado: DEFAULT_TOL_ESTADO,
                tol_municipio: DEFAULT_TOL_MUNICIPIO,
                tol_parroquia: DEFAULT_TOL_PARROQUIA,
            })
        );

        let custom_action = parse_args([
            "export_mobile_boundaries",
            "--output-dir=out/dir",
            "--max-total-bytes",
            "102400",
            "--tol-estado=0.01",
            "--tol-municipio",
            "0.004",
            "--tol-parroquia=0.0005",
        ])
        .expect("custom flags should parse");
        assert_eq!(
            custom_action,
            CliAction::Run(CliConfig {
                output_dir: PathBuf::from("out/dir"),
                max_total_bytes: 102_400,
                tol_estado: 0.01,
                tol_municipio: 0.004,
                tol_parroquia: 0.0005,
            })
        );

        assert_eq!(
            parse_args(["export_mobile_boundaries", "-h"]).expect("-h should parse"),
            CliAction::Help
        );
        assert_eq!(
            parse_args(["export_mobile_boundaries", "--help"]).expect("--help should parse"),
            CliAction::Help
        );
    }

    #[test]
    fn rejects_invalid_or_missing_cli_arguments() {
        assert!(parse_args(["export_mobile_boundaries"]).is_err());
        assert!(parse_args(["export_mobile_boundaries", "--output-dir"]).is_err());
        assert!(parse_args(["export_mobile_boundaries", "--output-dir="]).is_err());
        assert!(parse_args([
            "export_mobile_boundaries",
            "--output-dir",
            "out",
            "--max-total-bytes",
            "0"
        ])
        .is_err());
        assert!(parse_args([
            "export_mobile_boundaries",
            "--output-dir",
            "out",
            "--max-total-bytes=abc"
        ])
        .is_err());
        assert!(parse_args([
            "export_mobile_boundaries",
            "--output-dir",
            "out",
            "--tol-estado",
            "-0.01"
        ])
        .is_err());
        assert!(parse_args([
            "export_mobile_boundaries",
            "--output-dir",
            "out",
            "--tol-municipio=NaN"
        ])
        .is_err());
        assert!(parse_args([
            "export_mobile_boundaries",
            "--output-dir",
            "out",
            "--tol-parroquia",
            "inf"
        ])
        .is_err());
        assert!(parse_args([
            "export_mobile_boundaries",
            "--output-dir",
            "out",
            "--unknown"
        ])
        .is_err());
    }

    #[test]
    fn builds_compact_feature_collection_with_pcode_and_nombre() {
        let rows = vec![sample_polygon_row("VE01", "Distrito Capital")];
        let fc = build_feature_collection(&rows).expect("valid row should build collection");

        assert_eq!(fc["type"], "FeatureCollection");
        let features = fc["features"].as_array().expect("features must be array");
        assert_eq!(features.len(), 1);
        assert_eq!(features[0]["type"], "Feature");
        assert_eq!(
            features[0]["properties"],
            json!({"pcode": "VE01", "nombre": "Distrito Capital"})
        );
        assert_eq!(features[0]["geometry"]["type"], "MultiPolygon");
    }

    #[test]
    fn rejects_invalid_rows_and_non_polygon_geometries() {
        let empty_pcode = BoundaryRow {
            pcode: " ".to_owned(),
            nombre: "Distrito Capital".to_owned(),
            geojson: sample_polygon_row("VE01", "Distrito Capital").geojson,
        };
        assert!(build_feature_collection(&[empty_pcode]).is_err());

        let point_geom = BoundaryRow {
            pcode: "VE01".to_owned(),
            nombre: "Distrito Capital".to_owned(),
            geojson: r#"{"type":"Point","coordinates":[-66.9,10.5]}"#.to_owned(),
        };
        assert!(build_feature_collection(&[point_geom]).is_err());

        let empty_coords = BoundaryRow {
            pcode: "VE01".to_owned(),
            nombre: "Distrito Capital".to_owned(),
            geojson: r#"{"type":"MultiPolygon","coordinates":[]}"#.to_owned(),
        };
        assert!(build_feature_collection(&[empty_coords]).is_err());

        let bad_json = BoundaryRow {
            pcode: "VE01".to_owned(),
            nombre: "Distrito Capital".to_owned(),
            geojson: "{not-json".to_owned(),
        };
        assert!(build_feature_collection(&[bad_json]).is_err());
    }

    #[test]
    fn gzip_roundtrip_is_deterministic_and_preserves_geojson() {
        let rows = vec![
            sample_polygon_row("VE01", "Distrito Capital"),
            sample_polygon_row("VE15", "Miranda"),
        ];
        let gz_first = encode_level_gzip(&rows).expect("first gzip should succeed");
        let gz_second = encode_level_gzip(&rows).expect("second gzip should succeed");
        assert_eq!(gz_first, gz_second);

        let mut decoder = GzDecoder::new(gz_first.as_slice());
        let mut decoded = String::new();
        decoder
            .read_to_string(&mut decoded)
            .expect("gzip roundtrip should decode cleanly");

        let parsed: Value =
            serde_json::from_str(&decoded).expect("decoded payload should be valid JSON");
        assert_eq!(parsed["type"], "FeatureCollection");
        assert_eq!(
            parsed["features"].as_array().expect("features array").len(),
            2
        );
        assert_eq!(parsed["features"][0]["properties"]["pcode"], "VE01");
        assert_eq!(parsed["features"][1]["properties"]["nombre"], "Miranda");
    }

    #[test]
    fn rejects_bundle_over_budget_without_writing_files() {
        let bundle = ExportBundle {
            estados: vec![1; 10],
            municipios: vec![2; 15],
            parroquias: vec![3; 20],
        };

        assert_eq!(
            validate_total_budget(&bundle, 45).expect("exact budget should pass"),
            45
        );

        let dir = unique_temp_dir("over-budget");
        let err = write_bundle_if_within_budget(&dir, &bundle, 44)
            .expect_err("bundle over budget must fail");
        assert!(err.to_string().contains("45 bytes > max 44 bytes"));
        assert!(!dir.exists());
    }

    #[test]
    fn writes_all_three_gzip_files_when_within_budget() {
        let dir = unique_temp_dir("within-budget");
        let bundle = ExportBundle {
            estados: encode_level_gzip(&[sample_polygon_row("VE01", "Distrito Capital")])
                .expect("estados gzip"),
            municipios: encode_level_gzip(&[sample_polygon_row("VE0101", "Libertador")])
                .expect("municipios gzip"),
            parroquias: encode_level_gzip(&[sample_polygon_row("VE010110", "El Recreo")])
                .expect("parroquias gzip"),
        };

        let written = write_bundle_if_within_budget(&dir, &bundle, DEFAULT_MAX_TOTAL_BYTES)
            .expect("write within budget should succeed");
        assert_eq!(
            written,
            bundle.estados.len() + bundle.municipios.len() + bundle.parroquias.len()
        );
        assert_eq!(
            std::fs::read(dir.join("estados.geojson.gz")).expect("read estados"),
            bundle.estados
        );
        assert_eq!(
            std::fs::read(dir.join("municipios.geojson.gz")).expect("read municipios"),
            bundle.municipios
        );
        assert_eq!(
            std::fs::read(dir.join("parroquias.geojson.gz")).expect("read parroquias"),
            bundle.parroquias
        );

        let _ = std::fs::remove_dir_all(&dir);
    }
}
