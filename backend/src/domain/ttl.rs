//! Motor puro de auto-restablecimiento por TTL (12 horas) y detección de reportes retroactivos (RF-09, RF-10).

use chrono::{DateTime, Duration, Utc};

use crate::domain::types::{CellStatus, EpisodeMetrics, ResolutionOrigin};

/// Duración por defecto del TTL de auto-restablecimiento en horas (RF-09).
pub const DEFAULT_TTL_HOURS: u32 = 12;

/// Estado materializado de una celda H3 de resolución 8 (equivalente de dominio a `celdas_h3_estado`).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct CellStateRecord {
    /// Estado eléctrico almacenado de la celda.
    pub estado: CellStatus,
    /// Origen de resolución cuando la celda se encuentra en `con_luz`.
    pub origen_resolucion: Option<ResolutionOrigin>,
    /// Identificador incremental del episodio de falla actual o más reciente.
    pub episodio_id: i64,
    /// Marca temporal declarada de referencia del corte más reciente del episodio.
    pub ultimo_corte_declarado_at: Option<DateTime<Utc>>,
    /// Marca temporal de recepción en servidor del último corte del episodio.
    pub ultimo_corte_recibido_at: Option<DateTime<Utc>>,
    /// Instante en el que expira automáticamente el episodio de falla activo.
    pub expiracion_ttl_at: Option<DateTime<Utc>>,
    /// Marca temporal del último restablecimiento (comunitario o por expiración TTL).
    pub ultimo_restablecimiento_at: Option<DateTime<Utc>>,
    /// Última actualización del estado materializado de la celda.
    pub ultima_actualizacion_at: DateTime<Utc>,
    /// Métricas agregadas del episodio activo (reiniciadas al pasar a `con_luz`).
    pub metrics: EpisodeMetrics,
}

/// Vista efectiva de una celda H3 de resolución 8 tras evaluar la expiración TTL inmediata (RF-09).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct EffectiveCellView {
    /// Estado eléctrico efectivo en el instante evaluado.
    pub estado: CellStatus,
    /// Origen de resolución cuando el estado efectivo es `con_luz`.
    pub origen_resolucion: Option<ResolutionOrigin>,
    /// Identificador del último episodio conocido (`0` si nunca ha tenido reportes).
    pub episodio_id: i64,
    /// Última hora declarada de corte conocida.
    pub ultimo_corte_declarado_at: Option<DateTime<Utc>>,
    /// Última hora de recepción de corte conocida.
    pub ultimo_corte_recibido_at: Option<DateTime<Utc>>,
    /// Expiración TTL vigente (`None` si no hay episodio activo o ya expiró).
    pub expiracion_ttl_at: Option<DateTime<Utc>>,
    /// Instante del último restablecimiento efectivo.
    pub ultimo_restablecimiento_at: Option<DateTime<Utc>>,
    /// Instante efectivo de última actualización (`None` para `sin_datos`).
    pub ultima_actualizacion_at: Option<DateTime<Utc>>,
    /// Métricas efectivas del episodio activo (vacías si la celda está en `con_luz` o `sin_datos`).
    pub metrics: EpisodeMetrics,
    /// Indica si la vista se resolvió inmediatamente a `con_luz` por vencimiento del TTL.
    pub expired_by_ttl: bool,
}

/// Evalúa el estado efectivo de una celda H3 Res 8 aplicando consistencia inmediata de TTL (RF-09).
///
/// - Si la celda no existe (`None`), retorna `CellStatus::SinDatos`.
/// - Si la celda se encuentra en falla activa (`sin_luz_probable` o `sin_luz_confirmado`) y
///   `now >= expiracion_ttl_at`, retorna inmediatamente `CellStatus::ConLuz` con
///   `origen_resolucion = Some(ResolutionOrigin::TtlAutomatico)`, `expiracion_ttl_at = None`,
///   `ultimo_restablecimiento_at = expiracion_ttl_at` y métricas de episodio reiniciadas.
pub fn effective_cell_state(
    cell: Option<&CellStateRecord>,
    now: DateTime<Utc>,
) -> EffectiveCellView {
    let Some(record) = cell else {
        return EffectiveCellView {
            estado: CellStatus::SinDatos,
            origen_resolucion: None,
            episodio_id: 0,
            ultimo_corte_declarado_at: None,
            ultimo_corte_recibido_at: None,
            expiracion_ttl_at: None,
            ultimo_restablecimiento_at: None,
            ultima_actualizacion_at: None,
            metrics: EpisodeMetrics::empty(),
            expired_by_ttl: false,
        };
    };

    if record.estado.is_outage() {
        if let Some(expiracion_ttl) = record.expiracion_ttl_at {
            if now >= expiracion_ttl {
                return EffectiveCellView {
                    estado: CellStatus::ConLuz,
                    origen_resolucion: Some(ResolutionOrigin::TtlAutomatico),
                    episodio_id: record.episodio_id,
                    ultimo_corte_declarado_at: record.ultimo_corte_declarado_at,
                    ultimo_corte_recibido_at: record.ultimo_corte_recibido_at,
                    expiracion_ttl_at: None,
                    ultimo_restablecimiento_at: Some(expiracion_ttl),
                    ultima_actualizacion_at: Some(
                        expiracion_ttl.max(record.ultima_actualizacion_at),
                    ),
                    metrics: EpisodeMetrics::empty(),
                    expired_by_ttl: true,
                };
            }
        }
    }

    EffectiveCellView {
        estado: record.estado,
        origen_resolucion: record.origen_resolucion,
        episodio_id: record.episodio_id,
        ultimo_corte_declarado_at: record.ultimo_corte_declarado_at,
        ultimo_corte_recibido_at: record.ultimo_corte_recibido_at,
        expiracion_ttl_at: record.expiracion_ttl_at,
        ultimo_restablecimiento_at: record.ultimo_restablecimiento_at,
        ultima_actualizacion_at: Some(record.ultima_actualizacion_at),
        metrics: record.metrics,
        expired_by_ttl: false,
    }
}

/// Calcula el instante inicial de expiración TTL sumando `ttl_hours` a `hora_declarada` (RF-10).
pub fn compute_initial_ttl(hora_declarada: DateTime<Utc>, ttl_hours: u32) -> DateTime<Utc> {
    hora_declarada + Duration::hours(i64::from(ttl_hours))
}

/// Avanza la referencia declarada y la expiración TTL únicamente si `new_declared` es más reciente (RF-10).
///
/// Reportes tardíos (`new_declared <= current_ref_declared`) nunca acortan ni retroceden el TTL.
pub fn advance_ttl_if_newer(
    current_ref_declared: DateTime<Utc>,
    current_ttl: DateTime<Utc>,
    new_declared: DateTime<Utc>,
    ttl_hours: u32,
) -> (DateTime<Utc>, DateTime<Utc>) {
    if new_declared > current_ref_declared {
        let candidate_ttl = compute_initial_ttl(new_declared, ttl_hours);
        (new_declared, current_ttl.max(candidate_ttl))
    } else {
        (current_ref_declared, current_ttl)
    }
}

/// Determina si un reporte de caída es un antecedente retroactivo sobre una celda ya restablecida
/// comunitariamente (`hora_declarada <= ultimo_restablecimiento_at`, RF-10).
pub fn is_historical_retroactive_outage(
    effective: &EffectiveCellView,
    hora_declarada: DateTime<Utc>,
) -> bool {
    effective.estado == CellStatus::ConLuz
        && effective.origen_resolucion == Some(ResolutionOrigin::Comunitario)
        && effective
            .ultimo_restablecimiento_at
            .is_some_and(|restored_at| hora_declarada <= restored_at)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::types::FranjaHabitual;
    use chrono::TimeZone;

    fn utc(hour: u32, min: u32, sec: u32) -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 6, 15, hour, min, sec)
            .single()
            .expect("valid timestamp")
    }

    fn active_outage_record(
        estado: CellStatus,
        declared: DateTime<Utc>,
        received: DateTime<Utc>,
        ttl: DateTime<Utc>,
    ) -> CellStateRecord {
        CellStateRecord {
            estado,
            origen_resolucion: None,
            episodio_id: 3,
            ultimo_corte_declarado_at: Some(declared),
            ultimo_corte_recibido_at: Some(received),
            expiracion_ttl_at: Some(ttl),
            ultimo_restablecimiento_at: None,
            ultima_actualizacion_at: received,
            metrics: EpisodeMetrics {
                reportes_episodio_count: 2,
                franja_predominante: Some(FranjaHabitual::Noche),
                tiempo_estimado_mediana: Some(4.0),
                tiempo_estimado_muestras: 1,
            },
        }
    }

    #[test]
    fn effective_state_returns_sin_datos_when_cell_is_none() {
        let view = effective_cell_state(None, utc(12, 0, 0));
        assert_eq!(view.estado, CellStatus::SinDatos);
        assert_eq!(view.origen_resolucion, None);
        assert_eq!(view.episodio_id, 0);
        assert_eq!(view.expiracion_ttl_at, None);
        assert_eq!(view.ultimo_restablecimiento_at, None);
        assert_eq!(view.ultima_actualizacion_at, None);
        assert_eq!(view.metrics, EpisodeMetrics::empty());
        assert!(!view.expired_by_ttl);
    }

    #[test]
    fn effective_state_keeps_active_outage_one_second_before_ttl() {
        let declared = utc(8, 0, 0);
        let ttl = compute_initial_ttl(declared, DEFAULT_TTL_HOURS);
        let rec = active_outage_record(CellStatus::SinLuzConfirmado, declared, utc(8, 5, 0), ttl);

        let view = effective_cell_state(Some(&rec), ttl - Duration::seconds(1));
        assert_eq!(view.estado, CellStatus::SinLuzConfirmado);
        assert_eq!(view.origen_resolucion, None);
        assert_eq!(view.expiracion_ttl_at, Some(ttl));
        assert_eq!(view.metrics, rec.metrics);
        assert!(!view.expired_by_ttl);
    }

    #[test]
    fn effective_state_expires_immediately_at_exact_ttl_boundary() {
        let declared = utc(8, 0, 0);
        let ttl = compute_initial_ttl(declared, DEFAULT_TTL_HOURS);
        let rec = active_outage_record(CellStatus::SinLuzConfirmado, declared, utc(8, 5, 0), ttl);

        let view = effective_cell_state(Some(&rec), ttl);
        assert_eq!(view.estado, CellStatus::ConLuz);
        assert_eq!(
            view.origen_resolucion,
            Some(ResolutionOrigin::TtlAutomatico)
        );
        assert_eq!(view.episodio_id, 3);
        assert_eq!(view.expiracion_ttl_at, None);
        assert_eq!(view.ultimo_restablecimiento_at, Some(ttl));
        assert_eq!(view.ultima_actualizacion_at, Some(ttl));
        assert_eq!(view.metrics, EpisodeMetrics::empty());
        assert!(view.expired_by_ttl);
    }

    #[test]
    fn effective_state_expires_probable_after_ttl() {
        let declared = utc(6, 0, 0);
        let ttl = compute_initial_ttl(declared, DEFAULT_TTL_HOURS);
        let rec = active_outage_record(CellStatus::SinLuzProbable, declared, utc(6, 1, 0), ttl);

        let view = effective_cell_state(Some(&rec), ttl + Duration::minutes(30));
        assert_eq!(view.estado, CellStatus::ConLuz);
        assert_eq!(
            view.origen_resolucion,
            Some(ResolutionOrigin::TtlAutomatico)
        );
        assert_eq!(view.ultimo_restablecimiento_at, Some(ttl));
        assert_eq!(view.expiracion_ttl_at, None);
        assert_eq!(view.metrics, EpisodeMetrics::empty());
        assert!(view.expired_by_ttl);
    }

    #[test]
    fn effective_state_preserves_con_luz_comunitario() {
        let restored_at = utc(14, 0, 0);
        let rec = CellStateRecord {
            estado: CellStatus::ConLuz,
            origen_resolucion: Some(ResolutionOrigin::Comunitario),
            episodio_id: 2,
            ultimo_corte_declarado_at: Some(utc(10, 0, 0)),
            ultimo_corte_recibido_at: Some(utc(10, 2, 0)),
            expiracion_ttl_at: None,
            ultimo_restablecimiento_at: Some(restored_at),
            ultima_actualizacion_at: restored_at,
            metrics: EpisodeMetrics::empty(),
        };

        let view = effective_cell_state(Some(&rec), utc(16, 0, 0));
        assert_eq!(view.estado, CellStatus::ConLuz);
        assert_eq!(view.origen_resolucion, Some(ResolutionOrigin::Comunitario));
        assert_eq!(view.ultimo_restablecimiento_at, Some(restored_at));
        assert!(!view.expired_by_ttl);
    }

    #[test]
    fn compute_initial_ttl_adds_configured_hours_to_past_declared_time() {
        let declared = utc(3, 30, 0);
        let ttl = compute_initial_ttl(declared, DEFAULT_TTL_HOURS);
        assert_eq!(ttl, utc(15, 30, 0));
    }

    #[test]
    fn advance_ttl_advances_only_on_strictly_newer_declared_time() {
        let ref_declared = utc(10, 0, 0);
        let current_ttl = compute_initial_ttl(ref_declared, DEFAULT_TTL_HOURS);

        // Newer declared time advances both reference and TTL.
        let newer = utc(10, 45, 0);
        let (next_ref, next_ttl) =
            advance_ttl_if_newer(ref_declared, current_ttl, newer, DEFAULT_TTL_HOURS);
        assert_eq!(next_ref, newer);
        assert_eq!(next_ttl, utc(22, 45, 0));

        // Equal declared time does not change TTL.
        let (same_ref, same_ttl) =
            advance_ttl_if_newer(ref_declared, current_ttl, ref_declared, DEFAULT_TTL_HOURS);
        assert_eq!(same_ref, ref_declared);
        assert_eq!(same_ttl, current_ttl);

        // Older (late) declared time never shortens or rewinds TTL.
        let older = utc(9, 15, 0);
        let (kept_ref, kept_ttl) =
            advance_ttl_if_newer(ref_declared, current_ttl, older, DEFAULT_TTL_HOURS);
        assert_eq!(kept_ref, ref_declared);
        assert_eq!(kept_ttl, current_ttl);
    }

    #[test]
    fn retroactive_outage_detection_requires_comunitario_con_luz_and_declared_le_restored() {
        let restored_at = utc(14, 0, 0);
        let comunitario_view = EffectiveCellView {
            estado: CellStatus::ConLuz,
            origen_resolucion: Some(ResolutionOrigin::Comunitario),
            episodio_id: 1,
            ultimo_corte_declarado_at: Some(utc(12, 0, 0)),
            ultimo_corte_recibido_at: Some(utc(12, 1, 0)),
            expiracion_ttl_at: None,
            ultimo_restablecimiento_at: Some(restored_at),
            ultima_actualizacion_at: Some(restored_at),
            metrics: EpisodeMetrics::empty(),
            expired_by_ttl: false,
        };

        // Strictly before restoration -> historical.
        assert!(is_historical_retroactive_outage(
            &comunitario_view,
            utc(13, 59, 59)
        ));
        // Exact boundary equal to restoration -> historical.
        assert!(is_historical_retroactive_outage(
            &comunitario_view,
            restored_at
        ));
        // Strictly after restoration -> new outage, NOT historical.
        assert!(!is_historical_retroactive_outage(
            &comunitario_view,
            utc(14, 0, 1)
        ));

        // TTL automatic resolution -> NOT considered historical retroactive.
        let ttl_view = EffectiveCellView {
            origen_resolucion: Some(ResolutionOrigin::TtlAutomatico),
            ..comunitario_view
        };
        assert!(!is_historical_retroactive_outage(&ttl_view, utc(13, 0, 0)));

        // SinDatos -> NOT historical.
        let sin_datos = effective_cell_state(None, utc(14, 0, 0));
        assert!(!is_historical_retroactive_outage(&sin_datos, utc(13, 0, 0)));
    }
}
