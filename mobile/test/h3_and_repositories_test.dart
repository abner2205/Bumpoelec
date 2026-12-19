import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/network/map_http_client.dart';
import 'package:bumpoelec_mobile/features/map/data/admin_boundaries_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/infrastructure_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/map_state_repository.dart';
import 'package:bumpoelec_mobile/features/map/domain/h3_boundary_service.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _FakeAssetBundle extends CachingAssetBundle {
  _FakeAssetBundle(this.assets);

  final Map<String, Uint8List> assets;
  final Map<String, int> loadCounts = <String, int>{};

  @override
  Future<ByteData> load(String key) async {
    loadCounts[key] = (loadCounts[key] ?? 0) + 1;
    final bytes = assets[key];
    if (bytes == null) {
      throw FlutterError('Asset no encontrado: $key');
    }
    return ByteData.sublistView(bytes);
  }
}

class _FakeH3BoundaryService implements H3BoundaryService {
  _FakeH3BoundaryService(this.validBoundaries);

  final Map<String, List<GeoPoint>> validBoundaries;

  @override
  Future<Map<String, List<GeoPoint>>> buildBoundaries(
    Iterable<String> h3Indexes,
  ) async {
    final result = <String, List<GeoPoint>>{};
    for (final raw in h3Indexes) {
      final key = raw.trim();
      if (tryParseH3Index(key) == null) {
        continue;
      }
      final ring = validBoundaries[key];
      if (ring == null) {
        continue;
      }
      final closed = normalizeClosedH3Ring(ring);
      if (closed != null) {
        result[key] = closed;
      }
    }
    return Map<String, List<GeoPoint>>.unmodifiable(result);
  }
}

Uint8List _gzipJson(Map<String, Object?> json) {
  final encoded = utf8.encode(jsonEncode(json));
  return Uint8List.fromList(gzip.encode(encoded));
}

Map<String, Object?> _sampleGeoJson({
  required List<Map<String, Object?>> features,
}) {
  return <String, Object?>{
    'type': 'FeatureCollection',
    'features': features,
  };
}

Map<String, Object?> _polygonFeature({
  required String pcode,
  required String nombre,
  double baseLng = -67.0,
  double baseLat = 10.0,
}) {
  return <String, Object?>{
    'type': 'Feature',
    'properties': <String, Object?>{
      'pcode': pcode,
      'nombre': nombre,
    },
    'geometry': <String, Object?>{
      'type': 'Polygon',
      'coordinates': <Object?>[
        <Object?>[
          <double>[baseLng, baseLat],
          <double>[baseLng + 0.1, baseLat],
          <double>[baseLng + 0.1, baseLat + 0.1],
          <double>[baseLng, baseLat + 0.1],
          <double>[baseLng, baseLat],
        ],
      ],
    },
  };
}

void main() {
  const config = AppConfig(apiBaseUrl: 'https://api.bumpoelec.test');
  final baseTime = DateTime.utc(2026, 12, 19, 14, 0, 0);

  group('AdminBoundariesRepository', () {
    test(
      'descomprime gzip fuera del hilo principal y cachea colecciones en memoria',
      () async {
        final bundle = _FakeAssetBundle(<String, Uint8List>{
          AdminBoundariesRepository.estadosAssetPath: _gzipJson(
            _sampleGeoJson(
              features: <Map<String, Object?>>[
                _polygonFeature(pcode: 'VE01', nombre: 'Distrito Capital'),
                _polygonFeature(
                  pcode: 'VE15',
                  nombre: 'Miranda',
                  baseLng: -66.8,
                ),
              ],
            ),
          ),
        });

        final repository = AdminBoundariesRepository(bundle: bundle);

        final first = await repository.loadEstados();
        final second = await repository.loadLevel(MapLevel.estado);

        expect(first.hasError, isFalse);
        expect(first.isUsable, isTrue);
        expect(first.collection.features.length, 2);
        expect(first.collection.byPcode['VE01']?.nombre, 'Distrito Capital');
        expect(second.collection.features.length, 2);
        expect(
          bundle.loadCounts[AdminBoundariesRepository.estadosAssetPath],
          1,
        );
      },
    );

    test(
      'degrada sin lanzar excepción ante asset corrupto, vacío o faltante',
      () async {
        final bundle = _FakeAssetBundle(<String, Uint8List>{
          AdminBoundariesRepository.estadosAssetPath: Uint8List.fromList(
            <int>[1, 2, 3, 4, 5],
          ),
          AdminBoundariesRepository.municipiosAssetPath: Uint8List(0),
          // parroquiasAssetPath ausente intencionalmente
        });

        final repository = AdminBoundariesRepository(bundle: bundle);

        final estados = await repository.loadLevel(MapLevel.estado);
        final municipios = await repository.loadLevel(MapLevel.municipio);
        final parroquias = await repository.loadLevel(MapLevel.parroquia);

        expect(estados.hasError, isTrue);
        expect(estados.isUsable, isFalse);
        expect(estados.collection.isEmpty, isTrue);

        expect(municipios.hasError, isTrue);
        expect(municipios.isUsable, isFalse);
        expect(municipios.collection.isEmpty, isTrue);

        expect(parroquias.hasError, isTrue);
        expect(parroquias.isUsable, isFalse);
        expect(parroquias.collection.isEmpty, isTrue);
      },
    );

    test(
      'une por pcode, pinta ausentes sin_datos, descarta desconocidos y preserva parroquiaId',
      () async {
        final bundle = _FakeAssetBundle(<String, Uint8List>{
          AdminBoundariesRepository.parroquiasAssetPath: _gzipJson(
            _sampleGeoJson(
              features: <Map<String, Object?>>[
                _polygonFeature(pcode: 'VE010101', nombre: 'Altagracia'),
                _polygonFeature(pcode: 'VE010102', nombre: 'Candelaria'),
                _polygonFeature(pcode: 'VE010103', nombre: 'Catedral'),
              ],
            ),
          ),
        });
        final repository = AdminBoundariesRepository(bundle: bundle);
        final loadResult = await repository.loadLevel(MapLevel.parroquia);
        expect(loadResult.isUsable, isTrue);

        final payload = MapStatePayload(
          level: MapLevel.parroquia,
          generadoAt: baseTime,
          aggregatedItems: <MapAggregatedItem>[
            MapAggregatedItem(
              id: '42',
              pcode: 'VE010101',
              nombre: 'Altagracia Oficial',
              estado: CellStatus.sinLuzConfirmado,
              conteos: const AggregatedCounts(
                sinLuzConfirmado: 3,
                sinLuzProbable: 1,
                conLuz: 0,
                celdasConDatos: 4,
              ),
              porcentajeAfectacion: 100.0,
              ultimaActualizacion: baseTime,
            ),
            MapAggregatedItem(
              id: 'non-numeric',
              pcode: 'VE010102',
              estado: CellStatus.conLuz,
              conteos: const AggregatedCounts(
                sinLuzConfirmado: 0,
                sinLuzProbable: 0,
                conLuz: 2,
                celdasConDatos: 2,
              ),
              porcentajeAfectacion: 0.0,
              ultimaActualizacion: baseTime,
            ),
            const MapAggregatedItem(
              id: '999',
              pcode: 'VE999999',
              estado: CellStatus.sinLuzProbable,
              conteos: AggregatedCounts.zero,
              porcentajeAfectacion: 50.0,
            ),
          ],
        );

        final layer = repository.joinWithMapState(loadResult.collection, payload);

        expect(layer.discardedUnknownPcodes, 1);
        expect(layer.features.length, 3);

        final altagracia = layer.features.firstWhere(
          (f) => f.pcode == 'VE010101',
        );
        expect(altagracia.estado, CellStatus.sinLuzConfirmado);
        expect(altagracia.displayName, 'Altagracia Oficial');
        expect(altagracia.parroquiaId, 42);
        expect(altagracia.ultimaActualizacion, baseTime);

        final candelaria = layer.features.firstWhere(
          (f) => f.pcode == 'VE010102',
        );
        expect(candelaria.estado, CellStatus.conLuz);
        expect(candelaria.parroquiaId, isNull);

        final catedral = layer.features.firstWhere(
          (f) => f.pcode == 'VE010103',
        );
        expect(catedral.estado, CellStatus.sinDatos);
        expect(catedral.ultimaActualizacion, isNull);
        expect(catedral.parroquiaId, isNull);
        expect(catedral.conteos, AggregatedCounts.zero);
      },
    );

    test(
      'no preserva parroquiaId en niveles estado ni municipio aunque id sea entero',
      () async {
        final bundle = _FakeAssetBundle(<String, Uint8List>{
          AdminBoundariesRepository.estadosAssetPath: _gzipJson(
            _sampleGeoJson(
              features: <Map<String, Object?>>[
                _polygonFeature(pcode: 'VE01', nombre: 'Distrito Capital'),
              ],
            ),
          ),
        });
        final repository = AdminBoundariesRepository(bundle: bundle);
        final loadResult = await repository.loadLevel(MapLevel.estado);

        final payload = MapStatePayload(
          level: MapLevel.estado,
          generadoAt: baseTime,
          aggregatedItems: const <MapAggregatedItem>[
            MapAggregatedItem(
              id: '7',
              pcode: 'VE01',
              estado: CellStatus.conLuz,
              conteos: AggregatedCounts.zero,
              porcentajeAfectacion: 0.0,
            ),
          ],
        );

        final layer = repository.joinWithMapState(loadResult.collection, payload);
        expect(layer.features.single.parroquiaId, isNull);
      },
    );
  });

  group('MapStateRepository', () {
    test(
      'omite bbox en niveles administrativos y lo incluye en niveles H3',
      () async {
        final requestedUris = <Uri>[];
        final client = MapHttpClient(
          httpClient: MockClient((request) async {
            requestedUris.add(request.url);
            final level = request.url.queryParameters['level'] ?? 'estado';
            return http.Response(
              jsonEncode(<String, Object?>{
                'level': level,
                'generado_at': baseTime.toIso8601String(),
                'items': <Object?>[],
              }),
              200,
              headers: const <String, String>{'etag': '"e1"'},
            );
          }),
        );
        final cache = LocalMapCache(
          store: InMemoryFileStore(),
          clock: () => baseTime,
        );
        final repo = MapStateRepository(
          config: config,
          httpClient: client,
          cache: cache,
          clock: () => baseTime,
        );

        await repo.fetchState(
          level: MapLevel.estado,
          formattedBbox: '-67.000,10.000,-66.000,11.000',
        );
        await repo.fetchState(
          level: MapLevel.municipio,
          formattedBbox: '-67.000,10.000,-66.000,11.000',
        );
        await repo.fetchState(
          level: MapLevel.parroquia,
          formattedBbox: '-67.000,10.000,-66.000,11.000',
        );
        await repo.fetchState(
          level: MapLevel.h3Res7,
          formattedBbox: '-67.000,10.000,-66.500,10.500',
        );

        expect(requestedUris.length, 4);
        expect(requestedUris[0].queryParameters.containsKey('bbox'), isFalse);
        expect(requestedUris[1].queryParameters.containsKey('bbox'), isFalse);
        expect(requestedUris[2].queryParameters.containsKey('bbox'), isFalse);
        expect(
          requestedUris[3].queryParameters['bbox'],
          '-67.000,10.000,-66.500,10.500',
        );
        expect(
          requestedUris[3].query,
          'level=h3_res7&bbox=-67.000,10.000,-66.500,10.500',
        );
        expect(cache.getByKey('estado'), isNotNull);
        expect(cache.getByKey('municipio'), isNotNull);
        expect(cache.getByKey('parroquia'), isNotNull);
        expect(
          cache.getByKey('h3_res7|-67.000,10.000,-66.500,10.500'),
          isNotNull,
        );
      },
    );

    test(
      'filtra defensivamente sin_datos en h3_res7 y h3_res8',
      () async {
        final client = MapHttpClient(
          httpClient: MockClient((request) async {
            final level = request.url.queryParameters['level'];
            if (level == 'h3_res8') {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'level': 'h3_res8',
                  'generado_at': baseTime.toIso8601String(),
                  'items': <Object?>[
                    <String, Object?>{
                      'id': '884c145633fffff',
                      'h3_res7': '874c14563ffffff',
                      'parroquia_id': 1,
                      'municipio_id': 1,
                      'estado_id': 1,
                      'estado': 'sin_datos',
                      'ultima_actualizacion': baseTime.toIso8601String(),
                      'reportes_episodio_count': 0,
                      'tiempo_estimado_muestras': 0,
                    },
                    <String, Object?>{
                      'id': '884c145637fffff',
                      'h3_res7': '874c14563ffffff',
                      'parroquia_id': 1,
                      'municipio_id': 1,
                      'estado_id': 1,
                      'estado': 'sin_luz_confirmado',
                      'ultima_actualizacion': baseTime.toIso8601String(),
                      'reportes_episodio_count': 4,
                      'tiempo_estimado_muestras': 0,
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode(<String, Object?>{
                'level': 'h3_res7',
                'generado_at': baseTime.toIso8601String(),
                'items': <Object?>[
                  <String, Object?>{
                    'id': '874c14563ffffff',
                    'estado': 'sin_datos',
                    'conteos': <String, int>{
                      'sin_luz_confirmado': 0,
                      'sin_luz_probable': 0,
                      'con_luz': 0,
                      'celdas_con_datos': 0,
                    },
                    'porcentaje_afectacion': 0.0,
                  },
                  <String, Object?>{
                    'id': '874c14567ffffff',
                    'estado': 'con_luz',
                    'conteos': <String, int>{
                      'sin_luz_confirmado': 0,
                      'sin_luz_probable': 0,
                      'con_luz': 2,
                      'celdas_con_datos': 2,
                    },
                    'porcentaje_afectacion': 0.0,
                  },
                ],
              }),
              200,
            );
          }),
        );
        final cache = LocalMapCache(store: InMemoryFileStore());
        final repo = MapStateRepository(
          config: config,
          httpClient: client,
          cache: cache,
          clock: () => baseTime,
        );

        final res8 = await repo.fetchState(
          level: MapLevel.h3Res8,
          formattedBbox: '-66.920,10.480,-66.880,10.520',
        );
        final res7 = await repo.fetchState(
          level: MapLevel.h3Res7,
          formattedBbox: '-67.000,10.400,-66.800,10.600',
        );

        expect(res8, isA<MapStateFetchResult>());
        expect((res8 as MapStateFetchResult).payload!.h3Res8Items.length, 1);
        expect(res8.payload!.h3Res8Items.single.id, '884c145637fffff');

        expect(res7, isA<MapStateFetchResult>());
        expect((res7 as MapStateFetchResult).payload!.aggregatedItems.length, 1);
        expect(res7.payload!.aggregatedItems.single.id, '874c14567ffffff');
      },
    );

    test(
      'ETag/304 con caché íntegra actualiza lastVerifiedAt y maxAgeSeconds',
      () async {
        var now = baseTime;
        String? capturedIfNoneMatch;
        var callCount = 0;

        final client = MapHttpClient(
          httpClient: MockClient((request) async {
            callCount++;
            capturedIfNoneMatch = request.headers['If-None-Match'];
            if (callCount == 1) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'level': 'estado',
                  'generado_at': baseTime.toIso8601String(),
                  'items': <Object?>[
                    <String, Object?>{
                      'id': '1',
                      'pcode': 'VE01',
                      'nombre': 'Distrito Capital',
                      'estado': 'con_luz',
                      'conteos': <String, int>{
                        'sin_luz_confirmado': 0,
                        'sin_luz_probable': 0,
                        'con_luz': 5,
                        'celdas_con_datos': 5,
                      },
                      'porcentaje_afectacion': 0.0,
                      'ultima_actualizacion': baseTime.toIso8601String(),
                    },
                  ],
                }),
                200,
                headers: const <String, String>{
                  'etag': '"estado-v1"',
                  'cache-control': 'max-age=60',
                },
              );
            }
            return http.Response(
              '',
              304,
              headers: const <String, String>{
                'etag': '"estado-v1"',
                'cache-control': 'max-age=120',
              },
            );
          }),
        );

        final cache = LocalMapCache(
          store: InMemoryFileStore(),
          clock: () => now,
        );
        final repo = MapStateRepository(
          config: config,
          httpClient: client,
          cache: cache,
          clock: () => now,
        );

        final first =
            await repo.fetchState(level: MapLevel.estado) as MapStateFetchResult;
        expect(first.isOffline, isFalse);
        expect(first.notModified, isFalse);
        expect(first.lastVerifiedAt, baseTime);

        now = baseTime.add(const Duration(minutes: 5));
        final second =
            await repo.fetchState(level: MapLevel.estado) as MapStateFetchResult;

        expect(capturedIfNoneMatch, '"estado-v1"');
        expect(second.isOffline, isFalse);
        expect(second.notModified, isTrue);
        expect(second.hasData, isTrue);
        expect(second.savedAt, baseTime);
        expect(second.lastVerifiedAt, now);
        expect(second.freshness.maxAgeSeconds, 120);
        expect(cache.getByKey('estado')?.lastVerifiedAt, now);
        expect(cache.getByKey('estado')?.maxAgeSeconds, 120);
      },
    );

    test(
      'reintenta una sola vez sin If-None-Match cuando recibe 304 sin caché válida',
      () async {
        final seenIfNoneMatch = <String?>[];
        final client = MapHttpClient(
          httpClient: MockClient((request) async {
            seenIfNoneMatch.add(request.headers['If-None-Match']);
            if (seenIfNoneMatch.length == 1) {
              return http.Response('', 304);
            }
            return http.Response(
              jsonEncode(<String, Object?>{
                'level': 'estado',
                'generado_at': baseTime.toIso8601String(),
                'items': <Object?>[],
              }),
              200,
              headers: const <String, String>{'etag': '"estado-fresh"'},
            );
          }),
        );

        final cache = LocalMapCache(store: InMemoryFileStore());
        // Simula entrada corrupta en caché para estado.
        await cache.put(
          key: 'estado',
          etag: '"etag-corrupto"',
          payload: '{json-corrupto',
          savedAt: baseTime,
        );

        final repo = MapStateRepository(
          config: config,
          httpClient: client,
          cache: cache,
          clock: () => baseTime,
        );

        final result =
            await repo.fetchState(level: MapLevel.estado) as MapStateFetchResult;

        expect(seenIfNoneMatch.length, 2);
        expect(seenIfNoneMatch[0], isNull);
        expect(seenIfNoneMatch[1], isNull);
        expect(result.hasData, isTrue);
        expect(result.isOffline, isFalse);
        expect(cache.getByKey('estado')?.etag, '"estado-fresh"');
      },
    );

    test(
      'no entra en bucle si 304 vuelve a llegar tras el único reintento',
      () async {
        var calls = 0;
        final client = MapHttpClient(
          httpClient: MockClient((request) async {
            calls++;
            return http.Response('', 304);
          }),
        );
        final cache = LocalMapCache(store: InMemoryFileStore());
        final repo = MapStateRepository(
          config: config,
          httpClient: client,
          cache: cache,
          clock: () => baseTime,
        );

        final result =
            await repo.fetchState(level: MapLevel.estado) as MapStateFetchResult;

        expect(calls, 2);
        expect(result.hasData, isFalse);
        expect(result.isOffline, isTrue);
        expect(result.statusCode, 304);
      },
    );

    test(
      'retorna MapStateStaleResult cuando la respuesta queda descartada por secuencia',
      () async {
        final completer = Completer<http.Response>();
        final client = MapHttpClient(
          httpClient: MockClient((request) => completer.future),
        );
        final cache = LocalMapCache(store: InMemoryFileStore());
        final repo = MapStateRepository(
          config: config,
          httpClient: client,
          cache: cache,
          clock: () => baseTime,
        );

        final pending = repo.fetchState(level: MapLevel.estado);
        repo.cancelPending();
        completer.complete(
          http.Response(
            jsonEncode(<String, Object?>{
              'level': 'estado',
              'generado_at': baseTime.toIso8601String(),
              'items': <Object?>[],
            }),
            200,
          ),
        );

        final result = await pending;
        expect(result, isA<MapStateStaleResult>());
      },
    );

    test(
      'fallback offline sirve misma clave o capa administrativa y marca > 12 h',
      () async {
        final store = InMemoryFileStore();
        final savedAt = baseTime;
        final cache = LocalMapCache(store: store, clock: () => savedAt);
        await cache.put(
          key: 'parroquia',
          etag: '"p-v1"',
          payload: jsonEncode(<String, Object?>{
            'level': 'parroquia',
            'generado_at': savedAt.toIso8601String(),
            'items': <Object?>[],
          }),
          savedAt: savedAt,
          lastVerifiedAt: savedAt,
        );

        final client = MapHttpClient(
          httpClient: MockClient((request) async {
            throw const SocketException('sin red');
          }),
        );

        var now = baseTime.add(const Duration(hours: 13));
        final repo = MapStateRepository(
          config: config,
          httpClient: client,
          cache: cache,
          clock: () => now,
        );

        // Fallback a capa administrativa previa cuando falta la clave H3 exacta.
        final h3Fallback = await repo.fetchState(
          level: MapLevel.h3Res7,
          formattedBbox: '-67.000,10.000,-66.500,10.500',
        ) as MapStateFetchResult;

        expect(h3Fallback.hasData, isTrue);
        expect(h3Fallback.isOffline, isTrue);
        expect(h3Fallback.isFallbackLayer, isTrue);
        expect(h3Fallback.payload?.level, MapLevel.parroquia);
        expect(h3Fallback.savedAt, savedAt);
        expect(h3Fallback.lastVerifiedAt, savedAt);
        expect(h3Fallback.isStaleOver12h, isTrue);

        // Menos de 12 h => sin bandera de obsolescencia.
        now = baseTime.add(const Duration(hours: 2));
        final freshOffline =
            await repo.fetchState(level: MapLevel.parroquia)
                as MapStateFetchResult;
        expect(freshOffline.hasData, isTrue);
        expect(freshOffline.isOffline, isTrue);
        expect(freshOffline.isFallbackLayer, isFalse);
        expect(freshOffline.isStaleOver12h, isFalse);
      },
    );

    test(
      'retorna estado vacío recuperable sin caché previa ante fallo de red',
      () async {
        final client = MapHttpClient(
          httpClient: MockClient((request) async => http.Response('', 500)),
        );
        final cache = LocalMapCache(store: InMemoryFileStore());
        final repo = MapStateRepository(
          config: config,
          httpClient: client,
          cache: cache,
          clock: () => baseTime,
        );

        final result =
            await repo.fetchState(level: MapLevel.estado) as MapStateFetchResult;
        expect(result.hasData, isFalse);
        expect(result.isOffline, isTrue);
        expect(result.payload, isNull);
        expect(result.statusCode, 500);
      },
    );
  });

  group('InfrastructureRepository', () {
    test(
      'usa canal independiente, prefijo infra: y soporta ETag/304 con markVerified',
      () async {
        var now = baseTime;
        var callCount = 0;
        final mapCompleter = Completer<http.Response>();
        final seenIfNoneMatch = <String?>[];

        final client = MapHttpClient(
          httpClient: MockClient((request) async {
            if (request.url.path.endsWith('/api/v1/map/state')) {
              return mapCompleter.future;
            }
            callCount++;
            seenIfNoneMatch.add(request.headers['If-None-Match']);
            if (callCount == 1) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'items': <Object?>[
                    <String, Object?>{
                      'id': 10,
                      'osm_key': 'node/10',
                      'tipo': 'substation',
                      'nombre': 'S/E Boyacá',
                      'geometry': <String, Object?>{
                        'type': 'Point',
                        'coordinates': <double>[-66.85, 10.50],
                      },
                    },
                  ],
                }),
                200,
                headers: const <String, String>{
                  'content-type': 'application/json; charset=utf-8',
                  'etag': '"infra-v1"',
                  'cache-control': 'max-age=300',
                },
              );
            }
            return http.Response(
              '',
              304,
              headers: const <String, String>{'cache-control': 'max-age=600'},
            );
          }),
        );
        final cache = LocalMapCache(
          store: InMemoryFileStore(),
          clock: () => now,
        );
        final mapRepo = MapStateRepository(
          config: config,
          httpClient: client,
          cache: cache,
          clock: () => now,
        );
        final infraRepo = InfrastructureRepository(
          config: config,
          httpClient: client,
          cache: cache,
          clock: () => now,
        );

        final mapPending = mapRepo.fetchState(level: MapLevel.estado);
        const bbox = '-66.920,10.480,-66.800,10.550';

        final first = await infraRepo.fetchInfrastructure(formattedBbox: bbox)
            as InfrastructureFetchResult;
        expect(first.hasData, isTrue);
        expect(first.isError, isFalse);
        expect(first.payload?.items.length, 1);

        final infraCacheKey = LocalMapCache.infrastructureKey(bbox);
        expect(cache.getByKey(infraCacheKey), isNotNull);
        expect(cache.mapStateEntryCount, 0);

        now = baseTime.add(const Duration(minutes: 10));
        final second = await infraRepo.fetchInfrastructure(formattedBbox: bbox)
            as InfrastructureFetchResult;
        expect(seenIfNoneMatch, <String?>[null, '"infra-v1"']);
        expect(second.notModified, isTrue);
        expect(second.isFromCache, isTrue);
        expect(cache.getByKey(infraCacheKey)?.lastVerifiedAt, now);
        expect(cache.getByKey(infraCacheKey)?.maxAgeSeconds, 600);

        // Cancelar infraestructura no invalida el canal de mapState.
        infraRepo.cancelPending();
        mapCompleter.complete(
          http.Response(
            jsonEncode(<String, Object?>{
              'level': 'estado',
              'generado_at': baseTime.toIso8601String(),
              'items': <Object?>[],
            }),
            200,
          ),
        );
        final mapResult = await mapPending;
        expect(mapResult, isA<MapStateFetchResult>());
      },
    );

    test(
      'cancelPending descarta la petición de infraestructura en vuelo',
      () async {
        final completer = Completer<http.Response>();
        final client = MapHttpClient(
          httpClient: MockClient((request) => completer.future),
        );
        final cache = LocalMapCache(store: InMemoryFileStore());
        final infraRepo = InfrastructureRepository(
          config: config,
          httpClient: client,
          cache: cache,
          clock: () => baseTime,
        );

        final pending = infraRepo.fetchInfrastructure(
          formattedBbox: '-66.920,10.480,-66.800,10.550',
        );
        infraRepo.cancelPending();
        completer.complete(http.Response('{"items":[]}', 200));

        final result = await pending;
        expect(result, isA<InfrastructureStaleResult>());
      },
    );

    test(
      'no entra en bucles de reintento tras 503 SERVICE_UNAVAILABLE ni timeout',
      () async {
        var calls503 = 0;
        final client503 = MapHttpClient(
          httpClient: MockClient((request) async {
            calls503++;
            return http.Response('{"error":"SERVICE_UNAVAILABLE"}', 503);
          }),
        );
        final infra503 = InfrastructureRepository(
          config: config,
          httpClient: client503,
          cache: LocalMapCache(store: InMemoryFileStore()),
          clock: () => baseTime,
        );

        final result503 = await infra503.fetchInfrastructure(
          formattedBbox: '-66.920,10.480,-66.800,10.550',
        ) as InfrastructureFetchResult;

        expect(calls503, 1);
        expect(result503.isError, isTrue);
        expect(result503.statusCode, 503);
        expect(result503.hasData, isFalse);

        var callsTimeout = 0;
        final clientTimeout = MapHttpClient(
          timeout: const Duration(milliseconds: 25),
          httpClient: MockClient((request) async {
            callsTimeout++;
            await Future<void>.delayed(const Duration(milliseconds: 150));
            return http.Response('{"items":[]}', 200);
          }),
        );
        final infraTimeout = InfrastructureRepository(
          config: config,
          httpClient: clientTimeout,
          cache: LocalMapCache(store: InMemoryFileStore()),
          clock: () => baseTime,
        );

        final resultTimeout = await infraTimeout.fetchInfrastructure(
          formattedBbox: '-66.920,10.480,-66.800,10.550',
        ) as InfrastructureFetchResult;

        expect(callsTimeout, 1);
        expect(resultTimeout.isError, isTrue);
        expect(resultTimeout.errorKind, MapHttpErrorKind.timeout);
      },
    );
  });

  group('H3BoundaryService (fake)', () {
    test(
      'descarta individualmente índices H3 inválidos preservando las celdas válidas',
      () async {
        const validA = '884c145633fffff';
        const validB = '884c145637fffff';
        final ringA = <GeoPoint>[
          const GeoPoint(lat: 10.49, lng: -66.90),
          const GeoPoint(lat: 10.49, lng: -66.89),
          const GeoPoint(lat: 10.50, lng: -66.89),
          const GeoPoint(lat: 10.50, lng: -66.90),
        ];
        final ringB = <GeoPoint>[
          const GeoPoint(lat: 10.51, lng: -66.90),
          const GeoPoint(lat: 10.51, lng: -66.89),
          const GeoPoint(lat: 10.52, lng: -66.89),
          const GeoPoint(lat: 10.52, lng: -66.90),
        ];

        final service = _FakeH3BoundaryService(<String, List<GeoPoint>>{
          validA: ringA,
          validB: ringB,
        });

        final boundaries = await service.buildBoundaries(<String>[
          validA,
          'no-es-hex',
          '000000000000000',
          '884c145639fffff', // formato válido pero sin polígono en fake
          validB,
        ]);

        expect(boundaries.keys.toSet(), <String>{validA, validB});
        expect(boundaries[validA]!.first, boundaries[validA]!.last);
        expect(boundaries[validB]!.first, boundaries[validB]!.last);
      },
    );
  });
}
