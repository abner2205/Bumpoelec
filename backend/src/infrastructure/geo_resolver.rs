//! Resolución geoespacial determinista en PostGIS para Venezuela (RF-03, RF-04).
//!
//! Asigna cualquier [`LocationInput`] válido dentro del territorio venezolano a su celda
//! Uber H3 de resolución 8, su padre de resolución 7, su centroide hexagonal y su jerarquía
//! administrativa oficial (`parroquia_id`, `municipio_id`, `estado_id`), soportando zonas
//! costeras y Dependencias Federales / Territorio Insular mediante respaldo `ST_DWithin`
//! determinista (15 km por defecto).

use sqlx::PgPool;

use crate::application::ports::{ApplicationError, BoxFuture, GeoBoundaryResolver, ResolvedCell};
use crate::config::{AppConfig, DEFAULT_COASTAL_TOLERANCE_METERS};
use crate::domain::error::DomainError;
use crate::domain::types::{GeoPoint, H3IndexRes8, LocationInput};

#[derive(sqlx::FromRow)]
struct AdminHierarchyRow {
    id: i64,
    municipio_id: i64,
    estado_id: i64,
}

#[derive(sqlx::FromRow)]
struct SectorRefRow {
    h3_res8_ref: i64,
    parroquia_id: i64,
    municipio_id: i64,
    estado_id: i64,
}

#[derive(sqlx::FromRow)]
struct ParroquiaRefRow {
    id: i64,
    municipio_id: i64,
    estado_id: i64,
    h3_res8_ref: i64,
}

/// Adaptador PostGIS del puerto [`GeoBoundaryResolver`].
#[derive(Debug, Clone)]
pub struct PgGeoBoundaryResolver {
    pool: PgPool,
    coastal_tolerance_meters: f64,
}

impl PgGeoBoundaryResolver {
    /// Crea un nuevo [`PgGeoBoundaryResolver`] validando la tolerancia costera en metros.
    pub fn new(pool: PgPool, coastal_tolerance_meters: f64) -> Result<Self, DomainError> {
        if !coastal_tolerance_meters.is_finite() || coastal_tolerance_meters < 0.0 {
            return Err(DomainError::validation(
                "coastal_tolerance_meters",
                "coastal_tolerance_meters must be a finite non-negative number",
            ));
        }

        Ok(Self {
            pool,
            coastal_tolerance_meters,
        })
    }

    /// Construye un [`PgGeoBoundaryResolver`] desde [`AppConfig`], aplicando el valor por defecto
    /// si la tolerancia configurada no fuera finita o fuera negativa.
    pub fn from_config(pool: PgPool, config: &AppConfig) -> Self {
        let tolerance = if config.coastal_tolerance_meters.is_finite()
            && config.coastal_tolerance_meters >= 0.0
        {
            config.coastal_tolerance_meters
        } else {
            DEFAULT_COASTAL_TOLERANCE_METERS
        };
        Self {
            pool,
            coastal_tolerance_meters: tolerance,
        }
    }

    async fn resolve_impl(
        &self,
        location: LocationInput,
    ) -> Result<ResolvedCell, ApplicationError> {
        match location {
            LocationInput::GpsCoords(point) | LocationInput::ManualCoords(point) => {
                self.resolve_from_coords(point).await
            }
            LocationInput::ManualH3(h3_res8) => self.resolve_from_h3(h3_res8).await,
            LocationInput::ManualSector(sector_id) => self.resolve_from_sector(sector_id).await,
            LocationInput::ManualParroquia(parroquia_id) => {
                self.resolve_from_parroquia(parroquia_id).await
            }
        }
    }

    async fn resolve_from_coords(&self, point: GeoPoint) -> Result<ResolvedCell, ApplicationError> {
        // 1. Verificar primero que las coordenadas de entrada pertenezcan a Venezuela o su margen costero.
        if !self.is_point_within_venezuela(point).await? {
            return Err(DomainError::outside_venezuela(
                "coordinates fall outside Venezuela boundaries",
            )
            .into());
        }

        // 2. Calcular celda H3 Res 8, padre Res 7 y centroide del hexágono; desde aquí se descartan las coords crudas.
        let h3_res8 = H3IndexRes8::from_point(point)?;
        let h3_res7 = h3_res8.parent_res7()?;
        let centroide = h3_res8.centroid();

        // 3. Asignar pertenencia administrativa determinista usando exclusivamente el centroide del hexágono H3.
        let hierarchy = self
            .resolve_hierarchy_for_point(centroide)
            .await?
            .ok_or_else(|| {
                DomainError::outside_venezuela(
                    "resolved H3 cell centroid falls outside Venezuela boundaries",
                )
            })?;

        Ok(ResolvedCell {
            h3_res8,
            h3_res7,
            parroquia_id: hierarchy.id,
            municipio_id: hierarchy.municipio_id,
            estado_id: hierarchy.estado_id,
            centroide,
        })
    }

    async fn resolve_from_h3(
        &self,
        h3_res8: H3IndexRes8,
    ) -> Result<ResolvedCell, ApplicationError> {
        let h3_res7 = h3_res8.parent_res7()?;
        let centroide = h3_res8.centroid();

        let hierarchy = self
            .resolve_hierarchy_for_point(centroide)
            .await?
            .ok_or_else(|| {
                DomainError::outside_venezuela("h3_index falls outside Venezuela boundaries")
            })?;

        Ok(ResolvedCell {
            h3_res8,
            h3_res7,
            parroquia_id: hierarchy.id,
            municipio_id: hierarchy.municipio_id,
            estado_id: hierarchy.estado_id,
            centroide,
        })
    }

    async fn resolve_from_sector(&self, sector_id: i64) -> Result<ResolvedCell, ApplicationError> {
        let row: Option<SectorRefRow> = sqlx::query_as(
            "SELECT h3_res8_ref, parroquia_id, municipio_id, estado_id \
             FROM sectores_osm \
             WHERE id = $1",
        )
        .bind(sector_id)
        .fetch_optional(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "resolving manual sector_id",
            source,
        })?;

        let Some(row) = row else {
            return Err(DomainError::not_found("sector", sector_id.to_string()).into());
        };

        let h3_res8 = H3IndexRes8::try_from_i64(row.h3_res8_ref).map_err(|err| {
            ApplicationError::Internal {
                message: format!("invalid h3_res8_ref stored in sectores_osm: {err}"),
            }
        })?;
        let h3_res7 = h3_res8
            .parent_res7()
            .map_err(|err| ApplicationError::Internal {
                message: format!("failed to derive h3_res7 from sector h3_res8_ref: {err}"),
            })?;
        let centroide = h3_res8.centroid();

        Ok(ResolvedCell {
            h3_res8,
            h3_res7,
            parroquia_id: row.parroquia_id,
            municipio_id: row.municipio_id,
            estado_id: row.estado_id,
            centroide,
        })
    }

    async fn resolve_from_parroquia(
        &self,
        parroquia_id: i64,
    ) -> Result<ResolvedCell, ApplicationError> {
        let row: Option<ParroquiaRefRow> = sqlx::query_as(
            "SELECT id, municipio_id, estado_id, h3_res8_ref \
             FROM parroquias \
             WHERE id = $1",
        )
        .bind(parroquia_id)
        .fetch_optional(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "resolving manual parroquia_id",
            source,
        })?;

        let Some(row) = row else {
            return Err(DomainError::not_found("parroquia", parroquia_id.to_string()).into());
        };

        let h3_res8 = H3IndexRes8::try_from_i64(row.h3_res8_ref).map_err(|err| {
            ApplicationError::Internal {
                message: format!("invalid h3_res8_ref stored in parroquias: {err}"),
            }
        })?;
        let h3_res7 = h3_res8
            .parent_res7()
            .map_err(|err| ApplicationError::Internal {
                message: format!("failed to derive h3_res7 from parroquia h3_res8_ref: {err}"),
            })?;
        let centroide = h3_res8.centroid();

        Ok(ResolvedCell {
            h3_res8,
            h3_res7,
            parroquia_id: row.id,
            municipio_id: row.municipio_id,
            estado_id: row.estado_id,
            centroide,
        })
    }

    async fn is_point_within_venezuela(&self, point: GeoPoint) -> Result<bool, ApplicationError> {
        let inside: bool = sqlx::query_scalar(
            "SELECT EXISTS ( \
                 SELECT 1 \
                 FROM parroquias \
                 WHERE ST_Covers(geom, ST_SetSRID(ST_MakePoint($1, $2), 4326)) \
             ) OR EXISTS ( \
                 SELECT 1 \
                 FROM parroquias \
                 WHERE ST_DWithin( \
                     geom::geography, \
                     ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography, \
                     $3 \
                 ) \
             )",
        )
        .bind(point.lng)
        .bind(point.lat)
        .bind(self.coastal_tolerance_meters)
        .fetch_one(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "checking Venezuela territorial boundary",
            source,
        })?;

        Ok(inside)
    }

    async fn resolve_hierarchy_for_point(
        &self,
        point: GeoPoint,
    ) -> Result<Option<AdminHierarchyRow>, ApplicationError> {
        // 1. Contención exacta mediante índice GIST sobre parroquias.geom, desempate determinista por pcode.
        let exact: Option<AdminHierarchyRow> = sqlx::query_as(
            "SELECT id, municipio_id, estado_id \
             FROM parroquias \
             WHERE ST_Covers(geom, ST_SetSRID(ST_MakePoint($1, $2), 4326)) \
             ORDER BY pcode ASC \
             LIMIT 1",
        )
        .bind(point.lng)
        .bind(point.lat)
        .fetch_optional(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "resolving parroquia via ST_Covers",
            source,
        })?;

        if exact.is_some() {
            return Ok(exact);
        }

        // 2. Respaldo costero/insular determinista mediante índice funcional GIST sobre geom::geography.
        let coastal: Option<AdminHierarchyRow> = sqlx::query_as(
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
        .bind(point.lng)
        .bind(point.lat)
        .bind(self.coastal_tolerance_meters)
        .fetch_optional(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "resolving parroquia via coastal ST_DWithin",
            source,
        })?;

        Ok(coastal)
    }
}

impl GeoBoundaryResolver for PgGeoBoundaryResolver {
    fn resolve(
        &self,
        location: LocationInput,
    ) -> BoxFuture<'_, Result<ResolvedCell, ApplicationError>> {
        Box::pin(self.resolve_impl(location))
    }
}
