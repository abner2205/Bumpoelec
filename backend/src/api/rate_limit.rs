//! Rate limiting de doble nivel en memoria (`moka`) para rutas de escritura, tolerante a CGNAT (RF-12).
//!
//! Aplica únicamente sobre rutas de escritura (`/api/v1/reports/*`), preservando siempre la
//! disponibilidad de `GET /health` y las consultas de lectura del mapa:
//! 1. **Nivel dispositivo (`device_id_hash`)**: cuota estricta configurable (default `10` cada `900 s`).
//!    Nunca almacena ni registra el `device_id` crudo.
//! 2. **Nivel IP cliente**: cuota holgada configurable para CGNAT de operadoras móviles venezolanas
//!    (Digitel, Movistar, Movilnet; default `300` cada `60 s`). Extrae `X-Forwarded-For`
//!    únicamente cuando `trust_proxy == true`.

use std::convert::Infallible;
use std::fmt;
use std::hash::Hash;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::extract::{ConnectInfo, FromRequestParts};
use axum::http::request::Parts;
use axum::http::HeaderMap;
use moka::future::Cache;
use tokio::time::Instant;

use crate::api::error::ApiError;
use crate::api::AppState;
use crate::config::AppConfig;
use crate::domain::consensus::DeviceHash;

/// Capacidad máxima acotada de entradas simultáneas por tabla de cuotas en memoria.
const DEFAULT_MAX_BUCKET_CAPACITY: u64 = 100_000;

/// Contador de ventana fija protegido por un `Mutex` de sección crítica de nanosegundos (sin `.await`).
#[derive(Debug)]
struct WindowCounter {
    window_started_at: Instant,
    count: u32,
}

/// Limitador de tasa de doble nivel (`device_id_hash` + IP cliente) exclusivo para escrituras (RF-12).
#[derive(Clone)]
pub struct WriteRateLimiter {
    device_max: u32,
    device_window: Duration,
    ip_max: u32,
    ip_window: Duration,
    device_buckets: Cache<DeviceHash, Arc<Mutex<WindowCounter>>>,
    ip_buckets: Cache<IpAddr, Arc<Mutex<WindowCounter>>>,
}

impl WriteRateLimiter {
    /// Construye un [`WriteRateLimiter`] a partir de los parámetros de [`AppConfig`].
    pub fn from_config(config: &AppConfig) -> Self {
        Self::new(
            config.rate_limit_device_max,
            Duration::from_secs(config.rate_limit_device_window_secs),
            config.rate_limit_ip_max,
            Duration::from_secs(config.rate_limit_ip_window_secs),
        )
    }

    /// Construye un [`WriteRateLimiter`] con límites y duraciones de ventana explícitas.
    pub fn new(device_max: u32, device_window: Duration, ip_max: u32, ip_window: Duration) -> Self {
        let device_max = device_max.max(1);
        let ip_max = ip_max.max(1);
        let device_window = device_window.max(Duration::from_secs(1));
        let ip_window = ip_window.max(Duration::from_secs(1));

        let device_buckets = Cache::builder()
            .max_capacity(DEFAULT_MAX_BUCKET_CAPACITY)
            .time_to_idle(device_window)
            .build();
        let ip_buckets = Cache::builder()
            .max_capacity(DEFAULT_MAX_BUCKET_CAPACITY)
            .time_to_idle(ip_window)
            .build();

        Self {
            device_max,
            device_window,
            ip_max,
            ip_window,
            device_buckets,
            ip_buckets,
        }
    }

    /// Evalúa y consume un cupo de escritura en ambos niveles (`device_id_hash` e IP cliente).
    ///
    /// Si el dispositivo ya agotó su cuota estricta, rechaza antes de incrementar el contador
    /// de la IP compartida para que un único dispositivo abusivo bajo CGNAT no agote la cuota
    /// del resto de usuarios en la misma salida móvil.
    pub async fn check_write(
        &self,
        client_ip: IpAddr,
        device_hash: DeviceHash,
    ) -> Result<(), ApiError> {
        let now = Instant::now();

        // 1. Comprobación previa sin consumo de IP si el dispositivo ya está bloqueado.
        if let Some(retry_after) = Self::peek_retry_after(
            &self.device_buckets,
            &device_hash,
            self.device_max,
            self.device_window,
            now,
        )
        .await
        {
            return Err(ApiError::rate_limit_exceeded(
                retry_after,
                "write rate limit exceeded for this device; retry later",
            ));
        }

        // 2. Cuota holgada por IP cliente (CGNAT).
        if let Err(retry_after) = Self::consume(
            &self.ip_buckets,
            client_ip,
            self.ip_max,
            self.ip_window,
            now,
        )
        .await
        {
            return Err(ApiError::rate_limit_exceeded(
                retry_after,
                "write rate limit exceeded for this network; retry later",
            ));
        }

        // 3. Cuota estricta por device_id_hash.
        if let Err(retry_after) = Self::consume(
            &self.device_buckets,
            device_hash,
            self.device_max,
            self.device_window,
            now,
        )
        .await
        {
            return Err(ApiError::rate_limit_exceeded(
                retry_after,
                "write rate limit exceeded for this device; retry later",
            ));
        }

        Ok(())
    }

    /// Evalúa y consume únicamente la cuota por IP cliente (usado ante payloads inválidos sin `device_id` válido).
    pub async fn check_ip_only(&self, client_ip: IpAddr) -> Result<(), ApiError> {
        let now = Instant::now();
        if let Err(retry_after) = Self::consume(
            &self.ip_buckets,
            client_ip,
            self.ip_max,
            self.ip_window,
            now,
        )
        .await
        {
            return Err(ApiError::rate_limit_exceeded(
                retry_after,
                "write rate limit exceeded for this network; retry later",
            ));
        }
        Ok(())
    }

    async fn peek_retry_after<K>(
        cache: &Cache<K, Arc<Mutex<WindowCounter>>>,
        key: &K,
        limit: u32,
        window: Duration,
        now: Instant,
    ) -> Option<u64>
    where
        K: Hash + Eq + Send + Sync + 'static,
    {
        let counter = cache.get(key).await?;
        let guard = counter
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let elapsed = now.saturating_duration_since(guard.window_started_at);
        if elapsed >= window || guard.count < limit {
            return None;
        }
        let remaining = window.saturating_sub(elapsed);
        Some(ceil_secs(remaining).max(1))
    }

    async fn consume<K>(
        cache: &Cache<K, Arc<Mutex<WindowCounter>>>,
        key: K,
        limit: u32,
        window: Duration,
        now: Instant,
    ) -> Result<(), u64>
    where
        K: Hash + Eq + Send + Sync + 'static,
    {
        let counter = cache
            .get_with(key, async move {
                Arc::new(Mutex::new(WindowCounter {
                    window_started_at: now,
                    count: 0,
                }))
            })
            .await;

        let mut guard = counter
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);

        let elapsed = now.saturating_duration_since(guard.window_started_at);
        if elapsed >= window {
            guard.window_started_at = now;
            guard.count = 0;
        }

        if guard.count >= limit {
            let remaining = window.saturating_sub(elapsed);
            return Err(ceil_secs(remaining).max(1));
        }

        guard.count += 1;
        Ok(())
    }
}

impl fmt::Debug for WriteRateLimiter {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("WriteRateLimiter")
            .field("device_max", &self.device_max)
            .field("device_window", &self.device_window)
            .field("ip_max", &self.ip_max)
            .field("ip_window", &self.ip_window)
            .finish_non_exhaustive()
    }
}

/// Redondea hacia arriba una duración a segundos enteros para la cabecera `Retry-After`.
fn ceil_secs(duration: Duration) -> u64 {
    duration.as_secs() + u64::from(duration.subsec_nanos() > 0)
}

/// Extrae la IP cliente de forma segura respetando `trust_proxy`.
///
/// - Cuando `trust_proxy == true`, toma la primera IP válida en `X-Forwarded-For` (o `X-Real-IP`).
/// - Cuando `trust_proxy == false`, ignora las cabeceras proxy y utiliza `ConnectInfo<SocketAddr>`.
/// - Si no existe `ConnectInfo` (por ejemplo en pruebas `tower::ServiceExt::oneshot`), usa `127.0.0.1`.
pub fn extract_client_ip(
    headers: &HeaderMap,
    connect_info: Option<SocketAddr>,
    trust_proxy: bool,
) -> IpAddr {
    if trust_proxy {
        if let Some(xff) = headers
            .get("x-forwarded-for")
            .and_then(|value| value.to_str().ok())
        {
            for candidate in xff.split(',') {
                if let Ok(ip) = candidate.trim().parse::<IpAddr>() {
                    return ip;
                }
            }
        }

        if let Some(real_ip) = headers
            .get("x-real-ip")
            .and_then(|value| value.to_str().ok())
            .and_then(|raw| raw.trim().parse::<IpAddr>().ok())
        {
            return real_ip;
        }
    }

    connect_info
        .map(|addr| addr.ip())
        .unwrap_or(IpAddr::V4(Ipv4Addr::LOCALHOST))
}

/// Extractor `Axum` infalible que resuelve la IP cliente conforme a `AppConfig::trust_proxy`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ClientIp(pub IpAddr);

impl FromRequestParts<AppState> for ClientIp {
    type Rejection = Infallible;

    async fn from_request_parts(
        parts: &mut Parts,
        state: &AppState,
    ) -> Result<Self, Self::Rejection> {
        let connect_info = parts
            .extensions
            .get::<ConnectInfo<SocketAddr>>()
            .map(|info| info.0);
        let ip = extract_client_ip(&parts.headers, connect_info, state.config.trust_proxy);
        Ok(Self(ip))
    }
}

#[cfg(test)]
mod tests {
    use std::net::{Ipv4Addr, Ipv6Addr};

    use axum::http::HeaderValue;

    use super::*;

    fn hash_from_byte(tag: u8) -> DeviceHash {
        DeviceHash::new([tag; 32])
    }

    #[test]
    fn extract_client_ip_respects_trust_proxy_setting() {
        let mut headers = HeaderMap::new();
        headers.insert(
            "x-forwarded-for",
            HeaderValue::from_static("190.200.10.5, 10.0.0.2"),
        );
        let peer = SocketAddr::new(IpAddr::V4(Ipv4Addr::new(172, 16, 0, 9)), 43210);

        // Con trust_proxy = false ignora X-Forwarded-For y usa la IP del peer.
        assert_eq!(
            extract_client_ip(&headers, Some(peer), false),
            IpAddr::V4(Ipv4Addr::new(172, 16, 0, 9))
        );

        // Con trust_proxy = true toma la primera IP válida de X-Forwarded-For.
        assert_eq!(
            extract_client_ip(&headers, Some(peer), true),
            IpAddr::V4(Ipv4Addr::new(190, 200, 10, 5))
        );

        // Fallback a X-Real-IP si X-Forwarded-For no contiene IP válida.
        let mut real_ip_headers = HeaderMap::new();
        real_ip_headers.insert("x-forwarded-for", HeaderValue::from_static("invalid-ip"));
        real_ip_headers.insert("x-real-ip", HeaderValue::from_static("2001:db8::42"));
        assert_eq!(
            extract_client_ip(&real_ip_headers, Some(peer), true),
            IpAddr::V6(Ipv6Addr::new(0x2001, 0x0db8, 0, 0, 0, 0, 0, 0x42))
        );

        // Sin ConnectInfo ni headers, fallback determinista a 127.0.0.1.
        assert_eq!(
            extract_client_ip(&HeaderMap::new(), None, false),
            IpAddr::V4(Ipv4Addr::LOCALHOST)
        );
    }

    #[tokio::test(start_paused = true)]
    async fn device_limit_enforces_quota_and_resets_after_window() {
        let limiter =
            WriteRateLimiter::new(2, Duration::from_secs(60), 300, Duration::from_secs(60));
        let ip = IpAddr::V4(Ipv4Addr::new(190, 200, 1, 10));
        let dev = hash_from_byte(1);

        assert!(limiter.check_write(ip, dev).await.is_ok());
        assert!(limiter.check_write(ip, dev).await.is_ok());

        let err = limiter
            .check_write(ip, dev)
            .await
            .expect_err("3rd request within window must be rate limited");
        match err {
            ApiError::RateLimitExceeded {
                retry_after_seconds,
                ..
            } => {
                assert!((1..=60).contains(&retry_after_seconds));
            }
            other => panic!("expected RateLimitExceeded, got {other:?}"),
        }

        // Tras expirar la ventana de 60 s, vuelve a permitir escrituras.
        tokio::time::advance(Duration::from_secs(60)).await;
        assert!(limiter.check_write(ip, dev).await.is_ok());
    }

    #[tokio::test(start_paused = true)]
    async fn abusive_device_under_cgnat_does_not_exhaust_shared_ip_quota() {
        let limiter =
            WriteRateLimiter::new(2, Duration::from_secs(900), 5, Duration::from_secs(60));
        let shared_cgnat_ip = IpAddr::V4(Ipv4Addr::new(190, 202, 55, 8));
        let abusive = hash_from_byte(99);

        // El dispositivo abusivo consume sus 2 cupos permitidos.
        assert!(limiter.check_write(shared_cgnat_ip, abusive).await.is_ok());
        assert!(limiter.check_write(shared_cgnat_ip, abusive).await.is_ok());

        // Los siguientes 20 intentos del abusivo se rechazan antes de tocar la cuota de IP.
        for _ in 0..20 {
            assert!(matches!(
                limiter.check_write(shared_cgnat_ip, abusive).await,
                Err(ApiError::RateLimitExceeded { .. })
            ));
        }

        // Otros 3 dispositivos legítimos en la misma IP CGNAT aún tienen sus cupos (2 + 3 = 5).
        for tag in 1..=3_u8 {
            assert!(
                limiter
                    .check_write(shared_cgnat_ip, hash_from_byte(tag))
                    .await
                    .is_ok(),
                "legitimate CGNAT device {tag} must pass"
            );
        }

        // El 6to uso de la IP sí excede la cuota global de IP (5/min).
        assert!(matches!(
            limiter
                .check_write(shared_cgnat_ip, hash_from_byte(4))
                .await,
            Err(ApiError::RateLimitExceeded { .. })
        ));
    }
}
