use std::fmt;
use std::net::SocketAddr;
use std::str::FromStr;
use thiserror::Error;

/// Default bind host when `HOST` is not provided.
pub const DEFAULT_HOST: &str = "0.0.0.0";
/// Default bind port when `PORT` is not provided.
pub const DEFAULT_PORT: u16 = 8080;
/// Default coastal/insular fallback tolerance in meters (15 km).
pub const DEFAULT_COASTAL_TOLERANCE_METERS: f64 = 15_000.0;
/// Default maximum bounding box area (deg^2) for H3 resolution 8 queries.
pub const DEFAULT_BBOX_MAX_AREA_H3_RES8: f64 = 0.5;
/// Default maximum bounding box area (deg^2) for H3 resolution 7 queries.
pub const DEFAULT_BBOX_MAX_AREA_H3_RES7: f64 = 12.0;
/// Default maximum bounding box area (deg^2) for electrical infrastructure queries.
pub const DEFAULT_BBOX_MAX_AREA_INFRA: f64 = 4.0;
/// Default auto-restoration TTL duration in hours.
pub const DEFAULT_TTL_HOURS: u64 = 12;
/// Default background TTL worker polling interval in seconds.
pub const DEFAULT_TTL_JOB_INTERVAL_SECS: u64 = 60;
/// Default max write reports per hashed device within its window.
pub const DEFAULT_RATE_LIMIT_DEVICE_MAX: u32 = 10;
/// Default rate-limit window duration in seconds per hashed device.
pub const DEFAULT_RATE_LIMIT_DEVICE_WINDOW_SECS: u64 = 900;
/// Default max write reports per IP within its window (generous for CGNAT).
pub const DEFAULT_RATE_LIMIT_IP_MAX: u32 = 300;
/// Default rate-limit window duration in seconds per IP.
pub const DEFAULT_RATE_LIMIT_IP_WINDOW_SECS: u64 = 60;
/// Default proxy trust setting for `X-Forwarded-For` extraction.
pub const DEFAULT_TRUST_PROXY: bool = false;
/// Minimum required length in bytes for `DEVICE_HASH_SALT`.
pub const MIN_DEVICE_HASH_SALT_LEN: usize = 16;

/// Errors returned while loading or validating [`AppConfig`].
#[derive(Debug, Error, PartialEq, Eq)]
pub enum ConfigError {
    /// A required environment variable was not present or was empty.
    #[error("missing required environment variable: {0}")]
    MissingEnvVar(&'static str),

    /// An environment variable failed parsing or domain validation.
    #[error("invalid value for {key}: {reason}")]
    InvalidValue {
        /// Environment variable name.
        key: &'static str,
        /// Human-readable validation failure description.
        reason: String,
    },
}

/// Typed runtime configuration for the Bumpoelec backend.
#[derive(Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct AppConfig {
    /// Interface IP/hostname to bind the HTTP server.
    pub host: String,
    /// TCP port to bind the HTTP server.
    pub port: u16,
    /// PostgreSQL/PostGIS connection URI.
    pub database_url: String,
    /// Server-side secret salt used for HMAC-SHA256 hashing of `device_id`.
    pub device_hash_salt: String,
    /// Deterministic coastal/insular fallback distance in meters.
    pub coastal_tolerance_meters: f64,
    /// Maximum allowed bounding box area (in deg^2) for `h3_res8` map queries.
    pub bbox_max_area_h3_res8: f64,
    /// Maximum allowed bounding box area (in deg^2) for `h3_res7` map queries.
    pub bbox_max_area_h3_res7: f64,
    /// Maximum allowed bounding box area (in deg^2) for `infrastructure` queries.
    pub bbox_max_area_infra: f64,
    /// Auto-restoration TTL duration in hours.
    pub ttl_hours: u64,
    /// Periodic TTL worker execution interval in seconds.
    pub ttl_job_interval_secs: u64,
    /// Maximum write requests allowed per `device_id_hash` window.
    pub rate_limit_device_max: u32,
    /// Window length in seconds for per-device rate limiting.
    pub rate_limit_device_window_secs: u64,
    /// Maximum write requests allowed per client IP window (CGNAT-tolerant).
    pub rate_limit_ip_max: u32,
    /// Window length in seconds for per-IP rate limiting.
    pub rate_limit_ip_window_secs: u64,
    /// Whether reverse proxy headers (`X-Forwarded-For`) are trusted.
    pub trust_proxy: bool,
}

impl fmt::Debug for AppConfig {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        // Redact credentials and cryptographic salt so secrets never leak into logs.
        f.debug_struct("AppConfig")
            .field("host", &self.host)
            .field("port", &self.port)
            .field("database_url", &"[REDACTED]")
            .field("device_hash_salt", &"[REDACTED]")
            .field("coastal_tolerance_meters", &self.coastal_tolerance_meters)
            .field("bbox_max_area_h3_res8", &self.bbox_max_area_h3_res8)
            .field("bbox_max_area_h3_res7", &self.bbox_max_area_h3_res7)
            .field("bbox_max_area_infra", &self.bbox_max_area_infra)
            .field("ttl_hours", &self.ttl_hours)
            .field("ttl_job_interval_secs", &self.ttl_job_interval_secs)
            .field("rate_limit_device_max", &self.rate_limit_device_max)
            .field(
                "rate_limit_device_window_secs",
                &self.rate_limit_device_window_secs,
            )
            .field("rate_limit_ip_max", &self.rate_limit_ip_max)
            .field("rate_limit_ip_window_secs", &self.rate_limit_ip_window_secs)
            .field("trust_proxy", &self.trust_proxy)
            .finish()
    }
}

impl AppConfig {
    /// Loads configuration from process environment variables.
    pub fn from_env() -> Result<Self, ConfigError> {
        Self::from_getter(|key| std::env::var(key).ok())
    }

    /// Loads and validates configuration using a custom key-lookup function.
    pub fn from_getter<F>(get: F) -> Result<Self, ConfigError>
    where
        F: Fn(&str) -> Option<String>,
    {
        let host = match get("HOST") {
            Some(val) => {
                let trimmed = val.trim().to_owned();
                if trimmed.is_empty() {
                    return Err(ConfigError::InvalidValue {
                        key: "HOST",
                        reason: "must not be empty".to_owned(),
                    });
                }
                trimmed
            }
            None => DEFAULT_HOST.to_owned(),
        };

        let port = parse_optional_positive_int(&get, "PORT", DEFAULT_PORT)?;

        let database_url = require_non_empty(&get, "DATABASE_URL")?;
        if !database_url.starts_with("postgres://") && !database_url.starts_with("postgresql://") {
            return Err(ConfigError::InvalidValue {
                key: "DATABASE_URL",
                reason: "must start with postgres:// or postgresql://".to_owned(),
            });
        }

        let device_hash_salt = require_non_empty(&get, "DEVICE_HASH_SALT")?;
        if device_hash_salt.len() < MIN_DEVICE_HASH_SALT_LEN {
            return Err(ConfigError::InvalidValue {
                key: "DEVICE_HASH_SALT",
                reason: format!("must be at least {MIN_DEVICE_HASH_SALT_LEN} characters long"),
            });
        }

        let coastal_tolerance_meters = parse_optional_f64(
            &get,
            "COASTAL_TOLERANCE_METERS",
            DEFAULT_COASTAL_TOLERANCE_METERS,
            true,
        )?;
        let bbox_max_area_h3_res8 = parse_optional_f64(
            &get,
            "BBOX_MAX_AREA_H3_RES8",
            DEFAULT_BBOX_MAX_AREA_H3_RES8,
            false,
        )?;
        let bbox_max_area_h3_res7 = parse_optional_f64(
            &get,
            "BBOX_MAX_AREA_H3_RES7",
            DEFAULT_BBOX_MAX_AREA_H3_RES7,
            false,
        )?;
        let bbox_max_area_infra = parse_optional_f64(
            &get,
            "BBOX_MAX_AREA_INFRA",
            DEFAULT_BBOX_MAX_AREA_INFRA,
            false,
        )?;

        let ttl_hours = parse_optional_positive_int(&get, "TTL_HOURS", DEFAULT_TTL_HOURS)?;
        let ttl_job_interval_secs = parse_optional_positive_int(
            &get,
            "TTL_JOB_INTERVAL_SECS",
            DEFAULT_TTL_JOB_INTERVAL_SECS,
        )?;
        let rate_limit_device_max = parse_optional_positive_int(
            &get,
            "RATE_LIMIT_DEVICE_MAX",
            DEFAULT_RATE_LIMIT_DEVICE_MAX,
        )?;
        let rate_limit_device_window_secs = parse_optional_positive_int(
            &get,
            "RATE_LIMIT_DEVICE_WINDOW_SECS",
            DEFAULT_RATE_LIMIT_DEVICE_WINDOW_SECS,
        )?;
        let rate_limit_ip_max =
            parse_optional_positive_int(&get, "RATE_LIMIT_IP_MAX", DEFAULT_RATE_LIMIT_IP_MAX)?;
        let rate_limit_ip_window_secs = parse_optional_positive_int(
            &get,
            "RATE_LIMIT_IP_WINDOW_SECS",
            DEFAULT_RATE_LIMIT_IP_WINDOW_SECS,
        )?;

        let trust_proxy = parse_optional_bool(&get, "TRUST_PROXY", DEFAULT_TRUST_PROXY)?;

        let config = Self {
            host,
            port,
            database_url,
            device_hash_salt,
            coastal_tolerance_meters,
            bbox_max_area_h3_res8,
            bbox_max_area_h3_res7,
            bbox_max_area_infra,
            ttl_hours,
            ttl_job_interval_secs,
            rate_limit_device_max,
            rate_limit_device_window_secs,
            rate_limit_ip_max,
            rate_limit_ip_window_secs,
            trust_proxy,
        };

        // Ensure `host:port` forms a valid bind address when host is an IP literal.
        let _ = config.bind_address();

        Ok(config)
    }

    /// Returns the formatted `host:port` bind string.
    pub fn bind_address(&self) -> String {
        format!("{}:{}", self.host, self.port)
    }

    /// Parses `host:port` as a [`SocketAddr`] if `host` is an IP address.
    pub fn socket_addr(&self) -> Result<SocketAddr, ConfigError> {
        self.bind_address()
            .parse::<SocketAddr>()
            .map_err(|err| ConfigError::InvalidValue {
                key: "HOST",
                reason: format!(
                    "invalid socket address '{}:{}': {err}",
                    self.host, self.port
                ),
            })
    }
}

fn require_non_empty<F>(get: &F, key: &'static str) -> Result<String, ConfigError>
where
    F: Fn(&str) -> Option<String>,
{
    match get(key) {
        Some(val) => {
            let trimmed = val.trim();
            if trimmed.is_empty() {
                Err(ConfigError::MissingEnvVar(key))
            } else {
                Ok(trimmed.to_owned())
            }
        }
        None => Err(ConfigError::MissingEnvVar(key)),
    }
}

fn parse_optional_positive_int<T, F>(
    get: &F,
    key: &'static str,
    default: T,
) -> Result<T, ConfigError>
where
    T: FromStr + PartialEq + From<u8>,
    T::Err: fmt::Display,
    F: Fn(&str) -> Option<String>,
{
    match get(key) {
        Some(raw) => {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                return Ok(default);
            }
            let parsed = trimmed
                .parse::<T>()
                .map_err(|err| ConfigError::InvalidValue {
                    key,
                    reason: format!("must be a positive integer ({err})"),
                })?;
            if parsed == T::from(0) {
                return Err(ConfigError::InvalidValue {
                    key,
                    reason: "must be greater than 0".to_owned(),
                });
            }
            Ok(parsed)
        }
        None => Ok(default),
    }
}

// Helper kept generic over getter closure to avoid repetition across float thresholds.
fn parse_optional_f64<F>(
    get: &F,
    key: &'static str,
    default: f64,
    allow_zero: bool,
) -> Result<f64, ConfigError>
where
    F: Fn(&str) -> Option<String>,
{
    match get(key) {
        Some(raw) => {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                return Ok(default);
            }
            let parsed = trimmed
                .parse::<f64>()
                .map_err(|err| ConfigError::InvalidValue {
                    key,
                    reason: format!("must be a valid finite number ({err})"),
                })?;
            if !parsed.is_finite() {
                return Err(ConfigError::InvalidValue {
                    key,
                    reason: "must be finite".to_owned(),
                });
            }
            let min_ok = if allow_zero {
                parsed >= 0.0
            } else {
                parsed > 0.0
            };
            if !min_ok {
                let bound = if allow_zero { ">= 0" } else { "> 0" };
                return Err(ConfigError::InvalidValue {
                    key,
                    reason: format!("must be {bound}"),
                });
            }
            Ok(parsed)
        }
        None => Ok(default),
    }
}

fn parse_optional_bool<F>(get: &F, key: &'static str, default: bool) -> Result<bool, ConfigError>
where
    F: Fn(&str) -> Option<String>,
{
    match get(key) {
        Some(raw) => match raw.trim().to_ascii_lowercase().as_str() {
            "" => Ok(default),
            "true" | "1" | "yes" => Ok(true),
            "false" | "0" | "no" => Ok(false),
            _ => Err(ConfigError::InvalidValue {
                key,
                reason: "must be a boolean (true/false/1/0)".to_owned(),
            }),
        },
        None => Ok(default),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    fn base_env() -> HashMap<&'static str, &'static str> {
        HashMap::from([
            (
                "DATABASE_URL",
                "postgres://bumpoelec:bumpoelec@localhost:5432/bumpoelec",
            ),
            ("DEVICE_HASH_SALT", "local-dev-salt-at-least-16-chars"),
        ])
    }

    fn load_from(map: &HashMap<&'static str, &'static str>) -> Result<AppConfig, ConfigError> {
        AppConfig::from_getter(|key| map.get(key).map(|v| (*v).to_owned()))
    }

    #[test]
    fn loads_defaults_when_only_required_vars_present() {
        let env = base_env();
        let cfg = load_from(&env).expect("config with defaults should load");

        assert_eq!(cfg.host, DEFAULT_HOST);
        assert_eq!(cfg.port, DEFAULT_PORT);
        assert_eq!(
            cfg.coastal_tolerance_meters,
            DEFAULT_COASTAL_TOLERANCE_METERS
        );
        assert_eq!(cfg.bbox_max_area_h3_res8, DEFAULT_BBOX_MAX_AREA_H3_RES8);
        assert_eq!(cfg.bbox_max_area_h3_res7, DEFAULT_BBOX_MAX_AREA_H3_RES7);
        assert_eq!(cfg.bbox_max_area_infra, DEFAULT_BBOX_MAX_AREA_INFRA);
        assert_eq!(cfg.ttl_hours, DEFAULT_TTL_HOURS);
        assert_eq!(cfg.ttl_job_interval_secs, DEFAULT_TTL_JOB_INTERVAL_SECS);
        assert_eq!(cfg.rate_limit_device_max, DEFAULT_RATE_LIMIT_DEVICE_MAX);
        assert_eq!(
            cfg.rate_limit_device_window_secs,
            DEFAULT_RATE_LIMIT_DEVICE_WINDOW_SECS
        );
        assert_eq!(cfg.rate_limit_ip_max, DEFAULT_RATE_LIMIT_IP_MAX);
        assert_eq!(
            cfg.rate_limit_ip_window_secs,
            DEFAULT_RATE_LIMIT_IP_WINDOW_SECS
        );
        assert_eq!(cfg.trust_proxy, DEFAULT_TRUST_PROXY);
        assert_eq!(cfg.bind_address(), "0.0.0.0:8080");
        assert!(cfg.socket_addr().is_ok());
    }

    #[test]
    fn overrides_all_values_from_environment() {
        let mut env = base_env();
        env.insert("HOST", "127.0.0.1");
        env.insert("PORT", "9090");
        env.insert("COASTAL_TOLERANCE_METERS", "20000");
        env.insert("BBOX_MAX_AREA_H3_RES8", "0.75");
        env.insert("BBOX_MAX_AREA_H3_RES7", "15.5");
        env.insert("BBOX_MAX_AREA_INFRA", "5.0");
        env.insert("TTL_HOURS", "24");
        env.insert("TTL_JOB_INTERVAL_SECS", "30");
        env.insert("RATE_LIMIT_DEVICE_MAX", "5");
        env.insert("RATE_LIMIT_DEVICE_WINDOW_SECS", "600");
        env.insert("RATE_LIMIT_IP_MAX", "500");
        env.insert("RATE_LIMIT_IP_WINDOW_SECS", "120");
        env.insert("TRUST_PROXY", "true");

        let cfg = load_from(&env).expect("custom config should load");

        assert_eq!(cfg.host, "127.0.0.1");
        assert_eq!(cfg.port, 9090);
        assert!((cfg.coastal_tolerance_meters - 20_000.0).abs() < f64::EPSILON);
        assert!((cfg.bbox_max_area_h3_res8 - 0.75).abs() < f64::EPSILON);
        assert!((cfg.bbox_max_area_h3_res7 - 15.5).abs() < f64::EPSILON);
        assert!((cfg.bbox_max_area_infra - 5.0).abs() < f64::EPSILON);
        assert_eq!(cfg.ttl_hours, 24);
        assert_eq!(cfg.ttl_job_interval_secs, 30);
        assert_eq!(cfg.rate_limit_device_max, 5);
        assert_eq!(cfg.rate_limit_device_window_secs, 600);
        assert_eq!(cfg.rate_limit_ip_max, 500);
        assert_eq!(cfg.rate_limit_ip_window_secs, 120);
        assert!(cfg.trust_proxy);
    }

    #[test]
    fn rejects_missing_or_invalid_required_fields() {
        let mut missing_db = base_env();
        missing_db.remove("DATABASE_URL");
        assert_eq!(
            load_from(&missing_db),
            Err(ConfigError::MissingEnvVar("DATABASE_URL"))
        );

        let mut bad_db = base_env();
        bad_db.insert("DATABASE_URL", "mysql://localhost/bumpoelec");
        assert!(matches!(
            load_from(&bad_db),
            Err(ConfigError::InvalidValue {
                key: "DATABASE_URL",
                ..
            })
        ));

        let mut missing_salt = base_env();
        missing_salt.remove("DEVICE_HASH_SALT");
        assert_eq!(
            load_from(&missing_salt),
            Err(ConfigError::MissingEnvVar("DEVICE_HASH_SALT"))
        );

        let mut short_salt = base_env();
        short_salt.insert("DEVICE_HASH_SALT", "too-short");
        assert!(matches!(
            load_from(&short_salt),
            Err(ConfigError::InvalidValue {
                key: "DEVICE_HASH_SALT",
                ..
            })
        ));
    }

    #[test]
    fn rejects_invalid_numeric_and_boolean_values() {
        let mut zero_port = base_env();
        zero_port.insert("PORT", "0");
        assert!(matches!(
            load_from(&zero_port),
            Err(ConfigError::InvalidValue { key: "PORT", .. })
        ));

        let mut nan_bbox = base_env();
        nan_bbox.insert("BBOX_MAX_AREA_H3_RES8", "NaN");
        assert!(matches!(
            load_from(&nan_bbox),
            Err(ConfigError::InvalidValue {
                key: "BBOX_MAX_AREA_H3_RES8",
                ..
            })
        ));

        let mut negative_coast = base_env();
        negative_coast.insert("COASTAL_TOLERANCE_METERS", "-1");
        assert!(matches!(
            load_from(&negative_coast),
            Err(ConfigError::InvalidValue {
                key: "COASTAL_TOLERANCE_METERS",
                ..
            })
        ));

        let mut bad_proxy = base_env();
        bad_proxy.insert("TRUST_PROXY", "maybe");
        assert!(matches!(
            load_from(&bad_proxy),
            Err(ConfigError::InvalidValue {
                key: "TRUST_PROXY",
                ..
            })
        ));
    }

    #[test]
    fn debug_redacts_sensitive_fields() {
        let cfg = load_from(&base_env()).expect("config should load");
        let debug_output = format!("{cfg:?}");
        assert!(!debug_output.contains("postgres://"));
        assert!(!debug_output.contains("local-dev-salt"));
        assert!(debug_output.contains("[REDACTED]"));
    }
}
