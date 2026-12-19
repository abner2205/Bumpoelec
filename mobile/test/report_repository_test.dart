import 'dart:async';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/device/device_id_service.dart';
import 'package:bumpoelec_mobile/core/network/report_http_client.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/domain/venezuela_geo_validator.dart';
import 'package:bumpoelec_mobile/features/reports/data/offline_report_queue_store.dart';
import 'package:bumpoelec_mobile/features/reports/data/report_repository.dart';
import 'package:bumpoelec_mobile/features/reports/domain/h3_cell_indexer.dart';
import 'package:bumpoelec_mobile/features/reports/domain/queue_policies.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_validation.dart';
import 'package:flutter_test/flutter_test.dart';

class _MutableClock {
  _MutableClock(this.nowUtc);

  DateTime nowUtc;

  DateTime call() => nowUtc;

  void advance(Duration duration) {
    nowUtc = nowUtc.add(duration);
  }
}

class _FakeDeviceIdStore implements DeviceIdStore {
  _FakeDeviceIdStore({this.value, this.failWrite = false});

  String? value;
  bool failWrite;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String value) async {
    if (failWrite) {
      throw StateError('disk full');
    }
    this.value = value;
  }
}

class _FakeH3CellIndexer implements H3CellIndexer {
  _FakeH3CellIndexer({this.result = '88664d94b7fffff'});

  String? result;
  int calls = 0;

  @override
  Future<String?> latLngToRes8Index(GeoPoint point) async {
    calls++;
    return result;
  }
}

class _FakeReportHttpClient extends ReportHttpClient {
  _FakeReportHttpClient({
    required this.onOutage,
    required this.onRestoration,
  }) : super(baseUrl: 'https://api.bumpoelec.test');

  Future<ReportHttpResponse> Function(Map<String, Object?> payload) onOutage;
  Future<ReportHttpResponse> Function(Map<String, Object?> payload)
  onRestoration;

  final List<Map<String, Object?>> outagePayloads = [];
  final List<Map<String, Object?>> restorationPayloads = [];

  @override
  Future<ReportHttpResponse> postOutage(Map<String, Object?> payload) async {
    outagePayloads.add(Map<String, Object?>.from(payload));
    return onOutage(payload);
  }

  @override
  Future<ReportHttpResponse> postRestoration(
    Map<String, Object?> payload,
  ) async {
    restorationPayloads.add(Map<String, Object?>.from(payload));
    return onRestoration(payload);
  }
}

class _FaultyStore implements KeyValueFileStore {
  _FaultyStore({this.failWrite = false});

  String? content;
  bool failWrite;

  @override
  Future<String?> read() async => content;

  @override
  Future<void> write(String value) async {
    if (failWrite) {
      throw Exception('storage full');
    }
    content = value;
  }

  @override
  Future<void> clear() async {
    content = null;
  }
}

VenezuelaGeoValidator _buildVenezuelaValidator() {
  final boundary = AdminBoundaryFeature(
    pcode: 'VE01',
    nombre: 'Distrito Capital',
    bounds: const GeoBounds(
      minLng: -67.5,
      minLat: 10.0,
      maxLng: -66.0,
      maxLat: 11.0,
    ),
    polygons: const [
      [
        [
          GeoPoint(lat: 10.0, lng: -67.5),
          GeoPoint(lat: 10.0, lng: -66.0),
          GeoPoint(lat: 11.0, lng: -66.0),
          GeoPoint(lat: 11.0, lng: -67.5),
          GeoPoint(lat: 10.0, lng: -67.5),
        ],
      ],
    ],
  );
  return VenezuelaGeoValidator(stateBoundaries: [boundary]);
}

void main() {
  const validDeviceIdA = 'device_id_valid_0000000000000001';
  const validDeviceIdB = 'device_id_valid_0000000000000002';
  const h3A = '88664d94b7fffff';
  const h3B = '88664d94b3fffff';
  const h3Res7 = '87664d94bffffff';
  const caracasPoint = GeoPoint(lat: 10.4806, lng: -66.9036);

  ReportHttpSuccess okResponse({
    required ReportKind kind,
    String h3Index = h3A,
    CellStatus estado = CellStatus.sinLuzProbable,
    bool soloHistorico = false,
    required DateTime nowUtc,
  }) {
    return ReportHttpSuccess(
      kind: kind,
      h3Index: h3Index,
      h3Res7: h3Res7,
      estado: estado,
      soloHistorico: soloHistorico,
      ultimaActualizacion: nowUtc,
    );
  }

  ({
    ReportRepository repo,
    _MutableClock clock,
    _FakeDeviceIdStore deviceStore,
    _FakeH3CellIndexer h3Indexer,
    _FakeReportHttpClient httpClient,
    _FaultyStore rawStore,
    OfflineReportQueueStore queueStore,
    List<String> notices,
    List<int> refreshCalls,
  }) createHarness({
    DateTime? initialNow,
    String? initialDeviceId = validDeviceIdA,
    bool failDeviceWrite = false,
    bool failQueueWrite = false,
    String? h3Result = h3A,
    Future<ReportHttpResponse> Function(Map<String, Object?> payload)? onOutage,
    Future<ReportHttpResponse> Function(Map<String, Object?> payload)?
    onRestoration,
  }) {
    final clock = _MutableClock(initialNow ?? DateTime.utc(2026, 12, 19, 18, 0));
    final deviceStore = _FakeDeviceIdStore(
      value: initialDeviceId,
      failWrite: failDeviceWrite,
    );
    final deviceService = DeviceIdService(store: deviceStore);
    final h3Indexer = _FakeH3CellIndexer(result: h3Result);
    final httpClient = _FakeReportHttpClient(
      onOutage:
          onOutage ??
          (_) async => okResponse(kind: ReportKind.caida, nowUtc: clock.nowUtc),
      onRestoration:
          onRestoration ??
          (_) async => okResponse(
            kind: ReportKind.restablecimiento,
            estado: CellStatus.conLuz,
            nowUtc: clock.nowUtc,
          ),
    );
    final rawStore = _FaultyStore(failWrite: failQueueWrite);
    final queueStore = OfflineReportQueueStore(store: rawStore);
    final notices = <String>[];
    final refreshCalls = <int>[];
    var idCounter = 0;

    final repo = ReportRepository(
      deviceIdService: deviceService,
      httpClient: httpClient,
      queueStore: queueStore,
      h3CellIndexer: h3Indexer,
      clock: clock.call,
      idGenerator: () => 'item_${++idCounter}',
      defaultGeoValidator: _buildVenezuelaValidator(),
      onMapRefreshNeeded: () async {
        refreshCalls.add(1);
      },
      onNotice: notices.add,
    );

    return (
      repo: repo,
      clock: clock,
      deviceStore: deviceStore,
      h3Indexer: h3Indexer,
      httpClient: httpClient,
      rawStore: rawStore,
      queueStore: queueStore,
      notices: notices,
      refreshCalls: refreshCalls,
    );
  }

  group('ReportRepository — envíos directos', () {
    test('200 OK normal registra cooldown server y refresca el mapa', () async {
      final h = createHarness();

      final result = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(h3A),
        ),
      );

      expect(result, isA<ReportSubmissionSuccess>());
      expect(h.refreshCalls.length, 1);
      expect(h.httpClient.outagePayloads.length, 1);
      expect(h.httpClient.outagePayloads.single['device_id'], validDeviceIdA);
      expect(h.httpClient.outagePayloads.single['h3_index'], h3A);

      final cooldowns = h.repo.getState().cooldowns;
      expect(cooldowns.length, 1);
      expect(cooldowns.single.key, cooldownKeyForH3(h3A));
      expect(cooldowns.single.source, CooldownSource.server);
    });

    test('200 OK con solo_historico devuelve mensaje exacto de RF-06.3', () async {
      final h = createHarness(
        onOutage:
            (_) async => okResponse(
              kind: ReportKind.caida,
              estado: CellStatus.conLuz,
              soloHistorico: true,
              nowUtc: DateTime.utc(2026, 12, 19, 18, 0),
            ),
      );

      final result = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(h3A),
        ),
      );

      expect(result, isA<ReportSubmissionHistoricOutage>());
      expect(
        result.message,
        'Registrado como antecedente histórico; la zona continúa con luz.',
      );
      expect(h.refreshCalls.length, 1);
      expect(h.repo.getState().cooldowns.single.source, CooldownSource.server);
    });

    test('200 OK malformado retorna estado incierto sin re-encolar y refresca mapa', () async {
      final h = createHarness(
        onOutage:
            (_) async => const ReportHttpMalformedSuccess(
              kind: ReportKind.caida,
            ),
      );

      final result = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(h3A),
        ),
      );

      expect(result, isA<ReportSubmissionUncertainSuccess>());
      expect(h.repo.getItemsSnapshot(), isEmpty);
      expect(h.refreshCalls.length, 1);
    });

    test('reconcilia cooldown parroquia_id + h3_index tras 200 OK', () async {
      final h = createHarness(
        onOutage:
            (_) async => okResponse(
              kind: ReportKind.caida,
              h3Index: h3A,
              nowUtc: DateTime.utc(2026, 12, 19, 18, 0),
            ),
      );

      final first = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.parroquia(
            parroquiaId: 42,
            parroquiaNombre: 'El Recreo',
          ),
        ),
      );
      expect(first, isA<ReportSubmissionSuccess>());
      expect(h.repo.getState().cooldowns.length, 2);

      // Bloqueado por la misma parroquia.
      final second = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.parroquia(parroquiaId: 42),
        ),
      );
      expect(second, isA<ReportSubmissionCooldownBlocked>());

      // Bloqueado también por GPS en la misma celda H3 devuelta por el servidor.
      final third = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.gps(caracasPoint),
        ),
      );
      expect(third, isA<ReportSubmissionCooldownBlocked>());
      expect(h.httpClient.outagePayloads.length, 1);

      // Permitido restablecimiento (tipo distinto) en la misma zona.
      final restoration = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.restablecimiento,
          location: ReportLocationSpec.h3Res8(h3A),
        ),
      );
      expect(restoration, isA<ReportSubmissionSuccess>());
      expect(h.httpClient.restorationPayloads.length, 1);
    });

    test('409 directo registra cooldown server sin encolar ni reintentar', () async {
      final h = createHarness(
        onOutage:
            (_) async => ReportHttpCooldown(
              remainingSeconds: 600,
              message: ReportErrorMessages.formatCooldownActive(600),
            ),
      );

      final result = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(h3A),
        ),
      );

      expect(result, isA<ReportSubmissionCooldownBlocked>());
      final blocked = result as ReportSubmissionCooldownBlocked;
      expect(blocked.fromServer, isTrue);
      expect(blocked.remainingSeconds, 600);
      expect(h.repo.getItemsSnapshot(), isEmpty);
      expect(h.repo.getState().cooldowns.single.source, CooldownSource.server);
    });

    test('400/404/4xx no encolan y devuelven ReportSubmissionRejected', () async {
      for (final status in [400, 403, 404, 413, 415, 422]) {
        final h = createHarness(
          onOutage:
              (_) async => ReportHttpClientError(
                statusCode: status,
                errorCode: status == 404 ? 'NOT_FOUND' : 'VALIDATION_ERROR',
                userMessage: ReportErrorMessages.forHttpStatus(status),
              ),
        );

        final result = await h.repo.submitReport(
          const OutageFormDraft(
            kind: ReportKind.caida,
            location: ReportLocationSpec.h3Res8(h3A),
          ),
        );

        expect(result, isA<ReportSubmissionRejected>());
        expect(h.repo.getItemsSnapshot(), isEmpty);
      }
    });

    test('validación local inválida no llama HTTP ni encola', () async {
      final h = createHarness();

      final result = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.gps(GeoPoint(lat: 4.0, lng: -74.0)),
        ),
      );

      expect(result, isA<ReportSubmissionRejected>());
      expect(
        (result as ReportSubmissionRejected).hasFieldError(ReportField.location),
        isTrue,
      );
      expect(h.httpClient.outagePayloads, isEmpty);
      expect(h.repo.getItemsSnapshot(), isEmpty);
    });
  });

  group('ReportRepository — encolado offline, H3 y privacidad', () {
    test('error temporal convierte GPS a H3 en memoria, cero coords en disco y fija hora_declarada', () async {
      final h = createHarness(
        onOutage:
            (_) async => const ReportHttpRetryableFailure(
              kind: ReportRetryableErrorKind.network,
              userMessage: ReportErrorMessages.genericRetryableErrorMessage,
            ),
      );

      final result = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.gps(caracasPoint),
          useCurrentTime: true,
        ),
      );

      expect(result, isA<ReportSubmissionQueued>());
      final queued = h.repo.getItemsSnapshot().single;
      expect(queued.h3Index, h3A);
      expect(queued.status, QueuedReportStatus.waiting);
      expect(queued.horaDeclaradaIso, '2026-12-19T14:00:00-04:00');
      expect(h.rawStore.content, isNotNull);
      expect(h.rawStore.content!, isNot(contains('lat')));
      expect(h.rawStore.content!, isNot(contains('lng')));
      expect(h.rawStore.content!, isNot(contains('10.4806')));
      expect(h.rawStore.content!, isNot(contains('-66.9036')));
      expect(h.rawStore.content!, isNot(contains(validDeviceIdA)));
      expect(h.repo.getState().cooldowns.single.source, CooldownSource.pending);
    });

    test('fallo de conversión H3 al encolar devuelve ReportSubmissionH3ConversionFailed sin persistir', () async {
      final h = createHarness(
        h3Result: null,
        onOutage:
            (_) async => const ReportHttpRetryableFailure(
              kind: ReportRetryableErrorKind.timeout,
              userMessage: ReportErrorMessages.requestTimeoutMessage,
            ),
      );

      final result = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.manualPin(caracasPoint),
        ),
      );

      expect(result, isA<ReportSubmissionH3ConversionFailed>());
      expect(h.repo.getItemsSnapshot(), isEmpty);
      expect(h.repo.getState().cooldowns, isEmpty);
    });

    test('429 directo persiste retryUntil y encola pausado; siguiente envío con retryUntil activo encola sin tocar red', () async {
      final h = createHarness(
        onOutage:
            (_) async => ReportHttpRateLimited(
              retryAfterSeconds: 120,
              message: ReportErrorMessages.formatRateLimited(120),
            ),
      );

      final first = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(h3A),
        ),
      );

      expect(first, isA<ReportSubmissionQueued>());
      expect((first as ReportSubmissionQueued).isRateLimited, isTrue);
      expect(first.retryAfterSeconds, 120);
      expect(h.repo.retryUntil, h.clock.nowUtc.add(const Duration(seconds: 120)));
      expect(
        h.repo.getItemsSnapshot().single.status,
        QueuedReportStatus.pausedByRateLimit,
      );
      expect(h.httpClient.outagePayloads.length, 1);

      // Segundo reporte en otra celda mientras retryUntil sigue activo:
      // se encola directamente sin emitir petición HTTP.
      final second = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(h3B),
        ),
      );

      expect(second, isA<ReportSubmissionQueued>());
      expect((second as ReportSubmissionQueued).isRateLimited, isTrue);
      expect(h.httpClient.outagePayloads.length, 1);
      expect(h.repo.getItemsSnapshot().length, 2);
    });

    test('encolado de parroquia persiste parroquia_nombre y bloquea duplicado offline', () async {
      final h = createHarness(
        onOutage:
            (_) async => const ReportHttpRetryableFailure(
              kind: ReportRetryableErrorKind.serverError,
              statusCode: 503,
              userMessage: ReportErrorMessages.genericRetryableErrorMessage,
            ),
      );

      final first = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.parroquia(
            parroquiaId: 77,
            parroquiaNombre: 'Chacao',
          ),
        ),
      );
      expect(first, isA<ReportSubmissionQueued>());
      expect(h.repo.getItemsSnapshot().single.parroquiaNombre, 'Chacao');

      final duplicate = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.parroquia(parroquiaId: 77),
        ),
      );
      expect(duplicate, isA<ReportSubmissionCooldownBlocked>());
      expect(h.httpClient.outagePayloads.length, 1);
    });

    test('fallo de escritura en disco degrada en memoria sin crash', () async {
      final h = createHarness(
        failQueueWrite: true,
        onOutage:
            (_) async => const ReportHttpRetryableFailure(
              kind: ReportRetryableErrorKind.network,
              userMessage: ReportErrorMessages.genericRetryableErrorMessage,
            ),
      );

      final result = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(h3A),
        ),
      );

      expect(result, isA<ReportSubmissionQueued>());
      expect(result.persistenceWarning, isTrue);
      expect(h.repo.persistenceDegraded, isTrue);
      expect(h.repo.getItemsSnapshot().length, 1);
      expect(h.notices, contains(ReportErrorMessages.persistenceFallbackMessage));
    });
  });

  group('ReportRepository — vaciado secuencial y gestión individual', () {
    test('drena 3 ítems seguidos leyendo device_id vigente y dispara EXACTAMENTE 1 refresco de mapa', () async {
      final h = createHarness();
      final items = [
        QueuedReportItem(
          id: 'q1',
          kind: ReportKind.caida,
          h3Index: h3A,
          horaDeclaradaIso: formatIso8601Vet(
            h.clock.nowUtc.subtract(const Duration(minutes: 10)),
          ),
          savedAt: h.clock.nowUtc.subtract(const Duration(minutes: 10)),
          status: QueuedReportStatus.waiting,
          cooldownKey: cooldownKeyForH3(h3A),
        ),
        QueuedReportItem(
          id: 'q2',
          kind: ReportKind.restablecimiento,
          h3Index: h3A,
          savedAt: h.clock.nowUtc.subtract(const Duration(minutes: 5)),
          status: QueuedReportStatus.waiting,
          cooldownKey: cooldownKeyForH3(h3A),
        ),
        QueuedReportItem(
          id: 'q3',
          kind: ReportKind.caida,
          parroquiaId: 10,
          parroquiaNombre: 'Petare',
          horaDeclaradaIso: formatIso8601Vet(
            h.clock.nowUtc.subtract(const Duration(minutes: 3)),
          ),
          savedAt: h.clock.nowUtc.subtract(const Duration(minutes: 3)),
          status: QueuedReportStatus.waiting,
          cooldownKey: cooldownKeyForParroquia(10),
        ),
      ];
      await h.queueStore.save(OfflineQueueState(items: items));

      // Simulamos regeneración de device_id antes de drenar.
      h.deviceStore.value = validDeviceIdB;
      final repoAfterRestart = ReportRepository(
        deviceIdService: DeviceIdService(store: h.deviceStore),
        httpClient: h.httpClient,
        queueStore: h.queueStore,
        h3CellIndexer: h.h3Indexer,
        clock: h.clock.call,
        onMapRefreshNeeded: () async {
          h.refreshCalls.add(1);
        },
        onNotice: h.notices.add,
      );

      await repoAfterRestart.drainQueue(isOnline: () => true);

      expect(repoAfterRestart.getItemsSnapshot(), isEmpty);
      expect(h.httpClient.outagePayloads.length, 2);
      expect(h.httpClient.restorationPayloads.length, 1);
      expect(h.httpClient.outagePayloads[0]['device_id'], validDeviceIdB);
      expect(h.httpClient.outagePayloads[1]['device_id'], validDeviceIdB);
      expect(h.httpClient.restorationPayloads[0]['device_id'], validDeviceIdB);
      expect(h.refreshCalls.length, 1);
    });

    test('respeta nextAttemptAt y retryUntil durante drainQueue', () async {
      final h = createHarness();
      final futureBackoff = h.clock.nowUtc.add(const Duration(seconds: 60));
      await h.queueStore.save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q_backoff',
              kind: ReportKind.caida,
              h3Index: h3A,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              retryCount: 2,
              nextAttemptAt: futureBackoff,
              status: QueuedReportStatus.waitingRetry,
              cooldownKey: cooldownKeyForH3(h3A),
            ),
          ],
        ),
      );

      await h.repo.drainQueue(isOnline: () => true);
      expect(h.httpClient.outagePayloads, isEmpty);

      h.clock.advance(const Duration(seconds: 61));
      await h.repo.drainQueue(isOnline: () => true);
      expect(h.httpClient.outagePayloads.length, 1);
    });

    test('429 desde cola fija retryUntil, pausa pendientes y detiene vaciado inmediatamente', () async {
      final h = createHarness(
        onOutage:
            (_) async => ReportHttpRateLimited(
              retryAfterSeconds: 180,
              message: ReportErrorMessages.formatRateLimited(180),
            ),
      );
      await h.queueStore.save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q1',
              kind: ReportKind.caida,
              h3Index: h3A,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              status: QueuedReportStatus.waiting,
              cooldownKey: cooldownKeyForH3(h3A),
            ),
            QueuedReportItem(
              id: 'q2',
              kind: ReportKind.caida,
              h3Index: h3B,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              status: QueuedReportStatus.waiting,
              cooldownKey: cooldownKeyForH3(h3B),
            ),
          ],
        ),
      );

      await h.repo.drainQueue(isOnline: () => true);

      expect(h.httpClient.outagePayloads.length, 1);
      expect(h.repo.retryUntil, h.clock.nowUtc.add(const Duration(seconds: 180)));
      expect(
        h.repo.getItemsSnapshot().every(
          (i) => i.status == QueuedReportStatus.pausedByRateLimit,
        ),
        isTrue,
      );

      // Al vencer retryUntil, los ítems vuelven a ser elegibles.
      h.httpClient.onOutage =
          (_) async => okResponse(kind: ReportKind.caida, nowUtc: h.clock.nowUtc);
      h.clock.advance(const Duration(seconds: 181));
      await h.repo.drainQueue(isOnline: () => true);
      expect(h.repo.getItemsSnapshot(), isEmpty);
      expect(h.httpClient.outagePayloads.length, 3);
    });

    test('409 desde cola descarta ítem y registra cooldown server; 400 descarta y libera solo cooldown pending', () async {
      final h = createHarness();
      final keyA = cooldownKeyForH3(h3A);
      final keyB = cooldownKeyForH3(h3B);
      await h.queueStore.save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q_409',
              kind: ReportKind.caida,
              h3Index: h3A,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              status: QueuedReportStatus.waiting,
              cooldownKey: keyA,
            ),
            QueuedReportItem(
              id: 'q_400',
              kind: ReportKind.caida,
              h3Index: h3B,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              status: QueuedReportStatus.waiting,
              cooldownKey: keyB,
            ),
          ],
          cooldowns: [
            CooldownEntry(
              key: keyA,
              kind: ReportKind.caida,
              cooldownUntil: h.clock.nowUtc.add(const Duration(minutes: 25)),
              source: CooldownSource.pending,
            ),
            CooldownEntry(
              key: keyB,
              kind: ReportKind.caida,
              cooldownUntil: h.clock.nowUtc.add(const Duration(minutes: 25)),
              source: CooldownSource.pending,
            ),
          ],
        ),
      );

      h.httpClient.onOutage = (payload) async {
        if (payload['h3_index'] == h3A) {
          return ReportHttpCooldown(
            remainingSeconds: 900,
            message: ReportErrorMessages.formatCooldownActive(900),
          );
        }
        return const ReportHttpClientError(
          statusCode: 400,
          errorCode: 'VALIDATION_ERROR',
          userMessage: ReportErrorMessages.genericClientErrorMessage,
        );
      };

      await h.repo.drainQueue(isOnline: () => true);

      expect(h.repo.getItemsSnapshot(), isEmpty);
      final remainingCooldowns = h.repo.getState().cooldowns;
      expect(remainingCooldowns.length, 1);
      expect(remainingCooldowns.single.key, keyA);
      expect(remainingCooldowns.single.source, CooldownSource.server);
    });

    test('cancelItem nunca libera cooldown con source server y solo libera pending', () async {
      final h = createHarness();
      final keyA = cooldownKeyForH3(h3A);
      final keyB = cooldownKeyForH3(h3B);
      await h.queueStore.save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q_server',
              kind: ReportKind.caida,
              h3Index: h3A,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              status: QueuedReportStatus.waiting,
              cooldownKey: keyA,
            ),
            QueuedReportItem(
              id: 'q_pending',
              kind: ReportKind.caida,
              h3Index: h3B,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              status: QueuedReportStatus.waiting,
              cooldownKey: keyB,
            ),
          ],
          cooldowns: [
            CooldownEntry(
              key: keyA,
              kind: ReportKind.caida,
              cooldownUntil: h.clock.nowUtc.add(const Duration(minutes: 20)),
              source: CooldownSource.server,
            ),
            CooldownEntry(
              key: keyB,
              kind: ReportKind.caida,
              cooldownUntil: h.clock.nowUtc.add(const Duration(minutes: 20)),
              source: CooldownSource.pending,
            ),
          ],
        ),
      );

      expect(await h.repo.cancelItem('q_server'), isTrue);
      expect(await h.repo.cancelItem('q_pending'), isTrue);

      final cooldowns = h.repo.getState().cooldowns;
      expect(cooldowns.length, 1);
      expect(cooldowns.single.key, keyA);
      expect(cooldowns.single.source, CooldownSource.server);
    });

    test('reintento manual sobre pausedByAttempts lo mantiene en pausedByAttempts si vuelve a fallar (obs. QA #5)', () async {
      final h = createHarness(
        onOutage:
            (_) async => const ReportHttpRetryableFailure(
              kind: ReportRetryableErrorKind.serverError,
              statusCode: 503,
              userMessage: ReportErrorMessages.genericRetryableErrorMessage,
            ),
      );
      await h.queueStore.save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q_paused',
              kind: ReportKind.caida,
              h3Index: h3A,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              retryCount: 10,
              status: QueuedReportStatus.pausedByAttempts,
              cooldownKey: cooldownKeyForH3(h3A),
            ),
          ],
        ),
      );

      final result = await h.repo.retryItem('q_paused');
      expect(result, isA<ReportSubmissionQueued>());

      final item = h.repo.getItemsSnapshot().single;
      expect(item.status, QueuedReportStatus.pausedByAttempts);
      expect(item.retryCount, 11);
      expect(item.nextAttemptAt, isNull);
    });

    test('retryItem respeta retryUntil global de 429 y no emite petición', () async {
      final h = createHarness();
      await h.queueStore.save(
        OfflineQueueState(
          retryUntil: h.clock.nowUtc.add(const Duration(seconds: 90)),
          items: [
            QueuedReportItem(
              id: 'q_rate',
              kind: ReportKind.caida,
              h3Index: h3A,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              status: QueuedReportStatus.pausedByRateLimit,
              cooldownKey: cooldownKeyForH3(h3A),
            ),
          ],
        ),
      );

      final result = await h.repo.retryItem('q_rate');
      expect(result, isA<ReportSubmissionQueued>());
      expect((result as ReportSubmissionQueued).isRateLimited, isTrue);
      expect(h.httpClient.outagePayloads, isEmpty);
    });

    test('cancelItem mientras está en sending descarta respuesta y no re-encola', () async {
      final started = Completer<void>();
      final finishHttp = Completer<ReportHttpResponse>();
      final h = createHarness(
        onOutage: (_) {
          started.complete();
          return finishHttp.future;
        },
      );
      await h.queueStore.save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q_inflight',
              kind: ReportKind.caida,
              h3Index: h3A,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              status: QueuedReportStatus.waiting,
              cooldownKey: cooldownKeyForH3(h3A),
            ),
          ],
          cooldowns: [
            CooldownEntry(
              key: cooldownKeyForH3(h3A),
              kind: ReportKind.caida,
              cooldownUntil: h.clock.nowUtc.add(const Duration(minutes: 20)),
              source: CooldownSource.pending,
            ),
          ],
        ),
      );

      final drainFuture = h.repo.drainQueue(isOnline: () => true);
      await started.future;

      expect(
        h.repo.getItemsSnapshot().single.status,
        QueuedReportStatus.sending,
      );
      expect(await h.repo.cancelItem('q_inflight'), isTrue);
      expect(h.repo.getItemsSnapshot(), isEmpty);

      finishHttp.complete(
        const ReportHttpRetryableFailure(
          kind: ReportRetryableErrorKind.network,
          userMessage: ReportErrorMessages.genericRetryableErrorMessage,
        ),
      );
      await drainFuture;

      expect(h.repo.getItemsSnapshot(), isEmpty);
      expect(h.repo.getState().cooldowns, isEmpty);
      expect(h.refreshCalls, isEmpty);
    });

    test('200 malformado desde cola remueve ítem sin re-encolar y dispara refresco de mapa', () async {
      final h = createHarness(
        onOutage:
            (_) async => const ReportHttpMalformedSuccess(
              kind: ReportKind.caida,
            ),
      );
      await h.queueStore.save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q_malformed',
              kind: ReportKind.caida,
              h3Index: h3A,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              status: QueuedReportStatus.waiting,
              cooldownKey: cooldownKeyForH3(h3A),
            ),
          ],
        ),
      );

      await h.repo.drainQueue(isOnline: () => true);

      expect(h.repo.getItemsSnapshot(), isEmpty);
      expect(h.refreshCalls.length, 1);
      expect(h.notices, contains(ReportErrorMessages.uncertainSuccessMessage));
    });

    test('purgeExpiredNow descarta expirados, libera cooldown pending y avisa discretamente', () async {
      final h = createHarness();
      await h.queueStore.save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q_fresh',
              kind: ReportKind.restablecimiento,
              h3Index: h3A,
              savedAt: h.clock.nowUtc,
              status: QueuedReportStatus.waiting,
              cooldownKey: cooldownKeyForH3(h3A),
            ),
          ],
          cooldowns: [
            CooldownEntry(
              key: cooldownKeyForH3(h3A),
              kind: ReportKind.restablecimiento,
              cooldownUntil: h.clock.nowUtc.add(const Duration(minutes: 30)),
              source: CooldownSource.pending,
            ),
          ],
        ),
      );

      await h.repo.ensureLoaded();
      expect(h.repo.getItemsSnapshot().length, 1);

      h.clock.advance(const Duration(minutes: 61));
      final discarded = await h.repo.purgeExpiredNow();

      expect(discarded.length, 1);
      expect(h.repo.getItemsSnapshot(), isEmpty);
      expect(h.repo.getState().cooldowns, isEmpty);
      expect(h.notices, isNotEmpty);
    });

    test('drainQueue omite ítems en pausedByAttempts y notifica solo_historico al enviar desde cola', () async {
      final h = createHarness(
        onOutage:
            (_) async => okResponse(
              kind: ReportKind.caida,
              estado: CellStatus.conLuz,
              soloHistorico: true,
              nowUtc: DateTime.utc(2026, 12, 19, 18, 0),
            ),
      );
      await h.queueStore.save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q_paused',
              kind: ReportKind.caida,
              h3Index: h3A,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              retryCount: 10,
              status: QueuedReportStatus.pausedByAttempts,
              cooldownKey: cooldownKeyForH3(h3A),
            ),
            QueuedReportItem(
              id: 'q_ready',
              kind: ReportKind.caida,
              h3Index: h3B,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              status: QueuedReportStatus.waiting,
              cooldownKey: cooldownKeyForH3(h3B),
            ),
          ],
        ),
      );

      await h.repo.drainQueue(isOnline: () => true);

      expect(h.httpClient.outagePayloads.length, 1);
      expect(h.httpClient.outagePayloads.single['h3_index'], h3B);
      expect(h.repo.getItemsSnapshot().single.id, 'q_paused');
      expect(h.refreshCalls.length, 1);
      expect(h.notices, contains(ReportErrorMessages.soloHistoricoMessage));
    });

    test('cancelItem en sending descarta también un 200 OK tardío sin mutar cooldown ni refrescar mapa', () async {
      final started = Completer<void>();
      final finishHttp = Completer<ReportHttpResponse>();
      final h = createHarness(
        onOutage: (_) {
          started.complete();
          return finishHttp.future;
        },
      );
      await h.queueStore.save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q_cancel_ok',
              kind: ReportKind.caida,
              h3Index: h3A,
              horaDeclaradaIso: formatIso8601Vet(h.clock.nowUtc),
              savedAt: h.clock.nowUtc,
              status: QueuedReportStatus.waiting,
              cooldownKey: cooldownKeyForH3(h3A),
            ),
          ],
          cooldowns: [
            CooldownEntry(
              key: cooldownKeyForH3(h3A),
              kind: ReportKind.caida,
              cooldownUntil: h.clock.nowUtc.add(const Duration(minutes: 20)),
              source: CooldownSource.pending,
            ),
          ],
        ),
      );

      final drainFuture = h.repo.drainQueue(isOnline: () => true);
      await started.future;
      expect(await h.repo.cancelItem('q_cancel_ok'), isTrue);

      finishHttp.complete(
        okResponse(kind: ReportKind.caida, nowUtc: h.clock.nowUtc),
      );
      await drainFuture;

      expect(h.repo.getItemsSnapshot(), isEmpty);
      expect(h.repo.getState().cooldowns, isEmpty);
      expect(h.refreshCalls, isEmpty);
    });

    test('expulsión FIFO al encolar el ítem 21 libera solo cooldown pending y avisa discretamente', () async {
      final h = createHarness(
        onOutage:
            (_) async => const ReportHttpRetryableFailure(
              kind: ReportRetryableErrorKind.network,
              userMessage: ReportErrorMessages.genericRetryableErrorMessage,
            ),
      );

      final initialItems = List<QueuedReportItem>.generate(
        maxQueueItems,
        (i) => QueuedReportItem(
          id: 'old_$i',
          kind: ReportKind.caida,
          parroquiaId: i + 1,
          horaDeclaradaIso: formatIso8601Vet(
            h.clock.nowUtc.subtract(Duration(minutes: maxQueueItems - i + 1)),
          ),
          savedAt: h.clock.nowUtc.subtract(
            Duration(minutes: maxQueueItems - i + 1),
          ),
          status: QueuedReportStatus.waiting,
          cooldownKey: cooldownKeyForParroquia(i + 1),
        ),
      );
      final initialCooldowns = [
        CooldownEntry(
          key: cooldownKeyForParroquia(1),
          kind: ReportKind.caida,
          cooldownUntil: h.clock.nowUtc.add(const Duration(minutes: 10)),
          source: CooldownSource.pending,
        ),
      ];
      await h.queueStore.save(
        OfflineQueueState(items: initialItems, cooldowns: initialCooldowns),
      );

      final result = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(h3A),
        ),
      );

      expect(result, isA<ReportSubmissionQueued>());
      expect(h.repo.getItemsSnapshot().length, maxQueueItems);
      expect(h.repo.getItemsSnapshot().any((e) => e.id == 'old_0'), isFalse);
      // Cooldown pending del expulsado (parroquia:1) se liberó; quedó solo el nuevo h3A.
      expect(
        h.repo.getState().cooldowns.any(
          (c) => c.key == cooldownKeyForParroquia(1),
        ),
        isFalse,
      );
      expect(
        h.repo.getState().cooldowns.any((c) => c.key == cooldownKeyForH3(h3A)),
        isTrue,
      );
      expect(
        h.notices.any((n) => n.contains('Cola llena')),
        isTrue,
      );
    });
  });
}
