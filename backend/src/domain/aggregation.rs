//! Cálculo puro de métricas de episodio activo y agregación territorial (RF-13, RF-15).

use chrono::{DateTime, Utc};

use crate::domain::types::{
    AggregatedTerritoryMetrics, CellStatus, EpisodeMetrics, FranjaHabitual,
};

/// Muestra mínima de un reporte de caída dentro de un episodio activo.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct EpisodeReportSample {
    /// Hora de recepción en el servidor (usada para desempate por más reciente).
    pub hora_recibida_at: DateTime<Utc>,
    /// Franja habitual reportada (opcional).
    pub franja_habitual: Option<FranjaHabitual>,
    /// Tiempo estimado de restablecimiento en horas (opcional).
    pub tiempo_estimado_horas: Option<f64>,
}

/// Calcula las métricas del episodio de falla activo de una celda H3 Res 8 (RF-13):
/// - Conteo total de reportes del episodio.
/// - `franja_predominante`: moda; desempate por muestra más reciente y luego orden
///   alfabético canónico (`irregular`, `manana`, `noche`, `tarde`).
/// - Mediana exacta (par e impar) y conteo de muestras de `tiempo_estimado_horas`.
pub fn compute_episode_metrics(samples: &[EpisodeReportSample]) -> EpisodeMetrics {
    if samples.is_empty() {
        return EpisodeMetrics::empty();
    }

    let reportes_episodio_count = u32::try_from(samples.len()).unwrap_or(u32::MAX);
    let franja_predominante = compute_predominant_franja(samples);

    let mut estimated: Vec<f64> = samples
        .iter()
        .filter_map(|s| s.tiempo_estimado_horas.filter(|h| h.is_finite()))
        .collect();

    let tiempo_estimado_muestras = u32::try_from(estimated.len()).unwrap_or(u32::MAX);
    let tiempo_estimado_mediana = compute_median(&mut estimated);

    EpisodeMetrics {
        reportes_episodio_count,
        franja_predominante,
        tiempo_estimado_mediana,
        tiempo_estimado_muestras,
    }
}

fn compute_predominant_franja(samples: &[EpisodeReportSample]) -> Option<FranjaHabitual> {
    // Arreglo indexado en orden alfabético canónico: [Irregular, Manana, Noche, Tarde].
    let mut stats: [Option<(u32, DateTime<Utc>, FranjaHabitual)>; 4] = [None; 4];

    for sample in samples {
        let Some(franja) = sample.franja_habitual else {
            continue;
        };
        let idx = franja.canonical_index();
        stats[idx] = match stats[idx] {
            Some((count, latest, f)) => Some((
                count.saturating_add(1),
                latest.max(sample.hora_recibida_at),
                f,
            )),
            None => Some((1, sample.hora_recibida_at, franja)),
        };
    }

    let mut winner: Option<(u32, DateTime<Utc>, FranjaHabitual)> = None;
    for candidate in stats.into_iter().flatten() {
        winner = match winner {
            None => Some(candidate),
            Some(current) => {
                let candidate_wins = candidate.0 > current.0
                    || (candidate.0 == current.0 && candidate.1 > current.1)
                    || (candidate.0 == current.0
                        && candidate.1 == current.1
                        && candidate.2 < current.2);
                if candidate_wins {
                    Some(candidate)
                } else {
                    Some(current)
                }
            }
        };
    }

    winner.map(|(_, _, franja)| franja)
}

fn compute_median(values: &mut [f64]) -> Option<f64> {
    if values.is_empty() {
        return None;
    }

    values.sort_by(f64::total_cmp);
    let mid = values.len() / 2;
    if values.len() % 2 == 1 {
        Some(values[mid])
    } else {
        Some((values[mid - 1] + values[mid]) / 2.0)
    }
}

/// Agrega métricas territoriales a partir de los conteos explícitos de celdas H3 Res 8 con datos.
///
/// - Severidad máxima: `sin_luz_confirmado > sin_luz_probable > con_luz > sin_datos`.
/// - `porcentaje_afectacion`: redondeado determinísticamente a 2 decimales (`0.0` si `celdas_con_datos == 0`).
pub fn aggregate_cell_counts(
    sin_luz_confirmado: u32,
    sin_luz_probable: u32,
    con_luz: u32,
) -> AggregatedTerritoryMetrics {
    let celdas_con_datos = sin_luz_confirmado
        .saturating_add(sin_luz_probable)
        .saturating_add(con_luz);

    let estado = if sin_luz_confirmado > 0 {
        CellStatus::SinLuzConfirmado
    } else if sin_luz_probable > 0 {
        CellStatus::SinLuzProbable
    } else if con_luz > 0 {
        CellStatus::ConLuz
    } else {
        CellStatus::SinDatos
    };

    let porcentaje_afectacion = if celdas_con_datos == 0 {
        0.0
    } else {
        let affected = f64::from(sin_luz_confirmado.saturating_add(sin_luz_probable));
        let total = f64::from(celdas_con_datos);
        ((affected / total) * 10_000.0).round() / 100.0
    };

    AggregatedTerritoryMetrics {
        estado,
        sin_luz_confirmado,
        sin_luz_probable,
        con_luz,
        celdas_con_datos,
        porcentaje_afectacion,
    }
}

/// Agrega métricas territoriales a partir de una lista de estados de celdas H3 Res 8 (RF-13, RF-15).
///
/// Las celdas en `sin_datos` no se contabilizan dentro de `celdas_con_datos`.
pub fn aggregate_cell_statuses(statuses: &[CellStatus]) -> AggregatedTerritoryMetrics {
    let mut confirmado: u32 = 0;
    let mut probable: u32 = 0;
    let mut con_luz: u32 = 0;

    for status in statuses {
        match status {
            CellStatus::SinLuzConfirmado => confirmado = confirmado.saturating_add(1),
            CellStatus::SinLuzProbable => probable = probable.saturating_add(1),
            CellStatus::ConLuz => con_luz = con_luz.saturating_add(1),
            CellStatus::SinDatos => {}
        }
    }

    aggregate_cell_counts(confirmado, probable, con_luz)
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::TimeZone;

    fn ts(minute: u32) -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 6, 15, 14, minute, 0)
            .single()
            .expect("valid timestamp")
    }

    #[test]
    fn episode_metrics_empty_samples_returns_zeroed_metrics() {
        assert_eq!(compute_episode_metrics(&[]), EpisodeMetrics::empty());
    }

    #[test]
    fn episode_metrics_handles_missing_optional_fields() {
        let samples = [
            EpisodeReportSample {
                hora_recibida_at: ts(1),
                franja_habitual: None,
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(2),
                franja_habitual: None,
                tiempo_estimado_horas: None,
            },
        ];

        let metrics = compute_episode_metrics(&samples);
        assert_eq!(metrics.reportes_episodio_count, 2);
        assert_eq!(metrics.franja_predominante, None);
        assert_eq!(metrics.tiempo_estimado_mediana, None);
        assert_eq!(metrics.tiempo_estimado_muestras, 0);
    }

    #[test]
    fn episode_metrics_computes_franja_mode_and_deterministic_tie_breakers() {
        // Clear mode wins regardless of recency.
        let mode_samples = [
            EpisodeReportSample {
                hora_recibida_at: ts(1),
                franja_habitual: Some(FranjaHabitual::Tarde),
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(2),
                franja_habitual: Some(FranjaHabitual::Tarde),
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(10),
                franja_habitual: Some(FranjaHabitual::Noche),
                tiempo_estimado_horas: None,
            },
        ];
        assert_eq!(
            compute_episode_metrics(&mode_samples).franja_predominante,
            Some(FranjaHabitual::Tarde)
        );

        // Equal frequency -> most recent report wins.
        let recency_tie = [
            EpisodeReportSample {
                hora_recibida_at: ts(1),
                franja_habitual: Some(FranjaHabitual::Irregular),
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(5),
                franja_habitual: Some(FranjaHabitual::Irregular),
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(2),
                franja_habitual: Some(FranjaHabitual::Tarde),
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(9),
                franja_habitual: Some(FranjaHabitual::Tarde),
                tiempo_estimado_horas: None,
            },
        ];
        assert_eq!(
            compute_episode_metrics(&recency_tie).franja_predominante,
            Some(FranjaHabitual::Tarde)
        );

        // Equal frequency AND exact same timestamp -> canonical order: irregular < manana < noche < tarde.
        let all_four_tied = [
            EpisodeReportSample {
                hora_recibida_at: ts(5),
                franja_habitual: Some(FranjaHabitual::Tarde),
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(5),
                franja_habitual: Some(FranjaHabitual::Noche),
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(5),
                franja_habitual: Some(FranjaHabitual::Manana),
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(5),
                franja_habitual: Some(FranjaHabitual::Irregular),
                tiempo_estimado_horas: None,
            },
        ];
        assert_eq!(
            compute_episode_metrics(&all_four_tied).franja_predominante,
            Some(FranjaHabitual::Irregular)
        );

        // Subset tie: manana vs noche at same timestamp -> manana.
        let manana_vs_noche = [
            EpisodeReportSample {
                hora_recibida_at: ts(5),
                franja_habitual: Some(FranjaHabitual::Noche),
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(5),
                franja_habitual: Some(FranjaHabitual::Manana),
                tiempo_estimado_horas: None,
            },
        ];
        assert_eq!(
            compute_episode_metrics(&manana_vs_noche).franja_predominante,
            Some(FranjaHabitual::Manana)
        );

        // Subset tie: noche vs tarde at same timestamp -> noche.
        let noche_vs_tarde = [
            EpisodeReportSample {
                hora_recibida_at: ts(5),
                franja_habitual: Some(FranjaHabitual::Tarde),
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(5),
                franja_habitual: Some(FranjaHabitual::Noche),
                tiempo_estimado_horas: None,
            },
        ];
        assert_eq!(
            compute_episode_metrics(&noche_vs_tarde).franja_predominante,
            Some(FranjaHabitual::Noche)
        );

        // Out-of-order timestamps in slice still detect the true latest sample per franja.
        let out_of_order = [
            EpisodeReportSample {
                hora_recibida_at: ts(20),
                franja_habitual: Some(FranjaHabitual::Manana),
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(1),
                franja_habitual: Some(FranjaHabitual::Manana),
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(10),
                franja_habitual: Some(FranjaHabitual::Irregular),
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(15),
                franja_habitual: Some(FranjaHabitual::Irregular),
                tiempo_estimado_horas: None,
            },
        ];
        assert_eq!(
            compute_episode_metrics(&out_of_order).franja_predominante,
            Some(FranjaHabitual::Manana)
        );
    }

    #[test]
    fn episode_metrics_computes_odd_and_even_medians_accurately() {
        // Odd count (unsorted): [10.0, 2.0, 4.0] -> median 4.0.
        let odd_samples = [
            EpisodeReportSample {
                hora_recibida_at: ts(1),
                franja_habitual: None,
                tiempo_estimado_horas: Some(10.0),
            },
            EpisodeReportSample {
                hora_recibida_at: ts(2),
                franja_habitual: None,
                tiempo_estimado_horas: Some(2.0),
            },
            EpisodeReportSample {
                hora_recibida_at: ts(3),
                franja_habitual: None,
                tiempo_estimado_horas: None,
            },
            EpisodeReportSample {
                hora_recibida_at: ts(4),
                franja_habitual: None,
                tiempo_estimado_horas: Some(4.0),
            },
        ];
        let odd_metrics = compute_episode_metrics(&odd_samples);
        assert_eq!(odd_metrics.reportes_episodio_count, 4);
        assert_eq!(odd_metrics.tiempo_estimado_muestras, 3);
        assert_eq!(odd_metrics.tiempo_estimado_mediana, Some(4.0));

        // Even count (unsorted): [8.0, 1.0, 4.0, 3.0] -> sorted [1.0, 3.0, 4.0, 8.0] -> median 3.5.
        let even_samples = [
            EpisodeReportSample {
                hora_recibida_at: ts(1),
                franja_habitual: None,
                tiempo_estimado_horas: Some(8.0),
            },
            EpisodeReportSample {
                hora_recibida_at: ts(2),
                franja_habitual: None,
                tiempo_estimado_horas: Some(1.0),
            },
            EpisodeReportSample {
                hora_recibida_at: ts(3),
                franja_habitual: None,
                tiempo_estimado_horas: Some(4.0),
            },
            EpisodeReportSample {
                hora_recibida_at: ts(4),
                franja_habitual: None,
                tiempo_estimado_horas: Some(3.0),
            },
        ];
        let even_metrics = compute_episode_metrics(&even_samples);
        assert_eq!(even_metrics.reportes_episodio_count, 4);
        assert_eq!(even_metrics.tiempo_estimado_muestras, 4);
        assert_eq!(even_metrics.tiempo_estimado_mediana, Some(3.5));
    }

    #[test]
    fn aggregate_cell_statuses_derives_max_severity_and_rounded_percentage() {
        // Division by zero -> sin_datos and 0.0%.
        let empty = aggregate_cell_statuses(&[]);
        assert_eq!(empty.estado, CellStatus::SinDatos);
        assert_eq!(empty.celdas_con_datos, 0);
        assert!((empty.porcentaje_afectacion - 0.0).abs() < f64::EPSILON);

        // Only sin_datos -> sin_datos and 0.0%.
        let only_no_data = aggregate_cell_statuses(&[CellStatus::SinDatos, CellStatus::SinDatos]);
        assert_eq!(only_no_data.estado, CellStatus::SinDatos);
        assert_eq!(only_no_data.celdas_con_datos, 0);
        assert!((only_no_data.porcentaje_afectacion - 0.0).abs() < f64::EPSILON);

        // Only con_luz -> con_luz and 0.0%.
        let all_ok = aggregate_cell_statuses(&[
            CellStatus::ConLuz,
            CellStatus::ConLuz,
            CellStatus::SinDatos,
        ]);
        assert_eq!(all_ok.estado, CellStatus::ConLuz);
        assert_eq!(all_ok.con_luz, 2);
        assert_eq!(all_ok.celdas_con_datos, 2);
        assert!((all_ok.porcentaje_afectacion - 0.0).abs() < f64::EPSILON);

        // 1 probable + 2 con_luz (+ ignored sin_datos) -> sin_luz_probable, 33.33%.
        let one_third = aggregate_cell_statuses(&[
            CellStatus::ConLuz,
            CellStatus::SinLuzProbable,
            CellStatus::ConLuz,
            CellStatus::SinDatos,
        ]);
        assert_eq!(one_third.estado, CellStatus::SinLuzProbable);
        assert_eq!(one_third.sin_luz_confirmado, 0);
        assert_eq!(one_third.sin_luz_probable, 1);
        assert_eq!(one_third.con_luz, 2);
        assert_eq!(one_third.celdas_con_datos, 3);
        assert!((one_third.porcentaje_afectacion - 33.33).abs() < f64::EPSILON);

        // 1 confirmado + 1 probable + 1 con_luz -> sin_luz_confirmado, 66.67%.
        let two_thirds = aggregate_cell_statuses(&[
            CellStatus::SinLuzConfirmado,
            CellStatus::SinLuzProbable,
            CellStatus::ConLuz,
        ]);
        assert_eq!(two_thirds.estado, CellStatus::SinLuzConfirmado);
        assert_eq!(two_thirds.sin_luz_confirmado, 1);
        assert_eq!(two_thirds.sin_luz_probable, 1);
        assert_eq!(two_thirds.con_luz, 1);
        assert_eq!(two_thirds.celdas_con_datos, 3);
        assert!((two_thirds.porcentaje_afectacion - 66.67).abs() < f64::EPSILON);

        // 100% affected.
        let full_outage = aggregate_cell_counts(2, 1, 0);
        assert_eq!(full_outage.estado, CellStatus::SinLuzConfirmado);
        assert_eq!(full_outage.celdas_con_datos, 3);
        assert!((full_outage.porcentaje_afectacion - 100.0).abs() < f64::EPSILON);
    }
}
