import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/network/map_http_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('LocalMapCache', () {
    test('persiste y restaura entradas con UTC y schemaVersion 1', () async {
      final store = InMemoryFileStore();
      final savedAt = DateTime.utc(2026, 12, 19, 10, 0, 0);
      final verifiedAt = DateTime.utc(2026, 12, 19, 10, 5, 0);

      final cache = LocalMapCache(store: store);
      final stored = await cache.put(
        key: 'estado',
        etag: '"etag-v1"',
        payload: '{"level":"estado","items":[]}',
        savedAt: savedAt,
        lastVerifiedAt: verifiedAt,
        maxAgeSeconds: 60,
      );

      expect(stored, isTrue);
      expect(cache.entryCount, 1);
      expect(cache.mapStateEntryCount, 1);
      expect(cache.totalBytes, greaterThan(0));

      final rawJson = jsonDecode(await store.read() ?? '') as Map<String, Object?>;
      expect(rawJson['schemaVersion'], LocalMapCache.schemaVersion);

      final reloaded = LocalMapCache(store: store);
      final entry = await reloaded.get('estado');
      expect(entry, isNotNull);
      expect(entry!.key, 'estado');
      expect(entry.etag, '"etag-v1"');
      expect(entry.payload, '{"level":"estado","items":[]}');
      expect(entry.savedAt.isUtc, isTrue);
      expect(entry.savedAt, savedAt);
      expect(entry.lastVerifiedAt.isUtc, isTrue);
      expect(entry.lastVerifiedAt, verifiedAt);
      expect(entry.maxAgeSeconds, 60);
      expect(entry.isInfrastructure, isFalse);
      expect(entry.sizeBytes, greaterThan(0));
    });

    test(
      'aplica LRU por tope de 20 entradas de estado de mapa y promueve en lectura',
      () async {
        final store = InMemoryFileStore();
        final baseTime = DateTime.utc(2026, 12, 19, 12, 0, 0);
        final cache = LocalMapCache(store: store);

        for (var i = 0; i < 20; i++) {
          await cache.put(
            key: 'h3_res7|$i',
            payload: '{"i":$i}',
            savedAt: baseTime.add(Duration(seconds: i)),
          );
        }
        expect(cache.mapStateEntryCount, 20);

        // Promover la entrada más antigua (h3_res7|0) al leerla.
        final promoted = await cache.get('h3_res7|0');
        expect(promoted, isNotNull);

        // Insertar la entrada #21 debe desalojar h3_res7|1 (la menos reciente).
        await cache.put(
          key: 'h3_res7|20',
          payload: '{"i":20}',
          savedAt: baseTime.add(const Duration(seconds: 20)),
        );

        expect(cache.mapStateEntryCount, 20);
        expect(cache.getByKey('h3_res7|0'), isNotNull);
        expect(cache.getByKey('h3_res7|1'), isNull);
        expect(cache.getByKey('h3_res7|20'), isNotNull);

        // El orden LRU promovido sobrevive a una recarga desde disco.
        final reloaded = LocalMapCache(store: store);
        await reloaded.ensureLoaded();
        expect(reloaded.mapStateEntryCount, 20);
        expect(reloaded.getByKey('h3_res7|0'), isNotNull);
        expect(reloaded.getByKey('h3_res7|1'), isNull);
        expect(reloaded.getByKey('h3_res7|20'), isNotNull);
      },
    );

    test(
      'mantiene prefijo de infraestructura fuera del conteo de 20 entradas pero dentro de los 5 MB',
      () async {
        final store = InMemoryFileStore();
        final cache = LocalMapCache(store: store);

        for (var i = 0; i < 20; i++) {
          await cache.put(key: 'state|$i', payload: '{"s":$i}');
        }

        final infraKey = LocalMapCache.infrastructureKey('z11|bbox1');
        await cache.put(key: infraKey, payload: '{"items":[]}');

        expect(cache.mapStateEntryCount, 20);
        expect(cache.entryCount, 21);
        expect(cache.getByKey(infraKey)?.isInfrastructure, isTrue);
        expect(cache.totalBytes, lessThanOrEqualTo(AppConfig.defaultLocalCacheMaxBytes));
      },
    );

    test(
      'aplica LRU por tope total de bytes incluyendo entradas de infraestructura',
      () async {
        final store = InMemoryFileStore();
        // Tope pequeño para verificar desalojo determinista por bytes.
        final cache = LocalMapCache(
          store: store,
          maxEntries: 20,
          maxTotalBytes: 900,
        );

        final payload = 'x' * 220;
        await cache.put(key: 'k1', payload: payload);
        await cache.put(
          key: LocalMapCache.infrastructureKey('i1'),
          payload: payload,
        );
        await cache.put(key: 'k2', payload: payload);

        expect(cache.totalBytes, lessThanOrEqualTo(900));
        expect(cache.getByKey('k1'), isNull);
        expect(
          cache.getByKey(LocalMapCache.infrastructureKey('i1')),
          isNotNull,
        );
        expect(cache.getByKey('k2'), isNotNull);
      },
    );

    test(
      'omite una entrada individual mayor a 5 MB sin romper ni vaciar la caché existente',
      () async {
        final store = InMemoryFileStore();
        final cache = LocalMapCache(store: store);

        await cache.put(
          key: 'estado',
          etag: '"v1"',
          payload: '{"level":"estado","items":[]}',
        );
        final previousBytes = cache.totalBytes;

        final hugePayload = 'a' * (5 * 1024 * 1024 + 10);
        final stored = await cache.put(key: 'huge', payload: hugePayload);

        expect(stored, isFalse);
        expect(cache.getByKey('huge'), isNull);
        expect(cache.getByKey('estado'), isNotNull);
        expect(cache.totalBytes, previousBytes);
      },
    );

    test(
      'markVerified actualiza lastVerifiedAt y maxAgeSeconds, promueve LRU y persiste',
      () async {
        final store = InMemoryFileStore();
        final t0 = DateTime.utc(2026, 12, 19, 8, 0, 0);
        final t1 = DateTime.utc(2026, 12, 19, 8, 10, 0);
        final t2 = DateTime.utc(2026, 12, 19, 8, 25, 0);

        final cache = LocalMapCache(store: store, maxEntries: 2);
        await cache.put(
          key: 'a',
          etag: '"ea"',
          payload: '{"a":1}',
          savedAt: t0,
          lastVerifiedAt: t0,
          maxAgeSeconds: 30,
        );
        await cache.put(
          key: 'b',
          etag: '"eb"',
          payload: '{"b":2}',
          savedAt: t0,
          lastVerifiedAt: t0,
          maxAgeSeconds: 30,
        );

        final updated = await cache.markVerified(
          'a',
          verifiedAt: t1,
          maxAgeSeconds: 120,
        );
        expect(updated, isNotNull);
        expect(updated!.lastVerifiedAt, t1);
        expect(updated.savedAt, t0);
        expect(updated.maxAgeSeconds, 120);

        // Si no se pasa maxAgeSeconds, conserva el existente.
        final updatedAgain = await cache.markVerified('a', verifiedAt: t2);
        expect(updatedAgain!.lastVerifiedAt, t2);
        expect(updatedAgain.maxAgeSeconds, 120);

        // 'a' fue promovida: insertar 'c' debe desalojar 'b'.
        await cache.put(key: 'c', payload: '{"c":3}', savedAt: t2);
        expect(cache.getByKey('b'), isNull);
        expect(cache.getByKey('a'), isNotNull);
        expect(cache.getByKey('c'), isNotNull);

        // Persistencia confirmada en instancia nueva.
        final reloaded = LocalMapCache(store: store, maxEntries: 2);
        final reloadedA = await reloaded.get('a');
        expect(reloadedA, isNotNull);
        expect(reloadedA!.lastVerifiedAt, t2);
        expect(reloadedA.maxAgeSeconds, 120);

        // Clave inexistente retorna null.
        expect(await reloaded.markVerified('missing', verifiedAt: t2), isNull);
      },
    );

    test(
      'findLatestMapStateEntry ignora infraestructura y soporta predicado',
      () async {
        final store = InMemoryFileStore();
        final cache = LocalMapCache(store: store);

        expect(cache.findLatestMapStateEntry(), isNull);

        await cache.put(key: 'estado', payload: '{"level":"estado"}');
        await cache.put(key: 'municipio', payload: '{"level":"municipio"}');
        await cache.put(
          key: LocalMapCache.infrastructureKey('z12|bbox'),
          payload: '{"infra":true}',
        );

        expect(cache.findLatestMapStateEntry()?.key, 'municipio');
        expect(
          cache
              .findLatestMapStateEntry(
                predicate: (entry) => entry.key == 'estado',
              )
              ?.key,
          'estado',
        );
      },
    );

    test('purga silenciosamente ante JSON corrupto o no objeto', () async {
      for (final badContent in <String>['{not valid json', '[]', '"text"', '42']) {
        final store = InMemoryFileStore(initialContent: badContent);
        final cache = LocalMapCache(store: store);

        await cache.ensureLoaded();

        expect(cache.entryCount, 0);
        expect(cache.totalBytes, 0);
        expect(await store.read(), isNull);
      }
    });

    test(
      'purga silenciosamente ante schemaVersion incompatible o entrada malformada',
      () async {
        final wrongVersion = jsonEncode(<String, Object?>{
          'schemaVersion': 99,
          'entries': <Object?>[],
        });
        final store1 = InMemoryFileStore(initialContent: wrongVersion);
        final cache1 = LocalMapCache(store: store1);
        await cache1.ensureLoaded();
        expect(cache1.entryCount, 0);
        expect(await store1.read(), isNull);

        final badEntry = jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'entries': <Object?>[
            <String, Object?>{
              'key': 'estado',
              'etag': '"v1"',
              'payload': '{}',
              'savedAt': 'not-a-date',
              'lastVerifiedAt': '2026-12-19T00:00:00Z',
            },
          ],
        });
        final store2 = InMemoryFileStore(initialContent: badEntry);
        final cache2 = LocalMapCache(store: store2);
        await cache2.ensureLoaded();
        expect(cache2.entryCount, 0);
        expect(await store2.read(), isNull);

        final negativeMaxAge = jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'entries': <Object?>[
            <String, Object?>{
              'key': 'estado',
              'etag': '"v1"',
              'payload': '{}',
              'savedAt': '2026-12-19T00:00:00Z',
              'lastVerifiedAt': '2026-12-19T00:00:00Z',
              'maxAgeSeconds': -5,
            },
          ],
        });
        final store3 = InMemoryFileStore(initialContent: negativeMaxAge);
        final cache3 = LocalMapCache(store: store3);
        await cache3.ensureLoaded();
        expect(cache3.entryCount, 0);
        expect(await store3.read(), isNull);
      },
    );

    test('purga silenciosamente si el almacén lanza error de lectura', () async {
      final store = _ThrowingReadStore();
      final cache = LocalMapCache(store: store);

      await cache.ensureLoaded();

      expect(cache.entryCount, 0);
      expect(store.clearCalled, isTrue);
    });

    test('put sobre clave existente actualiza tamaño y promueve LRU', () async {
      final store = InMemoryFileStore();
      final cache = LocalMapCache(store: store, maxTotalBytes: 1000);

      await cache.put(key: 'k1', payload: 'a' * 100);
      final afterFirst = cache.totalBytes;
      await cache.put(key: 'k2', payload: 'b' * 100);
      await cache.put(key: 'k1', payload: 'a' * 200);

      expect(cache.entryCount, 2);
      expect(cache.totalBytes, greaterThan(afterFirst));
      expect(cache.entriesSnapshot.last.key, 'k1');

      await cache.remove('k1');
      expect(cache.entryCount, 1);
      await cache.clearAll();
      expect(cache.entryCount, 0);
      expect(await store.read(), isNull);
    });
  });

  group('MapHttpClient', () {
    test(
      'envía Accept-Encoding: gzip e If-None-Match y decodifica cuerpo gzip',
      () async {
        http.BaseRequest? capturedRequest;
        const jsonPayload = '{"level":"estado","items":[{"id":1}]}';
        final gzipped = gzip.encode(utf8.encode(jsonPayload));

        final client = MapHttpClient(
          httpClient: MockClient((request) async {
            capturedRequest = request;
            return http.Response.bytes(
              gzipped,
              200,
              headers: <String, String>{
                'content-type': 'application/json; charset=utf-8',
                'content-encoding': 'gzip',
                'etag': '"abc123"',
                'cache-control': 'public, max-age=120, must-revalidate',
              },
            );
          }),
        );
        addTearDown(client.dispose);

        final response = await client.get(
          uri: Uri.parse('https://api.example.com/api/v1/map/state?level=estado'),
          channel: RequestChannel.mapState,
          ifNoneMatch: '"prev-etag"',
        );

        expect(capturedRequest?.headers['Accept-Encoding'], 'gzip');
        expect(capturedRequest?.headers['If-None-Match'], '"prev-etag"');
        expect(response, isA<MapHttpSuccess>());
        final ok = response as MapHttpSuccess;
        expect(ok.statusCode, 200);
        expect(ok.body, jsonPayload);
        expect(ok.etag, '"abc123"');
        expect(ok.maxAgeSeconds, 120);
      },
    );

    test('retorna 304 Not Modified con ETag y max-age parseado defensivamente', () async {
      final client = MapHttpClient(
        httpClient: MockClient((request) async {
          return http.Response(
            '',
            304,
            headers: <String, String>{
              'ETag': '"v2"',
              'Cache-Control': 'max-age="45", stale-while-revalidate=60',
            },
          );
        }),
      );
      addTearDown(client.dispose);

      final response = await client.get(
        uri: Uri.parse('https://api.example.com/api/v1/map/state?level=parroquia'),
        channel: RequestChannel.mapState,
        ifNoneMatch: '"v1"',
      );

      expect(response, isA<MapHttpNotModified>());
      final notModified = response as MapHttpNotModified;
      expect(notModified.etag, '"v2"');
      expect(notModified.maxAgeSeconds, 45);
    });

    test('parseCacheControlMaxAge maneja formatos inválidos y nulos', () {
      expect(MapHttpClient.parseCacheControlMaxAge(null), isNull);
      expect(MapHttpClient.parseCacheControlMaxAge('no-cache'), isNull);
      expect(MapHttpClient.parseCacheControlMaxAge('max-age=-10'), isNull);
      expect(MapHttpClient.parseCacheControlMaxAge('max-age=abc'), isNull);
      expect(MapHttpClient.parseCacheControlMaxAge('s-maxage=99'), isNull);
      expect(MapHttpClient.parseCacheControlMaxAge('public, max-age=0'), 0);
      expect(MapHttpClient.parseCacheControlMaxAge('MAX-AGE=300'), 300);
    });

    test('usa timeout de 10 s por defecto y retorna error timeout', () async {
      final client = MapHttpClient(
        timeout: const Duration(milliseconds: 50),
        httpClient: MockClient((request) async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return http.Response('{}', 200);
        }),
      );
      addTearDown(client.dispose);

      expect(
        MapHttpClient.defaultTimeout,
        AppConfig.defaultHttpTimeout,
      );

      final response = await client.get(
        uri: Uri.parse('https://api.example.com/api/v1/map/state?level=estado'),
        channel: RequestChannel.mapState,
      );

      expect(response, isA<MapHttpFailure>());
      expect((response as MapHttpFailure).errorKind, MapHttpErrorKind.timeout);
    });

    test('maneja errores de red y códigos HTTP 503', () async {
      final netClient = MapHttpClient(
        httpClient: MockClient((request) async {
          throw const SocketException('unreachable');
        }),
      );
      addTearDown(netClient.dispose);

      final netResponse = await netClient.get(
        uri: Uri.parse('https://api.example.com/api/v1/map/state?level=estado'),
        channel: RequestChannel.mapState,
      );
      expect(netResponse, isA<MapHttpFailure>());
      expect((netResponse as MapHttpFailure).errorKind, MapHttpErrorKind.network);

      final errClient = MapHttpClient(
        httpClient: MockClient((request) async {
          return http.Response('unavailable', 503);
        }),
      );
      addTearDown(errClient.dispose);

      final errResponse = await errClient.get(
        uri: Uri.parse('https://api.example.com/api/v1/map/infrastructure'),
        channel: RequestChannel.infrastructure,
      );
      expect(errResponse, isA<MapHttpFailure>());
      final failure = errResponse as MapHttpFailure;
      expect(failure.errorKind, MapHttpErrorKind.httpError);
      expect(failure.statusCode, 503);
    });

    test(
      'secuencia monotónica independiente por canal descarta respuestas fuera de orden',
      () async {
        final slowMapCompleter = Completer<http.Response>();
        final fastMapCompleter = Completer<http.Response>();
        final infraCompleter = Completer<http.Response>();
        var mapCalls = 0;

        final client = MapHttpClient(
          httpClient: MockClient((request) async {
            if (request.url.path.endsWith('/infrastructure')) {
              return infraCompleter.future;
            }
            mapCalls++;
            return mapCalls == 1
                ? slowMapCompleter.future
                : fastMapCompleter.future;
          }),
        );
        addTearDown(client.dispose);

        final seqMap1 = client.nextSequence(RequestChannel.mapState);
        final seqInfra1 = client.nextSequence(RequestChannel.infrastructure);

        final fMap1 = client.get(
          uri: Uri.parse('https://api.example.com/api/v1/map/state?level=h3_res7'),
          channel: RequestChannel.mapState,
          sequence: seqMap1,
        );
        final fInfra1 = client.get(
          uri: Uri.parse('https://api.example.com/api/v1/map/infrastructure'),
          channel: RequestChannel.infrastructure,
          sequence: seqInfra1,
        );

        final seqMap2 = client.nextSequence(RequestChannel.mapState);
        expect(client.isLatest(RequestChannel.mapState, seqMap1), isFalse);
        expect(client.isLatest(RequestChannel.mapState, seqMap2), isTrue);
        expect(client.isLatest(RequestChannel.infrastructure, seqInfra1), isTrue);

        final fMap2 = client.get(
          uri: Uri.parse('https://api.example.com/api/v1/map/state?level=h3_res8'),
          channel: RequestChannel.mapState,
          sequence: seqMap2,
        );

        // Respuesta 2 llega primero; respuesta 1 llega tarde y se descarta.
        fastMapCompleter.complete(http.Response('{"seq":2}', 200));
        slowMapCompleter.complete(http.Response('{"seq":1}', 200));
        infraCompleter.complete(http.Response('{"infra":1}', 200));

        final rMap2 = await fMap2;
        final rMap1 = await fMap1;
        final rInfra1 = await fInfra1;

        expect(rMap2, isA<MapHttpSuccess>());
        expect((rMap2 as MapHttpSuccess).body, '{"seq":2}');
        expect(rMap1, isA<MapHttpStaleDiscarded>());
        expect(rInfra1, isA<MapHttpSuccess>());
        expect((rInfra1 as MapHttpSuccess).body, '{"infra":1}');
      },
    );

    test(
      'cancelChannel invalida petición en vuelo solo del canal especificado',
      () async {
        final mapCompleter = Completer<http.Response>();
        final infraCompleter = Completer<http.Response>();
        var networkCalls = 0;

        final client = MapHttpClient(
          httpClient: MockClient((request) async {
            networkCalls++;
            return request.url.path.endsWith('/infrastructure')
                ? infraCompleter.future
                : mapCompleter.future;
          }),
        );
        addTearDown(client.dispose);

        final seqMap = client.nextSequence(RequestChannel.mapState);
        final seqInfra = client.nextSequence(RequestChannel.infrastructure);

        final fMap = client.get(
          uri: Uri.parse('https://api.example.com/api/v1/map/state?level=estado'),
          channel: RequestChannel.mapState,
          sequence: seqMap,
        );
        final fInfra = client.get(
          uri: Uri.parse('https://api.example.com/api/v1/map/infrastructure'),
          channel: RequestChannel.infrastructure,
          sequence: seqInfra,
        );

        client.cancelChannel(RequestChannel.infrastructure);

        infraCompleter.complete(http.Response('{"items":[]}', 200));
        mapCompleter.complete(http.Response('{"items":[]}', 200));

        expect(await fInfra, isA<MapHttpStaleDiscarded>());
        expect(await fMap, isA<MapHttpSuccess>());

        // Una secuencia ya obsoleta no emite petición HTTP.
        final callsBefore = networkCalls;
        final skipped = await client.get(
          uri: Uri.parse('https://api.example.com/api/v1/map/infrastructure'),
          channel: RequestChannel.infrastructure,
          sequence: seqInfra,
        );
        expect(skipped, isA<MapHttpStaleDiscarded>());
        expect(networkCalls, callsBefore);
      },
    );

    test(
      'privacidad RF-13.2: cero logging o mensajes con GPS, device_id, URL o body',
      () async {
        final logs = <String>[];
        const secretLat = '10.480612';
        const secretLng = '-66.903606';
        const secretDeviceId = 'dev-secret-9999';

        final client = MapHttpClient(
          onDiagnosticLog: logs.add,
          httpClient: MockClient((request) async {
            throw http.ClientException(
              'failed for device_id=$secretDeviceId at $secretLat,$secretLng',
              request.url,
            );
          }),
        );
        addTearDown(client.dispose);

        final response = await client.get(
          uri: Uri.parse(
            'https://api.example.com/api/v1/map/state?lat=$secretLat&lng=$secretLng&device_id=$secretDeviceId',
          ),
          channel: RequestChannel.mapState,
          ifNoneMatch: '"secret-etag-value"',
        );

        expect(response, isA<MapHttpFailure>());
        final combined = <String>[
          ...logs,
          (response as MapHttpFailure).message,
        ].join(' | ');

        expect(combined, isNot(contains(secretLat)));
        expect(combined, isNot(contains(secretLng)));
        expect(combined, isNot(contains(secretDeviceId)));
        expect(combined, isNot(contains('device_id')));
        expect(combined, isNot(contains('api.example.com')));
        expect(combined, isNot(contains('secret-etag-value')));
      },
    );

    test('dispose cancela canales y bloquea nuevas solicitudes', () async {
      final client = MapHttpClient(
        httpClient: MockClient((request) async {
          return http.Response('{}', 200);
        }),
      );

      final seq = client.nextSequence(RequestChannel.mapState);
      client.dispose();
      expect(client.isLatest(RequestChannel.mapState, seq), isFalse);

      final response = await client.get(
        uri: Uri.parse('https://api.example.com/api/v1/map/state?level=estado'),
        channel: RequestChannel.mapState,
      );
      expect(response, isA<MapHttpFailure>());
      expect((response as MapHttpFailure).errorKind, MapHttpErrorKind.cancelled);
    });
  });
}

class _ThrowingReadStore implements KeyValueFileStore {
  bool clearCalled = false;

  @override
  Future<void> clear() async {
    clearCalled = true;
  }

  @override
  Future<String?> read() async {
    throw const FileSystemException('disk read failed');
  }

  @override
  Future<void> write(String value) async {}
}
