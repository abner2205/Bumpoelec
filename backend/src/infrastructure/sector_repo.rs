//! Repositorio PostgreSQL/PostGIS para navegación jerárquica territorial y búsqueda difusa
//! (`pg_trgm` + `unaccent`) de sectores con estado eléctrico derivado (RF-09, RF-15).

use std::str::FromStr;

use chrono::{DateTime, Utc};
use sqlx::PgPool;

use crate::application::ports::{
    AggregatedCounts, ApplicationError, BoxFuture, EstadoSummary, MunicipioSummary,
    PaginatedResponse, ParroquiaSummary, SearchResultLevel, SectorItem, SectorSearchItem,
    SectorSearchRepository,
};
use crate::domain::aggregation::aggregate_cell_counts;
use crate::domain::types::{GeoPoint, H3IndexRes8};

#[derive(sqlx::FromRow)]
struct RawEstadoRow {
    id: i64,
    pcode: String,
    nombre: String,
    ref_lat: f64,
    ref_lng: f64,
    h3_res8_ref: i64,
    sin_luz_confirmado: i64,
    sin_luz_probable: i64,
    con_luz: i64,
    ultima_actualizacion_at: Option<DateTime<Utc>>,
}

#[derive(sqlx::FromRow)]
struct RawMunicipioRow {
    id: i64,
    pcode: String,
    estado_id: i64,
    nombre: String,
    ref_lat: f64,
    ref_lng: f64,
    h3_res8_ref: i64,
    sin_luz_confirmado: i64,
    sin_luz_probable: i64,
    con_luz: i64,
    ultima_actualizacion_at: Option<DateTime<Utc>>,
}

#[derive(sqlx::FromRow)]
struct RawParroquiaRow {
    id: i64,
    pcode: String,
    municipio_id: i64,
    estado_id: i64,
    nombre: String,
    ref_lat: f64,
    ref_lng: f64,
    h3_res8_ref: i64,
    sin_luz_confirmado: i64,
    sin_luz_probable: i64,
    con_luz: i64,
    ultima_actualizacion_at: Option<DateTime<Utc>>,
}

#[derive(sqlx::FromRow)]
struct RawSectorRow {
    id: i64,
    osm_key: String,
    nombre: String,
    tipo_lugar: String,
    es_poligono: bool,
    ref_lat: f64,
    ref_lng: f64,
    h3_res8_ref: i64,
    parroquia_id: i64,
    parroquia_nombre: String,
    municipio_id: i64,
    municipio_nombre: String,
    estado_id: i64,
    estado_nombre: String,
    sin_luz_confirmado: i64,
    sin_luz_probable: i64,
    con_luz: i64,
    ultima_actualizacion_at: Option<DateTime<Utc>>,
}

#[derive(sqlx::FromRow)]
struct RawSearchRow {
    id: i64,
    nivel: String,
    nombre: String,
    tipo_lugar: Option<String>,
    es_poligono: Option<bool>,
    ref_lat: f64,
    ref_lng: f64,
    h3_res8_ref: i64,
    parroquia_id: Option<i64>,
    parroquia_nombre: Option<String>,
    municipio_id: Option<i64>,
    municipio_nombre: Option<String>,
    estado_id: i64,
    estado_nombre: String,
    total_count: i64,
    sin_luz_confirmado: i64,
    sin_luz_probable: i64,
    con_luz: i64,
    ultima_actualizacion_at: Option<DateTime<Utc>>,
}

/// Adaptador PostgreSQL/PostGIS del puerto [`SectorSearchRepository`].
#[derive(Debug, Clone)]
pub struct PgSectorSearchRepository {
    pool: PgPool,
}

impl PgSectorSearchRepository {
    /// Crea un nuevo repositorio de catálogo territorial y búsqueda difusa respaldado por `pool`.
    pub fn new(pool: PgPool) -> Self {
        Self { pool }
    }

    async fn list_estados_impl(
        &self,
        now: DateTime<Utc>,
    ) -> Result<Vec<EstadoSummary>, ApplicationError> {
        let rows: Vec<RawEstadoRow> = sqlx::query_as(
            r#"
            SELECT
                e.id,
                e.pcode,
                e.nombre,
                ST_Y(e.punto_referencia) AS ref_lat,
                ST_X(e.punto_referencia) AS ref_lng,
                e.h3_res8_ref,
                COALESCE(agg.sin_luz_confirmado, 0) AS sin_luz_confirmado,
                COALESCE(agg.sin_luz_probable, 0) AS sin_luz_probable,
                COALESCE(agg.con_luz, 0) AS con_luz,
                agg.ultima_actualizacion_at
            FROM estados AS e
            LEFT JOIN (
                SELECT
                    estado_id,
                    COUNT(*) FILTER (
                        WHERE estado = 'sin_luz_confirmado'
                          AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1)
                    ) AS sin_luz_confirmado,
                    COUNT(*) FILTER (
                        WHERE estado = 'sin_luz_probable'
                          AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $1)
                    ) AS sin_luz_probable,
                    COUNT(*) FILTER (
                        WHERE estado = 'con_luz'
                           OR (
                               estado IN ('sin_luz_probable', 'sin_luz_confirmado')
                               AND expiracion_ttl_at <= $1
                           )
                    ) AS con_luz,
                    MAX(
                        CASE
                            WHEN estado IN ('sin_luz_probable', 'sin_luz_confirmado')
                                 AND expiracion_ttl_at <= $1
                            THEN GREATEST(expiracion_ttl_at, ultima_actualizacion_at)
                            ELSE ultima_actualizacion_at
                        END
                    ) AS ultima_actualizacion_at
                FROM celdas_h3_estado
                GROUP BY estado_id
            ) AS agg ON agg.estado_id = e.id
            ORDER BY e.nombre_normalizado ASC, e.id ASC
            "#,
        )
        .bind(now)
        .fetch_all(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "listing estados with electrical state",
            source,
        })?;

        rows.into_iter().map(decode_estado_row).collect()
    }

    async fn list_municipios_by_estado_impl(
        &self,
        estado_id: i64,
        now: DateTime<Utc>,
    ) -> Result<Option<Vec<MunicipioSummary>>, ApplicationError> {
        let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM estados WHERE id = $1)")
            .bind(estado_id)
            .fetch_one(&self.pool)
            .await
            .map_err(|source| ApplicationError::Storage {
                context: "checking estado existence",
                source,
            })?;

        if !exists {
            return Ok(None);
        }

        let rows: Vec<RawMunicipioRow> = sqlx::query_as(
            r#"
            SELECT
                m.id,
                m.pcode,
                m.estado_id,
                m.nombre,
                ST_Y(m.punto_referencia) AS ref_lat,
                ST_X(m.punto_referencia) AS ref_lng,
                m.h3_res8_ref,
                COALESCE(agg.sin_luz_confirmado, 0) AS sin_luz_confirmado,
                COALESCE(agg.sin_luz_probable, 0) AS sin_luz_probable,
                COALESCE(agg.con_luz, 0) AS con_luz,
                agg.ultima_actualizacion_at
            FROM municipios AS m
            LEFT JOIN (
                SELECT
                    municipio_id,
                    COUNT(*) FILTER (
                        WHERE estado = 'sin_luz_confirmado'
                          AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $2)
                    ) AS sin_luz_confirmado,
                    COUNT(*) FILTER (
                        WHERE estado = 'sin_luz_probable'
                          AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $2)
                    ) AS sin_luz_probable,
                    COUNT(*) FILTER (
                        WHERE estado = 'con_luz'
                           OR (
                               estado IN ('sin_luz_probable', 'sin_luz_confirmado')
                               AND expiracion_ttl_at <= $2
                           )
                    ) AS con_luz,
                    MAX(
                        CASE
                            WHEN estado IN ('sin_luz_probable', 'sin_luz_confirmado')
                                 AND expiracion_ttl_at <= $2
                            THEN GREATEST(expiracion_ttl_at, ultima_actualizacion_at)
                            ELSE ultima_actualizacion_at
                        END
                    ) AS ultima_actualizacion_at
                FROM celdas_h3_estado
                WHERE estado_id = $1
                GROUP BY municipio_id
            ) AS agg ON agg.municipio_id = m.id
            WHERE m.estado_id = $1
            ORDER BY m.nombre_normalizado ASC, m.id ASC
            "#,
        )
        .bind(estado_id)
        .bind(now)
        .fetch_all(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "listing municipios by estado with electrical state",
            source,
        })?;

        rows.into_iter()
            .map(decode_municipio_row)
            .collect::<Result<Vec<_>, _>>()
            .map(Some)
    }

    async fn list_parroquias_by_municipio_impl(
        &self,
        municipio_id: i64,
        now: DateTime<Utc>,
    ) -> Result<Option<Vec<ParroquiaSummary>>, ApplicationError> {
        let exists: bool =
            sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM municipios WHERE id = $1)")
                .bind(municipio_id)
                .fetch_one(&self.pool)
                .await
                .map_err(|source| ApplicationError::Storage {
                    context: "checking municipio existence",
                    source,
                })?;

        if !exists {
            return Ok(None);
        }

        let rows: Vec<RawParroquiaRow> = sqlx::query_as(
            r#"
            SELECT
                p.id,
                p.pcode,
                p.municipio_id,
                p.estado_id,
                p.nombre,
                ST_Y(p.punto_referencia) AS ref_lat,
                ST_X(p.punto_referencia) AS ref_lng,
                p.h3_res8_ref,
                COALESCE(agg.sin_luz_confirmado, 0) AS sin_luz_confirmado,
                COALESCE(agg.sin_luz_probable, 0) AS sin_luz_probable,
                COALESCE(agg.con_luz, 0) AS con_luz,
                agg.ultima_actualizacion_at
            FROM parroquias AS p
            LEFT JOIN (
                SELECT
                    parroquia_id,
                    COUNT(*) FILTER (
                        WHERE estado = 'sin_luz_confirmado'
                          AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $2)
                    ) AS sin_luz_confirmado,
                    COUNT(*) FILTER (
                        WHERE estado = 'sin_luz_probable'
                          AND (expiracion_ttl_at IS NULL OR expiracion_ttl_at > $2)
                    ) AS sin_luz_probable,
                    COUNT(*) FILTER (
                        WHERE estado = 'con_luz'
                           OR (
                               estado IN ('sin_luz_probable', 'sin_luz_confirmado')
                               AND expiracion_ttl_at <= $2
                           )
                    ) AS con_luz,
                    MAX(
                        CASE
                            WHEN estado IN ('sin_luz_probable', 'sin_luz_confirmado')
                                 AND expiracion_ttl_at <= $2
                            THEN GREATEST(expiracion_ttl_at, ultima_actualizacion_at)
                            ELSE ultima_actualizacion_at
                        END
                    ) AS ultima_actualizacion_at
                FROM celdas_h3_estado
                WHERE municipio_id = $1
                GROUP BY parroquia_id
            ) AS agg ON agg.parroquia_id = p.id
            WHERE p.municipio_id = $1
            ORDER BY p.nombre_normalizado ASC, p.id ASC
            "#,
        )
        .bind(municipio_id)
        .bind(now)
        .fetch_all(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "listing parroquias by municipio with electrical state",
            source,
        })?;

        rows.into_iter()
            .map(decode_parroquia_row)
            .collect::<Result<Vec<_>, _>>()
            .map(Some)
    }

    async fn list_sectores_by_parroquia_impl(
        &self,
        parroquia_id: i64,
        now: DateTime<Utc>,
    ) -> Result<Option<Vec<SectorItem>>, ApplicationError> {
        let exists: bool =
            sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM parroquias WHERE id = $1)")
                .bind(parroquia_id)
                .fetch_one(&self.pool)
                .await
                .map_err(|source| ApplicationError::Storage {
                    context: "checking parroquia existence",
                    source,
                })?;

        if !exists {
            return Ok(None);
        }

        let rows: Vec<RawSectorRow> = sqlx::query_as(
            r#"
            SELECT
                s.id,
                s.osm_key,
                s.nombre,
                s.tipo_lugar,
                s.es_poligono,
                ST_Y(s.punto_referencia) AS ref_lat,
                ST_X(s.punto_referencia) AS ref_lng,
                s.h3_res8_ref,
                s.parroquia_id,
                p.nombre AS parroquia_nombre,
                s.municipio_id,
                m.nombre AS municipio_nombre,
                s.estado_id,
                e.nombre AS estado_nombre,
                COALESCE(agg.sin_luz_confirmado, 0) AS sin_luz_confirmado,
                COALESCE(agg.sin_luz_probable, 0) AS sin_luz_probable,
                COALESCE(agg.con_luz, 0) AS con_luz,
                agg.ultima_actualizacion_at
            FROM sectores_osm AS s
            INNER JOIN parroquias AS p ON p.id = s.parroquia_id
            INNER JOIN municipios AS m ON m.id = s.municipio_id
            INNER JOIN estados AS e ON e.id = s.estado_id
            LEFT JOIN LATERAL (
                SELECT
                    COUNT(*) FILTER (
                        WHERE c.estado = 'sin_luz_confirmado'
                          AND (c.expiracion_ttl_at IS NULL OR c.expiracion_ttl_at > $2)
                    ) AS sin_luz_confirmado,
                    COUNT(*) FILTER (
                        WHERE c.estado = 'sin_luz_probable'
                          AND (c.expiracion_ttl_at IS NULL OR c.expiracion_ttl_at > $2)
                    ) AS sin_luz_probable,
                    COUNT(*) FILTER (
                        WHERE c.estado = 'con_luz'
                           OR (
                               c.estado IN ('sin_luz_probable', 'sin_luz_confirmado')
                               AND c.expiracion_ttl_at <= $2
                           )
                    ) AS con_luz,
                    MAX(
                        CASE
                            WHEN c.estado IN ('sin_luz_probable', 'sin_luz_confirmado')
                                 AND c.expiracion_ttl_at <= $2
                            THEN GREATEST(c.expiracion_ttl_at, c.ultima_actualizacion_at)
                            ELSE c.ultima_actualizacion_at
                        END
                    ) AS ultima_actualizacion_at
                FROM celdas_h3_estado AS c
                WHERE (
                    s.es_poligono
                    AND (ST_Intersects(s.geom, c.centroide) OR c.h3_res8 = s.h3_res8_ref)
                )
                   OR (NOT s.es_poligono AND c.h3_res8 = s.h3_res8_ref)
            ) AS agg ON TRUE
            WHERE s.parroquia_id = $1
            ORDER BY s.nombre_normalizado ASC, s.id ASC
            "#,
        )
        .bind(parroquia_id)
        .bind(now)
        .fetch_all(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "listing sectores by parroquia with derived electrical state",
            source,
        })?;

        rows.into_iter()
            .map(decode_sector_row)
            .collect::<Result<Vec<_>, _>>()
            .map(Some)
    }

    async fn search_sectors_impl(
        &self,
        query: &str,
        page: u32,
        limit: u32,
        now: DateTime<Utc>,
    ) -> Result<PaginatedResponse<SectorSearchItem>, ApplicationError> {
        let limit_i64 = i64::from(limit);
        let offset_i64 = i64::from(page.saturating_sub(1)).saturating_mul(limit_i64);

        let rows: Vec<RawSearchRow> = sqlx::query_as(
            r#"
            WITH q AS (
                SELECT
                    norm_q,
                    '%' || replace(replace(replace(norm_q, '\', '\\'), '%', '\%'), '_', '\_') || '%' AS like_pattern
                FROM (SELECT btrim(lower(unaccent($1))) AS norm_q) AS raw_q
            ),
            candidates AS (
                SELECT
                    s.id,
                    'sector'::TEXT AS nivel,
                    0::INT AS level_rank,
                    s.nombre,
                    s.nombre_normalizado,
                    s.tipo_lugar::TEXT AS tipo_lugar,
                    s.es_poligono::BOOLEAN AS es_poligono,
                    ST_Y(s.punto_referencia) AS ref_lat,
                    ST_X(s.punto_referencia) AS ref_lng,
                    s.h3_res8_ref,
                    s.parroquia_id::BIGINT AS parroquia_id,
                    p.nombre::TEXT AS parroquia_nombre,
                    s.municipio_id::BIGINT AS municipio_id,
                    m.nombre::TEXT AS municipio_nombre,
                    s.estado_id,
                    e.nombre AS estado_nombre,
                    CASE
                        WHEN s.nombre_normalizado = q.norm_q THEN 4
                        WHEN starts_with(s.nombre_normalizado, q.norm_q) THEN 3
                        WHEN strpos(s.nombre_normalizado, q.norm_q) > 0 THEN 2
                        ELSE 1
                    END AS match_tier,
                    GREATEST(
                        similarity(s.nombre_normalizado, q.norm_q),
                        word_similarity(q.norm_q, s.nombre_normalizado)
                    )::DOUBLE PRECISION AS score
                FROM sectores_osm AS s
                INNER JOIN parroquias AS p ON p.id = s.parroquia_id
                INNER JOIN municipios AS m ON m.id = s.municipio_id
                INNER JOIN estados AS e ON e.id = s.estado_id
                CROSS JOIN q
                WHERE s.nombre_normalizado LIKE q.like_pattern ESCAPE '\'
                   OR similarity(s.nombre_normalizado, q.norm_q) >= 0.25
                   OR word_similarity(q.norm_q, s.nombre_normalizado) >= 0.45

                UNION ALL

                SELECT
                    p.id,
                    'parroquia'::TEXT AS nivel,
                    1::INT AS level_rank,
                    p.nombre,
                    p.nombre_normalizado,
                    NULL::TEXT AS tipo_lugar,
                    NULL::BOOLEAN AS es_poligono,
                    ST_Y(p.punto_referencia) AS ref_lat,
                    ST_X(p.punto_referencia) AS ref_lng,
                    p.h3_res8_ref,
                    p.id::BIGINT AS parroquia_id,
                    p.nombre::TEXT AS parroquia_nombre,
                    p.municipio_id::BIGINT AS municipio_id,
                    m.nombre::TEXT AS municipio_nombre,
                    p.estado_id,
                    e.nombre AS estado_nombre,
                    CASE
                        WHEN p.nombre_normalizado = q.norm_q THEN 4
                        WHEN starts_with(p.nombre_normalizado, q.norm_q) THEN 3
                        WHEN strpos(p.nombre_normalizado, q.norm_q) > 0 THEN 2
                        ELSE 1
                    END AS match_tier,
                    GREATEST(
                        similarity(p.nombre_normalizado, q.norm_q),
                        word_similarity(q.norm_q, p.nombre_normalizado)
                    )::DOUBLE PRECISION AS score
                FROM parroquias AS p
                INNER JOIN municipios AS m ON m.id = p.municipio_id
                INNER JOIN estados AS e ON e.id = p.estado_id
                CROSS JOIN q
                WHERE p.nombre_normalizado LIKE q.like_pattern ESCAPE '\'
                   OR similarity(p.nombre_normalizado, q.norm_q) >= 0.25
                   OR word_similarity(q.norm_q, p.nombre_normalizado) >= 0.45

                UNION ALL

                SELECT
                    m.id,
                    'municipio'::TEXT AS nivel,
                    2::INT AS level_rank,
                    m.nombre,
                    m.nombre_normalizado,
                    NULL::TEXT AS tipo_lugar,
                    NULL::BOOLEAN AS es_poligono,
                    ST_Y(m.punto_referencia) AS ref_lat,
                    ST_X(m.punto_referencia) AS ref_lng,
                    m.h3_res8_ref,
                    NULL::BIGINT AS parroquia_id,
                    NULL::TEXT AS parroquia_nombre,
                    m.id::BIGINT AS municipio_id,
                    m.nombre::TEXT AS municipio_nombre,
                    m.estado_id,
                    e.nombre AS estado_nombre,
                    CASE
                        WHEN m.nombre_normalizado = q.norm_q THEN 4
                        WHEN starts_with(m.nombre_normalizado, q.norm_q) THEN 3
                        WHEN strpos(m.nombre_normalizado, q.norm_q) > 0 THEN 2
                        ELSE 1
                    END AS match_tier,
                    GREATEST(
                        similarity(m.nombre_normalizado, q.norm_q),
                        word_similarity(q.norm_q, m.nombre_normalizado)
                    )::DOUBLE PRECISION AS score
                FROM municipios AS m
                INNER JOIN estados AS e ON e.id = m.estado_id
                CROSS JOIN q
                WHERE m.nombre_normalizado LIKE q.like_pattern ESCAPE '\'
                   OR similarity(m.nombre_normalizado, q.norm_q) >= 0.25
                   OR word_similarity(q.norm_q, m.nombre_normalizado) >= 0.45

                UNION ALL

                SELECT
                    e.id,
                    'estado'::TEXT AS nivel,
                    3::INT AS level_rank,
                    e.nombre,
                    e.nombre_normalizado,
                    NULL::TEXT AS tipo_lugar,
                    NULL::BOOLEAN AS es_poligono,
                    ST_Y(e.punto_referencia) AS ref_lat,
                    ST_X(e.punto_referencia) AS ref_lng,
                    e.h3_res8_ref,
                    NULL::BIGINT AS parroquia_id,
                    NULL::TEXT AS parroquia_nombre,
                    NULL::BIGINT AS municipio_id,
                    NULL::TEXT AS municipio_nombre,
                    e.id AS estado_id,
                    e.nombre AS estado_nombre,
                    CASE
                        WHEN e.nombre_normalizado = q.norm_q THEN 4
                        WHEN starts_with(e.nombre_normalizado, q.norm_q) THEN 3
                        WHEN strpos(e.nombre_normalizado, q.norm_q) > 0 THEN 2
                        ELSE 1
                    END AS match_tier,
                    GREATEST(
                        similarity(e.nombre_normalizado, q.norm_q),
                        word_similarity(q.norm_q, e.nombre_normalizado)
                    )::DOUBLE PRECISION AS score
                FROM estados AS e
                CROSS JOIN q
                WHERE e.nombre_normalizado LIKE q.like_pattern ESCAPE '\'
                   OR similarity(e.nombre_normalizado, q.norm_q) >= 0.25
                   OR word_similarity(q.norm_q, e.nombre_normalizado) >= 0.45
            ),
            paged AS (
                SELECT
                    c.*,
                    COUNT(*) OVER() AS total_count
                FROM candidates AS c
                ORDER BY
                    c.match_tier DESC,
                    c.score DESC,
                    c.level_rank ASC,
                    c.nombre_normalizado ASC,
                    c.id ASC
                LIMIT $2 OFFSET $3
            )
            SELECT
                p.id,
                p.nivel,
                p.nombre,
                p.tipo_lugar,
                p.es_poligono,
                p.ref_lat,
                p.ref_lng,
                p.h3_res8_ref,
                p.parroquia_id,
                p.parroquia_nombre,
                p.municipio_id,
                p.municipio_nombre,
                p.estado_id,
                p.estado_nombre,
                p.total_count,
                COALESCE(agg.sin_luz_confirmado, 0) AS sin_luz_confirmado,
                COALESCE(agg.sin_luz_probable, 0) AS sin_luz_probable,
                COALESCE(agg.con_luz, 0) AS con_luz,
                agg.ultima_actualizacion_at
            FROM paged AS p
            LEFT JOIN sectores_osm AS s_geom ON p.nivel = 'sector' AND s_geom.id = p.id
            LEFT JOIN LATERAL (
                SELECT
                    COUNT(*) FILTER (
                        WHERE c.estado = 'sin_luz_confirmado'
                          AND (c.expiracion_ttl_at IS NULL OR c.expiracion_ttl_at > $4)
                    ) AS sin_luz_confirmado,
                    COUNT(*) FILTER (
                        WHERE c.estado = 'sin_luz_probable'
                          AND (c.expiracion_ttl_at IS NULL OR c.expiracion_ttl_at > $4)
                    ) AS sin_luz_probable,
                    COUNT(*) FILTER (
                        WHERE c.estado = 'con_luz'
                           OR (
                               c.estado IN ('sin_luz_probable', 'sin_luz_confirmado')
                               AND c.expiracion_ttl_at <= $4
                           )
                    ) AS con_luz,
                    MAX(
                        CASE
                            WHEN c.estado IN ('sin_luz_probable', 'sin_luz_confirmado')
                                 AND c.expiracion_ttl_at <= $4
                            THEN GREATEST(c.expiracion_ttl_at, c.ultima_actualizacion_at)
                            ELSE c.ultima_actualizacion_at
                        END
                    ) AS ultima_actualizacion_at
                FROM celdas_h3_estado AS c
                WHERE (p.nivel = 'estado' AND c.estado_id = p.estado_id)
                   OR (p.nivel = 'municipio' AND c.municipio_id = p.municipio_id)
                   OR (p.nivel = 'parroquia' AND c.parroquia_id = p.parroquia_id)
                   OR (
                       p.nivel = 'sector'
                       AND COALESCE(p.es_poligono, FALSE)
                       AND (ST_Intersects(s_geom.geom, c.centroide) OR c.h3_res8 = p.h3_res8_ref)
                   )
                   OR (
                       p.nivel = 'sector'
                       AND NOT COALESCE(p.es_poligono, FALSE)
                       AND c.h3_res8 = p.h3_res8_ref
                   )
            ) AS agg ON TRUE
            ORDER BY
                p.match_tier DESC,
                p.score DESC,
                p.level_rank ASC,
                p.nombre_normalizado ASC,
                p.id ASC
            "#,
        )
        .bind(query)
        .bind(limit_i64)
        .bind(offset_i64)
        .bind(now)
        .fetch_all(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "searching sectors and territories",
            source,
        })?;

        let total = if let Some(first) = rows.first() {
            non_negative_total(first.total_count)?
        } else if offset_i64 > 0 {
            self.count_search_candidates(query).await?
        } else {
            0
        };

        let items = rows
            .into_iter()
            .map(decode_search_row)
            .collect::<Result<Vec<_>, _>>()?;

        Ok(PaginatedResponse {
            items,
            page,
            limit,
            total,
        })
    }

    async fn count_search_candidates(&self, query: &str) -> Result<u64, ApplicationError> {
        let total_i64: i64 = sqlx::query_scalar(
            r#"
            WITH q AS (
                SELECT
                    norm_q,
                    '%' || replace(replace(replace(norm_q, '\', '\\'), '%', '\%'), '_', '\_') || '%' AS like_pattern
                FROM (SELECT btrim(lower(unaccent($1))) AS norm_q) AS raw_q
            )
            SELECT
                (SELECT COUNT(*) FROM sectores_osm AS s CROSS JOIN q
                 WHERE s.nombre_normalizado LIKE q.like_pattern ESCAPE '\'
                    OR similarity(s.nombre_normalizado, q.norm_q) >= 0.25
                    OR word_similarity(q.norm_q, s.nombre_normalizado) >= 0.45)
                + (SELECT COUNT(*) FROM parroquias AS p CROSS JOIN q
                   WHERE p.nombre_normalizado LIKE q.like_pattern ESCAPE '\'
                      OR similarity(p.nombre_normalizado, q.norm_q) >= 0.25
                      OR word_similarity(q.norm_q, p.nombre_normalizado) >= 0.45)
                + (SELECT COUNT(*) FROM municipios AS m CROSS JOIN q
                   WHERE m.nombre_normalizado LIKE q.like_pattern ESCAPE '\'
                      OR similarity(m.nombre_normalizado, q.norm_q) >= 0.25
                      OR word_similarity(q.norm_q, m.nombre_normalizado) >= 0.45)
                + (SELECT COUNT(*) FROM estados AS e CROSS JOIN q
                   WHERE e.nombre_normalizado LIKE q.like_pattern ESCAPE '\'
                      OR similarity(e.nombre_normalizado, q.norm_q) >= 0.25
                      OR word_similarity(q.norm_q, e.nombre_normalizado) >= 0.45)
            "#,
        )
        .bind(query)
        .fetch_one(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "counting fuzzy sector search candidates",
            source,
        })?;

        non_negative_total(total_i64)
    }
}

impl SectorSearchRepository for PgSectorSearchRepository {
    fn list_estados(
        &self,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<Vec<EstadoSummary>, ApplicationError>> {
        Box::pin(self.list_estados_impl(now))
    }

    fn list_municipios_by_estado(
        &self,
        estado_id: i64,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<Option<Vec<MunicipioSummary>>, ApplicationError>> {
        Box::pin(self.list_municipios_by_estado_impl(estado_id, now))
    }

    fn list_parroquias_by_municipio(
        &self,
        municipio_id: i64,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<Option<Vec<ParroquiaSummary>>, ApplicationError>> {
        Box::pin(self.list_parroquias_by_municipio_impl(municipio_id, now))
    }

    fn list_sectores_by_parroquia(
        &self,
        parroquia_id: i64,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<Option<Vec<SectorItem>>, ApplicationError>> {
        Box::pin(self.list_sectores_by_parroquia_impl(parroquia_id, now))
    }

    fn search_sectors(
        &self,
        query: &str,
        page: u32,
        limit: u32,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<PaginatedResponse<SectorSearchItem>, ApplicationError>> {
        let owned = query.to_owned();
        Box::pin(async move { self.search_sectors_impl(&owned, page, limit, now).await })
    }
}

struct DecodedElectricalSummary {
    estado: crate::domain::types::CellStatus,
    conteos: AggregatedCounts,
    porcentaje_afectacion: f64,
    ultima_actualizacion: Option<DateTime<Utc>>,
}

fn decode_estado_row(row: RawEstadoRow) -> Result<EstadoSummary, ApplicationError> {
    let centroide = decode_geo_point(row.ref_lat, row.ref_lng, "estados")?;
    let h3_index = decode_h3_ref(row.h3_res8_ref, "estados")?;
    let summary = decode_electrical_summary(
        row.sin_luz_confirmado,
        row.sin_luz_probable,
        row.con_luz,
        row.ultima_actualizacion_at,
    )?;

    Ok(EstadoSummary {
        id: row.id,
        pcode: row.pcode,
        nombre: row.nombre,
        centroide,
        h3_index,
        estado: summary.estado,
        conteos: summary.conteos,
        porcentaje_afectacion: summary.porcentaje_afectacion,
        ultima_actualizacion: summary.ultima_actualizacion,
    })
}

fn decode_municipio_row(row: RawMunicipioRow) -> Result<MunicipioSummary, ApplicationError> {
    let centroide = decode_geo_point(row.ref_lat, row.ref_lng, "municipios")?;
    let h3_index = decode_h3_ref(row.h3_res8_ref, "municipios")?;
    let summary = decode_electrical_summary(
        row.sin_luz_confirmado,
        row.sin_luz_probable,
        row.con_luz,
        row.ultima_actualizacion_at,
    )?;

    Ok(MunicipioSummary {
        id: row.id,
        pcode: row.pcode,
        estado_id: row.estado_id,
        nombre: row.nombre,
        centroide,
        h3_index,
        estado: summary.estado,
        conteos: summary.conteos,
        porcentaje_afectacion: summary.porcentaje_afectacion,
        ultima_actualizacion: summary.ultima_actualizacion,
    })
}

fn decode_parroquia_row(row: RawParroquiaRow) -> Result<ParroquiaSummary, ApplicationError> {
    let centroide = decode_geo_point(row.ref_lat, row.ref_lng, "parroquias")?;
    let h3_index = decode_h3_ref(row.h3_res8_ref, "parroquias")?;
    let summary = decode_electrical_summary(
        row.sin_luz_confirmado,
        row.sin_luz_probable,
        row.con_luz,
        row.ultima_actualizacion_at,
    )?;

    Ok(ParroquiaSummary {
        id: row.id,
        pcode: row.pcode,
        municipio_id: row.municipio_id,
        estado_id: row.estado_id,
        nombre: row.nombre,
        centroide,
        h3_index,
        estado: summary.estado,
        conteos: summary.conteos,
        porcentaje_afectacion: summary.porcentaje_afectacion,
        ultima_actualizacion: summary.ultima_actualizacion,
    })
}

fn decode_sector_row(row: RawSectorRow) -> Result<SectorItem, ApplicationError> {
    let centroide = decode_geo_point(row.ref_lat, row.ref_lng, "sectores_osm")?;
    let h3_index = decode_h3_ref(row.h3_res8_ref, "sectores_osm")?;
    let summary = decode_electrical_summary(
        row.sin_luz_confirmado,
        row.sin_luz_probable,
        row.con_luz,
        row.ultima_actualizacion_at,
    )?;

    Ok(SectorItem {
        id: row.id,
        osm_key: row.osm_key,
        nombre: row.nombre,
        tipo_lugar: row.tipo_lugar,
        es_poligono: row.es_poligono,
        centroide,
        h3_index,
        parroquia_id: row.parroquia_id,
        parroquia_nombre: row.parroquia_nombre,
        municipio_id: row.municipio_id,
        municipio_nombre: row.municipio_nombre,
        estado_id: row.estado_id,
        estado_nombre: row.estado_nombre,
        estado: summary.estado,
        conteos: summary.conteos,
        porcentaje_afectacion: summary.porcentaje_afectacion,
        ultima_actualizacion: summary.ultima_actualizacion,
    })
}

fn decode_search_row(row: RawSearchRow) -> Result<SectorSearchItem, ApplicationError> {
    let nivel =
        SearchResultLevel::from_str(&row.nivel).map_err(|err| ApplicationError::Internal {
            message: format!("invalid search result nivel '{}': {err}", row.nivel),
        })?;
    let centroide = decode_geo_point(row.ref_lat, row.ref_lng, "sectors_search")?;
    let h3_index = decode_h3_ref(row.h3_res8_ref, "sectors_search")?;
    let summary = decode_electrical_summary(
        row.sin_luz_confirmado,
        row.sin_luz_probable,
        row.con_luz,
        row.ultima_actualizacion_at,
    )?;

    Ok(SectorSearchItem {
        id: row.id,
        nivel,
        nombre: row.nombre,
        tipo_lugar: row.tipo_lugar,
        es_poligono: row.es_poligono,
        centroide,
        h3_index,
        parroquia_id: row.parroquia_id,
        parroquia_nombre: row.parroquia_nombre,
        municipio_id: row.municipio_id,
        municipio_nombre: row.municipio_nombre,
        estado_id: row.estado_id,
        estado_nombre: row.estado_nombre,
        estado: summary.estado,
        conteos: summary.conteos,
        porcentaje_afectacion: summary.porcentaje_afectacion,
        ultima_actualizacion: summary.ultima_actualizacion,
    })
}

fn decode_geo_point(lat: f64, lng: f64, table: &'static str) -> Result<GeoPoint, ApplicationError> {
    GeoPoint::new(lat, lng).map_err(|err| ApplicationError::Internal {
        message: format!("invalid reference point stored in {table}: {err}"),
    })
}

fn decode_h3_ref(raw: i64, table: &'static str) -> Result<H3IndexRes8, ApplicationError> {
    H3IndexRes8::try_from_i64(raw).map_err(|err| ApplicationError::Internal {
        message: format!("invalid h3_res8_ref stored in {table}: {err}"),
    })
}

fn decode_electrical_summary(
    sin_luz_confirmado: i64,
    sin_luz_probable: i64,
    con_luz: i64,
    ultima_actualizacion_at: Option<DateTime<Utc>>,
) -> Result<DecodedElectricalSummary, ApplicationError> {
    let confirmado = non_negative_count(sin_luz_confirmado, "sin_luz_confirmado")?;
    let probable = non_negative_count(sin_luz_probable, "sin_luz_probable")?;
    let con_luz_u32 = non_negative_count(con_luz, "con_luz")?;

    let agg = aggregate_cell_counts(confirmado, probable, con_luz_u32);
    let conteos = AggregatedCounts {
        sin_luz_confirmado: agg.sin_luz_confirmado,
        sin_luz_probable: agg.sin_luz_probable,
        con_luz: agg.con_luz,
        celdas_con_datos: agg.celdas_con_datos,
    };
    let ultima_actualizacion = if agg.celdas_con_datos == 0 {
        None
    } else {
        ultima_actualizacion_at
    };

    Ok(DecodedElectricalSummary {
        estado: agg.estado,
        conteos,
        porcentaje_afectacion: agg.porcentaje_afectacion,
        ultima_actualizacion,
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

fn non_negative_total(raw: i64) -> Result<u64, ApplicationError> {
    u64::try_from(raw).map_err(|_| ApplicationError::Internal {
        message: "negative total count returned by sector search".to_owned(),
    })
}
