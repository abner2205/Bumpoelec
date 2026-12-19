import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/reports/data/offline_report_queue_store.dart';
import 'package:bumpoelec_mobile/features/reports/domain/queue_policies.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// Fake de [KeyValueFileStore] configurable para simular fallos de lectura,
/// escritura o borrado.
class _FaultyFileStore implements KeyValueFileStore {
  _FaultyFileStore({
    this.failRead = false,
    this.failWrite = false,
    this.failClear = false,
  });

  String? content;
  bool failRead;
  bool failWrite;
  bool failClear;
  int clearCalls = 0;
  int writeCalls = 0;

  @override
  Future<String?> read() async {
    if (failRead) {
      throw const FileSystemException('Error simulado de lectura');
    }
    return content;
  }

  @override
  Future<void> write(String value) async {
    writeCalls++;
    if (failWrite) {
      throw const FileSystemException('Almacenamiento lleno');
    }
    content = value;
  }

  @override
  Future<void> clear() async {
    clearCalls++;
    if (failClear) {
      throw const FileSystemException('Error simulado de borrado');
    }
    content = null;
  }
}

QueuedReportItem _buildOutageItem({
  required String id,
  required DateTime nowUtc,
  String h3Index = '88664d94b7fffff',
  int? parroquiaId,
  String? parroquiaNombre,
  Duration declaredAge = const Duration(minutes: 15),
  Duration savedAge = const Duration(minutes: 10),
  FranjaHabitual? franjaHabitual = FranjaHabitual.noche,
  double? tiempoEstimadoHoras = 2.5,
  int retryCount = 1,
  DateTime? nextAttemptAt,
  QueuedReportStatus status = QueuedReportStatus.waitingRetry,
}) {
  return QueuedReportItem(
    id: id,
    kind: ReportKind.caida,
    h3Index: parroquiaId == null ? h3Index : null,
    parroquiaId: parroquiaId,
    parroquiaNombre: parroquiaNombre,
    horaDeclaradaIso: nowUtc.subtract(declaredAge).toIso8601String(),
    franjaHabitual: franjaHabitual,
    tiempoEstimadoHoras: tiempoEstimadoHoras,
    savedAt: nowUtc.subtract(savedAge),
    retryCount: retryCount,
    nextAttemptAt: nextAttemptAt,
    status: status,
    cooldownKey:
        parroquiaId != null
            ? cooldownKeyForParroquia(parroquiaId)
            : cooldownKeyForH3(h3Index),
  );
}

QueuedReportItem _buildRestorationItem({
  required String id,
  required DateTime nowUtc,
  String h3Index = '88664d94b7fffff',
  int? parroquiaId,
  String? parroquiaNombre,
  Duration savedAge = const Duration(minutes: 5),
  int retryCount = 0,
  DateTime? nextAttemptAt,
  QueuedReportStatus status = QueuedReportStatus.waiting,
}) {
  return QueuedReportItem(
    id: id,
    kind: ReportKind.restablecimiento,
    h3Index: parroquiaId == null ? h3Index : null,
    parroquiaId: parroquiaId,
    parroquiaNombre: parroquiaNombre,
    savedAt: nowUtc.subtract(savedAge),
    retryCount: retryCount,
    nextAttemptAt: nextAttemptAt,
    status: status,
    cooldownKey:
        parroquiaId != null
            ? cooldownKeyForParroquia(parroquiaId)
            : cooldownKeyForH3(h3Index),
  );
}

void main() {
  final nowUtc = DateTime.utc(2026, 12, 19, 18, 0, 0);

  group('OfflineQueueState', () {
    test('expone colecciones inmutables y soporta copyWith / igualdad', () {
      final state = OfflineQueueState(
        items: [
          _buildRestorationItem(id: 'r1', nowUtc: nowUtc),
        ],
        retryUntil: nowUtc.add(const Duration(minutes: 5)),
        cooldowns: [
          CooldownEntry(
            key: cooldownKeyForH3('88664d94b7fffff'),
            kind: ReportKind.restablecimiento,
            cooldownUntil: nowUtc.add(const Duration(minutes: 25)),
            source: CooldownSource.pending,
          ),
        ],
      );

      expect(
        () => state.items.add(_buildRestorationItem(id: 'r2', nowUtc: nowUtc)),
        throwsUnsupportedError,
      );
      expect(
        () => state.cooldowns.clear(),
        throwsUnsupportedError,
      );

      final cleared = state.copyWith(clearRetryUntil: true);
      expect(cleared.retryUntil, isNull);
      expect(cleared.items, state.items);
      expect(cleared.cooldowns, state.cooldowns);
      expect(state == state.copyWith(), isTrue);
    });
  });

  group('Round-trip y esquema versionado (RF-07.1, RF-07.4, RF-07.5)', () {
    test('persiste y recarga items (H3 y parroquia), retryUntil y cooldowns', () async {
      final fileStore = InMemoryFileStore();
      final store = OfflineReportQueueStore(store: fileStore);

      final outageH3 = _buildOutageItem(
        id: 'item-1',
        nowUtc: nowUtc,
        franjaHabitual: FranjaHabitual.noche,
        tiempoEstimadoHoras: 2.5,
        retryCount: 2,
        nextAttemptAt: nowUtc.add(const Duration(seconds: 60)),
        status: QueuedReportStatus.waitingRetry,
      );
      final restorationParroquia = _buildRestorationItem(
        id: 'item-2',
        nowUtc: nowUtc,
        parroquiaId: 105,
        parroquiaNombre: 'El Recreo',
        status: QueuedReportStatus.pausedByRateLimit,
      );
      final retryUntil = nowUtc.add(const Duration(seconds: 120));
      final cooldowns = [
        CooldownEntry(
          key: cooldownKeyForH3('88664d94b7fffff'),
          kind: ReportKind.caida,
          cooldownUntil: nowUtc.add(const Duration(minutes: 20)),
          source: CooldownSource.pending,
        ),
        CooldownEntry(
          key: cooldownKeyForParroquia(105),
          kind: ReportKind.restablecimiento,
          cooldownUntil: nowUtc.add(const Duration(minutes: 28)),
          source: CooldownSource.server,
        ),
      ];

      final saved = await store.save(
        OfflineQueueState(
          items: [outageH3, restorationParroquia],
          retryUntil: retryUntil,
          cooldowns: cooldowns,
        ),
      );

      expect(saved, isTrue);
      expect(store.persistenceDegraded, isFalse);

      // Verificación de esquema textual y ausencia total de claves sensibles.
      final rawJson = await fileStore.read();
      expect(rawJson, isNotNull);
      expect(rawJson!.contains('"lat"'), isFalse);
      expect(rawJson.contains('"lng"'), isFalse);
      expect(rawJson.contains('"device_id"'), isFalse);

      final decoded = jsonDecode(rawJson) as Map<String, Object?>;
      expect(decoded['schema_version'], OfflineReportQueueStore.schemaVersion);
      expect(decoded['retry_until'], isA<String>());

      final reloadedStore = OfflineReportQueueStore(store: fileStore);
      final loaded = await reloadedStore.load(nowUtc: nowUtc);

      expect(loaded.items, [outageH3, restorationParroquia]);
      expect(loaded.retryUntil, retryUntil);
      expect(loaded.cooldowns, cooldowns);
      expect(loaded.items[1].parroquiaNombre, 'El Recreo');
      expect(loaded.items[0].tiempoEstimadoHoras, 2.5);
      expect(loaded.items[0].franjaHabitual, FranjaHabitual.noche);
      expect(reloadedStore.lastLoadPurgedCorrupt, isFalse);
      expect(reloadedStore.lastLoadDiscarded, isEmpty);
    });

    test('almacén vacío retorna estado vacío sin errores ni purga', () async {
      final fileStore = InMemoryFileStore();
      final store = OfflineReportQueueStore(store: fileStore);

      final loaded = await store.load(nowUtc: nowUtc);

      expect(loaded.items, isEmpty);
      expect(loaded.retryUntil, isNull);
      expect(loaded.cooldowns, isEmpty);
      expect(store.persistenceDegraded, isFalse);
      expect(store.lastLoadPurgedCorrupt, isFalse);
    });

    test('serializa tiempo_estimado_horas con punto decimal invariante', () async {
      final fileStore = InMemoryFileStore();
      final store = OfflineReportQueueStore(store: fileStore);

      await store.save(
        OfflineQueueState(
          items: [
            _buildOutageItem(
              id: 'decimal-1',
              nowUtc: nowUtc,
              tiempoEstimadoHoras: 3.5,
            ),
          ],
        ),
      );

      final rawJson = await fileStore.read();
      expect(rawJson, isNotNull);
      expect(rawJson, contains('"tiempo_estimado_horas":3.5'));
      expect(rawJson, isNot(contains('"3,5"')));
    });

    test('persiste correctamente ítems en estado pausedByAttempts', () async {
      final fileStore = InMemoryFileStore();
      final store = OfflineReportQueueStore(store: fileStore);

      final paused = _buildOutageItem(
        id: 'paused-1',
        nowUtc: nowUtc,
        retryCount: 10,
        status: QueuedReportStatus.pausedByAttempts,
      );

      await store.save(OfflineQueueState(items: [paused]));
      final loaded = await store.load(nowUtc: nowUtc);

      expect(loaded.items.single.status, QueuedReportStatus.pausedByAttempts);
      expect(loaded.items.single.retryCount, 10);
      expect(loaded.items.single.nextAttemptAt, isNull);
    });
  });

  group('Defensa de privacidad estricta (RF-01.3, RF-07.3, RF-10.4)', () {
    test('purga silenciosamente si un ítem contiene lat', () async {
      final payload = jsonEncode({
        'schema_version': 1,
        'items': [
          {
            'id': 'bad-lat',
            'kind': 'caida',
            'h3_index': '88664d94b7fffff',
            'lat': 10.4806,
            'hora_declarada': nowUtc.toIso8601String(),
            'saved_at': nowUtc.toIso8601String(),
            'retry_count': 0,
            'status': 'waiting',
            'cooldown_key': 'h3:88664d94b7fffff',
          },
        ],
        'cooldowns': <Object>[],
      });
      final fileStore = InMemoryFileStore(initialContent: payload);
      final store = OfflineReportQueueStore(store: fileStore);

      final loaded = await store.load(nowUtc: nowUtc);

      expect(loaded, OfflineQueueState.empty);
      expect(await fileStore.read(), isNull);
      expect(store.lastLoadPurgedCorrupt, isTrue);
    });

    test('purga silenciosamente si un ítem contiene lng', () async {
      final payload = jsonEncode({
        'schema_version': 1,
        'items': [
          {
            'id': 'bad-lng',
            'kind': 'caida',
            'h3_index': '88664d94b7fffff',
            'lng': -66.9036,
            'hora_declarada': nowUtc.toIso8601String(),
            'saved_at': nowUtc.toIso8601String(),
            'retry_count': 0,
            'status': 'waiting',
            'cooldown_key': 'h3:88664d94b7fffff',
          },
        ],
        'cooldowns': <Object>[],
      });
      final fileStore = InMemoryFileStore(initialContent: payload);
      final store = OfflineReportQueueStore(store: fileStore);

      final loaded = await store.load(nowUtc: nowUtc);

      expect(loaded, OfflineQueueState.empty);
      expect(await fileStore.read(), isNull);
      expect(store.lastLoadPurgedCorrupt, isTrue);
    });

    test('purga silenciosamente si un ítem contiene device_id', () async {
      final payload = jsonEncode({
        'schema_version': 1,
        'items': [
          {
            'id': 'bad-dev',
            'kind': 'caida',
            'h3_index': '88664d94b7fffff',
            'device_id': 'secret-device-id-123456',
            'hora_declarada': nowUtc.toIso8601String(),
            'saved_at': nowUtc.toIso8601String(),
            'retry_count': 0,
            'status': 'waiting',
            'cooldown_key': 'h3:88664d94b7fffff',
          },
        ],
        'cooldowns': <Object>[],
      });
      final fileStore = InMemoryFileStore(initialContent: payload);
      final store = OfflineReportQueueStore(store: fileStore);

      final loaded = await store.load(nowUtc: nowUtc);

      expect(loaded, OfflineQueueState.empty);
      expect(await fileStore.read(), isNull);
      expect(store.lastLoadPurgedCorrupt, isTrue);
    });

    test('purga silenciosamente si la raíz o cooldown contiene claves prohibidas', () async {
      final rootBad = jsonEncode({
        'schema_version': 1,
        'device_id': 'abc1234567890123',
        'items': <Object>[],
        'cooldowns': <Object>[],
      });
      final rootStore = InMemoryFileStore(initialContent: rootBad);
      final qStore1 = OfflineReportQueueStore(store: rootStore);
      expect(await qStore1.load(nowUtc: nowUtc), OfflineQueueState.empty);
      expect(await rootStore.read(), isNull);

      final cooldownBad = jsonEncode({
        'schema_version': 1,
        'items': <Object>[],
        'cooldowns': [
          {
            'key': 'h3:88664d94b7fffff',
            'kind': 'caida',
            'cooldown_until': nowUtc.add(const Duration(minutes: 10)).toIso8601String(),
            'source': 'server',
            'lat': 10.5,
          },
        ],
      });
      final cdStore = InMemoryFileStore(initialContent: cooldownBad);
      final qStore2 = OfflineReportQueueStore(store: cdStore);
      expect(await qStore2.load(nowUtc: nowUtc), OfflineQueueState.empty);
      expect(await cdStore.read(), isNull);
    });
  });

  group('Purga silenciosa ante corrupción y errores de lectura (RF-07.2)', () {
    test('purga JSON truncado o no-JSON sin lanzar excepción', () async {
      final fileStore = InMemoryFileStore(initialContent: '{"schema_version":1,"items":[');
      final store = OfflineReportQueueStore(store: fileStore);

      final loaded = await store.load(nowUtc: nowUtc);

      expect(loaded, OfflineQueueState.empty);
      expect(await fileStore.read(), isNull);
      expect(store.lastLoadPurgedCorrupt, isTrue);
    });

    test('purga raíz no-objeto (lista JSON)', () async {
      final fileStore = InMemoryFileStore(initialContent: '[1, 2, 3]');
      final store = OfflineReportQueueStore(store: fileStore);

      final loaded = await store.load(nowUtc: nowUtc);

      expect(loaded, OfflineQueueState.empty);
      expect(await fileStore.read(), isNull);
      expect(store.lastLoadPurgedCorrupt, isTrue);
    });

    test('purga schema_version incompatible', () async {
      final payload = jsonEncode({
        'schema_version': 99,
        'items': <Object>[],
        'cooldowns': <Object>[],
      });
      final fileStore = InMemoryFileStore(initialContent: payload);
      final store = OfflineReportQueueStore(store: fileStore);

      final loaded = await store.load(nowUtc: nowUtc);

      expect(loaded, OfflineQueueState.empty);
      expect(await fileStore.read(), isNull);
      expect(store.lastLoadPurgedCorrupt, isTrue);
    });

    test('purga si existen IDs duplicados en items', () async {
      final itemJson = {
        'id': 'dup-1',
        'kind': 'restablecimiento',
        'h3_index': '88664d94b7fffff',
        'saved_at': nowUtc.toIso8601String(),
        'retry_count': 0,
        'status': 'waiting',
        'cooldown_key': 'h3:88664d94b7fffff',
      };
      final payload = jsonEncode({
        'schema_version': 1,
        'items': [itemJson, itemJson],
        'cooldowns': <Object>[],
      });
      final fileStore = InMemoryFileStore(initialContent: payload);
      final store = OfflineReportQueueStore(store: fileStore);

      final loaded = await store.load(nowUtc: nowUtc);

      expect(loaded, OfflineQueueState.empty);
      expect(await fileStore.read(), isNull);
      expect(store.lastLoadPurgedCorrupt, isTrue);
    });

    test('purga si un ítem tiene ambos h3_index y parroquia_id o ninguno', () async {
      final bothPayload = jsonEncode({
        'schema_version': 1,
        'items': [
          {
            'id': 'both-1',
            'kind': 'restablecimiento',
            'h3_index': '88664d94b7fffff',
            'parroquia_id': 12,
            'saved_at': nowUtc.toIso8601String(),
            'retry_count': 0,
            'status': 'waiting',
            'cooldown_key': 'parroquia:12',
          },
        ],
        'cooldowns': <Object>[],
      });
      final s1 = InMemoryFileStore(initialContent: bothPayload);
      final q1 = OfflineReportQueueStore(store: s1);
      expect(await q1.load(nowUtc: nowUtc), OfflineQueueState.empty);
      expect(await s1.read(), isNull);

      final neitherPayload = jsonEncode({
        'schema_version': 1,
        'items': [
          {
            'id': 'none-1',
            'kind': 'restablecimiento',
            'saved_at': nowUtc.toIso8601String(),
            'retry_count': 0,
            'status': 'waiting',
            'cooldown_key': 'h3:88664d94b7fffff',
          },
        ],
        'cooldowns': <Object>[],
      });
      final s2 = InMemoryFileStore(initialContent: neitherPayload);
      final q2 = OfflineReportQueueStore(store: s2);
      expect(await q2.load(nowUtc: nowUtc), OfflineQueueState.empty);
      expect(await s2.read(), isNull);
    });

    test('purga ante retry_until inválido o cooldown inválido', () async {
      final badRetry = jsonEncode({
        'schema_version': 1,
        'retry_until': '2026-12-19T18:10:00', // sin zona horaria
        'items': <Object>[],
        'cooldowns': <Object>[],
      });
      final s1 = InMemoryFileStore(initialContent: badRetry);
      expect(
        await OfflineReportQueueStore(store: s1).load(nowUtc: nowUtc),
        OfflineQueueState.empty,
      );
      expect(await s1.read(), isNull);

      final badCooldown = jsonEncode({
        'schema_version': 1,
        'items': <Object>[],
        'cooldowns': [
          {
            'key': 'h3:88664d94b7fffff',
            'kind': 'caida',
            'cooldown_until': nowUtc.add(const Duration(minutes: 10)).toIso8601String(),
            'source': 'desconocido',
          },
        ],
      });
      final s2 = InMemoryFileStore(initialContent: badCooldown);
      expect(
        await OfflineReportQueueStore(store: s2).load(nowUtc: nowUtc),
        OfflineQueueState.empty,
      );
      expect(await s2.read(), isNull);
    });

    test('purga silenciosamente ante error de lectura del almacén', () async {
      final faulty = _FaultyFileStore(failRead: true);
      final store = OfflineReportQueueStore(store: faulty);

      final loaded = await store.load(nowUtc: nowUtc);

      expect(loaded, OfflineQueueState.empty);
      expect(faulty.clearCalls, 1);
      expect(store.lastLoadPurgedCorrupt, isTrue);
    });

    test('clearAll no lanza excepción incluso si falla el borrado', () async {
      final faulty = _FaultyFileStore(failClear: true);
      final store = OfflineReportQueueStore(store: faulty);

      await expectLater(store.clearAll(), completes);
      expect(faulty.clearCalls, 1);
      expect(store.persistenceDegraded, isTrue);
    });
  });

  group('Recuperación, expiración y clamps al cargar (RF-08.1, RF-08.2)', () {
    test('reinicia ítem persistido en sending hacia waiting para evitar bloqueo', () async {
      final fileStore = InMemoryFileStore();
      final store = OfflineReportQueueStore(store: fileStore);

      final stuckSending = _buildOutageItem(
        id: 'stuck-1',
        nowUtc: nowUtc,
        status: QueuedReportStatus.sending,
        nextAttemptAt: nowUtc.add(const Duration(minutes: 2)),
      );

      await store.save(OfflineQueueState(items: [stuckSending]));

      final reloaded = await OfflineReportQueueStore(store: fileStore).load(
        nowUtc: nowUtc,
      );

      expect(reloaded.items.single.id, 'stuck-1');
      expect(reloaded.items.single.status, QueuedReportStatus.waiting);
      expect(reloaded.items.single.nextAttemptAt, isNull);
    });

    test('depura expirados/desfasados y aplica clamps a retryUntil, cooldowns y nextAttemptAt', () async {
      final fileStore = InMemoryFileStore();
      final store = OfflineReportQueueStore(store: fileStore);

      final expiredOutage = _buildOutageItem(
        id: 'exp-out',
        nowUtc: nowUtc,
        declaredAge: const Duration(hours: 12),
      );
      final skewedRestoration = _buildRestorationItem(
        id: 'skew-res',
        nowUtc: nowUtc,
        savedAge: const Duration(minutes: -10), // 10 min en el futuro
      );
      final validOutage = _buildOutageItem(
        id: 'valid-1',
        nowUtc: nowUtc,
        declaredAge: const Duration(hours: 2),
        nextAttemptAt: nowUtc.add(const Duration(minutes: 20)), // > 5 min
      );

      await store.save(
        OfflineQueueState(
          items: [expiredOutage, skewedRestoration, validOutage],
          retryUntil: nowUtc.add(const Duration(hours: 2)), // > 15 min
          cooldowns: [
            CooldownEntry(
              key: cooldownKeyForH3('88664d94b7fffff'),
              kind: ReportKind.caida,
              cooldownUntil: nowUtc.add(const Duration(hours: 3)), // > 30 min
              source: CooldownSource.server,
            ),
            CooldownEntry(
              key: cooldownKeyForParroquia(7),
              kind: ReportKind.restablecimiento,
              cooldownUntil: nowUtc.subtract(const Duration(seconds: 1)), // vencido
              source: CooldownSource.pending,
            ),
          ],
        ),
      );

      final reloadedStore = OfflineReportQueueStore(store: fileStore);
      final loaded = await reloadedStore.load(nowUtc: nowUtc);

      expect(loaded.items.map((e) => e.id).toList(), ['valid-1']);
      expect(
        loaded.items.single.nextAttemptAt,
        nowUtc.add(backoffMax), // 5 min clamp
      );
      expect(
        loaded.retryUntil,
        nowUtc.add(maxRetryAfter), // 15 min clamp
      );
      expect(loaded.cooldowns.length, 1);
      expect(
        loaded.cooldowns.single.cooldownUntil,
        nowUtc.add(cooldownDuration), // 30 min clamp
      );
      expect(reloadedStore.lastLoadDiscarded.length, 2);
      expect(
        reloadedStore.lastLoadDiscarded.map((e) => e.reason).toList(),
        [QueueDiscardReason.expiredOutage, QueueDiscardReason.clockSkew],
      );
    });

    test('aplica tope FIFO <= 20 si el JSON persistido contiene más de 20 ítems válidos', () async {
      final fileStore = InMemoryFileStore();
      final store = OfflineReportQueueStore(store: fileStore);

      final items = List<QueuedReportItem>.generate(
        22,
        (i) => _buildRestorationItem(
          id: 'r-$i',
          nowUtc: nowUtc,
          savedAge: Duration(minutes: 40 - i),
          h3Index: '88664d94b7fffff',
        ),
      );

      await store.save(OfflineQueueState(items: items));
      final reloaded = await OfflineReportQueueStore(store: fileStore).load(
        nowUtc: nowUtc,
      );

      expect(reloaded.items.length, maxQueueItems);
      expect(reloaded.items.first.id, 'r-2');
      expect(reloaded.items.last.id, 'r-21');
    });
  });

  group('Degradación en memoria ante fallo de escritura (RF-07.2)', () {
    test('no lanza excepción, marca persistenceDegraded y conserva estado en memoria', () async {
      final faulty = _FaultyFileStore(failWrite: true);
      final store = OfflineReportQueueStore(store: faulty);

      final item = _buildOutageItem(id: 'mem-1', nowUtc: nowUtc);
      final state = OfflineQueueState(
        items: [item],
        retryUntil: nowUtc.add(const Duration(minutes: 3)),
      );

      final persisted = await store.save(state);

      expect(persisted, isFalse);
      expect(store.persistenceDegraded, isTrue);
      expect(store.currentState, state);
      expect(faulty.content, isNull);

      // Si luego el almacenamiento se recupera, el siguiente guardado limpia la bandera.
      faulty.failWrite = false;
      final recovered = await store.save(state);
      expect(recovered, isTrue);
      expect(store.persistenceDegraded, isFalse);
      expect(faulty.content, isNotNull);
    });
  });
}
