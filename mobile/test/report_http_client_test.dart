import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/network/report_http_client.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final fixedNow = DateTime.utc(2026, 12, 19, 18, 0, 0);

  const sampleDeviceId = 'AbCdEf1234567890_secretDeviceId9';
  const sampleLat = 10.4806123;
  const sampleLng = -66.9036456;
  const sampleOutagePayload = <String, Object?>{
    'device_id': sampleDeviceId,
    'origen': 'gps',
    'lat': sampleLat,
    'lng': sampleLng,
    'franja_habitual': 'noche',
    'tiempo_estimado_horas': 2.5,
  };
  const sampleRestorationPayload = <String, Object?>{
    'device_id': sampleDeviceId,
    'origen': 'manual',
    'parroquia_id': 142,
  };

  Map<String, Object?> validOutageJson({
    bool soloHistorico = false,
    String estado = 'sin_luz_probable',
    String? origenResolucion,
    String? expiracionTtl,
  }) => <String, Object?>{
    'h3_index': '88664D94B7FFFFF',
    'h3_res7': '87664D94BFFFFFF',
    'estado': estado,
    'solo_historico': soloHistorico,
    'ultima_actualizacion': '2026-12-19T18:00:00Z',
    'origen_resolucion': ?origenResolucion,
    'expiracion_ttl': ?expiracionTtl,
  };

  Map<String, Object?> validRestorationJson() => const <String, Object?>{
    'h3_index': '88664d94b7fffff',
    'h3_res7': '87664d94bffffff',
    'estado': 'con_luz',
    'origen_resolucion': 'comunitario',
    'ultima_actualizacion': '2026-12-19T18:05:00Z',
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

  group('Configuración de solicitud, rutas, gzip y timeout (RF-06.1)', () {
    test('envía POST a /api/v1/reports/outage con Accept-Encoding: gzip y UTF-8', () async {
      late http.Request captured;
      final client = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test///',
        httpClient: MockClient((request) async {
          captured = request;
          return jsonResponse(200, validOutageJson());
        }),
      );

      final result = await client.postOutage(sampleOutagePayload);

      expect(result, isA<ReportHttpSuccess>());
      expect(captured.method, 'POST');
      expect(
        captured.url.toString(),
        'https://api.bumpoelec.test/api/v1/reports/outage',
      );
      expect(captured.headers['Accept-Encoding'], 'gzip');
      expect(
        captured.headers['Content-Type']?.toLowerCase(),
        contains('application/json'),
      );
      expect(
        captured.headers['Content-Type']?.toLowerCase(),
        contains('utf-8'),
      );
      expect(jsonDecode(captured.body), sampleOutagePayload);
    });

    test('decodifica respuesta gzip real correctamente', () async {
      final client = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient((_) async {
          return jsonResponse(
            200,
            validOutageJson(
              expiracionTtl: '2026-12-20T06:00:00Z',
            ),
            asGzip: true,
          );
        }),
      );

      final result = await client.postOutage(sampleOutagePayload);
      expect(result, isA<ReportHttpSuccess>());
      final ok = result as ReportHttpSuccess;
      expect(ok.kind, ReportKind.caida);
      expect(ok.h3Index, '88664d94b7fffff');
      expect(ok.h3Res7, '87664d94bffffff');
      expect(ok.estado, CellStatus.sinLuzProbable);
      expect(ok.soloHistorico, isFalse);
      expect(ok.expiracionTtl, DateTime.utc(2026, 12, 20, 6, 0, 0));
      expect(ok.ultimaActualizacion, DateTime.utc(2026, 12, 19, 18, 0, 0));
    });

    test('usa timeout por defecto de 10 s y mapea TimeoutException a reintentable', () async {
      final defaultClient = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient((_) async => jsonResponse(200, validOutageJson())),
      );
      expect(defaultClient.timeout, AppConfig.defaultHttpTimeout);
      expect(defaultClient.timeout, const Duration(seconds: 10));

      final fastClient = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        timeout: const Duration(milliseconds: 25),
        httpClient: MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          return jsonResponse(200, validOutageJson());
        }),
      );

      final result = await fastClient.postOutage(sampleOutagePayload);
      expect(result, isA<ReportHttpRetryableFailure>());
      final failure = result as ReportHttpRetryableFailure;
      expect(failure.kind, ReportRetryableErrorKind.timeout);
      expect(failure.statusCode, isNull);
      expect(failure.userMessage, ReportErrorMessages.requestTimeoutMessage);
    });
  });

  group('Respuestas 200 OK válidas y malformadas (RF-06.2, RF-06.3, RF-06.4)', () {
    test('caída con solo_historico == true se preserva intacta', () async {
      final client = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient((_) async {
          return jsonResponse(
            200,
            validOutageJson(
              soloHistorico: true,
              estado: 'con_luz',
              origenResolucion: 'comunitario',
            ),
          );
        }),
      );

      final result = await client.postOutage(sampleOutagePayload);
      expect(result, isA<ReportHttpSuccess>());
      final ok = result as ReportHttpSuccess;
      expect(ok.soloHistorico, isTrue);
      expect(ok.estado, CellStatus.conLuz);
      expect(ok.origenResolucion, ResolutionOrigin.comunitario);
    });

    test('restablecimiento 200 OK apunta a /restoration y parsea correctamente', () async {
      late http.Request captured;
      final client = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient((request) async {
          captured = request;
          return jsonResponse(200, validRestorationJson());
        }),
      );

      final result = await client.postRestoration(sampleRestorationPayload);
      expect(
        captured.url.toString(),
        'https://api.bumpoelec.test/api/v1/reports/restoration',
      );
      expect(result, isA<ReportHttpSuccess>());
      final ok = result as ReportHttpSuccess;
      expect(ok.kind, ReportKind.restablecimiento);
      expect(ok.estado, CellStatus.conLuz);
      expect(ok.origenResolucion, ResolutionOrigin.comunitario);
      expect(ok.soloHistorico, isFalse);
      expect(ok.ultimaActualizacion, DateTime.utc(2026, 12, 19, 18, 5, 0));
    });

    test('200 OK truncado, no-JSON, gzip corrupto o sin campos requeridos devuelve MalformedSuccess', () async {
      final malformedResponses = <http.Response>[
        http.Response('{"h3_index":"8866', 200),
        http.Response('<html>OK</html>', 200),
        http.Response('', 200),
        http.Response('[]', 200),
        http.Response.bytes(
          <int>[0x1f, 0x8b, 0x08, 0x00, 0x00],
          200,
          headers: const {'content-encoding': 'gzip'},
        ),
        // Falta solo_historico en caída
        jsonResponse(200, <String, Object?>{
          'h3_index': '88664d94b7fffff',
          'h3_res7': '87664d94bffffff',
          'estado': 'sin_luz_probable',
          'ultima_actualizacion': '2026-12-19T18:00:00Z',
        }),
        // solo_historico inválido
        jsonResponse(200, <String, Object?>{
          'h3_index': '88664d94b7fffff',
          'h3_res7': '87664d94bffffff',
          'estado': 'sin_luz_probable',
          'solo_historico': 'true',
          'ultima_actualizacion': '2026-12-19T18:00:00Z',
        }),
        // Falta h3_res7
        jsonResponse(200, <String, Object?>{
          'h3_index': '88664d94b7fffff',
          'estado': 'sin_luz_probable',
          'solo_historico': false,
          'ultima_actualizacion': '2026-12-19T18:00:00Z',
        }),
        // Estado desconocido
        jsonResponse(200, <String, Object?>{
          'h3_index': '88664d94b7fffff',
          'h3_res7': '87664d94bffffff',
          'estado': 'estado_inventado',
          'solo_historico': false,
          'ultima_actualizacion': '2026-12-19T18:00:00Z',
        }),
        // Fecha inválida
        jsonResponse(200, <String, Object?>{
          'h3_index': '88664d94b7fffff',
          'h3_res7': '87664d94bffffff',
          'estado': 'sin_luz_probable',
          'solo_historico': false,
          'ultima_actualizacion': 'no-es-fecha',
        }),
      ];

      for (final raw in malformedResponses) {
        final client = ReportHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient((_) async => raw),
        );
        final result = await client.postOutage(sampleOutagePayload);
        expect(result, isA<ReportHttpMalformedSuccess>());
        expect((result as ReportHttpMalformedSuccess).kind, ReportKind.caida);
      }
    });

    test('restablecimiento 200 OK sin campos requeridos devuelve MalformedSuccess', () async {
      final client = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient((_) async {
          return jsonResponse(200, <String, Object?>{
            'h3_index': '88664d94b7fffff',
            'h3_res7': '',
            'estado': 'con_luz',
            'ultima_actualizacion': '2026-12-19T18:05:00Z',
          });
        }),
      );

      final result = await client.postRestoration(sampleRestorationPayload);
      expect(result, isA<ReportHttpMalformedSuccess>());
      expect(
        (result as ReportHttpMalformedSuccess).kind,
        ReportKind.restablecimiento,
      );
    });
  });

  group('Manejo de 400, 404 y otros 4xx no reintentables (RF-06.7, RF-06.8)', () {
    test('400/404 mapean cada error.code a mensaje propio y ocultan error.message crudo', () async {
      final cases = <(int, String, String)>[
        (
          400,
          'VALIDATION_ERROR',
          ReportErrorMessages.genericClientErrorMessage,
        ),
        (
          400,
          'OUTSIDE_VENEZUELA',
          ReportErrorMessages.outsideVenezuelaMessage,
        ),
        (
          400,
          'INVALID_LOCATION_COMBINATION',
          ReportErrorMessages.invalidLocationCombinationMessage,
        ),
        (404, 'NOT_FOUND', ReportErrorMessages.notFoundMessage),
        (
          400,
          'UNKNOWN_INTERNAL_CODE',
          ReportErrorMessages.genericClientErrorMessage,
        ),
        (404, 'UNKNOWN_NOT_FOUND', ReportErrorMessages.notFoundMessage),
      ];

      for (final (status, code, expectedMessage) in cases) {
        const rawLeak = 'SQLSTATE 42P01 table secret_reports device_id=LEAK';
        final client = ReportHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient((_) async {
            return jsonResponse(status, <String, Object?>{
              'error': <String, Object?>{
                'code': code,
                'retryable': false,
                'message': rawLeak,
              },
            });
          }),
        );

        final result = await client.postOutage(sampleOutagePayload);
        expect(result, isA<ReportHttpClientError>());
        final err = result as ReportHttpClientError;
        expect(err.statusCode, status);
        expect(err.errorCode, code);
        expect(err.userMessage, expectedMessage);
        expect(err.userMessage, isNot(contains(rawLeak)));
        expect(err.userMessage, isNot(contains('SQLSTATE')));
      }
    });

    test('otros 4xx no listados (403, 413, 415, 422) son no reintentables y sin fuga', () async {
      final cases = <(int, String)>[
        (403, ReportErrorMessages.forbiddenMessage),
        (413, ReportErrorMessages.payloadTooLargeMessage),
        (415, ReportErrorMessages.unsupportedRequestMessage),
        (422, ReportErrorMessages.genericClientErrorMessage),
      ];

      for (final (status, expectedMessage) in cases) {
        const rawServerMessage = 'Internal proxy rule blocked payload XYZ';
        final client = ReportHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient((_) async {
            return jsonResponse(status, <String, Object?>{
              'error': <String, Object?>{
                'code': 'CUSTOM_PROXY_ERROR',
                'retryable': false,
                'message': rawServerMessage,
              },
            });
          }),
        );

        final result = await client.postOutage(sampleOutagePayload);
        expect(result, isA<ReportHttpClientError>());
        final err = result as ReportHttpClientError;
        expect(err.statusCode, status);
        expect(err.userMessage, expectedMessage);
        expect(err.userMessage, isNot(contains(rawServerMessage)));
      }
    });
  });

  group('Manejo de 409 REPORT_COOLDOWN_ACTIVE (RF-06.5, obs. QA #4)', () {
    test('409 válido conserva cooldown_remaining_seconds en [1, 1800]', () async {
      final client = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient((_) async {
          return jsonResponse(409, const <String, Object?>{
            'error': <String, Object?>{
              'code': 'REPORT_COOLDOWN_ACTIVE',
              'retryable': false,
              'cooldown_remaining_seconds': 1200,
              'message': 'RAW SERVER COOLDOWN TEXT',
            },
          });
        }),
      );

      final result = await client.postOutage(sampleOutagePayload);
      expect(result, isA<ReportHttpCooldown>());
      final cooldown = result as ReportHttpCooldown;
      expect(cooldown.remainingSeconds, 1200);
      expect(cooldown.message, ReportErrorMessages.formatCooldownActive(1200));
      expect(cooldown.message, isNot(contains('RAW SERVER COOLDOWN TEXT')));
    });

    test('409 ausente, 0, negativo, string o decimal aplica fallback de 1800 s', () async {
      final invalidBodies = <Object?>[
        <String, Object?>{
          'error': <String, Object?>{
            'code': 'REPORT_COOLDOWN_ACTIVE',
          },
        },
        <String, Object?>{
          'error': <String, Object?>{
            'code': 'REPORT_COOLDOWN_ACTIVE',
            'cooldown_remaining_seconds': 0,
          },
        },
        <String, Object?>{
          'error': <String, Object?>{
            'code': 'REPORT_COOLDOWN_ACTIVE',
            'cooldown_remaining_seconds': -5,
          },
        },
        <String, Object?>{
          'error': <String, Object?>{
            'code': 'REPORT_COOLDOWN_ACTIVE',
            'cooldown_remaining_seconds': 'abc',
          },
        },
        <String, Object?>{
          'error': <String, Object?>{
            'code': 'REPORT_COOLDOWN_ACTIVE',
            'cooldown_remaining_seconds': 120.5,
          },
        },
        <String, Object?>{},
      ];

      for (final body in invalidBodies) {
        final client = ReportHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient((_) async => jsonResponse(409, body!)),
        );
        final result = await client.postOutage(sampleOutagePayload);
        expect(result, isA<ReportHttpCooldown>());
        expect((result as ReportHttpCooldown).remainingSeconds, 1800);
      }
    });

    test('409 superior a 1800 s aplica clamp a 1800 s', () async {
      final client = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: MockClient((_) async {
          return jsonResponse(409, const <String, Object?>{
            'error': <String, Object?>{
              'code': 'REPORT_COOLDOWN_ACTIVE',
              'cooldown_remaining_seconds': 5400,
            },
          });
        }),
      );

      final result = await client.postOutage(sampleOutagePayload);
      expect(result, isA<ReportHttpCooldown>());
      expect((result as ReportHttpCooldown).remainingSeconds, 1800);
    });
  });

  group('Manejo de HTTP 429 con precedencia y clamp 900 s (RF-06.6, obs. QA #1)', () {
    test('prioriza header Retry-After numérico sobre HTTP-date y JSON', () async {
      final client = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        clock: () => fixedNow,
        httpClient: MockClient((_) async {
          return jsonResponse(
            429,
            const <String, Object?>{
              'error': <String, Object?>{
                'code': 'RATE_LIMIT_EXCEEDED',
                'retry_after_seconds': 300,
                'message': 'RAW 429 MESSAGE',
              },
            },
            headers: const {'Retry-After': '120'},
          );
        }),
      );

      final result = await client.postOutage(sampleOutagePayload);
      expect(result, isA<ReportHttpRateLimited>());
      final rateLimited = result as ReportHttpRateLimited;
      expect(rateLimited.retryAfterSeconds, 120);
      expect(rateLimited.message, ReportErrorMessages.formatRateLimited(120));
      expect(rateLimited.message, isNot(contains('RAW 429 MESSAGE')));
    });

    test('usa header Retry-After HTTP-date futuro y cae a JSON si HTTP-date ya pasó', () async {
      final futureDate = HttpDate.format(
        fixedNow.add(const Duration(seconds: 185)),
      );
      final pastDate = HttpDate.format(
        fixedNow.subtract(const Duration(seconds: 30)),
      );

      final futureClient = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        clock: () => fixedNow,
        httpClient: MockClient((_) async {
          return jsonResponse(
            429,
            const <String, Object?>{
              'error': <String, Object?>{
                'code': 'RATE_LIMIT_EXCEEDED',
                'retry_after_seconds': 300,
              },
            },
            headers: <String, String>{'Retry-After': futureDate},
          );
        }),
      );

      final futureResult = await futureClient.postOutage(sampleOutagePayload);
      expect(futureResult, isA<ReportHttpRateLimited>());
      expect((futureResult as ReportHttpRateLimited).retryAfterSeconds, 185);

      final pastClient = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        clock: () => fixedNow,
        httpClient: MockClient((_) async {
          return jsonResponse(
            429,
            const <String, Object?>{
              'error': <String, Object?>{
                'code': 'RATE_LIMIT_EXCEEDED',
                'retry_after_seconds': 240,
              },
            },
            headers: <String, String>{'Retry-After': pastDate},
          );
        }),
      );

      final pastResult = await pastClient.postOutage(sampleOutagePayload);
      expect(pastResult, isA<ReportHttpRateLimited>());
      expect((pastResult as ReportHttpRateLimited).retryAfterSeconds, 240);
    });

    test('usa error.retry_after_seconds cuando falta Retry-After', () async {
      final client = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        clock: () => fixedNow,
        httpClient: MockClient((_) async {
          return jsonResponse(429, const <String, Object?>{
            'error': <String, Object?>{
              'code': 'RATE_LIMIT_EXCEEDED',
              'retry_after_seconds': 95,
            },
          });
        }),
      );

      final result = await client.postOutage(sampleOutagePayload);
      expect(result, isA<ReportHttpRateLimited>());
      expect((result as ReportHttpRateLimited).retryAfterSeconds, 95);
    });

    test('429 de proxy con cuerpo HTML o vacío aplica fallback de 60 s', () async {
      final proxyResponses = <http.Response>[
        http.Response('<html>429 Too Many Requests</html>', 429),
        http.Response('', 429),
        http.Response(
          '{}',
          429,
          headers: const {'Retry-After': '0'},
        ),
        http.Response(
          '{"error":{"retry_after_seconds":-10}}',
          429,
          headers: const {'Retry-After': 'not-a-date'},
        ),
      ];

      for (final raw in proxyResponses) {
        final client = ReportHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          clock: () => fixedNow,
          httpClient: MockClient((_) async => raw),
        );

        final result = await client.postOutage(sampleOutagePayload);
        expect(result, isA<ReportHttpRateLimited>());
        expect((result as ReportHttpRateLimited).retryAfterSeconds, 60);
      }
    });

    test('429 superior a 900 s aplica clamp a 900 s desde header, HTTP-date o JSON', () async {
      final longDate = HttpDate.format(
        fixedNow.add(const Duration(seconds: 3600)),
      );
      final cases = <http.Response>[
        http.Response('', 429, headers: const {'Retry-After': '2000'}),
        http.Response('', 429, headers: <String, String>{'Retry-After': longDate}),
        jsonResponse(429, const <String, Object?>{
          'error': <String, Object?>{
            'code': 'RATE_LIMIT_EXCEEDED',
            'retry_after_seconds': 1500,
          },
        }),
      ];

      for (final raw in cases) {
        final client = ReportHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          clock: () => fixedNow,
          httpClient: MockClient((_) async => raw),
        );

        final result = await client.postOutage(sampleOutagePayload);
        expect(result, isA<ReportHttpRateLimited>());
        expect((result as ReportHttpRateLimited).retryAfterSeconds, 900);
      }
    });
  });

  group('Errores reintentables: 408, 5xx y fallos de red (RF-06.9)', () {
    test('408, 500 y 503 devuelven ReportHttpRetryableFailure', () async {
      final cases = <(int, ReportRetryableErrorKind)>[
        (408, ReportRetryableErrorKind.requestTimeout),
        (500, ReportRetryableErrorKind.serverError),
        (503, ReportRetryableErrorKind.serverError),
      ];

      for (final (status, expectedKind) in cases) {
        final client = ReportHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient((_) async => http.Response('err', status)),
        );

        final result = await client.postOutage(sampleOutagePayload);
        expect(result, isA<ReportHttpRetryableFailure>());
        final failure = result as ReportHttpRetryableFailure;
        expect(failure.kind, expectedKind);
        expect(failure.statusCode, status);
      }
    });

    test('SocketException y ClientException devuelven ReportHttpRetryableFailure de red', () async {
      final exceptions = <Exception>[
        const SocketException('No route to host'),
        http.ClientException('Connection reset'),
        const HandshakeException('TLS error'),
        const HttpException('Stream closed'),
      ];

      for (final exc in exceptions) {
        final client = ReportHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: MockClient((_) async => throw exc),
        );

        final result = await client.postOutage(sampleOutagePayload);
        expect(result, isA<ReportHttpRetryableFailure>());
        final failure = result as ReportHttpRetryableFailure;
        expect(failure.kind, ReportRetryableErrorKind.network);
        expect(failure.statusCode, isNull);
      }
    });
  });

  group('Auditoría de logs y ciclo de vida (RF-01.4, RF-10.4)', () {
    test('jamás registra device_id, coordenadas GPS, body, URL ni error.message crudo', () async {
      final logs = <String>[];
      const baseUrl = 'https://secret.example.test/custom?token=XYZ';
      const rawServerError = 'SENSITIVE_BACKEND_TRACE_987654';

      final responses = <Future<http.Response> Function(http.Request)>[
        (_) async => jsonResponse(200, validOutageJson()),
        (_) async => http.Response('trunc', 200),
        (_) async => jsonResponse(400, const <String, Object?>{
          'error': <String, Object?>{
            'code': 'OUTSIDE_VENEZUELA',
            'message': rawServerError,
          },
        }),
        (_) async => jsonResponse(409, const <String, Object?>{
          'error': <String, Object?>{
            'code': 'REPORT_COOLDOWN_ACTIVE',
            'cooldown_remaining_seconds': 500,
            'message': rawServerError,
          },
        }),
        (_) async => jsonResponse(429, const <String, Object?>{
          'error': <String, Object?>{
            'code': 'RATE_LIMIT_EXCEEDED',
            'retry_after_seconds': 90,
            'message': rawServerError,
          },
        }),
        (_) async => http.Response(rawServerError, 503),
        (_) async => throw const SocketException('10.4806123 -66.9036456'),
      ];

      for (final handler in responses) {
        final client = ReportHttpClient(
          baseUrl: baseUrl,
          onDiagnosticLog: logs.add,
          httpClient: MockClient(handler),
        );
        await client.postOutage(sampleOutagePayload);
      }

      expect(logs, isNotEmpty);
      final combined = logs.join('\n');
      expect(combined, isNot(contains(sampleDeviceId)));
      expect(combined, isNot(contains(sampleLat.toString())));
      expect(combined, isNot(contains(sampleLng.toString())));
      expect(combined, isNot(contains('10.4806')));
      expect(combined, isNot(contains('-66.9036')));
      expect(combined, isNot(contains('franja_habitual')));
      expect(combined, isNot(contains('secret.example.test')));
      expect(combined, isNot(contains('token=XYZ')));
      expect(combined, isNot(contains(rawServerError)));
    });

    test('dispose cierra únicamente cliente propio y evita excepciones tras cerrar', () async {
      final externalClient = _TrackingHttpClient(
        MockClient((_) async => jsonResponse(200, validOutageJson())),
      );
      final wrapped = ReportHttpClient(
        baseUrl: 'https://api.bumpoelec.test',
        httpClient: externalClient,
      );
      wrapped.dispose();
      expect(externalClient.closed, isFalse);

      final resultAfterDispose = await wrapped.postOutage(sampleOutagePayload);
      expect(resultAfterDispose, isA<ReportHttpRetryableFailure>());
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
