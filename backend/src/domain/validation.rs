//! Reglas puras de validación para reportes, ubicaciones, marcas temporales y bounding boxes.

use std::str::FromStr;

use chrono::{DateTime, Duration, Utc};

use crate::domain::error::DomainError;
use crate::domain::types::{
    BboxLimits, BboxScope, BoundingBox, FranjaHabitual, GeoPoint, H3IndexRes8, LocationInput,
    LocationOrigin, MapLevel,
};

/// Longitud mínima permitida para `device_id`.
pub const MIN_DEVICE_ID_LEN: usize = 16;
/// Longitud máxima permitida para `device_id`.
pub const MAX_DEVICE_ID_LEN: usize = 128;
/// Tolerancia máxima de reloj adelantado del cliente (5 minutos).
pub const MAX_FUTURE_CLOCK_SKEW_SECS: i64 = 5 * 60;
/// Antigüedad máxima exclusiva permitida para una hora declarada de caída (12 horas).
pub const MAX_OUTAGE_AGE_SECS: i64 = 12 * 60 * 60;
/// Mínimo permitido para `tiempo_estimado_horas`.
pub const MIN_ESTIMATED_HOURS: f64 = 1.0;
/// Máximo permitido para `tiempo_estimado_horas`.
pub const MAX_ESTIMATED_HOURS: f64 = 24.0;

/// Entrada cruda de campos de ubicación recibida desde la capa HTTP o de aplicación.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct RawLocationInput<'a> {
    /// Origen de la ubicación (`gps` o `manual`).
    pub origen: LocationOrigin,
    /// Latitud opcional WGS84.
    pub lat: Option<f64>,
    /// Longitud opcional WGS84.
    pub lng: Option<f64>,
    /// Índice H3 Res 8 hexadecimal opcional (solo válido en `manual`).
    pub h3_index: Option<&'a str>,
    /// ID de sector OSM opcional (solo válido en `manual`).
    pub sector_id: Option<i64>,
    /// ID de parroquia HDX/OCHA opcional (solo válido en `manual`).
    pub parroquia_id: Option<i64>,
}

/// Entrada cruda de un reporte de caída eléctrica (RF-03, RF-04).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct RawOutageReportInput<'a> {
    /// Identificador anónimo del dispositivo antes de hashear.
    pub device_id: &'a str,
    /// Campos crudos de ubicación.
    pub location: RawLocationInput<'a>,
    /// Marca ISO-8601 opcional con zona horaria explícita.
    pub hora_declarada: Option<&'a str>,
    /// Token opcional de franja habitual (`manana`/`mañana`, `tarde`, `noche`, `irregular`).
    pub franja_habitual: Option<&'a str>,
    /// Tiempo estimado opcional en horas dentro de `[1.0, 24.0]`.
    pub tiempo_estimado_horas: Option<f64>,
}

/// Reporte de caída ya validado y normalizado en el dominio puro.
#[derive(Debug, Clone, PartialEq)]
pub struct ValidatedOutageReport {
    /// Identificador anónimo validado (listo para HMAC-SHA256 en infraestructura).
    pub device_id: String,
    /// Ubicación validada y discriminada.
    pub location: LocationInput,
    /// Marca temporal efectiva del corte en UTC (normalizada a `server_now` si omitida o `<= 5 min` adelantada).
    pub hora_declarada_at: DateTime<Utc>,
    /// Franja habitual normalizada en formato canónico ASCII.
    pub franja_habitual: Option<FranjaHabitual>,
    /// Tiempo estimado de restablecimiento en horas, finito dentro de `[1.0, 24.0]`.
    pub tiempo_estimado_horas: Option<f64>,
}

/// Entrada cruda de un reporte de restablecimiento eléctrico (RF-05).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct RawRestorationReportInput<'a> {
    /// Identificador anónimo del dispositivo antes de hashear.
    pub device_id: &'a str,
    /// Campos crudos de ubicación.
    pub location: RawLocationInput<'a>,
}

/// Reporte de restablecimiento validado en el dominio puro.
#[derive(Debug, Clone, PartialEq)]
pub struct ValidatedRestorationReport {
    /// Identificador anónimo validado (listo para HMAC-SHA256 en infraestructura).
    pub device_id: String,
    /// Ubicación validada y discriminada.
    pub location: LocationInput,
    /// Instante de recepción asignado exclusivamente por el servidor (RF-05).
    pub hora_recibida_at: DateTime<Utc>,
}

/// Valida que `device_id` tenga entre 16 y 128 caracteres ASCII imprimibles sin espacios ni control (`0x21..=0x7E`).
pub fn validate_device_id(device_id: &str) -> Result<&str, DomainError> {
    let len = device_id.len();
    if !(MIN_DEVICE_ID_LEN..=MAX_DEVICE_ID_LEN).contains(&len) {
        return Err(DomainError::validation(
            "device_id",
            "device_id must be between 16 and 128 printable ASCII characters",
        ));
    }

    if !device_id.bytes().all(|b| b.is_ascii_graphic()) {
        return Err(DomainError::validation(
            "device_id",
            "device_id must contain only printable ASCII characters without spaces or control chars",
        ));
    }

    Ok(device_id)
}

/// Parsea y valida `hora_declarada` de un reporte de caída (RF-04):
/// - Si se omite (`None`), retorna `server_now`.
/// - Exige formato ISO-8601/RFC-3339 con zona horaria explícita (`Z` o `±HH:MM`).
/// - Si tiene adelanto `<= 5 min` respecto a `server_now`, normaliza a `server_now`.
/// - Si tiene adelanto `> 5 min`, rechaza con `VALIDATION_ERROR`.
/// - Si tiene antigüedad `>= 12 h` respecto a `server_now`, rechaza con `VALIDATION_ERROR`.
pub fn parse_and_validate_outage_time(
    hora_declarada: Option<&str>,
    server_now: DateTime<Utc>,
) -> Result<DateTime<Utc>, DomainError> {
    let Some(raw) = hora_declarada else {
        return Ok(server_now);
    };

    let parsed = DateTime::parse_from_rfc3339(raw).map_err(|_| {
        DomainError::validation(
            "hora_declarada",
            "hora_declarada must be an ISO-8601 timestamp with explicit timezone (e.g. Z or -04:00)",
        )
    })?;

    let declared_utc = parsed.with_timezone(&Utc);
    let max_skew = Duration::seconds(MAX_FUTURE_CLOCK_SKEW_SECS);
    let max_age = Duration::seconds(MAX_OUTAGE_AGE_SECS);

    let future_skew = declared_utc.signed_duration_since(server_now);
    if future_skew > max_skew {
        return Err(DomainError::validation(
            "hora_declarada",
            "hora_declarada cannot be more than 5 minutes in the future",
        ));
    }
    if future_skew > Duration::zero() {
        return Ok(server_now);
    }

    let age = server_now.signed_duration_since(declared_utc);
    if age >= max_age {
        return Err(DomainError::validation(
            "hora_declarada",
            "hora_declarada must be strictly less than 12 hours in the past",
        ));
    }

    Ok(declared_utc)
}

/// Valida `tiempo_estimado_horas`: opcional; si está presente, debe ser finito y en `[1.0, 24.0]`.
pub fn validate_estimated_hours(hours: Option<f64>) -> Result<Option<f64>, DomainError> {
    let Some(value) = hours else {
        return Ok(None);
    };

    if !value.is_finite() || !(MIN_ESTIMATED_HOURS..=MAX_ESTIMATED_HOURS).contains(&value) {
        return Err(DomainError::validation(
            "tiempo_estimado_horas",
            "tiempo_estimado_horas must be a finite number between 1 and 24",
        ));
    }

    Ok(Some(value))
}

/// Valida y normaliza el token opcional de `franja_habitual` (`mañana` → `manana`).
pub fn validate_franja_habitual(raw: Option<&str>) -> Result<Option<FranjaHabitual>, DomainError> {
    raw.map(FranjaHabitual::parse).transpose()
}

/// Valida la exclusividad estricta y validez de dominio de los campos de ubicación (RF-03, RF-04).
///
/// - Si `origen == gps`: exige `(lat, lng)` finitos dentro de WGS84 y rechaza con
///   `INVALID_LOCATION_COMBINATION` cualquier campo manual adicional (`h3_index`, `sector_id`, `parroquia_id`).
/// - Si `origen == manual`: exige exactamente una referencia válida entre `(lat, lng)`,
///   `h3_index` Res 8, `sector_id > 0` o `parroquia_id > 0`.
pub fn validate_location_input(raw: &RawLocationInput<'_>) -> Result<LocationInput, DomainError> {
    match raw.origen {
        LocationOrigin::Gps => {
            if raw.h3_index.is_some() || raw.sector_id.is_some() || raw.parroquia_id.is_some() {
                return Err(DomainError::invalid_location_combination(
                    "gps origin must not include h3_index, sector_id, or parroquia_id",
                ));
            }

            let (Some(lat), Some(lng)) = (raw.lat, raw.lng) else {
                return Err(DomainError::invalid_location_combination(
                    "gps origin requires both lat and lng",
                ));
            };

            let point = GeoPoint::new(lat, lng)?;
            Ok(LocationInput::GpsCoords(point))
        }
        LocationOrigin::Manual => {
            if raw.lat.is_some() != raw.lng.is_some() {
                return Err(DomainError::invalid_location_combination(
                    "manual coordinates require both lat and lng together",
                ));
            }

            let has_coords = raw.lat.is_some() && raw.lng.is_some();
            let has_h3 = raw.h3_index.is_some();
            let has_sector = raw.sector_id.is_some();
            let has_parroquia = raw.parroquia_id.is_some();

            let provided_count = usize::from(has_coords)
                + usize::from(has_h3)
                + usize::from(has_sector)
                + usize::from(has_parroquia);

            if provided_count != 1 {
                return Err(DomainError::invalid_location_combination(
                    "manual origin requires exactly one reference among (lat, lng), h3_index, sector_id, or parroquia_id",
                ));
            }

            if let (Some(lat), Some(lng)) = (raw.lat, raw.lng) {
                let point = GeoPoint::new(lat, lng)?;
                return Ok(LocationInput::ManualCoords(point));
            }

            if let Some(h3_raw) = raw.h3_index {
                let h3 = H3IndexRes8::from_str(h3_raw)?;
                return Ok(LocationInput::ManualH3(h3));
            }

            if let Some(sector_id) = raw.sector_id {
                if sector_id <= 0 {
                    return Err(DomainError::validation(
                        "sector_id",
                        "sector_id must be a positive integer",
                    ));
                }
                return Ok(LocationInput::ManualSector(sector_id));
            }

            if let Some(parroquia_id) = raw.parroquia_id {
                if parroquia_id <= 0 {
                    return Err(DomainError::validation(
                        "parroquia_id",
                        "parroquia_id must be a positive integer",
                    ));
                }
                return Ok(LocationInput::ManualParroquia(parroquia_id));
            }

            Err(DomainError::invalid_location_combination(
                "manual origin requires a valid location reference",
            ))
        }
    }
}

/// Valida un *bounding box* WGS84 y aplica el tope máximo de área según el ámbito (RF-13, RF-14).
pub fn validate_bbox(
    bbox: BoundingBox,
    scope: BboxScope,
    limits: &BboxLimits,
) -> Result<BoundingBox, DomainError> {
    if !bbox.min_lng.is_finite()
        || !bbox.min_lat.is_finite()
        || !bbox.max_lng.is_finite()
        || !bbox.max_lat.is_finite()
    {
        return Err(DomainError::validation(
            "bbox",
            "bbox coordinates must be finite numbers",
        ));
    }

    if !(-180.0..=180.0).contains(&bbox.min_lng) || !(-180.0..=180.0).contains(&bbox.max_lng) {
        return Err(DomainError::validation(
            "bbox",
            "bbox longitude values must be within [-180, 180]",
        ));
    }

    if !(-90.0..=90.0).contains(&bbox.min_lat) || !(-90.0..=90.0).contains(&bbox.max_lat) {
        return Err(DomainError::validation(
            "bbox",
            "bbox latitude values must be within [-90, 90]",
        ));
    }

    if bbox.min_lng >= bbox.max_lng || bbox.min_lat >= bbox.max_lat {
        return Err(DomainError::validation(
            "bbox",
            "bbox must satisfy min_lng < max_lng and min_lat < max_lat",
        ));
    }

    let area = bbox.area_deg_sq();
    if !area.is_finite() || area <= 0.0 {
        return Err(DomainError::validation(
            "bbox",
            "bbox must have a positive finite area",
        ));
    }

    let max_area = match scope {
        BboxScope::MapLevel(MapLevel::Estado | MapLevel::Municipio | MapLevel::Parroquia) => None,
        BboxScope::MapLevel(MapLevel::H3Res8) => Some(limits.max_area_h3_res8),
        BboxScope::MapLevel(MapLevel::H3Res7) => Some(limits.max_area_h3_res7),
        BboxScope::Infrastructure => Some(limits.max_area_infrastructure),
    };

    if let Some(limit) = max_area {
        if area > limit {
            return Err(DomainError::validation(
                "bbox",
                format!("bbox area exceeds maximum allowed limit of {limit} deg^2"),
            ));
        }
    }

    Ok(bbox)
}

/// Valida de forma integral un reporte ciudadano de caída eléctrica (RF-03, RF-04).
pub fn validate_outage_input(
    raw: &RawOutageReportInput<'_>,
    server_now: DateTime<Utc>,
) -> Result<ValidatedOutageReport, DomainError> {
    let device_id = validate_device_id(raw.device_id)?.to_owned();
    let location = validate_location_input(&raw.location)?;
    let hora_declarada_at = parse_and_validate_outage_time(raw.hora_declarada, server_now)?;
    let franja_habitual = validate_franja_habitual(raw.franja_habitual)?;
    let tiempo_estimado_horas = validate_estimated_hours(raw.tiempo_estimado_horas)?;

    Ok(ValidatedOutageReport {
        device_id,
        location,
        hora_declarada_at,
        franja_habitual,
        tiempo_estimado_horas,
    })
}

/// Valida de forma integral un reporte ciudadano de restablecimiento eléctrico (RF-04, RF-05).
pub fn validate_restoration_input(
    raw: &RawRestorationReportInput<'_>,
    server_now: DateTime<Utc>,
) -> Result<ValidatedRestorationReport, DomainError> {
    let device_id = validate_device_id(raw.device_id)?.to_owned();
    let location = validate_location_input(&raw.location)?;

    Ok(ValidatedRestorationReport {
        device_id,
        location,
        hora_recibida_at: server_now,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::error::{CODE_INVALID_LOCATION_COMBINATION, CODE_VALIDATION_ERROR};
    use chrono::TimeZone;

    fn sample_now() -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 6, 15, 16, 0, 0)
            .single()
            .expect("valid timestamp")
    }

    fn valid_res8_hex() -> String {
        let p = GeoPoint::new(10.4806, -66.9036).expect("valid Caracas coords");
        H3IndexRes8::from_point(p).expect("res8").to_string()
    }

    fn valid_res7_hex() -> String {
        let p = GeoPoint::new(10.4806, -66.9036).expect("valid Caracas coords");
        H3IndexRes8::from_point(p)
            .expect("res8")
            .parent_res7()
            .expect("res7")
            .to_string()
    }

    #[test]
    fn device_id_enforces_length_boundaries_and_printable_ascii() {
        let len_15 = "a".repeat(15);
        let len_16 = "a".repeat(16);
        let len_128 = "Z".repeat(128);
        let len_129 = "Z".repeat(129);

        assert_eq!(
            validate_device_id(&len_15).unwrap_err().code(),
            CODE_VALIDATION_ERROR
        );
        assert_eq!(validate_device_id(&len_16), Ok(len_16.as_str()));
        assert_eq!(validate_device_id(&len_128), Ok(len_128.as_str()));
        assert_eq!(
            validate_device_id(&len_129).unwrap_err().code(),
            CODE_VALIDATION_ERROR
        );

        // Printable ASCII punctuation is accepted.
        assert!(validate_device_id("dev_01-ABC.xyz~99!").is_ok());

        // Non-ASCII, whitespace, and control characters must be rejected.
        assert!(validate_device_id("dispositivo-ñ-123456").is_err());
        assert!(validate_device_id("device-emoji-⚡-12345").is_err());
        assert!(validate_device_id("                ").is_err());
        assert!(validate_device_id("device with spaces 123").is_err());
        assert!(validate_device_id("device\nid_123456789").is_err());
        assert!(validate_device_id("device\tid_123456789").is_err());
        assert!(validate_device_id("device\x7fid_123456789").is_err());
    }

    #[test]
    fn outage_time_handles_none_timezone_future_skew_and_12h_age_limits() {
        let now = sample_now(); // 2026-06-15T16:00:00Z

        // None -> server_now.
        assert_eq!(parse_and_validate_outage_time(None, now), Ok(now));

        // Explicit Z and -04:00 (VET) accepted.
        assert_eq!(
            parse_and_validate_outage_time(Some("2026-06-15T16:00:00Z"), now),
            Ok(now)
        );
        assert_eq!(
            parse_and_validate_outage_time(Some("2026-06-15T11:30:00-04:00"), now),
            Ok(Utc
                .with_ymd_and_hms(2026, 6, 15, 15, 30, 0)
                .single()
                .expect("valid"))
        );

        // Missing timezone rejected.
        assert_eq!(
            parse_and_validate_outage_time(Some("2026-06-15T15:00:00"), now)
                .unwrap_err()
                .code(),
            CODE_VALIDATION_ERROR
        );
        assert!(parse_and_validate_outage_time(Some("not-a-timestamp"), now).is_err());
        assert!(parse_and_validate_outage_time(Some(""), now).is_err());

        // Future skew <= 5 min normalized to server_now.
        assert_eq!(
            parse_and_validate_outage_time(Some("2026-06-15T16:04:59Z"), now),
            Ok(now)
        );
        assert_eq!(
            parse_and_validate_outage_time(Some("2026-06-15T16:05:00Z"), now),
            Ok(now)
        );

        // Future skew > 5 min rejected (including 1ms beyond 5m).
        assert_eq!(
            parse_and_validate_outage_time(Some("2026-06-15T16:05:00.001Z"), now)
                .unwrap_err()
                .code(),
            CODE_VALIDATION_ERROR
        );
        assert_eq!(
            parse_and_validate_outage_time(Some("2026-06-15T16:05:01Z"), now)
                .unwrap_err()
                .code(),
            CODE_VALIDATION_ERROR
        );

        // Positive timezone offset (+02:00) normalized accurately to UTC.
        assert_eq!(
            parse_and_validate_outage_time(Some("2026-06-15T17:30:00+02:00"), now),
            Ok(Utc
                .with_ymd_and_hms(2026, 6, 15, 15, 30, 0)
                .single()
                .expect("valid"))
        );

        // Past age < 12h accepted (11h59m and 11h59m59s).
        let eleven_59 = Utc
            .with_ymd_and_hms(2026, 6, 15, 4, 1, 0)
            .single()
            .expect("valid");
        assert_eq!(
            parse_and_validate_outage_time(Some("2026-06-15T04:01:00Z"), now),
            Ok(eleven_59)
        );
        let eleven_59_59 = Utc
            .with_ymd_and_hms(2026, 6, 15, 4, 0, 1)
            .single()
            .expect("valid");
        assert_eq!(
            parse_and_validate_outage_time(Some("2026-06-15T00:00:01-04:00"), now),
            Ok(eleven_59_59)
        );

        // Past age >= 12h rejected (exact 12h00m00s and older).
        assert_eq!(
            parse_and_validate_outage_time(Some("2026-06-15T04:00:00Z"), now)
                .unwrap_err()
                .code(),
            CODE_VALIDATION_ERROR
        );
        assert_eq!(
            parse_and_validate_outage_time(Some("2026-06-15T03:59:59Z"), now)
                .unwrap_err()
                .code(),
            CODE_VALIDATION_ERROR
        );
    }

    #[test]
    fn estimated_hours_validates_bounds_and_finiteness() {
        assert_eq!(validate_estimated_hours(None), Ok(None));
        assert_eq!(validate_estimated_hours(Some(1.0)), Ok(Some(1.0)));
        assert_eq!(validate_estimated_hours(Some(4.5)), Ok(Some(4.5)));
        assert_eq!(validate_estimated_hours(Some(24.0)), Ok(Some(24.0)));

        for invalid in [
            0.99,
            0.0,
            -2.0,
            24.01,
            f64::NAN,
            f64::INFINITY,
            f64::NEG_INFINITY,
        ] {
            assert_eq!(
                validate_estimated_hours(Some(invalid)).unwrap_err().code(),
                CODE_VALIDATION_ERROR
            );
        }
    }

    #[test]
    fn location_input_enforces_strict_gps_exclusivity() {
        let valid_gps = RawLocationInput {
            origen: LocationOrigin::Gps,
            lat: Some(10.4806),
            lng: Some(-66.9036),
            h3_index: None,
            sector_id: None,
            parroquia_id: None,
        };
        assert_eq!(
            validate_location_input(&valid_gps),
            Ok(LocationInput::GpsCoords(GeoPoint {
                lat: 10.4806,
                lng: -66.9036,
            }))
        );

        let h3_hex = valid_res8_hex();

        // GPS with any extra manual field must fail with INVALID_LOCATION_COMBINATION.
        let gps_plus_h3 = RawLocationInput {
            h3_index: Some(&h3_hex),
            ..valid_gps
        };
        assert_eq!(
            validate_location_input(&gps_plus_h3).unwrap_err().code(),
            CODE_INVALID_LOCATION_COMBINATION
        );

        let gps_plus_sector = RawLocationInput {
            sector_id: Some(10),
            ..valid_gps
        };
        assert_eq!(
            validate_location_input(&gps_plus_sector)
                .unwrap_err()
                .code(),
            CODE_INVALID_LOCATION_COMBINATION
        );

        let gps_plus_parroquia = RawLocationInput {
            parroquia_id: Some(5),
            ..valid_gps
        };
        assert_eq!(
            validate_location_input(&gps_plus_parroquia)
                .unwrap_err()
                .code(),
            CODE_INVALID_LOCATION_COMBINATION
        );

        // GPS missing coordinates fails.
        let gps_no_coords = RawLocationInput {
            lat: None,
            lng: None,
            ..valid_gps
        };
        assert_eq!(
            validate_location_input(&gps_no_coords).unwrap_err().code(),
            CODE_INVALID_LOCATION_COMBINATION
        );

        // GPS with invalid WGS84 coordinate fails with VALIDATION_ERROR.
        let gps_bad_lat = RawLocationInput {
            lat: Some(95.0),
            ..valid_gps
        };
        assert_eq!(
            validate_location_input(&gps_bad_lat).unwrap_err().code(),
            CODE_VALIDATION_ERROR
        );
    }

    #[test]
    fn location_input_enforces_manual_single_reference_rule() {
        let base = RawLocationInput {
            origen: LocationOrigin::Manual,
            lat: None,
            lng: None,
            h3_index: None,
            sector_id: None,
            parroquia_id: None,
        };
        let res8_hex = valid_res8_hex();
        let res7_hex = valid_res7_hex();

        // 0 references -> rejected.
        assert_eq!(
            validate_location_input(&base).unwrap_err().code(),
            CODE_INVALID_LOCATION_COMBINATION
        );

        // Partial coords -> rejected.
        assert_eq!(
            validate_location_input(&RawLocationInput {
                lat: Some(10.5),
                ..base
            })
            .unwrap_err()
            .code(),
            CODE_INVALID_LOCATION_COMBINATION
        );

        // 2 references -> rejected.
        assert_eq!(
            validate_location_input(&RawLocationInput {
                lat: Some(10.5),
                lng: Some(-66.9),
                h3_index: Some(&res8_hex),
                ..base
            })
            .unwrap_err()
            .code(),
            CODE_INVALID_LOCATION_COMBINATION
        );
        assert_eq!(
            validate_location_input(&RawLocationInput {
                sector_id: Some(1),
                parroquia_id: Some(2),
                ..base
            })
            .unwrap_err()
            .code(),
            CODE_INVALID_LOCATION_COMBINATION
        );

        // Exactly 1 valid reference -> accepted for all 4 kinds.
        assert_eq!(
            validate_location_input(&RawLocationInput {
                lat: Some(10.4806),
                lng: Some(-66.9036),
                ..base
            }),
            Ok(LocationInput::ManualCoords(GeoPoint {
                lat: 10.4806,
                lng: -66.9036,
            }))
        );
        assert!(matches!(
            validate_location_input(&RawLocationInput {
                h3_index: Some(&res8_hex),
                ..base
            }),
            Ok(LocationInput::ManualH3(_))
        ));
        assert_eq!(
            validate_location_input(&RawLocationInput {
                sector_id: Some(42),
                ..base
            }),
            Ok(LocationInput::ManualSector(42))
        );
        assert_eq!(
            validate_location_input(&RawLocationInput {
                parroquia_id: Some(7),
                ..base
            }),
            Ok(LocationInput::ManualParroquia(7))
        );

        // Invalid single reference values -> VALIDATION_ERROR.
        assert_eq!(
            validate_location_input(&RawLocationInput {
                h3_index: Some(&res7_hex),
                ..base
            })
            .unwrap_err()
            .code(),
            CODE_VALIDATION_ERROR
        );
        assert_eq!(
            validate_location_input(&RawLocationInput {
                sector_id: Some(0),
                ..base
            })
            .unwrap_err()
            .code(),
            CODE_VALIDATION_ERROR
        );
        assert_eq!(
            validate_location_input(&RawLocationInput {
                parroquia_id: Some(-3),
                ..base
            })
            .unwrap_err()
            .code(),
            CODE_VALIDATION_ERROR
        );
    }

    #[test]
    fn bbox_validation_checks_wgs84_order_finiteness_and_area_limits() {
        let limits = BboxLimits::default();

        // Exact 0.5 deg^2 passes for H3Res8; slightly above fails.
        let exact_res8 = BoundingBox {
            min_lng: -67.0,
            min_lat: 10.0,
            max_lng: -66.0,
            max_lat: 10.5,
        };
        assert!(validate_bbox(exact_res8, BboxScope::MapLevel(MapLevel::H3Res8), &limits).is_ok());

        let too_large_res8 = BoundingBox {
            min_lng: -67.0,
            min_lat: 10.0,
            max_lng: -66.0,
            max_lat: 10.51,
        };
        assert_eq!(
            validate_bbox(
                too_large_res8,
                BboxScope::MapLevel(MapLevel::H3Res8),
                &limits
            )
            .unwrap_err()
            .code(),
            CODE_VALIDATION_ERROR
        );

        // Exact 12.0 deg^2 passes for H3Res7; above fails.
        let exact_res7 = BoundingBox {
            min_lng: -68.0,
            min_lat: 8.0,
            max_lng: -64.0,
            max_lat: 11.0,
        };
        assert!(validate_bbox(exact_res7, BboxScope::MapLevel(MapLevel::H3Res7), &limits).is_ok());
        let too_large_res7 = BoundingBox {
            max_lat: 11.01,
            ..exact_res7
        };
        assert!(validate_bbox(
            too_large_res7,
            BboxScope::MapLevel(MapLevel::H3Res7),
            &limits
        )
        .is_err());

        // Exact 4.0 deg^2 passes for Infrastructure; above fails.
        let exact_infra = BoundingBox {
            min_lng: -68.0,
            min_lat: 9.0,
            max_lng: -66.0,
            max_lat: 11.0,
        };
        assert!(validate_bbox(exact_infra, BboxScope::Infrastructure, &limits).is_ok());
        let too_large_infra = BoundingBox {
            max_lat: 11.01,
            ..exact_infra
        };
        assert!(validate_bbox(too_large_infra, BboxScope::Infrastructure, &limits).is_err());

        // Administrative levels have no area limit (full Venezuela or global WGS84).
        let huge_bbox = BoundingBox {
            min_lng: -74.0,
            min_lat: 0.5,
            max_lng: -59.0,
            max_lat: 13.0,
        };
        for level in [MapLevel::Estado, MapLevel::Municipio, MapLevel::Parroquia] {
            assert!(validate_bbox(huge_bbox, BboxScope::MapLevel(level), &limits).is_ok());
        }

        // Inverted, degenerate, out-of-WGS84, and non-finite boxes fail.
        let invalid_boxes = [
            BoundingBox {
                min_lng: -66.0,
                min_lat: 10.0,
                max_lng: -67.0,
                max_lat: 10.5,
            },
            BoundingBox {
                min_lng: -67.0,
                min_lat: 10.5,
                max_lng: -66.0,
                max_lat: 10.5,
            },
            BoundingBox {
                min_lng: -181.0,
                min_lat: 10.0,
                max_lng: -180.5,
                max_lat: 10.2,
            },
            BoundingBox {
                min_lng: -67.0,
                min_lat: 89.8,
                max_lng: -66.8,
                max_lat: 90.1,
            },
            BoundingBox {
                min_lng: f64::NAN,
                min_lat: 10.0,
                max_lng: -66.5,
                max_lat: 10.2,
            },
            BoundingBox {
                min_lng: -67.0,
                min_lat: 10.0,
                max_lng: f64::INFINITY,
                max_lat: 10.2,
            },
        ];
        for bad in invalid_boxes {
            assert_eq!(
                validate_bbox(bad, BboxScope::MapLevel(MapLevel::Estado), &limits)
                    .unwrap_err()
                    .code(),
                CODE_VALIDATION_ERROR
            );
        }

        // CSV with NaN/inf parsed then rejected by validate_bbox.
        let nan_csv = BoundingBox::parse_csv("NaN,10.0,-66.5,10.2").expect("parses as NaN");
        assert!(validate_bbox(nan_csv, BboxScope::Infrastructure, &limits).is_err());

        // Custom BboxLimits are respected.
        let custom_limits = BboxLimits {
            max_area_h3_res8: 1.0,
            max_area_h3_res7: 20.0,
            max_area_infrastructure: 6.0,
        };
        assert!(validate_bbox(
            too_large_res8,
            BboxScope::MapLevel(MapLevel::H3Res8),
            &custom_limits
        )
        .is_ok());
    }

    #[test]
    fn validate_outage_and_restoration_inputs_end_to_end() {
        let now = sample_now();
        let outage_raw = RawOutageReportInput {
            device_id: "device_anon_0123456789",
            location: RawLocationInput {
                origen: LocationOrigin::Gps,
                lat: Some(10.4806),
                lng: Some(-66.9036),
                h3_index: None,
                sector_id: None,
                parroquia_id: None,
            },
            hora_declarada: Some("2026-06-15T16:03:00Z"),
            franja_habitual: Some("mañana"),
            tiempo_estimado_horas: Some(3.5),
        };

        let validated = validate_outage_input(&outage_raw, now).expect("valid outage");
        assert_eq!(validated.device_id, "device_anon_0123456789");
        assert_eq!(validated.hora_declarada_at, now); // +3m normalized to server_now
        assert_eq!(validated.franja_habitual, Some(FranjaHabitual::Manana));
        assert_eq!(validated.tiempo_estimado_horas, Some(3.5));

        // Optional fields omitted -> accepted with server_now.
        let minimal_outage = RawOutageReportInput {
            hora_declarada: None,
            franja_habitual: None,
            tiempo_estimado_horas: None,
            ..outage_raw
        };
        let validated_min = validate_outage_input(&minimal_outage, now).expect("minimal outage");
        assert_eq!(validated_min.hora_declarada_at, now);
        assert_eq!(validated_min.franja_habitual, None);
        assert_eq!(validated_min.tiempo_estimado_horas, None);

        // Invalid sub-fields propagate expected errors.
        assert_eq!(
            validate_outage_input(
                &RawOutageReportInput {
                    franja_habitual: Some("madrugada"),
                    ..outage_raw
                },
                now
            )
            .unwrap_err()
            .code(),
            CODE_VALIDATION_ERROR
        );
        assert_eq!(
            validate_outage_input(
                &RawOutageReportInput {
                    tiempo_estimado_horas: Some(0.5),
                    ..outage_raw
                },
                now
            )
            .unwrap_err()
            .code(),
            CODE_VALIDATION_ERROR
        );

        let restoration_raw = RawRestorationReportInput {
            device_id: "device_anon_0123456789",
            location: RawLocationInput {
                origen: LocationOrigin::Manual,
                lat: None,
                lng: None,
                h3_index: None,
                sector_id: Some(15),
                parroquia_id: None,
            },
        };
        let validated_rest =
            validate_restoration_input(&restoration_raw, now).expect("valid restoration");
        assert_eq!(validated_rest.location, LocationInput::ManualSector(15));
        assert_eq!(validated_rest.hora_recibida_at, now);

        // Restoration rejects bad device_id and invalid location combinations.
        assert_eq!(
            validate_restoration_input(
                &RawRestorationReportInput {
                    device_id: "short",
                    ..restoration_raw
                },
                now
            )
            .unwrap_err()
            .code(),
            CODE_VALIDATION_ERROR
        );
        assert_eq!(
            validate_restoration_input(
                &RawRestorationReportInput {
                    location: RawLocationInput {
                        origen: LocationOrigin::Gps,
                        lat: Some(10.5),
                        lng: Some(-66.9),
                        h3_index: None,
                        sector_id: Some(15),
                        parroquia_id: None,
                    },
                    ..restoration_raw
                },
                now
            )
            .unwrap_err()
            .code(),
            CODE_INVALID_LOCATION_COMBINATION
        );
    }
}
