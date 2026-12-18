//! Caso de uso desacoplado de consulta de la capa referencial OpenInfraMap (RF-14, RF-16).
//!
//! Opera sobre su propia instancia de caché (`moka`, TTL 60 s) y su propio puerto
//! [`InfrastructureRepository`], de modo que un error o latencia en la capa de infraestructura
//! jamás afecta a `/api/v1/map/state` ni a la recepción de reportes ciudadanos.

use std::fmt;
use std::sync::Arc;

use serde::{Deserialize, Serialize};

use crate::application::ports::{
    ApplicationError, Clock, InfrastructureItem, InfrastructureRepository, MapCache, MapCacheEntry,
};
use crate::domain::error::DomainError;
use crate::domain::types::{BboxLimits, BboxScope, BoundingBox};
use crate::domain::validation::validate_bbox;
use crate::infrastructure::cache::InMemoryMapCache;

/// Respuesta JSON compacta de `GET /api/v1/map/infrastructure`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct InfrastructureResponse {
    /// Subestaciones y líneas eléctricas de Venezuela que intersectan el rectángulo solicitado.
    pub items: Vec<InfrastructureItem>,
}

/// Salida lista para respuesta HTTP condicional (`200 OK` o `304 Not Modified`).
#[derive(Debug, Clone)]
pub struct InfrastructureOutput {
    /// Etiqueta `ETag` compacta y determinista.
    pub etag: String,
    /// Cuerpo JSON compacto ya serializado.
    pub body_json: Arc<[u8]>,
    /// Segundos anunciados en `Cache-Control: public, max-age=<secs>`.
    pub cache_max_age_secs: u64,
}

/// Servicio de aplicación para consultas de capa referencial eléctrica (RF-14, RF-16).
#[derive(Clone)]
pub struct InfrastructureService {
    clock: Arc<dyn Clock>,
    repository: Arc<dyn InfrastructureRepository>,
    cache: Arc<dyn MapCache>,
    bbox_limits: BboxLimits,
}

impl InfrastructureService {
    /// Construye un [`InfrastructureService`] con reloj, repositorio, caché dedicada y límites de área.
    pub fn new(
        clock: Arc<dyn Clock>,
        repository: Arc<dyn InfrastructureRepository>,
        cache: Arc<dyn MapCache>,
        bbox_limits: BboxLimits,
    ) -> Self {
        Self {
            clock,
            repository,
            cache,
            bbox_limits,
        }
    }

    /// Valida `bbox` obligatorio con `BboxScope::Infrastructure`, consulta caché dedicada y retorna
    /// el payload compacto con `ETag`.
    ///
    /// Acepta rectángulos que sobresalgan parcialmente fuera de Venezuela y devuelve una lista
    /// vacía (`items: []`) si el área no intersecta datos de Venezuela.
    pub async fn get_infrastructure(
        &self,
        raw_bbox: Option<&str>,
    ) -> Result<InfrastructureOutput, ApplicationError> {
        let bbox = self.parse_and_validate_bbox(raw_bbox)?;
        let now = self.clock.now();
        let cache_key = canonical_infra_cache_key(bbox);
        let max_age_secs = self.cache.max_age_secs();

        if let Some(hit) = self.cache.get(&cache_key, now).await {
            return Ok(InfrastructureOutput {
                etag: hit.etag,
                body_json: hit.body_json,
                cache_max_age_secs: max_age_secs,
            });
        }

        let version_before = self.cache.state_version();
        let items = self.repository.list_in_bbox(bbox).await?;

        let response = InfrastructureResponse { items };
        let serialized =
            serde_json::to_vec(&response).map_err(|err| ApplicationError::Internal {
                message: format!("failed to serialize infrastructure response: {err}"),
            })?;
        let etag = InMemoryMapCache::compute_etag(version_before, &serialized);
        let body_json: Arc<[u8]> = Arc::from(serialized.into_boxed_slice());

        self.cache
            .insert(
                cache_key,
                MapCacheEntry {
                    state_version: version_before,
                    etag: etag.clone(),
                    body_json: Arc::clone(&body_json),
                    earliest_next_ttl: None,
                },
            )
            .await;

        Ok(InfrastructureOutput {
            etag,
            body_json,
            cache_max_age_secs: max_age_secs,
        })
    }

    fn parse_and_validate_bbox(&self, raw_bbox: Option<&str>) -> Result<BoundingBox, DomainError> {
        let raw = raw_bbox
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .ok_or_else(|| {
                DomainError::validation(
                    "bbox",
                    "bbox query parameter is required (min_lng,min_lat,max_lng,max_lat)",
                )
            })?;

        let parsed = BoundingBox::parse_csv(raw)?;
        validate_bbox(parsed, BboxScope::Infrastructure, &self.bbox_limits)
    }
}

impl fmt::Debug for InfrastructureService {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("InfrastructureService")
            .field("bbox_limits", &self.bbox_limits)
            .finish_non_exhaustive()
    }
}

fn canonical_infra_cache_key(b: BoundingBox) -> String {
    let norm = |v: f64| {
        if v == 0.0 {
            0.0_f64.to_bits()
        } else {
            v.to_bits()
        }
    };
    format!(
        "infra:{:016x},{:016x},{:016x},{:016x}",
        norm(b.min_lng),
        norm(b.min_lat),
        norm(b.max_lng),
        norm(b.max_lat),
    )
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::Duration as StdDuration;

    use chrono::{DateTime, TimeZone, Utc};
    use serde_json::json;

    use super::*;
    use crate::application::ports::{BoxFuture, InfrastructureKind};

    struct FixedClock(DateTime<Utc>);

    impl Clock for FixedClock {
        fn now(&self) -> DateTime<Utc> {
            self.0
        }
    }

    struct StubInfraRepo {
        items: Vec<InfrastructureItem>,
        calls: AtomicUsize,
    }

    impl InfrastructureRepository for StubInfraRepo {
        fn list_in_bbox(
            &self,
            _bbox: BoundingBox,
        ) -> BoxFuture<'_, Result<Vec<InfrastructureItem>, ApplicationError>> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            let items = self.items.clone();
            Box::pin(async move { Ok(items) })
        }
    }

    fn fixed_clock() -> Arc<dyn Clock> {
        let now = Utc
            .with_ymd_and_hms(2026, 6, 15, 12, 0, 0)
            .single()
            .expect("valid timestamp");
        Arc::new(FixedClock(now))
    }

    #[tokio::test]
    async fn validates_required_and_bounded_bbox_without_hitting_repository() {
        let repo = Arc::new(StubInfraRepo {
            items: Vec::new(),
            calls: AtomicUsize::new(0),
        });
        let cache = Arc::new(InMemoryMapCache::new(StdDuration::from_secs(60), 100));
        let service =
            InfrastructureService::new(fixed_clock(), repo.clone(), cache, BboxLimits::default());

        // Falta bbox o vacío.
        for bad in [
            None,
            Some(""),
            Some("   "),
            Some("invalid"),
            Some("-66.8,10.4,-66.9,10.5"),   // invertido
            Some("NaN,10.4,-66.8,10.5"),     // no finito
            Some("-181.0,10.0,-180.5,10.5"), // fuera WGS84
            Some("-70.0,8.0,-66.0,10.0"),    // área = 8.0 > 4.0
        ] {
            let err = service
                .get_infrastructure(bad)
                .await
                .expect_err("expected validation error");
            assert!(matches!(
                err,
                ApplicationError::Domain(DomainError::Validation { field: "bbox", .. })
            ));
        }

        assert_eq!(repo.calls.load(Ordering::SeqCst), 0);
    }

    #[tokio::test]
    async fn caches_infrastructure_payload_and_produces_deterministic_etag() {
        let repo = Arc::new(StubInfraRepo {
            items: vec![InfrastructureItem {
                id: 1,
                osm_key: "node/30001".to_owned(),
                tipo: InfrastructureKind::Substation,
                nombre: Some("Subestación El Marqués".to_owned()),
                voltaje: Some("230000".to_owned()),
                operador: Some("CORPOELEC".to_owned()),
                geometry: json!({ "type": "Point", "coordinates": [-66.815, 10.493] }),
            }],
            calls: AtomicUsize::new(0),
        });
        let cache = Arc::new(InMemoryMapCache::new(StdDuration::from_secs(60), 100));
        let service =
            InfrastructureService::new(fixed_clock(), repo.clone(), cache, BboxLimits::default());

        let out1 = service
            .get_infrastructure(Some("-67.0,10.0,-66.0,11.0"))
            .await
            .expect("first infra call");
        assert_eq!(repo.calls.load(Ordering::SeqCst), 1);
        assert_eq!(out1.cache_max_age_secs, 60);

        let parsed: InfrastructureResponse = serde_json::from_slice(&out1.body_json).expect("json");
        assert_eq!(parsed.items.len(), 1);
        assert_eq!(parsed.items[0].osm_key, "node/30001");

        // Segunda llamada idéntica -> cache hit sin tocar repo, mismo ETag.
        let out2 = service
            .get_infrastructure(Some("-67.0,10.0,-66.0,11.0"))
            .await
            .expect("cached infra call");
        assert_eq!(repo.calls.load(Ordering::SeqCst), 1);
        assert_eq!(out2.etag, out1.etag);
    }
}
