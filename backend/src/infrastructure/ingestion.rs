//! Pipeline de ingesta territorial idempotente de Venezuela (RF-02).
//!
//! Importa desde archivos GeoJSON normalizados:
//! 1. `estados.geojson` (HDX/OCHA)
//! 2. `municipios.geojson` (HDX/OCHA)
//! 3. `parroquias.geojson` (HDX/OCHA)
//! 4. `sectores_osm.geojson` (OpenStreetMap `suburb`/`neighbourhood`/`quarter`)
//! 5. `infraestructura_electrica.geojson` (OpenInfraMap `substation`/`line`)
//!
//! Sanea geometrías topológicamente inválidas mediante PostGIS (`ST_MakeValid`),
//! registra reparaciones y descartes en `ingesta_auditoria`, calcula `punto_referencia`
//! (`ST_PointOnSurface`) y `h3_res8_ref` (`h3o` Res 8) y ejecuta `UPSERT` idempotente.

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use sqlx::PgPool;
use thiserror::Error;
use uuid::Uuid;

use crate::domain::types::{GeoPoint, H3IndexRes8};

const FILE_ESTADOS: &str = "estados.geojson";
const FILE_MUNICIPIOS: &str = "municipios.geojson";
const FILE_PARROQUIAS: &str = "parroquias.geojson";
const FILE_SECTORES_OSM: &str = "sectores_osm.geojson";
const FILE_INFRAESTRUCTURA: &str = "infraestructura_electrica.geojson";

/// Resumen estructurado de una ejecución del pipeline de ingesta territorial.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct IngestionReport {
    /// Identificador único de esta ejecución en `ingesta_auditoria`.
    pub ejecucion_id: Uuid,
    /// Cantidad de estados importados/actualizados.
    pub estados: usize,
    /// Cantidad de municipios importados/actualizados.
    pub municipios: usize,
    /// Cantidad de parroquias importadas/actualizadas (incluye geometrías reparadas).
    pub parroquias: usize,
    /// Cantidad de sectores OSM importados/actualizados.
    pub sectores_osm: usize,
    /// Cantidad de elementos de infraestructura eléctrica importados/actualizados.
    pub infraestructura_electrica: usize,
    /// Cantidad de geometrías reparadas con `ST_MakeValid` y registradas en auditoría.
    pub reparadas: usize,
    /// Cantidad de registros descartados por geometría irrecuperable.
    pub descartadas_geometria: usize,
    /// Cantidad de entidades OSM descartadas por carecer de nombre válido.
    pub descartadas_sin_nombre: usize,
    /// Cantidad de entidades OSM descartadas por ubicarse fuera del territorio venezolano.
    pub descartadas_fuera_pais: usize,
}

/// Errores del pipeline de ingesta territorial.
#[derive(Debug, Error)]
pub enum IngestionError {
    /// Parámetro de entrada inválido (por ejemplo, tolerancia costera negativa o no finita).
    #[error("invalid ingestion parameter: {reason}")]
    InvalidParameter {
        /// Descripción del motivo de invalidez.
        reason: String,
    },

    /// Error leyendo un archivo GeoJSON desde disco.
    #[error("failed to read GeoJSON file {path}: {source}")]
    Io {
        /// Ruta del archivo.
        path: PathBuf,
        /// Error de E/S subyacente.
        #[source]
        source: std::io::Error,
    },

    /// Error parseando el contenido JSON de un archivo GeoJSON.
    #[error("failed to parse GeoJSON file {path}: {source}")]
    JsonParse {
        /// Ruta del archivo.
        path: PathBuf,
        /// Error de `serde_json`.
        #[source]
        source: serde_json::Error,
    },

    /// El documento no es un `FeatureCollection` válido o le faltan propiedades requeridas.
    #[error("invalid GeoJSON structure in {path}: {reason}")]
    InvalidGeoJson {
        /// Ruta del archivo.
        path: PathBuf,
        /// Detalle del fallo estructural.
        reason: String,
    },

    /// Referencia jerárquica padre inexistente (estado o municipio).
    #[error("missing parent reference '{parent_pcode}' for {fuente} '{clave_origen}'")]
    MissingParentReference {
        /// Nombre de la fuente.
        fuente: &'static str,
        /// Clave del registro hijo.
        clave_origen: String,
        /// Clave del registro padre faltante.
        parent_pcode: String,
    },

    /// Error al calcular el índice Uber H3 de resolución 8.
    #[error("failed to compute H3 Res 8 reference for '{clave_origen}': {reason}")]
    InvalidH3Reference {
        /// Clave del registro afectado.
        clave_origen: String,
        /// Motivo del error.
        reason: String,
    },

    /// Error de base de datos PostgreSQL/PostGIS.
    #[error("database error during {context}: {source}")]
    Database {
        /// Operación en curso.
        context: String,
        /// Error subyacente de `SQLx`.
        #[source]
        source: sqlx::Error,
    },
}

#[derive(Debug, Clone, Copy)]
enum AuditSource {
    HdxEstados,
    HdxMunicipios,
    HdxParroquias,
    OsmSectores,
    OpenInfraMap,
}

impl AuditSource {
    const fn as_str(self) -> &'static str {
        match self {
            Self::HdxEstados => "hdx_estados",
            Self::HdxMunicipios => "hdx_municipios",
            Self::HdxParroquias => "hdx_parroquias",
            Self::OsmSectores => "osm_sectores",
            Self::OpenInfraMap => "openinframap",
        }
    }
}

#[derive(Debug, Clone, Copy)]
enum AuditAction {
    Reparada,
    DescartadaGeometria,
    DescartadaSinNombre,
    DescartadaFueraPais,
}

impl AuditAction {
    const fn as_str(self) -> &'static str {
        match self {
            Self::Reparada => "reparada",
            Self::DescartadaGeometria => "descartada_geometria",
            Self::DescartadaSinNombre => "descartada_sin_nombre",
            Self::DescartadaFueraPais => "descartada_fuera_pais",
        }
    }
}

#[derive(Debug, Deserialize)]
struct GeoJsonFeatureCollection {
    #[serde(rename = "type")]
    kind: String,
    features: Vec<GeoJsonFeature>,
}

#[derive(Debug, Deserialize)]
struct GeoJsonFeature {
    geometry: Option<serde_json::Value>,
    #[serde(default)]
    properties: serde_json::Map<String, serde_json::Value>,
}

struct SanitizedPolygonal {
    ewkb: Vec<u8>,
    ref_lng: f64,
    ref_lat: f64,
}

struct SanitizedPointOrPolygon {
    ewkb: Vec<u8>,
    is_polygon: bool,
    ref_lng: f64,
    ref_lat: f64,
}

struct SanitizedLine {
    ewkb: Vec<u8>,
}

#[derive(sqlx::FromRow)]
struct MultipolygonSanitizeRow {
    was_valid: bool,
    invalid_reason: Option<String>,
    usable: bool,
    ewkb: Option<Vec<u8>>,
    ref_lng: Option<f64>,
    ref_lat: Option<f64>,
}

#[derive(sqlx::FromRow)]
struct PointOrPolygonSanitizeRow {
    was_valid: bool,
    invalid_reason: Option<String>,
    is_polygon: bool,
    usable: bool,
    ewkb: Option<Vec<u8>>,
    ref_lng: Option<f64>,
    ref_lat: Option<f64>,
}

#[derive(sqlx::FromRow)]
struct LineSanitizeRow {
    was_valid: bool,
    invalid_reason: Option<String>,
    usable: bool,
    ewkb: Option<Vec<u8>>,
}

enum SanitizeOutcome<T> {
    Valid(T),
    Repaired { data: T, reason: String },
    Unrecoverable { reason: String },
}

struct IngestionContext<'a> {
    pool: &'a PgPool,
    ejecucion_id: Uuid,
    coastal_tolerance_meters: f64,
}

/// Ejecuta la ingesta idempotente de los 5 archivos GeoJSON de Venezuela desde `input_dir`.
pub async fn ingest_from_directory(
    pool: &PgPool,
    input_dir: &Path,
    coastal_tolerance_meters: f64,
) -> Result<IngestionReport, IngestionError> {
    if !coastal_tolerance_meters.is_finite() || coastal_tolerance_meters < 0.0 {
        return Err(IngestionError::InvalidParameter {
            reason: "coastal_tolerance_meters must be finite and >= 0".to_owned(),
        });
    }

    let ctx = IngestionContext {
        pool,
        ejecucion_id: Uuid::new_v4(),
        coastal_tolerance_meters,
    };

    let mut report = IngestionReport {
        ejecucion_id: ctx.ejecucion_id,
        ..IngestionReport::default()
    };

    let estados_map = ingest_estados(&ctx, &input_dir.join(FILE_ESTADOS), &mut report).await?;
    let municipios_map = ingest_municipios(
        &ctx,
        &input_dir.join(FILE_MUNICIPIOS),
        &estados_map,
        &mut report,
    )
    .await?;
    ingest_parroquias(
        &ctx,
        &input_dir.join(FILE_PARROQUIAS),
        &municipios_map,
        &estados_map,
        &mut report,
    )
    .await?;
    ingest_sectores_osm(&ctx, &input_dir.join(FILE_SECTORES_OSM), &mut report).await?;
    ingest_infraestructura(&ctx, &input_dir.join(FILE_INFRAESTRUCTURA), &mut report).await?;

    Ok(report)
}

async fn read_feature_collection(path: &Path) -> Result<GeoJsonFeatureCollection, IngestionError> {
    let raw = tokio::fs::read_to_string(path)
        .await
        .map_err(|source| IngestionError::Io {
            path: path.to_path_buf(),
            source,
        })?;

    let collection: GeoJsonFeatureCollection =
        serde_json::from_str(&raw).map_err(|source| IngestionError::JsonParse {
            path: path.to_path_buf(),
            source,
        })?;

    if collection.kind != "FeatureCollection" {
        return Err(IngestionError::InvalidGeoJson {
            path: path.to_path_buf(),
            reason: format!(
                "expected GeoJSON type 'FeatureCollection', got '{}'",
                collection.kind
            ),
        });
    }

    Ok(collection)
}

async fn ingest_estados(
    ctx: &IngestionContext<'_>,
    path: &Path,
    report: &mut IngestionReport,
) -> Result<HashMap<String, i64>, IngestionError> {
    let collection = read_feature_collection(path).await?;
    let mut estado_ids = HashMap::with_capacity(collection.features.len());

    for (idx, feature) in collection.features.iter().enumerate() {
        let pcode = require_property(path, idx, &feature.properties, &["pcode", "ADM1_PCODE"])?;
        let nombre = require_property(
            path,
            idx,
            &feature.properties,
            &["nombre", "ADM1_ES", "ADM1_EN", "name"],
        )?;

        let Some(sanitized) = sanitize_and_audit_multipolygon(
            ctx,
            AuditSource::HdxEstados,
            &pcode,
            feature.geometry.as_ref(),
            report,
        )
        .await?
        else {
            continue;
        };

        let h3_res8_ref = compute_h3_res8_i64(&pcode, sanitized.ref_lat, sanitized.ref_lng)?;

        let estado_id: i64 = sqlx::query_scalar(
            "INSERT INTO estados (pcode, nombre, nombre_normalizado, geom, punto_referencia, h3_res8_ref) \
             VALUES ( \
                 $1, \
                 $2, \
                 lower(unaccent($2)), \
                 ST_SetSRID(ST_GeomFromEWKB($3), 4326), \
                 ST_PointOnSurface(ST_SetSRID(ST_GeomFromEWKB($3), 4326)), \
                 $4 \
             ) \
             ON CONFLICT (pcode) DO UPDATE SET \
                 nombre = EXCLUDED.nombre, \
                 nombre_normalizado = EXCLUDED.nombre_normalizado, \
                 geom = EXCLUDED.geom, \
                 punto_referencia = EXCLUDED.punto_referencia, \
                 h3_res8_ref = EXCLUDED.h3_res8_ref \
             RETURNING id",
        )
        .bind(&pcode)
        .bind(&nombre)
        .bind(&sanitized.ewkb)
        .bind(h3_res8_ref)
        .fetch_one(ctx.pool)
        .await
        .map_err(|source| IngestionError::Database {
            context: format!("upserting estado '{pcode}'"),
            source,
        })?;

        estado_ids.insert(pcode, estado_id);
        report.estados += 1;
    }

    Ok(estado_ids)
}

async fn ingest_municipios(
    ctx: &IngestionContext<'_>,
    path: &Path,
    estado_ids: &HashMap<String, i64>,
    report: &mut IngestionReport,
) -> Result<HashMap<String, (i64, i64)>, IngestionError> {
    let collection = read_feature_collection(path).await?;
    let mut municipio_ids = HashMap::with_capacity(collection.features.len());

    for (idx, feature) in collection.features.iter().enumerate() {
        let pcode = require_property(path, idx, &feature.properties, &["pcode", "ADM2_PCODE"])?;
        let estado_pcode = require_property(
            path,
            idx,
            &feature.properties,
            &["estado_pcode", "ADM1_PCODE"],
        )?;
        let nombre = require_property(
            path,
            idx,
            &feature.properties,
            &["nombre", "ADM2_ES", "ADM2_EN", "name"],
        )?;

        let estado_id = resolve_estado_id(
            ctx.pool,
            estado_ids,
            &estado_pcode,
            &pcode,
            AuditSource::HdxMunicipios,
        )
        .await?;

        let Some(sanitized) = sanitize_and_audit_multipolygon(
            ctx,
            AuditSource::HdxMunicipios,
            &pcode,
            feature.geometry.as_ref(),
            report,
        )
        .await?
        else {
            continue;
        };

        let h3_res8_ref = compute_h3_res8_i64(&pcode, sanitized.ref_lat, sanitized.ref_lng)?;

        let municipio_id: i64 = sqlx::query_scalar(
            "INSERT INTO municipios (pcode, estado_id, nombre, nombre_normalizado, geom, punto_referencia, h3_res8_ref) \
             VALUES ( \
                 $1, \
                 $2, \
                 $3, \
                 lower(unaccent($3)), \
                 ST_SetSRID(ST_GeomFromEWKB($4), 4326), \
                 ST_PointOnSurface(ST_SetSRID(ST_GeomFromEWKB($4), 4326)), \
                 $5 \
             ) \
             ON CONFLICT (pcode) DO UPDATE SET \
                 estado_id = EXCLUDED.estado_id, \
                 nombre = EXCLUDED.nombre, \
                 nombre_normalizado = EXCLUDED.nombre_normalizado, \
                 geom = EXCLUDED.geom, \
                 punto_referencia = EXCLUDED.punto_referencia, \
                 h3_res8_ref = EXCLUDED.h3_res8_ref \
             RETURNING id",
        )
        .bind(&pcode)
        .bind(estado_id)
        .bind(&nombre)
        .bind(&sanitized.ewkb)
        .bind(h3_res8_ref)
        .fetch_one(ctx.pool)
        .await
        .map_err(|source| IngestionError::Database {
            context: format!("upserting municipio '{pcode}'"),
            source,
        })?;

        municipio_ids.insert(pcode, (municipio_id, estado_id));
        report.municipios += 1;
    }

    Ok(municipio_ids)
}

async fn ingest_parroquias(
    ctx: &IngestionContext<'_>,
    path: &Path,
    municipio_ids: &HashMap<String, (i64, i64)>,
    estado_ids: &HashMap<String, i64>,
    report: &mut IngestionReport,
) -> Result<(), IngestionError> {
    let collection = read_feature_collection(path).await?;

    for (idx, feature) in collection.features.iter().enumerate() {
        let pcode = require_property(path, idx, &feature.properties, &["pcode", "ADM3_PCODE"])?;
        let municipio_pcode = require_property(
            path,
            idx,
            &feature.properties,
            &["municipio_pcode", "ADM2_PCODE"],
        )?;
        let estado_pcode =
            extract_optional_property(&feature.properties, &["estado_pcode", "ADM1_PCODE"]);
        let nombre = require_property(
            path,
            idx,
            &feature.properties,
            &["nombre", "ADM3_ES", "ADM3_EN", "name"],
        )?;

        let (municipio_id, estado_id) =
            resolve_municipio_ids(ctx.pool, municipio_ids, &municipio_pcode, &pcode).await?;

        if let Some(ref declared_estado_pcode) = estado_pcode {
            let declared_estado_id = resolve_estado_id(
                ctx.pool,
                estado_ids,
                declared_estado_pcode,
                &pcode,
                AuditSource::HdxParroquias,
            )
            .await?;
            if declared_estado_id != estado_id {
                return Err(IngestionError::InvalidGeoJson {
                    path: path.to_path_buf(),
                    reason: format!(
                        "parroquia '{pcode}' declares estado_pcode '{declared_estado_pcode}' inconsistent with municipio '{municipio_pcode}'"
                    ),
                });
            }
        }

        let Some(sanitized) = sanitize_and_audit_multipolygon(
            ctx,
            AuditSource::HdxParroquias,
            &pcode,
            feature.geometry.as_ref(),
            report,
        )
        .await?
        else {
            continue;
        };

        let h3_res8_ref = compute_h3_res8_i64(&pcode, sanitized.ref_lat, sanitized.ref_lng)?;

        sqlx::query(
            "INSERT INTO parroquias (pcode, municipio_id, estado_id, nombre, nombre_normalizado, geom, punto_referencia, h3_res8_ref) \
             VALUES ( \
                 $1, \
                 $2, \
                 $3, \
                 $4, \
                 lower(unaccent($4)), \
                 ST_SetSRID(ST_GeomFromEWKB($5), 4326), \
                 ST_PointOnSurface(ST_SetSRID(ST_GeomFromEWKB($5), 4326)), \
                 $6 \
             ) \
             ON CONFLICT (pcode) DO UPDATE SET \
                 municipio_id = EXCLUDED.municipio_id, \
                 estado_id = EXCLUDED.estado_id, \
                 nombre = EXCLUDED.nombre, \
                 nombre_normalizado = EXCLUDED.nombre_normalizado, \
                 geom = EXCLUDED.geom, \
                 punto_referencia = EXCLUDED.punto_referencia, \
                 h3_res8_ref = EXCLUDED.h3_res8_ref",
        )
        .bind(&pcode)
        .bind(municipio_id)
        .bind(estado_id)
        .bind(&nombre)
        .bind(&sanitized.ewkb)
        .bind(h3_res8_ref)
        .execute(ctx.pool)
        .await
        .map_err(|source| IngestionError::Database {
            context: format!("upserting parroquia '{pcode}'"),
            source,
        })?;

        report.parroquias += 1;
    }

    Ok(())
}

async fn ingest_sectores_osm(
    ctx: &IngestionContext<'_>,
    path: &Path,
    report: &mut IngestionReport,
) -> Result<(), IngestionError> {
    let collection = read_feature_collection(path).await?;

    for (idx, feature) in collection.features.iter().enumerate() {
        let osm_key = require_property(path, idx, &feature.properties, &["osm_key"])?;
        let tipo_lugar_raw =
            require_property(path, idx, &feature.properties, &["tipo_lugar", "place"])?;
        let tipo_lugar = normalize_tipo_lugar(path, idx, &tipo_lugar_raw)?;

        // Descartar entidades OSM sin nombre válido con registro de auditoría.
        let Some(nombre) = extract_optional_property(&feature.properties, &["nombre", "name"])
        else {
            record_audit(
                ctx,
                AuditSource::OsmSectores,
                &osm_key,
                AuditAction::DescartadaSinNombre,
                Some("missing or blank OSM name"),
            )
            .await?;
            report.descartadas_sin_nombre += 1;
            continue;
        };

        let Some(sanitized) = sanitize_and_audit_point_or_polygon(
            ctx,
            AuditSource::OsmSectores,
            &osm_key,
            feature.geometry.as_ref(),
            report,
        )
        .await?
        else {
            continue;
        };

        let Some((parroquia_id, municipio_id, estado_id)) =
            resolve_sector_parroquia(ctx, sanitized.ref_lng, sanitized.ref_lat).await?
        else {
            record_audit(
                ctx,
                AuditSource::OsmSectores,
                &osm_key,
                AuditAction::DescartadaFueraPais,
                Some("reference point outside Venezuelan boundaries and coastal tolerance"),
            )
            .await?;
            report.descartadas_fuera_pais += 1;
            continue;
        };

        let h3_res8_ref = compute_h3_res8_i64(&osm_key, sanitized.ref_lat, sanitized.ref_lng)?;

        sqlx::query(
            "INSERT INTO sectores_osm ( \
                 osm_key, nombre, nombre_normalizado, tipo_lugar, \
                 parroquia_id, municipio_id, estado_id, es_poligono, \
                 geom, punto_referencia, h3_res8_ref \
             ) \
             VALUES ( \
                 $1, $2, lower(unaccent($2)), $3, \
                 $4, $5, $6, $7, \
                 ST_SetSRID(ST_GeomFromEWKB($8), 4326), \
                 ST_PointOnSurface(ST_SetSRID(ST_GeomFromEWKB($8), 4326)), \
                 $9 \
             ) \
             ON CONFLICT (osm_key) DO UPDATE SET \
                 nombre = EXCLUDED.nombre, \
                 nombre_normalizado = EXCLUDED.nombre_normalizado, \
                 tipo_lugar = EXCLUDED.tipo_lugar, \
                 parroquia_id = EXCLUDED.parroquia_id, \
                 municipio_id = EXCLUDED.municipio_id, \
                 estado_id = EXCLUDED.estado_id, \
                 es_poligono = EXCLUDED.es_poligono, \
                 geom = EXCLUDED.geom, \
                 punto_referencia = EXCLUDED.punto_referencia, \
                 h3_res8_ref = EXCLUDED.h3_res8_ref",
        )
        .bind(&osm_key)
        .bind(&nombre)
        .bind(tipo_lugar)
        .bind(parroquia_id)
        .bind(municipio_id)
        .bind(estado_id)
        .bind(sanitized.is_polygon)
        .bind(&sanitized.ewkb)
        .bind(h3_res8_ref)
        .execute(ctx.pool)
        .await
        .map_err(|source| IngestionError::Database {
            context: format!("upserting sector_osm '{osm_key}'"),
            source,
        })?;

        report.sectores_osm += 1;
    }

    Ok(())
}

async fn ingest_infraestructura(
    ctx: &IngestionContext<'_>,
    path: &Path,
    report: &mut IngestionReport,
) -> Result<(), IngestionError> {
    let collection = read_feature_collection(path).await?;

    for (idx, feature) in collection.features.iter().enumerate() {
        let osm_key = require_property(path, idx, &feature.properties, &["osm_key"])?;
        let tipo_raw = require_property(path, idx, &feature.properties, &["tipo", "power"])?;
        let tipo = normalize_infra_tipo(path, idx, &tipo_raw)?;

        let nombre = extract_optional_property(&feature.properties, &["nombre", "name"]);
        let voltaje = extract_optional_property(&feature.properties, &["voltaje", "voltage"]);
        let operador = extract_optional_property(&feature.properties, &["operador", "operator"]);

        let ewkb = match tipo {
            "substation" => {
                let Some(sanitized) = sanitize_and_audit_point_or_polygon(
                    ctx,
                    AuditSource::OpenInfraMap,
                    &osm_key,
                    feature.geometry.as_ref(),
                    report,
                )
                .await?
                else {
                    continue;
                };
                sanitized.ewkb
            }
            "line" => {
                let Some(sanitized) = sanitize_and_audit_line(
                    ctx,
                    AuditSource::OpenInfraMap,
                    &osm_key,
                    feature.geometry.as_ref(),
                    report,
                )
                .await?
                else {
                    continue;
                };
                sanitized.ewkb
            }
            _ => continue,
        };

        sqlx::query(
            "INSERT INTO infraestructura_electrica (osm_key, tipo, nombre, voltaje, operador, geom) \
             VALUES ($1, $2, $3, $4, $5, ST_SetSRID(ST_GeomFromEWKB($6), 4326)) \
             ON CONFLICT (osm_key) DO UPDATE SET \
                 tipo = EXCLUDED.tipo, \
                 nombre = EXCLUDED.nombre, \
                 voltaje = EXCLUDED.voltaje, \
                 operador = EXCLUDED.operador, \
                 geom = EXCLUDED.geom",
        )
        .bind(&osm_key)
        .bind(tipo)
        .bind(nombre.as_deref())
        .bind(voltaje.as_deref())
        .bind(operador.as_deref())
        .bind(&ewkb)
        .execute(ctx.pool)
        .await
        .map_err(|source| IngestionError::Database {
            context: format!("upserting infraestructura_electrica '{osm_key}'"),
            source,
        })?;

        report.infraestructura_electrica += 1;
    }

    Ok(())
}

async fn resolve_estado_id(
    pool: &PgPool,
    cache: &HashMap<String, i64>,
    estado_pcode: &str,
    clave_origen: &str,
    fuente: AuditSource,
) -> Result<i64, IngestionError> {
    if let Some(&id) = cache.get(estado_pcode) {
        return Ok(id);
    }

    let db_id: Option<i64> = sqlx::query_scalar("SELECT id FROM estados WHERE pcode = $1")
        .bind(estado_pcode)
        .fetch_optional(pool)
        .await
        .map_err(|source| IngestionError::Database {
            context: format!("resolving estado_pcode '{estado_pcode}'"),
            source,
        })?;

    db_id.ok_or_else(|| IngestionError::MissingParentReference {
        fuente: fuente.as_str(),
        clave_origen: clave_origen.to_owned(),
        parent_pcode: estado_pcode.to_owned(),
    })
}

async fn resolve_municipio_ids(
    pool: &PgPool,
    cache: &HashMap<String, (i64, i64)>,
    municipio_pcode: &str,
    clave_origen: &str,
) -> Result<(i64, i64), IngestionError> {
    if let Some(&pair) = cache.get(municipio_pcode) {
        return Ok(pair);
    }

    let db_pair: Option<(i64, i64)> =
        sqlx::query_as("SELECT id, estado_id FROM municipios WHERE pcode = $1")
            .bind(municipio_pcode)
            .fetch_optional(pool)
            .await
            .map_err(|source| IngestionError::Database {
                context: format!("resolving municipio_pcode '{municipio_pcode}'"),
                source,
            })?;

    db_pair.ok_or_else(|| IngestionError::MissingParentReference {
        fuente: AuditSource::HdxParroquias.as_str(),
        clave_origen: clave_origen.to_owned(),
        parent_pcode: municipio_pcode.to_owned(),
    })
}

async fn resolve_sector_parroquia(
    ctx: &IngestionContext<'_>,
    ref_lng: f64,
    ref_lat: f64,
) -> Result<Option<(i64, i64, i64)>, IngestionError> {
    // 1. Contención exacta mediante índice GIST sobre parroquias.geom.
    let exact: Option<(i64, i64, i64)> = sqlx::query_as(
        "SELECT id, municipio_id, estado_id \
         FROM parroquias \
         WHERE ST_Covers(geom, ST_SetSRID(ST_MakePoint($1, $2), 4326)) \
         ORDER BY pcode ASC \
         LIMIT 1",
    )
    .bind(ref_lng)
    .bind(ref_lat)
    .fetch_optional(ctx.pool)
    .await
    .map_err(|source| IngestionError::Database {
        context: "resolving sector parroquia via ST_Covers".to_owned(),
        source,
    })?;

    if exact.is_some() {
        return Ok(exact);
    }

    // 2. Respaldo costero/insular determinista mediante índice GIST en geography.
    let coastal: Option<(i64, i64, i64)> = sqlx::query_as(
        "SELECT id, municipio_id, estado_id \
         FROM parroquias \
         WHERE ST_DWithin( \
             geom::geography, \
             ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography, \
             $3 \
         ) \
         ORDER BY \
             ST_Distance( \
                 geom::geography, \
                 ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography \
             ) ASC, \
             pcode ASC \
         LIMIT 1",
    )
    .bind(ref_lng)
    .bind(ref_lat)
    .bind(ctx.coastal_tolerance_meters)
    .fetch_optional(ctx.pool)
    .await
    .map_err(|source| IngestionError::Database {
        context: "resolving sector parroquia via coastal ST_DWithin".to_owned(),
        source,
    })?;

    Ok(coastal)
}

async fn sanitize_and_audit_multipolygon(
    ctx: &IngestionContext<'_>,
    source: AuditSource,
    clave_origen: &str,
    geometry: Option<&serde_json::Value>,
    report: &mut IngestionReport,
) -> Result<Option<SanitizedPolygonal>, IngestionError> {
    let outcome = sanitize_multipolygon(ctx.pool, geometry).await?;
    apply_sanitize_outcome(ctx, source, clave_origen, outcome, report).await
}

async fn sanitize_and_audit_point_or_polygon(
    ctx: &IngestionContext<'_>,
    source: AuditSource,
    clave_origen: &str,
    geometry: Option<&serde_json::Value>,
    report: &mut IngestionReport,
) -> Result<Option<SanitizedPointOrPolygon>, IngestionError> {
    let outcome = sanitize_point_or_polygon(ctx.pool, geometry).await?;
    apply_sanitize_outcome(ctx, source, clave_origen, outcome, report).await
}

async fn sanitize_and_audit_line(
    ctx: &IngestionContext<'_>,
    source: AuditSource,
    clave_origen: &str,
    geometry: Option<&serde_json::Value>,
    report: &mut IngestionReport,
) -> Result<Option<SanitizedLine>, IngestionError> {
    let outcome = sanitize_line(ctx.pool, geometry).await?;
    apply_sanitize_outcome(ctx, source, clave_origen, outcome, report).await
}

async fn apply_sanitize_outcome<T>(
    ctx: &IngestionContext<'_>,
    source: AuditSource,
    clave_origen: &str,
    outcome: SanitizeOutcome<T>,
    report: &mut IngestionReport,
) -> Result<Option<T>, IngestionError> {
    match outcome {
        SanitizeOutcome::Valid(data) => Ok(Some(data)),
        SanitizeOutcome::Repaired { data, reason } => {
            record_audit(
                ctx,
                source,
                clave_origen,
                AuditAction::Reparada,
                Some(&reason),
            )
            .await?;
            report.reparadas += 1;
            Ok(Some(data))
        }
        SanitizeOutcome::Unrecoverable { reason } => {
            record_audit(
                ctx,
                source,
                clave_origen,
                AuditAction::DescartadaGeometria,
                Some(&reason),
            )
            .await?;
            report.descartadas_geometria += 1;
            Ok(None)
        }
    }
}

fn serialize_geometry_value(geometry: Option<&serde_json::Value>) -> Result<String, String> {
    let Some(value) = geometry else {
        return Err("missing geometry object".to_owned());
    };
    if value.is_null() {
        return Err("null geometry object".to_owned());
    }
    serde_json::to_string(value).map_err(|err| format!("failed to serialize geometry JSON: {err}"))
}

async fn sanitize_multipolygon(
    pool: &PgPool,
    geometry: Option<&serde_json::Value>,
) -> Result<SanitizeOutcome<SanitizedPolygonal>, IngestionError> {
    let geom_json = match serialize_geometry_value(geometry) {
        Ok(json) => json,
        Err(reason) => return Ok(SanitizeOutcome::Unrecoverable { reason }),
    };

    let row_result = sqlx::query_as::<_, MultipolygonSanitizeRow>(
        "WITH raw_input AS MATERIALIZED ( \
             SELECT ST_SetSRID(ST_GeomFromGeoJSON($1), 4326) AS g \
         ), \
         checked AS MATERIALIZED ( \
             SELECT \
                 g, \
                 ST_IsValid(g) AS was_valid, \
                 ST_IsValidReason(g) AS valid_reason \
             FROM raw_input \
         ), \
         repaired AS MATERIALIZED ( \
             SELECT \
                 was_valid, \
                 CASE WHEN was_valid THEN NULL ELSE valid_reason END AS invalid_reason, \
                 ST_Multi( \
                     ST_CollectionExtract( \
                         CASE WHEN was_valid THEN g ELSE ST_MakeValid(g) END, \
                         3 \
                     ) \
                 ) AS clean_geom \
             FROM checked \
         ), \
         validated AS MATERIALIZED ( \
             SELECT \
                 was_valid, \
                 invalid_reason, \
                 clean_geom, \
                 ( \
                     clean_geom IS NOT NULL \
                     AND NOT ST_IsEmpty(clean_geom) \
                     AND ST_IsValid(clean_geom) \
                     AND ST_Area(clean_geom) > 0 \
                 ) AS usable \
             FROM repaired \
         ), \
         surfaced AS MATERIALIZED ( \
             SELECT \
                 was_valid, \
                 invalid_reason, \
                 usable, \
                 CASE WHEN usable THEN ST_AsEWKB(clean_geom) ELSE NULL END AS ewkb, \
                 CASE WHEN usable THEN ST_PointOnSurface(clean_geom) ELSE NULL END AS ref_pt \
             FROM validated \
         ) \
         SELECT \
             was_valid, \
             invalid_reason, \
             usable, \
             ewkb, \
             CASE WHEN ref_pt IS NOT NULL THEN ST_X(ref_pt) ELSE NULL END AS ref_lng, \
             CASE WHEN ref_pt IS NOT NULL THEN ST_Y(ref_pt) ELSE NULL END AS ref_lat \
         FROM surfaced",
    )
    .bind(&geom_json)
    .fetch_one(pool)
    .await;

    let row = match row_result {
        Ok(row) => row,
        Err(sqlx::Error::Database(db_err)) => {
            return Ok(SanitizeOutcome::Unrecoverable {
                reason: db_err.message().to_owned(),
            });
        }
        Err(source) => {
            return Err(IngestionError::Database {
                context: "sanitizing multipolygon geometry".to_owned(),
                source,
            });
        }
    };

    if !row.usable {
        let reason = row.invalid_reason.unwrap_or_else(|| {
            "geometry is empty, non-polygonal, or zero-area after repair".to_owned()
        });
        return Ok(SanitizeOutcome::Unrecoverable { reason });
    }

    let (Some(ewkb), Some(ref_lng), Some(ref_lat)) = (row.ewkb, row.ref_lng, row.ref_lat) else {
        return Ok(SanitizeOutcome::Unrecoverable {
            reason: "failed to compute point on surface for multipolygon".to_owned(),
        });
    };

    if GeoPoint::new(ref_lat, ref_lng).is_err() {
        return Ok(SanitizeOutcome::Unrecoverable {
            reason: format!("reference point ({ref_lat}, {ref_lng}) is outside valid WGS84 bounds"),
        });
    }

    let data = SanitizedPolygonal {
        ewkb,
        ref_lng,
        ref_lat,
    };

    if row.was_valid {
        Ok(SanitizeOutcome::Valid(data))
    } else {
        Ok(SanitizeOutcome::Repaired {
            data,
            reason: row
                .invalid_reason
                .unwrap_or_else(|| "repaired with ST_MakeValid".to_owned()),
        })
    }
}

async fn sanitize_point_or_polygon(
    pool: &PgPool,
    geometry: Option<&serde_json::Value>,
) -> Result<SanitizeOutcome<SanitizedPointOrPolygon>, IngestionError> {
    let geom_json = match serialize_geometry_value(geometry) {
        Ok(json) => json,
        Err(reason) => return Ok(SanitizeOutcome::Unrecoverable { reason }),
    };

    let row_result = sqlx::query_as::<_, PointOrPolygonSanitizeRow>(
        "WITH raw_input AS MATERIALIZED ( \
             SELECT ST_SetSRID(ST_GeomFromGeoJSON($1), 4326) AS g \
         ), \
         classified AS MATERIALIZED ( \
             SELECT \
                 g, \
                 GeometryType(g) AS geom_type, \
                 ST_IsValid(g) AS was_valid, \
                 ST_IsValidReason(g) AS valid_reason \
             FROM raw_input \
         ), \
         repaired AS MATERIALIZED ( \
             SELECT \
                 was_valid, \
                 CASE WHEN was_valid THEN NULL ELSE valid_reason END AS invalid_reason, \
                 (geom_type IN ('POLYGON', 'MULTIPOLYGON')) AS is_polygon, \
                 CASE \
                     WHEN geom_type IN ('POLYGON', 'MULTIPOLYGON') THEN \
                         ST_CollectionExtract( \
                             CASE WHEN was_valid THEN g ELSE ST_MakeValid(g) END, \
                             3 \
                         ) \
                     WHEN geom_type IN ('POINT', 'MULTIPOINT') THEN \
                         CASE WHEN was_valid THEN g ELSE ST_MakeValid(g) END \
                     ELSE NULL \
                 END AS clean_geom \
             FROM classified \
         ), \
         validated AS MATERIALIZED ( \
             SELECT \
                 was_valid, \
                 invalid_reason, \
                 is_polygon, \
                 clean_geom, \
                 ( \
                     clean_geom IS NOT NULL \
                     AND NOT ST_IsEmpty(clean_geom) \
                     AND ST_IsValid(clean_geom) \
                     AND (NOT is_polygon OR ST_Area(clean_geom) > 0) \
                 ) AS usable \
             FROM repaired \
         ), \
         surfaced AS MATERIALIZED ( \
             SELECT \
                 was_valid, \
                 invalid_reason, \
                 is_polygon, \
                 usable, \
                 CASE WHEN usable THEN ST_AsEWKB(clean_geom) ELSE NULL END AS ewkb, \
                 CASE WHEN usable THEN ST_PointOnSurface(clean_geom) ELSE NULL END AS ref_pt \
             FROM validated \
         ) \
         SELECT \
             was_valid, \
             invalid_reason, \
             is_polygon, \
             usable, \
             ewkb, \
             CASE WHEN ref_pt IS NOT NULL THEN ST_X(ref_pt) ELSE NULL END AS ref_lng, \
             CASE WHEN ref_pt IS NOT NULL THEN ST_Y(ref_pt) ELSE NULL END AS ref_lat \
         FROM surfaced",
    )
    .bind(&geom_json)
    .fetch_one(pool)
    .await;

    let row = match row_result {
        Ok(row) => row,
        Err(sqlx::Error::Database(db_err)) => {
            return Ok(SanitizeOutcome::Unrecoverable {
                reason: db_err.message().to_owned(),
            });
        }
        Err(source) => {
            return Err(IngestionError::Database {
                context: "sanitizing point/polygon geometry".to_owned(),
                source,
            });
        }
    };

    if !row.usable {
        let reason = row.invalid_reason.unwrap_or_else(|| {
            "geometry is empty, unsupported type, or invalid after repair".to_owned()
        });
        return Ok(SanitizeOutcome::Unrecoverable { reason });
    }

    let (Some(ewkb), Some(ref_lng), Some(ref_lat)) = (row.ewkb, row.ref_lng, row.ref_lat) else {
        return Ok(SanitizeOutcome::Unrecoverable {
            reason: "failed to compute point on surface for point/polygon geometry".to_owned(),
        });
    };

    if GeoPoint::new(ref_lat, ref_lng).is_err() {
        return Ok(SanitizeOutcome::Unrecoverable {
            reason: format!("reference point ({ref_lat}, {ref_lng}) is outside valid WGS84 bounds"),
        });
    }

    let data = SanitizedPointOrPolygon {
        ewkb,
        is_polygon: row.is_polygon,
        ref_lng,
        ref_lat,
    };

    if row.was_valid {
        Ok(SanitizeOutcome::Valid(data))
    } else {
        Ok(SanitizeOutcome::Repaired {
            data,
            reason: row
                .invalid_reason
                .unwrap_or_else(|| "repaired with ST_MakeValid".to_owned()),
        })
    }
}

async fn sanitize_line(
    pool: &PgPool,
    geometry: Option<&serde_json::Value>,
) -> Result<SanitizeOutcome<SanitizedLine>, IngestionError> {
    let geom_json = match serialize_geometry_value(geometry) {
        Ok(json) => json,
        Err(reason) => return Ok(SanitizeOutcome::Unrecoverable { reason }),
    };

    let row_result = sqlx::query_as::<_, LineSanitizeRow>(
        "WITH raw_input AS MATERIALIZED ( \
             SELECT ST_SetSRID(ST_GeomFromGeoJSON($1), 4326) AS g \
         ), \
         checked AS MATERIALIZED ( \
             SELECT \
                 g, \
                 ST_IsValid(g) AS was_valid, \
                 ST_IsValidReason(g) AS valid_reason \
             FROM raw_input \
         ), \
         repaired AS MATERIALIZED ( \
             SELECT \
                 was_valid, \
                 CASE WHEN was_valid THEN NULL ELSE valid_reason END AS invalid_reason, \
                 ST_CollectionExtract( \
                     CASE WHEN was_valid THEN g ELSE ST_MakeValid(g) END, \
                     2 \
                 ) AS clean_geom \
             FROM checked \
         ), \
         validated AS MATERIALIZED ( \
             SELECT \
                 was_valid, \
                 invalid_reason, \
                 clean_geom, \
                 ( \
                     clean_geom IS NOT NULL \
                     AND NOT ST_IsEmpty(clean_geom) \
                     AND ST_IsValid(clean_geom) \
                     AND ST_Length(clean_geom) > 0 \
                 ) AS usable \
             FROM repaired \
         ) \
         SELECT \
             was_valid, \
             invalid_reason, \
             usable, \
             CASE WHEN usable THEN ST_AsEWKB(clean_geom) ELSE NULL END AS ewkb \
         FROM validated",
    )
    .bind(&geom_json)
    .fetch_one(pool)
    .await;

    let row = match row_result {
        Ok(row) => row,
        Err(sqlx::Error::Database(db_err)) => {
            return Ok(SanitizeOutcome::Unrecoverable {
                reason: db_err.message().to_owned(),
            });
        }
        Err(source) => {
            return Err(IngestionError::Database {
                context: "sanitizing line geometry".to_owned(),
                source,
            });
        }
    };

    if !row.usable {
        let reason = row.invalid_reason.unwrap_or_else(|| {
            "line geometry is empty, non-linear, or zero-length after repair".to_owned()
        });
        return Ok(SanitizeOutcome::Unrecoverable { reason });
    }

    let Some(ewkb) = row.ewkb else {
        return Ok(SanitizeOutcome::Unrecoverable {
            reason: "failed to encode line geometry as EWKB".to_owned(),
        });
    };

    let data = SanitizedLine { ewkb };

    if row.was_valid {
        Ok(SanitizeOutcome::Valid(data))
    } else {
        Ok(SanitizeOutcome::Repaired {
            data,
            reason: row
                .invalid_reason
                .unwrap_or_else(|| "repaired with ST_MakeValid".to_owned()),
        })
    }
}

async fn record_audit(
    ctx: &IngestionContext<'_>,
    source: AuditSource,
    clave_origen: &str,
    action: AuditAction,
    detalle: Option<&str>,
) -> Result<(), IngestionError> {
    sqlx::query(
        "INSERT INTO ingesta_auditoria (ejecucion_id, fuente, clave_origen, accion, detalle) \
         VALUES ($1, $2, $3, $4, $5)",
    )
    .bind(ctx.ejecucion_id)
    .bind(source.as_str())
    .bind(clave_origen)
    .bind(action.as_str())
    .bind(detalle)
    .execute(ctx.pool)
    .await
    .map_err(|err| IngestionError::Database {
        context: format!(
            "recording audit entry ({}, {}, {})",
            source.as_str(),
            clave_origen,
            action.as_str()
        ),
        source: err,
    })?;

    Ok(())
}

fn compute_h3_res8_i64(clave_origen: &str, lat: f64, lng: f64) -> Result<i64, IngestionError> {
    let point = GeoPoint::new(lat, lng).map_err(|err| IngestionError::InvalidH3Reference {
        clave_origen: clave_origen.to_owned(),
        reason: err.to_string(),
    })?;
    let cell =
        H3IndexRes8::from_point(point).map_err(|err| IngestionError::InvalidH3Reference {
            clave_origen: clave_origen.to_owned(),
            reason: err.to_string(),
        })?;
    Ok(cell.as_i64())
}

fn extract_optional_property(
    properties: &serde_json::Map<String, serde_json::Value>,
    keys: &[&str],
) -> Option<String> {
    for key in keys {
        if let Some(value) = properties.get(*key) {
            if let Some(text) = value.as_str() {
                let trimmed = text.trim();
                if !trimmed.is_empty() {
                    return Some(trimmed.to_owned());
                }
            }
        }
    }
    None
}

fn require_property(
    path: &Path,
    feature_idx: usize,
    properties: &serde_json::Map<String, serde_json::Value>,
    keys: &[&str],
) -> Result<String, IngestionError> {
    extract_optional_property(properties, keys).ok_or_else(|| IngestionError::InvalidGeoJson {
        path: path.to_path_buf(),
        reason: format!(
            "feature #{feature_idx} is missing required non-empty property (accepted keys: {})",
            keys.join(", ")
        ),
    })
}

fn normalize_tipo_lugar(
    path: &Path,
    feature_idx: usize,
    raw: &str,
) -> Result<&'static str, IngestionError> {
    match raw.trim().to_ascii_lowercase().as_str() {
        "suburb" => Ok("suburb"),
        "neighbourhood" => Ok("neighbourhood"),
        "quarter" => Ok("quarter"),
        other => Err(IngestionError::InvalidGeoJson {
            path: path.to_path_buf(),
            reason: format!(
                "feature #{feature_idx} has unsupported tipo_lugar '{other}' (expected suburb|neighbourhood|quarter)"
            ),
        }),
    }
}

fn normalize_infra_tipo(
    path: &Path,
    feature_idx: usize,
    raw: &str,
) -> Result<&'static str, IngestionError> {
    match raw.trim().to_ascii_lowercase().as_str() {
        "substation" => Ok("substation"),
        "line" => Ok("line"),
        other => Err(IngestionError::InvalidGeoJson {
            path: path.to_path_buf(),
            reason: format!(
                "feature #{feature_idx} has unsupported infraestructura tipo '{other}' (expected substation|line)"
            ),
        }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn extract_optional_property_handles_aliases_and_blank_strings() {
        let mut props = serde_json::Map::new();
        props.insert("nombre".to_owned(), json!("   "));
        props.insert("name".to_owned(), json!(" Chacaíto "));

        assert_eq!(
            extract_optional_property(&props, &["nombre", "name"]).as_deref(),
            Some("Chacaíto")
        );

        let mut blank_only = serde_json::Map::new();
        blank_only.insert("nombre".to_owned(), json!("  \t "));
        blank_only.insert("name".to_owned(), json!(null));
        assert_eq!(
            extract_optional_property(&blank_only, &["nombre", "name"]),
            None
        );
    }

    #[test]
    fn normalize_catalog_tokens_validates_allowed_values() {
        let dummy_path = Path::new("fixture.geojson");
        assert_eq!(
            normalize_tipo_lugar(dummy_path, 0, " NeighBourHood ").expect("valid place"),
            "neighbourhood"
        );
        assert!(normalize_tipo_lugar(dummy_path, 0, "hamlet").is_err());

        assert_eq!(
            normalize_infra_tipo(dummy_path, 0, "SUBSTATION").expect("valid substation"),
            "substation"
        );
        assert_eq!(
            normalize_infra_tipo(dummy_path, 1, "line").expect("valid line"),
            "line"
        );
        assert!(normalize_infra_tipo(dummy_path, 2, "tower").is_err());
    }

    #[test]
    fn compute_h3_res8_i64_returns_valid_res8_cell_for_caracas() {
        let h3_i64 = compute_h3_res8_i64("node/10001", 10.496, -66.849).expect("valid H3");
        let parsed = H3IndexRes8::try_from_i64(h3_i64).expect("must roundtrip as H3 Res 8");
        assert_eq!(parsed.as_i64(), h3_i64);

        assert!(compute_h3_res8_i64("bad", 95.0, -66.8).is_err());
    }
}
