import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_controller.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_models.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_ports.dart';
import 'package:bumpoelec_mobile/core/monetization/widgets/monetization_sheet.dart';
import 'package:bumpoelec_mobile/core/network/sectors_http_client.dart';
import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/sectors/data/sectors_local_cache.dart';
import 'package:bumpoelec_mobile/features/sectors/data/sectors_repository.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart';
import 'package:bumpoelec_mobile/features/sectors/presentation/sectors_view_model.dart';
import 'package:bumpoelec_mobile/features/sectors/presentation/widgets/recent_searches_section.dart';
import 'package:bumpoelec_mobile/features/sectors/presentation/widgets/sector_result_tile.dart';
import 'package:bumpoelec_mobile/features/sectors/presentation/widgets/sectors_search_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

class _MutableClock {
  _MutableClock(this.nowUtc);

  DateTime nowUtc;

  DateTime call() => nowUtc;

  void advance(Duration duration) {
    nowUtc = nowUtc.add(duration);
  }
}

class _FakeEntitlementStore implements EntitlementStore {
  EntitlementState _state = const EntitlementState();

  @override
  Future<EntitlementState> load() async => _state;

  @override
  Future<bool> save(EntitlementState state) async {
    _state = state;
    return true;
  }

  @override
  Future<void> clear() async {
    _state = const EntitlementState();
  }
}

class _FakeConsentClient implements ConsentClient {
  @override
  Future<ConsentStatus> resolveConsent({required Duration timeout}) async =>
      ConsentStatus.obtained;
}

class _FakeAppOpenAdClient implements AppOpenAdClient {
  @override
  bool get isAdLoaded => false;

  @override
  Future<bool> loadAd({required String adUnitId}) async => false;

  @override
  Future<bool> showAd() async => false;

  @override
  void disposeAd() {}
}

class _FakeBillingClient implements BillingClient {
  final StreamController<BillingPurchaseUpdate> _updates =
      StreamController<BillingPurchaseUpdate>.broadcast();

  @override
  Stream<BillingPurchaseUpdate> get purchaseUpdates => _updates.stream;

  @override
  Future<bool> isStoreAvailable() async => true;

  @override
  Future<PurchaseProductInfo?> queryProduct(String productId) async =>
      const PurchaseProductInfo(
        productId: 'remove_ads',
        formattedPrice: r'$2,99',
        title: 'Quitar anuncios',
        isAvailable: true,
      );

  @override
  Future<BillingPurchaseStatus> buyNonConsumable(String productId) async =>
      BillingPurchaseStatus.purchased;

  @override
  Future<BillingPurchaseStatus> restorePurchases(String productId) async =>
      BillingPurchaseStatus.restored;

  @override
  Future<bool> completePurchase(BillingPurchaseUpdate purchase) async => true;

  ReconciliationResult reconcileResult = ReconciliationResult.revokedByStore;

  @override
  Future<ReconciliationResult> reconcileEntitlement(String productId) async =>
      reconcileResult;

  @override
  void dispose() {
    unawaited(_updates.close());
  }
}

Map<String, Object?> _counts({
  int confirmado = 1,
  int probable = 2,
  int conLuz = 3,
  int celdas = 6,
}) => <String, Object?>{
  'sin_luz_confirmado': confirmado,
  'sin_luz_probable': probable,
  'con_luz': conLuz,
  'celdas_con_datos': celdas,
};

Map<String, Object?> _searchItemJson({
  required int id,
  required String nivel,
  required String nombre,
  String? tipoLugar,
  String? parroquiaNombre,
  String? municipioNombre,
  String? estadoNombre,
  String estado = 'sin_luz_confirmado',
  double pct = 75.0,
  int celdas = 6,
  String? ultimaActualizacion = '2026-12-20T11:30:00Z',
}) => <String, Object?>{
  'id': id,
  'nivel': nivel,
  'nombre': nombre,
  'tipo_lugar': ?tipoLugar,
  'es_poligono': true,
  'centroide': const <String, Object?>{'lat': 10.495, 'lng': -66.853},
  'h3_index': '88664d94b7fffff',
  if (parroquiaNombre != null) 'parroquia_id': 101,
  'parroquia_nombre': ?parroquiaNombre,
  if (municipioNombre != null) 'municipio_id': 10,
  'municipio_nombre': ?municipioNombre,
  if (estadoNombre != null) 'estado_id': 1,
  'estado_nombre': ?estadoNombre,
  'estado': estado,
  'conteos': _counts(celdas: celdas),
  'porcentaje_afectacion': pct,
  'ultima_actualizacion': ultimaActualizacion,
};

Map<String, Object?> _estadoJson({
  required int id,
  required String nombre,
  String estado = 'sin_luz_probable',
  double pct = 42.5,
  int celdas = 6,
  String? ultimaActualizacion = '2026-12-20T11:30:00Z',
}) => <String, Object?>{
  'id': id,
  'pcode': 'VE0$id',
  'nombre': nombre,
  'centroide': const <String, Object?>{'lat': 10.48, 'lng': -66.90},
  'h3_index': '87664d94bffffff',
  'estado': estado,
  'conteos': _counts(celdas: celdas),
  'porcentaje_afectacion': pct,
  'ultima_actualizacion': ultimaActualizacion,
};

Map<String, Object?> _municipioJson({
  required int id,
  int estadoId = 1,
  required String nombre,
}) => <String, Object?>{
  'id': id,
  'pcode': 'VE010$id',
  'estado_id': estadoId,
  'nombre': nombre,
  'centroide': const <String, Object?>{'lat': 10.488, 'lng': -66.879},
  'h3_index': '87664d94bffffff',
  'estado': 'con_luz',
  'conteos': _counts(),
  'porcentaje_afectacion': 10.0,
  'ultima_actualizacion': '2026-12-20T11:45:00Z',
};

Map<String, Object?> _parroquiaJson({
  required int id,
  int municipioId = 10,
  int estadoId = 1,
  required String nombre,
}) => <String, Object?>{
  'id': id,
  'pcode': 'VE01010$id',
  'municipio_id': municipioId,
  'estado_id': estadoId,
  'nombre': nombre,
  'centroide': const <String, Object?>{'lat': 10.495, 'lng': -66.87},
  'h3_index': '88664d94b7fffff',
  'estado': 'sin_luz_confirmado',
  'conteos': _counts(),
  'porcentaje_afectacion': 75.0,
  'ultima_actualizacion': '2026-12-20T11:50:00Z',
};

Map<String, Object?> _sectorJson({
  required int id,
  required String nombre,
  int parroquiaId = 100,
  String parroquiaNombre = 'Chacao',
  int municipioId = 10,
  String municipioNombre = 'Chacao',
  int estadoId = 1,
  String estadoNombre = 'Miranda',
}) => <String, Object?>{
  'id': id,
  'osm_key': 'way/$id',
  'nombre': nombre,
  'tipo_lugar': 'suburb',
  'es_poligono': true,
  'centroide': const <String, Object?>{'lat': 10.495, 'lng': -66.853},
  'h3_index': '88664d94b7fffff',
  'parroquia_id': parroquiaId,
  'parroquia_nombre': parroquiaNombre,
  'municipio_id': municipioId,
  'municipio_nombre': municipioNombre,
  'estado_id': estadoId,
  'estado_nombre': estadoNombre,
  'estado': 'sin_luz_probable',
  'conteos': _counts(),
  'porcentaje_afectacion': 40.0,
  'ultima_actualizacion': '2026-12-20T11:55:00Z',
};

http.Response _jsonResponse(Object payload, {int status = 200}) {
  return http.Response(
    jsonEncode(payload),
    status,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

SectorsViewModel _buildViewModel({
  required Future<http.Response> Function(http.Request request) handler,
  InMemoryFileStore? fileStore,
  _MutableClock? clock,
}) {
  final effectiveClock =
      clock ?? _MutableClock(DateTime.utc(2026, 12, 20, 12, 0));
  final httpClient = SectorsHttpClient(
    baseUrl: 'https://api.example.com',
    httpClient: MockClient(handler),
  );
  final cache = SectorsLocalCache(
    store: fileStore ?? InMemoryFileStore(),
    clock: effectiveClock.call,
  );
  final repo = SectorsRepository(
    httpClient: httpClient,
    localCache: cache,
    clock: effectiveClock.call,
  );
  return SectorsViewModel(repository: repo, clock: effectiveClock.call);
}

void main() {
  group('SectorResultTile y WCAG AA en claro y oscuro (RF-02.5, RF-09.1, RF-09.2)', () {
    testWidgets('muestra subtítulo jerárquico sin repetir estado_nombre en estado, icono + texto, % y Sin datos', (tester) async {
      final nowUtc = DateTime.utc(2026, 12, 20, 12, 0);
      final estadoItem = SectorSearchItem.tryFromJson(
        _searchItemJson(
          id: 1,
          nivel: 'estado',
          nombre: 'Miranda',
          estadoNombre: 'Miranda',
          estado: 'sin_datos',
          pct: 0.0,
          celdas: 0,
          ultimaActualizacion: null,
        ),
      )!;
      final sectorItem = SectorSearchItem.tryFromJson(
        _searchItemJson(
          id: 42,
          nivel: 'sector',
          nombre: 'Altamira',
          tipoLugar: 'suburb',
          parroquiaNombre: 'Chacao',
          municipioNombre: 'Chacao',
          estadoNombre: 'Miranda',
          estado: 'sin_luz_confirmado',
          pct: 80.0,
          celdas: 6,
        ),
      )!;

      for (final theme in <ThemeData>[
        BumpoelecTheme.light(),
        BumpoelecTheme.dark(),
      ]) {
        final scheme = theme.colorScheme;
        final palette =
            theme.extension<BumpoelecStatusPalette>() ??
            BumpoelecTheme.statusPalette(theme.brightness);
        expect(
          BumpoelecTheme.contrastRatio(scheme.onSurface, scheme.surface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(
            scheme.onSurfaceVariant,
            scheme.surface,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(
            scheme.onSurfaceVariant,
            scheme.surfaceContainerHighest,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(scheme.onPrimary, scheme.primary),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(scheme.primary, scheme.surface),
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
            palette.sinLuzProbable.badgeFgColor,
            scheme.surface,
          ),
          greaterThanOrEqualTo(4.5),
        );
        for (final visual in palette.all) {
          expect(
            BumpoelecTheme.contrastRatio(
              visual.badgeFgColor,
              visual.badgeBgColor,
            ),
            greaterThanOrEqualTo(4.5),
          );
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  SectorResultTile.searchItem(
                    item: estadoItem,
                    onSelectForMap: () {},
                    clock: () => nowUtc,
                  ),
                  const SizedBox(height: 12),
                  SectorResultTile.searchItem(
                    item: sectorItem,
                    onSelectForMap: () {},
                    clock: () => nowUtc,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Miranda'), findsOneWidget);
        expect(find.text('Estado'), findsOneWidget);
        expect(find.text('Sin datos'), findsAtLeastNWidgets(1));
        expect(find.byIcon(Icons.help_outline), findsOneWidget);

        expect(find.text('Altamira'), findsOneWidget);
        expect(find.text('Sector · suburb'), findsOneWidget);
        expect(find.text('Chacao · Chacao · Miranda'), findsOneWidget);
        expect(find.text('Sin luz confirmado'), findsOneWidget);
        expect(find.byIcon(Icons.power_off), findsOneWidget);
        expect(find.textContaining('80%'), findsOneWidget);

        final tileSize = tester.getSize(
          find.byKey(const Key('search-result-tile-sector-42')),
        );
        expect(tileSize.height, greaterThanOrEqualTo(48));
        expect(tileSize.width, greaterThanOrEqualTo(48));
      }
    });
  });

  group('RecentSearchesSection (RF-05.3, RF-09.2)', () {
    testWidgets('muestra recientes tipados y permite borrar individual y en bloque con áreas >= 48x48 dp', (tester) async {
      RecentQueryEntry? tappedQuery;
      RecentTerritoryEntry? tappedTerritory;
      int? removedIndex;
      var clearedAll = false;

      final recents = <RecentSearchEntry>[
        RecentQueryEntry(
          query: 'Chacao',
          usedAt: DateTime.utc(2026, 12, 20, 11, 0),
        ),
        RecentTerritoryEntry(
          nivel: SearchResultLevel.sector,
          id: 99,
          nombre: 'Los Palos Grandes',
          tipoLugar: 'suburb',
          parroquiaNombre: 'Chacao',
          municipioNombre: 'Chacao',
          estadoNombre: 'Miranda',
          usedAt: DateTime.utc(2026, 12, 20, 10, 30),
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: BumpoelecTheme.light(),
          home: Scaffold(
            body: RecentSearchesSection(
              recents: recents,
              onSelectQuery: (entry) => tappedQuery = entry,
              onSelectTerritory: (entry) => tappedTerritory = entry,
              onRemoveAt: (index) => removedIndex = index,
              onClearAll: () => clearedAll = true,
            ),
          ),
        ),
      );

      expect(find.text('Búsquedas recientes'), findsOneWidget);
      expect(find.text('Chacao'), findsOneWidget);
      expect(find.text('Los Palos Grandes'), findsOneWidget);
      expect(
        find.text('Sector · suburb · Chacao · Chacao · Miranda'),
        findsOneWidget,
      );

      final removeBtnSize = tester.getSize(
        find.byKey(const Key('remove-recent-0')),
      );
      final clearBtnSize = tester.getSize(
        find.byKey(const Key('clear-recents-button')),
      );
      expect(removeBtnSize.width, greaterThanOrEqualTo(48));
      expect(removeBtnSize.height, greaterThanOrEqualTo(48));
      expect(clearBtnSize.width, greaterThanOrEqualTo(48));
      expect(clearBtnSize.height, greaterThanOrEqualTo(48));

      await tester.tap(find.byKey(const Key('recent-item-0')));
      expect(tappedQuery?.query, 'Chacao');

      await tester.tap(find.byKey(const Key('recent-item-1')));
      expect(tappedTerritory?.id, 99);

      await tester.tap(find.byKey(const Key('remove-recent-1')));
      expect(removedIndex, 1);

      await tester.tap(find.byKey(const Key('clear-recents-button')));
      expect(clearedAll, isTrue);
    });
  });

  group('SectorsSearchSheet (RF-01.3, RF-02.1–05, RF-03.3–04, RF-04.2–04, RF-05.2–03, RF-09)', () {
    testWidgets('preserva texto y foco de TextEditingController/FocusNode ante cambio de tamaño y rotación fuera de LayoutBuilder', (tester) async {
      final vm = _buildViewModel(
        handler: (_) async => _jsonResponse({
          'items': <Object?>[],
          'page': 1,
          'limit': 20,
          'total': 0,
        }),
      );
      addTearDown(vm.dispose);

      Future<void> pumpAtSize(Size size) async {
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(size: size),
            child: MaterialApp(
              theme: BumpoelecTheme.light(),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: SectorsSearchSheet(viewModel: vm),
                ),
              ),
            ),
          ),
        );
      }

      await pumpAtSize(const Size(390, 800));
      await tester.pump();

      final inputFinder = find.byKey(const Key('sectors-search-input'));
      await tester.tap(inputFinder);
      await tester.enterText(inputFinder, 'Chaca');
      await tester.pump();

      final textFieldBefore = tester.widget<TextField>(inputFinder);
      expect(textFieldBefore.focusNode?.hasFocus, isTrue);
      expect(textFieldBefore.controller?.text, 'Chaca');

      // Simula rotación / split-screen cambiando restricciones del LayoutBuilder.
      await pumpAtSize(const Size(780, 360));
      await tester.pump();

      final textFieldAfter = tester.widget<TextField>(inputFinder);
      expect(textFieldAfter.controller, same(textFieldBefore.controller));
      expect(textFieldAfter.focusNode, same(textFieldBefore.focusNode));
      expect(textFieldAfter.controller?.text, 'Chaca');
      expect(textFieldAfter.focusNode?.hasFocus, isTrue);

      await tester.pump(const Duration(milliseconds: 350));
    });

    testWidgets('con < 2 chars no dispara HTTP y muestra recientes eliminables individualmente y en bloque; > 100 chars avisa truncamiento', (tester) async {
      final fileStore = InMemoryFileStore();
      final cache = SectorsLocalCache(store: fileStore);
      await cache.addRecentQuery('Altamira');
      await cache.addRecentTerritory(
        RecentTerritoryEntry(
          nivel: SearchResultLevel.parroquia,
          id: 100,
          nombre: 'Chacao',
          municipioNombre: 'Chacao',
          estadoNombre: 'Miranda',
          centroide: const GeoPoint(lat: 10.495, lng: -66.87),
          usedAt: DateTime.utc(2026, 12, 20, 11, 0),
        ),
      );

      var searchCalls = 0;
      final vm = _buildViewModel(
        fileStore: fileStore,
        handler: (request) async {
          if (request.url.path == '/api/v1/sectors/search') {
            searchCalls += 1;
          }
          return _jsonResponse({
            'items': <Object?>[],
            'page': 1,
            'limit': 20,
            'total': 0,
          });
        },
      );
      addTearDown(vm.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: BumpoelecTheme.dark(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SectorsSearchSheet(viewModel: vm),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Altamira'), findsOneWidget);
      expect(find.text('Chacao'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('sectors-search-input')),
        ' a ',
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(searchCalls, 0);
      expect(find.text('Altamira'), findsOneWidget);

      await tester.tap(find.byKey(const Key('remove-recent-0')));
      await tester.pumpAndSettle();
      expect(vm.state.recents, hasLength(1));

      await tester.tap(find.byKey(const Key('clear-recents-button')));
      await tester.pumpAndSettle();
      expect(vm.state.recents, isEmpty);

      final longQuery = List<String>.filled(115, 'x').join();
      await tester.enterText(
        find.byKey(const Key('sectors-search-input')),
        longQuery,
      );
      await tester.pump();
      expect(
        find.byKey(const Key('sectors-query-truncated-notice')),
        findsOneWidget,
      );
      expect(find.text('100/100'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(searchCalls, 1);
    });

    testWidgets('paginación conserva resultados ante error en page > 1 y permite reintentar', (tester) async {
      var failPageTwo = true;
      final vm = _buildViewModel(
        handler: (request) async {
          final page = int.parse(request.url.queryParameters['page'] ?? '1');
          if (page == 1) {
            return _jsonResponse({
              'items': List<Object?>.generate(
                20,
                (i) => _searchItemJson(
                  id: i + 1,
                  nivel: 'sector',
                  nombre: 'Sector ${i + 1}',
                  tipoLugar: 'suburb',
                  parroquiaNombre: 'Chacao',
                  municipioNombre: 'Chacao',
                  estadoNombre: 'Miranda',
                ),
              ),
              'page': 1,
              'limit': 20,
              'total': 25,
            });
          }
          if (failPageTwo) {
            return _jsonResponse({'error': 'fail'}, status: 500);
          }
          return _jsonResponse({
            'items': <Object?>[
              _searchItemJson(
                id: 21,
                nivel: 'sector',
                nombre: 'Sector 21',
                tipoLugar: 'suburb',
                parroquiaNombre: 'Chacao',
                municipioNombre: 'Chacao',
                estadoNombre: 'Miranda',
              ),
            ],
            'page': 2,
            'limit': 20,
            'total': 21,
          });
        },
      );
      addTearDown(vm.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: BumpoelecTheme.light(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SectorsSearchSheet(
                viewModel: vm,
                maxHeight: 620,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('sectors-search-input')),
        'Sector',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      expect(vm.state.searchResults.items, hasLength(20));

      final sheetScrollable = find.descendant(
        of: find.byKey(const Key('sectors-sheet-scroll-view')),
        matching: find.byType(Scrollable),
      ).first;
      final loadMoreBtn = find.byKey(const Key('sectors-load-more-button'));
      await tester.scrollUntilVisible(
        loadMoreBtn,
        150,
        maxScrolls: 50,
        scrollable: sheetScrollable,
      );
      await tester.pumpAndSettle();

      expect(loadMoreBtn, findsOneWidget);
      await tester.tap(loadMoreBtn);
      await tester.pumpAndSettle();

      expect(vm.state.searchResults.items, hasLength(20));
      expect(find.byKey(const Key('sectors-load-more-error')), findsOneWidget);
      expect(find.text(SectorErrorMessages.serverError), findsOneWidget);

      failPageTwo = false;
      final retryBtn = find.byKey(
        const Key('sectors-load-more-retry-button'),
      );
      await tester.drag(sheetScrollable, const Offset(0, -180));
      await tester.pumpAndSettle();
      await tester.tap(retryBtn);
      await tester.pumpAndSettle();

      expect(vm.state.searchResults.items, hasLength(21));
      expect(find.byKey(const Key('sectors-load-more-error')), findsNothing);
    });

    testWidgets('búsqueda maneja error HTTP con Reintentar, estado vacío y selección directa en mapa desde búsqueda o exploración', (tester) async {
      var failSearch = true;
      SectorSheetSelection? selectedOnMap;
      final vm = _buildViewModel(
        handler: (request) async {
          if (request.url.path == '/api/v1/sectors/search') {
            if (failSearch) {
              return _jsonResponse({'error': 'boom'}, status: 500);
            }
            final q = request.url.queryParameters['q'] ?? '';
            if (q == 'NoExiste') {
              return _jsonResponse({
                'items': <Object?>[],
                'page': 1,
                'limit': 20,
                'total': 0,
              });
            }
            return _jsonResponse({
              'items': <Object?>[
                _searchItemJson(
                  id: 55,
                  nivel: 'sector',
                  nombre: 'Los Dos Caminos',
                  tipoLugar: 'suburb',
                  parroquiaNombre: 'Leoncio Martínez',
                  municipioNombre: 'Sucre',
                  estadoNombre: 'Miranda',
                ),
              ],
              'page': 1,
              'limit': 20,
              'total': 1,
            });
          }
          return _jsonResponse({
            'items': <Object?>[_estadoJson(id: 1, nombre: 'Miranda')],
          });
        },
      );
      addTearDown(vm.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: BumpoelecTheme.light(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SectorsSearchSheet(
                viewModel: vm,
                onSelectTerritory: (sel) => selectedOnMap = sel,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('sectors-search-input')),
        'Los Dos',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('sectors-search-error-banner')), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const Key('sectors-search-retry-button'))),
        isA<Size>()
            .having((s) => s.width, 'width', greaterThanOrEqualTo(48))
            .having((s) => s.height, 'height', greaterThanOrEqualTo(48)),
      );
      expect(
        tester.getSize(find.byKey(const Key('sectors-mode-search-button'))),
        isA<Size>()
            .having((s) => s.width, 'width', greaterThanOrEqualTo(48))
            .having((s) => s.height, 'height', greaterThanOrEqualTo(48)),
      );
      expect(
        tester.getSize(find.byKey(const Key('sectors-mode-browse-button'))),
        isA<Size>()
            .having((s) => s.width, 'width', greaterThanOrEqualTo(48))
            .having((s) => s.height, 'height', greaterThanOrEqualTo(48)),
      );
      expect(
        find.bySemanticsLabel('Buscar sector, urbanización o parroquia'),
        findsOneWidget,
      );
      failSearch = false;
      await tester.tap(find.byKey(const Key('sectors-search-retry-button')));
      await tester.pumpAndSettle();

      final resultTile = find.byKey(const Key('search-result-tile-sector-55'));
      expect(resultTile, findsOneWidget);
      await tester.tap(resultTile);
      await tester.pump();
      expect(selectedOnMap?.id, 55);
      expect(selectedOnMap?.nivel, SearchResultLevel.sector);

      await tester.enterText(
        find.byKey(const Key('sectors-search-input')),
        'NoExiste',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sectors-search-empty-state')), findsOneWidget);

      await tester.tap(find.text('Explorar por estado'));
      await tester.pumpAndSettle();
      final mapBtn = find.byKey(const Key('browse-view-on-map-estado-1'));
      expect(tester.getSize(mapBtn).width, greaterThanOrEqualTo(48));
      expect(tester.getSize(mapBtn).height, greaterThanOrEqualTo(48));
      await tester.tap(mapBtn);
      await tester.pump();
      expect(selectedOnMap?.id, 1);
      expect(selectedOnMap?.nivel, SearchResultLevel.estado);
    });

    testWidgets('navegación jerárquica respeta orden del servidor, breadcrumbs, retroceso y estado vacío de parroquia con reporte directo', (tester) async {
      TerritorialParroquiaSummary? reportedParroquia;
      SectorSheetSelection? selectedOnMap;

      final vm = _buildViewModel(
        handler: (request) async {
          switch (request.url.path) {
            case '/api/v1/territories/estados':
              return _jsonResponse({
                'items': <Object?>[
                  _estadoJson(id: 2, nombre: 'Zulia'),
                  _estadoJson(id: 1, nombre: 'Amazonas'),
                ],
              });
            case '/api/v1/territories/estados/2/municipios':
              return _jsonResponse({
                'items': <Object?>[
                  _municipioJson(id: 20, estadoId: 2, nombre: 'Maracaibo'),
                ],
              });
            case '/api/v1/territories/municipios/20/parroquias':
              return _jsonResponse({
                'items': <Object?>[
                  _parroquiaJson(
                    id: 200,
                    municipioId: 20,
                    estadoId: 2,
                    nombre: 'Olegario Villalobos',
                  ),
                  _parroquiaJson(
                    id: 201,
                    municipioId: 20,
                    estadoId: 2,
                    nombre: 'Coquivacoa',
                  ),
                ],
              });
            case '/api/v1/territories/parroquias/200/sectores':
              return _jsonResponse({
                'items': <Object?>[
                  _sectorJson(
                    id: 300,
                    nombre: 'La Lago',
                    parroquiaId: 200,
                    parroquiaNombre: 'Olegario Villalobos',
                    municipioId: 20,
                    municipioNombre: 'Maracaibo',
                    estadoId: 2,
                    estadoNombre: 'Zulia',
                  ),
                ],
              });
            case '/api/v1/territories/parroquias/201/sectores':
              return _jsonResponse({'items': <Object?>[]});
            default:
              return _jsonResponse({'items': <Object?>[]}, status: 404);
          }
        },
      );
      addTearDown(vm.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: BumpoelecTheme.light(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SectorsSearchSheet(
                viewModel: vm,
                maxHeight: 640,
                onSelectTerritory: (sel) => selectedOnMap = sel,
                onReportInParroquia: (parroquia) =>
                    reportedParroquia = parroquia,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('sectors-mode-browse-button')));
      await tester.pumpAndSettle();

      // Orden exacto del servidor: Zulia antes de Amazonas.
      final zuliaTop = tester
          .getTopLeft(find.byKey(const Key('browse-tile-estado-2')))
          .dy;
      final amazonasTop = tester
          .getTopLeft(find.byKey(const Key('browse-tile-estado-1')))
          .dy;
      expect(zuliaTop, lessThan(amazonasTop));

      // Descender a Municipios de Zulia.
      await tester.tap(find.byKey(const Key('browse-tile-estado-2')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sectors-breadcrumb-municipios')), findsOneWidget);
      expect(find.text('Maracaibo'), findsAtLeastNWidgets(1));

      // Descender a Parroquias de Maracaibo.
      await tester.tap(find.byKey(const Key('browse-tile-municipio-20')));
      await tester.pumpAndSettle();
      expect(find.text('Olegario Villalobos'), findsAtLeastNWidgets(1));
      expect(find.text('Coquivacoa'), findsAtLeastNWidgets(1));

      // Descender a Sectores de Olegario Villalobos.
      await tester.tap(find.byKey(const Key('browse-tile-parroquia-200')));
      await tester.pumpAndSettle();
      expect(find.text('La Lago'), findsOneWidget);

      // Retroceder un nivel y abrir Coquivacoa (sin sectores -> estado vacío).
      await tester.tap(find.byKey(const Key('sectors-browse-back-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('browse-tile-parroquia-201')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('sectors-empty-parroquia-state')),
        findsOneWidget,
      );
      final reportBtn = find.byKey(
        const Key('sectors-empty-parroquia-report-button'),
      );
      final viewMapBtn = find.byKey(
        const Key('sectors-empty-parroquia-view-map-button'),
      );
      expect(tester.getSize(reportBtn).height, greaterThanOrEqualTo(48));
      expect(tester.getSize(viewMapBtn).height, greaterThanOrEqualTo(48));

      await tester.tap(reportBtn);
      await tester.pump();
      expect(reportedParroquia?.id, 201);

      await tester.tap(viewMapBtn);
      await tester.pump();
      expect(selectedOnMap?.id, 201);
      expect(selectedOnMap?.nivel, SearchResultLevel.parroquia);
    });

    testWidgets('muestra indicador offline con antigüedad y botón Reintentar; sin overflow con teclado virtual y escalado de fuente', (tester) async {
      final clock = _MutableClock(DateTime.utc(2026, 12, 20, 12, 0));
      final fileStore = InMemoryFileStore();

      // Precarga catálogo vencido en caché para simular arranque offline.
      final seedCache = SectorsLocalCache(
        store: fileStore,
        clock: clock.call,
      );
      await seedCache.put(
        key: SectorsLocalCache.estadosKey(),
        kind: SectorsCacheKind.catalog,
        payload: jsonEncode(<String, Object?>{
          'items': <Object?>[
            _estadoJson(id: 1, nombre: 'Miranda'),
          ],
        }),
      );
      clock.advance(const Duration(minutes: 6));

      var isOffline = true;
      final vm = _buildViewModel(
        fileStore: fileStore,
        clock: clock,
        handler: (_) async {
          if (isOffline) {
            throw const SocketException('Sin red');
          }
          return _jsonResponse({
            'items': <Object?>[
              _estadoJson(id: 1, nombre: 'Miranda'),
            ],
          });
        },
      );
      addTearDown(vm.dispose);

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 640),
            viewInsets: EdgeInsets.only(bottom: 240),
            textScaler: TextScaler.linear(1.8),
          ),
          child: MaterialApp(
            theme: BumpoelecTheme.dark(),
            home: Scaffold(
              resizeToAvoidBottomInset: false,
              body: Align(
                alignment: Alignment.bottomCenter,
                child: SectorsSearchSheet(
                  viewModel: vm,
                  onClose: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const Key('sectors-mode-browse-button')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(
        find.byKey(const Key('sectors-browse-offline-banner')),
        findsOneWidget,
      );
      expect(find.textContaining('sin conexión'), findsOneWidget);
      expect(find.textContaining('6 min'), findsOneWidget);

      isOffline = false;
      await tester.tap(
        find.byKey(const Key('sectors-browse-offline-retry-button')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('sectors-browse-offline-banner')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('MonetizationSheet (RF-11.4, RF-13.1, RF-09)', () {
    testWidgets('permanece oculta si MONETIZATION_ENABLED == false y visible cuando es true', (tester) async {
      final disabledController = MonetizationController(
        config: const AppConfig(monetizationEnabled: false),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: BumpoelecTheme.light(),
          home: Scaffold(
            body: MonetizationSheet(controller: disabledController),
          ),
        ),
      );
      expect(find.byKey(const Key('monetization-sheet')), findsNothing);
      disabledController.dispose();

      final enabledController = MonetizationController(
        config: const AppConfig(monetizationEnabled: true),
        entitlementStore: _FakeEntitlementStore(),
        consentClient: _FakeConsentClient(),
        appOpenAdClient: _FakeAppOpenAdClient(),
        billingClient: _FakeBillingClient(),
      );
      await enabledController.initialize();

      await tester.pumpWidget(
        MaterialApp(
          theme: BumpoelecTheme.dark(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: MonetizationSheet(
                controller: enabledController,
                onClose: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('monetization-sheet')), findsOneWidget);
      expect(find.byKey(const Key('monetization-buy-button')), findsOneWidget);
      enabledController.dispose();
    });
  });
}
