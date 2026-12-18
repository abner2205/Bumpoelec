//! Mapeo estructurado de errores de dominio e infraestructura hacia respuestas HTTP JSON.

use axum::extract::rejection::JsonRejection;
use axum::http::header::RETRY_AFTER;
use axum::http::{HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::Json;
use serde::Serialize;

use crate::application::ports::ApplicationError;
use crate::domain::error::DomainError;
use crate::infrastructure::crypto::CryptoError;
use crate::infrastructure::db::DbError;

/// Código estable para límite de tasa excedido por dispositivo o IP (`429`).
pub const CODE_RATE_LIMIT_EXCEEDED: &str = "RATE_LIMIT_EXCEEDED";
/// Código estable cuando un servicio dependiente no está disponible (`503`).
pub const CODE_SERVICE_UNAVAILABLE: &str = "SERVICE_UNAVAILABLE";
/// Código estable para errores internos inesperados (`500`).
pub const CODE_INTERNAL_ERROR: &str = "INTERNAL_ERROR";

/// Envoltorio JSON canónico para respuestas de error de la API.
#[derive(Debug, Serialize)]
pub struct ErrorEnvelope {
    /// Detalle estructurado del error.
    pub error: ErrorDetail,
}

/// Detalle estructurado de error sin exposición de datos sensibles ni trazas internas.
#[derive(Debug, Serialize)]
pub struct ErrorDetail {
    /// Código estable legible por máquina.
    pub code: &'static str,
    /// Indica a clientes móviles/cola offline si el error es reintentable automáticamente.
    pub retryable: bool,
    /// Mensaje seguro y descriptivo para diagnóstico del cliente.
    pub message: String,
    /// Segundos restantes de cooldown por celda/tipo (presente solo en `REPORT_COOLDOWN_ACTIVE`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cooldown_remaining_seconds: Option<u64>,
    /// Segundos sugeridos antes de reintentar (presente solo en `RATE_LIMIT_EXCEEDED`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub retry_after_seconds: Option<u64>,
}

/// Error HTTP unificado para handlers `Axum`.
#[derive(Debug)]
pub enum ApiError {
    /// Error tipado originado en las reglas del dominio puro.
    Domain(DomainError),
    /// Exceso de cuota global por `device_id_hash` o IP (`429 Too Many Requests`).
    RateLimitExceeded {
        /// Segundos sugeridos de espera (también publicados en `Retry-After`).
        retry_after_seconds: u64,
        /// Mensaje seguro explicando el límite temporal.
        message: String,
    },
    /// Dependencia externa o base de datos temporalmente no disponible (`503`).
    ServiceUnavailable {
        /// Mensaje genérico de indisponibilidad temporal.
        message: String,
    },
    /// Error interno inesperado (`500`); nunca expone detalles técnicos al cliente.
    Internal,
}

impl ApiError {
    /// Construye un error `429 Too Many Requests` con `Retry-After` garantizado >= 1 s.
    pub fn rate_limit_exceeded(retry_after_seconds: u64, message: impl Into<String>) -> Self {
        Self::RateLimitExceeded {
            retry_after_seconds: retry_after_seconds.max(1),
            message: message.into(),
        }
    }

    /// Construye un error `503 Service Unavailable`.
    pub fn service_unavailable(message: impl Into<String>) -> Self {
        Self::ServiceUnavailable {
            message: message.into(),
        }
    }

    /// Mapea un rechazo del extractor `Json` a un error `400 VALIDATION_ERROR` con mensaje
    /// fijo y seguro, garantizando que jamás se filtren valores sensibles del body enviado.
    pub fn from_json_rejection(rejection: &JsonRejection) -> Self {
        let message = match rejection {
            JsonRejection::MissingJsonContentType(_) => {
                "Content-Type header must be application/json"
            }
            JsonRejection::JsonSyntaxError(_) => "malformed JSON request body",
            JsonRejection::JsonDataError(_) => "invalid JSON payload structure or field types",
            JsonRejection::BytesRejection(_) => "failed to read request body",
            _ => "invalid JSON request body",
        };
        Self::Domain(DomainError::validation("body", message))
    }
}

impl From<DomainError> for ApiError {
    fn from(err: DomainError) -> Self {
        Self::Domain(err)
    }
}

impl From<ApplicationError> for ApiError {
    fn from(err: ApplicationError) -> Self {
        match err {
            ApplicationError::Domain(domain_err) => Self::Domain(domain_err),
            ApplicationError::Crypto(crypto_err) => Self::from(crypto_err),
            ApplicationError::Storage { context, .. } => {
                tracing::error!(context, "application storage error");
                Self::Internal
            }
            ApplicationError::Internal { .. } => {
                tracing::error!("internal application integrity error");
                Self::Internal
            }
        }
    }
}

impl From<DbError> for ApiError {
    fn from(err: DbError) -> Self {
        tracing::error!(error_kind = ?std::mem::discriminant(&err), "database infrastructure error");
        Self::Internal
    }
}

impl From<CryptoError> for ApiError {
    fn from(_err: CryptoError) -> Self {
        tracing::error!("cryptographic hashing error");
        Self::Internal
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        match self {
            Self::Domain(err) => match &err {
                DomainError::Validation { .. }
                | DomainError::OutsideVenezuela { .. }
                | DomainError::InvalidLocationCombination { .. } => {
                    let body = ErrorEnvelope {
                        error: ErrorDetail {
                            code: err.code(),
                            retryable: false,
                            message: err.to_string(),
                            cooldown_remaining_seconds: None,
                            retry_after_seconds: None,
                        },
                    };
                    (StatusCode::BAD_REQUEST, Json(body)).into_response()
                }
                DomainError::ReportCooldownActive {
                    cooldown_remaining_seconds,
                } => {
                    let body = ErrorEnvelope {
                        error: ErrorDetail {
                            code: err.code(),
                            retryable: false,
                            message: err.to_string(),
                            cooldown_remaining_seconds: Some((*cooldown_remaining_seconds).max(1)),
                            retry_after_seconds: None,
                        },
                    };
                    (StatusCode::CONFLICT, Json(body)).into_response()
                }
                DomainError::NotFound { .. } => {
                    let body = ErrorEnvelope {
                        error: ErrorDetail {
                            code: err.code(),
                            retryable: false,
                            message: err.to_string(),
                            cooldown_remaining_seconds: None,
                            retry_after_seconds: None,
                        },
                    };
                    (StatusCode::NOT_FOUND, Json(body)).into_response()
                }
            },
            Self::RateLimitExceeded {
                retry_after_seconds,
                message,
            } => {
                let wait_secs = retry_after_seconds.max(1);
                let body = ErrorEnvelope {
                    error: ErrorDetail {
                        code: CODE_RATE_LIMIT_EXCEEDED,
                        retryable: true,
                        message,
                        cooldown_remaining_seconds: None,
                        retry_after_seconds: Some(wait_secs),
                    },
                };
                let mut response = (StatusCode::TOO_MANY_REQUESTS, Json(body)).into_response();
                response
                    .headers_mut()
                    .insert(RETRY_AFTER, HeaderValue::from(wait_secs));
                response
            }
            Self::ServiceUnavailable { message } => {
                let body = ErrorEnvelope {
                    error: ErrorDetail {
                        code: CODE_SERVICE_UNAVAILABLE,
                        retryable: true,
                        message,
                        cooldown_remaining_seconds: None,
                        retry_after_seconds: None,
                    },
                };
                (StatusCode::SERVICE_UNAVAILABLE, Json(body)).into_response()
            }
            Self::Internal => {
                let body = ErrorEnvelope {
                    error: ErrorDetail {
                        code: CODE_INTERNAL_ERROR,
                        retryable: true,
                        message: "internal server error".to_owned(),
                        cooldown_remaining_seconds: None,
                        retry_after_seconds: None,
                    },
                };
                (StatusCode::INTERNAL_SERVER_ERROR, Json(body)).into_response()
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use http_body_util::BodyExt;
    use serde_json::Value;

    async fn response_json(response: Response) -> (StatusCode, axum::http::HeaderMap, Value) {
        let status = response.status();
        let headers = response.headers().clone();
        let bytes = response
            .into_body()
            .collect()
            .await
            .expect("body collects")
            .to_bytes();
        let json: Value = serde_json::from_slice(&bytes).expect("valid JSON error body");
        (status, headers, json)
    }

    #[tokio::test]
    async fn maps_domain_validation_and_geographic_errors_to_400() {
        let cases = [
            (
                DomainError::validation("tiempo_estimado_horas", "out of range"),
                "VALIDATION_ERROR",
            ),
            (
                DomainError::outside_venezuela("point outside national boundaries"),
                "OUTSIDE_VENEZUELA",
            ),
            (
                DomainError::invalid_location_combination("gps cannot include sector_id"),
                "INVALID_LOCATION_COMBINATION",
            ),
        ];

        for (domain_err, expected_code) in cases {
            let (status, headers, json) =
                response_json(ApiError::from(domain_err).into_response()).await;
            assert_eq!(status, StatusCode::BAD_REQUEST);
            assert!(!headers.contains_key(RETRY_AFTER));
            assert_eq!(json["error"]["code"], expected_code);
            assert_eq!(json["error"]["retryable"], false);
            assert!(json["error"]["message"].as_str().is_some());
        }
    }

    #[tokio::test]
    async fn maps_cooldown_to_409_non_retryable_without_retry_after_header() {
        let response = ApiError::from(DomainError::report_cooldown_active(615)).into_response();
        let (status, headers, json) = response_json(response).await;

        assert_eq!(status, StatusCode::CONFLICT);
        assert!(!headers.contains_key(RETRY_AFTER));
        assert_eq!(json["error"]["code"], "REPORT_COOLDOWN_ACTIVE");
        assert_eq!(json["error"]["retryable"], false);
        assert_eq!(json["error"]["cooldown_remaining_seconds"], 615);
        assert!(json["error"].get("retry_after_seconds").is_none());
    }

    #[tokio::test]
    async fn maps_rate_limit_to_429_retryable_with_retry_after_header() {
        let response = ApiError::rate_limit_exceeded(45, "too many write requests").into_response();
        let (status, headers, json) = response_json(response).await;

        assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);
        assert_eq!(
            headers.get(RETRY_AFTER).and_then(|v| v.to_str().ok()),
            Some("45")
        );
        assert_eq!(json["error"]["code"], "RATE_LIMIT_EXCEEDED");
        assert_eq!(json["error"]["retryable"], true);
        assert_eq!(json["error"]["retry_after_seconds"], 45);
        assert!(json["error"].get("cooldown_remaining_seconds").is_none());
    }

    #[tokio::test]
    async fn maps_not_found_and_internal_errors_without_leaking_internals() {
        let (status_nf, _, json_nf) =
            response_json(ApiError::from(DomainError::not_found("sector", "42")).into_response())
                .await;
        assert_eq!(status_nf, StatusCode::NOT_FOUND);
        assert_eq!(json_nf["error"]["code"], "NOT_FOUND");
        assert_eq!(json_nf["error"]["retryable"], false);

        let db_err = DbError::HealthCheckTimeout { timeout_secs: 2 };
        let (status_int, _, json_int) = response_json(ApiError::from(db_err).into_response()).await;
        assert_eq!(status_int, StatusCode::INTERNAL_SERVER_ERROR);
        assert_eq!(json_int["error"]["code"], "INTERNAL_ERROR");
        assert_eq!(json_int["error"]["message"], "internal server error");
    }
}
