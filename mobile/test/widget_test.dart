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
import 'package:bumpoelec_mobile/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

class _TestAssetBundle extends CachingAssetBundle {
  _TestAssetBundle(this.assets);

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

class _TestH3BoundaryService implements H3BoundaryService {
  @override
  Future<Map<String, List<GeoPoint>>> buildBoundaries(
    Iterable<String> h3Indexes,
  ) async => const {};
}

class _TestLocationService implements LocationService {
  @override
  Future<bool> hasDeclinedInitialPrompt() async => true;

  @override
  Future<LocationOutcome> requestInitialLocation() async =>
      const LocationOutcome.failure(LocationOutcomeStatus.permissionDenied);

  @override
  Future<LocationOutcome> requestCurrentLocation() async =>
      const LocationOutcome.failure(LocationOutcomeStatus.permissionDenied);

  @override
  Future<bool> openLocationSettings() async => true;

  @override
  Future<bool> openAppSettings() async => true;
}

class _TestMapCanvasDelegate implements MapCanvasDelegate {
  @override
  Future<void> configureTileCacheQuota(int maxBytes) async {}

  @override
  Future<void> applyLayers(MapCanvasLayerData layers) async {}

  @override
  Future<void> executeCameraCommand(CameraCommand command) async {}

  @override
  void dispose() {}
}

void main() {
  testWidgets(
    'BumpoelecApp renderiza MapScreen con tema WCAG AA, leyenda y atribución',
    (WidgetTester tester) async {
      const config = AppConfig(apiBaseUrl: 'https://api.bumpoelec.test');
      final estadosBytes = Uint8List.fromList(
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

      final httpClient = MapHttpClient(
        httpClient: MockClient((request) async {
          return http.Response(
            jsonEncode({
              'level': 'estado',
              'generado_at': '2026-12-19T12:00:00Z',
              'items': <Object?>[],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      final cache = LocalMapCache(store: InMemoryFileStore());
      final viewModel = MapViewModel(
        config: config,
        adminBoundariesRepository: AdminBoundariesRepository(
          bundle: _TestAssetBundle({
            'assets/boundaries/estados.geojson.gz': estadosBytes,
          }),
        ),
        mapStateRepository: MapStateRepository(
          config: config,
          httpClient: httpClient,
          cache: cache,
        ),
        infrastructureRepository: InfrastructureRepository(
          config: config,
          httpClient: httpClient,
          cache: cache,
        ),
        h3BoundaryService: _TestH3BoundaryService(),
        locationService: _TestLocationService(),
      );

      await tester.pumpWidget(
        BumpoelecApp(
          config: config,
          viewModel: viewModel,
          mapCanvasDelegateFactory: _TestMapCanvasDelegate.new,
          mapCanvasBuilder: (context, layers, callbacks, delegate) =>
              const SizedBox.expand(key: Key('fake-map-canvas')),
        ),
      );
      await tester.pump();
      await tester.runAsync(() async {
        var guard = 0;
        while (viewModel.state.isLoadingMap && guard < 200) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          guard++;
        }
      });
      await tester.pumpAndSettle();

      final materialApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(materialApp.themeMode, ThemeMode.system);
      expect(
        materialApp.theme?.extension<BumpoelecStatusPalette>(),
        isNotNull,
      );
      expect(
        materialApp.darkTheme?.extension<BumpoelecStatusPalette>(),
        isNotNull,
      );

      expect(find.byKey(const Key('fake-map-canvas')), findsOneWidget);
      expect(find.text('Mi ubicación'), findsOneWidget);
      expect(find.text('Infraestructura'), findsOneWidget);
      expect(find.text('Con luz'), findsOneWidget);
      expect(find.text('© OpenStreetMap · OpenFreeMap'), findsOneWidget);

      viewModel.dispose();
      httpClient.dispose();
    },
  );
}
