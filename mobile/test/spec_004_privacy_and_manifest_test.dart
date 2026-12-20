import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/device/device_id_service.dart';
import 'package:bumpoelec_mobile/core/location/location_service.dart';
import 'package:bumpoelec_mobile/core/monetization/local_entitlement_store.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_controller.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_models.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_ports.dart';
import 'package:bumpoelec_mobile/core/monetization/widgets/monetization_sheet.dart';
import 'package:bumpoelec_mobile/core/network/connectivity_monitor.dart';
import 'package:bumpoelec_mobile/core/network/map_http_client.dart';
import 'package:bumpoelec_mobile/core/network/report_http_client.dart';
import 'package:bumpoelec_mobile/core/network/sectors_http_client.dart';
import 'package:bumpoelec_mobile/features/map/data/admin_boundaries_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/infrastructure_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/map_state_repository.dart';
import 'package:bumpoelec_mobile/features/map/domain/h3_boundary_service.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_view_model.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_canvas_adapter.dart';
import 'package:bumpoelec_mobile/features/reports/data/offline_report_queue_store.dart';
import 'package:bumpoelec_mobile/features/reports/data/report_repository.dart';
import 'package:bumpoelec_mobile/features/reports/domain/h3_cell_indexer.dart';
import 'package:bumpoelec_mobile/features/reports/domain/queue_policies.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/offline_queue_view_model.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/report_form_view_model.dart';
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

Directory _resolveMobileRoot() {
  final current = Directory.current;
  if (File(
    '${current.path}${Platform.pathSeparator}pubspec.yaml',
  ).existsSync()) {
    return current;
  }
  final mobileDir = Directory('${current.path}${Platform.pathSeparator}mobile');
  if (mobileDir.existsSync()) {
    return mobileDir;
  }
  return current;
}

File _mobileFile(String relativePath) {
  final root = _resolveMobileRoot();
  final normalized = relativePath.replaceAll('/', Platform.pathSeparator);
  return File('${root.path}${Platform.pathSeparator}$normalized');
}

Directory _mobileDirectory(String relativePath) {
  final root = _resolveMobileRoot();
  final normalized = relativePath.replaceAll('/', Platform.pathSeparator);
  return Directory('${root.path}${Platform.pathSeparator}$normalized');
}

bool _containsJsonKeyRecursive(Object? node, Set<String> forbiddenKeys) {
  if (node is Map<Object?, Object?>) {
    for (final entry in node.entries) {
      final key = entry.key?.toString().trim().toLowerCase();
      if (key != null && forbiddenKeys.contains(key)) {
        return true;
      }
      if (_containsJsonKeyRecursive(entry.value, forbiddenKeys)) {
        return true;
      }
    }
    return false;
  }
  if (node is List<Object?>) {
    for (final item in node) {
      if (_containsJsonKeyRecursive(item, forbiddenKeys)) {
        return true;
      }
    }
  }
  return false;
}

class _DirectoryFileStore implements KeyValueFileStore {
  _DirectoryFileStore({required this.directory, required this.fileName});

  final Directory directory;
  final String fileName;

  File get _file => File('${directory.path}${Platform.pathSeparator}$fileName');

  @override
  Future<String?> read() async {
    if (!await _file.exists()) {
      return null;
    }
    return _file.readAsString();
  }

  @override
  Future<void> write(String value) async {
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    await _file.writeAsString(value, flush: true);
  }

  @override
  Future<void> clear() async {
    if (await _file.exists()) {
      await _file.delete();
    }
  }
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
  final List<String> seenAdUnitIds = <String>[];
  bool loaded = false;

  @override
  bool get isAdLoaded => loaded;

  @override
  Future<bool> loadAd({required String adUnitId}) async {
    loadCalls++;
    seenAdUnitIds.add(adUnitId);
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
  int completeCalls = 0;
  int reconcileCalls = 0;
  int disposeCalls = 0;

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
  Future<bool> completePurchase(BillingPurchaseUpdate purchase) async {
    completeCalls++;
    return true;
  }

  @override
  Future<ReconciliationResult> reconcileEntitlement(String productId) async {
    reconcileCalls++;
    return ReconciliationResult.inconclusiveOfflineOrError;
  }

  @override
  void dispose() {
    disposeCalls++;
    unawaited(_controller.close());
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
  const _FakeH3BoundaryService();

  @override
  Future<Map<String, List<GeoPoint>>> buildBoundaries(
    Iterable<String> h3Indexes,
  ) async => const <String, List<GeoPoint>>{};
}

class _FakeH3CellIndexer implements H3CellIndexer {
  @override
  Future<String?> latLngToRes8Index(GeoPoint point) async => '8861e61433fffff';
}

class _FakeLocationService implements LocationService {
  @override
  Future<bool> hasDeclinedInitialPrompt() async => true;

  @override
  Future<LocationOutcome> requestInitialLocation() async =>
      const LocationOutcome.failure(LocationOutcomeStatus.permissionDenied);

  @override
  Future<LocationOutcome> requestCurrentLocation() async =>
      const LocationOutcome.success(point: GeoPoint(lat: 10.48, lng: -66.90));

  @override
  Future<bool> openLocationSettings() async => true;

  @override
  Future<bool> openAppSettings() async => true;
}

class _FakeConnectivityMonitor implements ConnectivityMonitor {
  final StreamController<bool> _controller = StreamController<bool>.broadcast();

  @override
  Future<bool> isOnline() async => true;

  @override
  Stream<bool> get onConnectivityChanged => _controller.stream;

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

void main() {
  const canaryLat = 10.489123;
  const canaryLng = -66.851456;
  const canaryLatStr = '10.489123';
  const canaryLngStr = '-66.851456';
  const canaryDeviceId = 'CANARY_DEVICE_ID_9876543210_SECRET_KEY';
  const validH3Res8 = '8861e61433fffff';

  void expectNoCanaries(String text, {required String context}) {
    expect(text, isNot(contains(canaryLatStr)), reason: context);
    expect(text, isNot(contains(canaryLngStr)), reason: context);
    expect(text, isNot(contains(canaryDeviceId)), reason: context);
  }

  group('pubspec.yaml and AndroidManifest.xml compliance', () {
    test(
      'pubspec.yaml excludes google_mobile_ads and in_app_purchase',
      () {
        final pubspecFile = _mobileFile('pubspec.yaml');
        expect(pubspecFile.existsSync(), isTrue);
        final content = pubspecFile.readAsStringSync();

        expect(content, isNot(contains('google_mobile_ads')));
        expect(content, isNot(contains('in_app_purchase')));
      },
    );

    test(
      'AndroidManifest.xml preserves allowBackup="false" and omits AD_ID, ACCESS_ADSERVICES_*, BILLING, APPLICATION_ID, MobileAdsInitProvider and ACCESS_BACKGROUND_LOCATION',
      () {
        final manifestFile = _mobileFile(
          'android/app/src/main/AndroidManifest.xml',
        );
        expect(manifestFile.existsSync(), isTrue);
        final xml = manifestFile.readAsStringSync();

        final applicationMatch = RegExp(
          r'<application\b[^>]*>',
          multiLine: true,
          dotAll: true,
        ).firstMatch(xml);
        expect(applicationMatch, isNotNull);
        final applicationTag = applicationMatch!.group(0)!;
        expect(applicationTag, contains('android:allowBackup="false"'));
        expect(applicationTag, isNot(contains('android:allowBackup="true"')));

        expect(xml, isNot(contains('com.google.android.gms.permission.AD_ID')));
        expect(xml, isNot(contains('AD_ID')));
        expect(xml, isNot(contains('ACCESS_ADSERVICES_')));
        expect(xml, isNot(contains('com.android.vending.BILLING')));
        expect(xml, isNot(contains('BILLING')));
        expect(xml, isNot(contains('com.google.android.gms.ads.APPLICATION_ID')));
        expect(xml, isNot(contains('MobileAdsInitProvider')));
        expect(xml, isNot(contains('ACCESS_BACKGROUND_LOCATION')));
      },
    );
  });

  group('Static logging audit across all of mobile/lib/', () {
    test(
      'contains zero occurrences of print(, debugPrint( or developer.log(',
      () {
        final libFiles = _mobileDirectory('lib')
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))
            .toList(growable: false);

        expect(libFiles.length, greaterThanOrEqualTo(30));

        final forbiddenPattern = RegExp(
          r'(?<![\w.])(?:print|debugPrint|developer\.log)\s*\(',
        );

        for (final file in libFiles) {
          final source = file.readAsStringSync();
          final matches = forbiddenPattern.allMatches(source).toList();
          expect(
            matches,
            isEmpty,
            reason: 'Llamada de logging prohibida encontrada en ${file.path}',
          );
        }
      },
    );
  });

  group('Privacy canary audit on SectorsLocalCache and LocalEntitlementStore', () {
    test(
      'SectorsLocalCache (bumpoelec_sectors_cache_v1.json) stores zero lat/lng/device_id and purges any injected canary keys',
      () async {
        final fixedNow = DateTime.utc(2026, 12, 20, 12, 0, 0);
        expect(
          SectorsLocalCache.defaultFileName,
          'bumpoelec_sectors_cache_v1.json',
        );

        final fileStore = InMemoryFileStore();
        final cache = SectorsLocalCache(store: fileStore, clock: () => fixedNow);

        // Respuesta pública de catálogo sin datos privados del usuario.
        await cache.put(
          key: SectorsLocalCache.estadosKey(),
          kind: SectorsCacheKind.catalog,
          payload: jsonEncode({
            'items': [
              {
                'id': 1,
                'pcode': 'VE01',
                'nombre': 'Distrito Capital',
                'centroide': {'lat': 10.48, 'lng': -66.90},
                'h3_index': validH3Res8,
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
        );
        await cache.addRecentQuery('Chacaito', usedAt: fixedNow);
        await cache.addRecentTerritory(
          RecentTerritoryEntry(
            nivel: SearchResultLevel.sector,
            id: 42,
            nombre: 'Los Palos Grandes',
            tipoLugar: 'suburb',
            parroquiaId: 3,
            parroquiaNombre: 'Chacao',
            municipioId: 2,
            municipioNombre: 'Chacao',
            estadoId: 1,
            estadoNombre: 'Miranda',
            centroide: const GeoPoint(lat: 10.497, lng: -66.842),
            usedAt: fixedNow,
          ),
        );

        final rawJson = await fileStore.read();
        expect(rawJson, isNotNull);
        expectNoCanaries(rawJson!, context: 'SectorsLocalCache JSON');

        final decoded = jsonDecode(rawJson) as Map<String, Object?>;
        expect(
          _containsJsonKeyRecursive(decoded, const {
            'device_id',
            'gps',
            'user_lat',
            'user_lng',
          }),
          isFalse,
        );
        // Las entradas de nivel raíz y recent_query tampoco tienen lat/lng.
        expect(decoded.containsKey('lat'), isFalse);
        expect(decoded.containsKey('lng'), isFalse);
        final recents = decoded['recents'] as List<Object?>;
        final recentQueryJson = recents.firstWhere(
          (item) => (item as Map<String, Object?>)['type'] == 'recent_query',
        );
        expect(
          _containsJsonKeyRecursive(recentQueryJson, const {
            'lat',
            'lng',
            'device_id',
          }),
          isFalse,
        );

        // Rechazo estricto si se intenta inyectar lat/lng/device_id en recientes.
        expect(
          RecentSearchEntry.tryFromJson({
            'type': 'recent_query',
            'query': 'Chacaito',
            'used_at': fixedNow.toIso8601String(),
            'lat': canaryLat,
          }),
          isNull,
        );
        expect(
          RecentSearchEntry.tryFromJson({
            'type': 'recent_territory',
            'nivel': 'sector',
            'id': 1,
            'nombre': 'Los Palos Grandes',
            'used_at': fixedNow.toIso8601String(),
            'device_id': canaryDeviceId,
          }),
          isNull,
        );

        // Purga silenciosa si el JSON en disco contiene lat/lng/device_id.
        final taintedTopLevelStore = InMemoryFileStore(
          initialContent: jsonEncode({
            'schema_version': SectorsLocalCache.schemaVersion,
            'device_id': canaryDeviceId,
            'lat': canaryLat,
            'lng': canaryLng,
            'entries': <Object?>[],
            'recents': <Object?>[],
          }),
        );
        final taintedCache = SectorsLocalCache(
          store: taintedTopLevelStore,
          clock: () => fixedNow,
        );
        await taintedCache.ensureLoaded();
        expect(taintedCache.lastLoadPurgedCorrupt, isTrue);
        expect(taintedCache.entryCount, 0);
        expect(await taintedCache.getRecents(), isEmpty);
        expect(await taintedTopLevelStore.read(), isNull);
      },
    );

    test(
      'SectorsHttpClient and SectorsRepository never leak raw server error.message containing canary GPS/device_id',
      () async {
        final fixedNow = DateTime.utc(2026, 12, 20, 12, 30, 0);
        Uri? capturedUri;
        Map<String, String>? capturedHeaders;

        final client = SectorsHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient((request) async {
            capturedUri = request.url;
            capturedHeaders = request.headers;
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'error': {
                    'code': 'SERVER_ERROR',
                    'message':
                        'Trace device=$canaryDeviceId lat=$canaryLatStr lng=$canaryLngStr',
                  },
                }),
              ),
              500,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        );
        addTearDown(client.dispose);

        final repo = SectorsRepository(
          httpClient: client,
          localCache: SectorsLocalCache(
            store: InMemoryFileStore(),
            clock: () => fixedNow,
          ),
          clock: () => fixedNow,
        );

        final result = await repo.searchSectors(query: 'Los Palos Grandes');
        expect(result, isA<SectorsRepoFailure<SectorSearchPageResult>>());
        final failure = result as SectorsRepoFailure<SectorSearchPageResult>;
        expectNoCanaries(failure.message, context: 'SectorsRepoFailure.message');
        expect(capturedUri.toString(), isNot(contains('device_id')));
        expect(capturedUri.toString(), isNot(contains(canaryDeviceId)));
        expect(capturedHeaders?.toString() ?? '', isNot(contains(canaryDeviceId)));
      },
    );

    test(
      'LocalEntitlementStore (bumpoelec_entitlements_v1.json) and MonetizationController never store or propagate lat, lng or device_id',
      () async {
        final fixedNow = DateTime.utc(2026, 12, 20, 13, 0, 0);
        expect(
          LocalEntitlementStore.defaultFileName,
          'bumpoelec_entitlements_v1.json',
        );

        final entitlementFileStore = InMemoryFileStore();
        final store = LocalEntitlementStore(store: entitlementFileStore);
        final saved = await store.save(
          EntitlementState(
            removeAds: true,
            pendingAcknowledge: false,
            updatedAt: fixedNow,
          ),
        );
        expect(saved, isTrue);

        final rawJson = await entitlementFileStore.read();
        expect(rawJson, isNotNull);
        expectNoCanaries(rawJson!, context: 'LocalEntitlementStore JSON');
        final decoded = jsonDecode(rawJson) as Map<String, Object?>;
        expect(
          _containsJsonKeyRecursive(decoded, const {'lat', 'lng', 'device_id'}),
          isFalse,
        );

        // Purga silenciosa ante claves prohibidas en disco.
        for (final forbiddenKey in const ['lat', 'lng', 'device_id']) {
          final taintedStore = InMemoryFileStore(
            initialContent: jsonEncode({
              'schema_version': LocalEntitlementStore.schemaVersion,
              'remove_ads': true,
              'pending_acknowledge': false,
              forbiddenKey: forbiddenKey == 'device_id'
                  ? canaryDeviceId
                  : canaryLat,
            }),
          );
          final localStore = LocalEntitlementStore(store: taintedStore);
          final loaded = await localStore.load();
          expect(loaded.removeAds, isFalse);
          expect(localStore.lastLoadPurgedCorrupt, isTrue);
          expect(await taintedStore.read(), isNull);
        }

        // MonetizationController con MONETIZATION_ENABLED == true (fakes) no recibe ni emite canarios.
        final adClient = _SpyAppOpenAdClient();
        final billingClient = _SpyBillingClient();
        final consentClient = _SpyConsentClient();
        final controller = MonetizationController(
          config: const AppConfig(
            monetizationEnabled: true,
            adMobAppOpenAdUnitId: 'ca-app-pub-1234567890123456/1234567890',
          ),
          entitlementStore: store,
          consentClient: consentClient,
          appOpenAdClient: adClient,
          billingClient: billingClient,
          clock: () => fixedNow,
        );
        addTearDown(controller.dispose);

        await controller.initialize();
        final persistedAfterInit = await entitlementFileStore.read();
        expect(persistedAfterInit, isNotNull);
        expectNoCanaries(
          persistedAfterInit!,
          context: 'EntitlementStore after MonetizationController.initialize',
        );
        expectNoCanaries(
          controller.state.statusMessage ?? '',
          context: 'MonetizationUiState.statusMessage',
        );
      },
    );
  });

  group('Total storage isolation across all 4 stores', () {
    test(
      'LocalMapCache, OfflineReportQueueStore, SectorsLocalCache and LocalEntitlementStore use distinct files and never affect one another',
      () async {
        final fixedNow = DateTime.utc(2026, 12, 20, 14, 0, 0);
        const fileNames = <String>[
          PathProviderFileStore.defaultFileName,
          OfflineReportQueueStore.defaultFileName,
          SectorsLocalCache.defaultFileName,
          LocalEntitlementStore.defaultFileName,
        ];
        expect(fileNames.toSet(), hasLength(4));

        final tempDir = Directory.systemTemp.createTempSync(
          'bumpoelec_spec004_isolation_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final mapFileStore = _DirectoryFileStore(
          directory: tempDir,
          fileName: PathProviderFileStore.defaultFileName,
        );
        final queueFileStore = _DirectoryFileStore(
          directory: tempDir,
          fileName: OfflineReportQueueStore.defaultFileName,
        );
        final sectorsFileStore = _DirectoryFileStore(
          directory: tempDir,
          fileName: SectorsLocalCache.defaultFileName,
        );
        final entitlementFileStore = _DirectoryFileStore(
          directory: tempDir,
          fileName: LocalEntitlementStore.defaultFileName,
        );

        final mapCache = LocalMapCache(
          store: mapFileStore,
          clock: () => fixedNow,
        );
        final queueStore = OfflineReportQueueStore(store: queueFileStore);
        final sectorsCache = SectorsLocalCache(
          store: sectorsFileStore,
          maxEntries: 3,
          clock: () => fixedNow,
        );
        final entitlementStore = LocalEntitlementStore(
          store: entitlementFileStore,
        );

        await mapCache.put(
          key: 'map:estado:default',
          etag: '"etag-1"',
          payload: '{"level":"estado","items":[]}',
        );
        await queueStore.save(
          OfflineQueueState(
            items: [
              QueuedReportItem(
                id: 'rep-1',
                kind: ReportKind.caida,
                sectorId: 99,
                sectorNombre: 'Altamira',
                horaDeclaradaIso: fixedNow.toIso8601String(),
                savedAt: fixedNow,
                cooldownKey: cooldownKeyForSector(99),
              ),
            ],
          ),
        );
        await entitlementStore.save(
          EntitlementState(removeAds: true, updatedAt: fixedNow),
        );

        // Desbordar LRU en SectorsLocalCache (maxEntries: 3) no afecta a los otros 3 almacenes.
        for (var i = 1; i <= 5; i++) {
          await sectorsCache.put(
            key: SectorsLocalCache.sectoresKey(i),
            kind: SectorsCacheKind.catalog,
            payload: '{"items":[{"id":$i}]}',
          );
        }
        await sectorsCache.addRecentQuery('Altamira', usedAt: fixedNow);
        expect(sectorsCache.entryCount, 3);

        // Verificar que los 4 archivos coexisten intactos en el mismo directorio.
        expect(await mapFileStore.read(), isNotNull);
        expect(await queueFileStore.read(), isNotNull);
        expect(await sectorsFileStore.read(), isNotNull);
        expect(await entitlementFileStore.read(), isNotNull);

        // Limpiar SectorsLocalCache no toca los otros 3 almacenes.
        await sectorsCache.clearAll();
        expect(await sectorsFileStore.read(), isNull);
        expect((await mapCache.get('map:estado:default'))?.etag, '"etag-1"');
        expect(
          (await queueStore.load(nowUtc: fixedNow)).items.single.sectorId,
          99,
        );
        expect((await entitlementStore.load()).removeAds, isTrue);

        // Limpiar LocalMapCache no toca cola ni entitlements.
        await mapCache.clearAll();
        expect(await mapFileStore.read(), isNull);
        expect(
          (await queueStore.load(nowUtc: fixedNow)).items.single.id,
          'rep-1',
        );
        expect((await entitlementStore.load()).removeAds, isTrue);

        // Limpiar OfflineReportQueueStore no toca entitlements.
        await queueStore.clearAll();
        expect(await queueFileStore.read(), isNull);
        expect((await entitlementStore.load()).removeAds, isTrue);

        // Limpiar LocalEntitlementStore deja todo limpio sin efectos colaterales.
        await entitlementStore.clear();
        expect(await entitlementFileStore.read(), isNull);
      },
    );
  });

  group('MONETIZATION_ENABLED == false strict zero-side-effects check in BumpoelecApp', () {
    testWidgets(
      'BumpoelecApp with MONETIZATION_ENABLED == false makes 0 port calls, renders 0 payment controls and throws 0 errors',
      (tester) async {
        final fixedNow = DateTime.utc(2026, 12, 20, 15, 0, 0);
        const config = AppConfig(
          apiBaseUrl: 'https://api.bumpoelec.test',
          monetizationEnabled: false,
        );
        expect(config.monetizationEnabled, isFalse);
        expect(const AppConfig().monetizationEnabled, isFalse);

        final mapHttpClient = MapHttpClient(
          httpClient: MockClient((request) async {
            return http.Response(
              jsonEncode({
                'level': 'estado',
                'generado_at': fixedNow.toIso8601String(),
                'items': <Object?>[],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        final mapCache = LocalMapCache(store: InMemoryFileStore());
        final mapViewModel = MapViewModel(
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
            clock: () => fixedNow,
          ),
          infrastructureRepository: InfrastructureRepository(
            config: config,
            httpClient: mapHttpClient,
            cache: mapCache,
            clock: () => fixedNow,
          ),
          h3BoundaryService: const _FakeH3BoundaryService(),
          locationService: _FakeLocationService(),
          clock: () => fixedNow,
        );

        final sectorsHttpClient = SectorsHttpClient(
          baseUrl: config.apiBaseUrl,
          httpClient: MockClient((request) async {
            return http.Response(
              jsonEncode({'items': <Object?>[]}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        final sectorsRepository = SectorsRepository(
          httpClient: sectorsHttpClient,
          localCache: SectorsLocalCache(
            store: InMemoryFileStore(),
            clock: () => fixedNow,
          ),
          clock: () => fixedNow,
        );
        final sectorsViewModel = SectorsViewModel(
          repository: sectorsRepository,
          timerFactory: (duration, callback) => Timer(Duration.zero, callback),
          clock: () => fixedNow,
        );

        final connectivityMonitor = _FakeConnectivityMonitor();
        final reportHttpClient = ReportHttpClient(
          baseUrl: config.apiBaseUrl,
          clock: () => fixedNow,
          httpClient: MockClient(
            (request) async => http.Response('{}', 200),
          ),
        );
        final reportRepository = ReportRepository(
          deviceIdService: DeviceIdService(store: InMemoryDeviceIdStore()),
          httpClient: reportHttpClient,
          queueStore: OfflineReportQueueStore(store: InMemoryFileStore()),
          h3CellIndexer: _FakeH3CellIndexer(),
          clock: () => fixedNow,
        );
        final reportFormViewModel = ReportFormViewModel(
          reportRepository: reportRepository,
          locationService: _FakeLocationService(),
          clock: () => fixedNow,
        );
        final offlineQueueViewModel = OfflineQueueViewModel(
          reportRepository: reportRepository,
          connectivityMonitor: connectivityMonitor,
          clock: () => fixedNow,
        );

        final spyEntitlementStore = _SpyEntitlementStore();
        final spyConsentClient = _SpyConsentClient();
        final spyAppOpenAdClient = _SpyAppOpenAdClient();
        final spyBillingClient = _SpyBillingClient();
        final monetizationController = MonetizationController(
          config: config,
          entitlementStore: spyEntitlementStore,
          consentClient: spyConsentClient,
          appOpenAdClient: spyAppOpenAdClient,
          billingClient: spyBillingClient,
          clock: () => fixedNow,
        );

        addTearDown(() {
          monetizationController.dispose();
          sectorsViewModel.dispose();
          reportFormViewModel.dispose();
          offlineQueueViewModel.dispose();
          mapViewModel.dispose();
          sectorsHttpClient.dispose();
          reportHttpClient.dispose();
          connectivityMonitor.dispose();
          mapHttpClient.dispose();
        });

        await tester.pumpWidget(
          BumpoelecApp(
            config: config,
            viewModel: mapViewModel,
            reportFormViewModel: reportFormViewModel,
            offlineQueueViewModel: offlineQueueViewModel,
            sectorsViewModel: sectorsViewModel,
            monetizationController: monetizationController,
            mapCanvasDelegateFactory: _FakeMapCanvasDelegate.new,
            mapCanvasBuilder: (context, layers, callbacks, delegate) =>
                const SizedBox.expand(key: Key('fake-map-canvas')),
            initializeOnMount: true,
            clock: () => fixedNow,
          ),
        );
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

        // Simular pausa y reanudación del ciclo de vida.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();

        // Abrir y cerrar el buscador tampoco dispara monetización.
        await tester.tap(find.byKey(const Key('open-search-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('sectors-sheet-close-button')));
        await tester.pumpAndSettle();

        // 0 errores.
        expect(tester.takeException(), isNull);

        // 0 botones/controles de pago.
        expect(find.byKey(const Key('open-monetization-button')), findsNothing);
        expect(find.byType(MonetizationSheet), findsNothing);
        expect(find.text('Quitar anuncios'), findsNothing);
        expect(find.text('Restaurar compras'), findsNothing);
        expect(find.text('Anuncios desactivados'), findsNothing);

        // 0 llamadas a puertos de monetización.
        expect(spyEntitlementStore.loadCalls, 0);
        expect(spyEntitlementStore.saveCalls, 0);
        expect(spyEntitlementStore.clearCalls, 0);
        expect(spyConsentClient.calls, 0);
        expect(spyAppOpenAdClient.loadCalls, 0);
        expect(spyAppOpenAdClient.showCalls, 0);
        expect(spyAppOpenAdClient.disposeCalls, 0);
        expect(spyBillingClient.storeAvailableCalls, 0);
        expect(spyBillingClient.queryProductCalls, 0);
        expect(spyBillingClient.buyCalls, 0);
        expect(spyBillingClient.restoreCalls, 0);
        expect(spyBillingClient.completeCalls, 0);
        expect(spyBillingClient.reconcileCalls, 0);
      },
    );
  });

  group('OfflineReportQueueStore schema_version = 1 compatibility (Spec 003 + sector_id)', () {
    test(
      'preserves Spec 003 h3_index/parroquia_id records alongside Spec 004 sector_id records without purging and without lat/lng/device_id',
      () async {
        final fixedNow = DateTime.utc(2026, 12, 20, 16, 0, 0);
        final legacyPlusSectorJson = jsonEncode({
          'schema_version': 1,
          'items': [
            {
              'id': 'spec003-h3',
              'kind': 'caida',
              'h3_index': validH3Res8,
              'hora_declarada': fixedNow
                  .subtract(const Duration(minutes: 20))
                  .toIso8601String(),
              'franja_habitual': 'tarde',
              'saved_at': fixedNow
                  .subtract(const Duration(minutes: 10))
                  .toIso8601String(),
              'retry_count': 1,
              'status': 'waiting',
              'cooldown_key': 'h3:$validH3Res8',
            },
            {
              'id': 'spec003-parroquia',
              'kind': 'restablecimiento',
              'parroquia_id': 7,
              'parroquia_nombre': 'El Recreo',
              'saved_at': fixedNow
                  .subtract(const Duration(minutes: 8))
                  .toIso8601String(),
              'retry_count': 0,
              'status': 'waiting',
              'cooldown_key': 'parroquia:7',
            },
            {
              'id': 'spec004-sector',
              'kind': 'caida',
              'sector_id': 42,
              'sector_nombre': 'Los Palos Grandes',
              'hora_declarada': fixedNow
                  .subtract(const Duration(minutes: 5))
                  .toIso8601String(),
              'saved_at': fixedNow
                  .subtract(const Duration(minutes: 4))
                  .toIso8601String(),
              'retry_count': 0,
              'status': 'waiting',
              'cooldown_key': 'sector:42',
            },
          ],
          'cooldowns': [
            {
              'key': 'h3:$validH3Res8',
              'kind': 'caida',
              'cooldown_until':
                  fixedNow.add(const Duration(minutes: 20)).toIso8601String(),
              'source': 'pending',
            },
            {
              'key': 'parroquia:7',
              'kind': 'restablecimiento',
              'cooldown_until':
                  fixedNow.add(const Duration(minutes: 22)).toIso8601String(),
              'source': 'pending',
            },
            {
              'key': 'sector:42',
              'kind': 'caida',
              'cooldown_until':
                  fixedNow.add(const Duration(minutes: 26)).toIso8601String(),
              'source': 'pending',
            },
          ],
        });

        final fileStore = InMemoryFileStore(initialContent: legacyPlusSectorJson);
        final queueStore = OfflineReportQueueStore(store: fileStore);

        final loaded = await queueStore.load(nowUtc: fixedNow);
        expect(queueStore.lastLoadPurgedCorrupt, isFalse);
        expect(loaded.items, hasLength(3));
        expect(loaded.cooldowns, hasLength(3));

        final h3Item = loaded.items[0];
        expect(h3Item.id, 'spec003-h3');
        expect(h3Item.h3Index, validH3Res8);
        expect(h3Item.parroquiaId, isNull);
        expect(h3Item.sectorId, isNull);
        expect(h3Item.sectorNombre, isNull);

        final parroquiaItem = loaded.items[1];
        expect(parroquiaItem.id, 'spec003-parroquia');
        expect(parroquiaItem.parroquiaId, 7);
        expect(parroquiaItem.h3Index, isNull);
        expect(parroquiaItem.sectorId, isNull);

        final sectorItem = loaded.items[2];
        expect(sectorItem.id, 'spec004-sector');
        expect(sectorItem.sectorId, 42);
        expect(sectorItem.sectorNombre, 'Los Palos Grandes');
        expect(sectorItem.h3Index, isNull);
        expect(sectorItem.parroquiaId, isNull);

        // Volver a guardar y verificar schema_version = 1 y cero lat/lng/device_id.
        await queueStore.save(loaded);
        final reencoded = await fileStore.read();
        expect(reencoded, isNotNull);
        final decoded = jsonDecode(reencoded!) as Map<String, Object?>;
        expect(decoded['schema_version'], 1);
        expect(
          _containsJsonKeyRecursive(decoded, const {'lat', 'lng', 'device_id'}),
          isFalse,
        );

        // Exclusividad 1-de-3: un ítem con dos ubicaciones (sector_id + parroquia_id) se rechaza.
        final invalidDualLocationStore = InMemoryFileStore(
          initialContent: jsonEncode({
            'schema_version': 1,
            'items': [
              {
                'id': 'invalid-dual',
                'kind': 'caida',
                'parroquia_id': 7,
                'sector_id': 42,
                'saved_at': fixedNow.toIso8601String(),
                'retry_count': 0,
                'status': 'waiting',
                'cooldown_key': 'sector:42',
              },
            ],
            'cooldowns': const <Object?>[],
          }),
        );
        final invalidQueueStore = OfflineReportQueueStore(
          store: invalidDualLocationStore,
        );
        final invalidLoaded = await invalidQueueStore.load(nowUtc: fixedNow);
        expect(invalidQueueStore.lastLoadPurgedCorrupt, isTrue);
        expect(invalidLoaded.items, isEmpty);
      },
    );
  });
}
