import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/network/map_http_client.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/reports/domain/queue_policies.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:flutter/foundation.dart' show immutable;
import 'package:http/http.dart' as http;

export 'package:bumpoelec_mobile/core/network/map_http_client.dart'
    show SafeLogCallback;

/// Categoría segura de fallo temporal reintentable en envíos de reportes.
enum ReportRetryableErrorKind {
  timeout,
  network,
  requestTimeout,
  serverError,
}

/// Resultado tipado y cerrado de un `POST` emitido por [ReportHttpClient].
sealed class ReportHttpResponse {
  const ReportHttpResponse();
}

/// Respuesta `200 OK` válida conforme a `OutageReportResponse` o
/// `RestorationReportResponse` en `openapi.yaml`.
@immutable
final class ReportHttpSuccess extends ReportHttpResponse {
  const ReportHttpSuccess({
    required this.kind,
    required this.h3Index,
    required this.h3Res7,
    required this.estado,
    this.origenResolucion,
    required this.soloHistorico,
    this.expiracionTtl,
    required this.ultimaActualizacion,
  });

  final ReportKind kind;
  final String h3Index;
  final String h3Res7;
  final CellStatus estado;
  final ResolutionOrigin? origenResolucion;
  final bool soloHistorico;
  final DateTime? expiracionTtl;
  final DateTime ultimaActualizacion;

  @override
  String toString() =>
      'ReportHttpSuccess(kind: ${kind.apiValue}, estado: ${estado.apiValue}, '
      'soloHistorico: $soloHistorico)';
}

/// Respuesta `200 OK` cuyo cuerpo es JSON truncado, no-JSON o carece de campos
/// requeridos. Impide mostrar éxito falso y prohíbe el re-encolado automático.
@immutable
final class ReportHttpMalformedSuccess extends ReportHttpResponse {
  const ReportHttpMalformedSuccess({
    required this.kind,
  });

  final ReportKind kind;

  @override
  String toString() => 'ReportHttpMalformedSuccess(kind: ${kind.apiValue})';
}

/// Respuesta `409 REPORT_COOLDOWN_ACTIVE` con tiempo restante saneado en `[0, 1800]`.
@immutable
final class ReportHttpCooldown extends ReportHttpResponse {
  const ReportHttpCooldown({
    required this.remainingSeconds,
    required this.message,
  });

  final int remainingSeconds;
  final String message;

  @override
  String toString() =>
      'ReportHttpCooldown(remainingSeconds: $remainingSeconds)';
}

/// Respuesta HTTP `429` (incluso emitida por proxy sin `error.code`) con plazo
/// `retryAfterSeconds` calculado por precedencia y acotado a `[1, 900]`.
@immutable
final class ReportHttpRateLimited extends ReportHttpResponse {
  const ReportHttpRateLimited({
    required this.retryAfterSeconds,
    required this.message,
  });

  final int retryAfterSeconds;
  final String message;

  @override
  String toString() =>
      'ReportHttpRateLimited(retryAfterSeconds: $retryAfterSeconds)';
}

/// Respuesta `400`, `404` u otro `4xx` no reintentable (`403`, `413`, `415`, `422`, etc.).
///
/// [userMessage] proviene exclusivamente de mensajes propios en español; nunca
/// expone `error.message` crudo del servidor.
@immutable
final class ReportHttpClientError extends ReportHttpResponse {
  const ReportHttpClientError({
    required this.statusCode,
    this.errorCode,
    required this.userMessage,
  });

  final int statusCode;
  final String? errorCode;
  final String userMessage;

  @override
  String toString() =>
      'ReportHttpClientError(statusCode: $statusCode, errorCode: $errorCode)';
}

/// Fallo temporal reintentable (`408`, `5xx`, `TimeoutException`, red o cliente cerrado).
@immutable
final class ReportHttpRetryableFailure extends ReportHttpResponse {
  const ReportHttpRetryableFailure({
    required this.kind,
    this.statusCode,
    required this.userMessage,
  });

  final ReportRetryableErrorKind kind;
  final int? statusCode;
  final String userMessage;

  @override
  String toString() =>
      'ReportHttpRetryableFailure(kind: ${kind.name}, statusCode: $statusCode)';
}

/// Cliente HTTP dedicado para `POST /api/v1/reports/outage` y
/// `POST /api/v1/reports/restoration`.
///
/// Garantiza `Accept-Encoding: gzip`, decodificación gzip segura, timeout
/// estricto (`10 s`), mapeo seguro de respuestas HTTP sin exponer `error.message`
/// crudo y cero registro en logs de GPS, `device_id`, cuerpos ni URLs.
class ReportHttpClient {
  ReportHttpClient({
    required String baseUrl,
    http.Client? httpClient,
    this.timeout = defaultTimeout,
    DateTime Function()? clock,
    this._onDiagnosticLog,
  }) : _baseUrl = baseUrl.trim().replaceFirst(RegExp(r'/+$'), ''),
       _ownsClient = httpClient == null,
       _client = httpClient ?? http.Client(),
       _clock = clock ?? DateTime.now;

  /// Timeout HTTP por defecto alineado con `AppConfig.httpTimeout` (`10 s`).
  static const Duration defaultTimeout = AppConfig.defaultHttpTimeout;

  /// Ruta oficial de reporte de caída eléctrica.
  static const String outagePath = '/api/v1/reports/outage';

  /// Ruta oficial de reporte de restablecimiento eléctrico.
  static const String restorationPath = '/api/v1/reports/restoration';

  static final RegExp _numericRetryAfterPattern = RegExp(r'^\d+$');

  final String _baseUrl;
  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;
  final DateTime Function() _clock;
  final SafeLogCallback? _onDiagnosticLog;
  bool _disposed = false;

  /// Envía un reporte de caída eléctrica (`POST /api/v1/reports/outage`).
  Future<ReportHttpResponse> postOutage(Map<String, Object?> payload) {
    return _postReport(
      kind: ReportKind.caida,
      path: outagePath,
      payload: payload,
    );
  }

  /// Envía un reporte de restablecimiento (`POST /api/v1/reports/restoration`).
  Future<ReportHttpResponse> postRestoration(Map<String, Object?> payload) {
    return _postReport(
      kind: ReportKind.restablecimiento,
      path: restorationPath,
      payload: payload,
    );
  }

  /// Cierra el `http.Client` interno únicamente si fue creado por esta instancia.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_ownsClient) {
      _client.close();
    }
  }

  Future<ReportHttpResponse> _postReport({
    required ReportKind kind,
    required String path,
    required Map<String, Object?> payload,
  }) async {
    if (_disposed) {
      return const ReportHttpRetryableFailure(
        kind: ReportRetryableErrorKind.network,
        userMessage: ReportErrorMessages.genericRetryableErrorMessage,
      );
    }

    final uri = Uri.parse('$_baseUrl$path');
    final encodedBody = utf8.encode(jsonEncode(payload));
    const headers = <String, String>{
      'Accept-Encoding': 'gzip',
      'Content-Type': 'application/json; charset=utf-8',
    };

    _log('report_http_start kind=${kind.apiValue}');

    try {
      final response = await _client
          .post(uri, headers: headers, body: encodedBody)
          .timeout(timeout);

      return _handleResponse(kind, response);
    } on TimeoutException {
      _log(
        'report_http_retryable kind=${kind.apiValue} '
        'reason=${ReportRetryableErrorKind.timeout.name}',
      );
      return const ReportHttpRetryableFailure(
        kind: ReportRetryableErrorKind.timeout,
        userMessage: ReportErrorMessages.requestTimeoutMessage,
      );
    } on http.ClientException {
      _log(
        'report_http_retryable kind=${kind.apiValue} '
        'reason=${ReportRetryableErrorKind.network.name}',
      );
      return const ReportHttpRetryableFailure(
        kind: ReportRetryableErrorKind.network,
        userMessage: ReportErrorMessages.genericRetryableErrorMessage,
      );
    } on SocketException {
      _log(
        'report_http_retryable kind=${kind.apiValue} '
        'reason=${ReportRetryableErrorKind.network.name}',
      );
      return const ReportHttpRetryableFailure(
        kind: ReportRetryableErrorKind.network,
        userMessage: ReportErrorMessages.genericRetryableErrorMessage,
      );
    } on HandshakeException {
      _log(
        'report_http_retryable kind=${kind.apiValue} '
        'reason=${ReportRetryableErrorKind.network.name}',
      );
      return const ReportHttpRetryableFailure(
        kind: ReportRetryableErrorKind.network,
        userMessage: ReportErrorMessages.genericRetryableErrorMessage,
      );
    } on HttpException {
      _log(
        'report_http_retryable kind=${kind.apiValue} '
        'reason=${ReportRetryableErrorKind.network.name}',
      );
      return const ReportHttpRetryableFailure(
        kind: ReportRetryableErrorKind.network,
        userMessage: ReportErrorMessages.genericRetryableErrorMessage,
      );
    }
  }

  ReportHttpResponse _handleResponse(ReportKind kind, http.Response response) {
    final statusCode = response.statusCode;

    if (statusCode == HttpStatus.ok) {
      final parsed = _parseSuccessBody(kind, response);
      if (parsed == null) {
        _log(
          'report_http_malformed kind=${kind.apiValue} status=$statusCode',
        );
        return ReportHttpMalformedSuccess(kind: kind);
      }
      _log('report_http_ok kind=${kind.apiValue} status=$statusCode');
      return parsed;
    }

    if (statusCode == HttpStatus.conflict) {
      final remainingSeconds = _extractCooldownRemainingSeconds(response);
      _log(
        'report_http_cooldown kind=${kind.apiValue} status=$statusCode',
      );
      return ReportHttpCooldown(
        remainingSeconds: remainingSeconds,
        message: ReportErrorMessages.formatCooldownActive(remainingSeconds),
      );
    }

    if (statusCode == HttpStatus.tooManyRequests) {
      final retryAfterSeconds = _extractRetryAfterSeconds(response);
      _log(
        'report_http_rate_limited kind=${kind.apiValue} status=$statusCode',
      );
      return ReportHttpRateLimited(
        retryAfterSeconds: retryAfterSeconds,
        message: ReportErrorMessages.formatRateLimited(retryAfterSeconds),
      );
    }

    if (statusCode == HttpStatus.requestTimeout) {
      _log(
        'report_http_retryable kind=${kind.apiValue} '
        'reason=${ReportRetryableErrorKind.requestTimeout.name} '
        'status=$statusCode',
      );
      return const ReportHttpRetryableFailure(
        kind: ReportRetryableErrorKind.requestTimeout,
        statusCode: HttpStatus.requestTimeout,
        userMessage: ReportErrorMessages.requestTimeoutMessage,
      );
    }

    if (statusCode >= 400 && statusCode < 500) {
      final errorCode = _extractErrorCode(response);
      final userMessage = ReportErrorMessages.forHttpStatus(
        statusCode,
        errorCode: errorCode,
      );
      _log(
        'report_http_client_error kind=${kind.apiValue} status=$statusCode',
      );
      return ReportHttpClientError(
        statusCode: statusCode,
        errorCode: errorCode,
        userMessage: userMessage,
      );
    }

    _log(
      'report_http_retryable kind=${kind.apiValue} '
      'reason=${ReportRetryableErrorKind.serverError.name} '
      'status=$statusCode',
    );
    return ReportHttpRetryableFailure(
      kind: ReportRetryableErrorKind.serverError,
      statusCode: statusCode,
      userMessage: ReportErrorMessages.genericRetryableErrorMessage,
    );
  }

  ReportHttpSuccess? _parseSuccessBody(
    ReportKind kind,
    http.Response response,
  ) {
    final jsonMap = _decodeJsonMap(response);
    if (jsonMap == null) return null;

    final rawH3Index = jsonMap['h3_index'];
    final rawH3Res7 = jsonMap['h3_res7'];
    final rawEstado = jsonMap['estado'];
    final rawUltimaActualizacion = jsonMap['ultima_actualizacion'];

    if (rawH3Index is! String || rawH3Index.trim().isEmpty) return null;
    if (rawH3Res7 is! String || rawH3Res7.trim().isEmpty) return null;

    final estado = CellStatus.tryParse(rawEstado);
    if (estado == null) return null;

    if (rawUltimaActualizacion is! String ||
        rawUltimaActualizacion.trim().isEmpty) {
      return null;
    }
    final ultimaActualizacion = DateTime.tryParse(
      rawUltimaActualizacion.trim(),
    )?.toUtc();
    if (ultimaActualizacion == null) return null;

    bool soloHistorico = false;
    if (kind == ReportKind.caida) {
      final rawSoloHistorico = jsonMap['solo_historico'];
      if (rawSoloHistorico is! bool) return null;
      soloHistorico = rawSoloHistorico;
    }

    final origenResolucion = ResolutionOrigin.tryParse(
      jsonMap['origen_resolucion'],
    );
    final rawExpiracion = jsonMap['expiracion_ttl'];
    final expiracionTtl =
        rawExpiracion is String && rawExpiracion.trim().isNotEmpty
            ? DateTime.tryParse(rawExpiracion.trim())?.toUtc()
            : null;

    return ReportHttpSuccess(
      kind: kind,
      h3Index: rawH3Index.trim().toLowerCase(),
      h3Res7: rawH3Res7.trim().toLowerCase(),
      estado: estado,
      origenResolucion: origenResolucion,
      soloHistorico: soloHistorico,
      expiracionTtl: expiracionTtl,
      ultimaActualizacion: ultimaActualizacion,
    );
  }

  int _extractCooldownRemainingSeconds(http.Response response) {
    final maxCooldownSeconds = cooldownDuration.inSeconds;
    final errorMap = _extractErrorMap(response);
    final rawRemaining = errorMap?['cooldown_remaining_seconds'];

    if (rawRemaining is int && rawRemaining > 0) {
      return rawRemaining > maxCooldownSeconds
          ? maxCooldownSeconds
          : rawRemaining;
    }
    return maxCooldownSeconds;
  }

  int _extractRetryAfterSeconds(http.Response response) {
    final maxSeconds = maxRetryAfter.inSeconds;
    final headerValue = _readHeader(response.headers, 'retry-after');

    if (headerValue != null) {
      if (_numericRetryAfterPattern.hasMatch(headerValue)) {
        final parsedSeconds = int.tryParse(headerValue);
        if (parsedSeconds != null && parsedSeconds > 0) {
          return parsedSeconds > maxSeconds ? maxSeconds : parsedSeconds;
        }
      } else {
        final parsedDateSeconds = _parseRetryAfterHttpDate(headerValue);
        if (parsedDateSeconds != null && parsedDateSeconds > 0) {
          return parsedDateSeconds > maxSeconds
              ? maxSeconds
              : parsedDateSeconds;
        }
      }
    }

    final errorMap = _extractErrorMap(response);
    final rawJsonRetryAfter = errorMap?['retry_after_seconds'];
    if (rawJsonRetryAfter is int && rawJsonRetryAfter > 0) {
      return rawJsonRetryAfter > maxSeconds ? maxSeconds : rawJsonRetryAfter;
    }

    return defaultRetryAfter.inSeconds;
  }

  int? _parseRetryAfterHttpDate(String headerValue) {
    try {
      final targetUtc = HttpDate.parse(headerValue).toUtc();
      final nowUtc = _clock().toUtc();
      final diff = targetUtc.difference(nowUtc);
      if (diff <= Duration.zero) {
        return null;
      }
      return (diff.inMilliseconds + 999) ~/ 1000;
    } on HttpException {
      return null;
    } on FormatException {
      return null;
    }
  }

  String? _extractErrorCode(http.Response response) {
    final errorMap = _extractErrorMap(response);
    final rawCode = errorMap?['code'];
    if (rawCode is! String) return null;
    final trimmed = rawCode.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Map<Object?, Object?>? _extractErrorMap(http.Response response) {
    final jsonMap = _decodeJsonMap(response);
    final rawError = jsonMap?['error'];
    if (rawError is Map<Object?, Object?>) {
      return rawError;
    }
    return null;
  }

  Map<Object?, Object?>? _decodeJsonMap(http.Response response) {
    final body = _decodeBody(response);
    if (body == null || body.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<Object?, Object?>) {
        return decoded;
      }
      return null;
    } on FormatException {
      return null;
    }
  }

  String? _decodeBody(http.Response response) {
    final contentEncoding =
        _readHeader(response.headers, 'content-encoding')?.toLowerCase() ?? '';
    final bytes = response.bodyBytes;
    final hasGzipMagic =
        bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b;

    try {
      final decodedBytes =
          (contentEncoding.contains('gzip') && hasGzipMagic)
              ? gzip.decode(bytes)
              : bytes;
      return utf8.decode(decodedBytes);
    } on FormatException {
      return null;
    } on IOException {
      return null;
    }
  }

  String? _readHeader(Map<String, String> headers, String lowerCaseName) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == lowerCaseName) {
        final trimmed = entry.value.trim();
        return trimmed.isEmpty ? null : trimmed;
      }
    }
    return null;
  }

  void _log(String safeMessage) {
    _onDiagnosticLog?.call(safeMessage);
  }
}
