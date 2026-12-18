//! Caso de uso de consulta agregada del estado del mapa por nivel territorial y *bounding box* (RF-09, RF-13, RF-16).

use std::fmt;
use std::str::FromStr;
use std::sync::Arc;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

pub use crate::application::ports::AggregatedCounts;
use crate::application::ports::{
    AdminLevel, ApplicationError, Clock, MapCache, MapCacheEntry, MapQueryRepository,
};
use crate::domain::aggregation::aggregate_cell_counts;
use crate::domain::error::DomainError;
use crate::domain::ttl::effective_cell_state;
use crate::domain::types::{
    BboxLimits, BboxScope, BoundingBox, CellStatus, FranjaHabitual, H3IndexRes7, H3IndexRes8,
    MapLevel, ResolutionOrigin,
};
use crate::domain::validation::validate_bbox;
use crate::infrastructure::cache::InMemoryMapCache;

/// Respuesta JSON compacta de `GET /api/v1/map/state`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MapStateResponse {
    /// Nivel territorial consultado (`estado`, `municipio`, `parroquia`, `h3_res7`, `h3_res8`).
    pub level: MapLevel,
    /// Marca temporal UTC en la que se evaluó el estado efectivo (incluyendo TTL on-read).
    pub generado_at: DateTime<Utc>,
    /// Elementos compactos del nivel solicitado.
    pub items: Vec<MapStateItem>,
}

/// Elemento individual de respuesta en `/api/v1/map/state`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum MapStateItem {
    /// Detalle de una celda Uber H3 de resolución 8 (solo celdas con datos).
    H3Res8(MapH3Res8Item),
    /// Resumen agregado para `h3_res7`, `parroquia`, `municipio` o `estado`.
    Aggregated(MapAggregatedItem),
}

/// Representación compacta de una celda H3 Res 8 con métricas de episodio activo y consistencia TTL (RF-13).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MapH3Res8Item {
    /// Identificador hexadecimal de la celda Uber H3 Res 8 (`h3_index`).
    pub id: H3IndexRes8,
    /// Identificador hexadecimal de la celda padre Uber H3 Res 7.
    pub h3_res7: H3IndexRes7,
    /// Identificador de la parroquia oficial asignada.
    pub parroquia_id: i64,
    /// Identificador del municipio oficial asignado.
    pub municipio_id: i64,
    /// Identificador del estado oficial asignado.
    pub estado_id: i64,
    /// Estado eléctrico efectivo en el instante de la consulta.
    pub estado: CellStatus,
    /// Origen de resolución (presente cuando el estado efectivo es `con_luz`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub origen_resolucion: Option<ResolutionOrigin>,
    /// Marca temporal efectiva de última actualización.
    pub ultima_actualizacion: DateTime<Utc>,
    /// Instante de expiración TTL de 12 h vigente (presente en falla activa).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub expiracion_ttl: Option<DateTime<Utc>>,
    /// Conteo de reportes del episodio activo (`0` al pasar a `con_luz`).
    pub reportes_episodio_count: u32,
    /// Franja habitual predominante en formato canónico ASCII (presente en falla activa si hay muestras).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub franja_habitual_predominante: Option<FranjaHabitual>,
    /// Mediana de `tiempo_estimado_horas` del episodio activo (presente si hay muestras).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tiempo_estimado_mediana: Option<f64>,
    /// Cantidad de muestras de `tiempo_estimado_horas` del episodio activo (`0` al pasar a `con_luz`).
    pub tiempo_estimado_muestras: u32,
}

/// Representación compacta de un elemento agregado (`h3_res7`, `parroquia`, `municipio` o `estado`).
///
/// Jamás colapsa `origen_resolucion` a un único valor (RF-13).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MapAggregatedItem {
    /// Identificador territorial numérico (como texto) o índice hexadecimal `h3_res7`.
    pub id: String,
    /// Código oficial HDX/OCHA (`pcode`), presente en niveles administrativos.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pcode: Option<String>,
    /// Nombre oficial del territorio, presente en niveles administrativos.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub nombre: Option<String>,
    /// Estado predominante derivado por severidad máxima (`sin_luz_confirmado > sin_luz_probable > con_luz > sin_datos`).
    pub estado: CellStatus,
    /// Conteos explícitos por estado efectivo.
    pub conteos: AggregatedCounts,
    /// Porcentaje de afectación sobre `celdas_con_datos` redondeado a 2 decimales (`0.0` si `0`).
    pub porcentaje_afectacion: f64,
    /// Marca temporal más reciente de actualización (`None` cuando el territorio está en `sin_datos`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ultima_actualizacion: Option<DateTime<Utc>>,
}

/// Salida lista para respuesta HTTP condicional (`200 OK` o `304 Not Modified`).
#[derive(Debug, Clone)]
pub struct MapStateOutput {
    /// Etiqueta `ETag` compacta y determinista.
    pub etag: String,
    /// Cuerpo JSON compacto ya serializado.
    pub body_json: Arc<[u8]>,
    /// Segundos anunciados en `Cache-Control: public, max-age=<secs>`.
    pub cache_max_age_secs: u64,
}

/// Servicio de aplicación para consultas de estado del mapa con caché `moka` y `ETag` (RF-09, RF-13, RF-16).
#[derive(Clone)]
pub struct MapService {
    clock: Arc<dyn Clock>,
    repository: Arc<dyn MapQueryRepository>,
    cache: Arc<dyn MapCache>,
    bbox_limits: BboxLimits,
}

impl MapService {
    /// Construye un [`MapService`] inyectando reloj, repositorio, caché versionada y límites de área.
    pub fn new(
        clock: Arc<dyn Clock>,
        repository: Arc<dyn MapQueryRepository>,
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

    /// Valida parámetros, consulta caché versionada con coherencia TTL y retorna el estado compacto del mapa.
    pub async fn get_map_state(
        &self,
        raw_level: &str,
        raw_bbox: Option<&str>,
    ) -> Result<MapStateOutput, ApplicationError> {
        let level = MapLevel::from_str(raw_level.trim())?;
        let bbox = self.parse_and_validate_bbox(level, raw_bbox)?;

        let now = self.clock.now();
        let cache_key = canonical_cache_key(level, bbox);
        let max_age_secs = self.cache.max_age_secs();

        if let Some(hit) = self.cache.get(&cache_key, now).await {
            return Ok(MapStateOutput {
                etag: hit.etag,
                body_json: hit.body_json,
                cache_max_age_secs: max_age_secs,
            });
        }

        // Captura state_version antes de tocar BD para evitar envenenamiento de caché ante escrituras concurrentes.
        let version_before = self.cache.state_version();
        let (items, earliest_next_ttl) = self.query_items(level, bbox, now).await?;

        // Calcula ETag determinista sobre state_version + (level, items) (excluyendo `generado_at`
        // para que lecturas idénticas tras expirar `moka` sigan produciendo 304 Not Modified).
        let canonical_content =
            serde_json::to_vec(&(&level, &items)).map_err(|err| ApplicationError::Internal {
                message: format!("failed to serialize map items for ETag calculation: {err}"),
            })?;
        let etag = InMemoryMapCache::compute_etag(version_before, &canonical_content);

        let response = MapStateResponse {
            level,
            generado_at: now,
            items,
        };
        let serialized =
            serde_json::to_vec(&response).map_err(|err| ApplicationError::Internal {
                message: format!("failed to serialize map state response: {err}"),
            })?;
        let body_json: Arc<[u8]> = Arc::from(serialized.into_boxed_slice());

        self.cache
            .insert(
                cache_key,
                MapCacheEntry {
                    state_version: version_before,
                    etag: etag.clone(),
                    body_json: Arc::clone(&body_json),
                    earliest_next_ttl,
                },
            )
            .await;

        Ok(MapStateOutput {
            etag,
            body_json,
            cache_max_age_secs: max_age_secs,
        })
    }

    fn parse_and_validate_bbox(
        &self,
        level: MapLevel,
        raw_bbox: Option<&str>,
    ) -> Result<Option<BoundingBox>, DomainError> {
        match raw_bbox {
            None => {
                if level.requires_bbox() {
                    Err(DomainError::validation(
                        "bbox",
                        "bbox query parameter is required for h3_res7 and h3_res8 levels",
                    ))
                } else {
                    Ok(None)
                }
            }
            Some(raw) => {
                let parsed = BoundingBox::parse_csv(raw)?;
                let validated =
                    validate_bbox(parsed, BboxScope::MapLevel(level), &self.bbox_limits)?;
                Ok(Some(validated))
            }
        }
    }

    async fn query_items(
        &self,
        level: MapLevel,
        bbox: Option<BoundingBox>,
        now: DateTime<Utc>,
    ) -> Result<(Vec<MapStateItem>, Option<DateTime<Utc>>), ApplicationError> {
        match level {
            MapLevel::H3Res8 => {
                let Some(validated_bbox) = bbox else {
                    return Err(DomainError::validation(
                        "bbox",
                        "bbox query parameter is required for h3_res8 level",
                    )
                    .into());
                };
                let rows = self
                    .repository
                    .fetch_h3_res8_in_bbox(validated_bbox)
                    .await?;
                let mut earliest_next_ttl: Option<DateTime<Utc>> = None;
                let mut items = Vec::with_capacity(rows.len());

                for row in rows {
                    let effective = effective_cell_state(Some(&row.state), now);
                    if effective.estado == CellStatus::SinDatos {
                        continue;
                    }

                    if effective.estado.is_outage() {
                        if let Some(ttl) = effective.expiracion_ttl_at {
                            earliest_next_ttl = Some(match earliest_next_ttl {
                                Some(current) => current.min(ttl),
                                None => ttl,
                            });
                        }
                    }

                    let ultima_actualizacion = effective
                        .ultima_actualizacion_at
                        .unwrap_or(row.state.ultima_actualizacion_at);

                    let is_active_outage = effective.estado.is_outage();
                    let item = MapH3Res8Item {
                        id: row.h3_res8,
                        h3_res7: row.h3_res7,
                        parroquia_id: row.parroquia_id,
                        municipio_id: row.municipio_id,
                        estado_id: row.estado_id,
                        estado: effective.estado,
                        origen_resolucion: if effective.estado == CellStatus::ConLuz {
                            effective.origen_resolucion
                        } else {
                            None
                        },
                        ultima_actualizacion,
                        expiracion_ttl: if is_active_outage {
                            effective.expiracion_ttl_at
                        } else {
                            None
                        },
                        reportes_episodio_count: if is_active_outage {
                            effective.metrics.reportes_episodio_count
                        } else {
                            0
                        },
                        franja_habitual_predominante: if is_active_outage {
                            effective.metrics.franja_predominante
                        } else {
                            None
                        },
                        tiempo_estimado_mediana: if is_active_outage {
                            effective.metrics.tiempo_estimado_mediana
                        } else {
                            None
                        },
                        tiempo_estimado_muestras: if is_active_outage {
                            effective.metrics.tiempo_estimado_muestras
                        } else {
                            0
                        },
                    };
                    items.push(MapStateItem::H3Res8(item));
                }

                Ok((items, earliest_next_ttl))
            }
            MapLevel::H3Res7 => {
                let Some(validated_bbox) = bbox else {
                    return Err(DomainError::validation(
                        "bbox",
                        "bbox query parameter is required for h3_res7 level",
                    )
                    .into());
                };
                let rows = self
                    .repository
                    .fetch_h3_res7_in_bbox(validated_bbox, now)
                    .await?;
                let mut earliest_next_ttl: Option<DateTime<Utc>> = None;
                let mut items = Vec::with_capacity(rows.len());

                for row in rows {
                    let agg = aggregate_cell_counts(
                        row.sin_luz_confirmado,
                        row.sin_luz_probable,
                        row.con_luz,
                    );
                    if agg.celdas_con_datos == 0 {
                        continue;
                    }
                    if let Some(ttl) = row.earliest_next_ttl {
                        earliest_next_ttl = Some(match earliest_next_ttl {
                            Some(current) => current.min(ttl),
                            None => ttl,
                        });
                    }
                    items.push(MapStateItem::Aggregated(MapAggregatedItem {
                        id: row.h3_res7.to_string(),
                        pcode: None,
                        nombre: None,
                        estado: agg.estado,
                        conteos: AggregatedCounts {
                            sin_luz_confirmado: agg.sin_luz_confirmado,
                            sin_luz_probable: agg.sin_luz_probable,
                            con_luz: agg.con_luz,
                            celdas_con_datos: agg.celdas_con_datos,
                        },
                        porcentaje_afectacion: agg.porcentaje_afectacion,
                        ultima_actualizacion: Some(row.ultima_actualizacion_at),
                    }));
                }

                Ok((items, earliest_next_ttl))
            }
            MapLevel::Estado => self.query_admin_items(AdminLevel::Estado, bbox, now).await,
            MapLevel::Municipio => {
                self.query_admin_items(AdminLevel::Municipio, bbox, now)
                    .await
            }
            MapLevel::Parroquia => {
                self.query_admin_items(AdminLevel::Parroquia, bbox, now)
                    .await
            }
        }
    }

    async fn query_admin_items(
        &self,
        admin_level: AdminLevel,
        bbox: Option<BoundingBox>,
        now: DateTime<Utc>,
    ) -> Result<(Vec<MapStateItem>, Option<DateTime<Utc>>), ApplicationError> {
        let rows = self
            .repository
            .fetch_admin_territories(admin_level, bbox, now)
            .await?;
        let mut earliest_next_ttl: Option<DateTime<Utc>> = None;
        let mut items = Vec::with_capacity(rows.len());

        for row in rows {
            let agg =
                aggregate_cell_counts(row.sin_luz_confirmado, row.sin_luz_probable, row.con_luz);
            if let Some(ttl) = row.earliest_next_ttl {
                earliest_next_ttl = Some(match earliest_next_ttl {
                    Some(current) => current.min(ttl),
                    None => ttl,
                });
            }
            let ultima_actualizacion = if agg.celdas_con_datos == 0 {
                None
            } else {
                row.ultima_actualizacion_at
            };
            items.push(MapStateItem::Aggregated(MapAggregatedItem {
                id: row.id.to_string(),
                pcode: Some(row.pcode),
                nombre: Some(row.nombre),
                estado: agg.estado,
                conteos: AggregatedCounts {
                    sin_luz_confirmado: agg.sin_luz_confirmado,
                    sin_luz_probable: agg.sin_luz_probable,
                    con_luz: agg.con_luz,
                    celdas_con_datos: agg.celdas_con_datos,
                },
                porcentaje_afectacion: agg.porcentaje_afectacion,
                ultima_actualizacion,
            }));
        }

        Ok((items, earliest_next_ttl))
    }
}

impl fmt::Debug for MapService {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("MapService")
            .field("bbox_limits", &self.bbox_limits)
            .finish_non_exhaustive()
    }
}

fn canonical_cache_key(level: MapLevel, bbox: Option<BoundingBox>) -> String {
    match bbox {
        None => format!("{}:all", level.as_str()),
        Some(b) => {
            let norm = |v: f64| {
                if v == 0.0 {
                    0.0_f64.to_bits()
                } else {
                    v.to_bits()
                }
            };
            format!(
                "{}:{:016x},{:016x},{:016x},{:016x}",
                level.as_str(),
                norm(b.min_lng),
                norm(b.min_lat),
                norm(b.max_lng),
                norm(b.max_lat),
            )
        }
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::RwLock;
    use std::time::Duration as StdDuration;

    use chrono::{Duration, TimeZone};

    use super::*;
    use crate::application::ports::{
        AggregatedH3Res7Row, AggregatedTerritoryRow, BoxFuture, StateInvalidator, StoredH3CellRow,
    };
    use crate::domain::ttl::CellStateRecord;
    use crate::domain::types::{EpisodeMetrics, GeoPoint};

    struct MutableClock(RwLock<DateTime<Utc>>);

    impl MutableClock {
        fn new(initial: DateTime<Utc>) -> Self {
            Self(RwLock::new(initial))
        }

        fn set(&self, next: DateTime<Utc>) {
            *self.0.write().expect("clock lock") = next;
        }
    }

    impl Clock for MutableClock {
        fn now(&self) -> DateTime<Utc> {
            *self.0.read().expect("clock lock")
        }
    }

    struct StubMapRepo {
        h3_res8_rows: Vec<StoredH3CellRow>,
        h3_res7_rows: Vec<AggregatedH3Res7Row>,
        admin_rows: Vec<AggregatedTerritoryRow>,
        calls: AtomicUsize,
    }

    impl StubMapRepo {
        fn with_res8(rows: Vec<StoredH3CellRow>) -> Self {
            Self {
                h3_res8_rows: rows,
                h3_res7_rows: Vec::new(),
                admin_rows: Vec::new(),
                calls: AtomicUsize::new(0),
            }
        }
    }

    impl MapQueryRepository for StubMapRepo {
        fn fetch_h3_res8_in_bbox(
            &self,
            _bbox: BoundingBox,
        ) -> BoxFuture<'_, Result<Vec<StoredH3CellRow>, ApplicationError>> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            let rows = self.h3_res8_rows.clone();
            Box::pin(async move { Ok(rows) })
        }

        fn fetch_h3_res7_in_bbox(
            &self,
            _bbox: BoundingBox,
            _now: DateTime<Utc>,
        ) -> BoxFuture<'_, Result<Vec<AggregatedH3Res7Row>, ApplicationError>> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            let rows = self.h3_res7_rows.clone();
            Box::pin(async move { Ok(rows) })
        }

        fn fetch_admin_territories(
            &self,
            _level: AdminLevel,
            _bbox: Option<BoundingBox>,
            _now: DateTime<Utc>,
        ) -> BoxFuture<'_, Result<Vec<AggregatedTerritoryRow>, ApplicationError>> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            let rows = self.admin_rows.clone();
            Box::pin(async move { Ok(rows) })
        }
    }

    fn ts(hour: u32, min: u32, sec: u32) -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 6, 15, hour, min, sec)
            .single()
            .expect("valid timestamp")
    }

    #[tokio::test]
    async fn validates_level_and_bbox_before_hitting_repository() {
        let clock = Arc::new(MutableClock::new(ts(12, 0, 0)));
        let repo = Arc::new(StubMapRepo::with_res8(Vec::new()));
        let cache = Arc::new(InMemoryMapCache::default());
        let service = MapService::new(clock, repo.clone(), cache, BboxLimits::default());

        // Nivel inválido -> VALIDATION_ERROR.
        assert!(matches!(
            service.get_map_state("sector", None).await,
            Err(ApplicationError::Domain(DomainError::Validation {
                field: "level",
                ..
            }))
        ));

        // H3 sin bbox -> VALIDATION_ERROR.
        assert!(matches!(
            service.get_map_state("h3_res8", None).await,
            Err(ApplicationError::Domain(DomainError::Validation {
                field: "bbox",
                ..
            }))
        ));
        assert!(matches!(
            service.get_map_state("h3_res7", None).await,
            Err(ApplicationError::Domain(DomainError::Validation {
                field: "bbox",
                ..
            }))
        ));

        // Área excesiva para h3_res8 (> 0.5) -> VALIDATION_ERROR.
        assert!(matches!(
            service
                .get_map_state("h3_res8", Some("-67.0,10.0,-66.0,11.0"))
                .await,
            Err(ApplicationError::Domain(DomainError::Validation {
                field: "bbox",
                ..
            }))
        ));

        assert_eq!(repo.calls.load(Ordering::SeqCst), 0);
    }

    #[tokio::test]
    async fn caches_responses_and_invalidates_immediately_on_ttl_boundary_even_with_warm_cache() {
        let t0 = ts(10, 0, 0);
        let ttl_at = t0 + Duration::hours(12);
        let p = GeoPoint::new(10.495, -66.845).expect("valid Chacao coords");
        let h3_res8 = H3IndexRes8::from_point(p).expect("res8");
        let h3_res7 = h3_res8.parent_res7().expect("res7");

        let row = StoredH3CellRow {
            h3_res8,
            h3_res7,
            parroquia_id: 2,
            municipio_id: 2,
            estado_id: 2,
            state: CellStateRecord {
                estado: CellStatus::SinLuzConfirmado,
                origen_resolucion: None,
                episodio_id: 1,
                ultimo_corte_declarado_at: Some(t0),
                ultimo_corte_recibido_at: Some(t0),
                expiracion_ttl_at: Some(ttl_at),
                ultimo_restablecimiento_at: None,
                ultima_actualizacion_at: t0,
                metrics: EpisodeMetrics {
                    reportes_episodio_count: 3,
                    franja_predominante: Some(FranjaHabitual::Noche),
                    tiempo_estimado_mediana: Some(4.5),
                    tiempo_estimado_muestras: 2,
                },
            },
        };

        let clock = Arc::new(MutableClock::new(t0 + Duration::minutes(10)));
        let repo = Arc::new(StubMapRepo::with_res8(vec![row]));
        // TTL moka amplio (60s) para confirmar que la expiración TTL de dominio rompe caché al instante.
        let cache = Arc::new(InMemoryMapCache::new(StdDuration::from_secs(60), 100));
        let service = MapService::new(
            clock.clone(),
            repo.clone(),
            cache.clone(),
            BboxLimits::default(),
        );

        let bbox = Some("-66.90,10.45,-66.80,10.55");

        // 1. Primera lectura: cache miss -> consulta repo (1), devuelve falla activa con métricas.
        let out1 = service
            .get_map_state("h3_res8", bbox)
            .await
            .expect("first map query");
        assert_eq!(repo.calls.load(Ordering::SeqCst), 1);
        let parsed1: MapStateResponse = serde_json::from_slice(&out1.body_json).expect("json");
        assert_eq!(parsed1.items.len(), 1);
        match &parsed1.items[0] {
            MapStateItem::H3Res8(cell) => {
                assert_eq!(cell.estado, CellStatus::SinLuzConfirmado);
                assert_eq!(cell.origen_resolucion, None);
                assert_eq!(cell.reportes_episodio_count, 3);
                assert_eq!(
                    cell.franja_habitual_predominante,
                    Some(FranjaHabitual::Noche)
                );
                assert_eq!(cell.tiempo_estimado_mediana, Some(4.5));
                assert_eq!(cell.tiempo_estimado_muestras, 2);
                assert_eq!(cell.expiracion_ttl, Some(ttl_at));
            }
            MapStateItem::Aggregated(_) => panic!("expected H3Res8 item"),
        }

        // 2. Segunda lectura antes del TTL -> cache hit (repo sigue en 1) y mismo ETag.
        let out2 = service
            .get_map_state("h3_res8", bbox)
            .await
            .expect("cached map query");
        assert_eq!(repo.calls.load(Ordering::SeqCst), 1);
        assert_eq!(out2.etag, out1.etag);

        // 3. Avanzamos el reloj al instante exacto de TTL (sin correr worker ni invalidar caché) ->
        //    la caché detecta now >= earliest_next_ttl, reconsulta repo (2) y entrega con_luz + ttl_automatico + nuevo ETag!
        clock.set(ttl_at);
        let out3 = service
            .get_map_state("h3_res8", bbox)
            .await
            .expect("post-ttl map query");
        assert_eq!(repo.calls.load(Ordering::SeqCst), 2);
        assert_ne!(out3.etag, out1.etag);

        let parsed3: MapStateResponse = serde_json::from_slice(&out3.body_json).expect("json");
        match &parsed3.items[0] {
            MapStateItem::H3Res8(cell) => {
                assert_eq!(cell.estado, CellStatus::ConLuz);
                assert_eq!(
                    cell.origen_resolucion,
                    Some(ResolutionOrigin::TtlAutomatico)
                );
                assert_eq!(cell.expiracion_ttl, None);
                assert_eq!(cell.reportes_episodio_count, 0);
                assert_eq!(cell.franja_habitual_predominante, None);
                assert_eq!(cell.tiempo_estimado_mediana, None);
                assert_eq!(cell.tiempo_estimado_muestras, 0);
            }
            MapStateItem::Aggregated(_) => panic!("expected H3Res8 item"),
        }

        // 4. Invalidación explícita avanza state_version y genera nuevo ETag.
        cache.invalidate_map_state();
        let out4 = service
            .get_map_state("h3_res8", bbox)
            .await
            .expect("post-invalidation map query");
        assert_eq!(repo.calls.load(Ordering::SeqCst), 3);
        assert_ne!(out4.etag, out3.etag);
    }
}
