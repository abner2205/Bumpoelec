//! Handler HTTP desacoplado para la capa referencial OpenInfraMap (`GET /api/v1/map/infrastructure`, RF-14, RF-16).

use axum::body::Body;
use axum::extract::rejection::QueryRejection;
use axum::extract::{Query, State};
use axum::http::header::{CACHE_CONTROL, CONTENT_TYPE, ETAG, IF_NONE_MATCH};
use axum::http::{HeaderMap, HeaderValue, StatusCode};
use axum::response::Response;
use serde::Deserialize;

use crate::api::error::ApiError;
use crate::api::AppState;
use crate::application::ports::ApplicationError;
use crate::domain::error::DomainError;
use crate::infrastructure::cache::InMemoryMapCache;

/// Parámetros de consulta aceptados en `GET /api/v1/map/infrastructure`.
#[derive(Debug, Deserialize)]
pub struct InfrastructureQuery {
    /// Rectángulo WGS84 obligatorio `min_lng,min_lat,max_lng,max_lat` (área <= `BBOX_MAX_AREA_INFRA`).
    pub bbox: Option<String>,
}

/// `GET /api/v1/map/infrastructure`: retorna subestaciones y líneas eléctricas de Venezuela que
/// intersectan el rectángulo indicado, con caché dedicada (`max-age=60`) y `ETag`/`304`.
///
/// Totalmente desacoplado de `/api/v1/map/state` y de `/api/v1/reports/*` (exento de `WriteRateLimiter`):
/// un fallo temporal en esta capa responde `503 SERVICE_UNAVAILABLE` sin impactar reportes ni el mapa eléctrico.
pub async fn get_infrastructure_handler(
    State(state): State<AppState>,
    headers: HeaderMap,
    query: Result<Query<InfrastructureQuery>, QueryRejection>,
) -> Result<Response, ApiError> {
    let Query(params) = query.map_err(|_| {
        ApiError::Domain(DomainError::validation(
            "query",
            "invalid query string parameters",
        ))
    })?;

    let output = state
        .infra_service
        .get_infrastructure(params.bbox.as_deref())
        .await
        .map_err(|err| match err {
            ApplicationError::Storage { context, .. } => {
                tracing::error!(context, "isolated infrastructure reference layer error");
                ApiError::service_unavailable(
                    "electrical infrastructure reference layer is temporarily unavailable",
                )
            }
            other => ApiError::from(other),
        })?;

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
