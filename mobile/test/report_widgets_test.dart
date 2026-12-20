import 'dart:async';
import 'dart:io';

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
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/offline_queue_view_model.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/report_form_view_model.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/widgets/manual_pin_picker_overlay.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/widgets/pending_reports_badge.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/widgets/pending_reports_sheet.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/widgets/report_modal_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const GeoPoint _caracasPoint = GeoPoint(lat: 10.4806, lng: -66.9036);
const GeoPoint _bogotaPoint = GeoPoint(lat: 4.7110, lng: -74.0721);
const String _testH3Res8 = '88664d94b7fffff';
const String _testH3Res7 = '87664d94bffffff';

class _MutableClock {
  _MutableClock(this.nowUtc);

  DateTime nowUtc;

  DateTime call() => nowUtc;
}

class _FakeDeviceIdStore implements DeviceIdStore {
  String? value = 'dev_id_1234567890abcdef1234567890';

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String value) async {
    this.value = value;
  }
}

class _FakeH3CellIndexer implements H3CellIndexer {
  String? result = _testH3Res8;

  @override
  Future<String?> latLngToRes8Index(GeoPoint point) async => result;
}

class _FakeLocationService implements LocationService {
  LocationOutcome currentOutcome = const LocationOutcome.success(
    point: _caracasPoint,
  );
  int openLocationSettingsCalls = 0;
  int openAppSettingsCalls = 0;

  @override
  Future<bool> hasDeclinedInitialPrompt() async => false;

  @override
  Future<LocationOutcome> requestInitialLocation() => requestCurrentLocation();

  @override
  Future<LocationOutcome> requestCurrentLocation() async => currentOutcome;

  @override
  Future<bool> openLocationSettings() async {
    openLocationSettingsCalls++;
    return true;
  }

  @override
  Future<bool> openAppSettings() async {
    openAppSettingsCalls++;
    return true;
  }
}

class _FakeConnectivityMonitor implements ConnectivityMonitor {
  _FakeConnectivityMonitor({bool initialOnline = false})
    : _online = initialOnline;

  final bool _online;
  final StreamController<bool> _controller = StreamController<bool>.broadcast();

  @override
  Stream<bool> get onConnectivityChanged => _controller.stream;

  @override
  Future<bool> isOnline() async => _online;

  @override
  void dispose() {
    _controller.close();
  }
}

class _FakeReportHttpClient extends ReportHttpClient {
  _FakeReportHttpClient({
    required this.onOutage,
    required this.onRestoration,
    required DateTime Function() clock,
  }) : super(
         baseUrl: 'https://api.bumpoelec.test',
         httpClient: MockClient((_) async => http.Response('{}', 500)),
         clock: clock,
       );

  Future<ReportHttpResponse> Function(Map<String, Object?> payload) onOutage;
  Future<ReportHttpResponse> Function(Map<String, Object?> payload)
  onRestoration;

  int outageCalls = 0;
  int restorationCalls = 0;

  @override
  Future<ReportHttpResponse> postOutage(Map<String, Object?> payload) async {
    outageCalls++;
    return onOutage(payload);
  }

  @override
  Future<ReportHttpResponse> postRestoration(
    Map<String, Object?> payload,
  ) async {
    restorationCalls++;
    return onRestoration(payload);
  }
}

class _FailingWriteFileStore implements KeyValueFileStore {
  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String value) async {
    throw const FileSystemException('Disk full');
  }

  @override
  Future<void> clear() async {}
}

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
  CellStatus estado = CellStatus.sinLuzProbable,
  DateTime? updatedAt,
}) {
  return ReportHttpSuccess(
    kind: kind,
    h3Index: _testH3Res8,
    h3Res7: _testH3Res7,
    estado: estado,
    ultimaActualizacion: updatedAt ?? DateTime.utc(2026, 12, 19, 15, 0),
    soloHistorico: false,
  );
}

Widget _wrapWithTheme(
  Widget child, {
  ThemeData? theme,
  Size size = const Size(412, 840),
  EdgeInsets viewInsets = EdgeInsets.zero,
}) {
  return MaterialApp(
    theme: theme ?? BumpoelecTheme.light(),
    home: MediaQuery(
      data: MediaQueryData(size: size, viewInsets: viewInsets),
      child: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: child)),
    ),
  );
}

void main() {
  group('ReportModalSheet', () {
    late _MutableClock clock;
    late _FakeDeviceIdStore deviceIdStore;
    late DeviceIdService deviceIdService;
    late InMemoryFileStore fileStore;
    late OfflineReportQueueStore queueStore;
    late _FakeH3CellIndexer h3Indexer;
    late _FakeReportHttpClient httpClient;
    late _FakeLocationService locationService;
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
        clock: clock.call,
        onOutage: (_) async => _successResponse(updatedAt: clock()),
        onRestoration:
            (_) async => _successResponse(
              kind: ReportKind.restablecimiento,
              estado: CellStatus.conLuz,
              updatedAt: clock(),
            ),
      );
      locationService = _FakeLocationService();
      repository = ReportRepository(
        deviceIdService: deviceIdService,
        httpClient: httpClient,
        queueStore: queueStore,
        h3CellIndexer: h3Indexer,
        clock: clock.call,
        defaultGeoValidator: VenezuelaGeoValidator(
          stateBoundaries: _venezuelaBounds(),
        ),
      );
      vm = ReportFormViewModel(
        reportRepository: repository,
        locationService: locationService,
        clock: clock.call,
      );
    });

    tearDown(() {
      vm.dispose();
    });

    testWidgets(
      'selector Sin luz / Ya volvió la luz cambia pestaña sin auto-enviar y confirma en 1 toque',
      (tester) async {
        vm.openForZone(
          preselectedLocation: const ReportLocationSpec.h3Res8(_testH3Res8),
          estadosBoundaries: _venezuelaBounds(),
        );

        await tester.pumpWidget(
          _wrapWithTheme(
            ReportModalSheet(
              viewModel: vm,
              onStartManualPinPicker: () {},
              clock: clock.call,
            ),
          ),
        );

        expect(find.text('Hora del corte'), findsOneWidget);
        expect(find.text('Reportar corte'), findsOneWidget);

        await tester.tap(find.byKey(const Key('report-kind-restablecimiento-tab')));
        await tester.pump();

        expect(vm.state.draft.kind, ReportKind.restablecimiento);
        expect(httpClient.outageCalls, 0);
        expect(httpClient.restorationCalls, 0);
        expect(find.text('Hora del corte'), findsNothing);
        expect(
          find.text('Se registrará con la hora actual del servidor.'),
          findsOneWidget,
        );
        expect(find.text('Confirmar que volvió la luz'), findsOneWidget);

        await tester.tap(find.byKey(const Key('report-kind-caida-tab')));
        await tester.pump();
        expect(vm.state.draft.kind, ReportKind.caida);
        expect(httpClient.outageCalls, 0);
        expect(httpClient.restorationCalls, 0);

        await tester.tap(find.byKey(const Key('report-kind-restablecimiento-tab')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('report-submit-button')));
        await tester.pumpAndSettle();

        expect(httpClient.restorationCalls, 1);
      },
    );

    testWidgets('chips de franja habitual permiten seleccionar y deseleccionar', (
      tester,
    ) async {
      vm.openFromFloatingButton(estadosBoundaries: _venezuelaBounds());

      await tester.pumpWidget(
        _wrapWithTheme(
          ReportModalSheet(
            viewModel: vm,
            onStartManualPinPicker: () {},
            clock: clock.call,
          ),
        ),
      );

      final mananaChip = find.byKey(const Key('report-franja-manana'));
      await tester.ensureVisible(mananaChip);
      await tester.tap(mananaChip);
      await tester.pump();
      expect(vm.state.draft.franjaHabitual, FranjaHabitual.manana);

      // Tocar el mismo chip lo deselecciona.
      await tester.tap(mananaChip);
      await tester.pump();
      expect(vm.state.draft.franjaHabitual, isNull);

      final irregularChip = find.byKey(const Key('report-franja-irregular'));
      await tester.ensureVisible(irregularChip);
      await tester.tap(irregularChip);
      await tester.pump();
      expect(vm.state.draft.franjaHabitual, FranjaHabitual.irregular);
    });

    testWidgets(
      'tiempo estimado acepta coma y punto, muestra error si es inválido y sincroniza deslizador',
      (tester) async {
        vm.openFromFloatingButton(estadosBoundaries: _venezuelaBounds());

        await tester.pumpWidget(
          _wrapWithTheme(
            ReportModalSheet(
              viewModel: vm,
              onStartManualPinPicker: () {},
              clock: clock.call,
            ),
          ),
        );

        final input = find.byKey(const Key('report-estimated-hours-input'));
        await tester.ensureVisible(input);

        await tester.enterText(input, '2,5');
        await tester.pump();
        expect(vm.state.draft.estimatedHoursValue, 2.5);
        expect(
          find.byKey(const Key('report-estimated-hours-field-error')),
          findsNothing,
        );

        await tester.enterText(input, '3.5');
        await tester.pump();
        expect(vm.state.draft.estimatedHoursValue, 3.5);

        await tester.enterText(input, '2,3');
        await tester.pump();
        expect(vm.state.draft.estimatedHoursValue, isNull);
        expect(
          find.byKey(const Key('report-estimated-hours-field-error')),
          findsOneWidget,
        );
        expect(
          find.text(ReportErrorMessages.invalidEstimatedHoursMessage),
          findsOneWidget,
        );

        final clearBtn = find.byKey(const Key('report-estimated-hours-clear'));
        await tester.ensureVisible(clearBtn);
        await tester.pumpAndSettle();
        await tester.tap(clearBtn);
        await tester.pump();
        expect(vm.state.draft.estimatedHoursText, isEmpty);
        expect(
          find.byKey(const Key('report-estimated-hours-field-error')),
          findsNothing,
        );

        final slider = tester.widget<Slider>(
          find.byKey(const Key('report-estimated-hours-slider')),
        );
        slider.onChanged!(4.5);
        await tester.pump();
        expect(vm.state.draft.estimatedHoursValue, 4.5);
        expect(vm.state.draft.estimatedHoursText, '4,5');
      },
    );

    testWidgets(
      'hora específica VET muestra VetTimeOfDay y aviso de cruce de medianoche',
      (tester) async {
        // 05:30 UTC == 01:30 VET -> elegir 23:00 VET corresponde a la noche anterior.
        clock.nowUtc = DateTime.utc(2026, 12, 19, 5, 30);
        vm.openFromFloatingButton(estadosBoundaries: _venezuelaBounds());

        await tester.pumpWidget(
          _wrapWithTheme(
            ReportModalSheet(
              viewModel: vm,
              onStartManualPinPicker: () {},
              clock: clock.call,
              onPickTime: (_, _) async => const TimeOfDay(hour: 23, minute: 0),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('report-time-specific-chip')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('report-pick-vet-time-button')));
        await tester.pump();

        expect(find.text('23:00 VET'), findsOneWidget);
        expect(
          find.byKey(const Key('report-midnight-crossing-note')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'pantalla pequeña 360x600 y teclado abierto hacen scroll sin overflow',
      (tester) async {
        vm.openFromFloatingButton(estadosBoundaries: _venezuelaBounds());

        await tester.pumpWidget(
          _wrapWithTheme(
            ReportModalSheet(
              viewModel: vm,
              onStartManualPinPicker: () {},
              clock: clock.call,
            ),
            size: const Size(360, 600),
            viewInsets: const EdgeInsets.only(bottom: 240),
          ),
        );

        expect(tester.takeException(), isNull);

        await tester.ensureVisible(
          find.byKey(const Key('report-estimated-hours-input')),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('report-submit-button')), findsOneWidget);
      },
    );

    testWidgets(
      'isSubmitting == true muestra progreso y bloquea todos los controles en vuelo',
      (tester) async {
        final completer = Completer<ReportHttpResponse>();
        httpClient.onOutage = (_) => completer.future;

        vm.openForZone(
          preselectedLocation: const ReportLocationSpec.h3Res8(_testH3Res8),
          estadosBoundaries: _venezuelaBounds(),
        );

        await tester.pumpWidget(
          _wrapWithTheme(
            ReportModalSheet(
              viewModel: vm,
              onStartManualPinPicker: () {},
              clock: clock.call,
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('report-submit-button')));
        await tester.pump();

        expect(vm.state.isSubmitting, isTrue);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('Enviando reporte...'), findsOneWidget);

        // Intentar cambiar pestaña no tiene efecto en vuelo.
        await tester.tap(
          find.byKey(const Key('report-kind-restablecimiento-tab')),
        );
        await tester.pump();
        expect(vm.state.draft.kind, ReportKind.caida);

        // Botones y controles bloqueados.
        final submitBtn = tester.widget<FilledButton>(
          find.byKey(const Key('report-submit-button')),
        );
        expect(submitBtn.onPressed, isNull);

        final gpsBtn = tester.widget<OutlinedButton>(
          find.byKey(const Key('report-use-gps-button')),
        );
        expect(gpsBtn.onPressed, isNull);

        final pinBtn = tester.widget<OutlinedButton>(
          find.byKey(const Key('report-move-pin-button')),
        );
        expect(pinBtn.onPressed, isNull);

        final currentChip = tester.widget<ChoiceChip>(
          find.byKey(const Key('report-time-current-chip')),
        );
        expect(currentChip.onSelected, isNull);

        final franjaChip = tester.widget<ChoiceChip>(
          find.byKey(const Key('report-franja-manana')),
        );
        expect(franjaChip.onSelected, isNull);

        final slider = tester.widget<Slider>(
          find.byKey(const Key('report-estimated-hours-slider')),
        );
        expect(slider.onChanged, isNull);

        final input = tester.widget<TextField>(
          find.byKey(const Key('report-estimated-hours-input')),
        );
        expect(input.enabled, isFalse);

        completer.complete(_successResponse(updatedAt: clock()));
        await tester.pumpAndSettle();
        expect(vm.state.isSubmitting, isFalse);
      },
    );

    testWidgets(
      'muestra etiquetas de ubicación legibles sin coordenadas GPS exactas y permite cambiar desde zona preseleccionada',
      (tester) async {
        vm.openForZone(
          preselectedLocation: const ReportLocationSpec.parroquia(
            parroquiaId: 42,
            parroquiaNombre: 'Chacao',
          ),
          estadosBoundaries: _venezuelaBounds(),
        );

        await tester.pumpWidget(
          _wrapWithTheme(
            ReportModalSheet(
              viewModel: vm,
              onStartManualPinPicker: () {},
              clock: clock.call,
            ),
          ),
        );

        expect(find.text('Chacao'), findsOneWidget);
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const Key('report-use-gps-button')),
              )
              .onPressed,
          isNotNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const Key('report-move-pin-button')),
              )
              .onPressed,
          isNotNull,
        );

        // Cambiar a GPS preciso.
        locationService.currentOutcome = const LocationOutcome.success(
          point: _caracasPoint,
          isApproximate: false,
        );
        await tester.tap(find.byKey(const Key('report-use-gps-button')));
        await tester.pumpAndSettle();
        expect(find.text('Tu ubicación GPS actual'), findsOneWidget);

        // Cambiar a GPS aproximado.
        locationService.currentOutcome = const LocationOutcome.success(
          point: _caracasPoint,
          isApproximate: true,
        );
        await tester.tap(find.byKey(const Key('report-use-gps-button')));
        await tester.pumpAndSettle();
        expect(find.text('Ubicación aproximada (GPS)'), findsOneWidget);

        // Cambiar a pin manual.
        vm.setLocation(const ReportLocationSpec.manualPin(_caracasPoint));
        await tester.pump();
        expect(find.text('Pin seleccionado en el mapa'), findsOneWidget);

        // Cambiar a H3 Res 8.
        vm.setLocation(const ReportLocationSpec.h3Res8(_testH3Res8));
        await tester.pump();
        expect(find.text('Sector H3 · $_testH3Res8'), findsOneWidget);

        // Jamás expone lat/lng exactos en la UI.
        final allTexts = tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data ?? '')
            .join(' ');
        expect(allTexts, isNot(contains('10.4806')));
        expect(allTexts, isNot(contains('-66.9036')));
      },
    );

    testWidgets(
      'errores GPS diferenciados muestran botones de Ajustes según corresponda',
      (tester) async {
        vm.openFromFloatingButton(estadosBoundaries: _venezuelaBounds());

        await tester.pumpWidget(
          _wrapWithTheme(
            ReportModalSheet(
              viewModel: vm,
              onStartManualPinPicker: () {},
              clock: clock.call,
            ),
          ),
        );

        // serviceDisabled -> Abrir Ajustes de Ubicación
        locationService.currentOutcome = const LocationOutcome.failure(
          LocationOutcomeStatus.serviceDisabled,
        );
        await tester.tap(find.byKey(const Key('report-use-gps-button')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('report-open-location-settings-button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('report-open-app-settings-button')),
          findsNothing,
        );
        await tester.tap(
          find.byKey(const Key('report-open-location-settings-button')),
        );
        expect(locationService.openLocationSettingsCalls, 1);

        // permissionDeniedForever -> Abrir Ajustes de la app
        locationService.currentOutcome = const LocationOutcome.failure(
          LocationOutcomeStatus.permissionDeniedForever,
        );
        await tester.tap(find.byKey(const Key('report-use-gps-button')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('report-open-app-settings-button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('report-open-location-settings-button')),
          findsNothing,
        );
        await tester.tap(
          find.byKey(const Key('report-open-app-settings-button')),
        );
        expect(locationService.openAppSettingsCalls, 1);

        // timeout -> sin botón de Ajustes
        locationService.currentOutcome = const LocationOutcome.failure(
          LocationOutcomeStatus.timeout,
        );
        await tester.tap(find.byKey(const Key('report-use-gps-button')));
        await tester.pumpAndSettle();
        expect(find.textContaining('8 segundos'), findsOneWidget);
        expect(
          find.byKey(const Key('report-open-app-settings-button')),
          findsNothing,
        );

        // outsideVenezuela -> sin botón de Ajustes
        locationService.currentOutcome = const LocationOutcome.success(
          point: _bogotaPoint,
        );
        await tester.tap(find.byKey(const Key('report-use-gps-button')));
        await tester.pumpAndSettle();
        expect(
          find.text(ReportErrorMessages.outsideVenezuelaMessage),
          findsOneWidget,
        );
      },
    );
  });

  group('ManualPinPickerOverlay', () {
    testWidgets(
      'habilita/deshabilita Usar esta ubicación según manualPinInsideVenezuela y marcador usa IgnorePointer',
      (tester) async {
        var cancelCount = 0;
        var confirmCount = 0;
        var mapCenterTaps = 0;

        await tester.pumpWidget(
          _wrapWithTheme(
            SizedBox(
              width: 400,
              height: 600,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      key: const Key('underlying-map-area'),
                      onTap: () => mapCenterTaps++,
                      child: const ColoredBox(color: Colors.grey),
                    ),
                  ),
                  ManualPinPickerOverlay(
                    isInsideVenezuela: false,
                    onCancel: () => cancelCount++,
                    onConfirm: () => confirmCount++,
                  ),
                ],
              ),
            ),
          ),
        );

        expect(find.text('Fuera de Venezuela'), findsOneWidget);
        final disabledConfirm = tester.widget<FilledButton>(
          find.byKey(const Key('manual-pin-confirm-button')),
        );
        expect(disabledConfirm.onPressed, isNull);

        // Tocar el centro sobre el marcador debe pasar al mapa subyacente.
        await tester.tap(
          find.byKey(const Key('manual-pin-center-marker')),
          warnIfMissed: false,
        );
        expect(mapCenterTaps, 1);

        await tester.tap(find.byKey(const Key('manual-pin-cancel-button')));
        expect(cancelCount, 1);

        // Dentro de Venezuela.
        await tester.pumpWidget(
          _wrapWithTheme(
            SizedBox(
              width: 400,
              height: 600,
              child: ManualPinPickerOverlay(
                isInsideVenezuela: true,
                onCancel: () => cancelCount++,
                onConfirm: () => confirmCount++,
              ),
            ),
          ),
        );

        expect(
          find.text('Ubicación válida dentro de Venezuela'),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('manual-pin-confirm-button')));
        expect(confirmCount, 1);
      },
    );
  });

  group('PendingReportsBadge y PendingReportsSheet', () {
    late _MutableClock clock;
    late _FakeDeviceIdStore deviceIdStore;
    late DeviceIdService deviceIdService;
    late InMemoryFileStore fileStore;
    late OfflineReportQueueStore queueStore;
    late _FakeH3CellIndexer h3Indexer;
    late _FakeReportHttpClient httpClient;
    late _FakeConnectivityMonitor connectivity;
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
        clock: clock.call,
        onOutage: (_) async => _successResponse(updatedAt: clock()),
        onRestoration:
            (_) async => _successResponse(
              kind: ReportKind.restablecimiento,
              estado: CellStatus.conLuz,
              updatedAt: clock(),
            ),
      );
      connectivity = _FakeConnectivityMonitor(initialOnline: false);
      repository = ReportRepository(
        deviceIdService: deviceIdService,
        httpClient: httpClient,
        queueStore: queueStore,
        h3CellIndexer: h3Indexer,
        clock: clock.call,
      );
      queueVm = OfflineQueueViewModel(
        reportRepository: repository,
        connectivityMonitor: connectivity,
        clock: clock.call,
      );
    });

    tearDown(() {
      queueVm.dispose();
      connectivity.dispose();
    });

    testWidgets('PendingReportsBadge oculto con 0 y visible con 1 o 3', (
      tester,
    ) async {
      var pressed = 0;

      await tester.pumpWidget(
        _wrapWithTheme(
          PendingReportsBadge(pendingCount: 0, onPressed: () => pressed++),
        ),
      );
      expect(find.byKey(const Key('pending-reports-badge')), findsNothing);
      expect(find.byType(SizedBox), findsOneWidget);

      await tester.pumpWidget(
        _wrapWithTheme(
          PendingReportsBadge(pendingCount: 1, onPressed: () => pressed++),
        ),
      );
      expect(find.text('1 pendiente'), findsOneWidget);

      await tester.pumpWidget(
        _wrapWithTheme(
          PendingReportsBadge(pendingCount: 3, onPressed: () => pressed++),
        ),
      );
      expect(find.text('3 pendientes'), findsOneWidget);

      await tester.tap(find.byKey(const Key('pending-reports-badge')));
      expect(pressed, 1);
    });

    testWidgets(
      'PendingReportsSheet muestra los 5 estados exactos, tiempo restante, VET sin GPS y botones Reintentar/Cancelar',
      (tester) async {
        tester.view.physicalSize = const Size(480, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await queueStore.save(
          OfflineQueueState(
            retryUntil: DateTime.utc(2026, 12, 19, 15, 5),
            items: [
              QueuedReportItem(
                id: 'q1',
                kind: ReportKind.caida,
                h3Index: _testH3Res8,
                horaDeclaradaIso: '2026-12-19T14:00:00Z',
                savedAt: DateTime.utc(2026, 12, 19, 14, 5),
                retryCount: 0,
                status: QueuedReportStatus.waiting,
                cooldownKey: 'h3:$_testH3Res8',
              ),
              QueuedReportItem(
                id: 'q2',
                kind: ReportKind.restablecimiento,
                parroquiaId: 77,
                parroquiaNombre: 'El Recreo',
                savedAt: DateTime.utc(2026, 12, 19, 14, 40),
                retryCount: 0,
                status: QueuedReportStatus.waiting,
                cooldownKey: 'parroquia:77',
              ),
              QueuedReportItem(
                id: 'q3',
                kind: ReportKind.caida,
                h3Index: _testH3Res8,
                horaDeclaradaIso: '2026-12-19T13:30:00Z',
                savedAt: DateTime.utc(2026, 12, 19, 13, 35),
                retryCount: 2,
                nextAttemptAt: DateTime.utc(2026, 12, 19, 15, 2),
                status: QueuedReportStatus.waitingRetry,
                cooldownKey: 'h3:$_testH3Res8',
              ),
              QueuedReportItem(
                id: 'q4',
                kind: ReportKind.caida,
                parroquiaId: 88,
                parroquiaNombre: 'La Candelaria',
                horaDeclaradaIso: '2026-12-19T13:00:00Z',
                savedAt: DateTime.utc(2026, 12, 19, 13, 10),
                retryCount: 10,
                status: QueuedReportStatus.pausedByAttempts,
                cooldownKey: 'parroquia:88',
              ),
              QueuedReportItem(
                id: 'q5',
                kind: ReportKind.caida,
                h3Index: _testH3Res8,
                horaDeclaradaIso: '2026-12-19T12:30:00Z',
                savedAt: DateTime.utc(2026, 12, 19, 12, 35),
                retryCount: 1,
                status: QueuedReportStatus.pausedByRateLimit,
                cooldownKey: 'h3:$_testH3Res8',
              ),
            ],
          ),
        );
        await queueVm.initialize();

        await tester.pumpWidget(
          _wrapWithTheme(
            PendingReportsSheet(
              viewModel: queueVm,
              onClose: () {},
              clock: clock.call,
            ),
            size: const Size(480, 1200),
          ),
        );

        // Los estados persistidos + tiempos restantes.
        expect(find.text('en espera'), findsNWidgets(2));
        expect(
          find.text('esperando reintento (error temporal) · en 2 min'),
          findsOneWidget,
        );
        expect(find.text('pausado por intentos'), findsOneWidget);
        expect(
          find.text('pausado por límite de solicitudes · en 5 min'),
          findsOneWidget,
        );

        // Tipos y referencias legibles + horas VET.
        expect(find.text('Corte de luz'), findsWidgets);
        expect(find.text('Restablecimiento'), findsOneWidget);
        expect(find.text('El Recreo'), findsOneWidget);
        expect(find.text('La Candelaria'), findsOneWidget);
        expect(find.text('Sector H3 · $_testH3Res8'), findsWidgets);
        expect(find.text('Hoy 10:00 VET'), findsOneWidget); // 14:00Z -> 10:00 VET
        expect(find.text('Hoy 10:40 VET'), findsOneWidget); // savedAt restab.

        // Con retryUntil global activo, Reintentar está deshabilitado.
        final retryQ1 = tester.widget<OutlinedButton>(
          find.byKey(const Key('pending-retry-q1')),
        );
        expect(retryQ1.onPressed, isNull);

        // Avanzar reloj más allá de retryUntil (15:05Z -> 15:06Z) y poner q2 en
        // estado real 'enviando' mediante retryItem con HTTP pendiente, para
        // comprobar estado 'enviando', Reintentar deshabilitado y Cancelar activo.
        clock.nowUtc = DateTime.utc(2026, 12, 19, 15, 6);
        final sendingCompleter = Completer<ReportHttpResponse>();
        httpClient.onRestoration = (_) => sendingCompleter.future;
        final retryQ2Future = queueVm.retryItem('q2');
        await tester.pump();

        expect(find.text('enviando'), findsOneWidget);
        final retryQ2WhileSending = tester.widget<OutlinedButton>(
          find.byKey(const Key('pending-retry-q2')),
        );
        expect(retryQ2WhileSending.onPressed, isNull);
        final cancelQ2 = tester.widget<TextButton>(
          find.byKey(const Key('pending-cancel-q2')),
        );
        expect(cancelQ2.onPressed, isNotNull);

        await tester.tap(find.byKey(const Key('pending-cancel-q2')));
        await tester.pumpAndSettle();
        expect(queueVm.state.items.any((e) => e.id == 'q2'), isFalse);

        // Completar petición en vuelo cancelada: no re-agrega q2.
        sendingCompleter.complete(
          _successResponse(
            kind: ReportKind.restablecimiento,
            estado: CellStatus.conLuz,
            updatedAt: clock(),
          ),
        );
        await retryQ2Future;
        await tester.pumpAndSettle();
        expect(queueVm.state.items.any((e) => e.id == 'q2'), isFalse);

        // Probar Reintentar manual en q4 (pausado por intentos).
        final retryCompleter = Completer<ReportHttpResponse>();
        httpClient.onOutage = (_) => retryCompleter.future;

        await tester.pumpWidget(
          _wrapWithTheme(
            PendingReportsSheet(
              viewModel: queueVm,
              onClose: () {},
              clock: clock.call,
            ),
            size: const Size(412, 900),
          ),
        );

        final retryQ4Btn = find.byKey(const Key('pending-retry-q4'));
        await tester.ensureVisible(retryQ4Btn);
        expect(tester.widget<OutlinedButton>(retryQ4Btn).onPressed, isNotNull);
        await tester.tap(retryQ4Btn);
        await tester.pump();
        expect(httpClient.outageCalls, 1);

        retryCompleter.complete(_successResponse(updatedAt: clock()));
        await tester.pumpAndSettle();
        expect(queueVm.state.items.any((e) => e.id == 'q4'), isFalse);
      },
    );

    testWidgets(
      'PendingReportsSheet muestra banner discreto cuando persistenceDegraded == true',
      (tester) async {
        final failingStore = OfflineReportQueueStore(
          store: _FailingWriteFileStore(),
        );
        final degradedRepo = ReportRepository(
          deviceIdService: deviceIdService,
          httpClient: httpClient,
          queueStore: failingStore,
          h3CellIndexer: h3Indexer,
          clock: clock.call,
        );
        await degradedRepo.ensureLoaded();
        // Provoca fallo de escritura al encolar un reporte offline.
        httpClient.onOutage =
            (_) async => const ReportHttpRetryableFailure(
              kind: ReportRetryableErrorKind.network,
              userMessage: 'offline',
            );
        await degradedRepo.submitReport(
          const OutageFormDraft(
            location: ReportLocationSpec.h3Res8(_testH3Res8),
          ),
        );

        final degradedVm = OfflineQueueViewModel(
          reportRepository: degradedRepo,
          connectivityMonitor: connectivity,
          clock: clock.call,
        );
        await degradedVm.initialize();

        await tester.pumpWidget(
          _wrapWithTheme(PendingReportsSheet(viewModel: degradedVm)),
        );

        expect(
          find.byKey(const Key('pending-persistence-degraded-banner')),
          findsOneWidget,
        );
        expect(
          find.text(ReportErrorMessages.persistenceFallbackMessage),
          findsOneWidget,
        );

        degradedVm.dispose();
      },
    );
  });

  group('Accesibilidad WCAG AA y Semantics (claro y oscuro)', () {
    test('pares cromáticos usados por los widgets cumplen contraste >= 4.5:1', () {
      for (final theme in [BumpoelecTheme.light(), BumpoelecTheme.dark()]) {
        final scheme = theme.colorScheme;
        final palette = theme.extension<BumpoelecStatusPalette>()!;

        expect(
          BumpoelecTheme.contrastRatio(scheme.onPrimary, scheme.primary),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(
            scheme.onPrimaryContainer,
            scheme.primaryContainer,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(
            scheme.onSecondaryContainer,
            scheme.secondaryContainer,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(
            scheme.onSurface,
            scheme.surfaceContainerHighest,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(scheme.error, scheme.surface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(
            palette.conLuz.badgeFgColor,
            palette.conLuz.badgeBgColor,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(
            palette.sinLuzProbable.badgeFgColor,
            palette.sinLuzProbable.badgeBgColor,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(
            palette.sinLuzConfirmado.badgeFgColor,
            palette.sinLuzConfirmado.badgeBgColor,
          ),
          greaterThanOrEqualTo(4.5),
        );
      }
    });

    testWidgets(
      'todos los widgets exponen etiquetas Semantics en tema claro y oscuro',
      (tester) async {
        final semanticsHandle = tester.ensureSemantics();
        try {
          final clock = _MutableClock(DateTime.utc(2026, 12, 19, 15, 0));
          final deviceIdService = DeviceIdService(store: _FakeDeviceIdStore());
          final queueStore = OfflineReportQueueStore(store: InMemoryFileStore());
          final httpClient = _FakeReportHttpClient(
            clock: clock.call,
            onOutage: (_) async => _successResponse(updatedAt: clock()),
            onRestoration:
                (_) async => _successResponse(
                  kind: ReportKind.restablecimiento,
                  estado: CellStatus.conLuz,
                  updatedAt: clock(),
                ),
          );
          final repo = ReportRepository(
            deviceIdService: deviceIdService,
            httpClient: httpClient,
            queueStore: queueStore,
            h3CellIndexer: _FakeH3CellIndexer(),
            clock: clock.call,
          );
          final formVm = ReportFormViewModel(
            reportRepository: repo,
            locationService: _FakeLocationService(),
            clock: clock.call,
          )..openFromFloatingButton(estadosBoundaries: _venezuelaBounds());

          for (final theme in [BumpoelecTheme.light(), BumpoelecTheme.dark()]) {
            await tester.pumpWidget(
              _wrapWithTheme(
                ReportModalSheet(
                  viewModel: formVm,
                  onStartManualPinPicker: () {},
                  clock: clock.call,
                ),
                theme: theme,
              ),
            );
            expect(tester.takeException(), isNull);
            expect(
              find.bySemanticsLabel(RegExp('Sin luz')),
              findsWidgets,
            );
            expect(
              find.bySemanticsLabel(RegExp('Ya volvió la luz')),
              findsWidgets,
            );
            expect(
              find.bySemanticsLabel(RegExp('Usar mi GPS')),
              findsWidgets,
            );
            expect(
              find.bySemanticsLabel(RegExp('Mover pin en el mapa')),
              findsWidgets,
            );
            expect(
              find.bySemanticsLabel(RegExp('Reportar corte')),
              findsWidgets,
            );

            await tester.pumpWidget(
              _wrapWithTheme(
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    PendingReportsBadge(pendingCount: 2, onPressed: () {}),
                    Expanded(
                      child: ManualPinPickerOverlay(
                        isInsideVenezuela: true,
                        onCancel: () {},
                        onConfirm: () {},
                      ),
                    ),
                  ],
                ),
                theme: theme,
              ),
            );
            expect(tester.takeException(), isNull);
            expect(
              find.bySemanticsLabel(RegExp('2 pendientes')),
              findsWidgets,
            );
            expect(
              find.bySemanticsLabel(RegExp('Usar esta ubicación')),
              findsWidgets,
            );
          }

          formVm.dispose();
        } finally {
          semanticsHandle.dispose();
        }
      },
    );
  });
}
