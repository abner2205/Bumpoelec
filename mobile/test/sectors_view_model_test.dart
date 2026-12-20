import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/network/sectors_http_client.dart';
import 'package:bumpoelec_mobile/features/sectors/data/sectors_local_cache.dart';
import 'package:bumpoelec_mobile/features/sectors/data/sectors_repository.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart';
import 'package:bumpoelec_mobile/features/sectors/presentation/sectors_view_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _MutableClock {
  _MutableClock(this.nowUtc);

  DateTime nowUtc;

  DateTime call() => nowUtc;

  void advance(Duration duration) {
    nowUtc = nowUtc.add(duration);
  }
}

class _FakeTimer implements Timer {
  _FakeTimer({
    required this.duration,
    required this._callback,
    required this.onCancel,
  });

  final Duration duration;
  final void Function() _callback;
  final void Function(_FakeTimer timer) onCancel;
  bool _isActive = true;
  int _tick = 0;

  bool get isCancelled => !_isActive && _tick == 0;

  @override
  void cancel() {
    if (!_isActive) return;
    _isActive = false;
    onCancel(this);
  }

  @override
  bool get isActive => _isActive;

  @override
  int get tick => _tick;

  void fire() {
    if (!_isActive) return;
    _isActive = false;
    _tick += 1;
    _callback();
  }
}

class _FakeTimerScheduler {
  final List<_FakeTimer> created = <_FakeTimer>[];
  final List<_FakeTimer> active = <_FakeTimer>[];

  Timer call(Duration duration, void Function() callback) {
    late _FakeTimer timer;
    timer = _FakeTimer(
      duration: duration,
      callback: () {
        active.remove(timer);
        callback();
      },
      onCancel: active.remove,
    );
    created.add(timer);
    active.add(timer);
    return timer;
  }

  void fireLatest() {
    expect(active, isNotEmpty, reason: 'Expected an active debounce timer');
    active.last.fire();
  }

  int get activeCount => active.length;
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

Map<String, Object?> _estadoJson({
  required int id,
  required String nombre,
}) => <String, Object?>{
  'id': id,
  'pcode': 'VE0$id',
  'nombre': nombre,
  'centroide': const <String, Object?>{'lat': 10.4806, 'lng': -66.9036},
  'h3_index': '87664d94bffffff',
  'estado': 'sin_luz_probable',
  'conteos': _counts(),
  'porcentaje_afectacion': 50.0,
  'ultima_actualizacion': '2026-12-20T11:30:00Z',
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
  'centroide': const <String, Object?>{'lat': 10.488, 'lng': -66.8792},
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
  int municipioId = 10,
  int estadoId = 1,
}) => <String, Object?>{
  'id': id,
  'osm_key': 'way/$id',
  'nombre': nombre,
  'tipo_lugar': 'suburb',
  'es_poligono': true,
  'centroide': const <String, Object?>{'lat': 10.4905, 'lng': -66.8675},
  'h3_index': '88664d94b7fffff',
  'parroquia_id': parroquiaId,
  'parroquia_nombre': 'El Recreo',
  'municipio_id': municipioId,
  'municipio_nombre': 'Libertador',
  'estado_id': estadoId,
  'estado_nombre': 'Distrito Capital',
  'estado': 'sin_luz_probable',
  'conteos': _counts(),
  'porcentaje_afectacion': 40.0,
  'ultima_actualizacion': '2026-12-20T11:55:00Z',
};

Map<String, Object?> _searchItemJson({
  required int id,
  required String nivel,
  required String nombre,
}) => <String, Object?>{
  'id': id,
  'nivel': nivel,
  'nombre': nombre,
  if (nivel == 'sector') 'tipo_lugar': 'suburb',
  if (nivel == 'sector') 'es_poligono': true,
  'centroide': const <String, Object?>{'lat': 10.4905, 'lng': -66.8675},
  'h3_index': '88664d94b7fffff',
  'parroquia_id': 100,
  'parroquia_nombre': 'El Recreo',
  'municipio_id': 10,
  'municipio_nombre': 'Libertador',
  'estado_id': 1,
  'estado_nombre': 'Distrito Capital',
  'estado': 'sin_luz_probable',
  'conteos': _counts(),
  'porcentaje_afectacion': 45.0,
  'ultima_actualizacion': '2026-12-20T11:55:00Z',
};

http.Response _jsonOk(Object body) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  200,
  headers: const <String, String>{
    'content-type': 'application/json; charset=utf-8',
  },
);

http.Response _jsonError(int statusCode, String rawMessage) =>
    http.Response.bytes(
      utf8.encode(jsonEncode(<String, Object?>{
        'error': <String, Object?>{'message': rawMessage},
      })),
      statusCode,
      headers: const <String, String>{
        'content-type': 'application/json; charset=utf-8',
      },
    );

Future<void> _flushMicrotasks([int count = 6]) async {
  for (var i = 0; i < count; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late _MutableClock clock;
  late _FakeTimerScheduler timers;
  late InMemoryFileStore store;
  late SectorsLocalCache cache;

  setUp(() {
    clock = _MutableClock(DateTime.utc(2026, 12, 20, 12, 0, 0));
    timers = _FakeTimerScheduler();
    store = InMemoryFileStore();
    cache = SectorsLocalCache(store: store, clock: clock.call);
  });

  SectorsViewModel buildViewModel(
    Future<http.Response> Function(http.Request request) handler,
  ) {
    final client = SectorsHttpClient(
      baseUrl: 'https://api.example.com',
      httpClient: MockClient(handler),
    );
    final repo = SectorsRepository(
      httpClient: client,
      localCache: cache,
      clock: clock.call,
    );
    return SectorsViewModel(
      repository: repo,
      timerFactory: timers.call,
      clock: clock.call,
    );
  }

  group('SectorsViewModel - consulta corta, normalización y debounce', () {
    test(
      'consulta vacía o < 2 chars tras trim no dispara HTTP y muestra recientes',
      () async {
        var httpCalls = 0;
        final vm = buildViewModel((request) async {
          httpCalls++;
          return _jsonOk(<String, Object?>{
            'items': const <Object?>[],
            'page': 1,
            'limit': 20,
            'total': 0,
          });
        });
        addTearDown(vm.dispose);

        await vm.recordRecentQuery('Chacaíto');
        expect(vm.state.shouldShowRecents, isTrue);
        expect(vm.state.recents, hasLength(1));

        for (final input in const <String>['', '   ', 'a', ' a ', '\tZ\n']) {
          vm.onQueryChanged(input);
          await _flushMicrotasks();
        }

        expect(timers.created, isEmpty);
        expect(httpCalls, 0);
        expect(vm.state.shouldShowRecents, isTrue);
        expect(vm.state.hasSearched, isFalse);
        expect(vm.state.isSearching, isFalse);
        expect(vm.state.searchResults.items, isEmpty);
      },
    );

    test(
      'normaliza espacios múltiples y trunca consultas > 100 chars con aviso',
      () async {
        final capturedQueries = <String>[];
        final vm = buildViewModel((request) async {
          capturedQueries.add(request.url.queryParameters['q'] ?? '');
          return _jsonOk(<String, Object?>{
            'items': <Object?>[
              _searchItemJson(id: 1, nivel: 'sector', nombre: '23 de Enero'),
            ],
            'page': 1,
            'limit': 20,
            'total': 1,
          });
        });
        addTearDown(vm.dispose);

        vm.onQueryChanged('  23   de   Enero  ');
        expect(timers.created.single.duration, const Duration(milliseconds: 300));
        timers.fireLatest();
        await _flushMicrotasks();

        expect(capturedQueries, <String>['23 de Enero']);
        expect(vm.state.queryWasTruncated, isFalse);
        expect(vm.state.queryTruncationNotice, isNull);

        final longInput = List<String>.filled(120, 'a').join();
        vm.onQueryChanged(longInput);
        expect(vm.state.queryWasTruncated, isTrue);
        expect(vm.state.normalizedQuery.query.length, 100);
        expect(
          vm.state.queryTruncationNotice,
          SectorErrorMessages.queryTruncatedNotice,
        );
        timers.fireLatest();
        await _flushMicrotasks();

        expect(capturedQueries.last.length, 100);
      },
    );

    test(
      'debounce exacto de 300 ms colapsa múltiples teclas rápidas en 1 sola petición HTTP',
      () async {
        final requests = <Uri>[];
        final vm = buildViewModel((request) async {
          requests.add(request.url);
          return _jsonOk(<String, Object?>{
            'items': <Object?>[
              _searchItemJson(id: 10, nivel: 'sector', nombre: 'Caracas'),
            ],
            'page': 1,
            'limit': 20,
            'total': 1,
          });
        });
        addTearDown(vm.dispose);

        vm.onQueryChanged('c');
        expect(timers.activeCount, 0);

        vm.onQueryChanged('ca');
        expect(timers.activeCount, 1);
        expect(timers.active.single.duration, const Duration(milliseconds: 300));

        vm.onQueryChanged('car');
        vm.onQueryChanged('cara');
        vm.onQueryChanged('  caracas  ');

        expect(timers.activeCount, 1);
        expect(requests, isEmpty);

        timers.fireLatest();
        await _flushMicrotasks();

        expect(requests, hasLength(1));
        expect(requests.single.path, '/api/v1/sectors/search');
        expect(requests.single.queryParameters['q'], 'caracas');
        expect(requests.single.queryParameters['page'], '1');
        expect(requests.single.queryParameters['limit'], '20');
        expect(vm.state.searchResults.items.single.nombre, 'Caracas');
      },
    );
  });

  group('SectorsViewModel - stale responses', () {
    test(
      'descarta respuesta tardía de búsqueda anterior cuando responde primero la vigente',
      () async {
        final firstCompleter = Completer<http.Response>();
        final secondCompleter = Completer<http.Response>();

        final vm = buildViewModel((request) {
          final q = request.url.queryParameters['q'];
          if (q == 'car') return firstCompleter.future;
          if (q == 'caracas') return secondCompleter.future;
          throw StateError('Unexpected query: $q');
        });
        addTearDown(vm.dispose);

        vm.onQueryChanged('car');
        timers.fireLatest();
        await _flushMicrotasks(2);
        expect(vm.state.isSearching, isTrue);

        vm.onQueryChanged('caracas');
        timers.fireLatest();
        await _flushMicrotasks(2);

        secondCompleter.complete(
          _jsonOk(<String, Object?>{
            'items': <Object?>[
              _searchItemJson(id: 2, nivel: 'sector', nombre: 'Caracas Centro'),
            ],
            'page': 1,
            'limit': 20,
            'total': 1,
          }),
        );
        await _flushMicrotasks();

        expect(vm.state.isSearching, isFalse);
        expect(vm.state.searchResults.items.single.nombre, 'Caracas Centro');

        // Ahora llega la respuesta vieja de 'car' y debe descartarse.
        firstCompleter.complete(
          _jsonOk(<String, Object?>{
            'items': <Object?>[
              _searchItemJson(id: 1, nivel: 'sector', nombre: 'Carupano Viejo'),
            ],
            'page': 1,
            'limit': 20,
            'total': 1,
          }),
        );
        await _flushMicrotasks();

        expect(vm.state.searchResults.items.single.nombre, 'Caracas Centro');
        expect(vm.state.searchResults.items, hasLength(1));
      },
    );

    test(
      'descarta respuesta en vuelo cuando el usuario borra a < 2 chars o cierra la hoja',
      () async {
        final firstCompleter = Completer<http.Response>();
        final secondCompleter = Completer<http.Response>();
        var callCount = 0;

        final vm = buildViewModel((request) {
          callCount++;
          return callCount == 1
              ? firstCompleter.future
              : secondCompleter.future;
        });
        addTearDown(vm.dispose);

        vm.onQueryChanged('chacaito');
        timers.fireLatest();
        await _flushMicrotasks(2);
        expect(vm.state.isSearching, isTrue);

        // Usuario reduce la consulta a 1 char.
        vm.onQueryChanged('c');
        expect(vm.state.shouldShowRecents, isTrue);
        expect(vm.state.isSearching, isFalse);

        firstCompleter.complete(
          _jsonOk(<String, Object?>{
            'items': <Object?>[
              _searchItemJson(id: 99, nivel: 'sector', nombre: 'Chacaíto'),
            ],
            'page': 1,
            'limit': 20,
            'total': 1,
          }),
        );
        await _flushMicrotasks();

        expect(vm.state.shouldShowRecents, isTrue);
        expect(vm.state.searchResults.items, isEmpty);

        // Segunda petición en vuelo y cierre de hoja.
        vm.onQueryChanged('altamira');
        timers.fireLatest();
        await _flushMicrotasks(2);
        expect(vm.state.isSearching, isTrue);

        vm.onSheetClosed();
        expect(vm.state.isSearching, isFalse);
        expect(timers.activeCount, 0);

        secondCompleter.complete(
          _jsonOk(<String, Object?>{
            'items': <Object?>[
              _searchItemJson(id: 100, nivel: 'sector', nombre: 'Altamira'),
            ],
            'page': 1,
            'limit': 20,
            'total': 1,
          }),
        );
        await _flushMicrotasks();

        expect(vm.state.searchResults.items, isEmpty);
        expect(vm.state.hasSearched, isFalse);
      },
    );

    test(
      'descarta página adicional tardía cuando cambia la consulta',
      () async {
        final page2Completer = Completer<http.Response>();
        final vm = buildViewModel((request) {
          final q = request.url.queryParameters['q'];
          final page = request.url.queryParameters['page'];
          if (q == 'san' && page == '1') {
            return Future<http.Response>.value(
              _jsonOk(<String, Object?>{
                'items': <Object?>[
                  _searchItemJson(id: 1, nivel: 'sector', nombre: 'San Blas'),
                ],
                'page': 1,
                'limit': 20,
                'total': 2,
              }),
            );
          }
          if (q == 'san' && page == '2') {
            return page2Completer.future;
          }
          return Future<http.Response>.value(
            _jsonOk(<String, Object?>{
              'items': <Object?>[
                _searchItemJson(id: 50, nivel: 'sector', nombre: 'Valencia'),
              ],
              'page': 1,
              'limit': 20,
              'total': 1,
            }),
          );
        });
        addTearDown(vm.dispose);

        vm.onQueryChanged('san');
        timers.fireLatest();
        await _flushMicrotasks();

        final nextPageFuture = vm.loadNextPage();
        await _flushMicrotasks(2);
        expect(vm.state.isLoadingMore, isTrue);

        vm.onQueryChanged('valencia');
        timers.fireLatest();
        await _flushMicrotasks();

        page2Completer.complete(
          _jsonOk(<String, Object?>{
            'items': <Object?>[
              _searchItemJson(id: 2, nivel: 'sector', nombre: 'San Diego'),
            ],
            'page': 2,
            'limit': 20,
            'total': 2,
          }),
        );
        await nextPageFuture;
        await _flushMicrotasks();

        expect(vm.state.searchResults.items, hasLength(1));
        expect(vm.state.searchResults.items.single.nombre, 'Valencia');
        expect(vm.state.isLoadingMore, isFalse);
      },
    );
  });

  group('SectorsViewModel - paginación, deduplicación y error en page > 1', () {
    test(
      'pagina bajo demanda con limit=20, deduplica por (nivel, id) y evita cargas duplicadas',
      () async {
        final page2Completer = Completer<http.Response>();
        final requestedPages = <String>[];

        final vm = buildViewModel((request) {
          final page = request.url.queryParameters['page'] ?? '';
          final limit = request.url.queryParameters['limit'] ?? '';
          expect(limit, '20');
          requestedPages.add(page);
          if (page == '1') {
            return Future<http.Response>.value(
              _jsonOk(<String, Object?>{
                'items': <Object?>[
                  _searchItemJson(id: 1, nivel: 'sector', nombre: 'Sector Uno'),
                  _searchItemJson(id: 1, nivel: 'parroquia', nombre: 'Parroquia Uno'),
                ],
                'page': 1,
                'limit': 20,
                'total': 4,
              }),
            );
          }
          if (page == '2') {
            return page2Completer.future;
          }
          return Future<http.Response>.value(
            _jsonOk(<String, Object?>{
              'items': const <Object?>[],
              'page': 3,
              'limit': 20,
              'total': 4,
            }),
          );
        });
        addTearDown(vm.dispose);

        vm.onQueryChanged('uno');
        timers.fireLatest();
        await _flushMicrotasks();

        expect(vm.state.searchResults.items, hasLength(2));
        expect(vm.state.searchResults.hasMore, isTrue);

        // Dos llamadas seguidas solo disparan una petición HTTP de página 2.
        final f1 = vm.loadNextPage();
        final f2 = vm.loadNextPage();
        await _flushMicrotasks(2);
        expect(requestedPages, <String>['1', '2']);

        // Page 2 repite (sector, 1) y trae un ítem nuevo.
        page2Completer.complete(
          _jsonOk(<String, Object?>{
            'items': <Object?>[
              _searchItemJson(id: 1, nivel: 'sector', nombre: 'Sector Duplicado'),
              _searchItemJson(id: 2, nivel: 'sector', nombre: 'Sector Dos'),
            ],
            'page': 2,
            'limit': 20,
            'total': 4,
          }),
        );
        await Future.wait(<Future<void>>[f1, f2]);

        expect(vm.state.searchResults.items, hasLength(3));
        expect(vm.state.searchResults.items.first.nombre, 'Sector Uno');
        expect(vm.state.searchResults.items.last.nombre, 'Sector Dos');
        expect(vm.state.searchResults.accumulatedRawCount, 4);
        expect(vm.state.searchResults.hasMore, isFalse);

        // Llamar loadNextPage cuando hasMore == false no dispara HTTP.
        await vm.loadNextPage();
        expect(requestedPages, <String>['1', '2']);
      },
    );

    test(
      'detiene paginación cuando pageItems está vacío o rawCount >= total (con ítems malformados)',
      () async {
        final vm = buildViewModel((request) async {
          final q = request.url.queryParameters['q'];
          final page = request.url.queryParameters['page'];
          if (q == 'malformado') {
            return _jsonOk(<String, Object?>{
              'items': <Object?>[
                _searchItemJson(id: 1, nivel: 'sector', nombre: 'Válido'),
                const <String, Object?>{'id': -5, 'nivel': 'invalido'},
              ],
              'page': 1,
              'limit': 20,
              'total': 2,
            });
          }
          if (q == 'vacio' && page == '1') {
            return _jsonOk(<String, Object?>{
              'items': <Object?>[
                _searchItemJson(id: 1, nivel: 'sector', nombre: 'Primero'),
              ],
              'page': 1,
              'limit': 20,
              'total': 10,
            });
          }
          return _jsonOk(<String, Object?>{
            'items': const <Object?>[],
            'page': 2,
            'limit': 20,
            'total': 10,
          });
        });
        addTearDown(vm.dispose);

        vm.onQueryChanged('malformado');
        timers.fireLatest();
        await _flushMicrotasks();

        expect(vm.state.searchResults.items, hasLength(1));
        expect(vm.state.searchResults.accumulatedRawCount, 2);
        expect(vm.state.searchResults.hasMore, isFalse);

        vm.onQueryChanged('vacio');
        timers.fireLatest();
        await _flushMicrotasks();
        expect(vm.state.searchResults.hasMore, isTrue);

        await vm.loadNextPage();
        expect(vm.state.searchResults.hasMore, isFalse);
        expect(vm.state.searchResults.items, hasLength(1));
      },
    );

    test(
      'error al cargar página > 1 conserva resultados previos y retryNextPage reintenta esa página',
      () async {
        var page2Attempts = 0;
        final requestedPages = <String>[];

        final vm = buildViewModel((request) async {
          final page = request.url.queryParameters['page'] ?? '';
          requestedPages.add(page);
          if (page == '1') {
            return _jsonOk(<String, Object?>{
              'items': <Object?>[
                _searchItemJson(id: 1, nivel: 'sector', nombre: 'Uno'),
              ],
              'page': 1,
              'limit': 20,
              'total': 2,
            });
          }
          page2Attempts++;
          if (page2Attempts == 1) {
            return _jsonError(500, 'SECRET_STACK_TRACE_BACKEND');
          }
          return _jsonOk(<String, Object?>{
            'items': <Object?>[
              _searchItemJson(id: 2, nivel: 'sector', nombre: 'Dos'),
            ],
            'page': 2,
            'limit': 20,
            'total': 2,
          });
        });
        addTearDown(vm.dispose);

        vm.onQueryChanged('sector');
        timers.fireLatest();
        await _flushMicrotasks();

        await vm.loadNextPage();
        expect(vm.state.searchResults.items, hasLength(1));
        expect(vm.state.searchResults.items.single.nombre, 'Uno');
        expect(vm.state.loadMoreError, SectorErrorMessages.serverError);
        expect(
          vm.state.loadMoreError,
          isNot(contains('SECRET_STACK_TRACE_BACKEND')),
        );
        expect(vm.state.loadMoreCanRetry, isTrue);
        expect(vm.state.isLoadingMore, isFalse);

        await vm.retryNextPage();
        expect(requestedPages, <String>['1', '2', '2']);
        expect(vm.state.loadMoreError, isNull);
        expect(vm.state.loadMoreCanRetry, isFalse);
        expect(
          vm.state.searchResults.items.map((item) => item.nombre).toList(),
          <String>['Uno', 'Dos'],
        );
        expect(vm.state.searchResults.hasMore, isFalse);
      },
    );
  });

  group('SectorsViewModel - navegación jerárquica y breadcrumbs', () {
    test(
      'navega Estado -> Municipio -> Parroquia -> Sector respetando el orden del servidor y reutilizando caché',
      () async {
        final paths = <String>[];

        final vm = buildViewModel((request) async {
          paths.add(request.url.path);
          return switch (request.url.path) {
            '/api/v1/territories/estados' => _jsonOk(<String, Object?>{
              'items': <Object?>[
                _estadoJson(id: 2, nombre: 'Zulia'),
                _estadoJson(id: 1, nombre: 'Aragua'),
              ],
            }),
            '/api/v1/territories/estados/2/municipios' => _jsonOk(
              <String, Object?>{
                'items': <Object?>[
                  _municipioJson(id: 20, estadoId: 2, nombre: 'San Francisco'),
                  _municipioJson(id: 10, estadoId: 2, nombre: 'Maracaibo'),
                ],
              },
            ),
            '/api/v1/territories/municipios/20/parroquias' => _jsonOk(
              <String, Object?>{
                'items': <Object?>[
                  _parroquiaJson(
                    id: 200,
                    municipioId: 20,
                    estadoId: 2,
                    nombre: 'Domitila Flores',
                  ),
                ],
              },
            ),
            '/api/v1/territories/parroquias/200/sectores' => _jsonOk(
              <String, Object?>{
                'items': <Object?>[
                  _sectorJson(
                    id: 500,
                    nombre: 'Sierra Maestra',
                    parroquiaId: 200,
                    municipioId: 20,
                    estadoId: 2,
                  ),
                  _sectorJson(
                    id: 501,
                    nombre: 'Betulio González',
                    parroquiaId: 200,
                    municipioId: 20,
                    estadoId: 2,
                  ),
                ],
              },
            ),
            _ => throw StateError('Unexpected path: ${request.url.path}'),
          };
        });
        addTearDown(vm.dispose);

        await vm.setMode(SectorsSheetMode.browse);
        expect(vm.state.mode, SectorsSheetMode.browse);
        expect(vm.state.browseLevel, SectorsBrowseLevel.estados);
        // Respeta orden del servidor (Zulia antes de Aragua).
        expect(
          vm.state.estados.map((item) => item.nombre).toList(),
          <String>['Zulia', 'Aragua'],
        );
        expect(vm.state.breadcrumbs.map((b) => b.label).toList(), <String>[
          'Estados',
        ]);

        await vm.selectEstado(vm.state.estados.first);
        expect(vm.state.browseLevel, SectorsBrowseLevel.municipios);
        expect(
          vm.state.municipios.map((item) => item.nombre).toList(),
          <String>['San Francisco', 'Maracaibo'],
        );
        expect(vm.state.breadcrumbs.map((b) => b.label).toList(), <String>[
          'Estados',
          'Zulia',
        ]);

        await vm.selectMunicipio(vm.state.municipios.first);
        expect(vm.state.browseLevel, SectorsBrowseLevel.parroquias);
        expect(
          vm.state.breadcrumbs.map((b) => b.label).toList(),
          <String>['Estados', 'Zulia', 'San Francisco'],
        );

        await vm.selectParroquia(vm.state.parroquias.first);
        expect(vm.state.browseLevel, SectorsBrowseLevel.sectores);
        expect(
          vm.state.sectores.map((item) => item.nombre).toList(),
          <String>['Sierra Maestra', 'Betulio González'],
        );
        expect(vm.state.isParroquiaWithoutSectors, isFalse);
        expect(
          vm.state.breadcrumbs.map((b) => b.label).toList(),
          <String>['Estados', 'Zulia', 'San Francisco', 'Domitila Flores'],
        );

        // Retroceso por nivel reutiliza caché vigente (cero HTTP extra).
        expect(await vm.navigateBackOneLevel(), isTrue);
        expect(vm.state.browseLevel, SectorsBrowseLevel.parroquias);
        await vm.navigateToBreadcrumb(SectorsBrowseLevel.estados);
        expect(vm.state.browseLevel, SectorsBrowseLevel.estados);
        expect(await vm.navigateBackOneLevel(), isFalse);
        expect(paths, hasLength(4));
      },
    );

    test(
      'muestra estado vacío en parroquia sin sectores y no parpadea durante carga de otra parroquia',
      () async {
        final loadingParroquiaB = Completer<http.Response>();

        final vm = buildViewModel((request) {
          if (request.url.path == '/api/v1/territories/estados') {
            return Future<http.Response>.value(
              _jsonOk(<String, Object?>{
                'items': <Object?>[_estadoJson(id: 1, nombre: 'Distrito Capital')],
              }),
            );
          }
          if (request.url.path == '/api/v1/territories/estados/1/municipios') {
            return Future<http.Response>.value(
              _jsonOk(<String, Object?>{
                'items': <Object?>[_municipioJson(id: 10, nombre: 'Libertador')],
              }),
            );
          }
          if (request.url.path ==
              '/api/v1/territories/municipios/10/parroquias') {
            return Future<http.Response>.value(
              _jsonOk(<String, Object?>{
                'items': <Object?>[
                  _parroquiaJson(id: 100, nombre: 'Sin Sectores'),
                  _parroquiaJson(id: 101, nombre: 'Con Sectores'),
                ],
              }),
            );
          }
          if (request.url.path ==
              '/api/v1/territories/parroquias/100/sectores') {
            return Future<http.Response>.value(
              _jsonOk(<String, Object?>{'items': const <Object?>[]}),
            );
          }
          return loadingParroquiaB.future;
        });
        addTearDown(vm.dispose);

        await vm.setMode(SectorsSheetMode.browse);
        await vm.selectEstado(vm.state.estados.first);
        await vm.selectMunicipio(vm.state.municipios.first);
        await vm.selectParroquia(vm.state.parroquias[0]);

        expect(vm.state.browseLevel, SectorsBrowseLevel.sectores);
        expect(vm.state.sectores, isEmpty);
        expect(vm.state.isParroquiaWithoutSectors, isTrue);

        // Al cambiar a la segunda parroquia, mientras carga NO debe marcar vacío.
        final pending = vm.selectParroquia(vm.state.parroquias[1]);
        await _flushMicrotasks(2);
        expect(vm.state.isLoadingBrowse, isTrue);
        expect(vm.state.isParroquiaWithoutSectors, isFalse);

        loadingParroquiaB.complete(
          _jsonOk(<String, Object?>{
            'items': <Object?>[_sectorJson(id: 77, nombre: 'La Candelaria')],
          }),
        );
        await pending;

        expect(vm.state.isParroquiaWithoutSectors, isFalse);
        expect(vm.state.sectores.single.nombre, 'La Candelaria');
      },
    );

    test(
      'descarta respuestas obsoletas de navegación rápida en modo jerárquico y soporta retryBrowse',
      () async {
        final estadoACompleter = Completer<http.Response>();
        final estadoBCompleter = Completer<http.Response>();
        var municipioBAttempts = 0;

        final vm = buildViewModel((request) {
          if (request.url.path == '/api/v1/territories/estados') {
            return Future<http.Response>.value(
              _jsonOk(<String, Object?>{
                'items': <Object?>[
                  _estadoJson(id: 1, nombre: 'Miranda'),
                  _estadoJson(id: 2, nombre: 'Carabobo'),
                ],
              }),
            );
          }
          if (request.url.path == '/api/v1/territories/estados/1/municipios') {
            return estadoACompleter.future;
          }
          if (request.url.path == '/api/v1/territories/estados/2/municipios') {
            municipioBAttempts++;
            if (municipioBAttempts == 1) {
              return estadoBCompleter.future;
            }
            return Future<http.Response>.value(
              _jsonOk(<String, Object?>{
                'items': <Object?>[
                  _municipioJson(id: 21, estadoId: 2, nombre: 'Valencia'),
                ],
              }),
            );
          }
          throw StateError('Unexpected path: ${request.url.path}');
        });
        addTearDown(vm.dispose);

        await vm.setMode(SectorsSheetMode.browse);
        final fA = vm.selectEstado(vm.state.estados[0]);
        final fB = vm.selectEstado(vm.state.estados[1]);

        estadoBCompleter.complete(_jsonError(503, 'raw-internal-error'));
        await fB;
        expect(vm.state.selectedEstado?.nombre, 'Carabobo');
        expect(vm.state.browseError, SectorErrorMessages.serverError);
        expect(vm.state.browseCanRetry, isTrue);

        // Llega tarde respuesta de Miranda; debe descartarse.
        estadoACompleter.complete(
          _jsonOk(<String, Object?>{
            'items': <Object?>[
              _municipioJson(id: 11, estadoId: 1, nombre: 'Sucre'),
            ],
          }),
        );
        await fA;

        expect(vm.state.selectedEstado?.nombre, 'Carabobo');
        expect(vm.state.municipios, isEmpty);
        expect(vm.state.browseError, SectorErrorMessages.serverError);

        await vm.retryBrowse();
        expect(vm.state.browseError, isNull);
        expect(vm.state.municipios.single.nombre, 'Valencia');
      },
    );
  });

  group('SectorsViewModel - recientes, offline y dispose', () {
    test(
      'gestiona recent_query/recent_territory, borrado individual, limpieza total y fallback offline',
      () async {
        var online = true;
        final vm = buildViewModel((request) async {
          if (!online) {
            throw const SocketException('Network unreachable');
          }
          return _jsonOk(<String, Object?>{
            'items': <Object?>[
              _searchItemJson(id: 5, nivel: 'sector', nombre: 'Chacaíto'),
            ],
            'page': 1,
            'limit': 20,
            'total': 1,
          });
        });
        addTearDown(vm.dispose);

        vm.onQueryChanged('Chacaíto');
        await vm.submitSearch();
        expect(vm.state.searchResults.items.single.nombre, 'Chacaíto');
        expect(vm.state.recents.first, isA<RecentQueryEntry>());

        final searchItem = vm.state.searchResults.items.single;
        expect(await vm.recordRecentFromSearchItem(searchItem), isTrue);
        expect(vm.state.recents, hasLength(2));
        expect(vm.state.recents.first, isA<RecentTerritoryEntry>());
        expect(
          vm.state.recents.first.toJson().containsKey('device_id'),
          isFalse,
        );

        // Vence el TTL de búsqueda (120 s) y se corta la red.
        clock.advance(const Duration(seconds: 121));
        online = false;

        final recentQuery = vm.state.recents
            .whereType<RecentQueryEntry>()
            .single;
        await vm.selectRecentQuery(recentQuery);
        expect(vm.state.mode, SectorsSheetMode.search);
        expect(vm.state.searchIsOffline, isTrue);
        expect(vm.state.searchCanRetry, isTrue);
        expect(vm.state.searchNotice, isNotNull);
        expect(vm.state.searchResults.items.single.nombre, 'Chacaíto');

        // Consulta reciente sin entrada en caché estando offline.
        await vm.selectRecentQuery(
          RecentQueryEntry(query: 'sin cache', usedAt: clock.call()),
        );
        expect(vm.state.searchError, SectorErrorMessages.network);
        expect(vm.state.searchCanRetry, isTrue);
        expect(vm.state.searchResults.items, isEmpty);

        // Borrado individual y limpieza total.
        expect(await vm.removeRecentAt(0), isTrue);
        expect(vm.state.recents.length, 2);
        await vm.clearRecents();
        expect(vm.state.recents, isEmpty);

        // Reconexión + retrySearch recupera datos frescos.
        online = true;
        vm.onQueryChanged('chacaito');
        timers.fireLatest();
        await _flushMicrotasks();
        expect(vm.state.searchIsOffline, isFalse);
        expect(vm.state.searchResults.items.single.nombre, 'Chacaíto');
        await vm.retrySearch();
        expect(vm.state.searchError, isNull);
      },
    );

    test(
      'registra recent_territory desde estado, municipio, parroquia y sector y elimina por entrada',
      () async {
        final vm = buildViewModel((request) async {
          return switch (request.url.path) {
            '/api/v1/territories/estados' => _jsonOk(<String, Object?>{
              'items': <Object?>[_estadoJson(id: 1, nombre: 'Distrito Capital')],
            }),
            '/api/v1/territories/estados/1/municipios' => _jsonOk(
              <String, Object?>{
                'items': <Object?>[
                  _municipioJson(id: 10, estadoId: 1, nombre: 'Libertador'),
                ],
              },
            ),
            '/api/v1/territories/municipios/10/parroquias' => _jsonOk(
              <String, Object?>{
                'items': <Object?>[
                  _parroquiaJson(
                    id: 100,
                    municipioId: 10,
                    estadoId: 1,
                    nombre: 'El Recreo',
                  ),
                ],
              },
            ),
            '/api/v1/territories/parroquias/100/sectores' => _jsonOk(
              <String, Object?>{
                'items': <Object?>[_sectorJson(id: 50, nombre: 'Sabana Grande')],
              },
            ),
            _ => throw StateError('Unexpected path: ${request.url.path}'),
          };
        });
        addTearDown(vm.dispose);

        await vm.setMode(SectorsSheetMode.browse);
        final estado = vm.state.estados.single;
        expect(await vm.recordRecentFromEstado(estado), isTrue);

        await vm.selectEstado(estado);
        final municipio = vm.state.municipios.single;
        expect(await vm.recordRecentFromMunicipio(municipio), isTrue);

        await vm.selectMunicipio(municipio);
        final parroquia = vm.state.parroquias.single;
        expect(await vm.recordRecentFromParroquia(parroquia), isTrue);

        await vm.selectParroquia(parroquia);
        final sector = vm.state.sectores.single;
        expect(await vm.recordRecentFromSector(sector), isTrue);

        expect(vm.state.recents, hasLength(4));
        final top = vm.state.recents.first as RecentTerritoryEntry;
        expect(top.nivel, SearchResultLevel.sector);
        expect(top.nombre, 'Sabana Grande');
        expect(top.parroquiaNombre, 'El Recreo');
        expect(top.municipioNombre, 'Libertador');
        expect(top.estadoNombre, 'Distrito Capital');

        final parroquiaRecent = vm.state.recents[1] as RecentTerritoryEntry;
        expect(parroquiaRecent.municipioNombre, 'Libertador');
        expect(parroquiaRecent.estadoNombre, 'Distrito Capital');

        expect(await vm.removeRecent(top), isTrue);
        expect(vm.state.recents, hasLength(3));
      },
    );

    test(
      'dispose cancela el timer de debounce e ignora respuestas en vuelo sin fugas ni excepciones',
      () async {
        final inFlight = Completer<http.Response>();
        var notifications = 0;

        final vm = buildViewModel((request) => inFlight.future);
        vm.addListener(() => notifications++);

        vm.onQueryChanged('caracas');
        expect(timers.activeCount, 1);

        final timerRef = timers.active.single;
        vm.dispose();
        expect(vm.isDisposed, isTrue);
        expect(timerRef.isCancelled, isTrue);
        expect(timers.activeCount, 0);

        final countAtDispose = notifications;
        timerRef.fire();
        inFlight.complete(
          _jsonOk(<String, Object?>{
            'items': <Object?>[
              _searchItemJson(id: 1, nivel: 'sector', nombre: 'Caracas'),
            ],
            'page': 1,
            'limit': 20,
            'total': 1,
          }),
        );
        await _flushMicrotasks();

        expect(notifications, countAtDispose);
      },
    );
  });
}
