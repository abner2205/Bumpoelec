//! Caso de uso de navegación jerárquica territorial y búsqueda difusa de sectores (RF-15).
//!
//! - Navegación jerárquica: `Estado → Municipio → Parroquia → Sector` con centroide, `h3_index`
//!   y estado eléctrico agregado (TTL inmediato on-read), devolviendo `404 NOT_FOUND` cuando el
//!   identificador padre no existe.
//! - Búsqueda difusa paginada: valida `page >= 1` y `limit` en `1..=50`, y aplica cortocircuito
//!   inmediato para consultas con `< 2` caracteres tras `trim()` sin consultar PostgreSQL.

use std::fmt;
use std::sync::Arc;

use crate::application::ports::{
    ApplicationError, Clock, EstadoSummary, MunicipioSummary, PaginatedResponse, ParroquiaSummary,
    SectorItem, SectorSearchItem, SectorSearchRepository,
};
use crate::domain::error::DomainError;

/// Página por defecto en `GET /api/v1/sectors/search`.
pub const DEFAULT_SEARCH_PAGE: u32 = 1;
/// Tamaño de página por defecto en `GET /api/v1/sectors/search`.
pub const DEFAULT_SEARCH_LIMIT: u32 = 20;
/// Tamaño máximo permitido de página en `GET /api/v1/sectors/search`.
pub const MAX_SEARCH_LIMIT: u32 = 50;
/// Longitud mínima (en caracteres Unicode) para ejecutar una consulta en PostgreSQL.
pub const MIN_SEARCH_QUERY_CHARS: usize = 2;

/// Servicio de aplicación para catálogo jerárquico y búsqueda difusa de sectores (RF-15).
#[derive(Clone)]
pub struct SectorService {
    clock: Arc<dyn Clock>,
    repository: Arc<dyn SectorSearchRepository>,
}

impl SectorService {
    /// Construye un [`SectorService`] inyectando reloj y repositorio territorial/sectorial.
    pub fn new(clock: Arc<dyn Clock>, repository: Arc<dyn SectorSearchRepository>) -> Self {
        Self { clock, repository }
    }

    /// Lista todos los estados de Venezuela con su ubicación de referencia y estado eléctrico actual.
    pub async fn list_estados(&self) -> Result<Vec<EstadoSummary>, ApplicationError> {
        let now = self.clock.now();
        self.repository.list_estados(now).await
    }

    /// Lista los municipios pertenecientes a `estado_id`.
    ///
    /// Retorna `VALIDATION_ERROR` si `estado_id <= 0` y `NOT_FOUND` si el estado no existe.
    pub async fn list_municipios_by_estado(
        &self,
        estado_id: i64,
    ) -> Result<Vec<MunicipioSummary>, ApplicationError> {
        validate_positive_id("estado_id", estado_id)?;
        let now = self.clock.now();
        self.repository
            .list_municipios_by_estado(estado_id, now)
            .await?
            .ok_or_else(|| DomainError::not_found("estado", estado_id.to_string()).into())
    }

    /// Lista las parroquias pertenecientes a `municipio_id`.
    ///
    /// Retorna `VALIDATION_ERROR` si `municipio_id <= 0` y `NOT_FOUND` si el municipio no existe.
    pub async fn list_parroquias_by_municipio(
        &self,
        municipio_id: i64,
    ) -> Result<Vec<ParroquiaSummary>, ApplicationError> {
        validate_positive_id("municipio_id", municipio_id)?;
        let now = self.clock.now();
        self.repository
            .list_parroquias_by_municipio(municipio_id, now)
            .await?
            .ok_or_else(|| DomainError::not_found("municipio", municipio_id.to_string()).into())
    }

    /// Lista los sectores/urbanizaciones OSM pertenecientes a `parroquia_id` con estado eléctrico derivado.
    ///
    /// Retorna `VALIDATION_ERROR` si `parroquia_id <= 0` y `NOT_FOUND` si la parroquia no existe.
    pub async fn list_sectores_by_parroquia(
        &self,
        parroquia_id: i64,
    ) -> Result<Vec<SectorItem>, ApplicationError> {
        validate_positive_id("parroquia_id", parroquia_id)?;
        let now = self.clock.now();
        self.repository
            .list_sectores_by_parroquia(parroquia_id, now)
            .await?
            .ok_or_else(|| DomainError::not_found("parroquia", parroquia_id.to_string()).into())
    }

    /// Ejecuta búsqueda difusa paginada de sectores y territorios (RF-15).
    ///
    /// - Valida `page >= 1` y `1 <= limit <= 50` (rechaza con `VALIDATION_ERROR`).
    /// - Si `raw_query` tras `trim()` tiene `< 2` caracteres, retorna inmediatamente una
    ///   [`PaginatedResponse`] vacía (`total: 0`) **sin consultar la base de datos**.
    pub async fn search_sectors(
        &self,
        raw_query: Option<&str>,
        page: Option<u32>,
        limit: Option<u32>,
    ) -> Result<PaginatedResponse<SectorSearchItem>, ApplicationError> {
        let page = page.unwrap_or(DEFAULT_SEARCH_PAGE);
        let limit = limit.unwrap_or(DEFAULT_SEARCH_LIMIT);

        if page < 1 {
            return Err(
                DomainError::validation("page", "page must be greater than or equal to 1").into(),
            );
        }
        if !(1..=MAX_SEARCH_LIMIT).contains(&limit) {
            return Err(DomainError::validation(
                "limit",
                format!("limit must be between 1 and {MAX_SEARCH_LIMIT}"),
            )
            .into());
        }

        let trimmed = raw_query.unwrap_or("").trim();
        if trimmed.chars().count() < MIN_SEARCH_QUERY_CHARS {
            return Ok(PaginatedResponse {
                items: Vec::new(),
                page,
                limit,
                total: 0,
            });
        }

        let now = self.clock.now();
        self.repository
            .search_sectors(trimmed, page, limit, now)
            .await
    }
}

impl fmt::Debug for SectorService {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SectorService").finish_non_exhaustive()
    }
}

fn validate_positive_id(field: &'static str, id: i64) -> Result<(), DomainError> {
    if id <= 0 {
        return Err(DomainError::validation(
            field,
            format!("{field} must be a positive integer"),
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use chrono::{DateTime, TimeZone, Utc};

    use super::*;
    use crate::application::ports::BoxFuture;

    struct FixedClock(DateTime<Utc>);

    impl Clock for FixedClock {
        fn now(&self) -> DateTime<Utc> {
            self.0
        }
    }

    struct CountingSectorRepo {
        calls: AtomicUsize,
        parent_exists: bool,
    }

    impl CountingSectorRepo {
        fn new(parent_exists: bool) -> Self {
            Self {
                calls: AtomicUsize::new(0),
                parent_exists,
            }
        }
    }

    impl SectorSearchRepository for CountingSectorRepo {
        fn list_estados(
            &self,
            _now: DateTime<Utc>,
        ) -> BoxFuture<'_, Result<Vec<EstadoSummary>, ApplicationError>> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            Box::pin(async { Ok(Vec::new()) })
        }

        fn list_municipios_by_estado(
            &self,
            _estado_id: i64,
            _now: DateTime<Utc>,
        ) -> BoxFuture<'_, Result<Option<Vec<MunicipioSummary>>, ApplicationError>> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            let exists = self.parent_exists;
            Box::pin(async move { Ok(exists.then(Vec::new)) })
        }

        fn list_parroquias_by_municipio(
            &self,
            _municipio_id: i64,
            _now: DateTime<Utc>,
        ) -> BoxFuture<'_, Result<Option<Vec<ParroquiaSummary>>, ApplicationError>> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            let exists = self.parent_exists;
            Box::pin(async move { Ok(exists.then(Vec::new)) })
        }

        fn list_sectores_by_parroquia(
            &self,
            _parroquia_id: i64,
            _now: DateTime<Utc>,
        ) -> BoxFuture<'_, Result<Option<Vec<SectorItem>>, ApplicationError>> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            let exists = self.parent_exists;
            Box::pin(async move { Ok(exists.then(Vec::new)) })
        }

        fn search_sectors(
            &self,
            _query: &str,
            page: u32,
            limit: u32,
            _now: DateTime<Utc>,
        ) -> BoxFuture<'_, Result<PaginatedResponse<SectorSearchItem>, ApplicationError>> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            Box::pin(async move {
                Ok(PaginatedResponse {
                    items: Vec::new(),
                    page,
                    limit,
                    total: 0,
                })
            })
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
    async fn search_short_circuits_queries_shorter_than_2_chars_without_hitting_db() {
        let repo = Arc::new(CountingSectorRepo::new(true));
        let service = SectorService::new(fixed_clock(), repo.clone());

        for q in [None, Some(""), Some("   "), Some("a"), Some("  á  ")] {
            let res = service
                .search_sectors(q, Some(2), Some(15))
                .await
                .expect("short query returns 200 empty list");
            assert!(res.items.is_empty());
            assert_eq!(res.page, 2);
            assert_eq!(res.limit, 15);
            assert_eq!(res.total, 0);
        }

        assert_eq!(
            repo.calls.load(Ordering::SeqCst),
            0,
            "queries with < 2 chars must never query PostgreSQL"
        );

        // Con 2 caracteres sí invoca al repositorio.
        let _ = service
            .search_sectors(Some("la"), None, None)
            .await
            .expect("2-char query should pass");
        assert_eq!(repo.calls.load(Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn search_rejects_invalid_page_and_limit_even_for_short_queries() {
        let repo = Arc::new(CountingSectorRepo::new(true));
        let service = SectorService::new(fixed_clock(), repo.clone());

        assert!(matches!(
            service.search_sectors(Some(""), Some(0), Some(20)).await,
            Err(ApplicationError::Domain(DomainError::Validation {
                field: "page",
                ..
            }))
        ));
        assert!(matches!(
            service
                .search_sectors(Some("altamira"), Some(1), Some(0))
                .await,
            Err(ApplicationError::Domain(DomainError::Validation {
                field: "limit",
                ..
            }))
        ));
        assert!(matches!(
            service
                .search_sectors(Some("altamira"), Some(1), Some(51))
                .await,
            Err(ApplicationError::Domain(DomainError::Validation {
                field: "limit",
                ..
            }))
        ));

        assert_eq!(repo.calls.load(Ordering::SeqCst), 0);
    }

    #[tokio::test]
    async fn hierarchy_validates_positive_ids_and_maps_missing_parents_to_not_found() {
        let repo = Arc::new(CountingSectorRepo::new(false));
        let service = SectorService::new(fixed_clock(), repo.clone());

        assert!(matches!(
            service.list_municipios_by_estado(0).await,
            Err(ApplicationError::Domain(DomainError::Validation {
                field: "estado_id",
                ..
            }))
        ));
        assert!(matches!(
            service.list_parroquias_by_municipio(-5).await,
            Err(ApplicationError::Domain(DomainError::Validation {
                field: "municipio_id",
                ..
            }))
        ));
        assert!(matches!(
            service.list_sectores_by_parroquia(0).await,
            Err(ApplicationError::Domain(DomainError::Validation {
                field: "parroquia_id",
                ..
            }))
        ));
        assert_eq!(repo.calls.load(Ordering::SeqCst), 0);

        assert!(matches!(
            service.list_municipios_by_estado(999).await,
            Err(ApplicationError::Domain(DomainError::NotFound {
                resource: "estado",
                ..
            }))
        ));
        assert!(matches!(
            service.list_parroquias_by_municipio(999).await,
            Err(ApplicationError::Domain(DomainError::NotFound {
                resource: "municipio",
                ..
            }))
        ));
        assert!(matches!(
            service.list_sectores_by_parroquia(999).await,
            Err(ApplicationError::Domain(DomainError::NotFound {
                resource: "parroquia",
                ..
            }))
        ));
        assert_eq!(repo.calls.load(Ordering::SeqCst), 3);
    }
}
