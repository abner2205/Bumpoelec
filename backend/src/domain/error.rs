//! Errores tipados y códigos estables del dominio puro de Bumpoelec.

use thiserror::Error;

/// Código estable para errores de validación de entrada o reglas de dominio.
pub const CODE_VALIDATION_ERROR: &str = "VALIDATION_ERROR";
/// Código estable para ubicaciones fuera del territorio venezolano.
pub const CODE_OUTSIDE_VENEZUELA: &str = "OUTSIDE_VENEZUELA";
/// Código estable para combinaciones inválidas de campos de ubicación según `origen`.
pub const CODE_INVALID_LOCATION_COMBINATION: &str = "INVALID_LOCATION_COMBINATION";
/// Código estable para cooldown de 30 minutos por dispositivo, celda y tipo.
pub const CODE_REPORT_COOLDOWN_ACTIVE: &str = "REPORT_COOLDOWN_ACTIVE";
/// Código estable para recursos territoriales o entidades inexistentes.
pub const CODE_NOT_FOUND: &str = "NOT_FOUND";

/// Errores de negocio y validación del dominio puro (sin dependencias de I/O).
#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum DomainError {
    /// Un campo de entrada incumple una regla de formato, rango o catálogo.
    #[error("validation error on '{field}': {message}")]
    Validation {
        /// Campo o parámetro afectado.
        field: &'static str,
        /// Descripción clara sin exponer datos sensibles del usuario.
        message: String,
    },

    /// Las coordenadas o celda resuelta caen fuera de Venezuela (incluyendo tolerancia costera).
    #[error("location outside Venezuela: {message}")]
    OutsideVenezuela {
        /// Motivo del rechazo geográfico.
        message: String,
    },

    /// La combinación de campos de ubicación no cumple la exclusividad exigida por `origen`.
    #[error("invalid location combination: {message}")]
    InvalidLocationCombination {
        /// Detalle de la regla incumplida.
        message: String,
    },

    /// El dispositivo ya reportó el mismo tipo en la misma celda dentro de la ventana de 30 min.
    #[error(
        "report cooldown active for this cell and type; retry after {cooldown_remaining_seconds}s"
    )]
    ReportCooldownActive {
        /// Segundos restantes hasta poder volver a reportar el mismo tipo en la misma celda.
        cooldown_remaining_seconds: u64,
    },

    /// La entidad territorial o recurso solicitado no existe.
    #[error("{resource} not found: {id}")]
    NotFound {
        /// Tipo de recurso buscado (`sector`, `parroquia`, `municipio`, `estado`).
        resource: &'static str,
        /// Identificador solicitado.
        id: String,
    },
}

impl DomainError {
    /// Construye un error de validación de dominio.
    pub fn validation(field: &'static str, message: impl Into<String>) -> Self {
        Self::Validation {
            field,
            message: message.into(),
        }
    }

    /// Construye un error de ubicación fuera de Venezuela.
    pub fn outside_venezuela(message: impl Into<String>) -> Self {
        Self::OutsideVenezuela {
            message: message.into(),
        }
    }

    /// Construye un error por combinación inválida de campos de ubicación.
    pub fn invalid_location_combination(message: impl Into<String>) -> Self {
        Self::InvalidLocationCombination {
            message: message.into(),
        }
    }

    /// Construye un error de cooldown activo.
    pub fn report_cooldown_active(cooldown_remaining_seconds: u64) -> Self {
        Self::ReportCooldownActive {
            cooldown_remaining_seconds,
        }
    }

    /// Construye un error de recurso inexistente.
    pub fn not_found(resource: &'static str, id: impl Into<String>) -> Self {
        Self::NotFound {
            resource,
            id: id.into(),
        }
    }

    /// Devuelve el código de error estable para respuestas estructuradas de la API.
    pub const fn code(&self) -> &'static str {
        match self {
            Self::Validation { .. } => CODE_VALIDATION_ERROR,
            Self::OutsideVenezuela { .. } => CODE_OUTSIDE_VENEZUELA,
            Self::InvalidLocationCombination { .. } => CODE_INVALID_LOCATION_COMBINATION,
            Self::ReportCooldownActive { .. } => CODE_REPORT_COOLDOWN_ACTIVE,
            Self::NotFound { .. } => CODE_NOT_FOUND,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn domain_error_returns_expected_stable_codes() {
        assert_eq!(
            DomainError::validation("device_id", "too short").code(),
            "VALIDATION_ERROR"
        );
        assert_eq!(
            DomainError::outside_venezuela("outside polygon").code(),
            "OUTSIDE_VENEZUELA"
        );
        assert_eq!(
            DomainError::invalid_location_combination("extra fields").code(),
            "INVALID_LOCATION_COMBINATION"
        );
        assert_eq!(
            DomainError::report_cooldown_active(420).code(),
            "REPORT_COOLDOWN_ACTIVE"
        );
        assert_eq!(
            DomainError::not_found("parroquia", "999").code(),
            "NOT_FOUND"
        );
    }
}
