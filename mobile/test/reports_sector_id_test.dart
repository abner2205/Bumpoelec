import 'dart:convert';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/device/device_id_service.dart';
import 'package:bumpoelec_mobile/core/location/location_service.dart';
import 'package:bumpoelec_mobile/core/network/connectivity_monitor.dart';
import 'package:bumpoelec_mobile/core/network/report_http_client.dart';
import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/domain/venezuela_geo_validator.dart';
import 'package:bumpoelec_mobile/features/reports/data/offline_report_queue_store.dart';
import 'package:bumpoelec_mobile/features/reports/data/report_repository.dart';
import 'package:bumpoelec_mobile/features/reports/domain/h3_cell_indexer.dart';
import 'package:bumpoelec_mobile/features/reports/domain/queue_policies.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_validation.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/offline_queue_view_model.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/report_form_view_model.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/widgets/pending_reports_sheet.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/widgets/report_modal_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const String _validDeviceId = 'dev_id_1234567890abcdef1234567890';
const String _h3Res8 = '88664d94b7fffff';
const String _h3Res7 = '87664d94bffffff';
const GeoPoint _caracasPoint = GeoPoint(lat: 10.4806, lng: -66.9036);

class _MutableClock {
  _MutableClock(this.nowUtc);

  DateTime nowUtc;

  DateTime call() => nowUtc;

  void advance(Duration duration) {
    nowUtc = nowUtc.add(duration);
  }
}

class _FakeDeviceIdStore implements DeviceIdStore {
  String? value = _validDeviceId;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String value) async {
    this.value = value;
  }
}

class _FakeH3CellIndexer implements H3CellIndexer {
  int calls = 0;

  @override
  Future<String?> latLngToRes8Index(GeoPoint point) async {
    calls++;
    return _h3Res8;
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

class _FakeLocationService implements LocationService {
  _FakeLocationService(this.outcome);

  LocationOutcome outcome;

  @override
  Future<bool> hasDeclinedInitialPrompt() async => false;

  @override
  Future<LocationOutcome> requestInitialLocation() async => outcome;

  @override
  Future<LocationOutcome> requestCurrentLocation() async => outcome;

  @override
  Future<bool> openLocationSettings() async => true;

  @override
  Future<bool> openAppSettings() async => true;
}

class _FakeConnectivityMonitor implements ConnectivityMonitor {
  @override
  Future<bool> isOnline() async => false;

  @override
  Stream<bool> get onConnectivityChanged => const Stream<bool>.empty();

  @override
  void dispose() {}
}

AdminBoundaryFeature _caracasBoundary() {
  return AdminBoundaryFeature(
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
}

VenezuelaGeoValidator _buildValidator() {
  return VenezuelaGeoValidator(stateBoundaries: [_caracasBoundary()]);
}

ReportHttpSuccess _successResponse(
  DateTime nowUtc, {
  ReportKind kind = ReportKind.caida,
  String h3Index = _h3Res8,
  CellStatus estado = CellStatus.sinLuzProbable,
}) {
  return ReportHttpSuccess(
    kind: kind,
    h3Index: h3Index,
    h3Res7: _h3Res7,
    estado: estado,
    soloHistorico: false,
    ultimaActualizacion: nowUtc,
  );
}

class _RepoHarness {
  _RepoHarness({
    required this.clock,
    required this.store,
    required this.queueStore,
    required this.httpClient,
    required this.indexer,
    required this.repo,
    required this.notices,
    required this.mapRefreshCount,
  });

  final _MutableClock clock;
  final InMemoryFileStore store;
  final OfflineReportQueueStore queueStore;
  final _FakeReportHttpClient httpClient;
  final _FakeH3CellIndexer indexer;
  final ReportRepository repo;
  final List<String> notices;
  int Function() mapRefreshCount;
}

_RepoHarness _createHarness({
  DateTime? initialNowUtc,
  InMemoryFileStore? fileStore,
  Future<ReportHttpResponse> Function(Map<String, Object?> payload)? onOutage,
  Future<ReportHttpResponse> Function(Map<String, Object?> payload)?
  onRestoration,
}) {
  final clock = _MutableClock(
    initialNowUtc ?? DateTime.utc(2026, 12, 20, 15, 0, 0),
  );
  final store = fileStore ?? InMemoryFileStore();
  final queueStore = OfflineReportQueueStore(store: store);
  final indexer = _FakeH3CellIndexer();
  final notices = <String>[];
  var refreshCount = 0;
  var idCounter = 0;

  final httpClient = _FakeReportHttpClient(
    onOutage: onOutage ?? (_) async => _successResponse(clock.nowUtc),
    onRestoration:
        onRestoration ??
        (_) async => _successResponse(
          clock.nowUtc,
          kind: ReportKind.restablecimiento,
          estado: CellStatus.conLuz,
        ),
  );

  final repo = ReportRepository(
    deviceIdService: DeviceIdService(store: _FakeDeviceIdStore()),
    httpClient: httpClient,
    queueStore: queueStore,
    h3CellIndexer: indexer,
    clock: clock.call,
    idGenerator: () => 'rpt_${++idCounter}',
    defaultGeoValidator: _buildValidator(),
    onMapRefreshNeeded: () async {
      refreshCount++;
    },
    onNotice: notices.add,
  );

  return _RepoHarness(
    clock: clock,
    store: store,
    queueStore: queueStore,
    httpClient: httpClient,
    indexer: indexer,
    repo: repo,
    notices: notices,
    mapRefreshCount: () => refreshCount,
  );
}

void main() {
  final nowUtc = DateTime.utc(2026, 12, 20, 15, 0, 0);

  group('Modelos y políticas de sector_id (RF-07.2, RF-07.3, RF-07.4)', () {
    test('ReportLocationSpec.sector usa origen manual y sin GPS/H3/parroquia', () {
      const spec = ReportLocationSpec.sector(
        sectorId: 42,
        sectorNombre: '  Chacaíto  ',
      );
      const unnamed = ReportLocationSpec.sector(sectorId: 99);
      const emptyName = ReportLocationSpec.sector(
        sectorId: 7,
        sectorNombre: '   ',
      );

      expect(spec.mode, LocationSelectionMode.sector);
      expect(spec.origin, ReportOrigin.manual);
      expect(spec.sectorId, 42);
      expect(spec.sectorNombre, '  Chacaíto  ');
      expect(spec.point, isNull);
      expect(spec.h3Index, isNull);
      expect(spec.parroquiaId, isNull);
      expect(spec.readableLabel, 'Chacaíto');
      expect(unnamed.readableLabel, 'Sector #99');
      expect(emptyName.readableLabel, 'Sector #7');
      expect(spec.toString(), contains('[REDACTED]'));
      expect(spec.toString(), contains('sectorId: 42'));

      expect(
        spec,
        const ReportLocationSpec.sector(
          sectorId: 42,
          sectorNombre: '  Chacaíto  ',
        ),
      );
      expect(
        spec.hashCode,
        const ReportLocationSpec.sector(
          sectorId: 42,
          sectorNombre: '  Chacaíto  ',
        ).hashCode,
      );
      expect(spec, isNot(unnamed));
    });

    test('QueuedReportItem prioriza sectorNombre/Sector #id y soporta copyWith', () {
      final item = QueuedReportItem(
        id: 'q1',
        kind: ReportKind.caida,
        sectorId: 42,
        sectorNombre: 'El Rosal',
        horaDeclaradaIso: formatIso8601Vet(nowUtc),
        savedAt: nowUtc,
        cooldownKey: cooldownKeyForSector(42),
      );

      expect(cooldownKeyForSector(42), 'sector:42');
      expect(item.readableLocationLabel, 'El Rosal');
      expect(item.copyWith(clearSectorNombre: true).readableLocationLabel, 'Sector #42');
      expect(item.copyWith(sectorId: 15, clearSectorNombre: true).sectorId, 15);
      expect(item.copyWith(clearSectorId: true, clearSectorNombre: true).sectorId, isNull);
      expect(
        item,
        QueuedReportItem(
          id: 'q1',
          kind: ReportKind.caida,
          sectorId: 42,
          sectorNombre: 'El Rosal',
          horaDeclaradaIso: formatIso8601Vet(nowUtc),
          savedAt: nowUtc,
          cooldownKey: 'sector:42',
        ),
      );
      expect(
        item.hashCode,
        QueuedReportItem(
          id: 'q1',
          kind: ReportKind.caida,
          sectorId: 42,
          sectorNombre: 'El Rosal',
          horaDeclaradaIso: formatIso8601Vet(nowUtc),
          savedAt: nowUtc,
          cooldownKey: 'sector:42',
        ).hashCode,
      );
    });
  });

  group('Validación y exclusividad estricta 1-de-3 (RF-07.2, RF-07.3)', () {
    test('validateAndBuildReportPayload genera payload exclusivo sector_id > 0', () {
      final validator = _buildValidator();

      final outageResult = validateAndBuildReportPayload(
        draft: const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.sector(
            sectorId: 42,
            sectorNombre: 'Chacaíto',
          ),
          franjaHabitual: FranjaHabitual.noche,
          estimatedHoursText: '2,5',
        ),
        deviceId: _validDeviceId,
        nowUtc: nowUtc,
        geoValidator: validator,
      );

      expect(outageResult.isValid, isTrue);
      expect(outageResult.payload, <String, Object?>{
        'device_id': _validDeviceId,
        'origen': 'manual',
        'sector_id': 42,
        'franja_habitual': 'noche',
        'tiempo_estimado_horas': 2.5,
      });
      expect(outageResult.payload!.containsKey('h3_index'), isFalse);
      expect(outageResult.payload!.containsKey('parroquia_id'), isFalse);
      expect(outageResult.payload!.containsKey('lat'), isFalse);
      expect(outageResult.payload!.containsKey('lng'), isFalse);

      final restorationResult = validateAndBuildReportPayload(
        draft: const OutageFormDraft(
          kind: ReportKind.restablecimiento,
          location: ReportLocationSpec.sector(sectorId: 77),
        ),
        deviceId: _validDeviceId,
        nowUtc: nowUtc,
        geoValidator: validator,
      );

      expect(restorationResult.isValid, isTrue);
      expect(restorationResult.payload, <String, Object?>{
        'device_id': _validDeviceId,
        'origen': 'manual',
        'sector_id': 77,
      });
    });

    test('validateAndBuildReportPayload rechaza sector_id <= 0', () {
      final validator = _buildValidator();
      for (final invalidId in [0, -1, -99]) {
        final result = validateAndBuildReportPayload(
          draft: OutageFormDraft(
            kind: ReportKind.caida,
            location: ReportLocationSpec.sector(sectorId: invalidId),
          ),
          deviceId: _validDeviceId,
          nowUtc: nowUtc,
          geoValidator: validator,
        );
        expect(result.isValid, isFalse);
        expect(result.fieldErrors.containsKey(ReportField.location), isTrue);
      }
    });

    test('buildPayloadFromQueuedItem exige exclusividad 1-de-3 sin sustituir por h3_index', () {
      final validSector = buildPayloadFromQueuedItem(
        item: QueuedReportItem(
          id: 's1',
          kind: ReportKind.caida,
          sectorId: 42,
          sectorNombre: 'Chacaíto',
          horaDeclaradaIso: formatIso8601Vet(nowUtc),
          savedAt: nowUtc,
          cooldownKey: 'sector:42',
        ),
        deviceId: _validDeviceId,
      );
      expect(validSector.isValid, isTrue);
      expect(validSector.payload!['origen'], 'manual');
      expect(validSector.payload!['sector_id'], 42);
      expect(validSector.payload!.containsKey('h3_index'), isFalse);
      expect(validSector.payload!.containsKey('parroquia_id'), isFalse);

      final invalidItems = <QueuedReportItem>[
        // sector + h3_index (prohibida sustitución silenciosa)
        QueuedReportItem(
          id: 'inv_sh',
          kind: ReportKind.caida,
          sectorId: 42,
          h3Index: _h3Res8,
          horaDeclaradaIso: formatIso8601Vet(nowUtc),
          savedAt: nowUtc,
          cooldownKey: 'sector:42',
        ),
        // sector + parroquia
        QueuedReportItem(
          id: 'inv_sp',
          kind: ReportKind.caida,
          sectorId: 42,
          parroquiaId: 10,
          horaDeclaradaIso: formatIso8601Vet(nowUtc),
          savedAt: nowUtc,
          cooldownKey: 'sector:42',
        ),
        // parroquia + h3_index
        QueuedReportItem(
          id: 'inv_ph',
          kind: ReportKind.caida,
          parroquiaId: 10,
          h3Index: _h3Res8,
          horaDeclaradaIso: formatIso8601Vet(nowUtc),
          savedAt: nowUtc,
          cooldownKey: 'parroquia:10',
        ),
        // los tres presentes
        QueuedReportItem(
          id: 'inv_all',
          kind: ReportKind.caida,
          sectorId: 42,
          parroquiaId: 10,
          h3Index: _h3Res8,
          horaDeclaradaIso: formatIso8601Vet(nowUtc),
          savedAt: nowUtc,
          cooldownKey: 'sector:42',
        ),
        // ninguno presente
        QueuedReportItem(
          id: 'inv_none',
          kind: ReportKind.caida,
          horaDeclaradaIso: formatIso8601Vet(nowUtc),
          savedAt: nowUtc,
          cooldownKey: 'sector:42',
        ),
        // sector_id <= 0
        QueuedReportItem(
          id: 'inv_zero',
          kind: ReportKind.caida,
          sectorId: 0,
          horaDeclaradaIso: formatIso8601Vet(nowUtc),
          savedAt: nowUtc,
          cooldownKey: 'sector:0',
        ),
        QueuedReportItem(
          id: 'inv_neg',
          kind: ReportKind.caida,
          sectorId: -7,
          horaDeclaradaIso: formatIso8601Vet(nowUtc),
          savedAt: nowUtc,
          cooldownKey: 'sector:-7',
        ),
      ];

      for (final invalid in invalidItems) {
        final result = buildPayloadFromQueuedItem(
          item: invalid,
          deviceId: _validDeviceId,
        );
        expect(
          result.isValid,
          isFalse,
          reason: 'Debe rechazarse el ítem inválido ${invalid.id}',
        );
        expect(result.fieldErrors.containsKey(ReportField.location), isTrue);
      }
    });
  });

  group('OfflineReportQueueStore schema_version = 1 y 1-de-3 (RF-07.3)', () {
    test('lee JSON real schema_version = 1 de Spec 003 sin sector_id ni purgar cola', () async {
      final legacyJson = jsonEncode(<String, Object?>{
        'schema_version': 1,
        'items': <Map<String, Object?>>[
          <String, Object?>{
            'id': 'legacy_h3_1',
            'kind': 'caida',
            'h3_index': _h3Res8,
            'hora_declarada': formatIso8601Vet(
              nowUtc.subtract(const Duration(minutes: 20)),
            ),
            'franja_habitual': 'noche',
            'tiempo_estimado_horas': 2.5,
            'saved_at': nowUtc
                .subtract(const Duration(minutes: 10))
                .toIso8601String(),
            'retry_count': 1,
            'status': 'waiting_retry',
            'cooldown_key': 'h3:$_h3Res8',
          },
          <String, Object?>{
            'id': 'legacy_parr_1',
            'kind': 'restablecimiento',
            'parroquia_id': 123,
            'parroquia_nombre': 'Chacao',
            'saved_at': nowUtc
                .subtract(const Duration(minutes: 5))
                .toIso8601String(),
            'retry_count': 0,
            'status': 'waiting',
            'cooldown_key': 'parroquia:123',
          },
        ],
        'cooldowns': <Map<String, Object?>>[
          <String, Object?>{
            'key': 'parroquia:123',
            'kind': 'restablecimiento',
            'cooldown_until': nowUtc
                .add(const Duration(minutes: 25))
                .toIso8601String(),
            'source': 'pending',
          },
        ],
      });

      final fileStore = InMemoryFileStore();
      await fileStore.write(legacyJson);

      final queueStore = OfflineReportQueueStore(store: fileStore);
      final loaded = await queueStore.load(nowUtc: nowUtc);

      expect(OfflineReportQueueStore.schemaVersion, 1);
      expect(queueStore.lastLoadPurgedCorrupt, isFalse);
      expect(loaded.items, hasLength(2));
      expect(loaded.items[0].id, 'legacy_h3_1');
      expect(loaded.items[0].h3Index, _h3Res8);
      expect(loaded.items[0].sectorId, isNull);
      expect(loaded.items[0].sectorNombre, isNull);
      expect(loaded.items[1].id, 'legacy_parr_1');
      expect(loaded.items[1].parroquiaId, 123);
      expect(loaded.items[1].sectorId, isNull);
      expect(loaded.cooldowns, hasLength(1));
    });

    test('persiste y recupera sector_id manteniendo schema_version = 1 y cero secretos', () async {
      final fileStore = InMemoryFileStore();
      final queueStore = OfflineReportQueueStore(store: fileStore);
      final state = OfflineQueueState(
        items: [
          QueuedReportItem(
            id: 'sec_1',
            kind: ReportKind.caida,
            sectorId: 501,
            sectorNombre: 'Altamira',
            horaDeclaradaIso: formatIso8601Vet(
              nowUtc.subtract(const Duration(minutes: 5)),
            ),
            savedAt: nowUtc,
            cooldownKey: cooldownKeyForSector(501),
          ),
          QueuedReportItem(
            id: 'h3_1',
            kind: ReportKind.restablecimiento,
            h3Index: _h3Res8,
            savedAt: nowUtc,
            cooldownKey: cooldownKeyForH3(_h3Res8),
          ),
        ],
        cooldowns: [
          CooldownEntry(
            key: cooldownKeyForSector(501),
            kind: ReportKind.caida,
            cooldownUntil: nowUtc.add(const Duration(minutes: 30)),
            source: CooldownSource.pending,
          ),
        ],
      );

      final saved = await queueStore.save(state);
      expect(saved, isTrue);

      final rawJson = await fileStore.read();
      expect(rawJson, isNotNull);
      final decoded = jsonDecode(rawJson!) as Map<String, Object?>;
      expect(decoded['schema_version'], 1);

      final items = decoded['items'] as List<Object?>;
      final sectorJson = items[0] as Map<String, Object?>;
      expect(sectorJson['sector_id'], 501);
      expect(sectorJson['sector_nombre'], 'Altamira');
      expect(sectorJson.containsKey('h3_index'), isFalse);
      expect(sectorJson.containsKey('parroquia_id'), isFalse);
      expect(sectorJson.containsKey('lat'), isFalse);
      expect(sectorJson.containsKey('lng'), isFalse);
      expect(sectorJson.containsKey('device_id'), isFalse);

      final h3Json = items[1] as Map<String, Object?>;
      expect(h3Json.containsKey('sector_id'), isFalse);
      expect(h3Json.containsKey('sector_nombre'), isFalse);

      final reloaded = await OfflineReportQueueStore(
        store: fileStore,
      ).load(nowUtc: nowUtc);
      expect(reloaded.items[0].sectorId, 501);
      expect(reloaded.items[0].sectorNombre, 'Altamira');
      expect(reloaded.items[0].h3Index, isNull);
      expect(reloaded.items[0].parroquiaId, isNull);
    });

    test('rechaza y purga combinaciones 1-de-3 inválidas, sector_id malformado o claves prohibidas', () async {
      Map<String, Object?> baseItem() => <String, Object?>{
        'id': 'bad_1',
        'kind': 'caida',
        'hora_declarada': formatIso8601Vet(nowUtc),
        'saved_at': nowUtc.toIso8601String(),
        'retry_count': 0,
        'status': 'waiting',
        'cooldown_key': 'sector:42',
      };

      final badItems = <Map<String, Object?>>[
        {...baseItem(), 'sector_id': 42, 'h3_index': _h3Res8},
        {...baseItem(), 'sector_id': 42, 'parroquia_id': 10},
        {
          ...baseItem(),
          'sector_id': 42,
          'parroquia_id': 10,
          'h3_index': _h3Res8,
        },
        baseItem(),
        {...baseItem(), 'sector_id': 0},
        {...baseItem(), 'sector_id': -1},
        {...baseItem(), 'sector_id': '42'},
        {...baseItem(), 'sector_id': 42.5},
        {...baseItem(), 'sector_id': 42, 'sector_nombre': 999},
        {...baseItem(), 'sector_id': 42, 'lat': 10.5},
        {...baseItem(), 'sector_id': 42, 'lng': -66.9},
        {...baseItem(), 'sector_id': 42, 'device_id': _validDeviceId},
      ];

      for (final bad in badItems) {
        final fileStore = InMemoryFileStore();
        await fileStore.write(
          jsonEncode(<String, Object?>{
            'schema_version': 1,
            'items': [bad],
            'cooldowns': const <Object?>[],
          }),
        );
        final queueStore = OfflineReportQueueStore(store: fileStore);
        final loaded = await queueStore.load(nowUtc: nowUtc);

        expect(
          queueStore.lastLoadPurgedCorrupt,
          isTrue,
          reason: 'Debe purgar payload inválido: $bad',
        );
        expect(loaded.items, isEmpty);
      }
    });
  });

  group('ReportRepository cooldown dual, 409 y 404 al drenar (RF-07.4, RF-07.5)', () {
    test('submitReport con sector_id en 200 OK registra cooldown dual h3 + sector sin llamar indexador', () async {
      final h = _createHarness(initialNowUtc: nowUtc);

      final result = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.sector(
            sectorId: 42,
            sectorNombre: 'Chacaíto',
          ),
        ),
      );

      expect(result, isA<ReportSubmissionSuccess>());
      expect(h.indexer.calls, 0);
      expect(h.httpClient.outagePayloads, hasLength(1));
      expect(h.httpClient.outagePayloads.single, <String, Object?>{
        'device_id': _validDeviceId,
        'origen': 'manual',
        'sector_id': 42,
      });

      final cooldowns = h.repo.getState().cooldowns;
      expect(
        cooldowns.map((c) => (c.key, c.kind, c.source)).toSet(),
        <(String, ReportKind, CooldownSource)>{
          ('h3:$_h3Res8', ReportKind.caida, CooldownSource.server),
          ('sector:42', ReportKind.caida, CooldownSource.server),
        },
      );

      // Segundo reporte al mismo sector queda bloqueado localmente sin HTTP.
      final blocked = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.sector(
            sectorId: 42,
            sectorNombre: 'Chacaíto',
          ),
        ),
      );
      expect(blocked, isA<ReportSubmissionCooldownBlocked>());
      expect((blocked as ReportSubmissionCooldownBlocked).fromServer, isTrue);
      expect(h.httpClient.outagePayloads, hasLength(1));

      // Otro sector o distinto tipo NO queda bloqueado.
      final otherSector = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.sector(sectorId: 43),
        ),
      );
      expect(otherSector, isA<ReportSubmissionSuccess>());

      final restoration = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.restablecimiento,
          location: ReportLocationSpec.sector(sectorId: 42),
        ),
      );
      expect(restoration, isA<ReportSubmissionSuccess>());
    });

    test('submitReport con sector_id en 409 renueva únicamente sector:<id> (sin h3_index)', () async {
      final h = _createHarness(
        initialNowUtc: nowUtc,
        onOutage:
            (_) async => ReportHttpCooldown(
              remainingSeconds: 600,
              message: ReportErrorMessages.formatCooldownActive(600),
            ),
      );

      final result = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.sector(
            sectorId: 88,
            sectorNombre: 'Los Palos Grandes',
          ),
        ),
      );

      expect(result, isA<ReportSubmissionCooldownBlocked>());
      final cooldowns = h.repo.getState().cooldowns;
      expect(cooldowns, hasLength(1));
      expect(cooldowns.single.key, 'sector:88');
      expect(cooldowns.single.source, CooldownSource.server);
      expect(
        cooldowns.single.cooldownUntil,
        nowUtc.add(const Duration(seconds: 600)),
      );
    });

    test('encola offline sector_id sin GPS ni h3_index y drena renovando dual en 200 OK', () async {
      var shouldSucceed = false;
      final h = _createHarness(
        initialNowUtc: nowUtc,
        onOutage: (_) async {
          if (!shouldSucceed) {
            return const ReportHttpRetryableFailure(
              kind: ReportRetryableErrorKind.network,
              userMessage: ReportErrorMessages.genericRetryableErrorMessage,
            );
          }
          return _successResponse(nowUtc.add(const Duration(minutes: 2)));
        },
      );

      final queued = await h.repo.submitReport(
        const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.sector(
            sectorId: 55,
            sectorNombre: 'Las Mercedes',
          ),
        ),
      );
      expect(queued, isA<ReportSubmissionQueued>());
      expect(h.indexer.calls, 0);

      final pending = h.repo.getItemsSnapshot();
      expect(pending, hasLength(1));
      expect(pending.single.sectorId, 55);
      expect(pending.single.sectorNombre, 'Las Mercedes');
      expect(pending.single.h3Index, isNull);
      expect(pending.single.parroquiaId, isNull);
      expect(pending.single.cooldownKey, 'sector:55');

      final persistedRaw = await h.store.read();
      expect(persistedRaw, isNotNull);
      expect(persistedRaw!.contains(_validDeviceId), isFalse);
      expect(persistedRaw.contains('"lat"'), isFalse);
      expect(persistedRaw.contains('"lng"'), isFalse);

      // Avanza el reloj y drena con 200 OK.
      shouldSucceed = true;
      h.clock.advance(const Duration(minutes: 2));
      await h.repo.drainQueue(isOnline: () => true);

      expect(h.repo.getItemsSnapshot(), isEmpty);
      expect(h.mapRefreshCount(), 1);
      expect(h.httpClient.outagePayloads.last.containsKey('sector_id'), isTrue);
      expect(h.httpClient.outagePayloads.last['sector_id'], 55);
      expect(h.httpClient.outagePayloads.last.containsKey('h3_index'), isFalse);
      expect(
        h.repo.getState().cooldowns.map((c) => (c.key, c.source)).toSet(),
        <(String, CooldownSource)>{
          ('h3:$_h3Res8', CooldownSource.server),
          ('sector:55', CooldownSource.server),
        },
      );
    });

    test('drainQueue con 409 renueva la clave de la referencia enviada (sector/parroquia/h3)', () async {
      final fileStore = InMemoryFileStore();
      await OfflineReportQueueStore(store: fileStore).save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q_sec',
              kind: ReportKind.caida,
              sectorId: 101,
              sectorNombre: 'Bello Monte',
              horaDeclaradaIso: formatIso8601Vet(nowUtc),
              savedAt: nowUtc,
              cooldownKey: 'sector:101',
            ),
            QueuedReportItem(
              id: 'q_parr',
              kind: ReportKind.caida,
              parroquiaId: 202,
              parroquiaNombre: 'El Recreo',
              horaDeclaradaIso: formatIso8601Vet(nowUtc),
              savedAt: nowUtc,
              cooldownKey: 'parroquia:202',
            ),
            QueuedReportItem(
              id: 'q_h3',
              kind: ReportKind.caida,
              h3Index: _h3Res8,
              horaDeclaradaIso: formatIso8601Vet(nowUtc),
              savedAt: nowUtc,
              cooldownKey: 'h3:$_h3Res8',
            ),
          ],
          cooldowns: [
            CooldownEntry(
              key: 'sector:101',
              kind: ReportKind.caida,
              cooldownUntil: nowUtc.add(const Duration(minutes: 5)),
              source: CooldownSource.pending,
            ),
          ],
        ),
      );

      final h = _createHarness(
        initialNowUtc: nowUtc,
        fileStore: fileStore,
        onOutage:
            (_) async => ReportHttpCooldown(
              remainingSeconds: 900,
              message: ReportErrorMessages.formatCooldownActive(900),
            ),
      );

      await h.repo.drainQueue(isOnline: () => true);

      expect(h.repo.getItemsSnapshot(), isEmpty);
      final cooldowns = h.repo.getState().cooldowns;
      expect(
        cooldowns.map((c) => (c.key, c.source, c.cooldownUntil)).toSet(),
        <(String, CooldownSource, DateTime)>{
          (
            'sector:101',
            CooldownSource.server,
            nowUtc.add(const Duration(seconds: 900)),
          ),
          (
            'parroquia:202',
            CooldownSource.server,
            nowUtc.add(const Duration(seconds: 900)),
          ),
          (
            'h3:$_h3Res8',
            CooldownSource.server,
            nowUtc.add(const Duration(seconds: 900)),
          ),
        },
      );
      expect(h.notices, hasLength(3));
    });

    test('drainQueue con 404 NOT_FOUND en sector_id descarta sin bucle, libera cooldown pending y avisa', () async {
      final fileStore = InMemoryFileStore();
      await OfflineReportQueueStore(store: fileStore).save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q_missing_sector',
              kind: ReportKind.caida,
              sectorId: 404,
              sectorNombre: 'Sector Borrado',
              horaDeclaradaIso: formatIso8601Vet(nowUtc),
              savedAt: nowUtc,
              cooldownKey: 'sector:404',
            ),
            QueuedReportItem(
              id: 'q_valid_after',
              kind: ReportKind.caida,
              sectorId: 500,
              sectorNombre: 'Sector Activo',
              horaDeclaradaIso: formatIso8601Vet(nowUtc),
              savedAt: nowUtc,
              cooldownKey: 'sector:500',
            ),
          ],
          cooldowns: [
            CooldownEntry(
              key: 'sector:404',
              kind: ReportKind.caida,
              cooldownUntil: nowUtc.add(const Duration(minutes: 25)),
              source: CooldownSource.pending,
            ),
            CooldownEntry(
              key: 'sector:500',
              kind: ReportKind.caida,
              cooldownUntil: nowUtc.add(const Duration(minutes: 25)),
              source: CooldownSource.pending,
            ),
          ],
        ),
      );

      final h = _createHarness(
        initialNowUtc: nowUtc,
        fileStore: fileStore,
        onOutage: (payload) async {
          if (payload['sector_id'] == 404) {
            return const ReportHttpClientError(
              statusCode: 404,
              errorCode: 'NOT_FOUND',
              userMessage: ReportErrorMessages.notFoundMessage,
            );
          }
          return _successResponse(nowUtc);
        },
      );

      await h.repo.drainQueue(isOnline: () => true);

      // Se intentó exactamente una vez cada reporte (sin bucle sobre 404).
      expect(h.httpClient.outagePayloads, hasLength(2));
      expect(h.repo.getItemsSnapshot(), isEmpty);

      // El cooldown pending del sector:404 quedó liberado.
      expect(
        h.repo.getState().cooldowns.any((c) => c.key == 'sector:404'),
        isFalse,
      );
      expect(
        h.repo.getState().cooldowns.any(
          (c) => c.key == 'sector:500' && c.source == CooldownSource.server,
        ),
        isTrue,
      );

      // Se emitió aviso claro en español sobre el descarte.
      expect(
        h.notices,
        contains(ReportErrorMessages.sectorNotFoundDiscardedMessage),
      );
    });

    test('drainQueue con 404 en sector_id conserva cooldown server y pending compartido', () async {
      final fileStore = InMemoryFileStore();
      await OfflineReportQueueStore(store: fileStore).save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q_server_cd',
              kind: ReportKind.caida,
              sectorId: 601,
              horaDeclaradaIso: formatIso8601Vet(nowUtc),
              savedAt: nowUtc,
              cooldownKey: 'sector:601',
            ),
            QueuedReportItem(
              id: 'q_shared_1',
              kind: ReportKind.caida,
              sectorId: 602,
              horaDeclaradaIso: formatIso8601Vet(nowUtc),
              savedAt: nowUtc,
              cooldownKey: 'sector:602',
            ),
            QueuedReportItem(
              id: 'q_shared_2',
              kind: ReportKind.caida,
              sectorId: 602,
              horaDeclaradaIso: formatIso8601Vet(nowUtc),
              savedAt: nowUtc,
              // Pospuesto en backoff para comprobar que sigue en cola al caer q_shared_1.
              nextAttemptAt: nowUtc.add(const Duration(minutes: 4)),
              status: QueuedReportStatus.waitingRetry,
              cooldownKey: 'sector:602',
            ),
          ],
          cooldowns: [
            CooldownEntry(
              key: 'sector:601',
              kind: ReportKind.caida,
              cooldownUntil: nowUtc.add(const Duration(minutes: 20)),
              source: CooldownSource.server,
            ),
            CooldownEntry(
              key: 'sector:602',
              kind: ReportKind.caida,
              cooldownUntil: nowUtc.add(const Duration(minutes: 20)),
              source: CooldownSource.pending,
            ),
          ],
        ),
      );

      final h = _createHarness(
        initialNowUtc: nowUtc,
        fileStore: fileStore,
        onOutage:
            (_) async => const ReportHttpClientError(
              statusCode: 404,
              errorCode: 'NOT_FOUND',
              userMessage: ReportErrorMessages.notFoundMessage,
            ),
      );

      await h.repo.drainQueue(isOnline: () => true);

      expect(h.repo.getItemsSnapshot().map((i) => i.id), ['q_shared_2']);
      final keys = h.repo.getState().cooldowns.map((c) => (c.key, c.source)).toSet();
      expect(keys, <(String, CooldownSource)>{
        ('sector:601', CooldownSource.server),
        ('sector:602', CooldownSource.pending),
      });
    });

    test('drainQueue con 404 en parroquia_id descarta sin bucle, libera cooldown pending y avisa', () async {
      final fileStore = InMemoryFileStore();
      await OfflineReportQueueStore(store: fileStore).save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'q_missing_parr',
              kind: ReportKind.restablecimiento,
              parroquiaId: 999,
              parroquiaNombre: 'Parroquia Vieja',
              savedAt: nowUtc,
              cooldownKey: 'parroquia:999',
            ),
          ],
          cooldowns: [
            CooldownEntry(
              key: 'parroquia:999',
              kind: ReportKind.restablecimiento,
              cooldownUntil: nowUtc.add(const Duration(minutes: 20)),
              source: CooldownSource.pending,
            ),
          ],
        ),
      );

      final h = _createHarness(
        initialNowUtc: nowUtc,
        fileStore: fileStore,
        onRestoration:
            (_) async => const ReportHttpClientError(
              statusCode: 404,
              errorCode: 'NOT_FOUND',
              userMessage: ReportErrorMessages.notFoundMessage,
            ),
      );

      await h.repo.drainQueue(isOnline: () => true);

      expect(h.repo.getItemsSnapshot(), isEmpty);
      expect(h.repo.getState().cooldowns, isEmpty);
      expect(h.httpClient.restorationPayloads, hasLength(1));
      expect(
        h.notices,
        contains(ReportErrorMessages.parroquiaNotFoundDiscardedMessage),
      );
    });
  });

  group('RF-07.6 y presentación de sector en hojas de reportes', () {
    test('permite cambiar desde sector preseleccionado a GPS o pin manual antes de enviar', () async {
      final h = _createHarness(initialNowUtc: nowUtc);
      final formVm = ReportFormViewModel(
        reportRepository: h.repo,
        locationService: _FakeLocationService(
          const LocationOutcome(
            status: LocationOutcomeStatus.success,
            point: _caracasPoint,
          ),
        ),
        clock: h.clock.call,
      );
      addTearDown(formVm.dispose);

      formVm.openForZone(
        preselectedLocation: const ReportLocationSpec.sector(
          sectorId: 42,
          sectorNombre: 'Chacaíto',
        ),
        estadosBoundaries: [_caracasBoundary()],
      );
      expect(formVm.state.draft.location?.mode, LocationSelectionMode.sector);

      // Cambio a GPS
      await formVm.requestGpsLocation();
      expect(formVm.state.draft.location?.mode, LocationSelectionMode.gps);

      // Cambio a pin manual
      formVm.startManualPinPicker(_caracasPoint);
      expect(formVm.confirmManualPin(), isTrue);
      expect(
        formVm.state.draft.location?.mode,
        LocationSelectionMode.manualPin,
      );

      final submitted = await formVm.submit();
      expect(submitted, isA<ReportSubmissionSuccess>());
      expect(h.httpClient.outagePayloads.single['origen'], 'manual');
      expect(h.httpClient.outagePayloads.single['lat'], _caracasPoint.lat);
      expect(h.httpClient.outagePayloads.single['lng'], _caracasPoint.lng);
      expect(
        h.httpClient.outagePayloads.single.containsKey('sector_id'),
        isFalse,
      );
    });

    testWidgets('ReportModalSheet muestra sectorNombre o Sector #id', (tester) async {
      final h = _createHarness(initialNowUtc: nowUtc);
      final formVm = ReportFormViewModel(
        reportRepository: h.repo,
        locationService: _FakeLocationService(
          const LocationOutcome(status: LocationOutcomeStatus.timeout),
        ),
        clock: h.clock.call,
      );
      addTearDown(formVm.dispose);

      formVm.openForZone(
        preselectedLocation: const ReportLocationSpec.sector(
          sectorId: 42,
          sectorNombre: 'Chacaíto',
        ),
        estadosBoundaries: [_caracasBoundary()],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: BumpoelecTheme.light(),
          home: Scaffold(
            body: ReportModalSheet(
              viewModel: formVm,
              onStartManualPinPicker: () {},
              clock: h.clock.call,
            ),
          ),
        ),
      );

      expect(find.text('Chacaíto'), findsOneWidget);

      formVm.setLocation(const ReportLocationSpec.sector(sectorId: 91));
      await tester.pump();
      expect(find.text('Sector #91'), findsOneWidget);
    });

    testWidgets('PendingReportsSheet muestra sectorNombre o Sector #id', (tester) async {
      final fileStore = InMemoryFileStore();
      await OfflineReportQueueStore(store: fileStore).save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: 'p_sec_named',
              kind: ReportKind.caida,
              sectorId: 42,
              sectorNombre: 'Los Chorros',
              horaDeclaradaIso: formatIso8601Vet(nowUtc),
              savedAt: nowUtc,
              cooldownKey: 'sector:42',
            ),
            QueuedReportItem(
              id: 'p_sec_unnamed',
              kind: ReportKind.restablecimiento,
              sectorId: 77,
              savedAt: nowUtc,
              cooldownKey: 'sector:77',
            ),
          ],
        ),
      );

      final h = _createHarness(initialNowUtc: nowUtc, fileStore: fileStore);
      await h.repo.ensureLoaded();
      final queueVm = OfflineQueueViewModel(
        reportRepository: h.repo,
        connectivityMonitor: _FakeConnectivityMonitor(),
      );
      addTearDown(queueVm.dispose);
      await queueVm.initialize();

      await tester.pumpWidget(
        MaterialApp(
          theme: BumpoelecTheme.light(),
          home: Scaffold(
            body: PendingReportsSheet(
              viewModel: queueVm,
              clock: h.clock.call,
            ),
          ),
        ),
      );

      expect(find.text('Los Chorros'), findsOneWidget);
      expect(find.text('Sector #77'), findsOneWidget);
    });
  });
}
