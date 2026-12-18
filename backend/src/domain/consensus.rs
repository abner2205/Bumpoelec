//! Motor puro de consenso en modo sensible para transiciones de celdas H3 Res 8 (RF-06, RF-07, RF-08).

use std::collections::HashSet;

use chrono::{DateTime, Duration, Utc};

use crate::domain::aggregation::{compute_episode_metrics, EpisodeReportSample};
use crate::domain::ttl::{
    advance_ttl_if_newer, compute_initial_ttl, effective_cell_state,
    is_historical_retroactive_outage, CellStateRecord, EffectiveCellView, DEFAULT_TTL_HOURS,
};
use crate::domain::types::{
    CellStatus, EpisodeMetrics, FranjaHabitual, ReportKind, ResolutionOrigin,
};

/// Duración de la ventana deslizante de consenso en minutos (RF-06, RF-07).
pub const CONSENSUS_WINDOW_MINUTES: i64 = 45;
/// Dispositivos distintos mínimos en ventana deslizante para elevar caída a `sin_luz_confirmado`.
pub const CONFIRM_OUTAGE_DISTINCT_DEVICES: usize = 2;
/// Dispositivos distintos mínimos en ventana deslizante para cerrar `sin_luz_confirmado`.
pub const CONFIRM_RESTORATION_DISTINCT_DEVICES: usize = 2;

/// Hash criptográfico de 32 bytes (`HMAC-SHA256`) de un dispositivo anónimo.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct DeviceHash(pub [u8; 32]);

impl DeviceHash {
    /// Construye un [`DeviceHash`] a partir de un arreglo de 32 bytes.
    pub const fn new(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }

    /// Devuelve la referencia a los 32 bytes del hash.
    pub const fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

/// Parámetros configurables del motor de consenso y TTL.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ConsensusConfig {
    /// Duración del TTL de auto-restablecimiento en horas (default `12`).
    pub ttl_hours: u32,
    /// Ventana deslizante de consenso en minutos sobre hora de recepción del servidor (default `45`).
    pub consensus_window_minutes: i64,
    /// Mínimo de dispositivos distintos para confirmar una caída (default `2`).
    pub confirm_outage_distinct_devices: usize,
    /// Mínimo de dispositivos distintos para confirmar un restablecimiento desde `sin_luz_confirmado` (default `2`).
    pub confirm_restoration_distinct_devices: usize,
}

impl Default for ConsensusConfig {
    fn default() -> Self {
        Self {
            ttl_hours: DEFAULT_TTL_HOURS,
            consensus_window_minutes: CONSENSUS_WINDOW_MINUTES,
            confirm_outage_distinct_devices: CONFIRM_OUTAGE_DISTINCT_DEVICES,
            confirm_restoration_distinct_devices: CONFIRM_RESTORATION_DISTINCT_DEVICES,
        }
    }
}

/// Evento no histórico perteneciente al episodio activo de una celda.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct EpisodeEventSummary {
    /// Hash del dispositivo anónimo que reportó el evento.
    pub device_hash: DeviceHash,
    /// Tipo de evento (`caida` o `restablecimiento`).
    pub kind: ReportKind,
    /// Hora de recepción del evento en el servidor.
    pub received_at: DateTime<Utc>,
    /// Franja habitual reportada (opcional, relevante en `caida`).
    pub franja_habitual: Option<FranjaHabitual>,
    /// Tiempo estimado de restablecimiento en horas (opcional, relevante en `caida`).
    pub tiempo_estimado_horas: Option<f64>,
}

/// Datos de un nuevo evento de caída eléctrica a evaluar por el motor de consenso.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct OutageEventInput {
    /// Hash del dispositivo anónimo que envía el reporte.
    pub device_hash: DeviceHash,
    /// Hora declarada efectiva del corte (ya validada y normalizada).
    pub hora_declarada_at: DateTime<Utc>,
    /// Hora de recepción del reporte en el servidor.
    pub received_at: DateTime<Utc>,
    /// Franja habitual reportada (opcional).
    pub franja_habitual: Option<FranjaHabitual>,
    /// Tiempo estimado de restablecimiento en horas (opcional).
    pub tiempo_estimado_horas: Option<f64>,
}

/// Datos de un nuevo evento de restablecimiento a evaluar por el motor de consenso.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct RestorationEventInput {
    /// Hash del dispositivo anónimo que envía el reporte.
    pub device_hash: DeviceHash,
    /// Hora de recepción en el servidor (única referencia temporal para restablecimientos, RF-05).
    pub received_at: DateTime<Utc>,
}

/// Resultado de aplicar un reporte de caída sobre una celda H3 Res 8.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct OutageTransition {
    /// Nuevo estado materializado de la celda listo para persistir.
    pub next_state: CellStateRecord,
    /// Episodio al que pertenece el evento recién registrado.
    pub event_episodio_id: i64,
    /// `true` si el reporte se clasificó como antecedente histórico retroactivo (RF-10).
    pub solo_historico: bool,
}

/// Resultado de aplicar un reporte de restablecimiento sobre una celda H3 Res 8.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct RestorationTransition {
    /// Nuevo estado materializado de la celda listo para persistir.
    pub next_state: CellStateRecord,
    /// Episodio al que pertenece el evento recién registrado.
    pub event_episodio_id: i64,
    /// `true` si este reporte provocó la transición hacia `con_luz`.
    pub transitioned_to_con_luz: bool,
}

fn preserved_state(effective: &EffectiveCellView, fallback_now: DateTime<Utc>) -> CellStateRecord {
    CellStateRecord {
        estado: effective.estado,
        origen_resolucion: effective.origen_resolucion,
        episodio_id: effective.episodio_id,
        ultimo_corte_declarado_at: effective.ultimo_corte_declarado_at,
        ultimo_corte_recibido_at: effective.ultimo_corte_recibido_at,
        expiracion_ttl_at: effective.expiracion_ttl_at,
        ultimo_restablecimiento_at: effective.ultimo_restablecimiento_at,
        ultima_actualizacion_at: effective.ultima_actualizacion_at.unwrap_or(fallback_now),
        metrics: effective.metrics,
    }
}

fn restored_comunitario_state(
    effective: &EffectiveCellView,
    now: DateTime<Utc>,
) -> CellStateRecord {
    CellStateRecord {
        estado: CellStatus::ConLuz,
        origen_resolucion: Some(ResolutionOrigin::Comunitario),
        episodio_id: effective.episodio_id,
        ultimo_corte_declarado_at: effective.ultimo_corte_declarado_at,
        ultimo_corte_recibido_at: effective.ultimo_corte_recibido_at,
        expiracion_ttl_at: None,
        ultimo_restablecimiento_at: Some(now),
        ultima_actualizacion_at: now,
        metrics: EpisodeMetrics::empty(),
    }
}

/// Aplica un nuevo reporte de caída eléctrica al estado de una celda H3 Res 8 (RF-06, RF-08, RF-09, RF-10).
///
/// Evalúa primero `effective_cell_state(current_cell, input.received_at)` para garantizar
/// consistencia inmediata cuando el TTL de un episodio anterior ya haya vencido.
pub fn apply_outage_event(
    current_cell: Option<&CellStateRecord>,
    episode_events: &[EpisodeEventSummary],
    input: &OutageEventInput,
    config: ConsensusConfig,
) -> OutageTransition {
    let now = input.received_at;
    let effective = effective_cell_state(current_cell, now);

    // RF-10: Reporte retroactivo tras un restablecimiento comunitario se registra solo como
    // antecedente histórico sin degradar `con_luz` ni abrir un nuevo episodio.
    if is_historical_retroactive_outage(&effective, input.hora_declarada_at) {
        return OutageTransition {
            next_state: preserved_state(&effective, now),
            event_episodio_id: effective.episodio_id,
            solo_historico: true,
        };
    }

    match effective.estado {
        CellStatus::SinDatos | CellStatus::ConLuz => {
            let next_episodio_id = effective.episodio_id.saturating_add(1);
            let ttl = compute_initial_ttl(input.hora_declarada_at, config.ttl_hours);
            let metrics = compute_episode_metrics(&[EpisodeReportSample {
                hora_recibida_at: now,
                franja_habitual: input.franja_habitual,
                tiempo_estimado_horas: input.tiempo_estimado_horas,
            }]);

            let next_state = CellStateRecord {
                estado: CellStatus::SinLuzProbable,
                origen_resolucion: None,
                episodio_id: next_episodio_id,
                ultimo_corte_declarado_at: Some(input.hora_declarada_at),
                ultimo_corte_recibido_at: Some(now),
                expiracion_ttl_at: Some(ttl),
                ultimo_restablecimiento_at: effective.ultimo_restablecimiento_at,
                ultima_actualizacion_at: now,
                metrics,
            };

            OutageTransition {
                next_state,
                event_episodio_id: next_episodio_id,
                solo_historico: false,
            }
        }
        CellStatus::SinLuzProbable | CellStatus::SinLuzConfirmado => {
            let (next_declared_ref, next_ttl) = match (
                effective.ultimo_corte_declarado_at,
                effective.expiracion_ttl_at,
            ) {
                (Some(ref_declared), Some(current_ttl)) => advance_ttl_if_newer(
                    ref_declared,
                    current_ttl,
                    input.hora_declarada_at,
                    config.ttl_hours,
                ),
                _ => (
                    input.hora_declarada_at,
                    compute_initial_ttl(input.hora_declarada_at, config.ttl_hours),
                ),
            };

            let next_status = if effective.estado == CellStatus::SinLuzConfirmado {
                CellStatus::SinLuzConfirmado
            } else {
                let window_start = now - Duration::minutes(config.consensus_window_minutes);
                let mut distinct_devices = HashSet::new();
                distinct_devices.insert(input.device_hash);
                for ev in episode_events {
                    if ev.kind == ReportKind::Caida
                        && ev.received_at >= window_start
                        && ev.received_at <= now
                    {
                        distinct_devices.insert(ev.device_hash);
                    }
                }
                if distinct_devices.len() >= config.confirm_outage_distinct_devices {
                    CellStatus::SinLuzConfirmado
                } else {
                    CellStatus::SinLuzProbable
                }
            };

            let mut samples = Vec::with_capacity(episode_events.len().saturating_add(1));
            for ev in episode_events {
                if ev.kind == ReportKind::Caida {
                    samples.push(EpisodeReportSample {
                        hora_recibida_at: ev.received_at,
                        franja_habitual: ev.franja_habitual,
                        tiempo_estimado_horas: ev.tiempo_estimado_horas,
                    });
                }
            }
            samples.push(EpisodeReportSample {
                hora_recibida_at: now,
                franja_habitual: input.franja_habitual,
                tiempo_estimado_horas: input.tiempo_estimado_horas,
            });
            let metrics = compute_episode_metrics(&samples);

            let last_received = effective
                .ultimo_corte_recibido_at
                .map_or(now, |prev| prev.max(now));

            let next_state = CellStateRecord {
                estado: next_status,
                origen_resolucion: None,
                episodio_id: effective.episodio_id,
                ultimo_corte_declarado_at: Some(next_declared_ref),
                ultimo_corte_recibido_at: Some(last_received),
                expiracion_ttl_at: Some(next_ttl),
                ultimo_restablecimiento_at: effective.ultimo_restablecimiento_at,
                ultima_actualizacion_at: now,
                metrics,
            };

            OutageTransition {
                next_state,
                event_episodio_id: effective.episodio_id,
                solo_historico: false,
            }
        }
    }
}

/// Aplica un nuevo reporte de restablecimiento al estado de una celda H3 Res 8 (RF-05, RF-07, RF-08, RF-09).
///
/// Utiliza exclusivamente la hora de recepción del servidor (`input.received_at`).
pub fn apply_restoration_event(
    current_cell: Option<&CellStateRecord>,
    episode_events: &[EpisodeEventSummary],
    input: &RestorationEventInput,
    config: ConsensusConfig,
) -> RestorationTransition {
    let now = input.received_at;
    let effective = effective_cell_state(current_cell, now);

    match effective.estado {
        CellStatus::SinDatos => RestorationTransition {
            next_state: restored_comunitario_state(&effective, now),
            event_episodio_id: effective.episodio_id,
            transitioned_to_con_luz: true,
        },
        CellStatus::ConLuz => RestorationTransition {
            next_state: restored_comunitario_state(&effective, now),
            event_episodio_id: effective.episodio_id,
            transitioned_to_con_luz: false,
        },
        CellStatus::SinLuzProbable => {
            let strictly_after_last_outage = effective
                .ultimo_corte_recibido_at
                .is_none_or(|last_outage| now > last_outage);

            if strictly_after_last_outage {
                RestorationTransition {
                    next_state: restored_comunitario_state(&effective, now),
                    event_episodio_id: effective.episodio_id,
                    transitioned_to_con_luz: true,
                }
            } else {
                RestorationTransition {
                    next_state: preserved_state(&effective, now),
                    event_episodio_id: effective.episodio_id,
                    transitioned_to_con_luz: false,
                }
            }
        }
        CellStatus::SinLuzConfirmado => {
            let window_start = now - Duration::minutes(config.consensus_window_minutes);
            let is_after_last_outage = |ts: DateTime<Utc>| {
                effective
                    .ultimo_corte_recibido_at
                    .is_none_or(|last_outage| ts > last_outage)
            };

            let mut distinct_devices = HashSet::new();
            if is_after_last_outage(now) {
                distinct_devices.insert(input.device_hash);
            }
            for ev in episode_events {
                if ev.kind == ReportKind::Restablecimiento
                    && ev.received_at >= window_start
                    && ev.received_at <= now
                    && is_after_last_outage(ev.received_at)
                {
                    distinct_devices.insert(ev.device_hash);
                }
            }

            if distinct_devices.len() >= config.confirm_restoration_distinct_devices {
                RestorationTransition {
                    next_state: restored_comunitario_state(&effective, now),
                    event_episodio_id: effective.episodio_id,
                    transitioned_to_con_luz: true,
                }
            } else {
                RestorationTransition {
                    next_state: preserved_state(&effective, now),
                    event_episodio_id: effective.episodio_id,
                    transitioned_to_con_luz: false,
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::TimeZone;

    fn dev(id: u8) -> DeviceHash {
        DeviceHash::new([id; 32])
    }

    fn utc(hour: u32, min: u32, sec: u32) -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 6, 15, hour, min, sec)
            .single()
            .expect("valid timestamp")
    }

    fn outage_input(
        device: DeviceHash,
        declared: DateTime<Utc>,
        received: DateTime<Utc>,
        franja: Option<FranjaHabitual>,
        est_hours: Option<f64>,
    ) -> OutageEventInput {
        OutageEventInput {
            device_hash: device,
            hora_declarada_at: declared,
            received_at: received,
            franja_habitual: franja,
            tiempo_estimado_horas: est_hours,
        }
    }

    fn restoration_input(device: DeviceHash, received: DateTime<Utc>) -> RestorationEventInput {
        RestorationEventInput {
            device_hash: device,
            received_at: received,
        }
    }

    fn event_from_outage(input: &OutageEventInput) -> EpisodeEventSummary {
        EpisodeEventSummary {
            device_hash: input.device_hash,
            kind: ReportKind::Caida,
            received_at: input.received_at,
            franja_habitual: input.franja_habitual,
            tiempo_estimado_horas: input.tiempo_estimado_horas,
        }
    }

    fn event_from_restoration(input: &RestorationEventInput) -> EpisodeEventSummary {
        EpisodeEventSummary {
            device_hash: input.device_hash,
            kind: ReportKind::Restablecimiento,
            received_at: input.received_at,
            franja_habitual: None,
            tiempo_estimado_horas: None,
        }
    }

    #[test]
    fn first_outage_from_sin_datos_transitions_to_sin_luz_probable() {
        let cfg = ConsensusConfig::default();
        let t0 = utc(10, 0, 0);
        let input = outage_input(dev(1), t0, t0, Some(FranjaHabitual::Manana), Some(3.0));

        let res = apply_outage_event(None, &[], &input, cfg);
        assert!(!res.solo_historico);
        assert_eq!(res.event_episodio_id, 1);
        assert_eq!(res.next_state.estado, CellStatus::SinLuzProbable);
        assert_eq!(res.next_state.origen_resolucion, None);
        assert_eq!(res.next_state.episodio_id, 1);
        assert_eq!(res.next_state.ultimo_corte_declarado_at, Some(t0));
        assert_eq!(res.next_state.ultimo_corte_recibido_at, Some(t0));
        assert_eq!(res.next_state.expiracion_ttl_at, Some(utc(22, 0, 0)));
        assert_eq!(res.next_state.ultima_actualizacion_at, t0);
        assert_eq!(res.next_state.metrics.reportes_episodio_count, 1);
        assert_eq!(
            res.next_state.metrics.franja_predominante,
            Some(FranjaHabitual::Manana)
        );
        assert_eq!(res.next_state.metrics.tiempo_estimado_mediana, Some(3.0));
        assert_eq!(res.next_state.metrics.tiempo_estimado_muestras, 1);
    }

    #[test]
    fn two_outages_same_device_within_45m_stay_probable() {
        let cfg = ConsensusConfig::default();
        let t0 = utc(10, 0, 0);
        let first = outage_input(dev(1), t0, t0, Some(FranjaHabitual::Manana), Some(2.0));
        let r1 = apply_outage_event(None, &[], &first, cfg);

        let t1 = utc(10, 35, 0);
        let second = outage_input(dev(1), t1, t1, Some(FranjaHabitual::Manana), Some(4.0));
        let r2 = apply_outage_event(
            Some(&r1.next_state),
            &[event_from_outage(&first)],
            &second,
            cfg,
        );

        assert!(!r2.solo_historico);
        assert_eq!(r2.event_episodio_id, 1);
        assert_eq!(r2.next_state.estado, CellStatus::SinLuzProbable);
        assert_eq!(r2.next_state.metrics.reportes_episodio_count, 2);
        assert_eq!(r2.next_state.metrics.tiempo_estimado_mediana, Some(3.0));
        assert_eq!(r2.next_state.expiracion_ttl_at, Some(utc(22, 35, 0)));
    }

    #[test]
    fn two_distinct_devices_within_44m_and_exact_45m_confirm_outage() {
        let cfg = ConsensusConfig::default();
        let t0 = utc(10, 0, 0);
        let first = outage_input(dev(1), t0, t0, Some(FranjaHabitual::Tarde), Some(2.0));
        let r1 = apply_outage_event(None, &[], &first, cfg);

        // 44 minutes apart -> SinLuzConfirmado.
        let t44 = utc(10, 44, 0);
        let second_44 = outage_input(dev(2), t44, t44, Some(FranjaHabitual::Noche), Some(6.0));
        let r44 = apply_outage_event(
            Some(&r1.next_state),
            &[event_from_outage(&first)],
            &second_44,
            cfg,
        );
        assert_eq!(r44.next_state.estado, CellStatus::SinLuzConfirmado);
        assert_eq!(r44.next_state.metrics.reportes_episodio_count, 2);
        assert_eq!(r44.next_state.metrics.tiempo_estimado_mediana, Some(4.0));

        // Exact 45 minutes apart -> SinLuzConfirmado.
        let t45 = utc(10, 45, 0);
        let second_45 = outage_input(dev(2), t45, t45, None, None);
        let r45 = apply_outage_event(
            Some(&r1.next_state),
            &[event_from_outage(&first)],
            &second_45,
            cfg,
        );
        assert_eq!(r45.next_state.estado, CellStatus::SinLuzConfirmado);
    }

    #[test]
    fn two_distinct_devices_separated_by_46m_stay_probable() {
        let cfg = ConsensusConfig::default();
        let t0 = utc(10, 0, 0);
        let first = outage_input(dev(1), t0, t0, None, None);
        let r1 = apply_outage_event(None, &[], &first, cfg);

        let t46 = utc(10, 46, 0);
        let second = outage_input(dev(2), t46, t46, None, None);
        let r2 = apply_outage_event(
            Some(&r1.next_state),
            &[event_from_outage(&first)],
            &second,
            cfg,
        );
        assert_eq!(r2.next_state.estado, CellStatus::SinLuzProbable);
        assert_eq!(r2.next_state.episodio_id, 1);
        assert_eq!(r2.next_state.metrics.reportes_episodio_count, 2);
    }

    #[test]
    fn confirmed_outage_remains_confirmed_after_window_slides_and_late_report_does_not_shorten_ttl()
    {
        let cfg = ConsensusConfig::default();
        let t0 = utc(10, 0, 0);
        let e1 = outage_input(dev(1), t0, t0, None, Some(2.0));
        let r1 = apply_outage_event(None, &[], &e1, cfg);

        let t10 = utc(10, 10, 0);
        let e2 = outage_input(dev(2), t10, t10, None, Some(4.0));
        let r2 = apply_outage_event(Some(&r1.next_state), &[event_from_outage(&e1)], &e2, cfg);
        assert_eq!(r2.next_state.estado, CellStatus::SinLuzConfirmado);
        assert_eq!(r2.next_state.expiracion_ttl_at, Some(utc(22, 10, 0)));

        // 2 hours later, a late report declaring 09:30 arrives -> stays confirmed, TTL unchanged.
        let t_late_recv = utc(12, 10, 0);
        let e3 = outage_input(dev(3), utc(9, 30, 0), t_late_recv, None, Some(6.0));
        let r3 = apply_outage_event(
            Some(&r2.next_state),
            &[event_from_outage(&e1), event_from_outage(&e2)],
            &e3,
            cfg,
        );
        assert_eq!(r3.next_state.estado, CellStatus::SinLuzConfirmado);
        assert_eq!(r3.next_state.ultimo_corte_declarado_at, Some(t10));
        assert_eq!(r3.next_state.expiracion_ttl_at, Some(utc(22, 10, 0)));
        assert_eq!(r3.next_state.ultimo_corte_recibido_at, Some(t_late_recv));
        assert_eq!(r3.next_state.metrics.reportes_episodio_count, 3);
        assert_eq!(r3.next_state.metrics.tiempo_estimado_mediana, Some(4.0));
    }

    #[test]
    fn outage_with_past_declared_time_sets_ttl_from_declared_and_consensus_uses_server_received_time(
    ) {
        let cfg = ConsensusConfig::default();
        // Device 1 declares outage started at 07:00, received at 10:00 -> TTL = 19:00.
        let e1 = outage_input(dev(1), utc(7, 0, 0), utc(10, 0, 0), None, None);
        let r1 = apply_outage_event(None, &[], &e1, cfg);
        assert_eq!(r1.next_state.expiracion_ttl_at, Some(utc(19, 0, 0)));

        // Device 2 declares outage started at 08:30, received at 10:20 (within 45m of server received) -> confirmed & TTL advances to 20:30.
        let e2 = outage_input(dev(2), utc(8, 30, 0), utc(10, 20, 0), None, None);
        let r2 = apply_outage_event(Some(&r1.next_state), &[event_from_outage(&e1)], &e2, cfg);
        assert_eq!(r2.next_state.estado, CellStatus::SinLuzConfirmado);
        assert_eq!(r2.next_state.ultimo_corte_declarado_at, Some(utc(8, 30, 0)));
        assert_eq!(r2.next_state.expiracion_ttl_at, Some(utc(20, 30, 0)));
    }

    #[test]
    fn restoration_from_sin_datos_and_con_luz_sets_comunitario_and_updates_timestamp() {
        let cfg = ConsensusConfig::default();
        let t0 = utc(9, 0, 0);
        let r1 = apply_restoration_event(None, &[], &restoration_input(dev(1), t0), cfg);
        assert!(r1.transitioned_to_con_luz);
        assert_eq!(r1.next_state.estado, CellStatus::ConLuz);
        assert_eq!(
            r1.next_state.origen_resolucion,
            Some(ResolutionOrigin::Comunitario)
        );
        assert_eq!(r1.next_state.ultimo_restablecimiento_at, Some(t0));
        assert_eq!(r1.next_state.ultima_actualizacion_at, t0);

        // Another restoration while already con_luz updates verification timestamp.
        let t1 = utc(9, 45, 0);
        let r2 = apply_restoration_event(
            Some(&r1.next_state),
            &[],
            &restoration_input(dev(2), t1),
            cfg,
        );
        assert!(!r2.transitioned_to_con_luz);
        assert_eq!(r2.next_state.estado, CellStatus::ConLuz);
        assert_eq!(
            r2.next_state.origen_resolucion,
            Some(ResolutionOrigin::Comunitario)
        );
        assert_eq!(r2.next_state.ultimo_restablecimiento_at, Some(t1));
        assert_eq!(r2.next_state.ultima_actualizacion_at, t1);
    }

    #[test]
    fn restoration_from_probable_requires_strictly_after_last_outage() {
        let cfg = ConsensusConfig::default();
        let t0 = utc(10, 0, 0);
        let e1 = outage_input(dev(1), t0, t0, Some(FranjaHabitual::Tarde), Some(3.0));
        let r1 = apply_outage_event(None, &[], &e1, cfg);

        // Same timestamp as last outage -> ignored for closing episode.
        let res_same = apply_restoration_event(
            Some(&r1.next_state),
            &[event_from_outage(&e1)],
            &restoration_input(dev(2), t0),
            cfg,
        );
        assert!(!res_same.transitioned_to_con_luz);
        assert_eq!(res_same.next_state.estado, CellStatus::SinLuzProbable);

        // Strictly after last outage -> single device restores to con_luz (comunitario) & clears metrics/TTL.
        let t1 = utc(10, 0, 1);
        let res_after = apply_restoration_event(
            Some(&r1.next_state),
            &[event_from_outage(&e1)],
            &restoration_input(dev(1), t1),
            cfg,
        );
        assert!(res_after.transitioned_to_con_luz);
        assert_eq!(res_after.next_state.estado, CellStatus::ConLuz);
        assert_eq!(
            res_after.next_state.origen_resolucion,
            Some(ResolutionOrigin::Comunitario)
        );
        assert_eq!(res_after.next_state.expiracion_ttl_at, None);
        assert_eq!(res_after.next_state.ultimo_restablecimiento_at, Some(t1));
        assert_eq!(res_after.next_state.metrics, EpisodeMetrics::empty());
    }

    #[test]
    fn restoration_from_confirmed_requires_two_distinct_devices_in_45m_after_last_outage() {
        let cfg = ConsensusConfig::default();
        let e1 = outage_input(dev(1), utc(10, 0, 0), utc(10, 0, 0), None, Some(2.0));
        let r1 = apply_outage_event(None, &[], &e1, cfg);
        let e2 = outage_input(dev(2), utc(10, 5, 0), utc(10, 5, 0), None, Some(4.0));
        let r2 = apply_outage_event(Some(&r1.next_state), &[event_from_outage(&e1)], &e2, cfg);
        assert_eq!(r2.next_state.estado, CellStatus::SinLuzConfirmado);

        let mut events = vec![event_from_outage(&e1), event_from_outage(&e2)];

        // 1st restoration at 10:20 -> stays confirmed.
        let rest1 = restoration_input(dev(3), utc(10, 20, 0));
        let t_rest1 = apply_restoration_event(Some(&r2.next_state), &events, &rest1, cfg);
        assert!(!t_rest1.transitioned_to_con_luz);
        assert_eq!(t_rest1.next_state.estado, CellStatus::SinLuzConfirmado);
        events.push(event_from_restoration(&rest1));

        // Same device (dev 3) again at 10:55 (within 45m) -> still 1 distinct device -> stays confirmed.
        let rest_dup = restoration_input(dev(3), utc(10, 55, 0));
        let t_dup = apply_restoration_event(Some(&t_rest1.next_state), &events, &rest_dup, cfg);
        assert!(!t_dup.transitioned_to_con_luz);
        assert_eq!(t_dup.next_state.estado, CellStatus::SinLuzConfirmado);

        // Distinct device (dev 4) at 11:06 (46m after rest1 at 10:20) -> outside 45m window -> stays confirmed.
        let rest_late = restoration_input(dev(4), utc(11, 6, 0));
        let t_late = apply_restoration_event(Some(&t_rest1.next_state), &events, &rest_late, cfg);
        assert!(!t_late.transitioned_to_con_luz);
        assert_eq!(t_late.next_state.estado, CellStatus::SinLuzConfirmado);

        // Distinct device (dev 4) at 11:05 (exact 45m after rest1) -> transitions to con_luz!
        let rest2 = restoration_input(dev(4), utc(11, 5, 0));
        let t_rest2 = apply_restoration_event(Some(&t_rest1.next_state), &events, &rest2, cfg);
        assert!(t_rest2.transitioned_to_con_luz);
        assert_eq!(t_rest2.next_state.estado, CellStatus::ConLuz);
        assert_eq!(
            t_rest2.next_state.origen_resolucion,
            Some(ResolutionOrigin::Comunitario)
        );
        assert_eq!(t_rest2.next_state.expiracion_ttl_at, None);
        assert_eq!(
            t_rest2.next_state.ultimo_restablecimiento_at,
            Some(utc(11, 5, 0))
        );
        assert_eq!(t_rest2.next_state.metrics, EpisodeMetrics::empty());
    }

    #[test]
    fn restoration_prior_to_newer_outage_cannot_close_confirmed_episode() {
        let cfg = ConsensusConfig::default();
        let e1 = outage_input(dev(1), utc(10, 0, 0), utc(10, 0, 0), None, None);
        let r1 = apply_outage_event(None, &[], &e1, cfg);
        let e2 = outage_input(dev(2), utc(10, 5, 0), utc(10, 5, 0), None, None);
        let r2 = apply_outage_event(Some(&r1.next_state), &[event_from_outage(&e1)], &e2, cfg);

        // Restoration by dev 3 at 10:10 (still confirmed).
        let rest1 = restoration_input(dev(3), utc(10, 10, 0));
        let mut events = vec![event_from_outage(&e1), event_from_outage(&e2)];
        let t_rest1 = apply_restoration_event(Some(&r2.next_state), &events, &rest1, cfg);
        assert_eq!(t_rest1.next_state.estado, CellStatus::SinLuzConfirmado);
        events.push(event_from_restoration(&rest1));

        // New outage by dev 4 at 10:15 invalidates earlier restoration at 10:10.
        let e3 = outage_input(dev(4), utc(10, 15, 0), utc(10, 15, 0), None, None);
        let r3 = apply_outage_event(Some(&t_rest1.next_state), &events, &e3, cfg);
        assert_eq!(r3.next_state.estado, CellStatus::SinLuzConfirmado);
        assert_eq!(r3.next_state.ultimo_corte_recibido_at, Some(utc(10, 15, 0)));
        events.push(event_from_outage(&e3));

        // Restoration by dev 5 at 10:20 -> rest1 (10:10) is prior to 10:15 so ignored -> only 1 valid device -> stays confirmed!
        let rest2 = restoration_input(dev(5), utc(10, 20, 0));
        let t_rest2 = apply_restoration_event(Some(&r3.next_state), &events, &rest2, cfg);
        assert!(!t_rest2.transitioned_to_con_luz);
        assert_eq!(t_rest2.next_state.estado, CellStatus::SinLuzConfirmado);
        events.push(event_from_restoration(&rest2));

        // Restoration by dev 6 at 10:25 -> dev 5 (10:20) and dev 6 (10:25) are both > 10:15 -> transitions to con_luz!
        let rest3 = restoration_input(dev(6), utc(10, 25, 0));
        let t_rest3 = apply_restoration_event(Some(&t_rest2.next_state), &events, &rest3, cfg);
        assert!(t_rest3.transitioned_to_con_luz);
        assert_eq!(t_rest3.next_state.estado, CellStatus::ConLuz);
    }

    #[test]
    fn new_outage_after_ttl_expiration_opens_new_episode_in_probable_instead_of_extending_confirmed(
    ) {
        let cfg = ConsensusConfig::default();
        let e1 = outage_input(
            dev(1),
            utc(8, 0, 0),
            utc(8, 0, 0),
            Some(FranjaHabitual::Manana),
            Some(3.0),
        );
        let r1 = apply_outage_event(None, &[], &e1, cfg);
        let e2 = outage_input(
            dev(2),
            utc(8, 10, 0),
            utc(8, 10, 0),
            Some(FranjaHabitual::Manana),
            Some(5.0),
        );
        let r2 = apply_outage_event(Some(&r1.next_state), &[event_from_outage(&e1)], &e2, cfg);
        assert_eq!(r2.next_state.estado, CellStatus::SinLuzConfirmado);
        assert_eq!(r2.next_state.expiracion_ttl_at, Some(utc(20, 10, 0)));

        // Exactly at TTL expiration (20:10:00), a new outage arrives.
        let t_exp = utc(20, 10, 0);
        let e3 = outage_input(dev(3), t_exp, t_exp, Some(FranjaHabitual::Noche), Some(2.0));
        let r3 = apply_outage_event(
            Some(&r2.next_state),
            &[event_from_outage(&e1), event_from_outage(&e2)],
            &e3,
            cfg,
        );

        assert!(!r3.solo_historico);
        assert_eq!(r3.event_episodio_id, 2);
        assert_eq!(r3.next_state.episodio_id, 2);
        assert_eq!(r3.next_state.estado, CellStatus::SinLuzProbable);
        assert_eq!(r3.next_state.metrics.reportes_episodio_count, 1);
        assert_eq!(
            r3.next_state.metrics.franja_predominante,
            Some(FranjaHabitual::Noche)
        );
        assert_eq!(r3.next_state.metrics.tiempo_estimado_mediana, Some(2.0));
    }

    #[test]
    fn retroactive_outage_after_community_restoration_is_marked_solo_historico_without_degrading_con_luz(
    ) {
        let cfg = ConsensusConfig::default();
        let e1 = outage_input(dev(1), utc(10, 0, 0), utc(10, 0, 0), None, None);
        let r1 = apply_outage_event(None, &[], &e1, cfg);

        let restored_at = utc(12, 0, 0);
        let restored = apply_restoration_event(
            Some(&r1.next_state),
            &[event_from_outage(&e1)],
            &restoration_input(dev(2), restored_at),
            cfg,
        );
        assert_eq!(restored.next_state.estado, CellStatus::ConLuz);
        assert_eq!(
            restored.next_state.origen_resolucion,
            Some(ResolutionOrigin::Comunitario)
        );

        // Retroactive outage with declared == restored_at -> solo_historico, preserves con_luz.
        let retro_eq = outage_input(dev(3), restored_at, utc(12, 15, 0), None, None);
        let res_eq = apply_outage_event(Some(&restored.next_state), &[], &retro_eq, cfg);
        assert!(res_eq.solo_historico);
        assert_eq!(res_eq.next_state, restored.next_state);
        assert_eq!(res_eq.event_episodio_id, restored.next_state.episodio_id);

        // Retroactive outage with declared < restored_at -> solo_historico, preserves con_luz.
        let retro_before = outage_input(dev(4), utc(11, 30, 0), utc(12, 20, 0), None, None);
        let res_before = apply_outage_event(Some(&restored.next_state), &[], &retro_before, cfg);
        assert!(res_before.solo_historico);
        assert_eq!(res_before.next_state, restored.next_state);

        // Outage strictly after restored_at -> opens new episode in SinLuzProbable.
        let new_outage = outage_input(dev(5), utc(12, 0, 1), utc(12, 25, 0), None, None);
        let res_new = apply_outage_event(Some(&restored.next_state), &[], &new_outage, cfg);
        assert!(!res_new.solo_historico);
        assert_eq!(res_new.event_episodio_id, 2);
        assert_eq!(res_new.next_state.estado, CellStatus::SinLuzProbable);
        assert_eq!(res_new.next_state.origen_resolucion, None);
    }

    #[test]
    fn restoration_after_ttl_expiration_upgrades_origin_to_comunitario() {
        let cfg = ConsensusConfig::default();
        let e1 = outage_input(dev(1), utc(8, 0, 0), utc(8, 0, 0), None, None);
        let r1 = apply_outage_event(None, &[], &e1, cfg);
        assert_eq!(r1.next_state.expiracion_ttl_at, Some(utc(20, 0, 0)));

        // At 20:30, cell already expired by TTL; community restoration sets origin to comunitario.
        let t_rest = utc(20, 30, 0);
        let r_rest = apply_restoration_event(
            Some(&r1.next_state),
            &[event_from_outage(&e1)],
            &restoration_input(dev(2), t_rest),
            cfg,
        );
        assert!(!r_rest.transitioned_to_con_luz);
        assert_eq!(r_rest.next_state.estado, CellStatus::ConLuz);
        assert_eq!(
            r_rest.next_state.origen_resolucion,
            Some(ResolutionOrigin::Comunitario)
        );
        assert_eq!(r_rest.next_state.ultimo_restablecimiento_at, Some(t_rest));
        assert_eq!(r_rest.next_state.expiracion_ttl_at, None);
        assert_eq!(r_rest.next_state.metrics, EpisodeMetrics::empty());
    }

    #[test]
    fn sliding_window_confirms_when_repeated_device_event_bridges_second_distinct_device() {
        let cfg = ConsensusConfig::default();
        let e1 = outage_input(dev(1), utc(10, 0, 0), utc(10, 0, 0), None, None);
        let r1 = apply_outage_event(None, &[], &e1, cfg);

        // Same device reports again at 10:35 -> still SinLuzProbable.
        let e2 = outage_input(dev(1), utc(10, 35, 0), utc(10, 35, 0), None, None);
        let r2 = apply_outage_event(Some(&r1.next_state), &[event_from_outage(&e1)], &e2, cfg);
        assert_eq!(r2.next_state.estado, CellStatus::SinLuzProbable);

        // Distinct device reports at 10:50: e1 (10:00) is >45m old, but e2 (10:35) is within [10:05, 10:50] -> confirms!
        let e3 = outage_input(dev(2), utc(10, 50, 0), utc(10, 50, 0), None, None);
        let r3 = apply_outage_event(
            Some(&r2.next_state),
            &[event_from_outage(&e1), event_from_outage(&e2)],
            &e3,
            cfg,
        );
        assert_eq!(r3.next_state.estado, CellStatus::SinLuzConfirmado);
        assert_eq!(r3.next_state.metrics.reportes_episodio_count, 3);
    }

    #[test]
    fn past_declared_outage_after_ttl_automatico_is_not_historical_and_opens_new_episode() {
        let cfg = ConsensusConfig::default();
        let e1 = outage_input(dev(1), utc(8, 0, 0), utc(8, 0, 0), None, None);
        let r1 = apply_outage_event(None, &[], &e1, cfg);
        assert_eq!(r1.next_state.expiracion_ttl_at, Some(utc(20, 0, 0)));

        // At 20:30 the cell expired via TtlAutomatico (not Comunitario); a report declaring 19:30
        // (<= 20:00) must still open a new episode in SinLuzProbable.
        let e2 = outage_input(dev(2), utc(19, 30, 0), utc(20, 30, 0), None, None);
        let r2 = apply_outage_event(Some(&r1.next_state), &[event_from_outage(&e1)], &e2, cfg);

        assert!(!r2.solo_historico);
        assert_eq!(r2.event_episodio_id, 2);
        assert_eq!(r2.next_state.estado, CellStatus::SinLuzProbable);
        assert_eq!(
            r2.next_state.expiracion_ttl_at,
            Some(utc(19, 30, 0) + Duration::hours(12))
        );
    }

    #[test]
    fn device_hash_exposes_exact_32_byte_slice() {
        let bytes = [0xAB_u8; 32];
        let hash = DeviceHash::new(bytes);
        assert_eq!(hash.as_bytes(), &bytes);
    }
}
