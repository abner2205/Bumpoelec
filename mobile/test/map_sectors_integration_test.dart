import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/device/device_id_service.dart';
import 'package:bumpoelec_mobile/core/location/location_service.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_controller.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_models.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_ports.dart';
import 'package:bumpoelec_mobile/core/network/connectivity_monitor.dart';
import 'package:bumpoelec_mobile/core/network/map_http_client.dart';
import 'package:bumpoelec_mobile/core/network/report_http_client.dart';
import 'package:bumpoelec_mobile/core/network/sectors_http_client.dart';
import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/data/admin_boundaries_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/infrastructure_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/map_state_repository.dart';
import 'package:bumpoelec_mobile/features/map/domain/h3_boundary_service.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/domain/zoom_level_resolver.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_screen.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_view_model.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_attribution_bar.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_canvas_adapter.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_controls_overlay.dart';
import 'package:bumpoelec_mobile/features/reports/data/offline_report_queue_store.dart';
import 'package:bumpoelec_mobile/features/reports/data/report_repository.dart';
import 'package:bumpoelec_mobile/features/reports/domain/h3_cell_indexer.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/offline_queue_view_model.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/report_form_view_model.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/widgets/pending_reports_sheet.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/widgets/report_modal_sheet.dart';
import 'package:bumpoelec_mobile/features/sectors/data/sectors_local_cache.dart';
import 'package:bumpoelec_mobile/features/sectors/data/sectors_repository.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart';
import 'package:bumpoelec_mobile/features/sectors/presentation/sectors_view_model.dart';
import 'package:bumpoelec_mobile/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const String _validH3Res8 = '8861e61433fffff';
const String _validH3Res7 = '8761e6143ffffff';
const String _validAdUnitId = 'ca-app-pub-1234567890123456/1234567890';
const GeoPoint _caracasPoint = GeoPoint(lat: 10.48, lng: -66.90);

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
  ) async => const <String, List<GeoPoint>>{};
}

class _FakeH3CellIndexer implements H3CellIndexer {
  @override
  Future<String?> latLngToRes8Index(GeoPoint point) async => _validH3Res8;
}

class _FakeLocationService implements LocationService {
  @override
  Future<bool> hasDeclinedInitialPrompt() async => true;

  @override
  Future<LocationOutcome> requestInitialLocation() async =>
      const LocationOutcome.failure(LocationOutcomeStatus.permissionDenied);

  @override
  Future<LocationOutcome> requestCurrentLocation() async =>
      const LocationOutcome.success(point: _caracasPoint);

  @override
  Future<bool> openLocationSettings() async => true;

  @override
  Future<bool> openAppSettings() async => true;
}

class _FakeConnectivityMonitor implements ConnectivityMonitor {
  _FakeConnectivityMonitor({bool initialOnline = true})
    : _online = initialOnline;

  final StreamController<bool> _controller = StreamController<bool>.broadcast();
  final bool _online;

  @override
  Future<bool> isOnline() async => _online;

  @override
  Stream<bool> get onConnectivityChanged => _controller.stream;

  @override
  void dispose() {
    unawaited(_controller.close());
  }
}

class _FakeMapCanvasDelegate implements MapCanvasDelegate {
  final List<CameraCommand> executedCommands = <CameraCommand>[];

  @override
  Future<void> configureTileCacheQuota(int maxBytes) async {}

  @override
  Future<void> applyLayers(MapCanvasLayerData layers) async {}

  @override
  Future<void> executeCameraCommand(CameraCommand command) async {
    executedCommands.add(command);
  }

  @override
  void dispose() {}
}

class _SpyEntitlementStore implements EntitlementStore {
  int loadCalls = 0;
  int saveCalls = 0;
  int clearCalls = 0;
  EntitlementState state = const EntitlementState();

  @override
  Future<EntitlementState> load() async {
    loadCalls++;
    return state;
  }

  @override
  Future<bool> save(EntitlementState next) async {
    saveCalls++;
    state = next;
    return true;
  }

  @override
  Future<void> clear() async {
    clearCalls++;
    state = const EntitlementState();
  }
}

class _SpyConsentClient implements ConsentClient {
  int calls = 0;

  @override
  Future<ConsentStatus> resolveConsent({required Duration timeout}) async {
    calls++;
    return ConsentStatus.obtained;
  }
}

class _SpyAppOpenAdClient implements AppOpenAdClient {
  int loadCalls = 0;
  int showCalls = 0;
  int disposeCalls = 0;
  bool loaded = false;

  @override
  bool get isAdLoaded => loaded;

  @override
  Future<bool> loadAd({required String adUnitId}) async {
    loadCalls++;
    loaded = true;
    return true;
  }

  @override
  Future<bool> showAd() async {
    showCalls++;
    return true;
  }

  @override
  void disposeAd() {
    disposeCalls++;
    loaded = false;
  }
}

class _SpyBillingClient implements BillingClient {
  final StreamController<BillingPurchaseUpdate> _controller =
      StreamController<BillingPurchaseUpdate>.broadcast();
  int storeAvailableCalls = 0;
  int queryProductCalls = 0;
  int buyCalls = 0;
  int restoreCalls = 0;
  int reconcileCalls = 0;

  @override
  Stream<BillingPurchaseUpdate> get purchaseUpdates => _controller.stream;

  @override
  Future<bool> isStoreAvailable() async {
    storeAvailableCalls++;
    return true;
  }

  @override
  Future<PurchaseProductInfo?> queryProduct(String productId) async {
    queryProductCalls++;
    return PurchaseProductInfo(
      productId: productId,
      formattedPrice: r'$1,99',
      title: 'Quitar anuncios',
      isAvailable: true,
    );
  }

  @override
  Future<BillingPurchaseStatus> buyNonConsumable(String productId) async {
    buyCalls++;
    return BillingPurchaseStatus.purchased;
  }

  @override
  Future<BillingPurchaseStatus> restorePurchases(String productId) async {
    restoreCalls++;
    return BillingPurchaseStatus.restored;
  }

  @override
  Future<bool> completePurchase(BillingPurchaseUpdate purchase) async => true;

  @override
  Future<ReconciliationResult> reconcileEntitlement(String productId) async {
    reconcileCalls++;
    return ReconciliationResult.inconclusiveOfflineOrError;
  }

  @override
  void dispose() {
    unawaited(_controller.close());
  }
}

Uint8List _encodeEstadosGeoJson() {
  return Uint8List.fromList(
    gzip.encode(
      utf8.encode(
        jsonEncode({
          'type': 'FeatureCollection',
          'features': [
            {
              'type': 'Feature',
              'properties': {'pcode': 'VE01', 'nombre': 'Distrito Capital'},
              'geometry': {
                'type': 'Polygon',
                'coordinates': [
                  [
                    [-67.2, 10.3],
                    [-66.7, 10.3],
                    [-66.7, 10.7],
                    [-67.2, 10.7],
                    [-67.2, 10.3],
                  ],
                ],
              },
            },
          ],
        }),
      ),
    ),
  );
}

class _TestHarness {
  _TestHarness({
    required this.now,
    bool monetizationEnabled = false,
    bool initialOnline = true,
    Future<http.Response> Function(http.Request request)? onMapHttp,
    Future<http.Response> Function(http.Request request)? onSectorsHttp,
  }) {
    config = AppConfig(
      apiBaseUrl: 'https://api.bumpoelec.test',
      monetizationEnabled: monetizationEnabled,
      adMobAppOpenAdUnitId: monetizationEnabled ? _validAdUnitId : '',
    );

    mapHttpClient = MapHttpClient(
      httpClient: MockClient((request) async {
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

    mapCache = LocalMapCache(store: InMemoryFileStore());
    mapViewModel = MapViewModel(
      config: config,
      adminBoundariesRepository: AdminBoundariesRepository(
        bundle: _FakeAssetBundle({
          'assets/boundaries/estados.geojson.gz': _encodeEstadosGeoJson(),
        }),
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
      locationService: _FakeLocationService(),
      clock: () => now,
    );

    sectorsHttpClient = SectorsHttpClient(
      baseUrl: config.apiBaseUrl,
      httpClient: MockClient((request) async {
        if (onSectorsHttp != null) {
          return onSectorsHttp(request);
        }
        return http.Response(
          jsonEncode({'items': <Object?>[]}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    sectorsLocalCache = SectorsLocalCache(
      store: InMemoryFileStore(),
      clock: () => now,
    );
    sectorsRepository = SectorsRepository(
      httpClient: sectorsHttpClient,
      localCache: sectorsLocalCache,
      clock: () => now,
    );
    sectorsViewModel = SectorsViewModel(
      repository: sectorsRepository,
      timerFactory: (duration, callback) => Timer(Duration.zero, callback),
      clock: () => now,
    );

    queueStore = OfflineReportQueueStore(store: InMemoryFileStore());
    connectivityMonitor = _FakeConnectivityMonitor(
      initialOnline: initialOnline,
    );
    reportHttpClient = ReportHttpClient(
      baseUrl: config.apiBaseUrl,
      clock: () => now,
      httpClient: MockClient((request) async {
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
      deviceIdService: DeviceIdService(store: InMemoryDeviceIdStore()),
      httpClient: reportHttpClient,
      queueStore: queueStore,
      h3CellIndexer: _FakeH3CellIndexer(),
      clock: () => now,
    );
    reportFormViewModel = ReportFormViewModel(
      reportRepository: reportRepository,
      locationService: _FakeLocationService(),
      clock: () => now,
    );
    offlineQueueViewModel = OfflineQueueViewModel(
      reportRepository: reportRepository,
      connectivityMonitor: connectivityMonitor,
      clock: () => now,
    );

    entitlementStore = _SpyEntitlementStore();
    consentClient = _SpyConsentClient();
    appOpenAdClient = _SpyAppOpenAdClient();
    billingClient = _SpyBillingClient();
    monetizationController = MonetizationController(
      config: config,
      entitlementStore: entitlementStore,
      consentClient: consentClient,
      appOpenAdClient: appOpenAdClient,
      billingClient: billingClient,
      clock: () => now,
    );
    canvasDelegate = _FakeMapCanvasDelegate();
  }

  final DateTime now;
  late final AppConfig config;
  late final MapHttpClient mapHttpClient;
  late final LocalMapCache mapCache;
  late final MapViewModel mapViewModel;
  late final SectorsHttpClient sectorsHttpClient;
  late final SectorsLocalCache sectorsLocalCache;
  late final SectorsRepository sectorsRepository;
  late final SectorsViewModel sectorsViewModel;
  late final OfflineReportQueueStore queueStore;
  late final _FakeConnectivityMonitor connectivityMonitor;
  late final ReportHttpClient reportHttpClient;
  late final ReportRepository reportRepository;
  late final ReportFormViewModel reportFormViewModel;
  late final OfflineQueueViewModel offlineQueueViewModel;
  late final _SpyEntitlementStore entitlementStore;
  late final _SpyConsentClient consentClient;
  late final _SpyAppOpenAdClient appOpenAdClient;
  late final _SpyBillingClient billingClient;
  late final MonetizationController monetizationController;
  late final _FakeMapCanvasDelegate canvasDelegate;

  Future<void> pumpAndSettleReal(WidgetTester tester) async {
    await tester.pump();
    await tester.runAsync(() async {
      var guard = 0;
      while (mapViewModel.state.isLoadingMap && guard < 200) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        guard++;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pumpAndSettle();
  }

  Widget buildApp({
    Size? viewportSize,
    bool includeMonetization = true,
    bool initializeOnMount = true,
  }) {
    final screen = MapScreen(
      viewModel: mapViewModel,
      reportFormViewModel: reportFormViewModel,
      offlineQueueViewModel: offlineQueueViewModel,
      sectorsViewModel: sectorsViewModel,
      monetizationController:
          includeMonetization ? monetizationController : null,
      initializeOnMount: initializeOnMount,
      clock: () => now,
      mapCanvasDelegateFactory: () => canvasDelegate,
      mapCanvasBuilder: (context, layers, callbacks, delegate) =>
          const SizedBox.expand(key: Key('fake-map-canvas')),
    );
    return MaterialApp(
      theme: BumpoelecTheme.light(),
      darkTheme: BumpoelecTheme.dark(),
      home: screen,
    );
  }

  void dispose() {
    monetizationController.dispose();
    sectorsViewModel.dispose();
    reportFormViewModel.dispose();
    offlineQueueViewModel.dispose();
    mapViewModel.dispose();
    sectorsHttpClient.dispose();
    reportHttpClient.dispose();
    connectivityMonitor.dispose();
    mapHttpClient.dispose();
  }
}

http.Response _jsonResponse(Object payload) {
  return http.Response(
    jsonEncode(payload),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

Map<String, Object?> _defaultCatalogEstado({
  int id = 1,
  String nombre = 'Distrito Capital',
  double lat = 10.48,
  double lng = -66.90,
}) => {
  'id': id,
  'pcode': 'VE01',
  'nombre': nombre,
  'centroide': {'lat': lat, 'lng': lng},
  'h3_index': _validH3Res8,
  'estado': 'sin_luz_probable',
  'conteos': {
    'sin_luz_confirmado': 1,
    'sin_luz_probable': 2,
    'con_luz': 3,
    'celdas_con_datos': 6,
  },
  'porcentaje_afectacion': 50.0,
  'ultima_actualizacion': '2026-12-20T03:00:00Z',
};

Map<String, Object?> _defaultSearchItem({
  required String nivel,
  required int id,
  required String nombre,
  String? tipoLugar,
  bool? esPoligono,
  int? estadoId,
  String? estadoNombre,
  int? municipioId,
  String? municipioNombre,
  int? parroquiaId,
  String? parroquiaNombre,
  double lat = 10.49,
  double lng = -66.88,
  String estado = 'sin_luz_confirmado',
  int celdasConDatos = 4,
  String? ultimaActualizacion = '2026-12-20T03:30:00Z',
}) => {
  'nivel': nivel,
  'id': id,
  'nombre': nombre,
  'tipo_lugar': ?tipoLugar,
  'es_poligono': ?esPoligono,
  'estado_id': ?estadoId,
  'estado_nombre': ?estadoNombre,
  'municipio_id': ?municipioId,
  'municipio_nombre': ?municipioNombre,
  'parroquia_id': ?parroquiaId,
  'parroquia_nombre': ?parroquiaNombre,
  'centroide': {'lat': lat, 'lng': lng},
  'h3_index': _validH3Res8,
  'estado': estado,
  'conteos': {
    'sin_luz_confirmado': celdasConDatos > 0 ? 2 : 0,
    'sin_luz_probable': celdasConDatos > 0 ? 1 : 0,
    'con_luz': celdasConDatos > 0 ? 1 : 0,
    'celdas_con_datos': celdasConDatos,
  },
  'porcentaje_afectacion': celdasConDatos > 0 ? 75.0 : 0.0,
  'ultima_actualizacion': ?ultimaActualizacion,
};

void main() {
  final fixedNow = DateTime.utc(2026, 12, 20, 4, 0);

  group('Dominio y MapCanvasAdapter — SearchTerritorySelection', () {
    test('constantes de zoom alineadas con ZoomLevelResolver', () {
      const resolver = ZoomLevelResolver();
      expect(MapViewModel.zoomForEstadoFocus, 6.2);
      expect(MapViewModel.zoomForMunicipioFocus, 8.5);
      expect(MapViewModel.zoomForReportParroquia, 10.2);
      expect(MapViewModel.zoomForReportH3Res8, 14.0);

      expect(
        resolver.resolveLevel(MapViewModel.zoomForEstadoFocus),
        MapLevel.estado,
      );
      expect(
        resolver.resolveLevel(MapViewModel.zoomForMunicipioFocus),
        MapLevel.municipio,
      );
      expect(
        resolver.resolveLevel(MapViewModel.zoomForReportParroquia),
        MapLevel.parroquia,
      );
      expect(
        resolver.resolveLevel(MapViewModel.zoomForReportH3Res8),
        MapLevel.h3Res8,
      );
    });

    test(
      'buildSelectionGeoJson renderiza Point para SearchTerritorySelection sin pcode y omite centroide inválido',
      () {
        final palette = BumpoelecTheme.statusPalette(Brightness.light);
        const validSelection = SearchTerritorySelection(
          nivel: SearchResultLevel.sector,
          id: 42,
          nombre: 'Chacaíto',
          tipoLugar: 'suburb',
          esPoligono: false,
          parroquiaId: 10,
          parroquiaNombre: 'El Recreo',
          municipioId: 2,
          municipioNombre: 'Libertador',
          estadoId: 1,
          estadoNombre: 'Distrito Capital',
          estado: CellStatus.sinLuzConfirmado,
          conteos: AggregatedCounts(
            sinLuzConfirmado: 2,
            sinLuzProbable: 0,
            conLuz: 1,
            celdasConDatos: 3,
          ),
          porcentajeAfectacion: 66.7,
          focusPoint: GeoPoint(lat: 10.491, lng: -66.869),
        );

        final validGeoJson = buildSelectionGeoJson(
          selection: validSelection,
          adminBoundaries: null,
          h3Polygons: const {},
          palette: palette,
        );
        final features = validGeoJson['features']! as List<Object?>;
        expect(features, hasLength(1));
        final feature = features.first! as Map<Object?, Object?>;
        final geometry = feature['geometry']! as Map<Object?, Object?>;
        final props = feature['properties']! as Map<Object?, Object?>;
        expect(geometry['type'], 'Point');
        expect(geometry['coordinates'], [-66.869, 10.491]);
        expect(props['selectionKind'], 'search_territory');
        expect(props['nivel'], 'sector');
        expect(props['id'], 42);

        const invalidSelection = SearchTerritorySelection(
          nivel: SearchResultLevel.sector,
          id: 43,
          nombre: 'Sin centroide',
          estado: CellStatus.sinDatos,
          conteos: AggregatedCounts.zero,
          porcentajeAfectacion: 0,
          focusPoint: GeoPoint(lat: double.nan, lng: -66.8),
        );
        final invalidGeoJson = buildSelectionGeoJson(
          selection: invalidSelection,
          adminBoundaries: null,
          h3Polygons: const {},
          palette: palette,
        );
        expect(invalidGeoJson['features'], isEmpty);
      },
    );

    test(
      'evaluateCanReportDirectly prohíbe estado/municipio y solo permite sector/parroquia con id > 0',
      () {
        SearchTerritorySelection buildSelection(
          SearchResultLevel nivel,
          int id,
        ) {
          return SearchTerritorySelection(
            nivel: nivel,
            id: id,
            nombre: 'Zona $id',
            estado: CellStatus.sinLuzProbable,
            conteos: AggregatedCounts.zero,
            porcentajeAfectacion: 0,
          );
        }

        expect(
          MapViewModel.evaluateCanReportDirectly(
            buildSelection(SearchResultLevel.estado, 1),
          ),
          isFalse,
        );
        expect(
          MapViewModel.evaluateCanReportDirectly(
            buildSelection(SearchResultLevel.municipio, 2),
          ),
          isFalse,
        );
        expect(
          MapViewModel.evaluateCanReportDirectly(
            buildSelection(SearchResultLevel.parroquia, 0),
          ),
          isFalse,
        );
        expect(
          MapViewModel.evaluateCanReportDirectly(
            buildSelection(SearchResultLevel.parroquia, 10),
          ),
          isTrue,
        );
        expect(
          MapViewModel.evaluateCanReportDirectly(
            buildSelection(SearchResultLevel.sector, 0),
          ),
          isFalse,
        );
        expect(
          MapViewModel.evaluateCanReportDirectly(
            buildSelection(SearchResultLevel.sector, 20),
          ),
          isTrue,
        );
      },
    );
  });

  group('Integración MapScreen + SectorsSearchSheet + MapDetailBottomSheet', () {
    testWidgets(
      'seleccionar estado, municipio, parroquia y sector aplica zooms exactos, subtítulo sin repetición y acciones correctas',
      (tester) async {
        final harness = _TestHarness(
          now: fixedNow,
          onSectorsHttp: (request) async {
            if (request.url.path == '/api/v1/sectors/search') {
              return _jsonResponse({
                'page': 1,
                'limit': 20,
                'total': 4,
                'items': [
                  _defaultSearchItem(
                    nivel: 'estado',
                    id: 1,
                    nombre: 'Miranda',
                    estadoId: 1,
                    estadoNombre: 'Miranda',
                    lat: 10.25,
                    lng: -66.50,
                  ),
                  _defaultSearchItem(
                    nivel: 'municipio',
                    id: 2,
                    nombre: 'Chacao',
                    estadoId: 1,
                    estadoNombre: 'Miranda',
                    lat: 10.495,
                    lng: -66.853,
                  ),
                  _defaultSearchItem(
                    nivel: 'parroquia',
                    id: 3,
                    nombre: 'El Recreo',
                    estadoId: 2,
                    estadoNombre: 'Distrito Capital',
                    municipioId: 20,
                    municipioNombre: 'Libertador',
                    lat: 10.493,
                    lng: -66.875,
                  ),
                  _defaultSearchItem(
                    nivel: 'sector',
                    id: 4,
                    nombre: 'Chacaíto',
                    tipoLugar: 'suburb',
                    esPoligono: false,
                    estadoId: 2,
                    estadoNombre: 'Distrito Capital',
                    municipioId: 20,
                    municipioNombre: 'Libertador',
                    parroquiaId: 3,
                    parroquiaNombre: 'El Recreo',
                    lat: 10.491,
                    lng: -66.869,
                  ),
                ],
              });
            }
            return _jsonResponse({'items': <Object?>[]});
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        Future<void> searchAndPick(String level, int id) async {
          await tester.tap(find.byKey(const Key('open-search-button')));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const Key('sectors-search-input')),
            'chac',
          );
          await tester.pump(const Duration(milliseconds: 50));
          await tester.pumpAndSettle();
          final tile = find.byKey(Key('search-result-tile-$level-$id'));
          final scrollable = find
              .descendant(
                of: find.byKey(const Key('sectors-sheet-scroll-view')),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.scrollUntilVisible(
            tile,
            180,
            scrollable: scrollable,
          );
          await tester.ensureVisible(tile);
          await tester.tap(tile);
          await tester.pumpAndSettle();
        }

        // 1. Estado -> zoom 6.2, sin repetir estado_nombre, "Acercar para reportar".
        await searchAndPick('estado', 1);
        expect(find.byKey(const Key('sectors-search-sheet')), findsNothing);
        expect(find.byKey(const Key('map-detail-bottom-sheet')), findsOneWidget);
        expect(harness.canvasDelegate.executedCommands.last.zoom, 6.2);
        expect(find.text('Estado'), findsOneWidget);
        expect(find.text('Estado · Miranda'), findsNothing);
        expect(find.byKey(const Key('zoom-to-report-button')), findsOneWidget);
        expect(find.byKey(const Key('report-zone-button')), findsNothing);
        expect(find.text('Afectación: 75%'), findsOneWidget);

        // "Acercar para reportar" emite zoom 10.2 sin abrir ReportModalSheet.
        await tester.tap(find.byKey(const Key('zoom-to-report-button')));
        await tester.pumpAndSettle();
        expect(harness.canvasDelegate.executedCommands.last.zoom, 10.2);
        expect(find.byType(ReportModalSheet), findsNothing);

        // 2. Municipio -> zoom 8.5, subtítulo "Municipio · Miranda", "Acercar para reportar".
        await searchAndPick('municipio', 2);
        expect(harness.canvasDelegate.executedCommands.last.zoom, 8.5);
        expect(find.text('Municipio · Miranda'), findsOneWidget);
        expect(find.byKey(const Key('zoom-to-report-button')), findsOneWidget);
        expect(find.byKey(const Key('report-zone-button')), findsNothing);

        // 3. Parroquia -> zoom 10.2, "Reportar en esta zona" usa parroquia_id=3.
        await searchAndPick('parroquia', 3);
        expect(harness.canvasDelegate.executedCommands.last.zoom, 10.2);
        expect(
          find.text('Parroquia · Libertador · Distrito Capital'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('report-zone-button')), findsOneWidget);
        await tester.tap(find.byKey(const Key('report-zone-button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('map-detail-bottom-sheet')), findsNothing);
        expect(find.byType(ReportModalSheet), findsOneWidget);
        expect(
          harness.reportFormViewModel.state.draft.location?.mode,
          LocationSelectionMode.parroquia,
        );
        expect(
          harness.reportFormViewModel.state.draft.location?.parroquiaId,
          3,
        );
        expect(
          harness.reportFormViewModel.state.draft.location?.h3Index,
          isNull,
        );
        // Cerrar ReportModalSheet antes de seleccionar sector.
        await tester.tap(find.byKey(const Key('report-modal-close-button')));
        await tester.pumpAndSettle();

        // 4. Sector -> zoom 14.0, "Reportar en esta zona" usa sector_id=4 (jamás h3_index).
        await searchAndPick('sector', 4);
        expect(harness.canvasDelegate.executedCommands.last.zoom, 14.0);
        expect(
          find.text(
            'Sector · suburb · El Recreo · Libertador · Distrito Capital',
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('report-zone-button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('map-detail-bottom-sheet')), findsNothing);
        expect(find.byType(ReportModalSheet), findsOneWidget);
        expect(
          harness.reportFormViewModel.state.draft.location?.mode,
          LocationSelectionMode.sector,
        );
        expect(
          harness.reportFormViewModel.state.draft.location?.sectorId,
          4,
        );
        expect(
          harness.reportFormViewModel.state.draft.location?.h3Index,
          isNull,
        );
      },
    );

    testWidgets(
      'centroide inválido cierra el buscador, abre ficha sin mover cámara y muestra aviso discreto',
      (tester) async {
        final harness = _TestHarness(
          now: fixedNow,
          onSectorsHttp: (request) async {
            if (request.url.path == '/api/v1/sectors/search') {
              return _jsonResponse({
                'page': 1,
                'limit': 20,
                'total': 1,
                'items': [
                  _defaultSearchItem(
                    nivel: 'sector',
                    id: 99,
                    nombre: 'Sector Inválido',
                    tipoLugar: 'suburb',
                    esPoligono: false,
                    estadoId: 1,
                    estadoNombre: 'Distrito Capital',
                    municipioId: 2,
                    municipioNombre: 'Libertador',
                    parroquiaId: 3,
                    parroquiaNombre: 'El Recreo',
                    lat: 999.0,
                    lng: -66.9,
                    celdasConDatos: 0,
                    ultimaActualizacion: null,
                  ),
                ],
              });
            }
            return _jsonResponse({'items': <Object?>[]});
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        final commandsBefore = harness.canvasDelegate.executedCommands.length;

        await tester.tap(find.byKey(const Key('open-search-button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('sectors-search-input')),
          'inv',
        );
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();

        final tile = find.byKey(const Key('search-result-tile-sector-99'));
        expect(tile, findsOneWidget);
        await tester.ensureVisible(tile);
        await tester.tap(tile);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('sectors-search-sheet')), findsNothing);
        expect(find.byKey(const Key('map-detail-bottom-sheet')), findsOneWidget);
        expect(
          harness.canvasDelegate.executedCommands.length,
          commandsBefore,
        );
        expect(
          find.text(MapViewModel.invalidSearchCentroidNotice),
          findsOneWidget,
        );
        expect(find.text('Sin datos'), findsOneWidget);
      },
    );

    testWidgets(
      'estado vacío de parroquia (RF-04.4) cierra buscador ordenadamente y abre ReportModalSheet con parroquia_id',
      (tester) async {
        final harness = _TestHarness(
          now: fixedNow,
          onSectorsHttp: (request) async {
            return switch (request.url.path) {
              '/api/v1/territories/estados' => _jsonResponse({
                'items': [_defaultCatalogEstado()],
              }),
              '/api/v1/territories/estados/1/municipios' => _jsonResponse({
                'items': [
                  {
                    'id': 10,
                    'pcode': 'VE0101',
                    'estado_id': 1,
                    'nombre': 'Libertador',
                    'centroide': {'lat': 10.48, 'lng': -66.90},
                    'h3_index': _validH3Res8,
                    'estado': 'sin_datos',
                    'conteos': {
                      'sin_luz_confirmado': 0,
                      'sin_luz_probable': 0,
                      'con_luz': 0,
                      'celdas_con_datos': 0,
                    },
                    'porcentaje_afectacion': 0.0,
                  },
                ],
              }),
              '/api/v1/territories/municipios/10/parroquias' => _jsonResponse({
                'items': [
                  {
                    'id': 100,
                    'pcode': 'VE010101',
                    'municipio_id': 10,
                    'estado_id': 1,
                    'nombre': 'La Candelaria',
                    'centroide': {'lat': 10.50, 'lng': -66.90},
                    'h3_index': _validH3Res8,
                    'estado': 'sin_datos',
                    'conteos': {
                      'sin_luz_confirmado': 0,
                      'sin_luz_probable': 0,
                      'con_luz': 0,
                      'celdas_con_datos': 0,
                    },
                    'porcentaje_afectacion': 0.0,
                  },
                ],
              }),
              '/api/v1/territories/parroquias/100/sectores' => _jsonResponse({
                'items': <Object?>[],
              }),
              _ => _jsonResponse({'items': <Object?>[]}),
            };
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        await tester.tap(find.byKey(const Key('open-search-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('sectors-mode-browse-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('browse-tile-estado-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('browse-tile-municipio-10')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('browse-tile-parroquia-100')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('sectors-empty-parroquia-state')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('sectors-empty-parroquia-report-button')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('sectors-search-sheet')), findsNothing);
        expect(find.byKey(const Key('map-detail-bottom-sheet')), findsNothing);
        expect(find.byType(ReportModalSheet), findsOneWidget);
        expect(
          harness.reportFormViewModel.state.draft.location?.mode,
          LocationSelectionMode.parroquia,
        );
        expect(
          harness.reportFormViewModel.state.draft.location?.parroquiaId,
          100,
        );
        expect(
          harness.reportFormViewModel.state.draft.location?.parroquiaNombre,
          'La Candelaria',
        );
      },
    );

    testWidgets(
      'tocar recent_territory en modo offline por offlineQueueViewModel cierra buscador, encuadra cámara y muestra aviso offline con antigüedad',
      (tester) async {
        final harness = _TestHarness(now: fixedNow, initialOnline: false);
        addTearDown(harness.dispose);

        const targetCenter = GeoPoint(lat: 10.491, lng: -66.869);
        await harness.sectorsLocalCache.addRecentTerritory(
          RecentTerritoryEntry(
            nivel: SearchResultLevel.sector,
            id: 401,
            nombre: 'Chacaíto',
            tipoLugar: 'suburb',
            parroquiaId: 3,
            parroquiaNombre: 'El Recreo',
            municipioId: 20,
            municipioNombre: 'Libertador',
            estadoId: 2,
            estadoNombre: 'Distrito Capital',
            centroide: targetCenter,
            usedAt: fixedNow.subtract(const Duration(minutes: 20)),
          ),
        );

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        expect(harness.offlineQueueViewModel.state.isOnline, isFalse);

        await tester.tap(find.byKey(const Key('open-search-button')));
        await tester.pumpAndSettle();

        final recentTile = find.byKey(const Key('recent-item-0'));
        expect(recentTile, findsOneWidget);
        await tester.tap(recentTile);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('sectors-search-sheet')), findsNothing);
        expect(find.byKey(const Key('map-detail-bottom-sheet')), findsOneWidget);
        expect(harness.canvasDelegate.executedCommands.last.target, targetCenter);
        expect(harness.canvasDelegate.executedCommands.last.zoom, 14.0);
        expect(
          find.byKey(const Key('search-selection-offline-notice')),
          findsOneWidget,
        );
        expect(find.textContaining('Hace 20 min'), findsOneWidget);
      },
    );

    testWidgets(
      'tocar recent_territory en modo offline por sectorsViewModel cierra buscador, encuadra cámara y muestra aviso offline con antigüedad',
      (tester) async {
        final harness = _TestHarness(
          now: fixedNow,
          initialOnline: true,
          onSectorsHttp: (_) => Future<http.Response>.error(
            const SocketException('offline'),
          ),
        );
        addTearDown(harness.dispose);

        const targetCenter = GeoPoint(lat: 10.491, lng: -66.869);
        await harness.sectorsLocalCache.put(
          key: SectorsLocalCache.estadosKey(),
          kind: SectorsCacheKind.catalog,
          payload: jsonEncode({'items': [_defaultCatalogEstado()]}),
          savedAt: fixedNow.subtract(const Duration(minutes: 10)),
        );
        await harness.sectorsLocalCache.addRecentTerritory(
          RecentTerritoryEntry(
            nivel: SearchResultLevel.sector,
            id: 402,
            nombre: 'Chacaíto',
            tipoLugar: 'suburb',
            parroquiaId: 3,
            parroquiaNombre: 'El Recreo',
            municipioId: 20,
            municipioNombre: 'Libertador',
            estadoId: 2,
            estadoNombre: 'Distrito Capital',
            centroide: targetCenter,
            usedAt: fixedNow.subtract(const Duration(minutes: 20)),
          ),
        );

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        await tester.tap(find.byKey(const Key('open-search-button')));
        await tester.pumpAndSettle();

        // Pasar a Explorar provoca lectura de caché expirado por error de red (browseIsOffline = true).
        await tester.tap(find.byKey(const Key('sectors-mode-browse-button')));
        await tester.pumpAndSettle();
        expect(harness.sectorsViewModel.state.browseIsOffline, isTrue);

        // Volver a Buscar y tocar recent_territory debe propagar isOffline.
        await tester.tap(find.byKey(const Key('sectors-mode-search-button')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('recent-item-0')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('sectors-search-sheet')), findsNothing);
        expect(find.byKey(const Key('map-detail-bottom-sheet')), findsOneWidget);
        expect(harness.canvasDelegate.executedCommands.last.target, targetCenter);
        expect(harness.canvasDelegate.executedCommands.last.zoom, 14.0);
        expect(
          find.byKey(const Key('search-selection-offline-notice')),
          findsOneWidget,
        );
        expect(find.textContaining('Hace 20 min'), findsOneWidget);
      },
    );

    testWidgets(
      'tocar recent_territory cuando mapViewModel.state.freshness.isOffline == true muestra aviso offline con antigüedad',
      (tester) async {
        final harness = _TestHarness(
          now: fixedNow,
          initialOnline: true,
          onMapHttp: (_) => Future<http.Response>.error(
            const SocketException('offline'),
          ),
        );
        addTearDown(harness.dispose);

        await harness.mapCache.put(
          key: MapStateRepository.buildCacheKey(level: MapLevel.estado),
          payload: jsonEncode({
            'level': 'estado',
            'generado_at': fixedNow.subtract(const Duration(minutes: 10)).toUtc().toIso8601String(),
            'items': <Object?>[],
          }),
          savedAt: fixedNow.subtract(const Duration(minutes: 10)),
          lastVerifiedAt: fixedNow.subtract(const Duration(minutes: 10)),
          maxAgeSeconds: 10,
        );

        const targetCenter = GeoPoint(lat: 10.491, lng: -66.869);
        await harness.sectorsLocalCache.addRecentTerritory(
          RecentTerritoryEntry(
            nivel: SearchResultLevel.sector,
            id: 403,
            nombre: 'Chacaíto',
            tipoLugar: 'suburb',
            parroquiaId: 3,
            parroquiaNombre: 'El Recreo',
            municipioId: 20,
            municipioNombre: 'Libertador',
            estadoId: 2,
            estadoNombre: 'Distrito Capital',
            centroide: targetCenter,
            usedAt: fixedNow.subtract(const Duration(minutes: 20)),
          ),
        );

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        expect(harness.mapViewModel.state.freshness.isOffline, isTrue);

        await tester.tap(find.byKey(const Key('open-search-button')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('recent-item-0')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('sectors-search-sheet')), findsNothing);
        expect(find.byKey(const Key('map-detail-bottom-sheet')), findsOneWidget);
        expect(harness.canvasDelegate.executedCommands.last.target, targetCenter);
        expect(harness.canvasDelegate.executedCommands.last.zoom, 14.0);
        expect(
          find.byKey(const Key('search-selection-offline-notice')),
          findsOneWidget,
        );
        expect(find.textContaining('Hace 20 min'), findsOneWidget);
      },
    );

    testWidgets(
      'tocar recent_territory en modo en línea cierra buscador, encuadra cámara y muestra Sin datos sin aviso offline',
      (tester) async {
        final harness = _TestHarness(now: fixedNow, initialOnline: true);
        addTearDown(harness.dispose);

        const targetCenter = GeoPoint(lat: 10.491, lng: -66.869);
        await harness.sectorsLocalCache.addRecentTerritory(
          RecentTerritoryEntry(
            nivel: SearchResultLevel.sector,
            id: 404,
            nombre: 'Chacaíto',
            tipoLugar: 'suburb',
            parroquiaId: 3,
            parroquiaNombre: 'El Recreo',
            municipioId: 20,
            municipioNombre: 'Libertador',
            estadoId: 2,
            estadoNombre: 'Distrito Capital',
            centroide: targetCenter,
            usedAt: fixedNow.subtract(const Duration(minutes: 20)),
          ),
        );

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        expect(harness.offlineQueueViewModel.state.isOnline, isTrue);
        expect(harness.mapViewModel.state.freshness.isOffline, isFalse);

        await tester.tap(find.byKey(const Key('open-search-button')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('recent-item-0')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('sectors-search-sheet')), findsNothing);
        expect(find.byKey(const Key('map-detail-bottom-sheet')), findsOneWidget);
        expect(harness.canvasDelegate.executedCommands.last.target, targetCenter);
        expect(harness.canvasDelegate.executedCommands.last.zoom, 14.0);
        expect(
          find.byKey(const Key('search-selection-offline-notice')),
          findsNothing,
        );
        expect(find.text('Sin datos'), findsWidgets);
      },
    );
  });

  group('Guardián global modal y monetización desactivada vs activada', () {
    testWidgets(
      'guardián global impide abrir más de una hoja simultánea y bloquea durante isPickingManualPin',
      (tester) async {
        final harness = _TestHarness(now: fixedNow, monetizationEnabled: true);
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        // Abrir buscador bloquea apertura programática de ReportModalSheet.
        await tester.tap(find.byKey(const Key('open-search-button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('sectors-search-sheet')), findsOneWidget);

        harness.reportFormViewModel.openFromFloatingButton(
          estadosBoundaries: const [],
          initialCenter: _caracasPoint,
        );
        await tester.pumpAndSettle();
        expect(find.byType(ReportModalSheet), findsNothing);
        expect(find.byKey(const Key('sectors-search-sheet')), findsOneWidget);

        // Cerrar buscador permite abrir ReportModalSheet pendiente si fue solicitado.
        await tester.tap(find.byKey(const Key('sectors-sheet-close-button')));
        await tester.pumpAndSettle();
        harness.reportFormViewModel.closeModal();
        await tester.pumpAndSettle();

        // Abrir monetización impide abrir buscador/reporte simultáneo.
        await tester.tap(find.byKey(const Key('open-monetization-button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('monetization-sheet')), findsOneWidget);
        expect(find.byKey(const Key('sectors-search-sheet')), findsNothing);
        await tester.tap(find.byKey(const Key('monetization-sheet-close-button')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'PendingReportsSheet integra el guardián global e isPickingManualPin oculta búsqueda y monetización',
      (tester) async {
        final pendingHarness = _TestHarness(
          now: fixedNow,
          monetizationEnabled: true,
          initialOnline: false,
        );
        addTearDown(pendingHarness.dispose);
        await pendingHarness.queueStore.save(
          OfflineQueueState(
            items: [
              QueuedReportItem(
                id: 'local-1',
                kind: ReportKind.caida,
                parroquiaId: 5,
                parroquiaNombre: 'El Recreo',
                horaDeclaradaIso: fixedNow.toUtc().toIso8601String(),
                franjaHabitual: FranjaHabitual.noche,
                savedAt: fixedNow,
                cooldownKey: 'parroquia:5',
              ),
            ],
          ),
        );
        await tester.pumpWidget(pendingHarness.buildApp());
        await pendingHarness.pumpAndSettleReal(tester);
        expect(pendingHarness.offlineQueueViewModel.state.pendingCount, 1);
        await tester.tap(find.byKey(const Key('pending-reports-badge')));
        await tester.pumpAndSettle();
        expect(find.byType(PendingReportsSheet), findsOneWidget);
        expect(find.byKey(const Key('sectors-search-sheet')), findsNothing);
        expect(find.byKey(const Key('monetization-sheet')), findsNothing);
        // Mientras PendingReportsSheet está abierto, una apertura programática de reporte no lo apila.
        pendingHarness.reportFormViewModel.openFromFloatingButton(
          estadosBoundaries: const [],
          initialCenter: _caracasPoint,
        );
        await tester.pumpAndSettle();
        expect(find.byType(ReportModalSheet), findsNothing);
        expect(find.byType(PendingReportsSheet), findsOneWidget);

        await tester.tap(find.byKey(const Key('pending-sheet-close-button')));
        await tester.pumpAndSettle();
        pendingHarness.reportFormViewModel.closeModal();
        await tester.pumpAndSettle();

        // Durante isPickingManualPin no se muestra botón de búsqueda ni monetización.
        pendingHarness.reportFormViewModel.startManualPinPicker(_caracasPoint);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('open-search-button')), findsNothing);
        expect(find.byKey(const Key('open-monetization-button')), findsNothing);
      },
    );

    testWidgets(
      'con MONETIZATION_ENABLED == false hay 0 llamadas, 0 UI de pago y sin reacción en paused/resumed',
      (tester) async {
        final harness = _TestHarness(now: fixedNow, monetizationEnabled: false);
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        expect(find.byKey(const Key('open-search-button')), findsOneWidget);
        expect(find.byKey(const Key('open-monetization-button')), findsNothing);
        expect(find.text('Quitar anuncios'), findsNothing);
        expect(find.text('Restaurar compras'), findsNothing);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();

        expect(harness.entitlementStore.loadCalls, 0);
        expect(harness.consentClient.calls, 0);
        expect(harness.appOpenAdClient.loadCalls, 0);
        expect(harness.appOpenAdClient.showCalls, 0);
        expect(harness.billingClient.storeAvailableCalls, 0);
        expect(harness.billingClient.queryProductCalls, 0);
        expect(harness.billingClient.reconcileCalls, 0);
      },
    );

    testWidgets(
      'con MONETIZATION_ENABLED == true en altura compacta (< 520 dp) no desborda ni cubre MapAttributionBar y cumple >= 48x48 dp',
      (tester) async {
        tester.view.physicalSize = const Size(360, 480);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final harness = _TestHarness(now: fixedNow, monetizationEnabled: true);
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        expect(tester.takeException(), isNull);
        final searchButton = find.byKey(const Key('open-search-button'));
        final monetizationButton = find.byKey(
          const Key('open-monetization-button'),
        );
        final attributionBar = find.byType(MapAttributionBar);
        final overlay = find.byType(MapControlsOverlay);

        expect(searchButton, findsOneWidget);
        expect(monetizationButton, findsOneWidget);
        expect(attributionBar, findsOneWidget);
        expect(overlay, findsOneWidget);

        final searchSize = tester.getSize(searchButton);
        final monetizationSize = tester.getSize(monetizationButton);
        expect(searchSize.width, greaterThanOrEqualTo(48));
        expect(searchSize.height, greaterThanOrEqualTo(48));
        expect(monetizationSize.width, greaterThanOrEqualTo(48));
        expect(monetizationSize.height, greaterThanOrEqualTo(48));

        final searchRect = tester.getRect(searchButton);
        final monetizationRect = tester.getRect(monetizationButton);
        final attributionRect = tester.getRect(attributionBar);
        expect(searchRect.overlaps(attributionRect), isFalse);
        expect(monetizationRect.overlaps(attributionRect), isFalse);
        expect(attributionRect.bottom, lessThanOrEqualTo(480));

        // Tocar búsqueda registra interacción del usuario en MonetizationController.
        await tester.tap(searchButton);
        await tester.pumpAndSettle();
        expect(
          harness.monetizationController.state.adLoadState,
          anyOf(
            AppOpenAdLoadState.suppressed,
            AppOpenAdLoadState.dismissed,
            AppOpenAdLoadState.expired,
          ),
        );
        await tester.tap(find.byKey(const Key('sectors-sheet-close-button')));
        await tester.pumpAndSettle();

        // Con offline + caché en MapDetailBottomSheet.
        harness.mapViewModel.selectSearchResult(
          SearchTerritorySelection(
            nivel: SearchResultLevel.sector,
            id: 77,
            nombre: 'Los Palos Grandes',
            tipoLugar: 'suburb',
            parroquiaId: 3,
            parroquiaNombre: 'El Recreo',
            municipioId: 2,
            municipioNombre: 'Chacao',
            estadoId: 1,
            estadoNombre: 'Miranda',
            estado: CellStatus.sinLuzProbable,
            conteos: const AggregatedCounts(
              sinLuzConfirmado: 0,
              sinLuzProbable: 2,
              conLuz: 1,
              celdasConDatos: 3,
            ),
            porcentajeAfectacion: 66.7,
            focusPoint: const GeoPoint(lat: 10.497, lng: -66.842),
            isOffline: true,
            cachedSavedAt: fixedNow.subtract(const Duration(minutes: 15)),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('search-selection-offline-notice')),
          findsOneWidget,
        );
        expect(find.textContaining('Hace 15 min'), findsOneWidget);

        // Resumed nunca muestra App Open Ad.
        final showsBefore = harness.appOpenAdClient.showCalls;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(harness.appOpenAdClient.showCalls, showsBefore);
      },
    );

    testWidgets(
      'en 320x480 (< 520 dp) con MONETIZATION_ENABLED == true no hay overflow ni solapamiento con MapAttributionBar',
      (tester) async {
        tester.view.physicalSize = const Size(320, 480);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final harness = _TestHarness(now: fixedNow, monetizationEnabled: true);
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpAndSettleReal(tester);

        expect(tester.takeException(), isNull);
        final attributionRect = tester.getRect(find.byType(MapAttributionBar));
        final searchRect = tester.getRect(
          find.byKey(const Key('open-search-button')),
        );
        final monetizationRect = tester.getRect(
          find.byKey(const Key('open-monetization-button')),
        );
        expect(searchRect.overlaps(attributionRect), isFalse);
        expect(monetizationRect.overlaps(attributionRect), isFalse);
      },
    );

    testWidgets(
      'BumpoelecApp ensambla dependencias con MONETIZATION_ENABLED == false sin mostrar botón de pago',
      (tester) async {
        await tester.pumpWidget(
          const BumpoelecApp(
            config: AppConfig(apiBaseUrl: 'https://api.bumpoelec.test'),
            initializeOnMount: false,
            mapCanvasDelegateFactory: _FakeMapCanvasDelegate.new,
            mapCanvasBuilder: _emptyCanvasBuilder,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('open-search-button')), findsOneWidget);
        expect(find.byKey(const Key('open-monetization-button')), findsNothing);
        expect(find.text('Quitar anuncios'), findsNothing);
      },
    );
  });
}

Widget _emptyCanvasBuilder(
  BuildContext context,
  MapCanvasLayerData layers,
  MapCanvasCallbacks callbacks,
  MapCanvasDelegate delegate,
) => const SizedBox.expand(key: Key('fake-map-canvas'));
