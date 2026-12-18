//! Handler HTTP para consultas agregadas del mapa (`GET /api/v1/map/state`, RF-09, RF-13, RF-16).

use axum::body::Body;
use axum::extract::rejection::QueryRejection;
use axum::extract::{Query, State};
use axum::http::header::{CACHE_CONTROL, CONTENT_TYPE, ETAG, IF_NONE_MATCH};
use axum::http::{HeaderMap, HeaderValue, StatusCode};
use axum::response::Response;
use serde::Deserialize;

use crate::api::error::ApiError;
use crate::api::AppState;
use crate::domain::error::DomainError;
use crate::infrastructure::cache::InMemoryMapCache;

/// Parámetros de consulta aceptados en `GET /api/v1/map/state`.
#[derive(Debug, Deserialize)]
pub struct MapStateQuery {
    /// Nivel de agregación (`estado`, `municipio`, `parroquia`, `h3_res7`, `h3_res8`).
    pub level: Option<String>,
    /// Rectángulo WGS84 `min_lng,min_lat,max_lng,max_lat` (opcional en niveles administrativos).
    pub bbox: Option<String>,
}

/// `GET /api/v1/map/state`: retorna el estado eléctrico agregado compacto con caché condicional `ETag`.
///
/// Queda siempre exento del limitador de tasa de escrituras (RF-12) para preservar la lectura
/// del mapa durante apagones masivos.
pub async fn get_map_state_handler(
    State(state): State<AppState>,
    headers: HeaderMap,
    query: Result<Query<MapStateQuery>, QueryRejection>,
) -> Result<Response, ApiError> {
    let Query(params) = query.map_err(|_| {
        ApiError::Domain(DomainError::validation(
            "query",
            "invalid query string parameters",
        ))
    })?;

    let raw_level = params
        .level
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| {
            ApiError::Domain(DomainError::validation(
                "level",
                "level query parameter is required (estado, municipio, parroquia, h3_res7, h3_res8)",
            ))
        })?;

    let output = state
        .map_service
        .get_map_state(raw_level, params.bbox.as_deref())
        .await?;

    let cache_control_value = format!("public, max-age={}", output.cache_max_age_secs);
    let etag_header = HeaderValue::from_str(&output.etag).map_err(|_| ApiError::Internal)?;
    let cache_control_header =
        HeaderValue::from_str(&cache_control_value).map_err(|_| ApiError::Internal)?;

    let matched = headers
        .get_all(IF_NONE_MATCH)
        .iter()
        .filter_map(|value| value.to_str().ok())
        .any(|header_str| InMemoryMapCache::etag_matches(header_str, &output.etag));

    if matched {
        let mut response = Response::new(Body::empty());
        *response.status_mut() = StatusCode::NOT_MODIFIED;
        response.headers_mut().insert(ETAG, etag_header);
        response
            .headers_mut()
            .insert(CACHE_CONTROL, cache_control_header);
        return Ok(response);
    }

    let mut response = Response::new(Body::from(output.body_json.as_ref().to_vec()));
    *response.status_mut() = StatusCode::OK;
    response
        .headers_mut()
        .insert(CONTENT_TYPE, HeaderValue::from_static("application/json"));
    response.headers_mut().insert(ETAG, etag_header);
    response
        .headers_mut()
        .insert(CACHE_CONTROL, cache_control_header);
    Ok(response)
}
