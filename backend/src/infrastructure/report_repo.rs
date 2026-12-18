//! Repositorio PostgreSQL/PostGIS para persistencia atómica de reportes y estados H3 Res 8.
//!
//! Implementa RF-06, RF-07, RF-08, RF-09, RF-10, RF-11 y RF-16:
//! - Transacción corta (`SET LOCAL statement_timeout = '5s'`).
//! - Bloqueo exclusivo sin deadlocks por celda con `pg_advisory_xact_lock(h3_res8)`.
//! - Verificación de cooldown de 30 min por `(h3_res8, device_id_hash, tipo)` usando el índice dedicado.
//! - Evaluación inmediata TTL on-write (`effective_cell_state`) antes de transicionar.
//! - Persistencia en `celdas_h3_estado` y `reportes_eventos` sin coordenadas GPS exactas del usuario.

use std::str::FromStr;

use chrono::{DateTime, Duration, Utc};
use rust_decimal::prelude::ToPrimitive;
use rust_decimal::Decimal;
use sqlx::{PgPool, Postgres, Transaction};

use crate::application::ports::{
    ApplicationError, BoxFuture, PersistOutageCommand, PersistRestorationCommand, PersistedOutage,
    PersistedRestoration, ReportRepository, ResolvedCell,
};
use crate::domain::consensus::{
    apply_outage_event, apply_restoration_event, ConsensusConfig, DeviceHash, EpisodeEventSummary,
    OutageEventInput, RestorationEventInput,
};
use crate::domain::error::DomainError;
use crate::domain::ttl::{effective_cell_state, CellStateRecord};
use crate::domain::types::{
    CellStatus, EpisodeMetrics, FranjaHabitual, LocationOrigin, ReportKind, ResolutionOrigin,
};

/// Duración por defecto del cooldown por dispositivo, celda y tipo (30 minutos, RF-11).
pub const DEFAULT_COOLDOWN_SECONDS: i64 = 30 * 60;

#[derive(sqlx::FromRow)]
struct CellStateRow {
    estado: String,
    origen_resolucion: Option<String>,
    episodio_id: i64,
    ultimo_corte_declarado_at: Option<DateTime<Utc>>,
    ultimo_corte_recibido_at: Option<DateTime<Utc>>,
    expiracion_ttl_at: Option<DateTime<Utc>>,
    ultimo_restablecimiento_at: Option<DateTime<Utc>>,
    ultima_actualizacion_at: DateTime<Utc>,
    reportes_episodio_count: i32,
    franja_predominante: Option<String>,
    tiempo_estimado_mediana: Option<Decimal>,
    tiempo_estimado_muestras: i32,
}

#[derive(sqlx::FromRow)]
struct EpisodeEventRow {
    device_id_hash: Vec<u8>,
    tipo: String,
    hora_recibida_at: DateTime<Utc>,
    franja_habitual: Option<String>,
    tiempo_estimado_horas: Option<Decimal>,
}

/// Adaptador PostgreSQL/PostGIS del puerto [`ReportRepository`].
#[derive(Debug, Clone)]
pub struct PgReportRepository {
    pool: PgPool,
    consensus_config: ConsensusConfig,
    cooldown_seconds: i64,
}

impl PgReportRepository {
    /// Crea un repositorio con el cooldown estándar de 30 minutos (RF-11).
    pub fn new(pool: PgPool, consensus_config: ConsensusConfig) -> Self {
        Self {
            pool,
            consensus_config,
            cooldown_seconds: DEFAULT_COOLDOWN_SECONDS,
        }
    }

    /// Crea un repositorio con una duración de cooldown configurable (útil para pruebas).
    pub fn with_cooldown_seconds(
        pool: PgPool,
        consensus_config: ConsensusConfig,
        cooldown_seconds: i64,
    ) -> Self {
        Self {
            pool,
            consensus_config,
            cooldown_seconds: cooldown_seconds.max(0),
        }
    }

    async fn record_outage_impl(
        &self,
        cmd: PersistOutageCommand,
    ) -> Result<PersistedOutage, ApplicationError> {
        let h3_res8_i64 = cmd.cell.h3_res8.as_i64();
        let mut tx = self.begin_cell_tx(h3_res8_i64).await?;

        // 1. Verificar cooldown de 30 min para (h3_res8, device_id_hash, 'caida') (RF-11).
        if let Some(remaining_secs) = self
            .check_cooldown(
                &mut tx,
                h3_res8_i64,
                cmd.device_hash,
                ReportKind::Caida,
                cmd.received_at,
            )
            .await?
        {
            tx.rollback()
                .await
                .map_err(|source| ApplicationError::Storage {
                    context: "rollback outage transaction on cooldown",
                    source,
                })?;
            return Err(DomainError::report_cooldown_active(remaining_secs).into());
        }

        // 2. Leer estado actual de la celda (FOR UPDATE) y evaluar TTL inmediato on-write (RF-09).
        let current_cell = load_cell_state_for_update(&mut tx, h3_res8_i64).await?;
        let effective = effective_cell_state(current_cell.as_ref(), cmd.received_at);

        // 3. Leer eventos del episodio activo solo cuando hay un episodio de falla vigente no expirado.
        let episode_events = if effective.estado.is_outage() {
            load_episode_events(
                &mut tx,
                h3_res8_i64,
                effective.episodio_id,
                ReportKind::Caida,
                None,
            )
            .await?
        } else {
            Vec::new()
        };

        // 4. Evaluar la transición pura de consenso + TTL + retroactivos en dominio.
        let event_input = OutageEventInput {
            device_hash: cmd.device_hash,
            hora_declarada_at: cmd.hora_declarada_at,
            received_at: cmd.received_at,
            franja_habitual: cmd.franja_habitual,
            tiempo_estimado_horas: cmd.tiempo_estimado_horas,
        };
        let transition = apply_outage_event(
            current_cell.as_ref(),
            &episode_events,
            &event_input,
            self.consensus_config,
        );

        // 5. Persistir estado materializado (preservando `con_luz` intacto en reportes `solo_historico`).
        let state_changed = current_cell.as_ref() != Some(&transition.next_state);
        let must_upsert = current_cell.is_none() || (!transition.solo_historico && state_changed);
        if must_upsert {
            upsert_cell_state(&mut tx, &cmd.cell, &transition.next_state).await?;
        }

        // 6. Insertar evento en reportes_eventos (cero GPS exacto, device_id_hash 32 bytes).
        insert_report_event(
            &mut tx,
            NewReportEventRow {
                h3_res8: h3_res8_i64,
                episodio_id: transition.event_episodio_id,
                tipo: ReportKind::Caida,
                origen_ubicacion: cmd.location_origin,
                device_hash: cmd.device_hash,
                hora_declarada_at: cmd.hora_declarada_at,
                hora_recibida_at: cmd.received_at,
                franja_habitual: cmd.franja_habitual,
                tiempo_estimado_horas: cmd.tiempo_estimado_horas,
                solo_historico: transition.solo_historico,
            },
        )
        .await?;

        tx.commit()
            .await
            .map_err(|source| ApplicationError::Storage {
                context: "commit outage report transaction",
                source,
            })?;

        Ok(PersistedOutage {
            state: transition.next_state,
            event_episodio_id: transition.event_episodio_id,
            solo_historico: transition.solo_historico,
            state_changed: must_upsert,
        })
    }

    async fn record_restoration_impl(
        &self,
        cmd: PersistRestorationCommand,
    ) -> Result<PersistedRestoration, ApplicationError> {
        let h3_res8_i64 = cmd.cell.h3_res8.as_i64();
        let mut tx = self.begin_cell_tx(h3_res8_i64).await?;

        // 1. Verificar cooldown de 30 min para (h3_res8, device_id_hash, 'restablecimiento') (RF-11).
        if let Some(remaining_secs) = self
            .check_cooldown(
                &mut tx,
                h3_res8_i64,
                cmd.device_hash,
                ReportKind::Restablecimiento,
                cmd.received_at,
            )
            .await?
        {
            tx.rollback()
                .await
                .map_err(|source| ApplicationError::Storage {
                    context: "rollback restoration transaction on cooldown",
                    source,
                })?;
            return Err(DomainError::report_cooldown_active(remaining_secs).into());
        }

        // 2. Leer estado actual de la celda (FOR UPDATE) y evaluar TTL inmediato on-write (RF-09).
        let current_cell = load_cell_state_for_update(&mut tx, h3_res8_i64).await?;
        let effective = effective_cell_state(current_cell.as_ref(), cmd.received_at);

        // 3. En `sin_luz_confirmado`, cargar restablecimientos del episodio dentro de la ventana de 45 min.
        let episode_events = if effective.estado == CellStatus::SinLuzConfirmado {
            let window_start =
                cmd.received_at - Duration::minutes(self.consensus_config.consensus_window_minutes);
            load_episode_events(
                &mut tx,
                h3_res8_i64,
                effective.episodio_id,
                ReportKind::Restablecimiento,
                Some(window_start),
            )
            .await?
        } else {
            Vec::new()
        };

        // 4. Evaluar transición pura de restablecimiento (hora exclusivamente del servidor, RF-05/RF-07).
        let event_input = RestorationEventInput {
            device_hash: cmd.device_hash,
            received_at: cmd.received_at,
        };
        let transition = apply_restoration_event(
            current_cell.as_ref(),
            &episode_events,
            &event_input,
            self.consensus_config,
        );

        // 5. Actualizar `celdas_h3_estado` si la celda no existía o cambió de estado/marca temporal.
        let state_changed = current_cell.as_ref() != Some(&transition.next_state);
        let must_upsert = current_cell.is_none() || state_changed;
        if must_upsert {
            upsert_cell_state(&mut tx, &cmd.cell, &transition.next_state).await?;
        }

        // 6. Registrar evento de restablecimiento en `reportes_eventos`.
        insert_report_event(
            &mut tx,
            NewReportEventRow {
                h3_res8: h3_res8_i64,
                episodio_id: transition.event_episodio_id,
                tipo: ReportKind::Restablecimiento,
                origen_ubicacion: cmd.location_origin,
                device_hash: cmd.device_hash,
                hora_declarada_at: cmd.received_at,
                hora_recibida_at: cmd.received_at,
                franja_habitual: None,
                tiempo_estimado_horas: None,
                solo_historico: false,
            },
        )
        .await?;

        tx.commit()
            .await
            .map_err(|source| ApplicationError::Storage {
                context: "commit restoration report transaction",
                source,
            })?;

        Ok(PersistedRestoration {
            state: transition.next_state,
            event_episodio_id: transition.event_episodio_id,
            transitioned_to_con_luz: transition.transitioned_to_con_luz,
            state_changed: must_upsert,
        })
    }

    async fn begin_cell_tx(
        &self,
        h3_res8_i64: i64,
    ) -> Result<Transaction<'_, Postgres>, ApplicationError> {
        let mut tx = self
            .pool
            .begin()
            .await
            .map_err(|source| ApplicationError::Storage {
                context: "begin cell report transaction",
                source,
            })?;

        sqlx::query("SET LOCAL statement_timeout = '5s'")
            .execute(&mut *tx)
            .await
            .map_err(|source| ApplicationError::Storage {
                context: "set transaction statement_timeout",
                source,
            })?;

        sqlx::query("SELECT pg_advisory_xact_lock($1)")
            .bind(h3_res8_i64)
            .execute(&mut *tx)
            .await
            .map_err(|source| ApplicationError::Storage {
                context: "acquire pg_advisory_xact_lock for h3_res8",
                source,
            })?;

        Ok(tx)
    }

    async fn check_cooldown(
        &self,
        tx: &mut Transaction<'_, Postgres>,
        h3_res8_i64: i64,
        device_hash: DeviceHash,
        kind: ReportKind,
        now: DateTime<Utc>,
    ) -> Result<Option<u64>, ApplicationError> {
        if self.cooldown_seconds <= 0 {
            return Ok(None);
        }

        let last_received: Option<DateTime<Utc>> = sqlx::query_scalar(
            "SELECT hora_recibida_at \
             FROM reportes_eventos \
             WHERE h3_res8 = $1 \
               AND device_id_hash = $2 \
               AND tipo = $3 \
             ORDER BY hora_recibida_at DESC \
             LIMIT 1",
        )
        .bind(h3_res8_i64)
        .bind(device_hash.as_bytes().as_slice())
        .bind(kind.as_str())
        .fetch_optional(&mut **tx)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "checking report cooldown",
            source,
        })?;

        let Some(last_at) = last_received else {
            return Ok(None);
        };

        let cooldown = Duration::seconds(self.cooldown_seconds);
        let elapsed = now.signed_duration_since(last_at);
        if elapsed < cooldown {
            let remaining = cooldown - elapsed;
            let remaining_secs = if remaining.subsec_nanos() > 0 {
                remaining.num_seconds().saturating_add(1)
            } else {
                remaining.num_seconds()
            }
            .max(1);
            let remaining_u64 = u64::try_from(remaining_secs).unwrap_or(1);
            return Ok(Some(remaining_u64));
        }

        Ok(None)
    }
}

impl ReportRepository for PgReportRepository {
    fn record_outage(
        &self,
        cmd: PersistOutageCommand,
    ) -> BoxFuture<'_, Result<PersistedOutage, ApplicationError>> {
        Box::pin(self.record_outage_impl(cmd))
    }

    fn record_restoration(
        &self,
        cmd: PersistRestorationCommand,
    ) -> BoxFuture<'_, Result<PersistedRestoration, ApplicationError>> {
        Box::pin(self.record_restoration_impl(cmd))
    }
}

async fn load_cell_state_for_update(
    tx: &mut Transaction<'_, Postgres>,
    h3_res8_i64: i64,
) -> Result<Option<CellStateRecord>, ApplicationError> {
    let row: Option<CellStateRow> = sqlx::query_as(
        "SELECT \
             estado, \
             origen_resolucion, \
             episodio_id, \
             ultimo_corte_declarado_at, \
             ultimo_corte_recibido_at, \
             expiracion_ttl_at, \
             ultimo_restablecimiento_at, \
             ultima_actualizacion_at, \
             reportes_episodio_count, \
             franja_predominante, \
             tiempo_estimado_mediana, \
             tiempo_estimado_muestras \
         FROM celdas_h3_estado \
         WHERE h3_res8 = $1 \
         FOR UPDATE",
    )
    .bind(h3_res8_i64)
    .fetch_optional(&mut **tx)
    .await
    .map_err(|source| ApplicationError::Storage {
        context: "loading celdas_h3_estado FOR UPDATE",
        source,
    })?;

    row.map(decode_cell_state_row).transpose()
}

async fn load_episode_events(
    tx: &mut Transaction<'_, Postgres>,
    h3_res8_i64: i64,
    episodio_id: i64,
    kind: ReportKind,
    since_received_at: Option<DateTime<Utc>>,
) -> Result<Vec<EpisodeEventSummary>, ApplicationError> {
    let rows: Vec<EpisodeEventRow> = match since_received_at {
        Some(since) => sqlx::query_as(
            "SELECT \
                 device_id_hash, \
                 tipo, \
                 hora_recibida_at, \
                 franja_habitual, \
                 tiempo_estimado_horas \
             FROM reportes_eventos \
             WHERE h3_res8 = $1 \
               AND episodio_id = $2 \
               AND tipo = $3 \
               AND NOT solo_historico \
               AND hora_recibida_at >= $4 \
             ORDER BY hora_recibida_at ASC",
        )
        .bind(h3_res8_i64)
        .bind(episodio_id)
        .bind(kind.as_str())
        .bind(since)
        .fetch_all(&mut **tx)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "loading windowed episode events",
            source,
        })?,
        None => sqlx::query_as(
            "SELECT \
                 device_id_hash, \
                 tipo, \
                 hora_recibida_at, \
                 franja_habitual, \
                 tiempo_estimado_horas \
             FROM reportes_eventos \
             WHERE h3_res8 = $1 \
               AND episodio_id = $2 \
               AND tipo = $3 \
               AND NOT solo_historico \
             ORDER BY hora_recibida_at ASC",
        )
        .bind(h3_res8_i64)
        .bind(episodio_id)
        .bind(kind.as_str())
        .fetch_all(&mut **tx)
        .await
        .map_err(|source| ApplicationError::Storage {
            context: "loading episode events",
            source,
        })?,
    };

    rows.into_iter().map(decode_episode_event_row).collect()
}

async fn upsert_cell_state(
    tx: &mut Transaction<'_, Postgres>,
    cell: &ResolvedCell,
    state: &CellStateRecord,
) -> Result<(), ApplicationError> {
    if state.estado == CellStatus::SinDatos {
        return Err(ApplicationError::Internal {
            message: "cannot persist sin_datos into celdas_h3_estado".to_owned(),
        });
    }

    let median_decimal = state
        .metrics
        .tiempo_estimado_mediana
        .map(|val| f64_to_decimal_2dp(val, "tiempo_estimado_mediana"))
        .transpose()?;
    let reportes_count = i32::try_from(state.metrics.reportes_episodio_count).unwrap_or(i32::MAX);
    let muestras_count = i32::try_from(state.metrics.tiempo_estimado_muestras).unwrap_or(i32::MAX);

    sqlx::query(
        "INSERT INTO celdas_h3_estado ( \
             h3_res8, \
             h3_res7, \
             parroquia_id, \
             municipio_id, \
             estado_id, \
             centroide, \
             estado, \
             origen_resolucion, \
             episodio_id, \
             ultimo_corte_declarado_at, \
             ultimo_corte_recibido_at, \
             expiracion_ttl_at, \
             ultimo_restablecimiento_at, \
             ultima_actualizacion_at, \
             reportes_episodio_count, \
             franja_predominante, \
             tiempo_estimado_mediana, \
             tiempo_estimado_muestras \
         ) VALUES ( \
             $1, $2, $3, $4, $5, \
             ST_SetSRID(ST_MakePoint($6, $7), 4326), \
             $8, $9, $10, $11, $12, $13, $14, $15, $16, $17, $18, $19 \
         ) \
         ON CONFLICT (h3_res8) DO UPDATE SET \
             estado = EXCLUDED.estado, \
             origen_resolucion = EXCLUDED.origen_resolucion, \
             episodio_id = EXCLUDED.episodio_id, \
             ultimo_corte_declarado_at = EXCLUDED.ultimo_corte_declarado_at, \
             ultimo_corte_recibido_at = EXCLUDED.ultimo_corte_recibido_at, \
             expiracion_ttl_at = EXCLUDED.expiracion_ttl_at, \
             ultimo_restablecimiento_at = EXCLUDED.ultimo_restablecimiento_at, \
             ultima_actualizacion_at = EXCLUDED.ultima_actualizacion_at, \
             reportes_episodio_count = EXCLUDED.reportes_episodio_count, \
             franja_predominante = EXCLUDED.franja_predominante, \
             tiempo_estimado_mediana = EXCLUDED.tiempo_estimado_mediana, \
             tiempo_estimado_muestras = EXCLUDED.tiempo_estimado_muestras",
    )
    .bind(cell.h3_res8.as_i64())
    .bind(cell.h3_res7.as_i64())
    .bind(cell.parroquia_id)
    .bind(cell.municipio_id)
    .bind(cell.estado_id)
    .bind(cell.centroide.lng)
    .bind(cell.centroide.lat)
    .bind(state.estado.as_str())
    .bind(state.origen_resolucion.map(ResolutionOrigin::as_str))
    .bind(state.episodio_id)
    .bind(state.ultimo_corte_declarado_at)
    .bind(state.ultimo_corte_recibido_at)
    .bind(state.expiracion_ttl_at)
    .bind(state.ultimo_restablecimiento_at)
    .bind(state.ultima_actualizacion_at)
    .bind(reportes_count)
    .bind(
        state
            .metrics
            .franja_predominante
            .map(FranjaHabitual::as_str),
    )
    .bind(median_decimal)
    .bind(muestras_count)
    .execute(&mut **tx)
    .await
    .map_err(|source| ApplicationError::Storage {
        context: "upserting celdas_h3_estado",
        source,
    })?;

    Ok(())
}

struct NewReportEventRow {
    h3_res8: i64,
    episodio_id: i64,
    tipo: ReportKind,
    origen_ubicacion: LocationOrigin,
    device_hash: DeviceHash,
    hora_declarada_at: DateTime<Utc>,
    hora_recibida_at: DateTime<Utc>,
    franja_habitual: Option<FranjaHabitual>,
    tiempo_estimado_horas: Option<f64>,
    solo_historico: bool,
}

async fn insert_report_event(
    tx: &mut Transaction<'_, Postgres>,
    event: NewReportEventRow,
) -> Result<(), ApplicationError> {
    let estimated_decimal = event
        .tiempo_estimado_horas
        .map(|val| f64_to_decimal_2dp(val, "tiempo_estimado_horas"))
        .transpose()?;

    sqlx::query(
        "INSERT INTO reportes_eventos ( \
             h3_res8, \
             episodio_id, \
             tipo, \
             origen_ubicacion, \
             device_id_hash, \
             hora_declarada_at, \
             hora_recibida_at, \
             franja_habitual, \
             tiempo_estimado_horas, \
             solo_historico \
         ) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)",
    )
    .bind(event.h3_res8)
    .bind(event.episodio_id)
    .bind(event.tipo.as_str())
    .bind(event.origen_ubicacion.as_str())
    .bind(event.device_hash.as_bytes().as_slice())
    .bind(event.hora_declarada_at)
    .bind(event.hora_recibida_at)
    .bind(event.franja_habitual.map(FranjaHabitual::as_str))
    .bind(estimated_decimal)
    .bind(event.solo_historico)
    .execute(&mut **tx)
    .await
    .map_err(|source| ApplicationError::Storage {
        context: "inserting reportes_eventos",
        source,
    })?;

    Ok(())
}

fn decode_cell_state_row(row: CellStateRow) -> Result<CellStateRecord, ApplicationError> {
    let estado = CellStatus::from_str(&row.estado).map_err(|err| ApplicationError::Internal {
        message: format!("invalid estado stored in celdas_h3_estado: {err}"),
    })?;
    let origen_resolucion = row
        .origen_resolucion
        .as_deref()
        .map(ResolutionOrigin::from_str)
        .transpose()
        .map_err(|err| ApplicationError::Internal {
            message: format!("invalid origen_resolucion stored in celdas_h3_estado: {err}"),
        })?;
    let franja_predominante = row
        .franja_predominante
        .as_deref()
        .map(FranjaHabitual::parse)
        .transpose()
        .map_err(|err| ApplicationError::Internal {
            message: format!("invalid franja_predominante stored in celdas_h3_estado: {err}"),
        })?;
    let tiempo_estimado_mediana = row
        .tiempo_estimado_mediana
        .map(|dec| decimal_to_f64(dec, "tiempo_estimado_mediana"))
        .transpose()?;
    let reportes_episodio_count =
        u32::try_from(row.reportes_episodio_count).map_err(|_| ApplicationError::Internal {
            message: "negative reportes_episodio_count stored in celdas_h3_estado".to_owned(),
        })?;
    let tiempo_estimado_muestras =
        u32::try_from(row.tiempo_estimado_muestras).map_err(|_| ApplicationError::Internal {
            message: "negative tiempo_estimado_muestras stored in celdas_h3_estado".to_owned(),
        })?;

    Ok(CellStateRecord {
        estado,
        origen_resolucion,
        episodio_id: row.episodio_id,
        ultimo_corte_declarado_at: row.ultimo_corte_declarado_at,
        ultimo_corte_recibido_at: row.ultimo_corte_recibido_at,
        expiracion_ttl_at: row.expiracion_ttl_at,
        ultimo_restablecimiento_at: row.ultimo_restablecimiento_at,
        ultima_actualizacion_at: row.ultima_actualizacion_at,
        metrics: EpisodeMetrics {
            reportes_episodio_count,
            franja_predominante,
            tiempo_estimado_mediana,
            tiempo_estimado_muestras,
        },
    })
}

fn decode_episode_event_row(row: EpisodeEventRow) -> Result<EpisodeEventSummary, ApplicationError> {
    let hash_bytes: [u8; 32] =
        row.device_id_hash
            .as_slice()
            .try_into()
            .map_err(|_| ApplicationError::Internal {
                message: "invalid device_id_hash length stored in reportes_eventos".to_owned(),
            })?;
    let kind = ReportKind::from_str(&row.tipo).map_err(|err| ApplicationError::Internal {
        message: format!("invalid tipo stored in reportes_eventos: {err}"),
    })?;
    let franja_habitual = row
        .franja_habitual
        .as_deref()
        .map(FranjaHabitual::parse)
        .transpose()
        .map_err(|err| ApplicationError::Internal {
            message: format!("invalid franja_habitual stored in reportes_eventos: {err}"),
        })?;
    let tiempo_estimado_horas = row
        .tiempo_estimado_horas
        .map(|dec| decimal_to_f64(dec, "tiempo_estimado_horas"))
        .transpose()?;

    Ok(EpisodeEventSummary {
        device_hash: DeviceHash::new(hash_bytes),
        kind,
        received_at: row.hora_recibida_at,
        franja_habitual,
        tiempo_estimado_horas,
    })
}

fn f64_to_decimal_2dp(value: f64, field: &'static str) -> Result<Decimal, ApplicationError> {
    if !value.is_finite() {
        return Err(ApplicationError::Internal {
            message: format!("non-finite numeric value for {field}"),
        });
    }
    let dec = Decimal::try_from(value).map_err(|err| ApplicationError::Internal {
        message: format!("failed to convert {field} to Decimal: {err}"),
    })?;
    Ok(dec.round_dp(2))
}

fn decimal_to_f64(value: Decimal, field: &'static str) -> Result<f64, ApplicationError> {
    value.to_f64().ok_or_else(|| ApplicationError::Internal {
        message: format!("failed to convert Decimal {field} to f64"),
    })
}
