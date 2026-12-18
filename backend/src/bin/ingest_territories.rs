//! CLI de ingesta territorial idempotente de Venezuela (RF-02).
//!
//! Uso:
//! `cargo run --manifest-path backend/Cargo.toml --bin ingest_territories -- --input-dir data-pipeline/fixtures`

use std::path::PathBuf;

use anyhow::{bail, Context};
use bumpoelec_backend::config::AppConfig;
use bumpoelec_backend::infrastructure::db::{create_pool, run_migrations};
use bumpoelec_backend::infrastructure::ingestion::ingest_from_directory;
use bumpoelec_backend::init_tracing;

#[derive(Debug, PartialEq, Eq)]
enum CliAction {
    Run { input_dir: PathBuf },
    Help,
}

fn parse_args<I, S>(args: I) -> anyhow::Result<CliAction>
where
    I: IntoIterator<Item = S>,
    S: Into<String>,
{
    let mut iter = args.into_iter().map(Into::into);
    // Ignorar el nombre del ejecutable (argv[0]).
    let _program = iter.next();

    let mut input_dir: Option<PathBuf> = None;

    while let Some(arg) = iter.next() {
        match arg.as_str() {
            "-h" | "--help" => return Ok(CliAction::Help),
            "--input-dir" => {
                let Some(val) = iter.next() else {
                    bail!("missing path value after --input-dir");
                };
                if val.trim().is_empty() {
                    bail!("--input-dir value must not be empty");
                }
                input_dir = Some(PathBuf::from(val));
            }
            other => {
                if let Some(val) = other.strip_prefix("--input-dir=") {
                    if val.trim().is_empty() {
                        bail!("--input-dir value must not be empty");
                    }
                    input_dir = Some(PathBuf::from(val));
                } else {
                    bail!("unrecognized argument '{other}' (expected --input-dir <path>)");
                }
            }
        }
    }

    match input_dir {
        Some(dir) => Ok(CliAction::Run { input_dir: dir }),
        None => bail!("missing required argument: --input-dir <path>"),
    }
}

fn usage_text() -> &'static str {
    "Usage: ingest_territories --input-dir <path>\n\
     \n\
     Options:\n\
       --input-dir <path>   Directory containing estados.geojson, municipios.geojson,\n\
                            parroquias.geojson, sectores_osm.geojson and\n\
                            infraestructura_electrica.geojson\n\
       -h, --help           Show this help message"
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let _ = dotenvy::dotenv();
    init_tracing();

    let input_dir = match parse_args(std::env::args())? {
        CliAction::Help => {
            tracing::info!("{}", usage_text());
            return Ok(());
        }
        CliAction::Run { input_dir } => input_dir,
    };

    let config = AppConfig::from_env()
        .context("failed to load backend configuration (see infra/.env.example)")?;

    tracing::info!(
        input_dir = %input_dir.display(),
        coastal_tolerance_meters = config.coastal_tolerance_meters,
        "starting idempotent territorial ingestion"
    );

    let pool = create_pool(&config)
        .await
        .context("failed to establish PostgreSQL/PostGIS connection pool")?;

    run_migrations(&pool)
        .await
        .context("failed to run SQLx database migrations")?;

    let report = ingest_from_directory(&pool, &input_dir, config.coastal_tolerance_meters)
        .await
        .with_context(|| {
            format!(
                "territorial ingestion failed for directory '{}'",
                input_dir.display()
            )
        })?;

    tracing::info!(
        ejecucion_id = %report.ejecucion_id,
        estados = report.estados,
        municipios = report.municipios,
        parroquias = report.parroquias,
        sectores_osm = report.sectores_osm,
        infraestructura_electrica = report.infraestructura_electrica,
        reparadas = report.reparadas,
        descartadas_geometria = report.descartadas_geometria,
        descartadas_sin_nombre = report.descartadas_sin_nombre,
        descartadas_fuera_pais = report.descartadas_fuera_pais,
        "territorial ingestion completed"
    );

    pool.close().await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_space_and_equals_input_dir_forms() {
        let space = parse_args([
            "ingest_territories",
            "--input-dir",
            "data-pipeline/fixtures",
        ])
        .expect("space form should parse");
        assert_eq!(
            space,
            CliAction::Run {
                input_dir: PathBuf::from("data-pipeline/fixtures")
            }
        );

        let equals = parse_args(["ingest_territories", "--input-dir=data-pipeline/raw"])
            .expect("equals form should parse");
        assert_eq!(
            equals,
            CliAction::Run {
                input_dir: PathBuf::from("data-pipeline/raw")
            }
        );

        let help = parse_args(["ingest_territories", "--help"]).expect("help should parse");
        assert_eq!(help, CliAction::Help);
    }

    #[test]
    fn rejects_missing_or_unknown_arguments() {
        assert!(parse_args(["ingest_territories"]).is_err());
        assert!(parse_args(["ingest_territories", "--input-dir"]).is_err());
        assert!(parse_args(["ingest_territories", "--input-dir="]).is_err());
        assert!(parse_args(["ingest_territories", "--unknown", "foo"]).is_err());
    }
}
