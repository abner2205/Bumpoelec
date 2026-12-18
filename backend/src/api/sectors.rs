//! Handlers HTTP para navegación jerárquica territorial y búsqueda difusa de sectores (RF-15).

use axum::extract::rejection::{PathRejection, QueryRejection};
use axum::extract::{Path, Query, State};
use axum::Json;
use serde::{Deserialize, Serialize};

use crate::api::error::ApiError;
use crate::api::AppState;
use crate::application::ports::{
    EstadoSummary, MunicipioSummary, PaginatedResponse, ParroquiaSummary, SectorItem,
    SectorSearchItem,
};
use crate::domain::error::DomainError;

/// Envoltorio compacto de lista para endpoints jerárquicos de `/api/v1/territories/*`.
#[derive(Debug, Serialize)]
pub struct ItemsEnvelope<T> {
    /// Elementos ordenados alfabéticamente con ubicación de referencia y estado eléctrico.
    pub items: Vec<T>,
}

/// Parámetros de consulta aceptados en `GET /api/v1/sectors/search`.
#[derive(Debug, Deserialize)]
pub struct SectorSearchQuery {
    /// Texto libre de búsqueda (consultas `< 2` caracteres tras `trim()` retornan lista vacía sin tocar BD).
    pub q: Option<String>,
    /// Página solicitada (base 1, default `1`).
    pub page: Option<u32>,
    /// Cantidad máxima de resultados por página (`1..=50`, default `20`).
    pub limit: Option<u32>,
}

/// `GET /api/v1/territories/estados`: lista todos los estados de Venezuela con estado eléctrico agregado.
pub async fn list_estados_handler(
    State(state): State<AppState>,
) -> Result<Json<ItemsEnvelope<EstadoSummary>>, ApiError> {
    let items = state.sector_service.list_estados().await?;
    Ok(Json(ItemsEnvelope { items }))
}

/// `GET /api/v1/territories/estados/{estado_id}/municipios`: lista municipios de un estado (`404` si no existe).
pub async fn list_municipios_handler(
    State(state): State<AppState>,
    path: Result<Path<i64>, PathRejection>,
) -> Result<Json<ItemsEnvelope<MunicipioSummary>>, ApiError> {
    let Path(estado_id) = path.map_err(|_| {
        ApiError::Domain(DomainError::validation(
            "estado_id",
            "estado_id path parameter must be a positive integer",
        ))
    })?;

    let items = state
        .sector_service
        .list_municipios_by_estado(estado_id)
        .await?;
    Ok(Json(ItemsEnvelope { items }))
}

/// `GET /api/v1/territories/municipios/{municipio_id}/parroquias`: lista parroquias de un municipio (`404` si no existe).
pub async fn list_parroquias_handler(
    State(state): State<AppState>,
    path: Result<Path<i64>, PathRejection>,
) -> Result<Json<ItemsEnvelope<ParroquiaSummary>>, ApiError> {
    let Path(municipio_id) = path.map_err(|_| {
        ApiError::Domain(DomainError::validation(
            "municipio_id",
            "municipio_id path parameter must be a positive integer",
        ))
    })?;

    let items = state
        .sector_service
        .list_parroquias_by_municipio(municipio_id)
        .await?;
    Ok(Json(ItemsEnvelope { items }))
}

/// `GET /api/v1/territories/parroquias/{parroquia_id}/sectores`: lista sectores OSM de una parroquia (`404` si no existe).
pub async fn list_sectores_handler(
    State(state): State<AppState>,
    path: Result<Path<i64>, PathRejection>,
) -> Result<Json<ItemsEnvelope<SectorItem>>, ApiError> {
    let Path(parroquia_id) = path.map_err(|_| {
        ApiError::Domain(DomainError::validation(
            "parroquia_id",
            "parroquia_id path parameter must be a positive integer",
        ))
    })?;

    let items = state
        .sector_service
        .list_sectores_by_parroquia(parroquia_id)
        .await?;
    Ok(Json(ItemsEnvelope { items }))
}

/// `GET /api/v1/sectors/search?q=...&page=1&limit=20`: búsqueda difusa paginada con estado eléctrico derivado.
pub async fn search_sectors_handler(
    State(state): State<AppState>,
    query: Result<Query<SectorSearchQuery>, QueryRejection>,
) -> Result<Json<PaginatedResponse<SectorSearchItem>>, ApiError> {
    let Query(params) = query.map_err(|_| {
        ApiError::Domain(DomainError::validation(
            "query",
            "invalid query parameters (page must be >= 1, limit must be between 1 and 50)",
        ))
    })?;

    let response = state
        .sector_service
        .search_sectors(params.q.as_deref(), params.page, params.limit)
        .await?;
    Ok(Json(response))
}
