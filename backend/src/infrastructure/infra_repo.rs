//! Repositorio PostgreSQL/PostGIS para la capa referencial OpenInfraMap (RF-14).
//!
//! Consulta `infraestructura_electrica` de forma totalmente desacoplada del estado eléctrico
//! (`celdas_h3_estado`) usando el índice espacial GIST y devolviendo GeoJSON compacto (`ST_AsGeoJSON(geom, 5)`).

use std::str::FromStr;

use sqlx::PgPool;

use crate::application::ports::{
    ApplicationError, BoxFuture, InfrastructureItem, InfrastructureKind, InfrastructureRepository,
};
use crate::domain::types::BoundingBox;

#[derive(sqlx::FromRow)]
struct RawInfraRow {
    id: i64,
    osm_key: String,
    tipo: String,
    nombre: Option<String>,
    voltaje: Option<String>,
    operador: Option<String>,
    geom_json: String,
}

/// Adaptador PostgreSQL/PostGIS del puerto [`InfrastructureRepository`].
#[derive(Debug, Clone)]
pub struct PgInfrastructureRepository {
    pool: PgPool,
}

impl PgInfrastructureRepository {
    /// Crea un nuevo repositorio de infraestructura eléctrica respaldado por `pool`.
    pub fn new(pool: PgPool) -> Self {
        Self { pool }
    }

    async fn list_in_bbox_impl(
        &self,
        bbox: BoundingBox,
    ) -> Result<Vec<InfrastructureItem>, ApplicationError> {
        let rows: Vec<RawInfraRow> = sqlx::query_as(
            r#"
            SELECT
                id,
                osm_key,
                tipo,
                nombre,
                voltaje,
                operador,
                ST_AsGeoJSON(geom, 5) AS geom_json
            FROM infraestructura_electrica
            WHERE ST_Intersects(geom, ST_MakeEnvelope($1, $2, $3, $4, 4326))
            ORDER BY tipo ASC, osm_key ASC, id ASC
            "#,
        )
        .bind(bbox.min_lng)
        .bind(bbox.min_lat)
        .bind(bbox.max_lng)
        .bind(bbox.max_lat)
        .fetch_all(&self.pool)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "querying electrical infrastructure in bbox",
            source,
        })?;

        rows.into_iter().map(decode_infra_row).collect()
    }
}

impl InfrastructureRepository for PgInfrastructureRepository {
    fn list_in_bbox(
        &self,
        bbox: BoundingBox,
    ) -> BoxFuture<'_, Result<Vec<InfrastructureItem>, ApplicationError>> {
        Box::pin(self.list_in_bbox_impl(bbox))
    }
}

fn decode_infra_row(row: RawInfraRow) -> Result<InfrastructureItem, ApplicationError> {
    let tipo =
        InfrastructureKind::from_str(&row.tipo).map_err(|err| ApplicationError::Internal {
            message: format!(
                "invalid tipo stored in infraestructura_electrica ({}): {err}",
                row.id
            ),
        })?;

    let geometry: serde_json::Value =
        serde_json::from_str(&row.geom_json).map_err(|err| ApplicationError::Internal {
            message: format!(
                "failed to parse GeoJSON from infraestructura_electrica ({}): {err}",
                row.id
            ),
        })?;

    Ok(InfrastructureItem {
        id: row.id,
        osm_key: row.osm_key,
        tipo,
        nombre: row.nombre,
        voltaje: row.voltaje,
        operador: row.operador,
        geometry,
    })
}
