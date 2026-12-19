import 'dart:async';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/device/device_id_service.dart';
import 'package:bumpoelec_mobile/core/location/location_service.dart';
import 'package:bumpoelec_mobile/core/network/connectivity_monitor.dart';
import 'package:bumpoelec_mobile/core/network/report_http_client.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/reports/data/offline_report_queue_store.dart';
import 'package:bumpoelec_mobile/features/reports/data/report_repository.dart';
import 'package:bumpoelec_mobile/features/reports/domain/h3_cell_indexer.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_validation.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/offline_queue_view_model.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/report_form_view_model.dart';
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
  _FakeDeviceIdStore();

  String? value = 'dev_id_1234567890abcdef1234567890';

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String value) async {
    this.value = value;
  }
}

class _FakeH3CellIndexer implements H3CellIndexer {
  _FakeH3CellIndexer();

  String? result = '88664d94b7fffff';

  @override
  Future<String?> latLngToRes8Index(GeoPoint point) async => result;
}

class _FakeLocationService implements LocationService {
  _FakeLocationService();

  LocationOutcome currentOutcome = const LocationOutcome.success(
    point: _caracasPoint,
  );
  Future<LocationOutcome> Function()? onRequestCurrent;
  bool openLocationSettingsResult = true;
  bool openAppSettingsResult = true;

  int requestCurrentCalls = 0;
  int openLocationSettingsCalls = 0;
  int openAppSettingsCalls = 0;

  @override
  Future<bool> hasDeclinedInitialPrompt() async => false;

  @override
  Future<LocationOutcome> requestInitialLocation() => requestCurrentLocation();

  @override
  Future<LocationOutcome> requestCurrentLocation() async {
    requestCurrentCalls++;
    if (onRequestCurrent != null) {
      return onRequestCurrent!();
    }
    return currentOutcome;
  }

  @override
  Future<bool> openLocationSettings() async {
    openLocationSettingsCalls++;
    return openLocationSettingsResult;
  }

  @override
  Future<bool> openAppSettings() async {
    openAppSettingsCalls++;
    return openAppSettingsResult;
  }
}

class _FakeConnectivityMonitor implements ConnectivityMonitor {
  _FakeConnectivityMonitor({bool initialOnline = true})
    : _online = initialOnline;

  bool _online;
  final StreamController<bool> _controller = StreamController<bool>.broadcast();
  bool disposed = false;

  @override
  Stream<bool> get onConnectivityChanged => _controller.stream;

  @override
  Future<bool> isOnline() async => _online;

  bool get hasListeners => _controller.hasListener;

  void emitOnline(bool online) {
    _online = online;
    if (!_controller.isClosed) {
      _controller.add(online);
    }
  }

  @override
  void dispose() {
    disposed = true;
    unawaited(_controller.close());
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

  int outageCalls = 0;
  int restorationCalls = 0;
  final List<Map<String, Object?>> outagePayloads = [];
  final List<Map<String, Object?>> restorationPayloads = [];

  @override
  Future<ReportHttpResponse> postOutage(Map<String, Object?> payload) async {
    outageCalls++;
    outagePayloads.add(Map<String, Object?>.from(payload));
    return onOutage(payload);
  }

  @override
  Future<ReportHttpResponse> postRestoration(
    Map<String, Object?> payload,
  ) async {
    restorationCalls++;
    restorationPayloads.add(Map<String, Object?>.from(payload));
    return onRestoration(payload);
  }
}

const _caracasPoint = GeoPoint(lat: 10.4806, lng: -66.9036);
const _bogotaPoint = GeoPoint(lat: 4.7110, lng: -74.0721);
const _testH3Res8 = '88664d94b7fffff';
const _testH3Res7 = '87664d94bffffff';

List<AdminBoundaryFeature> _venezuelaBounds() {
  return [
    AdminBoundaryFeature(
      pcode: 'VE01',
      nombre: 'Venezuela Test',
      bounds: const GeoBounds(
        minLng: -73.5,
        minLat: 0.6,
        maxLng: -59.5,
        maxLat: 12.5,
      ),
      polygons: const [
        [
          [
            GeoPoint(lat: 0.6, lng: -73.5),
            GeoPoint(lat: 0.6, lng: -59.5),
            GeoPoint(lat: 12.5, lng: -59.5),
            GeoPoint(lat: 12.5, lng: -73.5),
            GeoPoint(lat: 0.6, lng: -73.5),
          ],
        ],
      ],
    ),
  ];
}

ReportHttpSuccess _successResponse({
  ReportKind kind = ReportKind.caida,
  String h3Index = _testH3Res8,
  CellStatus estado = CellStatus.sinLuzProbable,
  bool soloHistorico = false,
  DateTime? updatedAt,
}) {
  return ReportHttpSuccess(
    kind: kind,
    h3Index: h3Index,
    h3Res7: _testH3Res7,
    estado: estado,
    ultimaActualizacion: updatedAt ?? DateTime.utc(2026, 12, 19, 15, 0),
    soloHistorico: soloHistorico,
  );
}

void main() {
  group('ReportFormViewModel', () {
    late _MutableClock clock;
    late _FakeDeviceIdStore deviceIdStore;
    late DeviceIdService deviceIdService;
    late InMemoryFileStore fileStore;
    late OfflineReportQueueStore queueStore;
    late _FakeH3CellIndexer h3Indexer;
    late _FakeReportHttpClient httpClient;
    late _FakeLocationService locationService;
    late List<String> notices;
    late int queueChangedCount;
    late int mapRefreshCount;
    late ReportRepository repository;
    late ReportFormViewModel vm;

    setUp(() {
      clock = _MutableClock(DateTime.utc(2026, 12, 19, 15, 0));
      deviceIdStore = _FakeDeviceIdStore();
      deviceIdService = DeviceIdService(store: deviceIdStore);
      fileStore = InMemoryFileStore();
      queueStore = OfflineReportQueueStore(store: fileStore);
      h3Indexer = _FakeH3CellIndexer();
      httpClient = _FakeReportHttpClient(
        onOutage: (_) async => _successResponse(updatedAt: clock()),
        onRestoration: (_) async => _successResponse(
          estado: CellStatus.conLuz,
          updatedAt: clock(),
        ),
      );
      locationService = _FakeLocationService();
      notices = [];
      queueChangedCount = 0;
      mapRefreshCount = 0;

      repository = ReportRepository(
        deviceIdService: deviceIdService,
        httpClient: httpClient,
        queueStore: queueStore,
        h3CellIndexer: h3Indexer,
        clock: clock.call,
        onMapRefreshNeeded: () async {
          mapRefreshCount++;
        },
        onNotice: notices.add,
      );

      vm = ReportFormViewModel(
        reportRepository: repository,
        locationService: locationService,
        clock: clock.call,
        onResultNotice: notices.add,
        onQueueChanged: () {
          queueChangedCount++;
        },
      );
    });

    tearDown(() {
      vm.dispose();
    });

    test(
      'guardia síncrona single-flight: doble submit en el mismo frame ejecuta exactamente 1 POST y bloquea todos los controles',
      () async {
        final completer = Completer<ReportHttpResponse>();
        httpClient.onOutage = (_) => completer.future;

        vm.openForZone(
          preselectedLocation: const ReportLocationSpec.h3Res8(_testH3Res8),
          estadosBoundaries: _venezuelaBounds(),
        );
        vm.setFranjaHabitual(FranjaHabitual.noche);
        vm.setEstimatedHoursText('2,5');

        final draftBefore = vm.state.draft;

        // Dos llamadas en el mismo frame antes de cualquier await.
        final f1 = vm.submit();
        final f2 = vm.submit();

        expect(vm.state.isSubmitting, isTrue);

        // Todos los controles deben quedar bloqueados en vuelo (obs. QA #6).
        vm.setKind(ReportKind.restablecimiento);
        vm.setLocation(
          const ReportLocationSpec.parroquia(
            parroquiaId: 101,
            parroquiaNombre: 'Chacao',
          ),
        );
        vm.setUseCurrentTime(false);
        vm.setSelectedHourVet(const VetTimeOfDay(hour: 9, minute: 30));
        vm.setFranjaHabitual(FranjaHabitual.manana);
        vm.setEstimatedHoursText('5');
        vm.setEstimatedHoursSlider(6.0);
        vm.startManualPinPicker(_caracasPoint);
        await vm.requestGpsLocation();

        expect(vm.state.draft, draftBefore);
        expect(vm.state.isPickingManualPin, isFalse);
        expect(locationService.requestCurrentCalls, 0);

        completer.complete(_successResponse(updatedAt: clock()));
        final r1 = await f1;
        final r2 = await f2;

        expect(httpClient.outageCalls, 1);
        expect(httpClient.restorationCalls, 0);
        expect(r1, isA<ReportSubmissionSuccess>());
        expect(r2, isNull);
        expect(vm.state.isSubmitting, isFalse);
        expect(vm.state.shouldCloseModal, isTrue);
        expect(vm.state.isOpen, isFalse);
        expect(mapRefreshCount, 1);
      },
    );

    test(
      'requestGpsLocation diferencia serviceDisabled, permissionDeniedForever, permissionDenied, timeout, sensorError, outsideVenezuela y unavailable',
      () async {
        vm.openFromFloatingButton(
          estadosBoundaries: _venezuelaBounds(),
          initialCenter: _caracasPoint,
        );

        // 1. GPS desactivado.
        locationService.currentOutcome = const LocationOutcome.failure(
          LocationOutcomeStatus.serviceDisabled,
        );
        await vm.requestGpsLocation();
        expect(
          vm.state.locationOutcomeStatus,
          LocationOutcomeStatus.serviceDisabled,
        );
        expect(vm.state.locationError, isNotNull);
        expect(vm.state.draft.location, isNull);

        // 2. Permiso denegado permanentemente.
        locationService.currentOutcome = const LocationOutcome.failure(
          LocationOutcomeStatus.permissionDeniedForever,
        );
        await vm.requestGpsLocation();
        expect(
          vm.state.locationOutcomeStatus,
          LocationOutcomeStatus.permissionDeniedForever,
        );
        expect(vm.state.locationError, contains('Ajustes'));
        expect(vm.state.draft.location, isNull);

        // 3. Permiso denegado.
        locationService.currentOutcome = const LocationOutcome.failure(
          LocationOutcomeStatus.permissionDenied,
        );
        await vm.requestGpsLocation();
        expect(
          vm.state.locationOutcomeStatus,
          LocationOutcomeStatus.permissionDenied,
        );
        expect(vm.state.locationError, isNotNull);

        // 4. Timeout 8 s.
        locationService.currentOutcome = const LocationOutcome.failure(
          LocationOutcomeStatus.timeout,
        );
        await vm.requestGpsLocation();
        expect(vm.state.locationOutcomeStatus, LocationOutcomeStatus.timeout);
        expect(vm.state.locationError, contains('8'));

        // 5. Error de sensor.
        locationService.currentOutcome = const LocationOutcome.failure(
          LocationOutcomeStatus.sensorError,
        );
        await vm.requestGpsLocation();
        expect(
          vm.state.locationOutcomeStatus,
          LocationOutcomeStatus.sensorError,
        );
        expect(vm.state.locationError, isNotNull);

        // 6. Fuera de Venezuela (> 15 km): no guarda coords ni envía al servidor.
        locationService.currentOutcome = const LocationOutcome.success(
          point: _bogotaPoint,
        );
        await vm.requestGpsLocation();
        expect(vm.state.draft.location, isNull);
        expect(
          vm.state.locationError,
          ReportErrorMessages.outsideVenezuelaMessage,
        );

        // 7. Éxito con ubicación aproximada dentro de Venezuela.
        locationService.currentOutcome = const LocationOutcome.success(
          point: _caracasPoint,
          isApproximate: true,
        );
        await vm.requestGpsLocation();
        expect(
          vm.state.draft.location,
          const ReportLocationSpec.gps(_caracasPoint),
        );
        expect(vm.state.isApproximateLocation, isTrue);
        expect(vm.state.locationError, isNull);

        // 8. Assets corruptos/vacíos (unavailable): no guarda coords ni permite enviar GPS.
        vm.openFromFloatingButton(
          estadosBoundaries: const [],
          initialCenter: _caracasPoint,
        );
        locationService.currentOutcome = const LocationOutcome.success(
          point: _caracasPoint,
        );
        await vm.requestGpsLocation();
        expect(vm.state.draft.location, isNull);
        expect(
          vm.state.locationError,
          ReportErrorMessages.unavailableBoundariesMessage,
        );
        final res = await vm.submit();
        expect(res, isA<ReportSubmissionRejected>());
        expect(httpClient.outageCalls, 0);
      },
    );

    test(
      'preserva borrador completo al ir a Ajustes y volver (onLifecycleResumed reevalúa GPS real)',
      () async {
        vm.openFromFloatingButton(
          estadosBoundaries: _venezuelaBounds(),
          initialCenter: _caracasPoint,
        );
        vm.setKind(ReportKind.caida);
        vm.setUseCurrentTime(false);
        vm.setSelectedHourVet(const VetTimeOfDay(hour: 9, minute: 15));
        vm.setFranjaHabitual(FranjaHabitual.tarde);
        vm.setEstimatedHoursText('3,5');

        locationService.currentOutcome = const LocationOutcome.failure(
          LocationOutcomeStatus.permissionDeniedForever,
        );
        await vm.requestGpsLocation();
        expect(vm.state.draft.location, isNull);

        final openedApp = await vm.openAppSettings();
        expect(openedApp, isTrue);
        expect(locationService.openAppSettingsCalls, 1);

        vm.onLifecyclePaused();

        // Usuario habilita permiso en Ajustes y vuelve.
        locationService.currentOutcome = const LocationOutcome.success(
          point: _caracasPoint,
          isApproximate: true,
        );
        await vm.onLifecycleResumed();

        expect(locationService.requestCurrentCalls, 2);
        expect(vm.state.draft.kind, ReportKind.caida);
        expect(vm.state.draft.useCurrentTime, isFalse);
        expect(
          vm.state.draft.selectedHourVet,
          const VetTimeOfDay(hour: 9, minute: 15),
        );
        expect(vm.state.draft.franjaHabitual, FranjaHabitual.tarde);
        expect(vm.state.draft.estimatedHoursText, '3,5');
        expect(vm.state.draft.estimatedHoursValue, 3.5);
        expect(
          vm.state.draft.location,
          const ReportLocationSpec.gps(_caracasPoint),
        );
        expect(vm.state.isApproximateLocation, isTrue);
      },
    );

    test(
      'flujo completo de pin manual: start, update fuera/dentro, confirm y cancel',
      () {
        const previousLocation = ReportLocationSpec.parroquia(
          parroquiaId: 10,
          parroquiaNombre: 'El Recreo',
        );
        vm.openForZone(
          preselectedLocation: previousLocation,
          estadosBoundaries: _venezuelaBounds(),
        );

        // Inicio fuera de Venezuela.
        vm.startManualPinPicker(_bogotaPoint);
        expect(vm.state.isPickingManualPin, isTrue);
        expect(vm.state.manualPinCenter, _bogotaPoint);
        expect(vm.state.manualPinInsideVenezuela, isFalse);
        expect(
          vm.state.locationError,
          ReportErrorMessages.outsideVenezuelaMessage,
        );

        // Confirmar fuera de Venezuela falla y permanece en selector.
        expect(vm.confirmManualPin(), isFalse);
        expect(vm.state.isPickingManualPin, isTrue);
        expect(vm.state.draft.location, previousLocation);

        // Cancelar preserva la ubicación anterior intacta.
        vm.cancelManualPinPicker();
        expect(vm.state.isPickingManualPin, isFalse);
        expect(vm.state.draft.location, previousLocation);
        expect(vm.state.locationError, isNull);

        // Nuevo intento: mover fuera -> dentro -> confirmar.
        vm.startManualPinPicker(_caracasPoint);
        expect(vm.state.manualPinInsideVenezuela, isTrue);

        vm.updateManualPinCenter(_bogotaPoint);
        expect(vm.state.manualPinInsideVenezuela, isFalse);
        expect(vm.confirmManualPin(), isFalse);

        vm.updateManualPinCenter(_caracasPoint);
        expect(vm.state.manualPinInsideVenezuela, isTrue);
        expect(vm.state.locationError, isNull);

        expect(vm.confirmManualPin(), isTrue);
        expect(vm.state.isPickingManualPin, isFalse);
        expect(
          vm.state.draft.location,
          const ReportLocationSpec.manualPin(_caracasPoint),
        );
      },
    );

    test(
      'cierre de modal y paused en vuelo no abortan el POST: notifican al completar con 200 OK',
      () async {
        final completer = Completer<ReportHttpResponse>();
        httpClient.onOutage = (_) => completer.future;

        vm.openForZone(
          preselectedLocation: const ReportLocationSpec.h3Res8(_testH3Res8),
          estadosBoundaries: _venezuelaBounds(),
        );

        final submitFuture = vm.submit();
        expect(vm.state.isSubmitting, isTrue);

        // Cierre del modal y app a segundo plano con POST en vuelo.
        vm.closeModal();
        vm.onLifecyclePaused();
        expect(vm.state.isOpen, isFalse);
        expect(vm.state.isSubmitting, isTrue);

        completer.complete(
          _successResponse(
            estado: CellStatus.sinLuzConfirmado,
            updatedAt: clock(),
          ),
        );
        final result = await submitFuture;

        expect(result, isA<ReportSubmissionSuccess>());
        expect(vm.state.isSubmitting, isFalse);
        expect(vm.state.pendingNotice, isNotNull);
        expect(vm.state.pendingNotice, contains('sin luz confirmado'));
        expect(notices, contains(vm.state.pendingNotice));
        expect(mapRefreshCount, 1);

        vm.consumePendingNotice();
        expect(vm.state.pendingNotice, isNull);
      },
    );

    test(
      'cierre de modal en vuelo ante fallo de red encola reporte y dispara onQueueChanged y aviso pendiente',
      () async {
        final completer = Completer<ReportHttpResponse>();
        httpClient.onOutage = (_) => completer.future;

        vm.openForZone(
          preselectedLocation: const ReportLocationSpec.h3Res8(_testH3Res8),
          estadosBoundaries: _venezuelaBounds(),
        );

        final submitFuture = vm.submit();
        vm.closeModal();
        vm.onLifecyclePaused();

        completer.complete(
          const ReportHttpRetryableFailure(
            kind: ReportRetryableErrorKind.network,
            userMessage: ReportErrorMessages.genericRetryableErrorMessage,
          ),
        );
        final result = await submitFuture;

        expect(result, isA<ReportSubmissionQueued>());
        expect(queueChangedCount, 1);
        expect(repository.getItemsSnapshot(), hasLength(1));
        expect(vm.state.pendingNotice, isNotNull);
        expect(notices, contains(vm.state.pendingNotice));
      },
    );

    test(
      'restablecimiento: cambiar pestaña no auto-envía y estimado con coma/punto y slider funcionan',
      () {
        vm.openForZone(
          preselectedLocation: const ReportLocationSpec.h3Res8(_testH3Res8),
          estadosBoundaries: _venezuelaBounds(),
        );

        vm.setEstimatedHoursText('2,5');
        expect(vm.state.draft.estimatedHoursValue, 2.5);
        expect(vm.state.fieldErrors, isEmpty);

        vm.setEstimatedHoursText('2.3');
        expect(vm.state.draft.estimatedHoursValue, isNull);
        expect(
          vm.state.fieldErrors.containsKey(ReportField.tiempoEstimadoHoras),
          isTrue,
        );

        vm.setEstimatedHoursSlider(4.5);
        expect(vm.state.draft.estimatedHoursValue, 4.5);
        expect(vm.state.fieldErrors, isEmpty);

        vm.setKind(ReportKind.restablecimiento);
        expect(vm.state.draft.kind, ReportKind.restablecimiento);
        expect(httpClient.restorationCalls, 0);
        expect(httpClient.outageCalls, 0);
      },
    );

    test('toString de ReportFormState no expone coordenadas exactas', () {
      vm.openFromFloatingButton(
        estadosBoundaries: _venezuelaBounds(),
        initialCenter: _caracasPoint,
      );
      vm.startManualPinPicker(_caracasPoint);
      final dump = vm.state.toString();
      expect(dump, isNot(contains('10.4806')));
      expect(dump, isNot(contains('-66.9036')));
    });

    test('dispose cancela GPS pendiente y evita notifyListeners posterior', () async {
      final gpsCompleter = Completer<LocationOutcome>();
      locationService.onRequestCurrent = () => gpsCompleter.future;

      vm.openFromFloatingButton(
        estadosBoundaries: _venezuelaBounds(),
      );
      final gpsFuture = vm.requestGpsLocation();
      vm.dispose();

      gpsCompleter.complete(const LocationOutcome.success(point: _caracasPoint));
      await gpsFuture;

      // Reemplazamos vm por uno nuevo para que tearDown no falle por doble dispose.
      vm = ReportFormViewModel(
        reportRepository: repository,
        locationService: locationService,
        clock: clock.call,
      );
    });
  });

  group('OfflineQueueViewModel', () {
    late _MutableClock clock;
    late _FakeDeviceIdStore deviceIdStore;
    late DeviceIdService deviceIdService;
    late InMemoryFileStore fileStore;
    late OfflineReportQueueStore queueStore;
    late _FakeH3CellIndexer h3Indexer;
    late _FakeReportHttpClient httpClient;
    late _FakeConnectivityMonitor connectivityMonitor;
    late ReportRepository repository;
    late OfflineQueueViewModel queueVm;

    setUp(() {
      clock = _MutableClock(DateTime.utc(2026, 12, 19, 15, 0));
      deviceIdStore = _FakeDeviceIdStore();
      deviceIdService = DeviceIdService(store: deviceIdStore);
      fileStore = InMemoryFileStore();
      queueStore = OfflineReportQueueStore(store: fileStore);
      h3Indexer = _FakeH3CellIndexer();
      httpClient = _FakeReportHttpClient(
        onOutage: (_) async => _successResponse(updatedAt: clock()),
        onRestoration: (_) async => _successResponse(
          estado: CellStatus.conLuz,
          updatedAt: clock(),
        ),
      );
      connectivityMonitor = _FakeConnectivityMonitor(initialOnline: false);

      late OfflineQueueViewModel createdVm;
      repository = ReportRepository(
        deviceIdService: deviceIdService,
        httpClient: httpClient,
        queueStore: queueStore,
        h3CellIndexer: h3Indexer,
        clock: clock.call,
        onNotice: (message) {
          createdVm.pushNotice(message);
        },
      );

      createdVm = OfflineQueueViewModel(
        reportRepository: repository,
        connectivityMonitor: connectivityMonitor,
        clock: clock.call,
      );
      queueVm = createdVm;
    });

    tearDown(() {
      queueVm.dispose();
      connectivityMonitor.dispose();
    });

    Future<void> seedQueuedOutage({
      String id = 'item_1',
      QueuedReportStatus status = QueuedReportStatus.waiting,
      DateTime? horaDeclaradaUtc,
      DateTime? savedAtUtc,
      int retryCount = 0,
      DateTime? nextAttemptAt,
    }) async {
      final hora = horaDeclaradaUtc ?? clock().subtract(const Duration(minutes: 10));
      final saved = savedAtUtc ?? hora;
      await queueStore.save(
        OfflineQueueState(
          items: [
            QueuedReportItem(
              id: id,
              kind: ReportKind.caida,
              h3Index: _testH3Res8,
              horaDeclaradaIso: formatIso8601Vet(hora),
              savedAt: saved,
              retryCount: retryCount,
              nextAttemptAt: nextAttemptAt,
              status: status,
              cooldownKey: 'h3:$_testH3Res8',
            ),
          ],
        ),
      );
    }

    test(
      'initialize carga pendientes sin drenar offline y drena automáticamente al reconectar (false -> true)',
      () async {
        await seedQueuedOutage();

        await queueVm.initialize();
        expect(queueVm.state.isOnline, isFalse);
        expect(queueVm.state.pendingCount, 1);
        expect(httpClient.outageCalls, 0);

        // Transición offline -> online.
        connectivityMonitor.emitOnline(true);
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);

        expect(httpClient.outageCalls, 1);
        expect(queueVm.state.pendingCount, 0);
        expect(queueVm.state.isOnline, isTrue);
        expect(queueVm.state.isDraining, isFalse);
      },
    );

    test(
      'initialize drena automáticamente cuando inicia online con pendientes',
      () async {
        final onlineMonitor = _FakeConnectivityMonitor(initialOnline: true);
        final localRepo = ReportRepository(
          deviceIdService: deviceIdService,
          httpClient: httpClient,
          queueStore: queueStore,
          h3CellIndexer: h3Indexer,
          clock: clock.call,
        );
        final localVm = OfflineQueueViewModel(
          reportRepository: localRepo,
          connectivityMonitor: onlineMonitor,
          clock: clock.call,
        );
        addTearDown(() {
          localVm.dispose();
          onlineMonitor.dispose();
        });

        await seedQueuedOutage(id: 'online_seed');
        await localVm.initialize();

        expect(httpClient.outageCalls, 1);
        expect(localVm.state.pendingCount, 0);
      },
    );

    test(
      'onLifecycleResumed drena cuando está online y respeta nextAttemptAt',
      () async {
        await seedQueuedOutage(
          id: 'backoff_item',
          status: QueuedReportStatus.waitingRetry,
          retryCount: 1,
          nextAttemptAt: clock().add(const Duration(seconds: 30)),
        );
        await queueVm.initialize();

        connectivityMonitor.emitOnline(true);
        await Future<void>.delayed(Duration.zero);
        expect(httpClient.outageCalls, 0);

        // Avanzar pasado nextAttemptAt y reanudar.
        clock.advance(const Duration(seconds: 35));
        await queueVm.onLifecycleResumed();

        expect(httpClient.outageCalls, 1);
        expect(queueVm.state.pendingCount, 0);
      },
    );

    test(
      'retryItem omite backoff manual y mantiene pausedByAttempts si falla temporalmente',
      () async {
        httpClient.onOutage = (_) async => const ReportHttpRetryableFailure(
          kind: ReportRetryableErrorKind.serverError,
          statusCode: 503,
          userMessage: ReportErrorMessages.genericRetryableErrorMessage,
        );

        await seedQueuedOutage(
          id: 'paused_item',
          status: QueuedReportStatus.pausedByAttempts,
          retryCount: 10,
        );
        await queueVm.initialize();

        final result = await queueVm.retryItem('paused_item');
        expect(result, isA<ReportSubmissionQueued>());
        expect(httpClient.outageCalls, 1);
        expect(queueVm.state.items.single.status, QueuedReportStatus.pausedByAttempts);
      },
    );

    test(
      'cancelItem elimina un ítem en estado sending sin re-encolar al responder fallo',
      () async {
        final completer = Completer<ReportHttpResponse>();
        httpClient.onOutage = (_) => completer.future;

        await seedQueuedOutage(id: 'inflight_item');
        await queueVm.initialize();

        final drainFuture = queueVm.retryItem('inflight_item');
        await Future<void>.delayed(Duration.zero);
        expect(queueVm.state.items.single.status, QueuedReportStatus.sending);
        expect(
          repository.getItemsSnapshot().single.status,
          QueuedReportStatus.sending,
        );
        expect(httpClient.outageCalls, 1);

        final cancelled = await queueVm.cancelItem('inflight_item');
        expect(cancelled, isTrue);
        expect(queueVm.state.pendingCount, 0);

        completer.complete(
          const ReportHttpRetryableFailure(
            kind: ReportRetryableErrorKind.network,
            userMessage: ReportErrorMessages.genericRetryableErrorMessage,
          ),
        );
        await drainFuture;

        expect(queueVm.state.pendingCount, 0);
        expect(repository.getItemsSnapshot(), isEmpty);
      },
    );

    test(
      'purgeExpiredOnOpen depura ítems expirados y consumeNotice limpia lastNotice',
      () async {
        await seedQueuedOutage(
          id: 'expired_item',
          horaDeclaradaUtc: clock().subtract(const Duration(hours: 13)),
        );
        await queueVm.initialize();

        // El load inicial ya depuró y emitió aviso discreto.
        expect(queueVm.state.pendingCount, 0);
        expect(queueVm.state.lastNotice, isNotNull);

        queueVm.consumeNotice();
        expect(queueVm.state.lastNotice, isNull);

        // Volvemos a consultar purgeExpiredOnOpen.
        final discarded = await queueVm.purgeExpiredOnOpen();
        expect(discarded, isEmpty);
      },
    );

    test(
      'dispose cancela suscripciones de conectividad sin errores',
      () async {
        await queueVm.initialize();
        expect(connectivityMonitor.hasListeners, isTrue);

        queueVm.dispose();
        expect(connectivityMonitor.hasListeners, isFalse);

        // Emitir eventos tras dispose no debe lanzar errores.
        connectivityMonitor.emitOnline(true);
        await Future<void>.delayed(Duration.zero);
        expect(httpClient.outageCalls, 0);

        // Reemplazar queueVm para que tearDown no doble-disposed el original.
        queueVm = OfflineQueueViewModel(
          reportRepository: repository,
          connectivityMonitor: connectivityMonitor,
          clock: clock.call,
        );
      },
    );
  });
}
