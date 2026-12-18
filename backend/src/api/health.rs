//! Handler operativo `GET /health` para verificar servidor y conectividad PostGIS (RF-17).

use axum::extract::State;
use axum::http::StatusCode;
use axum::Json;
use serde::{Deserialize, Serialize};

use crate::api::AppState;
use crate::infrastructure::db::check_db_health;

/// Respuesta JSON del endpoint de verificación de salud operativa (`GET /health`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HealthResponse {
    /// Estado general del servicio (`"ok"` o `"degraded"`).
    pub status: String,
    /// Estado de conectividad de PostgreSQL/PostGIS (`"ok"` o `"error"`).
    pub db: String,
}

/// Verifica rápidamente la disponibilidad del servidor y la conexión con PostgreSQL/PostGIS.
///
/// - Retorna `200 OK` `{ "status": "ok", "db": "ok" }` cuando `SELECT 1` responde dentro de 2 s.
/// - Retorna `503 Service Unavailable` `{ "status": "degraded", "db": "error" }` ante error o timeout.
pub async fn health_handler(State(state): State<AppState>) -> (StatusCode, Json<HealthResponse>) {
    match check_db_health(&state.pool).await {
        Ok(()) => (
            StatusCode::OK,
            Json(HealthResponse {
                status: "ok".to_owned(),
                db: "ok".to_owned(),
            }),
        ),
        Err(err) => {
            tracing::warn!(%err, "database health check failed");
            (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(HealthResponse {
                    status: "degraded".to_owned(),
                    db: "error".to_owned(),
                }),
            )
        }
    }
}
