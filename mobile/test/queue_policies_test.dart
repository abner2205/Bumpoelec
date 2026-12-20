import 'package:bumpoelec_mobile/features/reports/domain/queue_policies.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:flutter_test/flutter_test.dart';

QueuedReportItem _makeOutage({
  required String id,
  required String horaDeclaradaIso,
  required DateTime savedAt,
  String h3Index = '88664d94b7fffff',
  int? parroquiaId,
  int retryCount = 0,
  DateTime? nextAttemptAt,
  QueuedReportStatus status = QueuedReportStatus.waiting,
  String? cooldownKey,
}) {
  return QueuedReportItem(
    id: id,
    kind: ReportKind.caida,
    h3Index: parroquiaId == null ? h3Index : null,
    parroquiaId: parroquiaId,
    horaDeclaradaIso: horaDeclaradaIso,
    savedAt: savedAt,
    retryCount: retryCount,
    nextAttemptAt: nextAttemptAt,
    status: status,
    cooldownKey:
        cooldownKey ??
        (parroquiaId != null
            ? cooldownKeyForParroquia(parroquiaId)
            : cooldownKeyForH3(h3Index)),
  );
}

QueuedReportItem _makeRestoration({
  required String id,
  required DateTime savedAt,
  String h3Index = '88664d94b7fffff',
  int? parroquiaId,
  int retryCount = 0,
  DateTime? nextAttemptAt,
  QueuedReportStatus status = QueuedReportStatus.waiting,
  String? cooldownKey,
}) {
  return QueuedReportItem(
    id: id,
    kind: ReportKind.restablecimiento,
    h3Index: parroquiaId == null ? h3Index : null,
    parroquiaId: parroquiaId,
    savedAt: savedAt,
    retryCount: retryCount,
    nextAttemptAt: nextAttemptAt,
    status: status,
    cooldownKey:
        cooldownKey ??
        (parroquiaId != null
            ? cooldownKeyForParroquia(parroquiaId)
            : cooldownKeyForH3(h3Index)),
  );
}

void main() {
  final nowUtc = DateTime.utc(2026, 12, 19, 18, 0, 0);

  group('Constantes y claves territoriales de cooldown', () {
    test('expone las constantes oficiales del plan', () {
      expect(maxQueueItems, 20);
      expect(outageExpiration, const Duration(hours: 12));
      expect(restorationExpiration, const Duration(minutes: 60));
      expect(clockSkewThreshold, const Duration(minutes: 5));
      expect(cooldownDuration, const Duration(minutes: 30));
      expect(maxRetryAfter, const Duration(seconds: 900));
      expect(defaultRetryAfter, const Duration(seconds: 60));
      expect(backoffBase, const Duration(seconds: 30));
      expect(backoffMultiplier, 2);
      expect(backoffMax, const Duration(seconds: 300));
      expect(maxAutoRetryAttempts, 10);
    });

    test('normaliza claves territoriales de H3 y parroquia', () {
      expect(
        cooldownKeyForH3(' 88664D94B7FFFFF '),
        'h3:88664d94b7fffff',
      );
      expect(cooldownKeyForParroquia(42), 'parroquia:42');
    });
  });

  group('Expiración y defensa ante saltos de reloj en ítems (RF-08.1, RF-08.2)', () {
    test('caída: 11h59m59s sobrevive y 12h00m00s se descarta (borde exacto)', () {
      final survivingTime = nowUtc.subtract(
        const Duration(hours: 11, minutes: 59, seconds: 59),
      );
      final expiredTime = nowUtc.subtract(const Duration(hours: 12));

      final survivingItem = _makeOutage(
        id: 'ok',
        horaDeclaradaIso: survivingTime.toIso8601String(),
        savedAt: nowUtc.subtract(const Duration(minutes: 10)),
      );
      final expiredItem = _makeOutage(
        id: 'expired',
        horaDeclaradaIso: expiredTime.toIso8601String(),
        savedAt: nowUtc.subtract(const Duration(minutes: 10)),
      );

      expect(evaluateItemExpiration(survivingItem, nowUtc: nowUtc), isNull);
      expect(
        evaluateItemExpiration(expiredItem, nowUtc: nowUtc),
        QueueDiscardReason.expiredOutage,
      );

      final result = purgeExpiredAndSkewedItems(
        [survivingItem, expiredItem],
        nowUtc: nowUtc,
      );
      expect(result.remaining, [survivingItem]);
      expect(result.discarded.length, 1);
      expect(result.discarded.first.item, expiredItem);
      expect(result.discarded.first.reason, QueueDiscardReason.expiredOutage);
    });

    test('caída acepta ISO-8601 con offset explícito -04:00', () {
      // 06:00:01-04:00 == 10:00:01Z -> 7h59m59s antes de 18:00:00Z
      final okItem = _makeOutage(
        id: 'vet-ok',
        horaDeclaradaIso: '2026-12-19T06:00:01-04:00',
        savedAt: nowUtc,
      );
      // 02:00:00-04:00 == 06:00:00Z -> exactamente 12h antes de 18:00:00Z
      final oldItem = _makeOutage(
        id: 'vet-old',
        horaDeclaradaIso: '2026-12-19T02:00:00-04:00',
        savedAt: nowUtc,
      );

      expect(evaluateItemExpiration(okItem, nowUtc: nowUtc), isNull);
      expect(
        evaluateItemExpiration(oldItem, nowUtc: nowUtc),
        QueueDiscardReason.expiredOutage,
      );
    });

    test('caída con horaDeclaradaIso faltante, vacía, inválida o sin TZ se descarta', () {
      final missing = QueuedReportItem(
        id: 'missing',
        kind: ReportKind.caida,
        h3Index: '88664d94b7fffff',
        horaDeclaradaIso: null,
        savedAt: nowUtc,
        cooldownKey: cooldownKeyForH3('88664d94b7fffff'),
      );
      final blank = _makeOutage(
        id: 'blank',
        horaDeclaradaIso: '   ',
        savedAt: nowUtc,
      );
      final garbage = _makeOutage(
        id: 'garbage',
        horaDeclaradaIso: 'no-es-una-fecha',
        savedAt: nowUtc,
      );
      final naive = _makeOutage(
        id: 'naive',
        horaDeclaradaIso: '2026-12-19T17:00:00',
        savedAt: nowUtc,
      );

      for (final item in [missing, blank, garbage, naive]) {
        expect(
          evaluateItemExpiration(item, nowUtc: nowUtc),
          QueueDiscardReason.invalidTimestamp,
          reason: 'Debe descartar ${item.id} como invalidTimestamp',
        );
      }
    });

    test('caída con salto de reloj: <= 5 min adelante sobrevive, > 5 min se descarta', () {
      final allowedAhead = _makeOutage(
        id: 'allowed',
        horaDeclaradaIso: nowUtc.add(const Duration(minutes: 5)).toIso8601String(),
        savedAt: nowUtc,
      );
      final skewedAhead = _makeOutage(
        id: 'skewed',
        horaDeclaradaIso: nowUtc
            .add(const Duration(minutes: 5, seconds: 1))
            .toIso8601String(),
        savedAt: nowUtc,
      );

      expect(evaluateItemExpiration(allowedAhead, nowUtc: nowUtc), isNull);
      expect(
        evaluateItemExpiration(skewedAhead, nowUtc: nowUtc),
        QueueDiscardReason.clockSkew,
      );
    });

    test('restablecimiento: 60m00s sobrevive y 60m01s se descarta (borde exacto)', () {
      final surviving = _makeRestoration(
        id: 'rest-ok',
        savedAt: nowUtc.subtract(const Duration(minutes: 60)),
      );
      final expired = _makeRestoration(
        id: 'rest-expired',
        savedAt: nowUtc.subtract(const Duration(minutes: 60, seconds: 1)),
      );

      expect(evaluateItemExpiration(surviving, nowUtc: nowUtc), isNull);
      expect(
        evaluateItemExpiration(expired, nowUtc: nowUtc),
        QueueDiscardReason.expiredRestoration,
      );

      final result = purgeExpiredAndSkewedItems(
        [surviving, expired],
        nowUtc: nowUtc,
      );
      expect(result.remaining, [surviving]);
      expect(result.discarded.single.reason, QueueDiscardReason.expiredRestoration);
    });

    test('restablecimiento con salto de reloj: <= 5 min adelante sobrevive, > 5 min se descarta', () {
      final allowedAhead = _makeRestoration(
        id: 'rest-allowed',
        savedAt: nowUtc.add(const Duration(minutes: 5)),
      );
      final skewedAhead = _makeRestoration(
        id: 'rest-skewed',
        savedAt: nowUtc.add(const Duration(minutes: 5, seconds: 1)),
      );

      expect(evaluateItemExpiration(allowedAhead, nowUtc: nowUtc), isNull);
      expect(
        evaluateItemExpiration(skewedAhead, nowUtc: nowUtc),
        QueueDiscardReason.clockSkew,
      );
    });
  });

  group('Defensa ante saltos de reloj en temporizadores (RF-08.2)', () {
    test('clampCooldownUntil acota a 30 min y retorna null si ya venció', () {
      expect(clampCooldownUntil(null, nowUtc: nowUtc), isNull);
      expect(clampCooldownUntil(nowUtc, nowUtc: nowUtc), isNull);
      expect(
        clampCooldownUntil(
          nowUtc.subtract(const Duration(seconds: 1)),
          nowUtc: nowUtc,
        ),
        isNull,
      );

      final withinLimit = nowUtc.add(const Duration(minutes: 12));
      expect(
        clampCooldownUntil(withinLimit, nowUtc: nowUtc),
        withinLimit,
      );

      final tooFar = nowUtc.add(const Duration(hours: 4));
      expect(
        clampCooldownUntil(tooFar, nowUtc: nowUtc),
        nowUtc.add(const Duration(minutes: 30)),
      );
    });

    test('clampRetryUntil acota a 15 min (900 s) y retorna null si ya venció', () {
      expect(clampRetryUntil(null, nowUtc: nowUtc), isNull);
      expect(clampRetryUntil(nowUtc, nowUtc: nowUtc), isNull);
      expect(
        clampRetryUntil(
          nowUtc.subtract(const Duration(minutes: 2)),
          nowUtc: nowUtc,
        ),
        isNull,
      );

      final withinLimit = nowUtc.add(const Duration(seconds: 450));
      expect(clampRetryUntil(withinLimit, nowUtc: nowUtc), withinLimit);

      final tooFar = nowUtc.add(const Duration(minutes: 45));
      expect(
        clampRetryUntil(tooFar, nowUtc: nowUtc),
        nowUtc.add(const Duration(seconds: 900)),
      );
    });

    test('clampNextAttemptAt acota a 5 min (300 s) y retorna null si ya venció', () {
      expect(clampNextAttemptAt(null, nowUtc: nowUtc), isNull);
      expect(clampNextAttemptAt(nowUtc, nowUtc: nowUtc), isNull);
      expect(
        clampNextAttemptAt(
          nowUtc.subtract(const Duration(seconds: 30)),
          nowUtc: nowUtc,
        ),
        isNull,
      );

      final withinLimit = nowUtc.add(const Duration(seconds: 120));
      expect(clampNextAttemptAt(withinLimit, nowUtc: nowUtc), withinLimit);

      final tooFar = nowUtc.add(const Duration(hours: 2));
      expect(
        clampNextAttemptAt(tooFar, nowUtc: nowUtc),
        nowUtc.add(const Duration(seconds: 300)),
      );
    });
  });

  group('Backoff exponencial y transiciones de estado (RF-08.7)', () {
    test('sigue la secuencia exacta 30 -> 60 -> 120 -> 240 -> 300 -> 300 s', () {
      expect(computeBackoffDelay(0), const Duration(seconds: 30));
      expect(computeBackoffDelay(1), const Duration(seconds: 30));
      expect(computeBackoffDelay(2), const Duration(seconds: 60));
      expect(computeBackoffDelay(3), const Duration(seconds: 120));
      expect(computeBackoffDelay(4), const Duration(seconds: 240));
      expect(computeBackoffDelay(5), const Duration(seconds: 300));
      expect(computeBackoffDelay(6), const Duration(seconds: 300));
      expect(computeBackoffDelay(10), const Duration(seconds: 300));
      expect(computeBackoffDelay(1000), const Duration(seconds: 300));
    });

    test('aplica waitingRetry hasta el intento 9 y pausedByAttempts en el 10', () {
      var item = _makeRestoration(id: 'retry-item', savedAt: nowUtc);

      final expectedDelays = <int>[30, 60, 120, 240, 300, 300, 300, 300, 300];
      for (var attempt = 1; attempt <= 9; attempt++) {
        item = applyRetryableFailure(
          item,
          nowUtc: nowUtc,
          wasManualRetry: false,
        );
        expect(item.retryCount, attempt);
        expect(item.status, QueuedReportStatus.waitingRetry);
        expect(
          item.nextAttemptAt,
          nowUtc.add(Duration(seconds: expectedDelays[attempt - 1])),
        );
      }

      // Intento 10 -> pausado por intentos con nextAttemptAt = null
      item = applyRetryableFailure(
        item,
        nowUtc: nowUtc,
        wasManualRetry: false,
      );
      expect(item.retryCount, 10);
      expect(item.status, QueuedReportStatus.pausedByAttempts);
      expect(item.nextAttemptAt, isNull);
    });

    test('fallo tras reintento manual mantiene pausedByAttempts (obs. QA #5)', () {
      final pausedItem = _makeRestoration(
        id: 'paused-manual',
        savedAt: nowUtc,
        retryCount: 10,
        status: QueuedReportStatus.pausedByAttempts,
      );

      final updated = applyRetryableFailure(
        pausedItem,
        nowUtc: nowUtc,
        wasManualRetry: true,
      );
      expect(updated.retryCount, 11);
      expect(updated.status, QueuedReportStatus.pausedByAttempts);
      expect(updated.nextAttemptAt, isNull);
    });

    test('fallo manual sobre ítem pausado incluso con retryCount < 10 permanece pausado', () {
      final pausedItem = _makeRestoration(
        id: 'paused-low-count',
        savedAt: nowUtc,
        retryCount: 3,
        status: QueuedReportStatus.pausedByAttempts,
      );

      final updated = applyRetryableFailure(
        pausedItem,
        nowUtc: nowUtc,
        wasManualRetry: true,
      );
      expect(updated.retryCount, 4);
      expect(updated.status, QueuedReportStatus.pausedByAttempts);
      expect(updated.nextAttemptAt, isNull);
    });
  });

  group('Política FIFO <= 20 ítems (RF-07.1, obs. QA #3)', () {
    test('depura expirados primero y evita expulsar ítems vigentes', () {
      final expired = _makeRestoration(
        id: 'expired-first',
        savedAt: nowUtc.subtract(const Duration(minutes: 61)),
      );
      final validItems = List<QueuedReportItem>.generate(
        20,
        (i) => _makeRestoration(
          id: 'item-$i',
          savedAt: nowUtc.subtract(Duration(minutes: 20 - i)),
        ),
      );

      final result = enforceFifoLimit(
        [expired, ...validItems],
        nowUtc: nowUtc,
      );

      expect(result.discardedExpired.length, 1);
      expect(result.discardedExpired.single.item.id, 'expired-first');
      expect(
        result.discardedExpired.single.reason,
        QueueDiscardReason.expiredRestoration,
      );
      expect(result.evictedFifo, isEmpty);
      expect(result.remaining.length, 20);
    });

    test('expulsa el más antiguo distinto de sending cuando supera 20', () {
      final oldestSending = _makeRestoration(
        id: 'oldest-sending',
        savedAt: nowUtc.subtract(const Duration(minutes: 30)),
        status: QueuedReportStatus.sending,
      );
      final secondOldest = _makeRestoration(
        id: 'second-oldest',
        savedAt: nowUtc.subtract(const Duration(minutes: 29)),
      );
      final rest = List<QueuedReportItem>.generate(
        19,
        (i) => _makeRestoration(
          id: 'item-$i',
          savedAt: nowUtc.subtract(Duration(minutes: 28 - i)),
        ),
      );

      final result = enforceFifoLimit(
        [oldestSending, secondOldest, ...rest],
        nowUtc: nowUtc,
      );

      expect(result.discardedExpired, isEmpty);
      expect(result.evictedFifo.map((e) => e.id), ['second-oldest']);
      expect(result.remaining.length, 20);
      expect(result.remaining.any((e) => e.id == 'oldest-sending'), isTrue);
      expect(result.remaining.any((e) => e.id == 'second-oldest'), isFalse);
    });

    test('caso defensivo: si todos están en sending no expulsa ninguno', () {
      final allSending = List<QueuedReportItem>.generate(
        21,
        (i) => _makeRestoration(
          id: 'sending-$i',
          savedAt: nowUtc.subtract(Duration(minutes: 21 - i)),
          status: QueuedReportStatus.sending,
        ),
      );

      final result = enforceFifoLimit(allSending, nowUtc: nowUtc);
      expect(result.discardedExpired, isEmpty);
      expect(result.evictedFifo, isEmpty);
      expect(result.remaining.length, 21);
    });
  });

  group('Helpers de cooldown (RF-07.5, obs. QA #4)', () {
    test('pruneCooldowns elimina vencidos y acota futuros > 30 min', () {
      final expired = CooldownEntry(
        key: 'h3:88664d94b7fffff',
        kind: ReportKind.caida,
        cooldownUntil: nowUtc.subtract(const Duration(seconds: 1)),
        source: CooldownSource.pending,
      );
      final valid = CooldownEntry(
        key: 'parroquia:10',
        kind: ReportKind.restablecimiento,
        cooldownUntil: nowUtc.add(const Duration(minutes: 15)),
        source: CooldownSource.server,
      );
      final skewed = CooldownEntry(
        key: 'parroquia:11',
        kind: ReportKind.caida,
        cooldownUntil: nowUtc.add(const Duration(hours: 3)),
        source: CooldownSource.server,
      );

      final pruned = pruneCooldowns([expired, valid, skewed], nowUtc);
      expect(pruned.length, 2);
      expect(pruned[0], valid);
      expect(pruned[1].key, 'parroquia:11');
      expect(
        pruned[1].cooldownUntil,
        nowUtc.add(const Duration(minutes: 30)),
      );
    });

    test('findActiveCooldown filtra por (kind, key) normalizado y acota reloj', () {
      final entries = [
        CooldownEntry(
          key: 'h3:88664d94b7fffff',
          kind: ReportKind.caida,
          cooldownUntil: nowUtc.add(const Duration(hours: 2)),
          source: CooldownSource.server,
        ),
        CooldownEntry(
          key: 'h3:88664d94b7fffff',
          kind: ReportKind.restablecimiento,
          cooldownUntil: nowUtc.subtract(const Duration(seconds: 10)),
          source: CooldownSource.pending,
        ),
      ];

      final active = findActiveCooldown(
        entries,
        kind: ReportKind.caida,
        key: ' H3:88664D94B7FFFFF ',
        nowUtc: nowUtc,
      );
      expect(active, isNotNull);
      expect(active!.cooldownUntil, nowUtc.add(const Duration(minutes: 30)));
      expect(active.source, CooldownSource.server);

      final expiredMatch = findActiveCooldown(
        entries,
        kind: ReportKind.restablecimiento,
        key: 'h3:88664d94b7fffff',
        nowUtc: nowUtc,
      );
      expect(expiredMatch, isNull);
    });

    test('shouldReleaseCooldownOnDrop solo libera pending sin otro pendiente igual', () {
      final serverEntry = CooldownEntry(
        key: 'parroquia:7',
        kind: ReportKind.caida,
        cooldownUntil: nowUtc.add(const Duration(minutes: 20)),
        source: CooldownSource.server,
      );
      final pendingEntry = CooldownEntry(
        key: 'parroquia:7',
        kind: ReportKind.caida,
        cooldownUntil: nowUtc.add(const Duration(minutes: 20)),
        source: CooldownSource.pending,
      );

      final sameRemaining = [
        _makeOutage(
          id: 'other',
          horaDeclaradaIso: nowUtc.toIso8601String(),
          savedAt: nowUtc,
          parroquiaId: 7,
        ),
      ];
      final differentKindRemaining = [
        _makeRestoration(
          id: 'rest',
          savedAt: nowUtc,
          parroquiaId: 7,
        ),
      ];

      // Nunca libera source == server, incluso con lista vacía.
      expect(shouldReleaseCooldownOnDrop(serverEntry, const []), isFalse);
      expect(
        shouldReleaseCooldownOnDrop(serverEntry, differentKindRemaining),
        isFalse,
      );

      // No libera pending si queda otro pendiente con misma (key, kind).
      expect(shouldReleaseCooldownOnDrop(pendingEntry, sameRemaining), isFalse);

      // Sí libera pending cuando solo quedan otros tipos o la lista está vacía.
      expect(
        shouldReleaseCooldownOnDrop(pendingEntry, differentKindRemaining),
        isTrue,
      );
      expect(shouldReleaseCooldownOnDrop(pendingEntry, const []), isTrue);
    });
  });
}
