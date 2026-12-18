//! Handlers HTTP para registro comunitario de reportes de caída y restablecimiento eléctrico.
//!
//! Implementa RF-03, RF-04, RF-05, RF-11, RF-12 y RF-16:
//! - Contratos JSON compactos sin coordenadas GPS exactas ni `device_id` crudo en respuestas.
//! - Rate limiting de doble nivel (`device_id_hash` + IP CGNAT) exclusivo para escrituras.
//! - Mapeo estructurado de errores JSON malformados sin filtrar valores sensibles del body.

use std::fmt;
use std::str::FromStr;

use axum::extract::rejection::JsonRejection;
use axum::extract::State;
use axum::Json;
use serde::Deserialize;

use crate::api::error::ApiError;
use crate::api::rate_limit::ClientIp;
use crate::api::AppState;
use crate::application::report_service::{OutageReportResult, RestorationReportResult};
use crate::domain::types::LocationOrigin;
use crate::domain::validation::{
    validate_device_id, RawLocationInput, RawOutageReportInput, RawRestorationReportInput,
};

/// Payload compacto de entrada para `POST /api/v1/reports/outage` (RF-03, RF-04).
#[derive(Deserialize)]
pub struct OutageReportRequest {
    /// Identificador anónimo ASCII imprimible del dispositivo (`16..=128` caracteres).
    pub device_id: String,
    /// Origen de ubicación (`"gps"` o `"manual"`).
    pub origen: String,
    /// Latitud WGS84 (requerida en `gps`, opcional como única referencia en `manual`).
    pub lat: Option<f64>,
    /// Longitud WGS84 (requerida en `gps`, opcional como única referencia en `manual`).
    pub lng: Option<f64>,
    /// Índice H3 Res 8 hexadecimal (solo válido cuando `origen == "manual"`).
    pub h3_index: Option<String>,
    /// Identificador de sector OSM (solo válido cuando `origen == "manual"`).
    pub sector_id: Option<i64>,
    /// Identificador de parroquia oficial HDX/OCHA (solo válido cuando `origen == "manual"`).
    pub parroquia_id: Option<i64>,
    /// Marca temporal ISO-8601 con zona horaria explícita (`Z` o `±HH:MM`).
    pub hora_declarada: Option<String>,
    /// Franja habitual de cortes (`manana`/`mañana`, `tarde`, `noche`, `irregular`).
    pub franja_habitual: Option<String>,
    /// Tiempo estimado de restablecimiento en horas (`[1.0, 24.0]`).
    pub tiempo_estimado_horas: Option<f64>,
}

impl fmt::Debug for OutageReportRequest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        // Redacta device_id y coordenadas GPS para evitar cualquier exposición accidental en trazas.
        f.debug_struct("OutageReportRequest")
            .field("device_id", &"[REDACTED]")
            .field("origen", &self.origen)
            .field("has_coords", &(self.lat.is_some() || self.lng.is_some()))
            .field("has_h3_index", &self.h3_index.is_some())
            .field("has_sector_id", &self.sector_id.is_some())
            .field("has_parroquia_id", &self.parroquia_id.is_some())
            .finish()
    }
}

/// Payload compacto de entrada para `POST /api/v1/reports/restoration` (RF-04, RF-05).
#[derive(Deserialize)]
pub struct RestorationReportRequest {
    /// Identificador anónimo ASCII imprimible del dispositivo (`16..=128` caracteres).
    pub device_id: String,
    /// Origen de ubicación (`"gps"` o `"manual"`).
    pub origen: String,
    /// Latitud WGS84 (requerida en `gps`, opcional como única referencia en `manual`).
    pub lat: Option<f64>,
    /// Longitud WGS84 (requerida en `gps`, opcional como única referencia en `manual`).
    pub lng: Option<f64>,
    /// Índice H3 Res 8 hexadecimal (solo válido cuando `origen == "manual"`).
    pub h3_index: Option<String>,
    /// Identificador de sector OSM (solo válido cuando `origen == "manual"`).
    pub sector_id: Option<i64>,
    /// Identificador de parroquia oficial HDX/OCHA (solo válido cuando `origen == "manual"`).
    pub parroquia_id: Option<i64>,
}

impl fmt::Debug for RestorationReportRequest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("RestorationReportRequest")
            .field("device_id", &"[REDACTED]")
            .field("origen", &self.origen)
            .field("has_coords", &(self.lat.is_some() || self.lng.is_some()))
            .field("has_h3_index", &self.h3_index.is_some())
            .field("has_sector_id", &self.sector_id.is_some())
            .field("has_parroquia_id", &self.parroquia_id.is_some())
            .finish()
    }
}

/// `POST /api/v1/reports/outage`: registra un reporte de caída eléctrica y retorna el estado de la celda.
pub async fn submit_outage_handler(
    State(state): State<AppState>,
    ClientIp(client_ip): ClientIp,
    payload: Result<Json<OutageReportRequest>, JsonRejection>,
) -> Result<Json<OutageReportResult>, ApiError> {
    let Json(req) = match payload {
        Ok(json) => json,
        Err(rejection) => {
            state.write_rate_limiter.check_ip_only(client_ip).await?;
            return Err(ApiError::from_json_rejection(&rejection));
        }
    };

    if let Err(err) = validate_device_id(&req.device_id) {
        state.write_rate_limiter.check_ip_only(client_ip).await?;
        return Err(ApiError::from(err));
    }

    let device_hash = state.device_hasher.hash_device_id(&req.device_id)?;
    state
        .write_rate_limiter
        .check_write(client_ip, device_hash)
        .await?;

    let origen = LocationOrigin::from_str(&req.origen)?;
    let raw = RawOutageReportInput {
        device_id: &req.device_id,
        location: RawLocationInput {
            origen,
            lat: req.lat,
            lng: req.lng,
            h3_index: req.h3_index.as_deref(),
            sector_id: req.sector_id,
            parroquia_id: req.parroquia_id,
        },
        hora_declarada: req.hora_declarada.as_deref(),
        franja_habitual: req.franja_habitual.as_deref(),
        tiempo_estimado_horas: req.tiempo_estimado_horas,
    };

    let result = state.report_service.submit_outage(&raw).await?;
    Ok(Json(result))
}

/// `POST /api/v1/reports/restoration`: registra un reporte de restablecimiento usando exclusivamente la hora del servidor.
pub async fn submit_restoration_handler(
    State(state): State<AppState>,
    ClientIp(client_ip): ClientIp,
    payload: Result<Json<RestorationReportRequest>, JsonRejection>,
) -> Result<Json<RestorationReportResult>, ApiError> {
    let Json(req) = match payload {
        Ok(json) => json,
        Err(rejection) => {
            state.write_rate_limiter.check_ip_only(client_ip).await?;
            return Err(ApiError::from_json_rejection(&rejection));
        }
    };

    if let Err(err) = validate_device_id(&req.device_id) {
        state.write_rate_limiter.check_ip_only(client_ip).await?;
        return Err(ApiError::from(err));
    }

    let device_hash = state.device_hasher.hash_device_id(&req.device_id)?;
    state
        .write_rate_limiter
        .check_write(client_ip, device_hash)
        .await?;

    let origen = LocationOrigin::from_str(&req.origen)?;
    let raw = RawRestorationReportInput {
        device_id: &req.device_id,
        location: RawLocationInput {
            origen,
            lat: req.lat,
            lng: req.lng,
            h3_index: req.h3_index.as_deref(),
            sector_id: req.sector_id,
            parroquia_id: req.parroquia_id,
        },
    };

    let result = state.report_service.submit_restoration(&raw).await?;
    Ok(Json(result))
}
