import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/location/location_service.dart';
import 'package:bumpoelec_mobile/core/network/map_http_client.dart';
import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/data/admin_boundaries_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/infrastructure_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/map_state_repository.dart';
import 'package:bumpoelec_mobile/features/map/domain/h3_boundary_service.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_screen.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_view_model.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_canvas_adapter.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const String _validH3Res8A = '8861e61433fffff';
const String _validH3Res8B = '8861e61431fffff';
const String _validH3Res7 = '8761e6143ffffff';

class _FakeTimer implements Timer {
  _FakeTimer({required this.fireAt, required this.callback});

  final Duration fireAt;
  final void Function() callback;
  bool _active = true;
  int _tick = 0;

  @override
  void cancel() {
    _active = false;
  }

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;

  void fire() {
    if (!_active) return;
    _active = false;
    _tick++;
    callback();
  }
}

class _FakeTimerScheduler {
  Duration _elapsed = Duration.zero;
  final List<_FakeTimer> _timers = <_FakeTimer>[];

  Timer create(Duration duration, void Function() callback) {
    final timer = _FakeTimer(
      fireAt: _elapsed + duration,
      callback: callback,
    );
    _timers.add(timer);
    return timer;
  }

  void elapse(Duration duration) {
    final target = _elapsed + duration;
    while (true) {
      _FakeTimer? next;
      for (final timer in _timers) {
        if (!timer.isActive || timer.fireAt > target) continue;
        if (next == null || timer.fireAt < next.fireAt) {
          next = timer;
        }
      }
      if (next == null) break;
      _elapsed = next.fireAt;
      next.fire();
    }
    _elapsed = target;
  }
}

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
  _FakeH3BoundaryService(this.boundaries);

  final Map<String, List<GeoPoint>> boundaries;

  @override
  Future<Map<String, List<GeoPoint>>> buildBoundaries(
    Iterable<String> h3Indexes,
  ) async {
    final result = <String, List<GeoPoint>>{};
    for (final raw in h3Indexes) {
      final key = raw.trim();
      final ring = boundaries[key];
      if (ring != null) {
        result[key] = ring;
      }
    }
    return Map<String, List<GeoPoint>>.unmodifiable(result);
  }
}

class _FakeLocationService implements LocationService {
  _FakeLocationService({
    this.currentOutcome = const LocationOutcome.failure(
      LocationOutcomeStatus.permissionDenied,
    ),
  });

  final LocationOutcome initialOutcome = const LocationOutcome.failure(
    LocationOutcomeStatus.permissionDenied,
  );
  LocationOutcome currentOutcome;
  int openLocationSettingsCalls = 0;
  int openAppSettingsCalls = 0;

  @override
  Future<bool> hasDeclinedInitialPrompt() async => true;

  @override
  Future<LocationOutcome> requestInitialLocation() async => initialOutcome;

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

class _FakeMapCanvasDelegate implements MapCanvasDelegate {
  final List<MapCanvasLayerData> appliedLayers = [];
  final List<CameraCommand> executedCommands = [];

  @override
  Future<void> configureTileCacheQuota(int maxBytes) async {}

  @override
  Future<void> applyLayers(MapCanvasLayerData layers) async {
    appliedLayers.add(layers);
  }

  @override
  Future<void> executeCameraCommand(CameraCommand command) async {
    executedCommands.add(command);
  }

  @override
  void dispose() {}
}

Uint8List _gzipJson(Map<String, Object?> json) {
  return Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(json))));
}

http.Response _jsonResponse(
  Map<String, Object?> json, {
  int statusCode = 200,
  Map<String, String>? headers,
}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(json)),
    statusCode,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      ...?headers,
    },
  );
}

Map<String, Object?> _adminGeoJson({
  required String pcode,
  required String nombre,
  double minLng = -67.2,
  double minLat = 10.3,
  double maxLng = -66.7,
  double maxLat = 10.7,
}) {
  return {
    'type': 'FeatureCollection',
    'features': [
      {
        'type': 'Feature',
        'properties': {'pcode': pcode, 'nombre': nombre},
        'geometry': {
          'type': 'Polygon',
          'coordinates': [
            [
              [minLng, minLat],
              [maxLng, minLat],
              [maxLng, maxLat],
              [minLng, maxLat],
              [minLng, minLat],
            ],
          ],
        },
      },
    ],
  };
}

List<GeoPoint> _squareRing(
  double minLng,
  double minLat,
  double maxLng,
  double maxLat,
) {
  return [
    GeoPoint(lat: minLat, lng: minLng),
    GeoPoint(lat: minLat, lng: maxLng),
    GeoPoint(lat: maxLat, lng: maxLng),
    GeoPoint(lat: maxLat, lng: minLng),
    GeoPoint(lat: minLat, lng: minLng),
  ];
}

class _Harness {
  _Harness({
    required this.viewModel,
    required this.httpClient,
    required this.locationService,
    required this.delegate,
    required this.scheduler,
    required this.clock,
  });

  final MapViewModel viewModel;
  final MapHttpClient httpClient;
  final _FakeLocationService locationService;
  final _FakeMapCanvasDelegate delegate;
  final _FakeTimerScheduler scheduler;
  final DateTime Function() clock;

  MapCanvasCallbacks? latestCallbacks;

  Widget buildApp({
    Brightness brightness = Brightness.light,
    OnReportRequested? onReportRequested,
    bool initializeOnMount = true,
  }) {
    return MaterialApp(
      theme: BumpoelecTheme.light(),
      darkTheme: BumpoelecTheme.dark(),
      themeMode: brightness == Brightness.dark
          ? ThemeMode.dark
          : ThemeMode.light,
      home: MapScreen(
        key: ValueKey(viewModel),
        viewModel: viewModel,
        initializeOnMount: initializeOnMount,
        onReportRequested: onReportRequested,
        clock: clock,
        mapCanvasDelegateFactory: () => delegate,
        mapCanvasBuilder: (context, layers, callbacks, _) {
          latestCallbacks = callbacks;
          return const SizedBox.expand(key: Key('fake-map-canvas'));
        },
      ),
    );
  }

  Future<void> pumpUntilReady(WidgetTester tester) async {
    await tester.pump();
    await tester.runAsync(() async {
      var guard = 0;
      while ((viewModel.state.isLoadingMap ||
              viewModel.state.isLoadingInfrastructure) &&
          guard < 200) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        guard++;
      }
    });
    await tester.pumpAndSettle();
  }

  void dispose() {
    viewModel.dispose();
    httpClient.dispose();
  }
}

_Harness _createHarness({
  AppConfig config = const AppConfig(apiBaseUrl: 'https://api.bumpoelec.test'),
  Future<http.Response> Function(http.Request request)? onHttp,
  Map<String, Uint8List>? assets,
  Map<String, List<GeoPoint>>? h3Boundaries,
  LocationOutcome currentLocationOutcome = const LocationOutcome.failure(
    LocationOutcomeStatus.permissionDenied,
  ),
  DateTime? fixedNowUtc,
  InMemoryFileStore? fileStore,
}) {
  final now = fixedNowUtc ?? DateTime.utc(2026, 12, 19, 16, 0);
  DateTime clock() => now;

  final scheduler = _FakeTimerScheduler();
  final locationService = _FakeLocationService(
    currentOutcome: currentLocationOutcome,
  );
  final delegate = _FakeMapCanvasDelegate();

  final defaultAssets = <String, Uint8List>{
    'assets/boundaries/estados.geojson.gz': _gzipJson(
      _adminGeoJson(pcode: 'VE01', nombre: 'Distrito Capital'),
    ),
    'assets/boundaries/municipios.geojson.gz': _gzipJson(
      _adminGeoJson(pcode: 'VE0101', nombre: 'Libertador'),
    ),
    'assets/boundaries/parroquias.geojson.gz': _gzipJson({
      'type': 'FeatureCollection',
      'features': [
        {
          'type': 'Feature',
          'properties': {'pcode': 'VE010101', 'nombre': 'Altagracia'},
          'geometry': {
            'type': 'Polygon',
            'coordinates': [
              [
                [-66.95, 10.48],
                [-66.90, 10.48],
                [-66.90, 10.52],
                [-66.95, 10.52],
                [-66.95, 10.48],
              ],
            ],
          },
        },
        {
          'type': 'Feature',
          'properties': {'pcode': 'VE010102', 'nombre': 'Catedral'},
          'geometry': {
            'type': 'Polygon',
            'coordinates': [
              [
                [-66.90, 10.48],
                [-66.85, 10.48],
                [-66.85, 10.52],
                [-66.90, 10.52],
                [-66.90, 10.48],
              ],
            ],
          },
        },
      ],
    }),
  };

  final httpClient = MapHttpClient(
    httpClient: MockClient((request) async {
      if (onHttp != null) {
        return onHttp(request);
      }
      return _jsonResponse(
        {
          'level': 'estado',
          'generado_at': now.toIso8601String(),
          'items': [
            {
              'id': '1',
              'pcode': 'VE01',
              'nombre': 'Distrito Capital',
              'estado': 'sin_luz_confirmado',
              'conteos': {
                'sin_luz_confirmado': 5,
                'sin_luz_probable': 2,
                'con_luz': 3,
                'celdas_con_datos': 10,
              },
              'porcentaje_afectacion': 70.0,
              'ultima_actualizacion': '2026-12-19T15:30:00Z',
            },
          ],
        },
        headers: {'etag': '"e1"'},
      );
    }),
  );

  final cache = LocalMapCache(
    store: fileStore ?? InMemoryFileStore(),
    clock: clock,
  );

  final viewModel = MapViewModel(
    config: config,
    adminBoundariesRepository: AdminBoundariesRepository(
      bundle: _FakeAssetBundle(assets ?? defaultAssets),
    ),
    mapStateRepository: MapStateRepository(
      config: config,
      httpClient: httpClient,
      cache: cache,
      clock: clock,
    ),
    infrastructureRepository: InfrastructureRepository(
      config: config,
      httpClient: httpClient,
      cache: cache,
      clock: clock,
    ),
    h3BoundaryService: _FakeH3BoundaryService(
      h3Boundaries ??
          {
            _validH3Res7: _squareRing(-66.95, 10.46, -66.85, 10.54),
            _validH3Res8A: _squareRing(-66.92, 10.48, -66.90, 10.50),
            _validH3Res8B: _squareRing(-66.90, 10.48, -66.88, 10.50),
          },
    ),
    locationService: locationService,
    clock: clock,
    timerFactory: scheduler.create,
  );

  return _Harness(
    viewModel: viewModel,
    httpClient: httpClient,
    locationService: locationService,
    delegate: delegate,
    scheduler: scheduler,
    clock: clock,
  );
}

void main() {
  group('MapScreen — Leyenda accesible y atribución responsiva', () {
    testWidgets(
      'muestra leyenda con los 4 estados (icono + texto en español) y atribución en vertical, horizontal y pantalla dividida',
      (tester) async {
        final harness = _createHarness();
        addTearDown(() async {
          harness.dispose();
        });

        for (final size in const [
          Size(390, 844), // Vertical móvil
          Size(844, 390), // Horizontal móvil
          Size(400, 360), // Pantalla dividida compacta
        ]) {
          await tester.binding.setSurfaceSize(size);
          await tester.pumpWidget(harness.buildApp());
          await harness.pumpUntilReady(tester);

          expect(find.byKey(const Key('map-legend')), findsOneWidget);
          expect(find.text('Con luz'), findsOneWidget);
          expect(find.text('Sin luz probable'), findsOneWidget);
          expect(find.text('Sin luz confirmado'), findsOneWidget);
          expect(find.text('Sin datos'), findsOneWidget);

          expect(find.byIcon(Icons.bolt), findsOneWidget);
          expect(
            find.byIcon(Icons.warning_amber_rounded),
            findsWidgets,
          );
          expect(find.byIcon(Icons.power_off), findsOneWidget);
          expect(find.byIcon(Icons.help_outline), findsOneWidget);

          final attributionFinder = find.byKey(
            const Key('map-attribution-bar'),
          );
          expect(attributionFinder, findsOneWidget);
          expect(find.text('© OpenStreetMap · OpenFreeMap'), findsOneWidget);

          final attrRect = tester.getRect(attributionFinder);
          expect(attrRect.height, greaterThan(0));
          expect(attrRect.bottom, lessThanOrEqualTo(size.height + 0.1));
          expect(tester.takeException(), isNull);
        }

        await tester.binding.setSurfaceSize(null);
      },
    );

    testWidgets(
      'actualiza atribución con Protomaps cuando usesPmtiles es true y agrega · OpenInfraMap al activar toggle',
      (tester) async {
        final harness = _createHarness(
          config: const AppConfig(
            apiBaseUrl: 'https://api.bumpoelec.test',
            basemapPmtilesUrl: 'https://cdn.bumpoelec.test/ve.pmtiles',
          ),
        );
        addTearDown(() async {
          harness.dispose();
        });

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpUntilReady(tester);

        expect(find.text('© OpenStreetMap · Protomaps'), findsOneWidget);

        await tester.tap(find.byKey(const Key('toggle-infrastructure-button')));
        await harness.pumpUntilReady(tester);

        expect(
          find.text('© OpenStreetMap · Protomaps · OpenInfraMap'),
          findsOneWidget,
        );
        expect(
          find.text('Acércate para ver subestaciones y líneas'),
          findsOneWidget,
        );
      },
    );
  });

  group('MapScreen — Bottom sheet único no apilable y extensión Reportar', () {
    testWidgets(
      'toques repetidos actualizan un único bottom sheet sin apilarlo y el toque vacío / botón cerrar lo cierran',
      (tester) async {
        final harness = _createHarness(
          onHttp: (request) async {
            final level = request.url.queryParameters['level'];
            if (level == 'parroquia') {
              return http.Response(
                jsonEncode({
                  'level': 'parroquia',
                  'generado_at': '2026-12-19T16:00:00Z',
                  'items': [
                    {
                      'id': '101',
                      'pcode': 'VE010101',
                      'nombre': 'Altagracia',
                      'estado': 'sin_luz_probable',
                      'conteos': {
                        'sin_luz_confirmado': 1,
                        'sin_luz_probable': 2,
                        'con_luz': 4,
                        'celdas_con_datos': 7,
                      },
                      'porcentaje_afectacion': 42.9,
                      'ultima_actualizacion': '2026-12-19T15:30:00Z',
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'level': 'estado',
                'generado_at': '2026-12-19T16:00:00Z',
                'items': [
                  {
                    'id': '1',
                    'pcode': 'VE01',
                    'nombre': 'Distrito Capital',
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
              200,
            );
          },
        );
        addTearDown(() async {
          harness.dispose();
        });

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpUntilReady(tester);

        // Toque 1 sobre Distrito Capital (estado sin_datos -> Sin reportes registrados + Acercar para reportar)
        harness.viewModel.onMapTap(
          tapGeo: const GeoPoint(lat: 10.5, lng: -66.9),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('map-detail-bottom-sheet')),
          findsOneWidget,
        );
        expect(find.text('Distrito Capital'), findsOneWidget);
        expect(find.text('Estado · VE01'), findsOneWidget);
        expect(find.textContaining('Sin reportes registrados'), findsOneWidget);
        expect(find.text('Acercar para reportar'), findsOneWidget);

        // Pulsar Acercar para reportar emite CameraCommand
        await tester.tap(find.byKey(const Key('zoom-to-report-button')));
        await tester.pump();
        expect(harness.delegate.executedCommands, isNotEmpty);

        // Cambiar a nivel parroquia y hacer dos toques distintos: nunca apila >1 panel
        harness.viewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 10.4,
            center: GeoPoint(lat: 10.50, lng: -66.90),
            rawBounds: GeoBounds(
              minLng: -67.0,
              minLat: 10.4,
              maxLng: -66.8,
              maxLat: 10.6,
            ),
          ),
        );
        harness.scheduler.elapse(const Duration(milliseconds: 450));
        await harness.pumpUntilReady(tester);

        // Toque sobre Altagracia (parroquia con id numérico 101 -> Reportar habilitado)
        harness.viewModel.onMapTap(
          tapGeo: const GeoPoint(lat: 10.50, lng: -66.92),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('map-detail-bottom-sheet')),
          findsOneWidget,
        );
        expect(find.text('Altagracia'), findsOneWidget);
        final reportButton = tester.widget<FilledButton>(
          find.byKey(const Key('report-zone-button')),
        );
        expect(reportButton.onPressed, isNotNull);

        // Toque sobre Catedral (parroquia local sin_datos sin parroquiaId numérico -> deshabilitado con guía)
        harness.viewModel.onMapTap(
          tapGeo: const GeoPoint(lat: 10.50, lng: -66.87),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('map-detail-bottom-sheet')),
          findsOneWidget,
        );
        expect(find.text('Catedral'), findsOneWidget);
        final disabledButton = tester.widget<FilledButton>(
          find.byKey(const Key('report-zone-button')),
        );
        expect(disabledButton.onPressed, isNull);
        expect(
          find.text(MapViewModel.missingParroquiaIdHint),
          findsOneWidget,
        );

        // Cerrar con toque en área vacía
        harness.viewModel.onMapTap(
          tapGeo: const GeoPoint(lat: 5.0, lng: -72.0),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('map-detail-bottom-sheet')), findsNothing);
      },
    );

    testWidgets(
      'cubre h3_res7, h3_res8 (con_luz vs falla activa con VET/mediana/franja), infraestructura + referencia secundaria y SnackBar por defecto al reportar',
      (tester) async {
        MapSelection? reportedSelection;
        final harness = _createHarness(
          fixedNowUtc: DateTime.utc(2026, 12, 19, 16, 0),
          onHttp: (request) async {
            if (request.url.path.endsWith('/infrastructure')) {
              return _jsonResponse({
                'items': [
                  {
                    'id': 9001,
                    'osm_key': 'way/9001',
                    'tipo': 'substation',
                    'nombre': 'Subestación Boyacá',
                    'voltaje': '115 kV',
                    'operador': 'CORPOELEC',
                    'geometry': {
                      'type': 'Point',
                      'coordinates': [-66.91, 10.49],
                    },
                  },
                ],
              });
            }
            final level = request.url.queryParameters['level'];
            if (level == 'h3_res7') {
              return _jsonResponse({
                'level': 'h3_res7',
                'generado_at': '2026-12-19T16:00:00Z',
                'items': [
                  {
                    'id': _validH3Res7,
                    'estado': 'sin_luz_probable',
                    'conteos': {
                      'sin_luz_confirmado': 1,
                      'sin_luz_probable': 3,
                      'con_luz': 2,
                      'celdas_con_datos': 6,
                    },
                    'porcentaje_afectacion': 66.7,
                    'ultima_actualizacion': '2026-12-19T15:30:00Z',
                  },
                ],
              });
            }
            if (level == 'h3_res8') {
              return _jsonResponse({
                'level': 'h3_res8',
                'generado_at': '2026-12-19T16:00:00Z',
                'items': [
                  {
                    'id': _validH3Res8A,
                    'h3_res7': _validH3Res7,
                    'parroquia_id': 101,
                    'municipio_id': 20,
                    'estado_id': 1,
                    'estado': 'sin_luz_confirmado',
                    'ultima_actualizacion': '2026-12-19T15:00:00Z',
                    'expiracion_ttl': '2026-12-20T03:00:00Z',
                    'reportes_episodio_count': 5,
                    'franja_habitual_predominante': 'noche',
                    'tiempo_estimado_mediana': 3.56,
                    'tiempo_estimado_muestras': 4,
                  },
                  {
                    'id': _validH3Res8B,
                    'h3_res7': _validH3Res7,
                    'parroquia_id': 101,
                    'municipio_id': 20,
                    'estado_id': 1,
                    'estado': 'con_luz',
                    'origen_resolucion': 'comunitario',
                    'ultima_actualizacion': '2026-12-19T15:40:00Z',
                    'reportes_episodio_count': 2,
                    'franja_habitual_predominante': 'tarde',
                    'tiempo_estimado_mediana': 2.0,
                    'tiempo_estimado_muestras': 2,
                  },
                ],
              });
            }
            return _jsonResponse({
              'level': 'estado',
              'generado_at': '2026-12-19T16:00:00Z',
              'items': <Object?>[],
            });
          },
        );
        addTearDown(() async {
          harness.dispose();
        });

        await tester.pumpWidget(
          harness.buildApp(
            onReportRequested: (selection) => reportedSelection = selection,
          ),
        );
        await harness.pumpUntilReady(tester);

        // 1) Nivel h3_res7 -> "Zona H3 · <id>" + "Acercar para reportar"
        harness.viewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 12.2,
            center: GeoPoint(lat: 10.50, lng: -66.90),
            rawBounds: GeoBounds(
              minLng: -67.0,
              minLat: 10.4,
              maxLng: -66.8,
              maxLat: 10.6,
            ),
          ),
        );
        harness.scheduler.elapse(const Duration(milliseconds: 450));
        await harness.pumpUntilReady(tester);

        harness.viewModel.onMapTap(
          tapGeo: const GeoPoint(lat: 10.50, lng: -66.90),
        );
        await tester.pumpAndSettle();

        expect(find.text('Zona H3 · $_validH3Res7'), findsOneWidget);
        expect(find.text('Acercar para reportar'), findsOneWidget);

        // 2) Nivel h3_res8 + infraestructura encendida
        harness.viewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 14.2,
            center: GeoPoint(lat: 10.49, lng: -66.91),
            rawBounds: GeoBounds(
              minLng: -66.95,
              minLat: 10.45,
              maxLng: -66.85,
              maxLat: 10.55,
            ),
          ),
        );
        harness.scheduler.elapse(const Duration(milliseconds: 450));
        await harness.pumpUntilReady(tester);

        await tester.tap(find.byKey(const Key('toggle-infrastructure-button')));
        await harness.pumpUntilReady(tester);

        // Tocar celda en falla cercana a la subestación -> H3Res8Selection + secondaryInfrastructure
        harness.viewModel.onMapTap(
          tapGeo: const GeoPoint(lat: 10.49, lng: -66.91),
          metersPerLogicalPixel: 10.0,
        );
        await tester.pumpAndSettle();

        expect(find.text('Sector H3 · $_validH3Res8A'), findsOneWidget);
        expect(find.textContaining('5'), findsWidgets);
        expect(find.textContaining('Noche'), findsOneWidget);
        expect(find.textContaining('3.6 h (4 muestras)'), findsOneWidget);
        expect(find.textContaining('VET'), findsWidgets);
        expect(
          find.byKey(const Key('secondary-infrastructure-card')),
          findsOneWidget,
        );
        expect(find.textContaining('Subestación Boyacá'), findsOneWidget);

        // Pulsar "Reportar en esta zona" invoca callback
        await tester.tap(find.byKey(const Key('report-zone-button')));
        await tester.pump();
        expect(reportedSelection, isA<H3Res8Selection>());

        // Tocar celda con_luz -> muestra origen_resolucion y oculta métricas de episodio activo
        harness.viewModel.onMapTap(
          tapGeo: const GeoPoint(lat: 10.49, lng: -66.89),
          metersPerLogicalPixel: 10.0,
        );
        await tester.pumpAndSettle();

        expect(find.text('Sector H3 · $_validH3Res8B'), findsOneWidget);
        expect(
          find.textContaining('Confirmado por la comunidad'),
          findsOneWidget,
        );
        expect(find.textContaining('Reportes en el episodio'), findsNothing);
        expect(find.textContaining('Franja habitual'), findsNothing);
        expect(find.textContaining('Tiempo estimado'), findsNothing);

        // Tocar infraestructura fuera de celdas H3 -> InfrastructureSelection
        final infraOnlyHarness = _createHarness(
          onHttp: (request) async {
            if (request.url.path.endsWith('/infrastructure')) {
              return _jsonResponse({
                'items': [
                  {
                    'id': 9002,
                    'osm_key': 'node/9002',
                    'tipo': 'substation',
                    'nombre': 'Subestación Vargas',
                    'voltaje': '69 kV',
                    'operador': 'CORPOELEC',
                    'geometry': {
                      'type': 'Point',
                      'coordinates': [-66.80, 10.60],
                    },
                  },
                ],
              });
            }
            return _jsonResponse({
              'level': 'h3_res8',
              'generado_at': '2026-12-19T16:00:00Z',
              'items': <Object?>[],
            });
          },
        );
        addTearDown(() async {
          infraOnlyHarness.dispose();
        });

        await tester.pumpWidget(infraOnlyHarness.buildApp());
        await infraOnlyHarness.pumpUntilReady(tester);

        infraOnlyHarness.viewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 14.0,
            center: GeoPoint(lat: 10.60, lng: -66.80),
            rawBounds: GeoBounds(
              minLng: -66.85,
              minLat: 10.55,
              maxLng: -66.75,
              maxLat: 10.65,
            ),
          ),
        );
        infraOnlyHarness.scheduler.elapse(const Duration(milliseconds: 450));
        await infraOnlyHarness.pumpUntilReady(tester);

        await tester.tap(find.byKey(const Key('toggle-infrastructure-button')));
        await infraOnlyHarness.pumpUntilReady(tester);

        infraOnlyHarness.viewModel.onMapTap(
          tapGeo: const GeoPoint(lat: 10.60, lng: -66.80),
          metersPerLogicalPixel: 10.0,
        );
        await tester.pumpAndSettle();

        expect(find.text('Subestación Vargas'), findsOneWidget);
        expect(find.textContaining('69 kV'), findsOneWidget);
        expect(find.textContaining('CORPOELEC'), findsOneWidget);
        expect(find.textContaining('Capa referencial OpenInfraMap'), findsOneWidget);
      },
    );

    testWidgets(
      'muestra SnackBar informativo al pulsar Reportar en esta zona sin callback externo',
      (tester) async {
        final harness = _createHarness(
          onHttp: (request) async {
            if (request.url.queryParameters['level'] == 'parroquia') {
              return http.Response(
                jsonEncode({
                  'level': 'parroquia',
                  'generado_at': '2026-12-19T16:00:00Z',
                  'items': [
                    {
                      'id': '101',
                      'pcode': 'VE010101',
                      'nombre': 'Altagracia',
                      'estado': 'con_luz',
                      'conteos': {
                        'sin_luz_confirmado': 0,
                        'sin_luz_probable': 0,
                        'con_luz': 5,
                        'celdas_con_datos': 5,
                      },
                      'porcentaje_afectacion': 0.0,
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'level': 'estado',
                'generado_at': '2026-12-19T16:00:00Z',
                'items': <Object?>[],
              }),
              200,
            );
          },
        );
        addTearDown(() async {
          harness.dispose();
        });

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpUntilReady(tester);

        harness.viewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 10.2,
            center: GeoPoint(lat: 10.50, lng: -66.92),
            rawBounds: GeoBounds(
              minLng: -67.0,
              minLat: 10.4,
              maxLng: -66.8,
              maxLat: 10.6,
            ),
          ),
        );
        harness.scheduler.elapse(const Duration(milliseconds: 450));
        await harness.pumpUntilReady(tester);

        harness.viewModel.onMapTap(
          tapGeo: const GeoPoint(lat: 10.50, lng: -66.92),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('report-zone-button')));
        await tester.pump();

        expect(
          find.text(
            'El formulario de reportes estará disponible en la siguiente versión.',
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('MapScreen — Conectividad, timeout 12 s y controles GPS', () {
    testWidgets(
      'muestra banner offline con antigüedad, advertencia > 12 h y estado vacío inicial recuperable con Reintentar',
      (tester) async {
        // 1) Estado vacío inicial offline -> botón Reintentar recupera datos
        var failNetwork = true;
        final emptyHarness = _createHarness(
          onHttp: (request) async {
            if (failNetwork) {
              throw const SocketException('Sin conexión');
            }
            return http.Response(
              jsonEncode({
                'level': 'estado',
                'generado_at': '2026-12-19T16:00:00Z',
                'items': [
                  {
                    'id': '1',
                    'pcode': 'VE01',
                    'nombre': 'Distrito Capital',
                    'estado': 'con_luz',
                    'conteos': {
                      'sin_luz_confirmado': 0,
                      'sin_luz_probable': 0,
                      'con_luz': 3,
                      'celdas_con_datos': 3,
                    },
                    'porcentaje_afectacion': 0.0,
                  },
                ],
              }),
              200,
            );
          },
        );
        addTearDown(() async {
          emptyHarness.dispose();
        });

        await tester.pumpWidget(emptyHarness.buildApp());
        await emptyHarness.pumpUntilReady(tester);

        expect(
          find.byKey(const Key('empty-initial-offline-card')),
          findsOneWidget,
        );
        expect(find.text('Reintentar'), findsOneWidget);

        failNetwork = false;
        await tester.tap(
          find.byKey(const Key('retry-initial-offline-button')),
        );
        await emptyHarness.pumpUntilReady(tester);

        expect(
          find.byKey(const Key('empty-initial-offline-card')),
          findsNothing,
        );

        // 2) Caché > 12 h en modo offline -> banner offline + advertencia > 12 h
        final now = DateTime.utc(2026, 12, 19, 16, 0);
        final staleTime = now.subtract(const Duration(hours: 14));
        final store = InMemoryFileStore(
          initialContent: jsonEncode({
            'schemaVersion': 1,
            'entries': [
              {
                'key': 'estado',
                'etag': '"old"',
                'payload': jsonEncode({
                  'level': 'estado',
                  'generado_at': staleTime.toIso8601String(),
                  'items': [
                    {
                      'id': '1',
                      'pcode': 'VE01',
                      'nombre': 'Distrito Capital',
                      'estado': 'sin_luz_probable',
                      'conteos': {
                        'sin_luz_confirmado': 0,
                        'sin_luz_probable': 2,
                        'con_luz': 1,
                        'celdas_con_datos': 3,
                      },
                      'porcentaje_afectacion': 66.7,
                    },
                  ],
                }),
                'savedAt': staleTime.toIso8601String(),
                'lastVerifiedAt': staleTime.toIso8601String(),
                'maxAgeSeconds': null,
              },
            ],
          }),
        );

        final staleHarness = _createHarness(
          fixedNowUtc: now,
          fileStore: store,
          onHttp: (_) async => throw const SocketException('Sin red'),
        );
        addTearDown(() async {
          staleHarness.dispose();
        });

        await tester.pumpWidget(staleHarness.buildApp());
        await staleHarness.pumpUntilReady(tester);

        expect(
          find.byKey(const Key('offline-freshness-banner')),
          findsOneWidget,
        );
        expect(find.text('Sin conexión · Hace 14 h'), findsOneWidget);
        expect(
          find.text('Datos potencialmente desactualizados (más de 12 h)'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'aplica timeout de estilo base 12 s activando fondo neutro, aviso no bloqueante y botón Reintentar',
      (tester) async {
        final harness = _createHarness();
        addTearDown(() async {
          harness.dispose();
        });

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpUntilReady(tester);

        harness.latestCallbacks!.onBasemapLoadStarted();
        harness.scheduler.elapse(const Duration(seconds: 12));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('map-canvas-fallback-background')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('basemap-error-banner')), findsOneWidget);
        expect(find.byKey(const Key('retry-basemap-button')), findsOneWidget);

        await tester.tap(find.byKey(const Key('retry-basemap-button')));
        await tester.pump();
        expect(harness.viewModel.state.basemapTimedOut, isFalse);

        harness.latestCallbacks!.onBasemapStyleLoaded();
        await tester.pump();
        expect(find.byKey(const Key('basemap-error-banner')), findsNothing);
      },
    );

    testWidgets(
      'botón Mi ubicación diferencia GPS apagado (Abrir Ajustes de Ubicación) vs permiso denegado permanentemente (Abrir Ajustes de la app)',
      (tester) async {
        final harness = _createHarness(
          currentLocationOutcome: const LocationOutcome.failure(
            LocationOutcomeStatus.serviceDisabled,
          ),
        );
        addTearDown(() async {
          harness.dispose();
        });

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpUntilReady(tester);

        await tester.tap(find.byKey(const Key('my-location-button')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('open-location-settings-button')),
          findsOneWidget,
        );
        expect(find.text('Abrir Ajustes de Ubicación'), findsOneWidget);
        await tester.tap(find.byKey(const Key('open-location-settings-button')));
        await tester.pump();
        expect(harness.locationService.openLocationSettingsCalls, 1);

        harness.locationService.currentOutcome = const LocationOutcome.failure(
          LocationOutcomeStatus.permissionDeniedForever,
        );
        await tester.tap(find.byKey(const Key('my-location-button')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('open-app-settings-button')),
          findsOneWidget,
        );
        expect(find.text('Abrir Ajustes de la app'), findsOneWidget);
        await tester.tap(find.byKey(const Key('open-app-settings-button')));
        await tester.pump();
        expect(harness.locationService.openAppSettingsCalls, 1);
      },
    );

    testWidgets(
      'observa cambio de brillo del sistema sin refetch HTTP y ciclo paused/resumed',
      (tester) async {
        var httpCalls = 0;
        final harness = _createHarness(
          onHttp: (request) async {
            httpCalls++;
            return http.Response(
              jsonEncode({
                'level': 'estado',
                'generado_at': '2026-12-19T16:00:00Z',
                'items': <Object?>[],
              }),
              200,
            );
          },
        );
        addTearDown(() async {
          tester.binding.platformDispatcher.clearPlatformBrightnessTestValue();
          harness.dispose();
        });

        await tester.pumpWidget(harness.buildApp());
        await harness.pumpUntilReady(tester);
        final callsAfterInit = httpCalls;

        tester.binding.platformDispatcher.platformBrightnessTestValue =
            Brightness.dark;
        await tester.pumpAndSettle();

        expect(harness.viewModel.state.brightness, Brightness.dark);
        expect(
          harness.viewModel.state.basemapStyleUrl,
          AppConfig.defaultBasemapStyleDarkUrl,
        );
        expect(httpCalls, callsAfterInit);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(httpCalls, callsAfterInit);
      },
    );
  });
}
