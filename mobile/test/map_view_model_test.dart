import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/location/location_service.dart';
import 'package:bumpoelec_mobile/core/network/map_http_client.dart';
import 'package:bumpoelec_mobile/features/map/data/admin_boundaries_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/infrastructure_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/map_state_repository.dart';
import 'package:bumpoelec_mobile/features/map/domain/h3_boundary_service.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_view_model.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const String _validH3Res8 = '8861e61433fffff';
const String _validH3Res7 = '8761e6143ffffff';

class _FakeTimer implements Timer {
  _FakeTimer({
    required this.fireAt,
    required this.callback,
  });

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

  int get activeTimerCount => _timers.where((t) => t.isActive).length;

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

Future<void> _drainMicrotasks() async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(Duration.zero);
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

class _CountingH3BoundaryService implements H3BoundaryService {
  _CountingH3BoundaryService(this.boundaries);

  final Map<String, List<GeoPoint>> boundaries;
  int buildCalls = 0;

  @override
  Future<Map<String, List<GeoPoint>>> buildBoundaries(
    Iterable<String> h3Indexes,
  ) async {
    buildCalls++;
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
    this.initialOutcome = const LocationOutcome.failure(
      LocationOutcomeStatus.permissionDenied,
    ),
    this.currentOutcome = const LocationOutcome.failure(
      LocationOutcomeStatus.permissionDenied,
    ),
  });

  LocationOutcome initialOutcome;
  LocationOutcome currentOutcome;
  Completer<LocationOutcome>? initialCompleter;

  int initialCalls = 0;
  int currentCalls = 0;
  int openLocationSettingsCalls = 0;
  int openAppSettingsCalls = 0;

  @override
  Future<bool> hasDeclinedInitialPrompt() async => false;

  @override
  Future<LocationOutcome> requestInitialLocation() {
    initialCalls++;
    if (initialCompleter != null) {
      return initialCompleter!.future;
    }
    return Future<LocationOutcome>.value(initialOutcome);
  }

  @override
  Future<LocationOutcome> requestCurrentLocation() async {
    currentCalls++;
    return currentOutcome;
  }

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

Uint8List _gzipJson(Map<String, Object?> json) {
  return Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(json))));
}

Map<String, Object?> _venezuelaEstadoGeoJson({
  String pcode = 'VE01',
  String nombre = 'Distrito Capital',
}) {
  return <String, Object?>{
    'type': 'FeatureCollection',
    'features': <Object?>[
      <String, Object?>{
        'type': 'Feature',
        'properties': <String, Object?>{'pcode': pcode, 'nombre': nombre},
        'geometry': <String, Object?>{
          'type': 'Polygon',
          'coordinates': <Object?>[
            <Object?>[
              <double>[-67.2, 10.3],
              <double>[-66.7, 10.3],
              <double>[-66.7, 10.7],
              <double>[-67.2, 10.7],
              <double>[-67.2, 10.3],
            ],
          ],
        },
      },
    ],
  };
}

Map<String, Object?> _parroquiaGeoJson() {
  return <String, Object?>{
    'type': 'FeatureCollection',
    'features': <Object?>[
      <String, Object?>{
        'type': 'Feature',
        'properties': <String, Object?>{
          'pcode': 'VE010101',
          'nombre': 'Altagracia',
        },
        'geometry': <String, Object?>{
          'type': 'Polygon',
          'coordinates': <Object?>[
            <Object?>[
              <double>[-67.0, 10.45],
              <double>[-66.85, 10.45],
              <double>[-66.85, 10.55],
              <double>[-67.0, 10.55],
              <double>[-67.0, 10.45],
            ],
          ],
        },
      },
      <String, Object?>{
        'type': 'Feature',
        'properties': <String, Object?>{
          'pcode': 'VE010102',
          'nombre': 'Catedral',
        },
        'geometry': <String, Object?>{
          'type': 'Polygon',
          'coordinates': <Object?>[
            <Object?>[
              <double>[-66.85, 10.45],
              <double>[-66.75, 10.45],
              <double>[-66.75, 10.55],
              <double>[-66.85, 10.55],
              <double>[-66.85, 10.45],
            ],
          ],
        },
      },
    ],
  };
}

String _estadoResponseJson({
  DateTime? generatedAt,
  String estado = 'sin_luz_confirmado',
}) {
  final ts = (generatedAt ?? DateTime.utc(2026, 12, 19, 12)).toIso8601String();
  return jsonEncode(<String, Object?>{
    'level': 'estado',
    'generado_at': ts,
    'items': <Object?>[
      <String, Object?>{
        'id': 1,
        'pcode': 'VE01',
        'nombre': 'Distrito Capital',
        'estado': estado,
        'conteos': <String, Object?>{
          'sin_luz_confirmado': 3,
          'sin_luz_probable': 1,
          'con_luz': 2,
          'celdas_con_datos': 6,
        },
        'porcentaje_afectacion': 66.7,
        'ultima_actualizacion': ts,
      },
    ],
  });
}

String _parroquiaResponseJson({DateTime? generatedAt}) {
  final ts = (generatedAt ?? DateTime.utc(2026, 12, 19, 12)).toIso8601String();
  return jsonEncode(<String, Object?>{
    'level': 'parroquia',
    'generado_at': ts,
    'items': <Object?>[
      <String, Object?>{
        'id': 101,
        'pcode': 'VE010101',
        'nombre': 'Altagracia',
        'estado': 'sin_luz_confirmado',
        'conteos': <String, Object?>{
          'sin_luz_confirmado': 2,
          'sin_luz_probable': 0,
          'con_luz': 1,
          'celdas_con_datos': 3,
        },
        'porcentaje_afectacion': 66.7,
        'ultima_actualizacion': ts,
      },
    ],
  });
}

String _h3Res8ResponseJson({DateTime? generatedAt}) {
  final ts = (generatedAt ?? DateTime.utc(2026, 12, 19, 12)).toIso8601String();
  return jsonEncode(<String, Object?>{
    'level': 'h3_res8',
    'generado_at': ts,
    'items': <Object?>[
      <String, Object?>{
        'id': _validH3Res8,
        'h3_res7': _validH3Res7,
        'parroquia_id': 101,
        'municipio_id': 10,
        'estado_id': 1,
        'estado': 'sin_luz_confirmado',
        'ultima_actualizacion': ts,
        'expiracion_ttl': DateTime.utc(2026, 12, 20, 0).toIso8601String(),
        'reportes_episodio_count': 4,
        'franja_habitual_predominante': 'noche',
        'tiempo_estimado_mediana': 3.5,
        'tiempo_estimado_muestras': 2,
      },
    ],
  });
}

String _infrastructureResponseJson() {
  return jsonEncode(<String, Object?>{
    'items': <Object?>[
      <String, Object?>{
        'id': 10,
        'osm_key': 'node/10',
        'tipo': 'substation',
        'nombre': 'S/E Boyacá',
        'voltaje': '230 kV',
        'operador': 'Corpoelec',
        'geometry': <String, Object?>{
          'type': 'Point',
          'coordinates': <double>[-66.92, 10.50],
        },
      },
      <String, Object?>{
        'id': 20,
        'osm_key': 'way/20',
        'tipo': 'line',
        'nombre': 'Línea Norte',
        'voltaje': '69 kV',
        'geometry': <String, Object?>{
          'type': 'LineString',
          'coordinates': <Object?>[
            <double>[-66.94, 10.50],
            <double>[-66.90, 10.50],
          ],
        },
      },
    ],
  });
}

List<GeoPoint> _sampleHexRing({
  double minLng = -66.95,
  double maxLng = -66.88,
  double minLat = 10.48,
  double maxLat = 10.53,
}) {
  return <GeoPoint>[
    GeoPoint(lat: minLat, lng: minLng),
    GeoPoint(lat: minLat, lng: maxLng),
    GeoPoint(lat: maxLat, lng: maxLng),
    GeoPoint(lat: maxLat, lng: minLng),
    GeoPoint(lat: minLat, lng: minLng),
  ];
}

class _TestHarness {
  _TestHarness({
    required this.viewModel,
    required this.locationService,
    required this.h3Service,
    required this.timers,
    required this.httpRequests,
    required this.advanceClock,
    required this.cache,
  });

  final MapViewModel viewModel;
  final _FakeLocationService locationService;
  final _CountingH3BoundaryService h3Service;
  final _FakeTimerScheduler timers;
  final List<http.Request> httpRequests;
  final void Function(Duration) advanceClock;
  final LocalMapCache cache;

  int get mapStateRequests => httpRequests
      .where((r) => r.url.path.endsWith('/api/v1/map/state'))
      .length;

  int get infraRequests => httpRequests
      .where((r) => r.url.path.endsWith('/api/v1/map/infrastructure'))
      .length;
}

_TestHarness _createHarness({
  required Future<http.Response> Function(http.Request request) handler,
  Map<String, Uint8List>? assets,
  _FakeLocationService? locationService,
  DateTime? initialNow,
  AppConfig config = const AppConfig(apiBaseUrl: 'https://api.test'),
  Map<String, List<GeoPoint>>? h3Boundaries,
}) {
  var now = initialNow ?? DateTime.utc(2026, 12, 19, 12, 0);
  DateTime clock() => now;
  final timers = _FakeTimerScheduler();

  final requests = <http.Request>[];
  final mockHttp = MockClient((request) async {
    requests.add(request);
    return handler(request);
  });

  final cache = LocalMapCache(
    store: InMemoryFileStore(),
    maxEntries: config.localCacheMaxEntries,
    maxTotalBytes: config.localCacheMaxBytes,
    clock: clock,
  );
  final httpClient = MapHttpClient(httpClient: mockHttp);

  final bundle = _FakeAssetBundle(
    assets ??
        <String, Uint8List>{
          AdminBoundariesRepository.estadosAssetPath: _gzipJson(
            _venezuelaEstadoGeoJson(),
          ),
          AdminBoundariesRepository.parroquiasAssetPath: _gzipJson(
            _parroquiaGeoJson(),
          ),
        },
  );

  final adminRepo = AdminBoundariesRepository(bundle: bundle);
  final mapStateRepo = MapStateRepository(
    config: config,
    httpClient: httpClient,
    cache: cache,
    clock: clock,
  );
  final infraRepo = InfrastructureRepository(
    config: config,
    httpClient: httpClient,
    cache: cache,
    clock: clock,
  );
  final h3Service = _CountingH3BoundaryService(
    h3Boundaries ??
        <String, List<GeoPoint>>{
          _validH3Res8: _sampleHexRing(),
          _validH3Res7: _sampleHexRing(
            minLng: -67.0,
            maxLng: -66.8,
            minLat: 10.4,
            maxLat: 10.6,
          ),
        },
  );
  final locService = locationService ?? _FakeLocationService();

  final viewModel = MapViewModel(
    config: config,
    adminBoundariesRepository: adminRepo,
    mapStateRepository: mapStateRepo,
    infrastructureRepository: infraRepo,
    h3BoundaryService: h3Service,
    locationService: locService,
    clock: clock,
    timerFactory: timers.create,
  );

  return _TestHarness(
    viewModel: viewModel,
    locationService: locService,
    h3Service: h3Service,
    timers: timers,
    httpRequests: requests,
    advanceClock: (duration) => now = now.add(duration),
    cache: cache,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Inicialización y geolocalización puntual', () {
    test('centra en usuario cuando GPS cae dentro de Venezuela', () async {
      const caracas = GeoPoint(lat: 10.50, lng: -66.90);
      final harness = _createHarness(
        locationService: _FakeLocationService(
          initialOutcome: const LocationOutcome.success(point: caracas),
        ),
        handler: (request) async =>
            http.Response(_estadoResponseJson(), 200, headers: {'etag': '"e1"'}),
      );

      await harness.viewModel.initialize();

      expect(harness.viewModel.state.userLocation, caracas);
      expect(harness.viewModel.state.locationNotice, isNull);
      expect(harness.viewModel.state.cameraCommand?.target, caracas);
      expect(
        harness.viewModel.state.cameraCommand?.zoom,
        MapViewModel.userLocationFocusZoom,
      );
      expect(harness.viewModel.state.joinedAdminFeatures, hasLength(1));
      expect(harness.viewModel.state.joinedAdminFeatures.first.pcode, 'VE01');
      harness.viewModel.dispose();
    });

    test(
      'usa zoom de zona h3_res7 cuando ubicación inicial es aproximada',
      () async {
        const caracas = GeoPoint(lat: 10.50, lng: -66.90);
        final harness = _createHarness(
          locationService: _FakeLocationService(
            initialOutcome: const LocationOutcome.success(
              point: caracas,
              isApproximate: true,
            ),
          ),
          handler: (request) async => http.Response(_estadoResponseJson(), 200),
        );

        await harness.viewModel.initialize();

        expect(harness.viewModel.state.userLocation, caracas);
        expect(harness.viewModel.state.userLocationIsApproximate, isTrue);
        expect(
          harness.viewModel.state.cameraCommand?.zoom,
          MapViewModel.userLocationZoneZoom,
        );
        harness.viewModel.dispose();
      },
    );

    test(
      'mantiene vista nacional cuando GPS cae fuera de Venezuela',
      () async {
        const miami = GeoPoint(lat: 25.76, lng: -80.19);
        final harness = _createHarness(
          locationService: _FakeLocationService(
            initialOutcome: const LocationOutcome.success(point: miami),
          ),
          handler: (request) async => http.Response(_estadoResponseJson(), 200),
        );

        await harness.viewModel.initialize();

        expect(harness.viewModel.state.userLocation, isNull);
        expect(
          harness.viewModel.state.locationNotice?.kind,
          LocationNoticeKind.outsideVenezuela,
        );
        expect(
          harness.viewModel.state.cameraCommand?.target,
          MapViewModel.venezuelaNationalCenter,
        );
        expect(
          harness.viewModel.state.cameraCommand?.zoom,
          MapViewModel.venezuelaNationalZoom,
        );
        harness.viewModel.dispose();
      },
    );

    test(
      'aplica fallback nacional seguro si assets de Estados están corruptos (obs. QA #2)',
      () async {
        const caracas = GeoPoint(lat: 10.50, lng: -66.90);
        final harness = _createHarness(
          assets: <String, Uint8List>{
            AdminBoundariesRepository.estadosAssetPath: Uint8List.fromList([
              1,
              2,
              3,
              4,
            ]),
          },
          locationService: _FakeLocationService(
            initialOutcome: const LocationOutcome.success(point: caracas),
          ),
          handler: (request) async => http.Response(_estadoResponseJson(), 200),
        );

        await harness.viewModel.initialize();

        expect(harness.viewModel.state.adminAssetsError, isNotNull);
        expect(harness.viewModel.state.userLocation, isNull);
        expect(
          harness.viewModel.state.locationNotice?.kind,
          LocationNoticeKind.boundariesUnavailable,
        );
        expect(
          harness.viewModel.state.cameraCommand?.target,
          MapViewModel.venezuelaNationalCenter,
        );
        harness.viewModel.dispose();
      },
    );

    test(
      'descarta fix GPS inicial tardío si hubo gesto manual previo (RF-11.5)',
      () async {
        final gpsCompleter = Completer<LocationOutcome>();
        final locService = _FakeLocationService()
          ..initialCompleter = gpsCompleter;
        final harness = _createHarness(
          locationService: locService,
          handler: (request) async => http.Response(_estadoResponseJson(), 200),
        );

        final initFuture = harness.viewModel.initialize();
        harness.viewModel.onUserGestureStarted();
        gpsCompleter.complete(
          const LocationOutcome.success(
            point: GeoPoint(lat: 10.50, lng: -66.90),
          ),
        );
        await initFuture;

        expect(harness.viewModel.state.userLocation, isNull);
        expect(harness.viewModel.state.cameraCommand, isNull);
        harness.viewModel.dispose();
      },
    );
  });

  group('Debounce, throttling y concurrencia', () {
    test(
      'aplica debounce de 450 ms agrupando múltiples onCameraIdle en 1 petición',
      () async {
        final harness = _createHarness(
          handler: (request) async =>
              http.Response(_parroquiaResponseJson(), 200),
        );

        harness.viewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 10.0,
            center: GeoPoint(lat: 10.50, lng: -66.90),
          ),
        );
        harness.timers.elapse(const Duration(milliseconds: 200));
        harness.viewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 10.2,
            center: GeoPoint(lat: 10.51, lng: -66.91),
          ),
        );
        harness.timers.elapse(const Duration(milliseconds: 200));
        harness.viewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 10.5,
            center: GeoPoint(lat: 10.52, lng: -66.92),
          ),
        );

        harness.timers.elapse(const Duration(milliseconds: 449));
        await _drainMicrotasks();
        expect(harness.mapStateRequests, 0);

        harness.timers.elapse(const Duration(milliseconds: 1));
        await _drainMicrotasks();
        expect(harness.mapStateRequests, 1);
        expect(harness.viewModel.state.level, MapLevel.parroquia);
        harness.viewModel.dispose();
      },
    );

    test(
      'aplica throttling estricto de 2 s y bloqueo mientras está en vuelo en manualRefresh',
      () async {
        final firstCompleter = Completer<http.Response>();
        var callCount = 0;

        final harness = _createHarness(
          handler: (request) {
            callCount++;
            if (callCount == 1) return firstCompleter.future;
            return Future<http.Response>.value(
              http.Response(_estadoResponseJson(), 200),
            );
          },
        );

        // Primer refresco manual queda en vuelo.
        final firstRefresh = harness.viewModel.manualRefresh();
        await _drainMicrotasks();
        expect(harness.viewModel.state.isRefreshingManually, isTrue);
        expect(harness.mapStateRequests, 1);

        // Pulsación mientras está en vuelo -> ignorada.
        await harness.viewModel.manualRefresh();
        expect(harness.mapStateRequests, 1);

        // Completar primera petición.
        firstCompleter.complete(http.Response(_estadoResponseJson(), 200));
        await firstRefresh;
        expect(harness.viewModel.state.isRefreshingManually, isFalse);

        // Antes de 2 s -> ignorada.
        harness.advanceClock(const Duration(milliseconds: 1500));
        await harness.viewModel.manualRefresh();
        expect(harness.mapStateRequests, 1);

        // Pasados >= 2 s -> permitida.
        harness.advanceClock(const Duration(milliseconds: 600));
        await harness.viewModel.manualRefresh();
        expect(harness.mapStateRequests, 2);

        harness.viewModel.dispose();
      },
    );
  });

  group('Infraestructura OpenInfraMap', () {
    test(
      'inicia apagada, consulta en rango elegible incluso en parroquia (z>=10) y oculta fuera de rango',
      () async {
        final harness = _createHarness(
          handler: (request) async {
            if (request.url.path.endsWith('/infrastructure')) {
              return http.Response(
                _infrastructureResponseJson(),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }
            return http.Response(_parroquiaResponseJson(), 200);
          },
        );

        expect(harness.viewModel.state.infrastructureEnabled, isFalse);
        expect(harness.viewModel.state.infrastructureItems, isEmpty);

        // Mover a parroquia con zoom 10.5 y área 0.16°² (elegible para infra).
        harness.viewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 10.5,
            center: GeoPoint(lat: 10.50, lng: -66.90),
            rawBounds: GeoBounds(
              minLng: -67.1,
              minLat: 10.3,
              maxLng: -66.7,
              maxLat: 10.7,
            ),
          ),
        );
        harness.timers.elapse(const Duration(milliseconds: 450));
        await _drainMicrotasks();
        expect(harness.infraRequests, 0);

        // Encender toggle -> consulta infraestructura con bbox cuantizado.
        await harness.viewModel.toggleInfrastructure();
        expect(harness.viewModel.state.infrastructureEnabled, isTrue);
        expect(harness.viewModel.state.infrastructureOutOfRange, isFalse);
        expect(harness.infraRequests, 1);
        expect(harness.viewModel.state.infrastructureItems, hasLength(2));

        // Salir de rango (zoom < 10.0) -> limpia y muestra aviso.
        harness.viewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 8.5,
            center: GeoPoint(lat: 10.50, lng: -66.90),
            rawBounds: GeoBounds(
              minLng: -68.0,
              minLat: 9.0,
              maxLng: -65.0,
              maxLat: 12.0,
            ),
          ),
        );
        harness.timers.elapse(const Duration(milliseconds: 450));
        await _drainMicrotasks();
        expect(harness.viewModel.state.infrastructureOutOfRange, isTrue);
        expect(harness.viewModel.state.infrastructureItems, isEmpty);
        expect(harness.infraRequests, 1);

        harness.viewModel.dispose();
      },
    );

    test(
      'apagar toggle cancela petición en vuelo y limpia capa al instante (RF-08.4)',
      () async {
        final infraCompleter = Completer<http.Response>();
        final harness = _createHarness(
          handler: (request) {
            if (request.url.path.endsWith('/infrastructure')) {
              return infraCompleter.future;
            }
            return Future<http.Response>.value(
              http.Response(_parroquiaResponseJson(), 200),
            );
          },
        );

        // Posicionar viewport en rango elegible.
        harness.viewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 12.0,
            center: GeoPoint(lat: 10.50, lng: -66.90),
            rawBounds: GeoBounds(
              minLng: -67.0,
              minLat: 10.4,
              maxLng: -66.8,
              maxLat: 10.6,
            ),
          ),
        );

        final toggleFuture = harness.viewModel.toggleInfrastructure();
        await _drainMicrotasks();
        expect(harness.infraRequests, 1);
        expect(harness.viewModel.state.isLoadingInfrastructure, isTrue);

        // Apagar antes de recibir respuesta.
        await harness.viewModel.toggleInfrastructure();
        expect(harness.viewModel.state.infrastructureEnabled, isFalse);
        expect(harness.viewModel.state.infrastructureItems, isEmpty);
        expect(harness.viewModel.state.isLoadingInfrastructure, isFalse);

        // Respuesta tardía debe descartarse.
        infraCompleter.complete(
          http.Response(
            _infrastructureResponseJson(),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        );
        await toggleFuture;
        await _drainMicrotasks();

        expect(harness.viewModel.state.infrastructureItems, isEmpty);
        expect(harness.viewModel.state.infrastructureEnabled, isFalse);
        harness.viewModel.dispose();
      },
    );
  });

  group('Tema en vivo y timeout de estilo base', () {
    test(
      'setBrightness incrementa styleGeneration sin emitir peticiones HTTP (RF-03.2)',
      () async {
        final harness = _createHarness(
          handler: (request) async => http.Response(_estadoResponseJson(), 200),
        );

        await harness.viewModel.initialize();
        final requestsBefore = harness.httpRequests.length;
        final generationBefore = harness.viewModel.state.styleGeneration;

        harness.viewModel.setBrightness(Brightness.dark);

        expect(harness.viewModel.state.brightness, Brightness.dark);
        expect(
          harness.viewModel.state.basemapStyleUrl,
          harness.viewModel.config.basemapStyleDarkUrl,
        );
        expect(harness.viewModel.state.basemapTimedOut, isFalse);
        expect(harness.viewModel.state.styleGeneration, generationBefore + 1);
        expect(harness.httpRequests.length, requestsBefore);
        expect(harness.viewModel.state.joinedAdminFeatures, hasLength(1));

        // Mismo brightness -> no incrementa styleGeneration.
        harness.viewModel.setBrightness(Brightness.dark);
        expect(harness.viewModel.state.styleGeneration, generationBefore + 1);

        harness.viewModel.dispose();
      },
    );

    test(
      'timeout de 12 s activa basemapTimedOut manteniendo datos eléctricos operativos',
      () async {
        final harness = _createHarness(
          handler: (request) async => http.Response(_estadoResponseJson(), 200),
        );

        await harness.viewModel.initialize();
        expect(harness.viewModel.state.joinedAdminFeatures, hasLength(1));

        harness.viewModel.onBasemapLoadStarted();
        harness.timers.elapse(const Duration(seconds: 11));
        expect(harness.viewModel.state.basemapTimedOut, isFalse);

        harness.timers.elapse(const Duration(seconds: 1));
        expect(harness.viewModel.state.basemapTimedOut, isTrue);
        expect(harness.viewModel.state.basemapError, isNotNull);
        expect(harness.viewModel.state.joinedAdminFeatures, hasLength(1));

        harness.viewModel.onBasemapStyleLoaded();
        expect(harness.viewModel.state.basemapTimedOut, isFalse);
        expect(harness.viewModel.state.basemapError, isNull);

        harness.viewModel.dispose();
      },
    );
  });

  group('Ciclo de vida paused/resumed (obs. QA #4)', () {
    test(
      'no refresca si <= 60 s y refresca si > 60 s; fallo en resume activa offline preservando caché',
      () async {
        var shouldFailNetwork = false;
        final initialTime = DateTime.utc(2026, 12, 19, 12, 0);

        final harness = _createHarness(
          initialNow: initialTime,
          handler: (request) async {
            if (shouldFailNetwork) {
              throw http.ClientException('Sin red');
            }
            return http.Response(
              _estadoResponseJson(generatedAt: initialTime),
              200,
              headers: {'etag': '"v1"'},
            );
          },
        );

        await harness.viewModel.initialize();
        expect(harness.mapStateRequests, 1);
        expect(harness.viewModel.state.freshness.isOffline, isFalse);
        expect(harness.viewModel.state.joinedAdminFeatures, hasLength(1));

        // Pausar y reanudar a los 60 s exactos -> NO refresca.
        harness.viewModel.onLifecyclePaused();
        harness.advanceClock(const Duration(seconds: 60));
        await harness.viewModel.onLifecycleResumed();
        expect(harness.mapStateRequests, 1);

        // Pausar y reanudar a los 61 s con red caída -> refresca y activa offline preservando caché.
        shouldFailNetwork = true;
        harness.viewModel.onLifecyclePaused();
        harness.advanceClock(const Duration(seconds: 1));
        await harness.viewModel.onLifecycleResumed();

        expect(harness.mapStateRequests, 2);
        expect(harness.viewModel.state.freshness.isOffline, isTrue);
        expect(harness.viewModel.state.joinedAdminFeatures, hasLength(1));
        expect(harness.viewModel.state.freshness.savedAt, initialTime);
        expect(
          harness.viewModel.state.freshness.ageAt(
            initialTime.add(const Duration(seconds: 61)),
          ),
          const Duration(seconds: 61),
        );

        harness.viewModel.dispose();
      },
    );

    test(
      'respeta maxAgeSeconds mayor que 60 s en onLifecycleResumed',
      () async {
        final harness = _createHarness(
          initialNow: DateTime.utc(2026, 12, 19, 12, 0),
          handler: (request) async => http.Response(
            _estadoResponseJson(),
            200,
            headers: {'cache-control': 'max-age=120'},
          ),
        );

        await harness.viewModel.initialize();
        expect(harness.mapStateRequests, 1);

        harness.viewModel.onLifecyclePaused();
        harness.advanceClock(const Duration(seconds: 90));
        await harness.viewModel.onLifecycleResumed();
        expect(harness.mapStateRequests, 1);

        harness.viewModel.onLifecyclePaused();
        harness.advanceClock(const Duration(seconds: 31));
        await harness.viewModel.onLifecycleResumed();
        expect(harness.mapStateRequests, 2);

        harness.viewModel.dispose();
      },
    );
  });

  group('Extensión Reportar en esta zona (obs. QA #1)', () {
    test('evalúa canReportDirectly y reportActionHint correctamente', () {
      final dummyUtc = DateTime.utc(2026, 12, 19, 12);
      final h3Res8Sel = H3Res8Selection(
        item: MapH3Res8Item(
          id: _validH3Res8,
          h3Res7: _validH3Res7,
          parroquiaId: 101,
          municipioId: 10,
          estadoId: 1,
          estado: CellStatus.sinLuzConfirmado,
          ultimaActualizacion: dummyUtc,
          reportesEpisodioCount: 3,
          tiempoEstimadoMuestras: 0,
        ),
      );
      const parroquiaConId = AdminTerritorySelection(
        level: MapLevel.parroquia,
        pcode: 'VE010101',
        parroquiaId: 101,
        estado: CellStatus.sinLuzConfirmado,
        conteos: AggregatedCounts.zero,
        porcentajeAfectacion: 50.0,
      );
      const parroquiaSinDatosSinId = AdminTerritorySelection(
        level: MapLevel.parroquia,
        pcode: 'VE010102',
        parroquiaId: null,
        estado: CellStatus.sinDatos,
        conteos: AggregatedCounts.zero,
        porcentajeAfectacion: 0.0,
      );
      const estadoSel = AdminTerritorySelection(
        level: MapLevel.estado,
        pcode: 'VE01',
        estado: CellStatus.sinLuzConfirmado,
        conteos: AggregatedCounts.zero,
        porcentajeAfectacion: 50.0,
        focusPoint: GeoPoint(lat: 10.5, lng: -66.9),
      );
      const municipioSel = AdminTerritorySelection(
        level: MapLevel.municipio,
        pcode: 'VE0101',
        estado: CellStatus.conLuz,
        conteos: AggregatedCounts.zero,
        porcentajeAfectacion: 0.0,
      );
      const h3Res7Sel = H3Res7Selection(
        item: MapAggregatedItem(
          id: _validH3Res7,
          estado: CellStatus.sinLuzProbable,
          conteos: AggregatedCounts.zero,
          porcentajeAfectacion: 30.0,
        ),
      );

      expect(MapViewModel.evaluateCanReportDirectly(h3Res8Sel), isTrue);
      expect(MapViewModel.evaluateCanReportDirectly(parroquiaConId), isTrue);
      expect(
        MapViewModel.evaluateCanReportDirectly(parroquiaSinDatosSinId),
        isFalse,
      );
      expect(
        MapViewModel.evaluateReportActionHint(parroquiaSinDatosSinId),
        MapViewModel.missingParroquiaIdHint,
      );
      expect(MapViewModel.evaluateCanReportDirectly(estadoSel), isFalse);
      expect(MapViewModel.evaluateCanReportDirectly(municipioSel), isFalse);
      expect(MapViewModel.evaluateCanReportDirectly(h3Res7Sel), isFalse);
      expect(MapViewModel.evaluateCanReportDirectly(null), isFalse);
    });
  });

  group('Toques, 304 sin reproceso, Mi ubicación y dispose', () {
    test(
      'onMapTap respeta precedencia, referencia secundaria y cierra en toque vacío',
      () async {
        final harness = _createHarness(
          handler: (request) async {
            if (request.url.path.endsWith('/infrastructure')) {
              return http.Response(
                _infrastructureResponseJson(),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }
            return http.Response(_h3Res8ResponseJson(), 200);
          },
        );

        harness.viewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 14.0,
            center: GeoPoint(lat: 10.50, lng: -66.92),
            rawBounds: GeoBounds(
              minLng: -67.0,
              minLat: 10.45,
              maxLng: -66.85,
              maxLat: 10.55,
            ),
          ),
        );
        harness.timers.elapse(const Duration(milliseconds: 450));
        await _drainMicrotasks();

        await harness.viewModel.toggleInfrastructure();

        // Toque dentro de celda H3 Res 8 cerca de subestación S/E Boyacá.
        harness.viewModel.onMapTap(
          tapGeo: const GeoPoint(lat: 10.50, lng: -66.92),
          metersPerLogicalPixel: 10.0,
        );
        expect(harness.viewModel.state.selection, isA<H3Res8Selection>());
        expect(
          harness.viewModel.state.selection?.secondaryInfrastructure?.tipo,
          InfrastructureKind.substation,
        );
        expect(harness.viewModel.state.canReportDirectly, isTrue);

        // Toque vacío -> cierra bottom sheet.
        harness.viewModel.onMapTap(
          tapGeo: const GeoPoint(lat: 8.0, lng: -64.0),
          metersPerLogicalPixel: 10.0,
        );
        expect(harness.viewModel.state.selection, isNull);
        expect(harness.viewModel.state.canReportDirectly, isFalse);

        harness.viewModel.dispose();
      },
    );

    test(
      '304 Not Modified conserva polígonos H3 en memoria sin reprocesar',
      () async {
        var first = true;
        final harness = _createHarness(
          handler: (request) async {
            if (first) {
              first = false;
              return http.Response(
                _h3Res8ResponseJson(),
                200,
                headers: {'etag': '"h3-v1"'},
              );
            }
            return http.Response('', 304, headers: {'etag': '"h3-v1"'});
          },
        );

        const viewport = CameraViewportSnapshot(
          zoom: 14.0,
          center: GeoPoint(lat: 10.50, lng: -66.92),
          rawBounds: GeoBounds(
            minLng: -67.0,
            minLat: 10.45,
            maxLng: -66.85,
            maxLat: 10.55,
          ),
        );

        harness.viewModel.onCameraIdle(viewport);
        harness.timers.elapse(const Duration(milliseconds: 450));
        await _drainMicrotasks();
        expect(harness.h3Service.buildCalls, 1);

        harness.advanceClock(const Duration(seconds: 5));
        await harness.viewModel.manualRefresh();

        expect(harness.h3Service.buildCalls, 1);
        expect(harness.viewModel.state.h3Res8Items, hasLength(1));

        harness.viewModel.dispose();
      },
    );

    test(
      'requestMyLocation diferencia GPS apagado y permiso denegado permanentemente',
      () async {
        final locService = _FakeLocationService(
          currentOutcome: const LocationOutcome.failure(
            LocationOutcomeStatus.serviceDisabled,
          ),
        );
        final harness = _createHarness(
          locationService: locService,
          handler: (request) async => http.Response(_estadoResponseJson(), 200),
        );

        await harness.viewModel.requestMyLocation();
        expect(
          harness.viewModel.state.locationNotice?.kind,
          LocationNoticeKind.serviceDisabled,
        );
        expect(
          harness.viewModel.state.locationNotice?.canOpenLocationSettings,
          isTrue,
        );
        expect(
          harness.viewModel.state.locationNotice?.canOpenAppSettings,
          isFalse,
        );

        locService.currentOutcome = const LocationOutcome.failure(
          LocationOutcomeStatus.permissionDeniedForever,
        );
        await harness.viewModel.requestMyLocation();
        expect(
          harness.viewModel.state.locationNotice?.kind,
          LocationNoticeKind.permissionDeniedForever,
        );
        expect(
          harness.viewModel.state.locationNotice?.canOpenAppSettings,
          isTrue,
        );
        expect(
          harness.viewModel.state.locationNotice?.canOpenLocationSettings,
          isFalse,
        );

        harness.viewModel.dispose();
      },
    );

    test(
      'dispose cancela timers pendientes sin errores ni notificaciones posteriores',
      () async {
        final harness = _createHarness(
          handler: (request) async => http.Response(_estadoResponseJson(), 200),
        );
        var notificationsAfterDispose = 0;
        var disposed = false;

        harness.viewModel.addListener(() {
          if (disposed) notificationsAfterDispose++;
        });

        harness.viewModel.onCameraIdle(
          const CameraViewportSnapshot(
            zoom: 12.0,
            center: GeoPoint(lat: 10.50, lng: -66.90),
          ),
        );
        harness.viewModel.onBasemapLoadStarted();
        expect(harness.timers.activeTimerCount, 2);

        disposed = true;
        harness.viewModel.dispose();
        expect(harness.timers.activeTimerCount, 0);

        harness.timers.elapse(const Duration(seconds: 20));
        await _drainMicrotasks();
        expect(notificationsAfterDispose, 0);
        expect(harness.mapStateRequests, 0);
      },
    );
  });
}
