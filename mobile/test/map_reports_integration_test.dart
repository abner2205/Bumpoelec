import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/device/device_id_service.dart';
import 'package:bumpoelec_mobile/core/location/location_service.dart';
import 'package:bumpoelec_mobile/core/network/connectivity_monitor.dart';
import 'package:bumpoelec_mobile/core/network/map_http_client.dart';
import 'package:bumpoelec_mobile/core/network/report_http_client.dart';
import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/data/admin_boundaries_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/infrastructure_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/map_state_repository.dart';
import 'package:bumpoelec_mobile/features/map/domain/h3_boundary_service.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/domain/touch_hit_resolver.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_screen.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_view_model.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_attribution_bar.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_canvas_adapter.dart';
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
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const String _validH3Res8 = '8861e61433fffff';
const String _validH3Res7 = '8761e6143ffffff';
const GeoPoint _caracasCenter = GeoPoint(lat: 10.48, lng: -66.90);
const GeoPoint _bogotaOutside = GeoPoint(lat: 4.71, lng: -74.07);

class _FakeAssetBundle extends CachingAssetBundle {
  _FakeAssetBundle(this.assets);

  final Map<String, Uint8List> assets;

  @override
  Future<ByteData> load(String key) async {
    final bytes = assets[key];
    if (bytes == null) {
      throw FlutterError('Asset no encontrado: $key');
    }
    return ByteData.sublistView(bytes);
  }
}

class _FakeH3BoundaryService implements H3BoundaryService {
  const _FakeH3BoundaryService();

  @override
  Future<Map<String, List<GeoPoint>>> buildBoundaries(
    Iterable<String> h3Indexes,
  ) async {
    return {
      for (final idx in h3Indexes)
        idx: const [
          GeoPoint(lat: 10.47, lng: -66.91),
          GeoPoint(lat: 10.47, lng: -66.89),
          GeoPoint(lat: 10.49, lng: -66.89),
          GeoPoint(lat: 10.49, lng: -66.91),
          GeoPoint(lat: 10.47, lng: -66.91),
        ],
    };
  }
}

class _FakeH3CellIndexer implements H3CellIndexer {
  int calls = 0;

  @override
  Future<String?> latLngToRes8Index(GeoPoint point) async {
    calls++;
    return _validH3Res8;
  }
}

class _FakeLocationService implements LocationService {
  _FakeLocationService({
    LocationOutcome? currentOutcome,
  }) : currentOutcome =
           currentOutcome ??
           const LocationOutcome.success(point: _caracasCenter);

  LocationOutcome currentOutcome;
  int currentLocationCalls = 0;

  @override
  Future<bool> hasDeclinedInitialPrompt() async => true;

  @override
  Future<LocationOutcome> requestInitialLocation() async =>
      const LocationOutcome.failure(LocationOutcomeStatus.permissionDenied);

  @override
  Future<LocationOutcome> requestCurrentLocation() async {
    currentLocationCalls++;
    return currentOutcome;
  }

  @override
  Future<bool> openLocationSettings() async => true;

  @override
  Future<bool> openAppSettings() async => true;
}

class _FakeConnectivityMonitor implements ConnectivityMonitor {
  _FakeConnectivityMonitor({bool initialOnline = true})
    : _online = initialOnline;

  final StreamController<bool> _controller = StreamController<bool>.broadcast();
  bool _online;

  @override
  Stream<bool> get onConnectivityChanged => _controller.stream;

  @override
  Future<bool> isOnline() async => _online;

  void setOnline(bool value) {
    _online = value;
    if (!_controller.isClosed) {
      _controller.add(value);
    }
  }

  @override
  void dispose() {
    unawaited(_controller.close());
  }
}

class _FakeMapCanvasDelegate implements MapCanvasDelegate {
  @override
  Future<void> configureTileCacheQuota(int maxBytes) async {}

  @override
  Future<void> applyLayers(MapCanvasLayerData layers) async {}

  @override
  Future<void> executeCameraCommand(CameraCommand command) async {}

  @override
  void dispose() {}
}

class _IntegrationHarness {
  _IntegrationHarness({
    required this.now,
    Future<http.Response> Function(http.Request request)? onMapHttp,
    Future<http.Response> Function(http.Request request)? onReportHttp,
    bool initialOnline = true,
    Map<String, Uint8List>? extraAssets,
  }) {
    const config = AppConfig(apiBaseUrl: 'https://api.bumpoelec.test');
    this.config = config;

    final assets = <String, Uint8List>{
      'assets/boundaries/estados.geojson.gz': _encodeEstadosGeoJson(),
      ...?extraAssets,
    };
    mapHttpClient = MapHttpClient(
      httpClient: MockClient((request) async {
        mapRequests.add(request);
        if (onMapHttp != null) {
          return onMapHttp(request);
        }
        return http.Response(
          jsonEncode({
            'level': 'estado',
            'generado_at': now.toUtc().toIso8601String(),
            'items': <Object?>[],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

    final mapCache = LocalMapCache(store: InMemoryFileStore());
    locationService = _FakeLocationService();
    mapViewModel = MapViewModel(
      config: config,
      adminBoundariesRepository: AdminBoundariesRepository(
        bundle: _FakeAssetBundle(assets),
      ),
      mapStateRepository: MapStateRepository(
        config: config,
        httpClient: mapHttpClient,
        cache: mapCache,
        clock: () => now,
      ),
      infrastructureRepository: InfrastructureRepository(
        config: config,
        httpClient: mapHttpClient,
        cache: mapCache,
        clock: () => now,
      ),
      h3BoundaryService: const _FakeH3BoundaryService(),
      locationService: locationService,
      clock: () => now,
    );

    queueRawStore = InMemoryFileStore();
    queueStore = OfflineReportQueueStore(store: queueRawStore);
    connectivityMonitor = _FakeConnectivityMonitor(initialOnline: initialOnline);
    deviceIdService = DeviceIdService(store: InMemoryDeviceIdStore());
    h3Indexer = _FakeH3CellIndexer();

    reportHttpClient = ReportHttpClient(
      baseUrl: config.apiBaseUrl,
      clock: () => now,
      httpClient: MockClient((request) async {
        reportRequests.add(request);
        if (onReportHttp != null) {
          return onReportHttp(request);
        }
        return http.Response(
          jsonEncode({
            'h3_index': _validH3Res8,
            'h3_res7': _validH3Res7,
            'estado': 'sin_luz_probable',
            'solo_historico': false,
            'ultima_actualizacion': now.toUtc().toIso8601String(),
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

    reportRepository = ReportRepository(
      deviceIdService: deviceIdService,
      httpClient: reportHttpClient,
      queueStore: queueStore,
      h3CellIndexer: h3Indexer,
      clock: () => now,
      onMapRefreshNeeded: () => mapViewModel.refreshAfterReport(),
      onNotice: (message) {
        queueViewModel.pushNotice(message);
      },
    );

    queueViewModel = OfflineQueueViewModel(
      reportRepository: reportRepository,
      connectivityMonitor: connectivityMonitor,
      clock: () => now,
    );

    formViewModel = ReportFormViewModel(
      reportRepository: reportRepository,
      locationService: locationService,
      clock: () => now,
      onQueueChanged: () => queueViewModel.notifyQueueChanged(),
    );
  }

  DateTime now;
  late final AppConfig config;
  late final MapHttpClient mapHttpClient;
  late final _FakeLocationService locationService;
  late final MapViewModel mapViewModel;
  late final InMemoryFileStore queueRawStore;
  late final OfflineReportQueueStore queueStore;
  late final _FakeConnectivityMonitor connectivityMonitor;
  late final DeviceIdService deviceIdService;
  late final _FakeH3CellIndexer h3Indexer;
  late final ReportHttpClient reportHttpClient;
  late final ReportRepository reportRepository;
  late final OfflineQueueViewModel queueViewModel;
  late final ReportFormViewModel formViewModel;

  final List<http.Request> mapRequests = <http.Request>[];
  final List<http.Request> reportRequests = <http.Request>[];
  MapCanvasCallbacks? capturedCallbacks;

  Widget buildApp() {
    return MaterialApp(
      theme: BumpoelecTheme.light(),
      darkTheme: BumpoelecTheme.dark(),
      home: MapScreen(
        viewModel: mapViewModel,
        reportFormViewModel: formViewModel,
        offlineQueueViewModel: queueViewModel,
        clock: () => now,
        mapCanvasDelegateFactory: _FakeMapCanvasDelegate.new,
        mapCanvasBuilder: (context, layers, callbacks, delegate) {
          capturedCallbacks = callbacks;
          return const SizedBox.expand(key: Key('fake-map-canvas'));
        },
      ),
    );
  }

  Future<void> pumpAndSettleReal(WidgetTester tester) async {
    await tester.pump();
    await tester.runAsync(() async {
      var guard = 0;
      while ((mapViewModel.state.isLoadingMap ||
              queueViewModel.state.isDraining) &&
          guard < 200) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        guard++;
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    });
    await tester.pumpAndSettle();
  }

  void dispose() {
    formViewModel.dispose();
    queueViewModel.dispose();
    mapViewModel.dispose();
    reportHttpClient.dispose();
    connectivityMonitor.dispose();
    mapHttpClient.dispose();
  }
}

Uint8List _encodeEstadosGeoJson() {
  final payload = {
    'type': 'FeatureCollection',
    'features': [
      {
        'type': 'Feature',
        'properties': {'pcode': 'VE01', 'nombre': 'Distrito Capital'},
        'geometry': {
          'type': 'Polygon',
          'coordinates': [
            [
              [-67.30, 10.20],
              [-66.40, 10.20],
              [-66.40, 10.75],
              [-67.30, 10.75],
              [-67.30, 10.20],
            ],
          ],
        },
      },
    ],
  };
  return Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(payload))));
}

Uint8List _encodeParroquiasGeoJson() {
  final payload = {
    'type': 'FeatureCollection',
    'features': [
      {
        'type': 'Feature',
        'properties': {'pcode': 'VE010101', 'nombre': 'El Recreo'},
        'geometry': {
          'type': 'Polygon',
          'coordinates': [
            [
              [-67.30, 10.20],
              [-66.40, 10.20],
              [-66.40, 10.75],
              [-67.30, 10.75],
              [-67.30, 10.20],
            ],
          ],
        },
      },
    ],
  };
  return Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(payload))));
}

void _assertNoOverlap(WidgetTester tester, Finder a, Finder b) {
  final rectA = tester.getRect(a);
  final rectB = tester.getRect(b);
  expect(
    rectA.overlaps(rectB),
    isFalse,
    reason: 'Se detectó solapamiento entre $rectA y $rectB',
  );
}

void main() {
  group('MapViewModel.refreshAfterReport + getters', () {
    test(
      'refreshAfterReport omite throttling de 2 s y aplica coalescing',
      () async {
        final gate = Completer<void>();
        var postReportHttpCall = 0;
        var holdNext = false;

        final harness = _IntegrationHarness(
          now: DateTime.utc(2026, 12, 19, 16, 0),
          onMapHttp: (request) async {
            if (holdNext && postReportHttpCall == 0) {
              postReportHttpCall++;
              await gate.future;
            }
            return http.Response(
              jsonEncode({
                'level': 'estado',
                'generado_at': '2026-12-19T16:00:00Z',
                'items': <Object?>[],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        );
        addTearDown(harness.dispose);

        await harness.mapViewModel.initialize();
        expect(harness.mapViewModel.estadosBoundaries, isNotEmpty);
        expect(harness.mapRequests.length, 1);

        // Dispara manualRefresh (activa cooldown de 2 s).
        await harness.mapViewModel.manualRefresh();
        final afterFirstManual = harness.mapRequests.length;
        expect(afterFirstManual, 2);

        // Segundo manualRefresh inmediato es bloqueado por cooldown de 2 s.
        await harness.mapViewModel.manualRefresh();
        expect(harness.mapRequests.length, afterFirstManual);

        // Ahora 3 llamadas simultáneas a refreshAfterReport() omiten los 2 s
        // y coalescen en exactamente 2 peticiones secuenciales (1 + 1 adicional).
        holdNext = true;
        final f1 = harness.mapViewModel.refreshAfterReport();
        final f2 = harness.mapViewModel.refreshAfterReport();
        final f3 = harness.mapViewModel.refreshAfterReport();

        await Future<void>.delayed(Duration.zero);
        expect(harness.mapRequests.length, afterFirstManual + 1);

        gate.complete();
        await Future.wait([f1, f2, f3]);

        expect(harness.mapRequests.length, afterFirstManual + 2);
      },
    );

    test('estadosBoundaries y lastViewport se conservan en memoria', () async {
      final harness = _IntegrationHarness(
        now: DateTime.utc(2026, 12, 19, 16, 0),
      );
      addTearDown(harness.dispose);

      await harness.mapViewModel.initialize();
      expect(harness.mapViewModel.estadosBoundaries.length, 1);
      expect(
        harness.mapViewModel.lastViewport.center,
        MapViewModel.venezuelaNationalCenter,
      );

      const newViewport = CameraViewportSnapshot(
        zoom: 14.0,
        center: _caracasCenter,
      );
      harness.mapViewModel.onCameraIdle(newViewport);
      expect(harness.mapViewModel.lastViewport.center, _caracasCenter);
      expect(harness.mapViewModel.lastViewport.zoom, 14.0);
    });
  });

  group('MapScreen responsive layout (FAB + PendingReportsBadge)', () {
    for (final viewport in const [
      (name: 'vertical 390x844', size: Size(390, 844)),
      (name: 'horizontal 844x390', size: Size(844, 390)),
      (name: 'pantalla dividida 420x480', size: Size(420, 480)),
    ]) {
      testWidgets(
        'FAB Reportar y PendingReportsBadge no tapan atribución ni desbordan en ${viewport.name}',
        (tester) async {
          tester.view.physicalSize = viewport.size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          final harness = _IntegrationHarness(
            now: DateTime.utc(2026, 12, 19, 16, 0),
            initialOnline: false,
            onReportHttp: (request) async {
              throw const SocketException('Sin conexión');
            },
          );
          addTearDown(harness.dispose);

          // Pre-encolar 1 reporte para que el badge sea visible desde el arranque.
          await tester.runAsync(() async {
            await harness.reportRepository.submitReport(
              const OutageFormDraft(
                kind: ReportKind.caida,
                location: ReportLocationSpec.parroquia(
                  parroquiaId: 101,
                  parroquiaNombre: 'El Recreo',
                ),
              ),
            );
          });
          harness.queueViewModel.notifyQueueChanged();

          await tester.pumpWidget(harness.buildApp());
          await harness.pumpAndSettleReal(tester);

          expect(tester.takeException(), isNull);
          expect(find.byKey(const Key('report-fab')), findsOneWidget);
          expect(find.byType(PendingReportsBadge), findsOneWidget);
          expect(find.text('1 pendiente'), findsOneWidget);
          expect(find.byType(MapAttributionBar), findsOneWidget);

          _assertNoOverlap(
            tester,
            find.byKey(const Key('report-fab')),
            find.byType(MapAttributionBar),
          );
          _assertNoOverlap(
            tester,
            find.byKey(const Key('pending-reports-badge')),
            find.byType(MapAttributionBar),
          );
          _assertNoOverlap(
            tester,
            find.byKey(const Key('report-fab')),
            find.byKey(const Key('pending-reports-badge')),
          );

          // También verificar con bottom sheet de inspección abierto.
          harness.capturedCallbacks?.onTap(
            const MapCanvasTapEvent(
              tapGeo: _caracasCenter,
              screenPoint: ScreenPoint(x: 100, y: 100),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          _assertNoOverlap(
            tester,
            find.byKey(const Key('report-fab')),
            find.byType(MapAttributionBar),
          );
          _assertNoOverlap(
            tester,
            find.byKey(const Key('pending-reports-badge')),
            find.byType(MapAttributionBar),
          );
          if (find.byKey(const Key('map-detail-bottom-sheet')).evaluate().isNotEmpty) {
            _assertNoOverlap(
              tester,
              find.byKey(const Key('report-fab')),
              find.byKey(const Key('map-detail-bottom-sheet')),
            );
          }
        },
      );
    }
  });

  group('Puntos de entrada, anti-apilamiento y pin manual', () {
    testWidgets(
      'Reportar en esta zona (h3_res8 y parroquia) cierra bottom sheet y evita apilar modales',
      (tester) async {
        tester.view.physicalSize = const Size(420, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final harness = _IntegrationHarness(
          now: DateTime.utc(2026, 12, 19, 16, 0),
          extraAssets: {
            'assets/boundaries/parroquias.geojson.gz':
                _encodeParroquiasGeoJson(),
          },
          onMapHttp: (request) async {
            final level = request.url.queryParameters['level'];
            if (level == 'h3_res8') {
              return http.Response(
                jsonEncode({
                  'level': 'h3_res8',
                  'generado_at': '2026-12-19T16:00:00Z',
                  'items': [
                    {
                      'id': _validH3Res8,
                      'h3_res7': _validH3Res7,
                      'parroquia_id': 101,
                      'municipio_id': 10,
                      'estado_id': 1,
                      'estado': 'sin_luz_confirmado',
                      'ultima_actualizacion': '2026-12-19T15:50:00Z',
                      'reportes_episodio_count': 4,
                      'tiempo_estimado_muestras': 0,
                    },
                  ],
                }),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            if (level == 'parroquia') {
              return http.Response(
                jsonEncode({
                  'level': 'parroquia',
                  'generado_at': '2026-12-19T16:00:00Z',
                  'items': [
                    {
                      'id': 101,
                      'pcode': 'VE010101',
                      'nombre': 'El Recreo',
                      'estado': 'con_luz',
                      'conteos': {
                        'sin_luz_confirmado': 0,
                        'sin_luz_probable': 0,
                        'con_luz': 3,
                        'celdas_con_datos': 3,
                      },
                      'porcentaje_afectacion': 0.0,
                      'ultima_actualizacion': '2026-12-19T15:50:00Z',
                    },
                  ],
                }),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            return http.Response(
              jsonEncode({
                'level': 'estado',
                'generado_at': '2026-12-19T16:00:00Z',
                'items': <Object?>[],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        // Abrir modal desde FAB con doble toque rápido (no debe apilar).
        await tester.tap(find.byKey(const Key('report-fab')));
        await tester.tap(
          find.byKey(const Key('report-fab')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        expect(find.byType(ReportModalSheet), findsOneWidget);

        // Cerrar modal.
        await tester.tap(find.byKey(const Key('report-modal-close-button')));
        await tester.pumpAndSettle();
        expect(find.byType(ReportModalSheet), findsNothing);

        // Caso h3_res8: navegar a zoom h3_res8, tocar celda y pulsar "Reportar en esta zona".
        harness.mapViewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 14.5,
            center: _caracasCenter,
            rawBounds: GeoBounds(
              minLng: -66.95,
              minLat: 10.45,
              maxLng: -66.85,
              maxLat: 10.52,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await harness.pumpAndSettleReal(tester);

        harness.capturedCallbacks?.onTap(
          const MapCanvasTapEvent(
            tapGeo: _caracasCenter,
            screenPoint: ScreenPoint(x: 100, y: 100),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Reportar en esta zona'), findsOneWidget);

        await tester.tap(find.text('Reportar en esta zona'));
        await tester.pumpAndSettle();
        expect(harness.mapViewModel.state.selection, isNull);
        expect(find.byType(ReportModalSheet), findsOneWidget);
        expect(find.textContaining(_validH3Res8), findsOneWidget);

        await tester.tap(find.byKey(const Key('report-modal-close-button')));
        await tester.pumpAndSettle();

        // Caso parroquia: navegar a zoom parroquia, tocar parroquia y pulsar "Reportar en esta zona".
        harness.mapViewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 10.5,
            center: _caracasCenter,
            rawBounds: GeoBounds(
              minLng: -67.30,
              minLat: 10.20,
              maxLng: -66.40,
              maxLat: 10.75,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await harness.pumpAndSettleReal(tester);

        harness.capturedCallbacks?.onTap(
          const MapCanvasTapEvent(
            tapGeo: _caracasCenter,
            screenPoint: ScreenPoint(x: 100, y: 100),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Reportar en esta zona'), findsOneWidget);

        await tester.tap(find.text('Reportar en esta zona'));
        await tester.pumpAndSettle();
        expect(harness.mapViewModel.state.selection, isNull);
        expect(find.byType(ReportModalSheet), findsOneWidget);
        expect(find.text('El Recreo'), findsOneWidget);
      },
    );

    testWidgets(
      'Flujo completo de pin manual en MapScreen preserva borrador y valida Venezuela',
      (tester) async {
        tester.view.physicalSize = const Size(420, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final harness = _IntegrationHarness(
          now: DateTime.utc(2026, 12, 19, 16, 0),
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        // Abrir formulario desde FAB.
        await tester.tap(find.byKey(const Key('report-fab')));
        await tester.pumpAndSettle();

        // Llenar borrador: franja Noche + tiempo estimado 2,5.
        await tester.ensureVisible(
          find.byKey(const Key('report-franja-noche')),
        );
        await tester.tap(find.byKey(const Key('report-franja-noche')));
        await tester.enterText(
          find.byKey(const Key('report-estimated-hours-input')),
          '2,5',
        );
        await tester.pumpAndSettle();

        // Activar modo pin manual.
        await tester.ensureVisible(
          find.byKey(const Key('report-move-pin-button')),
        );
        await tester.tap(find.byKey(const Key('report-move-pin-button')));
        await tester.pumpAndSettle();

        expect(find.byType(ManualPinPickerOverlay), findsOneWidget);
        expect(find.byType(ReportModalSheet), findsNothing);
        expect(find.byKey(const Key('report-fab')), findsNothing);
        expect(find.byType(MapAttributionBar), findsOneWidget);

        // Mover cámara fuera de Venezuela -> deshabilita confirmar.
        harness.capturedCallbacks?.onCameraIdle(
          const CameraViewportSnapshot(zoom: 12, center: _bogotaOutside),
        );
        await tester.pumpAndSettle();
        expect(find.text('Fuera de Venezuela'), findsOneWidget);
        final confirmDisabled = tester.widget<FilledButton>(
          find.byKey(const Key('manual-pin-confirm-button')),
        );
        expect(confirmDisabled.onPressed, isNull);

        // Mover cámara dentro de Venezuela -> habilita confirmar.
        harness.capturedCallbacks?.onCameraIdle(
          const CameraViewportSnapshot(zoom: 14, center: _caracasCenter),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('Ubicación válida dentro de Venezuela'),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('manual-pin-confirm-button')));
        await tester.pumpAndSettle();

        // Regresa al modal preservando borrador completo.
        expect(find.byType(ManualPinPickerOverlay), findsNothing);
        expect(find.byType(ReportModalSheet), findsOneWidget);
        expect(find.text('Pin seleccionado en el mapa'), findsOneWidget);
        expect(harness.formViewModel.state.draft.franjaHabitual, FranjaHabitual.noche);
        expect(harness.formViewModel.state.draft.estimatedHoursText, '2,5');
      },
    );
  });

  group('Envío, solo_historico, cola offline y ciclo de vida', () {
    testWidgets(
      'Envío 200 OK solo_historico cierra modal, muestra SnackBar exacto y refresca mapa',
      (tester) async {
        tester.view.physicalSize = const Size(420, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final harness = _IntegrationHarness(
          now: DateTime.utc(2026, 12, 19, 16, 0),
          onReportHttp: (request) async {
            return http.Response(
              jsonEncode({
                'h3_index': _validH3Res8,
                'h3_res7': _validH3Res7,
                'estado': 'con_luz',
                'solo_historico': true,
                'ultima_actualizacion': '2026-12-19T16:00:00Z',
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        final initialMapCalls = harness.mapRequests.length;
        // Forzar manualRefresh para verificar que refreshAfterReport omite el cooldown de 2 s.
        await tester.runAsync(() => harness.mapViewModel.manualRefresh());
        await harness.pumpAndSettleReal(tester);
        final afterManualRefresh = harness.mapRequests.length;
        expect(afterManualRefresh, greaterThan(initialMapCalls));

        harness.formViewModel.openForZone(
          preselectedLocation: const ReportLocationSpec.parroquia(
            parroquiaId: 202,
            parroquiaNombre: 'Chacao',
          ),
          estadosBoundaries: harness.mapViewModel.estadosBoundaries,
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('report-submit-button')));
        await harness.pumpAndSettleReal(tester);

        expect(find.byType(ReportModalSheet), findsNothing);
        expect(
          find.text(ReportErrorMessages.soloHistoricoMessage),
          findsOneWidget,
        );
        expect(harness.mapRequests.length, afterManualRefresh + 1);
      },
    );

    testWidgets(
      'Envío offline encola reporte, aparece badge 1 pendiente y reconexión drena con 1 único refresco',
      (tester) async {
        tester.view.physicalSize = const Size(420, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        var failNetwork = true;
        final harness = _IntegrationHarness(
          now: DateTime.utc(2026, 12, 19, 16, 0),
          initialOnline: false,
          onReportHttp: (request) async {
            if (failNetwork) {
              throw const SocketException('Sin conexión');
            }
            return http.Response(
              jsonEncode({
                'h3_index': _validH3Res8,
                'h3_res7': _validH3Res7,
                'estado': 'sin_luz_probable',
                'solo_historico': false,
                'ultima_actualizacion': '2026-12-19T16:00:00Z',
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);
        expect(find.byKey(const Key('pending-reports-badge')), findsNothing);

        // Encolar reporte por GPS (debe indexarse a H3 en memoria sin guardar lat/lng).
        harness.formViewModel.openFromFloatingButton(
          estadosBoundaries: harness.mapViewModel.estadosBoundaries,
          initialCenter: _caracasCenter,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('report-use-gps-button')));
        await harness.pumpAndSettleReal(tester);
        await tester.tap(find.byKey(const Key('report-submit-button')));
        await harness.pumpAndSettleReal(tester);

        expect(find.byType(ReportModalSheet), findsNothing);
        expect(find.text('1 pendiente'), findsOneWidget);
        expect(harness.h3Indexer.calls, 1);

        final persisted = await harness.queueRawStore.read();
        expect(persisted, isNotNull);
        expect(persisted!, isNot(contains('"lat"')));
        expect(persisted, isNot(contains('"lng"')));

        // Descartar SnackBar temporal antes de pulsar el badge ubicado en la parte inferior.
        ScaffoldMessenger.of(
          tester.element(find.byType(Scaffold)),
        ).clearSnackBars();
        await tester.pumpAndSettle();

        // Pulsar badge abre PendingReportsSheet sin apilar modales.
        await tester.tap(find.byKey(const Key('pending-reports-badge')));
        await harness.pumpAndSettleReal(tester);
        expect(find.byType(PendingReportsSheet), findsOneWidget);
        await tester.tap(find.byKey(const Key('pending-sheet-close-button')));
        await tester.pumpAndSettle();
        expect(find.byType(PendingReportsSheet), findsNothing);

        // Al recuperar conectividad -> drena cola, desaparece badge y 1 único refresco.
        final mapCallsBeforeReconnect = harness.mapRequests.length;
        failNetwork = false;
        harness.connectivityMonitor.setOnline(true);
        await harness.pumpAndSettleReal(tester);

        expect(find.byKey(const Key('pending-reports-badge')), findsNothing);
        expect(harness.queueViewModel.state.pendingCount, 0);
        expect(harness.mapRequests.length, mapCallsBeforeReconnect + 1);
      },
    );

    testWidgets(
      'paused/resumed preserva borrador y drena cola al volver online',
      (tester) async {
        tester.view.physicalSize = const Size(420, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final completer = Completer<http.Response>();
        var firstRequest = true;

        final harness = _IntegrationHarness(
          now: DateTime.utc(2026, 12, 19, 16, 0),
          initialOnline: false,
          onReportHttp: (request) async {
            if (firstRequest) {
              firstRequest = false;
              return completer.future;
            }
            return http.Response(
              jsonEncode({
                'h3_index': _validH3Res8,
                'h3_res7': _validH3Res7,
                'estado': 'sin_luz_probable',
                'solo_historico': false,
                'ultima_actualizacion': '2026-12-19T16:00:00Z',
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        // Abrir formulario y editar borrador; luego pausar/reanudar -> borrador intacto.
        harness.formViewModel.openFromFloatingButton(
          estadosBoundaries: harness.mapViewModel.estadosBoundaries,
          initialCenter: _caracasCenter,
        );
        await tester.pumpAndSettle();
        harness.formViewModel.setFranjaHabitual(FranjaHabitual.tarde);
        harness.formViewModel.setEstimatedHoursText('3.5');
        await tester.pumpAndSettle();

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await harness.pumpAndSettleReal(tester);

        expect(find.byType(ReportModalSheet), findsOneWidget);
        expect(
          harness.formViewModel.state.draft.franjaHabitual,
          FranjaHabitual.tarde,
        );
        expect(harness.formViewModel.state.draft.estimatedHoursText, '3.5');

        // Enviar solicitud en vuelo y pausar antes de que responda.
        harness.formViewModel.setLocation(
          const ReportLocationSpec.parroquia(
            parroquiaId: 303,
            parroquiaNombre: 'Sucre',
          ),
        );
        await tester.pumpAndSettle();
        final submitFuture = harness.formViewModel.submit();
        await tester.pump();

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();

        completer.complete(
          http.Response(
            jsonEncode({
              'h3_index': _validH3Res8,
              'h3_res7': _validH3Res7,
              'estado': 'sin_luz_probable',
              'solo_historico': false,
              'ultima_actualizacion': '2026-12-19T16:00:00Z',
            }),
            200,
            headers: {'content-type': 'application/json'},
          ),
        );
        await tester.runAsync(() => submitFuture);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await harness.pumpAndSettleReal(tester);

        expect(
          find.textContaining('sin luz probable'),
          findsOneWidget,
        );
      },
    );
  });
}
