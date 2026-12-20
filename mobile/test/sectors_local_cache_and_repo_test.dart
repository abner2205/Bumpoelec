import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/network/sectors_http_client.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/sectors/data/sectors_local_cache.dart';
import 'package:bumpoelec_mobile/features/sectors/data/sectors_repository.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final baseTime = DateTime.utc(2026, 12, 20, 12, 0, 0);

  Map<String, Object?> sampleCounts() => const <String, Object?>{
    'sin_luz_confirmado': 1,
    'sin_luz_probable': 2,
    'con_luz': 3,
    'celdas_con_datos': 6,
  };

  Map<String, Object?> estadoJson({
    required int id,
    required String nombre,
  }) => <String, Object?>{
    'id': id,
    'pcode': 'VE0$id',
    'nombre': nombre,
    'centroide': const <String, Object?>{'lat': 10.4806, 'lng': -66.9036},
    'h3_index': '87664d94bffffff',
    'estado': 'sin_luz_probable',
    'conteos': sampleCounts(),
    'porcentaje_afectacion': 50.0,
    'ultima_actualizacion': '2026-12-20T11:30:00Z',
  };

  Map<String, Object?> municipioJson({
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
    'conteos': sampleCounts(),
    'porcentaje_afectacion': 10.0,
    'ultima_actualizacion': '2026-12-20T11:45:00Z',
  };

  Map<String, Object?> parroquiaJson({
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
    'conteos': sampleCounts(),
    'porcentaje_afectacion': 75.0,
    'ultima_actualizacion': '2026-12-20T11:50:00Z',
  };

  Map<String, Object?> sectorJson({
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
    'conteos': sampleCounts(),
    'porcentaje_afectacion': 40.0,
    'ultima_actualizacion': '2026-12-20T11:55:00Z',
  };

  Map<String, Object?> searchItemJson({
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
    'conteos': sampleCounts(),
    'porcentaje_afectacion': 50.0,
    'ultima_actualizacion': '2026-12-20T11:58:00Z',
  };

  Map<String, Object?> searchEnvelope({
    required List<Object?> items,
    int page = 1,
    int limit = 20,
    int? total,
  }) => <String, Object?>{
    'items': items,
    'page': page,
    'limit': limit,
    'total': total ?? items.length,
  };

  http.Response jsonHttpResponse(int statusCode, Object body) =>
      http.Response.bytes(
        utf8.encode(jsonEncode(body)),
        statusCode,
        headers: const <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );

  RecentTerritoryEntry sampleTerritory({
    SearchResultLevel nivel = SearchResultLevel.sector,
    int id = 500,
    String nombre = 'Chacaíto',
    DateTime? usedAt,
    GeoPoint? centroide = const GeoPoint(lat: 10.4905, lng: -66.8675),
  }) => RecentTerritoryEntry(
    nivel: nivel,
    id: id,
    nombre: nombre,
    tipoLugar: nivel == SearchResultLevel.sector ? 'suburb' : null,
    parroquiaId: nivel == SearchResultLevel.sector ? 100 : null,
    parroquiaNombre: nivel == SearchResultLevel.sector ? 'El Recreo' : null,
    municipioId: nivel == SearchResultLevel.sector ? 10 : null,
    municipioNombre: nivel == SearchResultLevel.sector ? 'Libertador' : null,
    estadoId: 1,
    estadoNombre: 'Distrito Capital',
    centroide: centroide,
    usedAt: usedAt ?? baseTime,
  );

  group('SectorsLocalCache — aislamiento, LRU y TTL (RF-05.1)', () {
    test(
      'usa archivo bumpoelec_sectors_cache_v1.json completamente aislado de LocalMapCache',
      () async {
        expect(
          SectorsLocalCache.defaultFileName,
          'bumpoelec_sectors_cache_v1.json',
        );
        expect(
          SectorsLocalCache.defaultFileName,
          isNot(PathProviderFileStore.defaultFileName),
        );
        expect(SectorsLocalCache.defaultMaxEntries, 40);
        expect(SectorsLocalCache.defaultMaxTotalBytes, 1048576);
        expect(SectorsLocalCache.defaultMaxRecents, 10);
        expect(SectorsLocalCache.catalogTtl, const Duration(seconds: 300));
        expect(SectorsLocalCache.searchTtl, const Duration(seconds: 120));

        final mapStore = InMemoryFileStore();
        final sectorsStore = InMemoryFileStore();
        final mapCache = LocalMapCache(store: mapStore, clock: () => baseTime);
        final sectorsCache = SectorsLocalCache(
          store: sectorsStore,
          clock: () => baseTime,
        );

        await mapCache.put(key: 'map:estado', payload: '{"ok":true}');
        await sectorsCache.put(
          key: SectorsLocalCache.estadosKey(),
          kind: SectorsCacheKind.catalog,
          payload: '{"items":[]}',
        );
        await sectorsCache.addRecentQuery('Chacaíto');

        await sectorsCache.clearAll();
        expect(sectorsCache.entryCount, 0);
        expect(await sectorsCache.getRecents(), isEmpty);
        expect(await mapCache.get('map:estado'), isNotNull);
        expect(mapCache.entryCount, 1);
      },
    );

    test(
      'aplica LRU de máximo 40 entradas y promueve entradas leídas a MRU',
      () async {
        final store = InMemoryFileStore();
        var now = baseTime;
        final cache = SectorsLocalCache(store: store, clock: () => now);

        for (var i = 1; i <= 40; i++) {
          now = baseTime.add(Duration(seconds: i));
          final inserted = await cache.put(
            key: 'catalog:municipios:$i',
            kind: SectorsCacheKind.catalog,
            payload: '{"items":[{"id":$i}]}',
          );
          expect(inserted, isTrue);
        }
        expect(cache.entryCount, 40);

        // Promueve la entrada 1 como MRU antes de insertar la 41.
        final promoted = await cache.get('catalog:municipios:1');
        expect(promoted, isNotNull);

        now = baseTime.add(const Duration(seconds: 41));
        await cache.put(
          key: 'catalog:municipios:41',
          kind: SectorsCacheKind.catalog,
          payload: '{"items":[{"id":41}]}',
        );

        expect(cache.entryCount, 40);
        expect(await cache.get('catalog:municipios:1'), isNotNull);
        expect(await cache.get('catalog:municipios:2'), isNull);
        expect(await cache.get('catalog:municipios:41'), isNotNull);
      },
    );

    test(
      'respeta tope de 1.048.576 bytes UTF-8 (1 MiB) incluso con caracteres multibyte',
      () async {
        final store = InMemoryFileStore();
        final cache = SectorsLocalCache(store: store, clock: () => baseTime);

        // Rechaza una entrada individual que exceda 1 MiB.
        final oversized = 'á' * 600000; // 1.200.000 bytes UTF-8 > 1 MiB.
        final rejected = await cache.put(
          key: 'search:oversized:1:20',
          kind: SectorsCacheKind.search,
          payload: oversized,
        );
        expect(rejected, isFalse);
        expect(cache.entryCount, 0);
        expect(cache.totalBytes, 0);

        // Dos entradas de ~600 KiB UTF-8 (300.000 'á' = 600.000 bytes) deben
        // desalojar la primera al insertar la segunda para no superar 1 MiB.
        final bigPayload = 'á' * 300000;
        final addedA = await cache.put(
          key: 'catalog:sectores:1',
          kind: SectorsCacheKind.catalog,
          payload: '{"p":"$bigPayload"}',
        );
        final addedB = await cache.put(
          key: 'catalog:sectores:2',
          kind: SectorsCacheKind.catalog,
          payload: '{"p":"$bigPayload"}',
        );

        expect(addedA, isTrue);
        expect(addedB, isTrue);
        expect(cache.entryCount, 1);
        expect(
          cache.totalBytes,
          lessThanOrEqualTo(SectorsLocalCache.defaultMaxTotalBytes),
        );
        expect(await cache.get('catalog:sectores:1'), isNull);
        expect(await cache.get('catalog:sectores:2'), isNotNull);

        final rawPersisted = await store.read();
        expect(rawPersisted, isNotNull);
        expect(
          utf8.encode(rawPersisted!).length,
          lessThanOrEqualTo(SectorsLocalCache.defaultMaxTotalBytes),
        );
      },
    );

    test(
      'aplica TTL diferenciados: 300 s para catálogos y 120 s para búsquedas',
      () async {
        final store = InMemoryFileStore();
        final cache = SectorsLocalCache(store: store, clock: () => baseTime);

        await cache.put(
          key: SectorsLocalCache.estadosKey(),
          kind: SectorsCacheKind.catalog,
          payload: '{"items":[]}',
        );
        await cache.put(
          key: SectorsLocalCache.searchKey(
            normalizedQuery: 'Chacaíto',
            page: 1,
            limit: 20,
          ),
          kind: SectorsCacheKind.search,
          payload: '{"items":[],"page":1,"limit":20,"total":0}',
        );

        final catalog = await cache.get(SectorsLocalCache.estadosKey());
        final search = await cache.get('search:chacaíto:1:20');

        expect(catalog, isNotNull);
        expect(search, isNotNull);
        expect(catalog!.ttlSeconds, 300);
        expect(search!.ttlSeconds, 120);

        expect(
          catalog.isExpiredAt(baseTime.add(const Duration(seconds: 300))),
          isFalse,
        );
        expect(
          catalog.isExpiredAt(baseTime.add(const Duration(seconds: 301))),
          isTrue,
        );
        expect(
          search.isExpiredAt(baseTime.add(const Duration(seconds: 120))),
          isFalse,
        );
        expect(
          search.isExpiredAt(baseTime.add(const Duration(seconds: 121))),
          isTrue,
        );
        // Reloj retrocedido se considera expirado de forma segura.
        expect(
          search.isExpiredAt(baseTime.subtract(const Duration(seconds: 1))),
          isTrue,
        );
      },
    );
  });

  group('SectorsLocalCache — recientes tipados y privacidad (RF-05.3, RF-05.4)', () {
    test(
      'mantiene tope de 10 recientes fuera del LRU, deduplica y permite borrado individual/total',
      () async {
        final store = InMemoryFileStore();
        var now = baseTime;
        final cache = SectorsLocalCache(store: store, clock: () => now);

        // Inserta 12 recientes alternando query y territory; solo quedan 10.
        for (var i = 1; i <= 6; i++) {
          now = baseTime.add(Duration(seconds: i * 2));
          expect(await cache.addRecentQuery('  Sector   $i  '), isTrue);
          now = baseTime.add(Duration(seconds: i * 2 + 1));
          expect(
            await cache.addRecentTerritory(
              sampleTerritory(id: i, nombre: 'Zona $i', usedAt: now),
            ),
            isTrue,
          );
        }

        var recents = await cache.getRecents();
        expect(recents, hasLength(10));
        expect(recents.first, isA<RecentTerritoryEntry>());
        expect((recents.first as RecentTerritoryEntry).id, 6);

        // Deduplica consulta case-insensitive y la mueve al frente.
        now = baseTime.add(const Duration(seconds: 100));
        await cache.addRecentQuery('SECTOR 3');
        recents = await cache.getRecents();
        expect(recents, hasLength(10));
        expect(recents.first, isA<RecentQueryEntry>());
        expect((recents.first as RecentQueryEntry).query, 'SECTOR 3');
        expect(
          recents
              .whereType<RecentQueryEntry>()
              .where((e) => e.query.toLowerCase() == 'sector 3'),
          hasLength(1),
        );

        // Deduplica territorio por (nivel, id) y lo mueve al frente.
        now = baseTime.add(const Duration(seconds: 101));
        await cache.addRecentTerritory(
          sampleTerritory(id: 4, nombre: 'Zona 4 Actualizada', usedAt: now),
        );
        recents = await cache.getRecents();
        expect(recents, hasLength(10));
        expect(recents.first, isA<RecentTerritoryEntry>());
        expect(
          (recents.first as RecentTerritoryEntry).nombre,
          'Zona 4 Actualizada',
        );

        // Rechaza consultas < 2 chars.
        expect(await cache.addRecentQuery(' a '), isFalse);

        // Llenar 45 entradas de caché LRU NO desaloja ninguno de los 10 recientes.
        for (var i = 1; i <= 45; i++) {
          await cache.put(
            key: 'catalog:municipios:$i',
            kind: SectorsCacheKind.catalog,
            payload: '{"items":[{"id":$i}]}',
          );
        }
        expect(cache.entryCount, 40);
        expect(await cache.getRecents(), hasLength(10));

        // Recarga desde disco y valida persistencia íntegra.
        final reloaded = SectorsLocalCache(store: store, clock: () => now);
        final reloadedRecents = await reloaded.getRecents();
        expect(reloadedRecents, hasLength(10));
        expect(reloadedRecents.first, isA<RecentTerritoryEntry>());
        expect(
          (reloadedRecents.first as RecentTerritoryEntry).centroide,
          const GeoPoint(lat: 10.4905, lng: -66.8675),
        );

        // Eliminación individual.
        final removed = await reloaded.removeRecentAt(0);
        expect(removed, isTrue);
        expect(await reloaded.getRecents(), hasLength(9));
        expect(await reloaded.removeRecentAt(99), isFalse);

        final removedByValue = await reloaded.removeRecent(
          (await reloaded.getRecents()).first,
        );
        expect(removedByValue, isTrue);
        expect(await reloaded.getRecents(), hasLength(8));

        // Limpieza total de recientes conserva el caché LRU de respuestas.
        await reloaded.clearRecents();
        expect(await reloaded.getRecents(), isEmpty);
        expect(reloaded.entryCount, 40);
      },
    );

    test(
      'rechaza absolutamente claves privadas prohibidas (lat, lng, device_id)',
      () async {
        // Caso 1: raíz con device_id / lat / lng -> purga silenciosa completa.
        for (final forbidden in const <String>['lat', 'lng', 'device_id']) {
          final raw = jsonEncode(<String, Object?>{
            'schema_version': 1,
            forbidden: 'valor_privado',
            'entries': const <Object?>[],
            'recents': const <Object?>[],
          });
          final store = InMemoryFileStore(initialContent: raw);
          final cache = SectorsLocalCache(store: store, clock: () => baseTime);

          expect(await cache.getRecents(), isEmpty);
          expect(cache.entryCount, 0);
          expect(cache.lastLoadPurgedCorrupt, isTrue);
          expect(await store.read(), isNull);
        }

        // Caso 2: entradas de caché con lat/lng/device_id en metadatos -> purga.
        for (final forbidden in const <String>['lat', 'lng', 'device_id']) {
          final raw = jsonEncode(<String, Object?>{
            'schema_version': 1,
            'entries': <Object?>[
              <String, Object?>{
                'key': 'catalog:estados',
                'kind': 'catalog',
                'payload': '{"items":[]}',
                'saved_at': baseTime.toIso8601String(),
                'ttl_seconds': 300,
                forbidden: 10.5,
              },
            ],
            'recents': const <Object?>[],
          });
          final store = InMemoryFileStore(initialContent: raw);
          final cache = SectorsLocalCache(store: store, clock: () => baseTime);

          expect(await cache.get('catalog:estados'), isNull);
          expect(cache.lastLoadPurgedCorrupt, isTrue);
          expect(await store.read(), isNull);
        }

        // Caso 3: recientes contaminados con lat/lng/device_id (top-level o anidado)
        // se descartan y se reescribe el archivo limpio.
        final mixedRecentsJson = jsonEncode(<String, Object?>{
          'schema_version': 1,
          'entries': const <Object?>[],
          'recents': <Object?>[
            <String, Object?>{
              'type': 'recent_query',
              'query': 'Chacaíto',
              'used_at': baseTime.toIso8601String(),
            },
            <String, Object?>{
              'type': 'recent_query',
              'query': 'ConLat',
              'lat': 10.48,
              'used_at': baseTime.toIso8601String(),
            },
            <String, Object?>{
              'type': 'recent_query',
              'query': 'ConDeviceId',
              'device_id': 'dev-secret',
              'used_at': baseTime.toIso8601String(),
            },
            <String, Object?>{
              'type': 'recent_territory',
              'nivel': 'sector',
              'id': 12,
              'nombre': 'Altamira',
              'lat': 10.49,
              'lng': -66.85,
              'used_at': baseTime.toIso8601String(),
            },
            <String, Object?>{
              'type': 'recent_territory',
              'nivel': 'sector',
              'id': 13,
              'nombre': 'La Castellana',
              'centroide': <String, Object?>{
                'lat': 10.49,
                'lng': -66.85,
                'device_id': 'nested-secret',
              },
              'used_at': baseTime.toIso8601String(),
            },
          ],
        });
        final store = InMemoryFileStore(initialContent: mixedRecentsJson);
        final cache = SectorsLocalCache(store: store, clock: () => baseTime);

        final recents = await cache.getRecents();
        expect(recents, hasLength(1));
        expect((recents.first as RecentQueryEntry).query, 'Chacaíto');

        final cleanedRaw = await store.read();
        expect(cleanedRaw, isNotNull);
        expect(cleanedRaw, isNot(contains('device_id')));
        expect(cleanedRaw, isNot(contains('ConLat')));
        expect(cleanedRaw, isNot(contains('Altamira')));
        expect(cleanedRaw, isNot(contains('La Castellana')));
      },
    );

    test(
      'recupera silenciosamente ante corrupción/esquema incompatible y degrada en memoria si falla disco',
      () async {
        final invalidPayloads = <String>[
          '{json-roto',
          '[]',
          '{"schema_version":99,"entries":[],"recents":[]}',
          '{"schema_version":1,"entries":"bad","recents":[]}',
          '{"schema_version":1,"entries":[],"recents":"bad"}',
          jsonEncode(<String, Object?>{
            'schema_version': 1,
            'entries': <Object?>[
              <String, Object?>{
                'key': 'catalog:estados',
                'kind': 'catalog',
                'payload': '{"items":[]}',
                'saved_at': baseTime.toIso8601String(),
                'ttl_seconds': 300,
              },
              <String, Object?>{
                'key': 'catalog:estados',
                'kind': 'catalog',
                'payload': '{"items":[]}',
                'saved_at': baseTime.toIso8601String(),
                'ttl_seconds': 300,
              },
            ],
            'recents': const <Object?>[],
          }),
        ];

        for (final raw in invalidPayloads) {
          final store = InMemoryFileStore(initialContent: raw);
          final cache = SectorsLocalCache(store: store, clock: () => baseTime);

          await cache.ensureLoaded();
          expect(cache.lastLoadPurgedCorrupt, isTrue);
          expect(cache.entryCount, 0);
          expect(await cache.getRecents(), isEmpty);
          expect(await store.read(), isNull);
        }

        // Fallo de disco en lectura y escritura: sin crash, opera en memoria.
        final failingStore = _FailingFileStore(
          failOnRead: true,
          failOnWrite: true,
        );
        final degradedCache = SectorsLocalCache(
          store: failingStore,
          clock: () => baseTime,
        );

        await degradedCache.ensureLoaded();
        expect(degradedCache.lastLoadPurgedCorrupt, isTrue);

        final saved = await degradedCache.put(
          key: SectorsLocalCache.estadosKey(),
          kind: SectorsCacheKind.catalog,
          payload: '{"items":[]}',
        );
        expect(saved, isTrue);
        expect(degradedCache.persistenceDegraded, isTrue);
        expect(await degradedCache.get(SectorsLocalCache.estadosKey()), isNotNull);

        expect(await degradedCache.addRecentQuery('Sabana Grande'), isTrue);
        expect(await degradedCache.getRecents(), hasLength(1));
      },
    );
  });

  group('SectorsRepository — caché, offline, normalización y paginación', () {
    test(
      'consulta < 2 chars no llama HTTP ni caché y normaliza q antes de consultar',
      () async {
        final captured = <Uri>[];
        final store = InMemoryFileStore();
        final cache = SectorsLocalCache(store: store, clock: () => baseTime);
        final client = SectorsHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient((req) async {
            captured.add(req.url);
            return jsonHttpResponse(
              200,
              searchEnvelope(
                items: <Object?>[
                  searchItemJson(id: 1, nivel: 'sector', nombre: '23 de Enero'),
                ],
                total: 1,
              ),
            );
          }),
        );
        final repo = SectorsRepository(
          httpClient: client,
          localCache: cache,
          clock: () => baseTime,
        );

        for (final shortQuery in const <String>['', '   ', 'a', '  x  ']) {
          final res = await repo.searchSectors(query: shortQuery);
          expect(res, isA<SectorsRepoSuccess<SectorSearchPageResult>>());
          final ok = res as SectorsRepoSuccess<SectorSearchPageResult>;
          expect(ok.data.page.items, isEmpty);
          expect(ok.data.normalizedQuery.canTriggerSearch, isFalse);
          expect(ok.isFromCache, isFalse);
        }
        expect(captured, isEmpty);
        expect(cache.entryCount, 0);

        final res = await repo.searchSectors(query: '   23   de\tEnero   ');
        expect(res, isA<SectorsRepoSuccess<SectorSearchPageResult>>());
        final ok = res as SectorsRepoSuccess<SectorSearchPageResult>;
        expect(ok.data.normalizedQuery.query, '23 de Enero');
        expect(ok.data.normalizedQuery.wasTruncated, isFalse);
        expect(captured, hasLength(1));
        expect(captured.first.queryParameters['q'], '23 de Enero');

        // Truncado a 100 chars.
        final longRes = await repo.searchSectors(query: 'a' * 105);
        expect(longRes, isA<SectorsRepoSuccess<SectorSearchPageResult>>());
        final longOk = longRes as SectorsRepoSuccess<SectorSearchPageResult>;
        expect(longOk.data.normalizedQuery.query, 'a' * 100);
        expect(longOk.data.normalizedQuery.wasTruncated, isTrue);
        expect(captured.last.queryParameters['q'], 'a' * 100);

        // Parámetros de paginación inválidos no llaman HTTP.
        final callsBefore = captured.length;
        final badPage = await repo.searchSectors(query: 'Caracas', page: 0);
        final badLimit = await repo.searchSectors(query: 'Caracas', limit: 51);
        expect(badPage, isA<SectorsRepoFailure<SectorSearchPageResult>>());
        expect(badLimit, isA<SectorsRepoFailure<SectorSearchPageResult>>());
        expect(captured.length, callsBefore);
      },
    );

    test(
      'sirve caché vigente sin red y degrada a caché expirado con isStale/cachedAt en fallo offline/error',
      () async {
        var now = baseTime;
        var mode = 'ok';
        var httpCalls = 0;

        final store = InMemoryFileStore();
        final cache = SectorsLocalCache(store: store, clock: () => now);
        final client = SectorsHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient((req) async {
            httpCalls++;
            if (mode == 'network_error') {
              throw const SocketException('offline');
            }
            if (mode == '429') {
              return jsonHttpResponse(429, const <String, Object?>{
                'error': <String, Object?>{'message': 'rate limit'},
              });
            }
            if (mode == '503') {
              return jsonHttpResponse(503, const <String, Object?>{});
            }
            if (mode == '404') {
              return jsonHttpResponse(404, const <String, Object?>{});
            }
            if (mode == '400') {
              return jsonHttpResponse(400, const <String, Object?>{});
            }
            if (mode == 'invalid_200') {
              return http.Response('{"bad":true}', 200);
            }
            return jsonHttpResponse(200, <String, Object?>{
              'items': <Object?>[
                estadoJson(id: 2, nombre: 'Miranda'),
                estadoJson(id: 1, nombre: 'Distrito Capital'),
              ],
            });
          }),
        );
        final repo = SectorsRepository(
          httpClient: client,
          localCache: cache,
          clock: () => now,
        );

        // Primera llamada: red -> guarda en caché y preserva orden del servidor.
        final first = await repo.listEstados();
        expect(first, isA<SectorsRepoSuccess<List<TerritorialEstadoSummary>>>());
        final ok1 = first as SectorsRepoSuccess<List<TerritorialEstadoSummary>>;
        expect(ok1.isFromCache, isFalse);
        expect(ok1.isStale, isFalse);
        expect(ok1.cachedAt, isNull);
        expect(ok1.data.map((e) => e.id).toList(), <int>[2, 1]);
        expect(httpCalls, 1);

        // Dentro de TTL (300 s): sirve caché sin HTTP.
        now = baseTime.add(const Duration(seconds: 250));
        final cached = await repo.listEstados();
        expect(cached, isA<SectorsRepoSuccess<List<TerritorialEstadoSummary>>>());
        final ok2 = cached as SectorsRepoSuccess<List<TerritorialEstadoSummary>>;
        expect(ok2.isFromCache, isTrue);
        expect(ok2.isStale, isFalse);
        expect(ok2.cachedAt, baseTime);
        expect(httpCalls, 1);

        // Expirado (301 s) + fallo de red / 429 / 503 -> usa caché vencido.
        now = baseTime.add(const Duration(seconds: 301));
        for (final transientMode in const <String>['network_error', '429', '503']) {
          mode = transientMode;
          final staleRes = await repo.listEstados();
          expect(
            staleRes,
            isA<SectorsRepoSuccess<List<TerritorialEstadoSummary>>>(),
          );
          final stale =
              staleRes as SectorsRepoSuccess<List<TerritorialEstadoSummary>>;
          expect(stale.isFromCache, isTrue);
          expect(stale.isStale, isTrue);
          expect(stale.isOffline, isTrue);
          expect(stale.cachedAt, baseTime);
          expect(stale.noticeMessage, isNotNull);
          expect(stale.noticeMessage, contains('sin conexión'));
          expect(stale.data.map((e) => e.id).toList(), <int>[2, 1]);
        }

        // Errores no transitorios (400, 404, 200 inválido) NO se enmascaran con caché.
        for (final nonFallbackMode in const <String>['400', '404', 'invalid_200']) {
          mode = nonFallbackMode;
          final errRes = await repo.listEstados();
          expect(
            errRes,
            isA<SectorsRepoFailure<List<TerritorialEstadoSummary>>>(),
          );
        }

        // forceRefresh ignora caché vigente.
        now = baseTime;
        mode = 'ok';
        final beforeForce = httpCalls;
        final forced = await repo.listEstados(forceRefresh: true);
        expect(forced, isA<SectorsRepoSuccess<List<TerritorialEstadoSummary>>>());
        expect(httpCalls, beforeForce + 1);
      },
    );

    test(
      'catálogos jerárquicos parsean defensivamente por ítem y fallan en envoltorio inválido',
      () async {
        final store = InMemoryFileStore();
        final cache = SectorsLocalCache(store: store, clock: () => baseTime);
        final client = SectorsHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient((req) async {
            if (req.url.path.endsWith('/municipios')) {
              return jsonHttpResponse(200, <String, Object?>{
                'items': <Object?>[
                  municipioJson(id: 20, nombre: 'Chacao'),
                  const <String, Object?>{'id': -1, 'nombre': 'Roto'},
                  municipioJson(id: 10, nombre: 'Libertador'),
                ],
              });
            }
            if (req.url.path.endsWith('/parroquias')) {
              return jsonHttpResponse(200, <String, Object?>{
                'items': <Object?>[
                  parroquiaJson(id: 100, nombre: 'El Recreo'),
                  null,
                ],
              });
            }
            if (req.url.path.endsWith('/100/sectores')) {
              return jsonHttpResponse(200, const <String, Object?>{
                'items': <Object?>[],
              });
            }
            if (req.url.path.endsWith('/101/sectores')) {
              return jsonHttpResponse(200, <String, Object?>{
                'items': <Object?>[
                  sectorJson(id: 500, nombre: 'Chacaíto', parroquiaId: 101),
                  const <String, Object?>{'id': 0, 'nombre': 'Malformado'},
                ],
              });
            }
            return http.Response('{"data":[]}', 200);
          }),
        );
        final repo = SectorsRepository(
          httpClient: client,
          localCache: cache,
          clock: () => baseTime,
        );

        final municipios = await repo.listMunicipios(1);
        expect(
          municipios,
          isA<SectorsRepoSuccess<List<TerritorialMunicipioSummary>>>(),
        );
        expect(
          (municipios as SectorsRepoSuccess<List<TerritorialMunicipioSummary>>)
              .data
              .map((m) => m.id)
              .toList(),
          <int>[20, 10],
        );

        final parroquias = await repo.listParroquias(10);
        expect(
          parroquias,
          isA<SectorsRepoSuccess<List<TerritorialParroquiaSummary>>>(),
        );
        expect(
          (parroquias as SectorsRepoSuccess<List<TerritorialParroquiaSummary>>)
              .data,
          hasLength(1),
        );

        final sectores = await repo.listSectores(100);
        expect(sectores, isA<SectorsRepoSuccess<List<SectorItem>>>());
        expect(
          (sectores as SectorsRepoSuccess<List<SectorItem>>).data,
          isEmpty,
        );

        final sectoresNoVacios = await repo.listSectores(101);
        expect(sectoresNoVacios, isA<SectorsRepoSuccess<List<SectorItem>>>());
        expect(
          (sectoresNoVacios as SectorsRepoSuccess<List<SectorItem>>)
              .data
              .map((s) => s.id)
              .toList(),
          <int>[500],
        );

        final badEnvelope = await repo.listEstados();
        expect(
          badEnvelope,
          isA<SectorsRepoFailure<List<TerritorialEstadoSummary>>>(),
        );
        expect(
          (badEnvelope as SectorsRepoFailure<List<TerritorialEstadoSummary>>)
              .message,
          SectorErrorMessages.invalidPayload,
        );
        expect(await cache.get(SectorsLocalCache.estadosKey()), isNull);
      },
    );

    test(
      'búsqueda descarta ítems malformados conservando rawItemCount y elimina payload corrupto en caché',
      () async {
        final store = InMemoryFileStore();
        final cache = SectorsLocalCache(store: store, clock: () => baseTime);

        // Pre-carga entrada de caché cuyo payload JSON interno está corrupto.
        await cache.put(
          key: SectorsLocalCache.searchKey(
            normalizedQuery: 'chacaíto',
            page: 1,
            limit: 20,
          ),
          kind: SectorsCacheKind.search,
          payload: '{"broken":',
        );

        final client = SectorsHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient(
            (_) async => jsonHttpResponse(
              200,
              searchEnvelope(
                items: <Object?>[
                  searchItemJson(id: 1, nivel: 'sector', nombre: 'Chacaíto'),
                  const <String, Object?>{'id': 99, 'nivel': 'invalido'},
                ],
                page: 1,
                limit: 20,
                total: 2,
              ),
            ),
          ),
        );
        final repo = SectorsRepository(
          httpClient: client,
          localCache: cache,
          clock: () => baseTime,
        );

        final result = await repo.searchSectors(query: 'Chacaíto');
        expect(result, isA<SectorsRepoSuccess<SectorSearchPageResult>>());
        final ok = result as SectorsRepoSuccess<SectorSearchPageResult>;
        expect(ok.isFromCache, isFalse);
        expect(ok.data.page.items, hasLength(1));
        expect(ok.data.rawItemCount, 2);

        // La nueva respuesta válida queda cacheada y conserva rawItemCount = 2.
        final cached = await repo.searchSectors(query: 'Chacaíto');
        final okCached = cached as SectorsRepoSuccess<SectorSearchPageResult>;
        expect(okCached.isFromCache, isTrue);
        expect(okCached.data.page.items, hasLength(1));
        expect(okCached.data.rawItemCount, 2);
      },
    );

    test(
      'deduplica por (nivel, id) y detiene paginación en pageItems.isEmpty || accumulatedRawCount >= total',
      () {
        final itemSector1 = SectorSearchItem.tryFromJson(
          searchItemJson(id: 1, nivel: 'sector', nombre: 'Centro'),
        )!;
        final itemParroquia1 = SectorSearchItem.tryFromJson(
          searchItemJson(id: 1, nivel: 'parroquia', nombre: 'Centro'),
        )!;
        final itemSector2 = SectorSearchItem.tryFromJson(
          searchItemJson(id: 2, nivel: 'sector', nombre: 'Chacaíto'),
        )!;

        // Mismo id en distintos niveles NO colisionan.
        final dedup = deduplicateSearchItems(<SectorSearchItem>[
          itemSector1,
          itemParroquia1,
          itemSector1,
          itemSector2,
        ]);
        expect(dedup, hasLength(3));
        expect(dedup[0].nivel, SearchResultLevel.sector);
        expect(dedup[1].nivel, SearchResultLevel.parroquia);
        expect(dedup[2].id, 2);

        // Página 1 con 2 ítems brutos (1 repetido) sobre total=4 -> continúa.
        final afterPage1 = mergeSearchPage(
          previous: AccumulatedSearchResults.empty(),
          nextPage: SectorSearchPage(
            items: <SectorSearchItem>[itemSector1, itemSector1],
            page: 1,
            limit: 2,
            total: 4,
          ),
          rawPageItemCount: 2,
        );
        expect(afterPage1.items, hasLength(1));
        expect(afterPage1.accumulatedRawCount, 2);
        expect(afterPage1.hasMore, isTrue);

        // Página 2 repite ítems alcanzando accumulatedRawCount == total (4) -> detiene.
        final afterPage2 = mergeSearchPage(
          previous: afterPage1,
          nextPage: SectorSearchPage(
            items: <SectorSearchItem>[itemSector1, itemSector2],
            page: 2,
            limit: 2,
            total: 4,
          ),
          rawPageItemCount: 2,
        );
        expect(afterPage2.items, hasLength(2));
        expect(afterPage2.accumulatedRawCount, 4);
        expect(afterPage2.hasMore, isFalse);

        // Página vacía detiene aunque accumulatedRawCount < total.
        final afterEmpty = mergeSearchPage(
          previous: afterPage1,
          nextPage: SectorSearchPage(
            items: const <SectorSearchItem>[],
            page: 2,
            limit: 2,
            total: 100,
          ),
          rawPageItemCount: 0,
        );
        expect(afterEmpty.hasMore, isFalse);

        // Ítems malformados filtrados no bloquean la parada cuando rawCount >= total.
        final afterMalformedTail = mergeSearchPage(
          previous: afterPage1,
          nextPage: SectorSearchPage(
            items: <SectorSearchItem>[itemSector2],
            page: 2,
            limit: 2,
            total: 4,
          ),
          rawPageItemCount: 2,
        );
        expect(afterMalformedTail.accumulatedRawCount, 4);
        expect(afterMalformedTail.hasMore, isFalse);
      },
    );
  });
}

class _FailingFileStore implements KeyValueFileStore {
  _FailingFileStore({this.failOnRead = false, this.failOnWrite = false});

  final bool failOnRead;
  final bool failOnWrite;

  @override
  Future<String?> read() async {
    if (failOnRead) {
      throw const FileSystemException('disk read failure');
    }
    return null;
  }

  @override
  Future<void> write(String value) async {
    if (failOnWrite) {
      throw const FileSystemException('disk write failure');
    }
  }

  @override
  Future<void> clear() async {
    // Permite purga silenciosa sin propagar.
  }
}
