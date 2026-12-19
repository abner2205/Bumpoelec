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
import 'package:bumpoelec_mobile/features/map/presentation/map_view_model.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_canvas_adapter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maplibre/maplibre.dart';

const String _validH3Res8A = '8861e61433fffff';
const String _validH3Res8B = '8861e61431fffff';
const String _validH3Res7 = '8761e6143ffffff';

const List<GeoPoint> _sampleHexRingOpen = [
  GeoPoint(lat: 10.48, lng: -66.90),
  GeoPoint(lat: 10.49, lng: -66.89),
  GeoPoint(lat: 10.49, lng: -66.87),
  GeoPoint(lat: 10.48, lng: -66.86),
  GeoPoint(lat: 10.47, lng: -66.87),
  GeoPoint(lat: 10.47, lng: -66.89),
];

final List<GeoPoint> _sampleHexRingClosed = [
  ..._sampleHexRingOpen,
  _sampleHexRingOpen.first,
];

AdminBoundaryFeature _sampleAdminFeature({
  required String pcode,
  required String nombre,
  bool multiPolygon = false,
}) {
  final poly1 = [
    const [
      GeoPoint(lat: 10.0, lng: -67.0),
      GeoPoint(lat: 10.0, lng: -66.5),
      GeoPoint(lat: 10.5, lng: -66.5),
      GeoPoint(lat: 10.5, lng: -67.0),
      GeoPoint(lat: 10.0, lng: -67.0),
    ],
  ];
  final poly2 = [
    const [
      GeoPoint(lat: 10.6, lng: -66.4),
      GeoPoint(lat: 10.6, lng: -66.1),
      GeoPoint(lat: 10.9, lng: -66.1),
      GeoPoint(lat: 10.9, lng: -66.4),
      GeoPoint(lat: 10.6, lng: -66.4),
    ],
  ];

  return AdminBoundaryFeature(
    pcode: pcode,
    nombre: nombre,
    polygons: multiPolygon ? [poly1, poly2] : [poly1],
    bounds: GeoBounds(
      minLng: -67.0,
      minLat: 10.0,
      maxLng: multiPolygon ? -66.1 : -66.5,
      maxLat: multiPolygon ? 10.9 : 10.5,
    ),
  );
}

class _FakeAssetBundle extends CachingAssetBundle {
  _FakeAssetBundle(this.assets);

  final Map<String, Uint8List> assets;

  @override
  Future<ByteData> load(String key) async {
    final bytes = assets[key];
    if (bytes == null) {
      throw FlutterError('Asset not found: $key');
    }
    return ByteData.sublistView(bytes);
  }
}

class _FakeH3Service implements H3BoundaryService {
  _FakeH3Service(this.boundaries);

  final Map<String, List<GeoPoint>> boundaries;

  @override
  Future<Map<String, List<GeoPoint>>> buildBoundaries(
    Iterable<String> h3Indexes,
  ) async {
    return {
      for (final index in h3Indexes)
        if (boundaries.containsKey(index)) index: boundaries[index]!,
    };
  }
}

class _FakeLocationService implements LocationService {
  @override
  Future<bool> hasDeclinedInitialPrompt() async => true;

  @override
  Future<bool> openAppSettings() async => true;

  @override
  Future<bool> openLocationSettings() async => true;

  @override
  Future<LocationOutcome> requestCurrentLocation() async =>
      const LocationOutcome(status: LocationOutcomeStatus.permissionDenied);

  @override
  Future<LocationOutcome> requestInitialLocation() async =>
      const LocationOutcome(status: LocationOutcomeStatus.permissionDenied);
}

class _FakeTimer implements Timer {
  _FakeTimer(this.callback);

  final void Function() callback;
  bool _active = true;
  final int _tick = 0;

  @override
  void cancel() {
    _active = false;
  }

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;
}

class _FakeMapCanvasDelegate implements MapCanvasDelegate {
  final List<int> configuredQuotas = [];
  final List<MapCanvasLayerData> appliedLayers = [];
  final List<CameraCommand> executedCameraCommands = [];
  int disposeCalls = 0;

  @override
  Future<void> configureTileCacheQuota(int maxBytes) async {
    configuredQuotas.add(maxBytes);
  }

  @override
  Future<void> applyLayers(MapCanvasLayerData layers) async {
    appliedLayers.add(layers);
  }

  @override
  Future<void> executeCameraCommand(CameraCommand command) async {
    executedCameraCommands.add(command);
  }

  @override
  void dispose() {
    disposeCalls++;
  }
}

Uint8List _gzipJson(Map<String, Object?> json) {
  return Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(json))));
}

MapViewModel _createViewModel({
  required AppConfig config,
  required MockClient httpClient,
  Brightness initialBrightness = Brightness.light,
  Map<String, List<GeoPoint>>? h3Boundaries,
  TimerFactory? timerFactory,
}) {
  final estadosGeoJson = {
    'type': 'FeatureCollection',
    'features': [
      {
        'type': 'Feature',
        'properties': {'pcode': 'VE01', 'nombre': 'Distrito Capital'},
        'geometry': {
          'type': 'Polygon',
          'coordinates': [
            [
              [-67.1, 10.4],
              [-66.7, 10.4],
              [-66.7, 10.6],
              [-67.1, 10.6],
              [-67.1, 10.4],
            ],
          ],
        },
      },
    ],
  };

  final cache = LocalMapCache(store: InMemoryFileStore());
  final mapHttpClient = MapHttpClient(httpClient: httpClient);
  final adminRepo = AdminBoundariesRepository(
    bundle: _FakeAssetBundle({
      AdminBoundariesRepository.estadosAssetPath: _gzipJson(estadosGeoJson),
    }),
  );
  final mapStateRepo = MapStateRepository(
    config: config,
    httpClient: mapHttpClient,
    cache: cache,
  );
  final infraRepo = InfrastructureRepository(
    config: config,
    httpClient: mapHttpClient,
    cache: cache,
  );

  return MapViewModel(
    config: config,
    adminBoundariesRepository: adminRepo,
    mapStateRepository: mapStateRepo,
    infrastructureRepository: infraRepo,
    h3BoundaryService: _FakeH3Service(
      h3Boundaries ?? {_validH3Res8A: _sampleHexRingClosed},
    ),
    locationService: _FakeLocationService(),
    initialBrightness: initialBrightness,
    timerFactory: timerFactory,
  );
}

void main() {
  group('Pure GeoJSON and style builders', () {
    test(
      'buildAdminGeoJson preserves status visual tokens for non-color differentiation',
      () {
        final palette = BumpoelecTheme.statusPalette(Brightness.light);
        final features = [
          JoinedAdminFeature(
            level: MapLevel.estado,
            feature: _sampleAdminFeature(pcode: 'VE01', nombre: 'Estado A'),
            estado: CellStatus.conLuz,
            conteos: AggregatedCounts.zero,
            porcentajeAfectacion: 0,
          ),
          JoinedAdminFeature(
            level: MapLevel.estado,
            feature: _sampleAdminFeature(pcode: 'VE02', nombre: 'Estado B'),
            estado: CellStatus.sinLuzProbable,
            conteos: AggregatedCounts.zero,
            porcentajeAfectacion: 45,
          ),
          JoinedAdminFeature(
            level: MapLevel.parroquia,
            feature: _sampleAdminFeature(
              pcode: 'VE030101',
              nombre: 'Parroquia C',
              multiPolygon: true,
            ),
            estado: CellStatus.sinLuzConfirmado,
            conteos: AggregatedCounts.zero,
            porcentajeAfectacion: 90,
            parroquiaId: 42,
          ),
          JoinedAdminFeature(
            level: MapLevel.estado,
            feature: _sampleAdminFeature(pcode: 'VE04', nombre: 'Estado D'),
            estado: CellStatus.sinDatos,
            conteos: AggregatedCounts.zero,
            porcentajeAfectacion: 0,
          ),
        ];

        final geoJson = buildAdminGeoJson(features, palette: palette);
        expect(geoJson['type'], 'FeatureCollection');
        final outFeatures = (geoJson['features']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(outFeatures, hasLength(4));

        final conLuzProps = outFeatures[0]['properties']! as Map<String, Object?>;
        expect(conLuzProps['estado'], 'con_luz');
        expect(conLuzProps['fillColor'], colorToHex(palette.conLuz.fillColor));
        expect(
          conLuzProps['borderColor'],
          colorToHex(palette.conLuz.borderColor),
        );
        expect(conLuzProps['borderWidth'], palette.conLuz.borderWidth);
        expect(conLuzProps['fillOpacity'], palette.conLuz.fillOpacity);
        expect(conLuzProps['dashPattern'], isEmpty);
        expect(conLuzProps['isDashed'], isFalse);

        final probableProps =
            outFeatures[1]['properties']! as Map<String, Object?>;
        expect(probableProps['estado'], 'sin_luz_probable');
        expect(probableProps['dashPattern'], palette.sinLuzProbable.dashPattern);
        expect(probableProps['isDashed'], isTrue);
        expect(probableProps['borderWidth'], isNot(conLuzProps['borderWidth']));
        expect(probableProps['fillOpacity'], isNot(conLuzProps['fillOpacity']));

        final confirmadoGeom =
            outFeatures[2]['geometry']! as Map<String, Object?>;
        final confirmadoProps =
            outFeatures[2]['properties']! as Map<String, Object?>;
        expect(confirmadoGeom['type'], 'MultiPolygon');
        expect(confirmadoProps['estado'], 'sin_luz_confirmado');
        expect(confirmadoProps['parroquia_id'], 42);
        expect(confirmadoProps['borderWidth'], 3.0);
        expect(confirmadoProps['fillOpacity'], 0.65);

        final sinDatosProps =
            outFeatures[3]['properties']! as Map<String, Object?>;
        expect(sinDatosProps['estado'], 'sin_datos');
        expect(sinDatosProps['dashPattern'], palette.sinDatos.dashPattern);
        expect(sinDatosProps['fillOpacity'], 0.18);
      },
    );

    test(
      'buildH3GeoJson omits sin_datos and missing/invalid polygons and closes open rings',
      () {
        final palette = BumpoelecTheme.statusPalette(Brightness.dark);
        final res8Items = [
          MapH3Res8Item(
            id: _validH3Res8A,
            h3Res7: _validH3Res7,
            parroquiaId: 1,
            municipioId: 2,
            estadoId: 3,
            estado: CellStatus.sinLuzConfirmado,
            ultimaActualizacion: DateTime.utc(2026, 12, 19),
            reportesEpisodioCount: 5,
            tiempoEstimadoMuestras: 0,
          ),
          MapH3Res8Item(
            id: _validH3Res8B,
            h3Res7: _validH3Res7,
            parroquiaId: 1,
            municipioId: 2,
            estadoId: 3,
            estado: CellStatus.sinDatos,
            ultimaActualizacion: DateTime.utc(2026, 12, 19),
            reportesEpisodioCount: 0,
            tiempoEstimadoMuestras: 0,
          ),
          MapH3Res8Item(
            id: 'missing_poly_index',
            h3Res7: _validH3Res7,
            parroquiaId: 1,
            municipioId: 2,
            estadoId: 3,
            estado: CellStatus.conLuz,
            ultimaActualizacion: DateTime.utc(2026, 12, 19),
            reportesEpisodioCount: 0,
            tiempoEstimadoMuestras: 0,
          ),
          MapH3Res8Item(
            id: 'short_ring_index',
            h3Res7: _validH3Res7,
            parroquiaId: 1,
            municipioId: 2,
            estadoId: 3,
            estado: CellStatus.conLuz,
            ultimaActualizacion: DateTime.utc(2026, 12, 19),
            reportesEpisodioCount: 0,
            tiempoEstimadoMuestras: 0,
          ),
        ];

        final res8Geo = buildH3GeoJson(
          level: MapLevel.h3Res8,
          h3Res7Items: const [],
          h3Res8Items: res8Items,
          h3Polygons: {
            _validH3Res8A: _sampleHexRingOpen,
            _validH3Res8B: _sampleHexRingClosed,
            'short_ring_index': const [
              GeoPoint(lat: 10, lng: -66),
              GeoPoint(lat: 10.1, lng: -66.1),
            ],
          },
          palette: palette,
        );

        final features = (res8Geo['features']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(features, hasLength(1));
        expect(features.first['id'], _validH3Res8A);

        final props = features.first['properties']! as Map<String, Object?>;
        expect(props['estado'], 'sin_luz_confirmado');
        expect(
          props['fillColor'],
          colorToHex(palette.sinLuzConfirmado.fillColor),
        );
        expect(
          props['borderColor'],
          colorToHex(palette.sinLuzConfirmado.borderColor),
        );
        expect(props['borderWidth'], palette.sinLuzConfirmado.borderWidth);
        expect(props['fillOpacity'], palette.sinLuzConfirmado.fillOpacity);
        expect(props['dashPattern'], palette.sinLuzConfirmado.dashPattern);

        final coords =
            ((features.first['geometry']! as Map<String, Object?>)['coordinates']!
                as List<Object?>);
        final ring = coords.first! as List<Object?>;
        expect(ring.first, equals(ring.last));
        expect(ring.length, _sampleHexRingOpen.length + 1);

        final res7Geo = buildH3GeoJson(
          level: MapLevel.h3Res7,
          h3Res7Items: [
            const MapAggregatedItem(
              id: _validH3Res7,
              estado: CellStatus.sinLuzProbable,
              conteos: AggregatedCounts.zero,
              porcentajeAfectacion: 50,
            ),
            const MapAggregatedItem(
              id: 'skip_sin_datos',
              estado: CellStatus.sinDatos,
              conteos: AggregatedCounts.zero,
              porcentajeAfectacion: 0,
            ),
          ],
          h3Res8Items: const [],
          h3Polygons: {
            _validH3Res7: _sampleHexRingClosed,
            'skip_sin_datos': _sampleHexRingClosed,
          },
          palette: palette,
        );
        final res7Features = (res7Geo['features']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(res7Features, hasLength(1));
        expect(
          (res7Features.first['properties']! as Map<String, Object?>)['estado'],
          'sin_luz_probable',
        );
      },
    );

    test(
      'buildInfrastructureLinesGeoJson and buildInfrastructurePointsGeoJson separate geometry types',
      () {
        final lineItem = InfrastructureItem(
          id: 10,
          osmKey: 'way/10',
          tipo: InfrastructureKind.line,
          voltaje: '230000',
          geometry: GeoJsonLineString(
            points: const [
              GeoPoint(lat: 10.48, lng: -66.90),
              GeoPoint(lat: 10.50, lng: -66.85),
            ],
            bounds: const GeoBounds(
              minLng: -66.90,
              minLat: 10.48,
              maxLng: -66.85,
              maxLat: 10.50,
            ),
          ),
        );
        const substationPoint = InfrastructureItem(
          id: 20,
          osmKey: 'node/20',
          tipo: InfrastructureKind.substation,
          nombre: 'Subestación Boyacá',
          operador: 'CORPOELEC',
          geometry: GeoJsonPoint(
            point: GeoPoint(lat: 10.50, lng: -66.85),
            bounds: GeoBounds(
              minLng: -66.85,
              minLat: 10.50,
              maxLng: -66.85,
              maxLat: 10.50,
            ),
          ),
        );
        final substationPolygon = InfrastructureItem(
          id: 30,
          osmKey: 'way/30',
          tipo: InfrastructureKind.substation,
          geometry: GeoJsonPolygon(
            rings: const [
              [
                GeoPoint(lat: 10.49, lng: -66.86),
                GeoPoint(lat: 10.49, lng: -66.84),
                GeoPoint(lat: 10.51, lng: -66.84),
                GeoPoint(lat: 10.51, lng: -66.86),
                GeoPoint(lat: 10.49, lng: -66.86),
              ],
            ],
            bounds: const GeoBounds(
              minLng: -66.86,
              minLat: 10.49,
              maxLng: -66.84,
              maxLat: 10.51,
            ),
          ),
        );

        final all = [lineItem, substationPoint, substationPolygon];
        final linesGeo = buildInfrastructureLinesGeoJson(all);
        final lineFeatures = (linesGeo['features']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(lineFeatures, hasLength(1));
        expect(lineFeatures.first['id'], 10);
        final lineProps =
            lineFeatures.first['properties']! as Map<String, Object?>;
        expect(lineProps['voltaje'], '230000');
        expect(lineProps.containsKey('nombre'), isFalse);

        final pointsGeo = buildInfrastructurePointsGeoJson(
          all,
          brightness: Brightness.dark,
        );
        final pointFeatures = (pointsGeo['features']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(pointFeatures, hasLength(2));
        expect(pointFeatures.map((f) => f['id']), containsAll([20, 30]));
        final subProps =
            pointFeatures.first['properties']! as Map<String, Object?>;
        expect(subProps['nombre'], 'Subestación Boyacá');
        expect(subProps['operador'], 'CORPOELEC');
        expect(subProps['fillColor'], '#38BDF8');
      },
    );

    test(
      'buildSelectionGeoJson highlights admin, H3 and infrastructure selections',
      () {
        final palette = BumpoelecTheme.statusPalette(Brightness.light);
        final adminCollection = AdminGeometryCollection(
          level: MapLevel.estado,
          features: [_sampleAdminFeature(pcode: 'VE01', nombre: 'Capital')],
        );

        expect(
          buildSelectionGeoJson(
            selection: null,
            adminBoundaries: adminCollection,
            h3Polygons: {_validH3Res8A: _sampleHexRingClosed},
            palette: palette,
          )['features'],
          isEmpty,
        );

        final adminSel = buildSelectionGeoJson(
          selection: const AdminTerritorySelection(
            level: MapLevel.estado,
            pcode: 'VE01',
            estado: CellStatus.sinLuzConfirmado,
            conteos: AggregatedCounts.zero,
            porcentajeAfectacion: 75,
          ),
          adminBoundaries: adminCollection,
          h3Polygons: const {},
          palette: palette,
        );
        expect(
          (adminSel['features']! as List<Object?>),
          hasLength(1),
        );

        final h3Sel = buildSelectionGeoJson(
          selection: H3Res8Selection(
            item: MapH3Res8Item(
              id: _validH3Res8A,
              h3Res7: _validH3Res7,
              parroquiaId: 1,
              municipioId: 2,
              estadoId: 3,
              estado: CellStatus.conLuz,
              ultimaActualizacion: DateTime.utc(2026, 12, 19),
              reportesEpisodioCount: 0,
              tiempoEstimadoMuestras: 0,
            ),
          ),
          adminBoundaries: null,
          h3Polygons: {_validH3Res8A: _sampleHexRingOpen},
          palette: palette,
        );
        expect((h3Sel['features']! as List<Object?>), hasLength(1));

        final infraSel = buildSelectionGeoJson(
          selection: const InfrastructureSelection(
            item: InfrastructureItem(
              id: 99,
              osmKey: 'node/99',
              tipo: InfrastructureKind.substation,
              geometry: GeoJsonPoint(
                point: GeoPoint(lat: 10.5, lng: -66.9),
                bounds: GeoBounds(
                  minLng: -66.9,
                  minLat: 10.5,
                  maxLng: -66.9,
                  maxLat: 10.5,
                ),
              ),
            ),
          ),
          adminBoundaries: null,
          h3Polygons: const {},
          palette: palette,
        );
        expect((infraSel['features']! as List<Object?>), hasLength(1));
      },
    );

    test(
      'buildPmtilesInlineStyleJson emits v8 style with url: pmtiles:// and NO tiles:',
      () {
        final jsonText = buildPmtilesInlineStyleJson(
          pmtilesSourceUrl: 'https://cdn.bumpoelec.org/venezuela.pmtiles',
          brightness: Brightness.dark,
        );
        final decoded = jsonDecode(jsonText) as Map<String, Object?>;
        expect(decoded['version'], 8);

        final sources = decoded['sources']! as Map<String, Object?>;
        final basemap =
            sources[MapCanvasLayerIds.basemapSource]! as Map<String, Object?>;
        expect(basemap['type'], 'vector');
        expect(
          basemap['url'],
          'pmtiles://https://cdn.bumpoelec.org/venezuela.pmtiles',
        );
        expect(basemap.containsKey('tiles'), isFalse);

        final layers = (decoded['layers']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(layers, isNotEmpty);
        expect(layers.first['type'], 'background');
        expect(
          (layers.first['paint']! as Map<String, Object?>)['background-color'],
          colorToHex(
            BumpoelecTheme.statusPalette(Brightness.dark).mapFallbackBackground,
          ),
        );
      },
    );

    test(
      'MapCanvasLayerData.resolveMapStyle switches between OpenFreeMap, PMTiles and timeout fallback',
      () {
        const openFreeConfig = AppConfig();
        final openFreeData = MapCanvasLayerData.fromState(
          state: MapUiState(
            basemapStyleUrl: openFreeConfig.activeBasemapStyleUrl(
              Brightness.light,
            ),
          ),
          config: openFreeConfig,
        );
        expect(openFreeData.resolveMapStyle(), isA<MapStyleUrl>());
        expect(
          (openFreeData.resolveMapStyle() as MapStyleUrl).url,
          AppConfig.defaultBasemapStyleLightUrl,
        );

        const pmtilesConfig = AppConfig(
          basemapPmtilesUrl: 'https://tiles.example.org/ve.pmtiles',
        );
        final pmtilesData = MapCanvasLayerData.fromState(
          state: MapUiState(
            basemapStyleUrl: pmtilesConfig.activeBasemapStyleUrl(
              Brightness.light,
            ),
          ),
          config: pmtilesConfig,
        );
        expect(pmtilesData.resolveMapStyle(), isA<MapStyleJson>());
        expect(
          (pmtilesData.resolveMapStyle() as MapStyleJson).json,
          contains('"url":"pmtiles://https://tiles.example.org/ve.pmtiles"'),
        );

        final timedOutData = MapCanvasLayerData.fromState(
          state: MapUiState(
            brightness: Brightness.dark,
            basemapStyleUrl: openFreeConfig.activeBasemapStyleUrl(
              Brightness.dark,
            ),
            basemapTimedOut: true,
          ),
          config: openFreeConfig,
        );
        expect(timedOutData.resolveMapStyle(), isA<MapStyleJson>());
        expect(
          (timedOutData.resolveMapStyle() as MapStyleJson).json,
          contains('fallback-background'),
        );
      },
    );
  });

  group('MapCanvasAdapter widget behavior', () {
    testWidgets(
      'configures 50MB tile cache, updates theme/styleGeneration without HTTP refetch, deduplicates CameraCommand and disposes cleanly',
      (tester) async {
        var httpCalls = 0;
        final httpClient = MockClient((request) async {
          httpCalls++;
          return http.Response(
            jsonEncode({
              'level': 'estado',
              'generado_at': '2026-12-19T00:00:00Z',
              'items': <Object?>[],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final viewModel = _createViewModel(
          config: const AppConfig(),
          httpClient: httpClient,
          timerFactory: (_, callback) => _FakeTimer(callback),
        );
        addTearDown(viewModel.dispose);

        final callsAfterInit = await tester.runAsync(() async {
          await viewModel.initialize();
          return httpCalls;
        });
        expect(callsAfterInit, 1);

        final fakeDelegate = _FakeMapCanvasDelegate();
        late MapCanvasLayerData latestRenderedLayers;
        late MapCanvasCallbacks latestCallbacks;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: MapCanvasAdapter(
              viewModel: viewModel,
              delegateFactory: () => fakeDelegate,
              canvasBuilder: (context, layers, callbacks, delegate) {
                latestRenderedLayers = layers;
                latestCallbacks = callbacks;
                return const SizedBox(key: Key('fake-canvas'));
              },
            ),
          ),
        );

        expect(
          fakeDelegate.configuredQuotas,
          [AppConfig.defaultTileCacheMaxBytes],
        );
        expect(fakeDelegate.appliedLayers, isNotEmpty);
        final initialAppliedCount = fakeDelegate.appliedLayers.length;

        // Change theme live -> styleGeneration increments & layers re-injected
        // from memory with ZERO HTTP refetches.
        viewModel.setBrightness(Brightness.dark);
        await tester.pump();

        expect(httpCalls, callsAfterInit);
        expect(latestRenderedLayers.brightness, Brightness.dark);
        expect(
          latestRenderedLayers.basemapStyleUrl,
          AppConfig.defaultBasemapStyleDarkUrl,
        );
        expect(latestRenderedLayers.styleGeneration, 1);
        expect(fakeDelegate.appliedLayers.length, greaterThan(initialAppliedCount));

        // Simulate basemap style loaded -> re-injects layers cleanly without refetch.
        latestCallbacks.onBasemapStyleLoaded();
        await tester.pump();
        expect(httpCalls, callsAfterInit);

        // Emit camera command via zoomToReportSelection on an admin selection.
        final commandsBeforeZoom = fakeDelegate.executedCameraCommands.length;
        expect(commandsBeforeZoom, 1); // national_fallback from initialize()

        viewModel.onMapTap(
          tapGeo: const GeoPoint(lat: 10.5, lng: -66.9),
          metersPerLogicalPixel: 100.0,
        );
        viewModel.zoomToReportSelection();
        await tester.pump();

        expect(
          fakeDelegate.executedCameraCommands,
          hasLength(commandsBeforeZoom + 1),
        );
        final zoomCommand = fakeDelegate.executedCameraCommands.last;
        expect(zoomCommand.reason, 'zoom_to_report');

        // Another unrelated notification must NOT re-execute the same commandId.
        viewModel.setBrightness(Brightness.light);
        await tester.pump();
        expect(
          fakeDelegate.executedCameraCommands,
          hasLength(commandsBeforeZoom + 1),
        );
        expect(fakeDelegate.executedCameraCommands.last.id, zoomCommand.id);

        // Unmount -> disposes delegate explicitly.
        await tester.pumpWidget(const SizedBox.shrink());
        expect(fakeDelegate.disposeCalls, 1);
      },
    );

    testWidgets(
      'renders neutral fallback background coherent with active theme when basemapTimedOut is true',
      (tester) async {
        final httpClient = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'level': 'estado',
              'generado_at': '2026-12-19T00:00:00Z',
              'items': <Object?>[],
            }),
            200,
          );
        });

        final viewModel = _createViewModel(
          config: const AppConfig(),
          httpClient: httpClient,
          initialBrightness: Brightness.dark,
        );
        addTearDown(viewModel.dispose);

        // Force timeout timer using a captured callback.
        void Function()? timeoutCallback;
        final timedViewModel = MapViewModel(
          config: const AppConfig(),
          adminBoundariesRepository: viewModel.adminBoundariesRepository,
          mapStateRepository: viewModel.mapStateRepository,
          infrastructureRepository: viewModel.infrastructureRepository,
          h3BoundaryService: viewModel.h3BoundaryService,
          locationService: viewModel.locationService,
          initialBrightness: Brightness.dark,
          timerFactory: (duration, callback) {
            if (duration == AppConfig.defaultBasemapStyleTimeout) {
              timeoutCallback = callback;
            }
            return _FakeTimer(callback);
          },
        );
        addTearDown(timedViewModel.dispose);

        final fakeDelegate = _FakeMapCanvasDelegate();
        late MapCanvasCallbacks callbacks;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: MapCanvasAdapter(
              viewModel: timedViewModel,
              delegateFactory: () => fakeDelegate,
              canvasBuilder: (context, layers, cb, delegate) {
                callbacks = cb;
                return const SizedBox(key: Key('fake-canvas'));
              },
            ),
          ),
        );

        expect(find.byKey(const Key('map-canvas-background')), findsOneWidget);

        callbacks.onBasemapLoadStarted();
        expect(timeoutCallback, isNotNull);
        timeoutCallback!.call();
        await tester.pump();

        expect(
          find.byKey(const Key('map-canvas-fallback-background')),
          findsOneWidget,
        );
        final fallbackBox = tester.widget<ColoredBox>(
          find.byKey(const Key('map-canvas-fallback-background')),
        );
        expect(
          fallbackBox.color,
          BumpoelecTheme.statusPalette(Brightness.dark).mapFallbackBackground,
        );
        // Canvas widget remains mounted so data layers stay interactive.
        expect(find.byKey(const Key('fake-canvas')), findsOneWidget);
      },
    );
  });
}
