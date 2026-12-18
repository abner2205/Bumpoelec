//! Caché en memoria (`moka`) con versionado atómico, invalidación global y cálculo de `ETag` (RF-09, RF-13, RF-16).

use std::fmt;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration as StdDuration;

use chrono::{DateTime, Utc};
use moka::future::Cache;
use sha2::{Digest, Sha256};

use crate::application::ports::{BoxFuture, MapCache, MapCacheEntry, StateInvalidator};

/// Duración por defecto de las entradas de caché del mapa (5 segundos).
pub const DEFAULT_MAP_CACHE_TTL_SECS: u64 = 5;
/// Capacidad máxima acotada por defecto en entradas de caché del mapa.
pub const DEFAULT_MAP_CACHE_MAX_CAPACITY: u64 = 10_000;

/// Caché en memoria respaldada por `moka::future::Cache` con contador atómico `state_version`.
///
/// Garantiza tres propiedades clave para baja conectividad y consistencia TTL:
/// 1. Invalidación instantánea en escrituras y barridos TTL (`state_version` + `invalidate_all`).
/// 2. Protección contra *cache poisoning*: una lectura iniciada antes de una escritura no puede
///    sobreescribir la caché si `state_version` ya avanzó.
/// 3. Consistencia TTL inmediata on-read: cualquier entrada con `now >= earliest_next_ttl`
///    se descarta inmediatamente aunque no haya vencido el TTL de `moka`.
#[derive(Clone)]
pub struct InMemoryMapCache {
    entries: Cache<String, MapCacheEntry>,
    state_version: Arc<AtomicU64>,
    ttl_secs: u64,
}

impl InMemoryMapCache {
    /// Construye una caché acotada con el TTL y capacidad máxima indicados.
    pub fn new(ttl: StdDuration, max_capacity: u64) -> Self {
        let effective_ttl = if ttl.is_zero() {
            StdDuration::from_secs(1)
        } else {
            ttl
        };
        let ttl_secs = effective_ttl.as_secs().max(1);
        let entries = Cache::builder()
            .max_capacity(max_capacity.max(1))
            .time_to_live(effective_ttl)
            .build();

        Self {
            entries,
            state_version: Arc::new(AtomicU64::new(1)),
            ttl_secs,
        }
    }

    /// Retorna la versión global vigente del estado del mapa (inicia en `1`).
    pub fn current_version(&self) -> u64 {
        self.state_version.load(Ordering::SeqCst)
    }

    /// Avanza `state_version` de forma atómica e invalida todas las entradas en caché.
    pub fn invalidate_all(&self) {
        self.state_version.fetch_add(1, Ordering::SeqCst);
        self.entries.invalidate_all();
    }

    /// Genera un `ETag` compacto y determinista (`"v{version}-{sha256_prefix_16}"`) a partir de
    /// la versión global de estado y el contenido efectivo canonizado de la respuesta.
    pub fn compute_etag(state_version: u64, effective_content: &[u8]) -> String {
        let digest = Sha256::digest(effective_content);
        let mut hex_prefix = String::with_capacity(16);
        for byte in digest.iter().take(8) {
            use std::fmt::Write as _;
            let _ = write!(&mut hex_prefix, "{byte:02x}");
        }
        format!("\"v{state_version}-{hex_prefix}\"")
    }

    /// Evalúa si un valor de cabecera HTTP `If-None-Match` coincide con `current_etag`.
    ///
    /// Soporta comodín `*`, listas separadas por comas y comparación débil (`W/` opcional)
    /// conforme a RFC 9110 §13.1.2.
    pub fn etag_matches(if_none_match: &str, current_etag: &str) -> bool {
        let trimmed = if_none_match.trim();
        if trimmed.is_empty() {
            return false;
        }
        if trimmed == "*" {
            return true;
        }

        let target = strip_weak_prefix(current_etag.trim());
        trimmed
            .split(',')
            .map(|candidate| strip_weak_prefix(candidate.trim()))
            .any(|candidate| !candidate.is_empty() && candidate == target)
    }
}

impl Default for InMemoryMapCache {
    fn default() -> Self {
        Self::new(
            StdDuration::from_secs(DEFAULT_MAP_CACHE_TTL_SECS),
            DEFAULT_MAP_CACHE_MAX_CAPACITY,
        )
    }
}

impl StateInvalidator for InMemoryMapCache {
    fn invalidate_map_state(&self) {
        self.invalidate_all();
    }
}

impl MapCache for InMemoryMapCache {
    fn state_version(&self) -> u64 {
        self.current_version()
    }

    fn get(&self, key: &str, now: DateTime<Utc>) -> BoxFuture<'_, Option<MapCacheEntry>> {
        let key_owned = key.to_owned();
        Box::pin(async move {
            let entry = self.entries.get(&key_owned).await?;
            let current_version = self.current_version();
            if entry.state_version != current_version {
                return None;
            }
            if let Some(earliest_ttl) = entry.earliest_next_ttl {
                if now >= earliest_ttl {
                    return None;
                }
            }
            Some(entry)
        })
    }

    fn insert(&self, key: String, entry: MapCacheEntry) -> BoxFuture<'_, ()> {
        Box::pin(async move {
            // Evita envenenar la caché si ocurrió una escritura o barrido TTL mientras se consultaba BD.
            if entry.state_version == self.current_version() {
                self.entries.insert(key, entry).await;
            }
        })
    }

    fn max_age_secs(&self) -> u64 {
        self.ttl_secs
    }
}

impl fmt::Debug for InMemoryMapCache {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("InMemoryMapCache")
            .field("state_version", &self.current_version())
            .field("ttl_secs", &self.ttl_secs)
            .finish_non_exhaustive()
    }
}

fn strip_weak_prefix(tag: &str) -> &str {
    tag.strip_prefix("W/").unwrap_or(tag)
}

#[cfg(test)]
mod tests {
    use chrono::{Duration, TimeZone};

    use super::*;

    fn ts(hour: u32, min: u32, sec: u32) -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 6, 15, hour, min, sec)
            .single()
            .expect("valid timestamp")
    }

    #[tokio::test]
    async fn cache_starts_at_version_1_serves_hits_and_invalidates_atomically() {
        let cache = InMemoryMapCache::default();
        assert_eq!(cache.state_version(), 1);
        assert_eq!(cache.max_age_secs(), DEFAULT_MAP_CACHE_TTL_SECS);

        let now = ts(12, 0, 0);
        let entry = MapCacheEntry {
            state_version: 1,
            etag: InMemoryMapCache::compute_etag(1, b"payload-a"),
            body_json: Arc::from(b"{}".as_slice()),
            earliest_next_ttl: None,
        };
        cache.insert("estado:none".to_owned(), entry).await;

        let hit = cache.get("estado:none", now).await;
        assert!(hit.is_some());

        cache.invalidate_map_state();
        assert_eq!(cache.state_version(), 2);
        assert!(cache.get("estado:none", now).await.is_none());
    }

    #[tokio::test]
    async fn stale_version_insert_does_not_poison_cache() {
        let cache = InMemoryMapCache::default();
        let version_before = cache.state_version();
        assert_eq!(version_before, 1);

        // Simulamos escritura concurrente que avanza la versión antes de insertar la lectura vieja.
        cache.invalidate_map_state();
        assert_eq!(cache.state_version(), 2);

        let stale_entry = MapCacheEntry {
            state_version: version_before,
            etag: InMemoryMapCache::compute_etag(version_before, b"stale"),
            body_json: Arc::from(b"{}".as_slice()),
            earliest_next_ttl: None,
        };
        cache.insert("estado:none".to_owned(), stale_entry).await;

        assert!(cache.get("estado:none", ts(12, 0, 0)).await.is_none());
    }

    #[tokio::test]
    async fn cache_evicts_entry_immediately_when_earliest_ttl_is_reached() {
        let cache = InMemoryMapCache::new(StdDuration::from_secs(60), 100);
        let ttl_at = ts(22, 0, 0);
        let entry = MapCacheEntry {
            state_version: cache.state_version(),
            etag: InMemoryMapCache::compute_etag(1, b"active-outage"),
            body_json: Arc::from(b"{}".as_slice()),
            earliest_next_ttl: Some(ttl_at),
        };
        cache.insert("h3_res8:box".to_owned(), entry).await;

        // 1 segundo antes del TTL -> hit válido.
        assert!(cache
            .get("h3_res8:box", ttl_at - Duration::seconds(1))
            .await
            .is_some());

        // En el instante exacto del TTL y posterior -> miss inmediato (consistencia RF-09).
        assert!(cache.get("h3_res8:box", ttl_at).await.is_none());
        assert!(cache
            .get("h3_res8:box", ttl_at + Duration::seconds(5))
            .await
            .is_none());
    }

    #[test]
    fn compute_etag_is_compact_deterministic_and_sensitive_to_version_and_content() {
        let e1 = InMemoryMapCache::compute_etag(1, b"content-a");
        let e1_again = InMemoryMapCache::compute_etag(1, b"content-a");
        let e2_ver = InMemoryMapCache::compute_etag(2, b"content-a");
        let e1_diff = InMemoryMapCache::compute_etag(1, b"content-b");

        assert_eq!(e1, e1_again);
        assert_ne!(e1, e2_ver);
        assert_ne!(e1, e1_diff);
        assert!(e1.starts_with("\"v1-"));
        assert!(e1.ends_with('"'));
        // "v1-" (4) + 16 hex chars + '"' (1) = 21 bytes.
        assert_eq!(e1.len(), 21);
    }

    #[test]
    fn etag_matches_supports_exact_weak_comma_list_and_wildcard() {
        let current = "\"v3-0123456789abcdef\"";

        assert!(InMemoryMapCache::etag_matches(current, current));
        assert!(InMemoryMapCache::etag_matches(
            "W/\"v3-0123456789abcdef\"",
            current
        ));
        assert!(InMemoryMapCache::etag_matches("*", current));
        assert!(InMemoryMapCache::etag_matches(
            "\"v1-aaa\", \"v3-0123456789abcdef\", \"v2-bbb\"",
            current
        ));
        assert!(InMemoryMapCache::etag_matches(
            "\"v1-aaa\", W/\"v3-0123456789abcdef\"",
            current
        ));

        assert!(!InMemoryMapCache::etag_matches("", current));
        assert!(!InMemoryMapCache::etag_matches("   ", current));
        assert!(!InMemoryMapCache::etag_matches(
            "\"v2-0123456789abcdef\"",
            current
        ));
    }
}
