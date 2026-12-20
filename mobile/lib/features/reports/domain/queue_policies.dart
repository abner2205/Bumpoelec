import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_validation.dart';
import 'package:flutter/foundation.dart' show immutable;

/// Capacidad máxima acotada de la cola offline bajo política FIFO (RF-07.1).
const int maxQueueItems = 20;

/// Expiración estricta para reportes de caída respecto a `hora_declarada` (`>= 12 h`).
const Duration outageExpiration = Duration(hours: 12);

/// Expiración estricta para reportes de restablecimiento en cola (`> 60 min`).
const Duration restorationExpiration = Duration(minutes: 60);

/// Tolerancia máxima de adelanto/retroceso de reloj local (`<= 5 min`).
const Duration clockSkewThreshold = Duration(minutes: 5);

/// Ventana oficial de cooldown territorial tras reporte exitoso o `409`.
const Duration cooldownDuration = Duration(minutes: 30);

/// Techo máximo de espera `retry_until` impuesto por `429` (`15 min`).
const Duration maxRetryAfter = Duration(seconds: 900);

/// Espera por defecto si `429` no incluye un `Retry-After` válido.
const Duration defaultRetryAfter = Duration(seconds: 60);

/// Espera base del backoff exponencial para errores temporales.
const Duration backoffBase = Duration(seconds: 30);

/// Multiplicador del backoff exponencial (`30 -> 60 -> 120 -> 240 -> 300 s`).
const int backoffMultiplier = 2;

/// Techo máximo del backoff exponencial entre intentos automáticos (`5 min`).
const Duration backoffMax = Duration(seconds: 300);

/// Máximo de intentos fallidos antes de pausar el ítem (`pausado por intentos`).
const int maxAutoRetryAttempts = 10;

/// Construye la clave territorial normalizada para una celda H3.
String cooldownKeyForH3(String h3Index) =>
    'h3:${h3Index.trim().toLowerCase()}';

/// Construye la clave territorial normalizada para una parroquia oficial.
String cooldownKeyForParroquia(int parroquiaId) => 'parroquia:$parroquiaId';

/// Construye la clave territorial normalizada para un sector OSM.
String cooldownKeyForSector(int sectorId) => 'sector:$sectorId';

/// Motivo por el cual un ítem fue descartado automáticamente de la cola.
enum QueueDiscardReason {
  /// Caída con antigüedad `>= 12 h` respecto a su `hora_declarada`.
  expiredOutage,

  /// Restablecimiento con permanencia `> 60 min` en la cola.
  expiredRestoration,

  /// Caída sin `hora_declarada` válida o sin zona horaria explícita.
  invalidTimestamp,

  /// Salto de reloj anómalo (`> 5 min` hacia atrás) que impide verificar edad.
  clockSkew,
}

/// Par inmutable de ítem descartado y el motivo del descarte.
@immutable
class DiscardedQueueItem {
  const DiscardedQueueItem({
    required this.item,
    required this.reason,
  });

  final QueuedReportItem item;
  final QueueDiscardReason reason;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiscardedQueueItem &&
          item == other.item &&
          reason == other.reason;

  @override
  int get hashCode => Object.hash(item, reason);

  @override
  String toString() =>
      'DiscardedQueueItem(id: ${item.id}, reason: ${reason.name})';
}

/// Resultado inmutable de depurar expirados y desfases de reloj en la cola.
@immutable
class QueuePurgeResult {
  QueuePurgeResult({
    required List<QueuedReportItem> remaining,
    required List<DiscardedQueueItem> discarded,
  }) : remaining = List<QueuedReportItem>.unmodifiable(remaining),
       discarded = List<DiscardedQueueItem>.unmodifiable(discarded);

  final List<QueuedReportItem> remaining;
  final List<DiscardedQueueItem> discarded;
}

/// Resultado inmutable de aplicar depuración previa y tope FIFO `<= 20`.
@immutable
class FifoEnforcementResult {
  FifoEnforcementResult({
    required List<QueuedReportItem> remaining,
    required List<DiscardedQueueItem> discardedExpired,
    required List<QueuedReportItem> evictedFifo,
  }) : remaining = List<QueuedReportItem>.unmodifiable(remaining),
       discardedExpired = List<DiscardedQueueItem>.unmodifiable(
         discardedExpired,
       ),
       evictedFifo = List<QueuedReportItem>.unmodifiable(evictedFifo);

  final List<QueuedReportItem> remaining;
  final List<DiscardedQueueItem> discardedExpired;
  final List<QueuedReportItem> evictedFifo;
}

/// Evalúa si un [QueuedReportItem] debe descartarse por expiración, marca
/// temporal inválida o salto de reloj (`> 5 min`).
///
/// Retorna `null` si el ítem sigue vigente.
QueueDiscardReason? evaluateItemExpiration(
  QueuedReportItem item, {
  required DateTime nowUtc,
}) {
  final utcNow = nowUtc.toUtc();

  if (item.kind == ReportKind.caida) {
    final rawIso = item.horaDeclaradaIso?.trim();
    if (rawIso == null ||
        rawIso.isEmpty ||
        !hasExplicitIso8601Timezone(rawIso)) {
      return QueueDiscardReason.invalidTimestamp;
    }

    final parsed = DateTime.tryParse(rawIso);
    if (parsed == null) {
      return QueueDiscardReason.invalidTimestamp;
    }

    final declaredUtc = parsed.toUtc();
    if (declaredUtc.difference(utcNow) > clockSkewThreshold) {
      return QueueDiscardReason.clockSkew;
    }
    if (utcNow.difference(declaredUtc) >= outageExpiration) {
      return QueueDiscardReason.expiredOutage;
    }
    return null;
  }

  final savedAtUtc = item.savedAt.toUtc();
  if (savedAtUtc.difference(utcNow) > clockSkewThreshold) {
    return QueueDiscardReason.clockSkew;
  }
  if (utcNow.difference(savedAtUtc) > restorationExpiration) {
    return QueueDiscardReason.expiredRestoration;
  }
  return null;
}

/// Separa los ítems vigentes de los expirados o con desfase de reloj inseguro.
QueuePurgeResult purgeExpiredAndSkewedItems(
  List<QueuedReportItem> items, {
  required DateTime nowUtc,
}) {
  final remaining = <QueuedReportItem>[];
  final discarded = <DiscardedQueueItem>[];

  for (final item in items) {
    final reason = evaluateItemExpiration(item, nowUtc: nowUtc);
    if (reason != null) {
      discarded.add(DiscardedQueueItem(item: item, reason: reason));
    } else {
      remaining.add(item);
    }
  }

  return QueuePurgeResult(remaining: remaining, discarded: discarded);
}

DateTime? _clampFutureTimestamp(
  DateTime? target,
  DateTime nowUtc,
  Duration maxDuration,
) {
  if (target == null) return null;
  final targetUtc = target.toUtc();
  final utcNow = nowUtc.toUtc();
  if (!targetUtc.isAfter(utcNow)) return null;

  final ceiling = utcNow.add(maxDuration);
  return targetUtc.isAfter(ceiling) ? ceiling : targetUtc;
}

/// Acota `cooldown_until` a máximo `30 min` desde [nowUtc]; retorna `null` si ya venció.
DateTime? clampCooldownUntil(
  DateTime? cooldownUntil, {
  required DateTime nowUtc,
}) {
  return _clampFutureTimestamp(cooldownUntil, nowUtc, cooldownDuration);
}

/// Acota `retry_until` a máximo `15 min (900 s)` desde [nowUtc]; retorna `null` si ya venció.
DateTime? clampRetryUntil(
  DateTime? retryUntil, {
  required DateTime nowUtc,
}) {
  return _clampFutureTimestamp(retryUntil, nowUtc, maxRetryAfter);
}

/// Acota `next_attempt_at` a máximo `5 min (300 s)` desde [nowUtc]; retorna `null` si ya venció.
DateTime? clampNextAttemptAt(
  DateTime? nextAttemptAt, {
  required DateTime nowUtc,
}) {
  return _clampFutureTimestamp(nextAttemptAt, nowUtc, backoffMax);
}

/// Calcula el retardo del backoff exponencial según el número de fallo:
/// `1 -> 30 s`, `2 -> 60 s`, `3 -> 120 s`, `4 -> 240 s`, `5+ -> 300 s`.
Duration computeBackoffDelay(int retryCount) {
  if (retryCount <= 1) return backoffBase;

  var seconds = backoffBase.inSeconds;
  final maxSeconds = backoffMax.inSeconds;
  for (var attempt = 1; attempt < retryCount; attempt++) {
    if (seconds >= maxSeconds) return backoffMax;
    seconds *= backoffMultiplier;
  }

  return seconds >= maxSeconds ? backoffMax : Duration(seconds: seconds);
}

/// Actualiza un [QueuedReportItem] tras un fallo temporal reintentable
/// (`408`, `5xx`, red o *timeout*).
///
/// Si [wasManualRetry] es `true` y el ítem estaba en
/// [QueuedReportStatus.pausedByAttempts], **permanece** en ese estado para no
/// reactivar reintentos automáticos indefinidos (obs. QA #5).
QueuedReportItem applyRetryableFailure(
  QueuedReportItem item, {
  required DateTime nowUtc,
  required bool wasManualRetry,
}) {
  final utcNow = nowUtc.toUtc();
  final nextRetryCount = item.retryCount + 1;

  if (wasManualRetry && item.status == QueuedReportStatus.pausedByAttempts) {
    return item.copyWith(
      retryCount: nextRetryCount,
      status: QueuedReportStatus.pausedByAttempts,
      clearNextAttemptAt: true,
    );
  }

  if (nextRetryCount >= maxAutoRetryAttempts) {
    return item.copyWith(
      retryCount: nextRetryCount,
      status: QueuedReportStatus.pausedByAttempts,
      clearNextAttemptAt: true,
    );
  }

  final delay = computeBackoffDelay(nextRetryCount);
  return item.copyWith(
    retryCount: nextRetryCount,
    status: QueuedReportStatus.waitingRetry,
    nextAttemptAt: utcNow.add(delay),
  );
}

/// Depura primero ítems expirados/desfasados y luego aplica el tope FIFO `<= 20`.
///
/// Nunca expulsa ítems en estado [QueuedReportStatus.sending] (obs. QA #3); si
/// todos estuvieran enviándose, no expulsa ninguno (caso defensivo).
FifoEnforcementResult enforceFifoLimit(
  List<QueuedReportItem> items, {
  required DateTime nowUtc,
}) {
  final purge = purgeExpiredAndSkewedItems(items, nowUtc: nowUtc);
  final remaining = List<QueuedReportItem>.of(purge.remaining);
  final evicted = <QueuedReportItem>[];

  while (remaining.length > maxQueueItems) {
    final victimIndex = _findOldestEvictableIndex(remaining);
    if (victimIndex == -1) break;
    evicted.add(remaining.removeAt(victimIndex));
  }

  return FifoEnforcementResult(
    remaining: remaining,
    discardedExpired: purge.discarded,
    evictedFifo: evicted,
  );
}

int _findOldestEvictableIndex(List<QueuedReportItem> items) {
  var oldestIndex = -1;
  DateTime? oldestSavedAt;

  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    if (item.status == QueuedReportStatus.sending) continue;

    final candidateSavedAt = item.savedAt.toUtc();
    if (oldestIndex == -1 || candidateSavedAt.isBefore(oldestSavedAt!)) {
      oldestIndex = i;
      oldestSavedAt = candidateSavedAt;
    }
  }

  return oldestIndex;
}

/// Elimina entradas de cooldown vencidas y acota `cooldown_until <= 30 min`.
List<CooldownEntry> pruneCooldowns(
  List<CooldownEntry> entries,
  DateTime nowUtc,
) {
  final pruned = <CooldownEntry>[];

  for (final entry in entries) {
    final clamped = clampCooldownUntil(entry.cooldownUntil, nowUtc: nowUtc);
    if (clamped == null) continue;
    pruned.add(
      clamped == entry.cooldownUntil ? entry : entry.copyWith(cooldownUntil: clamped),
    );
  }

  return List<CooldownEntry>.unmodifiable(pruned);
}

/// Busca un cooldown vigente para [(kind, key)] normalizando la clave y
/// acotando `cooldown_until` al techo máximo de `30 min`.
CooldownEntry? findActiveCooldown(
  List<CooldownEntry> entries, {
  required ReportKind kind,
  required String key,
  required DateTime nowUtc,
}) {
  final normalizedKey = key.trim().toLowerCase();
  CooldownEntry? best;

  for (final entry in entries) {
    if (entry.kind != kind ||
        entry.key.trim().toLowerCase() != normalizedKey) {
      continue;
    }
    final clamped = clampCooldownUntil(entry.cooldownUntil, nowUtc: nowUtc);
    if (clamped == null) continue;

    final candidate =
        clamped == entry.cooldownUntil
            ? entry
            : entry.copyWith(cooldownUntil: clamped);

    if (best == null ||
        candidate.cooldownUntil.isAfter(best.cooldownUntil) ||
        (candidate.cooldownUntil.isAtSameMomentAs(best.cooldownUntil) &&
            candidate.source == CooldownSource.server &&
            best.source != CooldownSource.server)) {
      best = candidate;
    }
  }

  return best;
}

/// Determina si una marca de cooldown puede liberarse al descartar/expulsar/cancelar
/// un ítem pendiente.
///
/// Nunca libera marcas con [CooldownSource.server], ni marcas [CooldownSource.pending]
/// mientras quede otro ítem pendiente con la misma `(key, kind)`.
bool shouldReleaseCooldownOnDrop(
  CooldownEntry entry,
  List<QueuedReportItem> remainingItems,
) {
  if (entry.source != CooldownSource.pending) return false;

  final targetKey = entry.key.trim().toLowerCase();
  return !remainingItems.any(
    (item) =>
        item.kind == entry.kind &&
        item.cooldownKey.trim().toLowerCase() == targetKey,
  );
}
