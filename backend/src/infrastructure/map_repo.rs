//! Repositorio PostgreSQL/PostGIS para consultas agregadas del estado del mapa (RF-09, RF-13).
//!
//! Todas las consultas agregadas aplican consistencia inmediata de TTL on-read (`expiracion_ttl_at <= $now`)
//! para que cualquier celda vencida se contabilice al instante como `con_luz` aunque el worker Tokio
//! todavía no haya ejecutado su barrido periódico.

use std::str::FromStr;

use chrono::{DateTime, Utc};
use rust_decimal::prelude::ToPrimitive;
use rust_decimal::Decimal;
use sqlx::PgPool;

use crate::application::ports::{
    AdminLevel, AggregatedH3Res7Row, AggregatedTerritoryRow, ApplicationError, BoxFuture,
    MapQueryRepository, StoredH3CellRow,
};
use crate::domain::ttl::CellStateRecord;
use crate::domain::types::{
    BoundingBox, CellStatus, EpisodeMetrics, FranjaHabitual, H3IndexRes7, H3IndexRes8,
    ResolutionOrigin,
};

#[derive(sqlx::FromRow)]
struct RawH3Res8Row {
    h3_res8: i64,
    h3_res7: i64,
    parroquia_id: i64,
    municipio_id: i64,
    estado_id: i64,
    estado: String,
    origen_resolucion: Option<String>,
    episodio_id: i64,
    ultimo_corte_declarado_at: Option<DateTime<Utc>>,
    ultimo_corte_recibido_at: Option<DateTime<Utc>>,
    expiracion_ttl_at: Option<DateTime<Utc>>,
    ultimo_restablecimiento_at: Option<DateTime<Utc>>,
    ultima_actualizacion_at: DateTime<Utc>,
    reportes_episodio_count: i32,
    franja_predominante: Option<String>,
    tiempo_estimado_mediana: Option<Decimal>,
    tiempo_estimado_muestras: i32,
}

#[derive(sqlx::FromRow)]
struct RawH3Res7AggRow {
    h3_res7: i64,
    sin_luz_confirmado: i64,
    sin_luz_probable: i64,
    con_luz: i64,
    ultima_actualizacion_at: Option<DateTime<Utc>>,
    earliest_next_ttl: Option<DateTime<Utc>>,
}

#[derive(sqlx::FromRow)]
struct RawAdminAggRow {
    id: i64,
    pcode: String,
    nombre: String,
    sin_luz_confirmado: i64,
    sin_luz_probable: i64,
    con_luz: i64,
    ultima_actualizacion_at: Option<DateTime<Utc>>,
    earliest_next_ttl: Option<DateTime<Utc>>,
}

/// Adaptador PostgreSQL/PostGIS del puerto [`MapQueryRepository`].
#[derive(Debug, Clone)]
pub struct PgMapQueryRepository {
    pool: PgPool,
}

impl PgMapQueryRepository {
    /// Crea un nuevo repositorio de consultas de mapa respaldado por `pool`.
    pub fn new(pool: PgPool) -> Self {
        Self { pool }
    }

    async fn fetch_h3_res8_impl(
        &self,
        bbox: BoundingBox,
    ) -> Result<Vec<StoredH3CellRow>, ApplicationError> {
        let rows: Vec<RawH3Res8Row> = sqlx::query_as(
            "SELECT \
                 h3_res8, \
                 h3_res7, \
                 parroquia_id, \
                 municipio_id, \
                 estado_id, \
                 estado, \
                 origen_resolucion, \
                 episodio_id, \
                 ultimo_corte_declarado_at, \
                 ultimo_corte_recibido_at, \
                 expiracion_ttl_at, \
                 ultimo_restablecimiento_at, \
                 ultima_actualizacion_at, \
                 reportes_episodio_count, \
                 franja_predominante, \
                 tiempo_estimado_mediana, \
                 tiempo_estimado_muestras \
             FROM celdas_h3_estado \
             WHERE ST_Intersects(centroide, ST_MakeEnvelope($1, $2, $3, $4, 4326)) \
             ORDER BY h3_res8 ASC",
        )
        .bind(bbox.min_lng)
        .bind(bbox.min_lat)
        .bind(bbox.max_lng)
        .bind(bbox.max_lat)
        .fetch_all(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "querying h3_res8 cells in bbox",
            source,
        })?;

        rows.into_iter().map(decode_h3_res8_row).collect()
    }

    async fn fetch_h3_res7_impl(
        &self,
        bbox: BoundingBox,
        now: DateTime<Utc>,
    ) -> Result<Vec<AggregatedH3Res7Row>, ApplicationError> {
        let rows: Vec<RawH3Res7AggRow> = sqlx::query_as(
            "SELECT \
                 h3_res7, \
                 COUNT(*) FILTER ( \
                     WHERE estado = 'sin_luz_confirmado' \
                       AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $5) \
                 ) AS sin_luz_confirmado, \
                 COUNT(*) FILTER ( \
                     WHERE estado = 'sin_luz_probable' \
                       AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $5) \
                 ) AS sin_luz_probable, \
                 COUNT(*) FILTER ( \
                     WHERE estado = 'con_luz' \
                        OR ( \
                            estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                            AND expiracion_ttl_at <= $5 \
                        ) \
                 ) AS con_luz, \
                 MAX( \
                     CASE \
                         WHEN estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                              AND expiracion_ttl_at <= $5 \
                         THEN GREATEST(expiracion_ttl_at, ultima_actualizacion_at) \
                         ELSE ultima_actualizacion_at \
                     END \
                 ) AS ultima_actualizacion_at, \
                 MIN(expiracion_ttl_at) FILTER ( \
                     WHERE estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                       AND expiracion_ttl_at > $5 \
                 ) AS earliest_next_ttl \
             FROM celdas_h3_estado \
             WHERE ST_Intersects(centroide, ST_MakeEnvelope($1, $2, $3, $4, 4326)) \
             GROUP BY h3_res7 \
             ORDER BY h3_res7 ASC",
        )
        .bind(bbox.min_lng)
        .bind(bbox.min_lat)
        .bind(bbox.max_lng)
        .bind(bbox.max_lat)
        .bind(now)
        .fetch_all(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "querying h3_res7 aggregation in bbox",
            source,
        })?;

        rows.into_iter().map(decode_h3_res7_row).collect()
    }

    async fn fetch_admin_impl(
        &self,
        level: AdminLevel,
        bbox: Option<BoundingBox>,
        now: DateTime<Utc>,
    ) -> Result<Vec<AggregatedTerritoryRow>, ApplicationError> {
        let sql = admin_aggregation_sql(level, bbox.is_some());
        let rows: Vec<RawAdminAggRow> = match bbox {
            Some(b) => sqlx::query_as(sql)
                .bind(now)
                .bind(b.min_lng)
                .bind(b.min_lat)
                .bind(b.max_lng)
                .bind(b.max_lat)
                .fetch_all(&self.pool)
                .await
                .map_err(|source| ApplicationError::Storage {
                    context: "querying administrative territory map state with bbox",
                    source,
                })?,
            None => sqlx::query_as(sql)
                .bind(now)
                .fetch_all(&self.pool)
                .await
                .map_err(|source| ApplicationError::Storage {
                    context: "querying full-country administrative territory map state",
                    source,
                })?,
        };

        rows.into_iter().map(decode_admin_row).collect()
    }
}

impl MapQueryRepository for PgMapQueryRepository {
    fn fetch_h3_res8_in_bbox(
        &self,
        bbox: BoundingBox,
    ) -> BoxFuture<'_, Result<Vec<StoredH3CellRow>, ApplicationError>> {
        Box::pin(self.fetch_h3_res8_impl(bbox))
    }

    fn fetch_h3_res7_in_bbox(
        &self,
        bbox: BoundingBox,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<Vec<AggregatedH3Res7Row>, ApplicationError>> {
        Box::pin(self.fetch_h3_res7_impl(bbox, now))
    }

    fn fetch_admin_territories(
        &self,
        level: AdminLevel,
        bbox: Option<BoundingBox>,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<Vec<AggregatedTerritoryRow>, ApplicationError>> {
        Box::pin(self.fetch_admin_impl(level, bbox, now))
    }
}

// Consultas estáticas por nivel administrativo para evitar interpolación dinámica de identificadores SQL.
fn admin_aggregation_sql(level: AdminLevel, with_bbox: bool) -> &'static str {
    match (level, with_bbox) {
        (AdminLevel::Estado, false) => {
            "SELECT \
                 t.id, \
                 t.pcode, \
                 t.nombre, \
                 COALESCE(agg.sin_luz_confirmado, 0) AS sin_luz_confirmado, \
                 COALESCE(agg.sin_luz_probable, 0) AS sin_luz_probable, \
                 COALESCE(agg.con_luz, 0) AS con_luz, \
                 agg.ultima_actualizacion_at, \
                 agg.earliest_next_ttl \
             FROM estados AS t \
             LEFT JOIN ( \
                 SELECT \
                     estado_id AS territory_id, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'sin_luz_confirmado' \
                           AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1) \
                     ) AS sin_luz_confirmado, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'sin_luz_probable' \
                           AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1) \
                     ) AS sin_luz_probable, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'con_luz' \
                            OR (estado IN ('sin_luz_probable', 'sin_luz_confirmado') AND expiracion_ttl_at <= $1) \
                     ) AS con_luz, \
                     MAX( \
                         CASE \
                             WHEN estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                                  AND expiracion_ttl_at <= $1 \
                             THEN GREATEST(expiracion_ttl_at, ultima_actualizacion_at) \
                             ELSE ultima_actualizacion_at \
                         END \
                     ) AS ultima_actualizacion_at, \
                     MIN(expiracion_ttl_at) FILTER ( \
                         WHERE estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                           AND expiracion_ttl_at > $1 \
                     ) AS earliest_next_ttl \
                 FROM celdas_h3_estado \
                 GROUP BY estado_id \
             ) AS agg ON agg.territory_id = t.id \
             ORDER BY t.pcode ASC, t.id ASC"
        }
        (AdminLevel::Estado, true) => {
            "SELECT \
                 t.id, \
                 t.pcode, \
                 t.nombre, \
                 COALESCE(agg.sin_luz_confirmado, 0) AS sin_luz_confirmado, \
                 COALESCE(agg.sin_luz_probable, 0) AS sin_luz_probable, \
                 COALESCE(agg.con_luz, 0) AS con_luz, \
                 agg.ultima_actualizacion_at, \
                 agg.earliest_next_ttl \
             FROM estados AS t \
             LEFT JOIN ( \
                 SELECT \
                     estado_id AS territory_id, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'sin_luz_confirmado' \
                           AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1) \
                     ) AS sin_luz_confirmado, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'sin_luz_probable' \
                           AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1) \
                     ) AS sin_luz_probable, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'con_luz' \
                            OR (estado IN ('sin_luz_probable', 'sin_luz_confirmado') AND expiracion_ttl_at <= $1) \
                     ) AS con_luz, \
                     MAX( \
                         CASE \
                             WHEN estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                                  AND expiracion_ttl_at <= $1 \
                             THEN GREATEST(expiracion_ttl_at, ultima_actualizacion_at) \
                             ELSE ultima_actualizacion_at \
                         END \
                     ) AS ultima_actualizacion_at, \
                     MIN(expiracion_ttl_at) FILTER ( \
                         WHERE estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                           AND expiracion_ttl_at > $1 \
                     ) AS earliest_next_ttl \
                 FROM celdas_h3_estado \
                 GROUP BY estado_id \
             ) AS agg ON agg.territory_id = t.id \
             WHERE ST_Intersects(t.geom, ST_MakeEnvelope($2, $3, $4, $5, 4326)) \
             ORDER BY t.pcode ASC, t.id ASC"
        }
        (AdminLevel::Municipio, false) => {
            "SELECT \
                 t.id, \
                 t.pcode, \
                 t.nombre, \
                 COALESCE(agg.sin_luz_confirmado, 0) AS sin_luz_confirmado, \
                 COALESCE(agg.sin_luz_probable, 0) AS sin_luz_probable, \
                 COALESCE(agg.con_luz, 0) AS con_luz, \
                 agg.ultima_actualizacion_at, \
                 agg.earliest_next_ttl \
             FROM municipios AS t \
             LEFT JOIN ( \
                 SELECT \
                     municipio_id AS territory_id, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'sin_luz_confirmado' \
                           AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1) \
                     ) AS sin_luz_confirmado, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'sin_luz_probable' \
                           AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1) \
                     ) AS sin_luz_probable, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'con_luz' \
                            OR (estado IN ('sin_luz_probable', 'sin_luz_confirmado') AND expiracion_ttl_at <= $1) \
                     ) AS con_luz, \
                     MAX( \
                         CASE \
                             WHEN estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                                  AND expiracion_ttl_at <= $1 \
                             THEN GREATEST(expiracion_ttl_at, ultima_actualizacion_at) \
                             ELSE ultima_actualizacion_at \
                         END \
                     ) AS ultima_actualizacion_at, \
                     MIN(expiracion_ttl_at) FILTER ( \
                         WHERE estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                           AND expiracion_ttl_at > $1 \
                     ) AS earliest_next_ttl \
                 FROM celdas_h3_estado \
                 GROUP BY municipio_id \
             ) AS agg ON agg.territory_id = t.id \
             ORDER BY t.pcode ASC, t.id ASC"
        }
        (AdminLevel::Municipio, true) => {
            "SELECT \
                 t.id, \
                 t.pcode, \
                 t.nombre, \
                 COALESCE(agg.sin_luz_confirmado, 0) AS sin_luz_confirmado, \
                 COALESCE(agg.sin_luz_probable, 0) AS sin_luz_probable, \
                 COALESCE(agg.con_luz, 0) AS con_luz, \
                 agg.ultima_actualizacion_at, \
                 agg.earliest_next_ttl \
             FROM municipios AS t \
             LEFT JOIN ( \
                 SELECT \
                     municipio_id AS territory_id, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'sin_luz_confirmado' \
                           AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1) \
                     ) AS sin_luz_confirmado, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'sin_luz_probable' \
                           AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1) \
                     ) AS sin_luz_probable, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'con_luz' \
                            OR (estado IN ('sin_luz_probable', 'sin_luz_confirmado') AND expiracion_ttl_at <= $1) \
                     ) AS con_luz, \
                     MAX( \
                         CASE \
                             WHEN estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                                  AND expiracion_ttl_at <= $1 \
                             THEN GREATEST(expiracion_ttl_at, ultima_actualizacion_at) \
                             ELSE ultima_actualizacion_at \
                         END \
                     ) AS ultima_actualizacion_at, \
                     MIN(expiracion_ttl_at) FILTER ( \
                         WHERE estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                           AND expiracion_ttl_at > $1 \
                     ) AS earliest_next_ttl \
                 FROM celdas_h3_estado \
                 GROUP BY municipio_id \
             ) AS agg ON agg.territory_id = t.id \
             WHERE ST_Intersects(t.geom, ST_MakeEnvelope($2, $3, $4, $5, 4326)) \
             ORDER BY t.pcode ASC, t.id ASC"
        }
        (AdminLevel::Parroquia, false) => {
            "SELECT \
                 t.id, \
                 t.pcode, \
                 t.nombre, \
                 COALESCE(agg.sin_luz_confirmado, 0) AS sin_luz_confirmado, \
                 COALESCE(agg.sin_luz_probable, 0) AS sin_luz_probable, \
                 COALESCE(agg.con_luz, 0) AS con_luz, \
                 agg.ultima_actualizacion_at, \
                 agg.earliest_next_ttl \
             FROM parroquias AS t \
             LEFT JOIN ( \
                 SELECT \
                     parroquia_id AS territory_id, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'sin_luz_confirmado' \
                           AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1) \
                     ) AS sin_luz_confirmado, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'sin_luz_probable' \
                           AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1) \
                     ) AS sin_luz_probable, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'con_luz' \
                            OR (estado IN ('sin_luz_probable', 'sin_luz_confirmado') AND expiracion_ttl_at <= $1) \
                     ) AS con_luz, \
                     MAX( \
                         CASE \
                             WHEN estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                                  AND expiracion_ttl_at <= $1 \
                             THEN GREATEST(expiracion_ttl_at, ultima_actualizacion_at) \
                             ELSE ultima_actualizacion_at \
                         END \
                     ) AS ultima_actualizacion_at, \
                     MIN(expiracion_ttl_at) FILTER ( \
                         WHERE estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                           AND expiracion_ttl_at > $1 \
                     ) AS earliest_next_ttl \
                 FROM celdas_h3_estado \
                 GROUP BY parroquia_id \
             ) AS agg ON agg.territory_id = t.id \
             ORDER BY t.pcode ASC, t.id ASC"
        }
        (AdminLevel::Parroquia, true) => {
            "SELECT \
                 t.id, \
                 t.pcode, \
                 t.nombre, \
                 COALESCE(agg.sin_luz_confirmado, 0) AS sin_luz_confirmado, \
                 COALESCE(agg.sin_luz_probable, 0) AS sin_luz_probable, \
                 COALESCE(agg.con_luz, 0) AS con_luz, \
                 agg.ultima_actualizacion_at, \
                 agg.earliest_next_ttl \
             FROM parroquias AS t \
             LEFT JOIN ( \
                 SELECT \
                     parroquia_id AS territory_id, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'sin_luz_confirmado' \
                           AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1) \
                     ) AS sin_luz_confirmado, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'sin_luz_probable' \
                           AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1) \
                     ) AS sin_luz_probable, \
                     COUNT(*) FILTER ( \
                         WHERE estado = 'con_luz' \
                            OR (estado IN ('sin_luz_probable', 'sin_luz_confirmado') AND expiracion_ttl_at <= $1) \
                     ) AS con_luz, \
                     MAX( \
                         CASE \
                             WHEN estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                                  AND expiracion_ttl_at <= $1 \
                             THEN GREATEST(expiracion_ttl_at, ultima_actualizacion_at) \
                             ELSE ultima_actualizacion_at \
                         END \
                     ) AS ultima_actualizacion_at, \
                     MIN(expiracion_ttl_at) FILTER ( \
                         WHERE estado IN ('sin_luz_probable', 'sin_luz_confirmado') \
                           AND expiracion_ttl_at > $1 \
                     ) AS earliest_next_ttl \
                 FROM celdas_h3_estado \
                 GROUP BY parroquia_id \
             ) AS agg ON agg.territory_id = t.id \
             WHERE ST_Intersects(t.geom, ST_MakeEnvelope($2, $3, $4, $5, 4326)) \
             ORDER BY t.pcode ASC, t.id ASC"
        }
    }
}

fn decode_h3_res8_row(row: RawH3Res8Row) -> Result<StoredH3CellRow, ApplicationError> {
    let h3_res8 =
        H3IndexRes8::try_from_i64(row.h3_res8).map_err(|err| ApplicationError::Internal {
            message: format!("invalid h3_res8 stored in celdas_h3_estado: {err}"),
        })?;
    let h3_res7 =
        H3IndexRes7::try_from_i64(row.h3_res7).map_err(|err| ApplicationError::Internal {
            message: format!("invalid h3_res7 stored in celdas_h3_estado: {err}"),
        })?;
    let estado = CellStatus::from_str(&row.estado).map_err(|err| ApplicationError::Internal {
        message: format!("invalid estado stored in celdas_h3_estado: {err}"),
    })?;
    let origen_resolucion = row
        .origen_resolucion
        .as_deref()
        .map(ResolutionOrigin::from_str)
        .transpose()
        .map_err(|err| ApplicationError::Internal {
            message: format!("invalid origen_resolucion stored in celdas_h3_estado: {err}"),
        })?;
    let franja_predominante = row
        .franja_predominante
        .as_deref()
        .map(FranjaHabitual::parse)
        .transpose()
        .map_err(|err| ApplicationError::Internal {
            message: format!("invalid franja_predominante stored in celdas_h3_estado: {err}"),
        })?;
    let tiempo_estimado_mediana = row
        .tiempo_estimado_mediana
        .map(|dec| {
            dec.to_f64().ok_or_else(|| ApplicationError::Internal {
                message: "failed to convert Decimal tiempo_estimado_mediana to f64".to_owned(),
            })
        })
        .transpose()?;
    let reportes_episodio_count =
        u32::try_from(row.reportes_episodio_count).map_err(|_| ApplicationError::Internal {
            message: "negative reportes_episodio_count stored in celdas_h3_estado".to_owned(),
        })?;
    let tiempo_estimado_muestras =
        u32::try_from(row.tiempo_estimado_muestras).map_err(|_| ApplicationError::Internal {
            message: "negative tiempo_estimado_muestras stored in celdas_h3_estado".to_owned(),
        })?;

    Ok(StoredH3CellRow {
        h3_res8,
        h3_res7,
        parroquia_id: row.parroquia_id,
        municipio_id: row.municipio_id,
        estado_id: row.estado_id,
        state: CellStateRecord {
            estado,
            origen_resolucion,
            episodio_id: row.episodio_id,
            ultimo_corte_declarado_at: row.ultimo_corte_declarado_at,
            ultimo_corte_recibido_at: row.ultimo_corte_recibido_at,
            expiracion_ttl_at: row.expiracion_ttl_at,
            ultimo_restablecimiento_at: row.ultimo_restablecimiento_at,
            ultima_actualizacion_at: row.ultima_actualizacion_at,
            metrics: EpisodeMetrics {
                reportes_episodio_count,
                franja_predominante,
                tiempo_estimado_mediana,
                tiempo_estimado_muestras,
            },
        },
    })
}

fn decode_h3_res7_row(row: RawH3Res7AggRow) -> Result<AggregatedH3Res7Row, ApplicationError> {
    let h3_res7 =
        H3IndexRes7::try_from_i64(row.h3_res7).map_err(|err| ApplicationError::Internal {
            message: format!("invalid h3_res7 stored in celdas_h3_estado: {err}"),
        })?;
    let ultima_actualizacion_at =
        row.ultima_actualizacion_at
            .ok_or_else(|| ApplicationError::Internal {
                message: "missing ultima_actualizacion_at in grouped h3_res7 query".to_owned(),
            })?;

    Ok(AggregatedH3Res7Row {
        h3_res7,
        sin_luz_confirmado: non_negative_count(row.sin_luz_confirmado, "sin_luz_confirmado")?,
        sin_luz_probable: non_negative_count(row.sin_luz_probable, "sin_luz_probable")?,
        con_luz: non_negative_count(row.con_luz, "con_luz")?,
        ultima_actualizacion_at,
        earliest_next_ttl: row.earliest_next_ttl,
    })
}

fn decode_admin_row(row: RawAdminAggRow) -> Result<AggregatedTerritoryRow, ApplicationError> {
    Ok(AggregatedTerritoryRow {
        id: row.id,
        pcode: row.pcode,
        nombre: row.nombre,
        sin_luz_confirmado: non_negative_count(row.sin_luz_confirmado, "sin_luz_confirmado")?,
        sin_luz_probable: non_negative_count(row.sin_luz_probable, "sin_luz_probable")?,
        con_luz: non_negative_count(row.con_luz, "con_luz")?,
        ultima_actualizacion_at: row.ultima_actualizacion_at,
        earliest_next_ttl: row.earliest_next_ttl,
    })
}

fn non_negative_count(raw: i64, field: &'static str) -> Result<u32, ApplicationError> {
    if raw < 0 {
        return Err(ApplicationError::Internal {
            message: format!("negative count returned for {field}"),
        });
    }
    Ok(u32::try_from(raw).unwrap_or(u32::MAX))
}
