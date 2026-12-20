import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/network/sectors_http_client.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  Map<String, Object?> sampleCounts() => const <String, Object?>{
    'sin_luz_confirmado': 1,
    'sin_luz_probable': 2,
    'con_luz': 3,
    'celdas_con_datos': 6,
  };

  Map<String, Object?> validEstadoJson({int id = 1}) => <String, Object?>{
    'id': id,
    'pcode': 'VE01',
    'nombre': 'Distrito Capital',
    'centroide': const <String, Object?>{'lat': 10.4806, 'lng': -66.9036},
    'h3_index': '87664d94bffffff',
    'estado': 'sin_luz_probable',
    'conteos': sampleCounts(),
    'porcentaje_afectacion': 50.0,
    'ultima_actualizacion': '2026-12-20T01:00:00Z',
  };

  Map<String, Object?> validMunicipioJson({int id = 10}) => <String, Object?>{
    'id': id,
    'pcode': 'VE0101',
    'estado_id': 1,
    'nombre': 'Libertador',
    'centroide': const <String, Object?>{'lat': 10.4880, 'lng': -66.8792},
    'h3_index': '87664d94bffffff',
    'estado': 'sin_luz_probable',
    'conteos': sampleCounts(),
    'porcentaje_afectacion': 50.0,
    'ultima_actualizacion': '2026-12-20T01:00:00Z',
  };

  Map<String, Object?> validParroquiaJson({int id = 100}) => <String, Object?>{
    'id': id,
    'pcode': 'VE010101',
    'municipio_id': 10,
    'estado_id': 1,
    'nombre': 'El Recreo',
    'centroide': const <String, Object?>{'lat': 10.4950, 'lng': -66.8700},
    'h3_index': '88664d94b7fffff',
    'estado': 'con_luz',
    'conteos': sampleCounts(),
    'porcentaje_afectacion': 10.0,
    'ultima_actualizacion': '2026-12-20T01:00:00Z',
  };

  Map<String, Object?> validSectorJson({int id = 500}) => <String, Object?>{
    'id': id,
    'osm_key': 'way/12345',
    'nombre': 'Chacaíto',
    'tipo_lugar': 'suburb',
    'es_poligono': true,
    'centroide': const <String, Object?>{'lat': 10.4905, 'lng': -66.8675},
    'h3_index': '88664d94b7fffff',
    'parroquia_id': 100,
    'parroquia_nombre': 'El Recreo',
    'municipio_id': 10,
    'municipio_nombre': 'Libertador',
    'estado_id': 1,
    'estado_nombre': 'Distrito Capital',
    'estado': 'sin_luz_confirmado',
    'conteos': sampleCounts(),
    'porcentaje_afectacion': 80.0,
    'ultima_actualizacion': '2026-12-20T01:00:00Z',
  };

  Map<String, Object?> validSearchItemJson({
    int id = 500,
    String nivel = 'sector',
    String nombre = 'Chacaíto',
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
    'ultima_actualizacion': '2026-12-20T01:00:00Z',
  };

  Map<String, Object?> validSearchResponse({
    List<Object?>? items,
    int page = 1,
    int limit = 20,
    int total = 1,
  }) => <String, Object?>{
    'items': items ?? <Object?>[validSearchItemJson()],
    'page': page,
    'limit': limit,
    'total': total,
  };

  http.Response jsonResponse(
    int statusCode,
    Object body, {
    Map<String, String> headers = const {},
    bool asGzip = false,
  }) {
    final encoded = utf8.encode(jsonEncode(body));
    if (asGzip) {
      return http.Response.bytes(
        gzip.encode(encoded),
        statusCode,
        headers: <String, String>{
          'content-type': 'application/json; charset=utf-8',
          'content-encoding': 'gzip',
          ...headers,
        },
      );
    }
    return http.Response.bytes(
      encoded,
      statusCode,
      headers: <String, String>{
        'content-type': 'application/json; charset=utf-8',
        ...headers,
      },
    );
  }

  group('Endpoints, gzip, timeout y codificación URL (RF-03.1, RF-04.1, RF-05.5)', () {
    test('consume los 5 endpoints oficiales con GET y Accept-Encoding: gzip', () async {
      final captured = <http.Request>[];
      final responses = <http.Response>[
        jsonResponse(200, <String, Object?>{
          'items': <Object?>[validEstadoJson()],
        }),
        jsonResponse(200, <String, Object?>{
          'items': <Object?>[validMunicipioJson()],
        }),
        jsonResponse(200, <String, Object?>{
          'items': <Object?>[validParroquiaJson()],
        }),
        jsonResponse(200, <String, Object?>{
          'items': <Object?>[validSectorJson()],
        }),
        jsonResponse(200, validSearchResponse()),
      ];

      var index = 0;
      final client = SectorsHttpClient(
        baseUrl: 'https://api.bumpoelec.test///',
        httpClient: MockClient((request) async {
          captured.add(request);
          return responses[index++];
        }),
      );

      final r1 = await client.listEstados();
      final r2 = await client.listMunicipios(1);
      final r3 = await client.listParroquias(10);
      final r4 = await client.listSectores(100);
      final r5 = await client.searchSectors(query: 'Chacaíto', page: 2);

      expect(r1, isA<SectorsHttpSuccess>());
      expect(r2, isA<SectorsHttpSuccess>());
      expect(r3, isA<SectorsHttpSuccess>());
      expect(r4, isA<SectorsHttpSuccess>());
      expect(r5, isA<SectorsHttpSuccess>());

      expect(captured.length, 5);
      for (final req in captured) {
        expect(req.method, 'GET');
        expect(req.headers['Accept-Encoding'], 'gzip');
      }

      expect(
        captured[0].url.toString(),
        'https://api.bumpoelec.test/api/v1/territories/estados',
      );
      expect(
        captured[1].url.toString(),
        'https://api.bumpoelec.test/api/v1/territories/estados/1/municipios',
      );
      expect(
        captured[2].url.toString(),
        'https://api.bumpoelec.test/api/v1/territories/municipios/10/parroquias',
      );
      expect(
        captured[3].url.toString(),
        'https://api.bumpoelec.test/api/v1/territories/parroquias/100/sectores',
      );
      expect(captured[4].url.path, '/api/v1/sectors/search');
      expect(captured[4].url.queryParameters, <String, String>{
        'q': 'Chacaíto',
        'page': '2',
        'limit': '20',
      });
    });

    test('codifica de forma segura Chacaíto, 23 de Enero, O\'Higgins y a&b=1', () async {
      final queries = <String>[
        'Chacaíto',
        '23 de Enero',
        "O'Higgins",
        'a&b=1',
      ];
      final captured = <Uri>[];
      final client = SectorsHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient((request) async {
          captured.add(request.url);
          return jsonResponse(200, validSearchResponse(items: const [], total: 0));
        }),
      );

      for (final q in queries) {
        final result = await client.searchSectors(query: q);
        expect(result, isA<SectorsHttpSuccess>());
      }

      expect(captured.length, queries.length);
      for (var i = 0; i < queries.length; i++) {
        final params = captured[i].queryParameters;
        expect(params.keys.toSet(), <String>{'q', 'page', 'limit'});
        expect(params['q'], queries[i]);
        expect(params['page'], '1');
        expect(params['limit'], '20');
      }
      expect(captured[0].query, contains('%C3%AD'));
      expect(captured[3].query, contains('a%26b%3D1'));
    });

    test('decodifica respuesta gzip real y tolera cabecera gzip ya descomprimida', () async {
      final clientGzip = SectorsHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient(
          (_) async => jsonResponse(
            200,
            <String, Object?>{'items': <Object?>[validEstadoJson()]},
            asGzip: true,
          ),
        ),
      );
      final gzipResult = await clientGzip.listEstados();
      expect(gzipResult, isA<SectorsHttpSuccess>());
      final parsedEstados = tryParseCatalogItemsEnvelope(
        (gzipResult as SectorsHttpSuccess).json,
        TerritorialEstadoSummary.tryFromJson,
      );
      expect(parsedEstados, hasLength(1));
      expect(parsedEstados!.first.nombre, 'Distrito Capital');

      final encodedPlain = utf8.encode(
        jsonEncode(<String, Object?>{'items': <Object?>[validEstadoJson()]}),
      );
      final clientPlainWithHeader = SectorsHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient(
          (_) async => http.Response.bytes(
            encodedPlain,
            200,
            headers: const <String, String>{
              'content-type': 'application/json; charset=utf-8',
              'content-encoding': 'gzip',
            },
          ),
        ),
      );
      final plainResult = await clientPlainWithHeader.listEstados();
      expect(plainResult, isA<SectorsHttpSuccess>());
    });

    test('usa timeout por defecto de 10 s y mapea TimeoutException a timeout', () async {
      final defaultClient = SectorsHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient(
          (_) async => jsonResponse(200, validSearchResponse()),
        ),
      );
      expect(defaultClient.timeout, AppConfig.defaultHttpTimeout);
      expect(defaultClient.timeout, const Duration(seconds: 10));

      final fastClient = SectorsHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        timeout: const Duration(milliseconds: 25),
        httpClient: MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          return jsonResponse(200, validSearchResponse());
        }),
      );

      final result = await fastClient.searchSectors(query: 'Caracas');
      expect(result, isA<SectorsHttpFailure>());
      final failure = result as SectorsHttpFailure;
      expect(failure.errorKind, SectorsHttpErrorKind.timeout);
      expect(failure.statusCode, isNull);
      expect(failure.message, SectorErrorMessages.timeout);
    });

    test('valida localmente IDs y paginación inválidos sin invocar la red', () async {
      var networkCalls = 0;
      final client = SectorsHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient((_) async {
          networkCalls++;
          return jsonResponse(200, validSearchResponse());
        }),
      );

      final results = <SectorsHttpResponse>[
        await client.listMunicipios(0),
        await client.listParroquias(-3),
        await client.listSectores(0),
        await client.searchSectors(query: 'Caracas', page: 0),
        await client.searchSectors(query: 'Caracas', limit: 0),
        await client.searchSectors(query: 'Caracas', limit: 51),
      ];

      expect(networkCalls, 0);
      for (final res in results) {
        expect(res, isA<SectorsHttpFailure>());
        final failure = res as SectorsHttpFailure;
        expect(failure.errorKind, SectorsHttpErrorKind.badRequest);
        expect(failure.statusCode, HttpStatus.badRequest);
        expect(failure.message, SectorErrorMessages.badRequest);
      }
    });
  });

  group('Respuestas 200 OK válidas, envoltorio inválido e ítems corruptos (RF-08.1, RF-08.2)', () {
    test('200 OK vacío en sectores de parroquia y búsqueda es válido', () async {
      final client = SectorsHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient((request) async {
          if (request.url.path.endsWith('/sectores')) {
            return jsonResponse(200, const <String, Object?>{'items': <Object?>[]});
          }
          return jsonResponse(
            200,
            validSearchResponse(items: const <Object?>[], total: 0),
          );
        }),
      );

      final sectores = await client.listSectores(100);
      expect(sectores, isA<SectorsHttpSuccess>());
      expect(
        tryParseCatalogItemsEnvelope(
          (sectores as SectorsHttpSuccess).json,
          SectorItem.tryFromJson,
        ),
        isEmpty,
      );

      final search = await client.searchSectors(query: 'SinResultados');
      expect(search, isA<SectorsHttpSuccess>());
      final page = SectorSearchPage.tryFromJson((search as SectorsHttpSuccess).json);
      expect(page, isNotNull);
      expect(page!.items, isEmpty);
      expect(page.total, 0);
    });

    test('200 OK con envoltorio inválido, JSON truncado o gzip corrupto retorna SectorsHttpInvalidPayload', () async {
      const rawLeak = 'RAW_HTML_TRACE_LEAK_42';
      final invalidCatalogResponses = <http.Response>[
        http.Response('{"items":[{"id":1', 200),
        http.Response('<html>$rawLeak</html>', 200),
        http.Response('', 200),
        http.Response('[]', 200),
        http.Response.bytes(
          const <int>[0xFF, 0xFE, 0xFD],
          200,
        ),
        http.Response.bytes(
          const <int>[0x1f, 0x8b, 0x08, 0x00, 0x00],
          200,
          headers: const <String, String>{'content-encoding': 'gzip'},
        ),
        jsonResponse(200, const <String, Object?>{'data': <Object?>[]}),
        jsonResponse(200, const <String, Object?>{'items': 'not-a-list'}),
      ];

      for (final raw in invalidCatalogResponses) {
        final client = SectorsHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient((_) async => raw),
        );
        final res = await client.listEstados();
        expect(res, isA<SectorsHttpInvalidPayload>());
        final invalid = res as SectorsHttpInvalidPayload;
        expect(invalid.message, SectorErrorMessages.invalidPayload);
        expect(invalid.message, isNot(contains(rawLeak)));
      }

      final invalidSearchResponses = <http.Response>[
        http.Response('{"items":[],"page":1', 200),
        http.Response('[]', 200),
        jsonResponse(200, const <String, Object?>{'items': <Object?>[]}),
        jsonResponse(200, const <String, Object?>{
          'items': <Object?>[],
          'page': 0,
          'limit': 20,
          'total': 0,
        }),
        jsonResponse(200, const <String, Object?>{
          'items': <Object?>[],
          'page': 1,
          'limit': 51,
          'total': 0,
        }),
        jsonResponse(200, const <String, Object?>{
          'items': <Object?>[],
          'page': 1,
          'limit': '20',
          'total': 0,
        }),
        jsonResponse(200, const <String, Object?>{
          'items': <Object?>[],
          'page': 1,
          'limit': 20,
          'total': -1,
        }),
        jsonResponse(200, const <String, Object?>{
          'items': <String, Object?>{'a': 1},
          'page': 1,
          'limit': 20,
          'total': 1,
        }),
      ];

      for (final raw in invalidSearchResponses) {
        final client = SectorsHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient((_) async => raw),
        );
        final res = await client.searchSectors(query: 'Caracas');
        expect(res, isA<SectorsHttpInvalidPayload>());
        final invalid = res as SectorsHttpInvalidPayload;
        expect(invalid.message, SectorErrorMessages.invalidPayload);
      }
    });

    test('200 OK con ítem individual corrupto devuelve éxito y descarta solo el corrupto', () async {
      final client = SectorsHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient((request) async {
          if (request.url.path.endsWith('/estados')) {
            return jsonResponse(200, <String, Object?>{
              'items': <Object?>[
                validEstadoJson(id: 1),
                const <String, Object?>{'id': -9, 'nombre': 'Corrupto'},
                'basura',
              ],
            });
          }
          return jsonResponse(
            200,
            validSearchResponse(
              items: <Object?>[
                validSearchItemJson(id: 500, nombre: 'Chacaíto'),
                const <String, Object?>{
                  'id': 999,
                  'nivel': 'nivel_inexistente',
                  'nombre': 'Corrupto',
                },
                null,
              ],
              total: 3,
            ),
          );
        }),
      );

      final estadosRes = await client.listEstados();
      expect(estadosRes, isA<SectorsHttpSuccess>());
      final estados = tryParseCatalogItemsEnvelope(
        (estadosRes as SectorsHttpSuccess).json,
        TerritorialEstadoSummary.tryFromJson,
      );
      expect(estados, hasLength(1));
      expect(estados!.first.id, 1);

      final searchRes = await client.searchSectors(query: 'Chacaíto');
      expect(searchRes, isA<SectorsHttpSuccess>());
      final page = SectorSearchPage.tryFromJson(
        (searchRes as SectorsHttpSuccess).json,
      );
      expect(page, isNotNull);
      expect(page!.items, hasLength(1));
      expect(page.items.first.id, 500);
      expect(page.total, 3);
    });
  });

  group('Manejo seguro de códigos HTTP y errores de red (RF-08.1)', () {
    test('diferencia 400, 404, 408, 429, otros 4xx (401/403/413) y 5xx sin fuga', () async {
      const rawServerMessage = 'SQLSTATE 42P01 secret_table internal_token=XYZ';
      final cases = <(int, SectorsHttpErrorKind, String)>[
        (400, SectorsHttpErrorKind.badRequest, SectorErrorMessages.badRequest),
        (404, SectorsHttpErrorKind.notFound, SectorErrorMessages.notFound),
        (
          408,
          SectorsHttpErrorKind.requestTimeout,
          SectorErrorMessages.requestTimeout,
        ),
        (429, SectorsHttpErrorKind.rateLimited, SectorErrorMessages.rateLimited),
        (401, SectorsHttpErrorKind.clientError, SectorErrorMessages.clientError),
        (403, SectorsHttpErrorKind.clientError, SectorErrorMessages.clientError),
        (413, SectorsHttpErrorKind.clientError, SectorErrorMessages.clientError),
        (500, SectorsHttpErrorKind.serverError, SectorErrorMessages.serverError),
        (502, SectorsHttpErrorKind.serverError, SectorErrorMessages.serverError),
        (503, SectorsHttpErrorKind.serverError, SectorErrorMessages.serverError),
      ];

      for (final (status, expectedKind, expectedMessage) in cases) {
        final client = SectorsHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient(
            (_) async => jsonResponse(status, <String, Object?>{
              'error': <String, Object?>{
                'code': 'SERVER_CODE_$status',
                'retryable': false,
                'message': rawServerMessage,
              },
            }),
          ),
        );

        final res = await client.searchSectors(query: 'Caracas');
        expect(res, isA<SectorsHttpFailure>());
        final failure = res as SectorsHttpFailure;
        expect(failure.errorKind, expectedKind);
        expect(failure.statusCode, status);
        expect(failure.message, expectedMessage);
        expect(failure.message, isNot(contains(rawServerMessage)));
        expect(failure.message, isNot(contains('SQLSTATE')));
        expect(failure.message, isNot(contains('SERVER_CODE_')));
        expect(failure.toString(), isNot(contains(rawServerMessage)));
      }
    });

    test('5xx con cuerpo HTML/texto crudo nunca expone el cuerpo en message', () async {
      const rawHtml = '<html><body>Stack trace at /srv/bumpoelec</body></html>';
      final client = SectorsHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient((_) async => http.Response(rawHtml, 503)),
      );

      final res = await client.listEstados();
      expect(res, isA<SectorsHttpFailure>());
      final failure = res as SectorsHttpFailure;
      expect(failure.errorKind, SectorsHttpErrorKind.serverError);
      expect(failure.statusCode, 503);
      expect(failure.message, SectorErrorMessages.serverError);
      expect(failure.message, isNot(contains(rawHtml)));
    });

    test('errores de red/offline se mapean a SectorsHttpErrorKind.network sin filtrar excepción', () async {
      final exceptions = <Exception>[
        const SocketException('No route to 10.0.0.5 secret'),
        http.ClientException('Reset on https://secret.example.test/?q=Privado'),
        const HandshakeException('TLS cert error internal host'),
        const HttpException('Stream failed internal detail'),
      ];

      for (final exc in exceptions) {
        final client = SectorsHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient((_) async => throw exc),
        );

        final res = await client.listParroquias(10);
        expect(res, isA<SectorsHttpFailure>());
        final failure = res as SectorsHttpFailure;
        expect(failure.errorKind, SectorsHttpErrorKind.network);
        expect(failure.statusCode, isNull);
        expect(failure.message, SectorErrorMessages.network);
        expect(failure.message, isNot(contains('10.0.0.5')));
        expect(failure.message, isNot(contains('secret')));
        expect(failure.message, isNot(contains('Privado')));
      }
    });
  });

  group('Logs seguros y ciclo de vida', () {
    test('jamás registra consultas crudas, URL, cuerpo ni error.message', () async {
      final logs = <String>[];
      const baseUrl = 'https://secret.example.test/api?token=XYZ';
      const secretQuery = 'Calle Privada 987';
      const rawServerError = 'RAW_BACKEND_ERROR_ABC';

      final handlers = <Future<http.Response> Function(http.Request)>[
        (_) async => jsonResponse(200, validSearchResponse()),
        (_) async => http.Response('{"broken":', 200),
        (_) async => jsonResponse(400, const <String, Object?>{
          'error': <String, Object?>{
            'code': 'VALIDATION_ERROR',
            'message': rawServerError,
          },
        }),
        (_) async => jsonResponse(429, const <String, Object?>{
          'error': <String, Object?>{
            'code': 'RATE_LIMIT_EXCEEDED',
            'message': rawServerError,
          },
        }),
        (_) async => http.Response(rawServerError, 500),
        (_) async => throw const SocketException('SECRET_HOST_123'),
      ];

      for (final handler in handlers) {
        final client = SectorsHttpClient(
          baseUrl: baseUrl,
          onDiagnosticLog: logs.add,
          httpClient: MockClient(handler),
        );
        await client.searchSectors(query: secretQuery);
      }

      expect(logs, isNotEmpty);
      final combined = logs.join('\n');
      expect(combined, isNot(contains(secretQuery)));
      expect(combined, isNot(contains('Calle%20Privada')));
      expect(combined, isNot(contains('secret.example.test')));
      expect(combined, isNot(contains('token=XYZ')));
      expect(combined, isNot(contains(rawServerError)));
      expect(combined, isNot(contains('SECRET_HOST_123')));
    });

    test('dispose no cierra cliente inyectado y retorna cancelled en llamadas posteriores', () async {
      final externalClient = _TrackingHttpClient(
        MockClient((_) async => jsonResponse(200, validSearchResponse())),
      );
      final client = SectorsHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: externalClient,
      );

      client.dispose();
      client.dispose();
      expect(externalClient.closed, isFalse);

      final result = await client.listEstados();
      expect(result, isA<SectorsHttpFailure>());
      final failure = result as SectorsHttpFailure;
      expect(failure.errorKind, SectorsHttpErrorKind.cancelled);
      expect(failure.message, SectorErrorMessages.cancelled);
    });
  });
}

class _TrackingHttpClient extends http.BaseClient {
  _TrackingHttpClient(this._inner);

  final http.Client _inner;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    return _inner.send(request);
  }

  @override
  void close() {
    closed = true;
    _inner.close();
  }
}
