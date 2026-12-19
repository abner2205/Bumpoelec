import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:http/http.dart' as http;

/// Canal independiente para control de secuencia y cancelación cooperativa.
enum RequestChannel {
  mapState,
  infrastructure,
}

/// Categoría segura de fallo HTTP sin exponer detalles sensibles de red o URL.
enum MapHttpErrorKind {
  timeout,
  network,
  httpError,
  cancelled,
}

/// Callback opcional para diagnósticos agregados seguros.
///
/// Jamás recibe URLs, coordenadas GPS, `device_id`, cuerpos ni cabeceras.
typedef SafeLogCallback = void Function(String message);

/// Resultado tipado de una solicitud emitida por [MapHttpClient].
sealed class MapHttpResponse {
  const MapHttpResponse();
}

/// Respuesta exitosa (`2xx`) con cuerpo decodificado en UTF-8.
final class MapHttpSuccess extends MapHttpResponse {
  const MapHttpSuccess({
    required this.statusCode,
    required this.body,
    this.etag,
    this.maxAgeSeconds,
  });

  final int statusCode;
  final String body;
  final String? etag;
  final int? maxAgeSeconds;
}

/// Respuesta `304 Not Modified` preservando metadatos de revalidación.
final class MapHttpNotModified extends MapHttpResponse {
  const MapHttpNotModified({
    this.etag,
    this.maxAgeSeconds,
  });

  final String? etag;
  final int? maxAgeSeconds;
}

/// Respuesta descartada porque una solicitud más reciente o cancelación la invalidó.
final class MapHttpStaleDiscarded extends MapHttpResponse {
  const MapHttpStaleDiscarded();
}

/// Fallo de red, timeout, cancelación o código HTTP no exitoso.
final class MapHttpFailure extends MapHttpResponse {
  const MapHttpFailure({
    required this.errorKind,
    required this.message,
    this.statusCode,
  });

  final MapHttpErrorKind errorKind;
  final int? statusCode;
  final String message;
}

/// Cliente HTTP asíncrono tolerante a baja conectividad con soporte `gzip`,
/// `ETag`/`If-None-Match`, timeout estricto y secuencia monotónica por canal.
///
/// Cumple RF-13.2: no registra en logs ni incluye en mensajes de error URLs,
/// parámetros de consulta, coordenadas GPS, `device_id`, cuerpos ni cabeceras.
class MapHttpClient {
  /// Crea un cliente HTTP con [httpClient] opcional para inyección en pruebas.
  MapHttpClient({
    http.Client? httpClient,
    this.timeout = defaultTimeout,
    this._onDiagnosticLog,
  }) : _ownsClient = httpClient == null,
       _client = httpClient ?? http.Client();

  /// Timeout HTTP por defecto alineado con `AppConfig.httpTimeout` (`10 s`).
  static const Duration defaultTimeout = AppConfig.defaultHttpTimeout;

  static final RegExp _maxAgePattern = RegExp(
    r'(?:^|,)\s*max-age\s*=\s*"?(\d+)"?(?:\s*,|\s*$)',
    caseSensitive: false,
  );

  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;
  final SafeLogCallback? _onDiagnosticLog;

  final Map<RequestChannel, int> _sequences = <RequestChannel, int>{
    RequestChannel.mapState: 0,
    RequestChannel.infrastructure: 0,
  };
  bool _disposed = false;

  /// Reserva e incrementa el contador monotónico de [channel].
  int nextSequence(RequestChannel channel) {
    final next = (_sequences[channel] ?? 0) + 1;
    _sequences[channel] = next;
    return next;
  }

  /// Invalida de forma inmediata cualquier respuesta en vuelo de [channel].
  void cancelChannel(RequestChannel channel) {
    nextSequence(channel);
  }

  /// Indica si [sequence] sigue siendo la solicitud vigente de [channel].
  bool isLatest(RequestChannel channel, int sequence) {
    return !_disposed && _sequences[channel] == sequence;
  }

  /// Extrae de forma defensiva el valor de `max-age` desde `Cache-Control`.
  static int? parseCacheControlMaxAge(String? headerValue) {
    if (headerValue == null || headerValue.trim().isEmpty) {
      return null;
    }
    final match = _maxAgePattern.firstMatch(headerValue);
    if (match == null) {
      return null;
    }
    final parsed = int.tryParse(match.group(1) ?? '');
    if (parsed == null || parsed < 0) {
      return null;
    }
    return parsed;
  }

  /// Ejecuta una petición GET con `Accept-Encoding: gzip`, timeout estricto y
  /// verificación cooperativa de secuencia antes y después de la red.
  Future<MapHttpResponse> get({
    required Uri uri,
    required RequestChannel channel,
    int? sequence,
    String? ifNoneMatch,
    Map<String, String>? extraHeaders,
  }) async {
    if (_disposed) {
      return const MapHttpFailure(
        errorKind: MapHttpErrorKind.cancelled,
        message: 'Cliente HTTP cerrado',
      );
    }

    final seq = sequence ?? nextSequence(channel);
    if (!isLatest(channel, seq)) {
      _log('http_stale channel=${channel.name}');
      return const MapHttpStaleDiscarded();
    }

    final headers = <String, String>{};
    if (extraHeaders != null) {
      for (final entry in extraHeaders.entries) {
        if (entry.key.toLowerCase() != 'accept-encoding') {
          headers[entry.key] = entry.value;
        }
      }
    }
    headers['Accept-Encoding'] = 'gzip';

    final normalizedEtag = ifNoneMatch?.trim();
    if (normalizedEtag != null && normalizedEtag.isNotEmpty) {
      headers['If-None-Match'] = normalizedEtag;
    }

    _log('http_start channel=${channel.name}');

    try {
      final response = await _client.get(uri, headers: headers).timeout(timeout);

      if (!isLatest(channel, seq)) {
        _log('http_stale channel=${channel.name}');
        return const MapHttpStaleDiscarded();
      }

      final etag = _readHeader(response.headers, 'etag');
      final maxAgeSeconds = parseCacheControlMaxAge(
        _readHeader(response.headers, 'cache-control'),
      );

      if (response.statusCode == HttpStatus.notModified) {
        _log('http_not_modified channel=${channel.name}');
        return MapHttpNotModified(
          etag: etag,
          maxAgeSeconds: maxAgeSeconds,
        );
      }

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final decodedBody = _decodeBody(response);
        if (decodedBody == null) {
          _log(
            'http_error channel=${channel.name} '
            'kind=${MapHttpErrorKind.httpError.name} '
            'status=${response.statusCode}',
          );
          return MapHttpFailure(
            errorKind: MapHttpErrorKind.httpError,
            statusCode: response.statusCode,
            message: 'Respuesta inválida',
          );
        }

        _log(
          'http_ok channel=${channel.name} status=${response.statusCode}',
        );
        return MapHttpSuccess(
          statusCode: response.statusCode,
          body: decodedBody,
          etag: etag,
          maxAgeSeconds: maxAgeSeconds,
        );
      }

      _log(
        'http_error channel=${channel.name} '
        'kind=${MapHttpErrorKind.httpError.name} '
        'status=${response.statusCode}',
      );
      return MapHttpFailure(
        errorKind: MapHttpErrorKind.httpError,
        statusCode: response.statusCode,
        message: 'Error HTTP ${response.statusCode}',
      );
    } on TimeoutException {
      if (!isLatest(channel, seq)) {
        return const MapHttpStaleDiscarded();
      }
      _log(
        'http_error channel=${channel.name} '
        'kind=${MapHttpErrorKind.timeout.name}',
      );
      return const MapHttpFailure(
        errorKind: MapHttpErrorKind.timeout,
        message: 'Tiempo de espera agotado',
      );
    } on http.ClientException {
      if (!isLatest(channel, seq)) {
        return const MapHttpStaleDiscarded();
      }
      _log(
        'http_error channel=${channel.name} '
        'kind=${MapHttpErrorKind.network.name}',
      );
      return const MapHttpFailure(
        errorKind: MapHttpErrorKind.network,
        message: 'Error de conexión de red',
      );
    } on SocketException {
      if (!isLatest(channel, seq)) {
        return const MapHttpStaleDiscarded();
      }
      _log(
        'http_error channel=${channel.name} '
        'kind=${MapHttpErrorKind.network.name}',
      );
      return const MapHttpFailure(
        errorKind: MapHttpErrorKind.network,
        message: 'Error de conexión de red',
      );
    } on HandshakeException {
      if (!isLatest(channel, seq)) {
        return const MapHttpStaleDiscarded();
      }
      _log(
        'http_error channel=${channel.name} '
        'kind=${MapHttpErrorKind.network.name}',
      );
      return const MapHttpFailure(
        errorKind: MapHttpErrorKind.network,
        message: 'Error de conexión de red',
      );
    } on HttpException {
      if (!isLatest(channel, seq)) {
        return const MapHttpStaleDiscarded();
      }
      _log(
        'http_error channel=${channel.name} '
        'kind=${MapHttpErrorKind.network.name}',
      );
      return const MapHttpFailure(
        errorKind: MapHttpErrorKind.network,
        message: 'Error de conexión de red',
      );
    }
  }

  /// Cancela ambos canales y libera el `http.Client` solo si es propio.
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    cancelChannel(RequestChannel.mapState);
    cancelChannel(RequestChannel.infrastructure);
    if (_ownsClient) {
      _client.close();
    }
  }

  String? _decodeBody(http.Response response) {
    final contentEncoding =
        _readHeader(response.headers, 'content-encoding')?.toLowerCase() ?? '';
    final bytes = response.bodyBytes;
    final hasGzipMagic = bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b;

    try {
      final decodedBytes =
          (contentEncoding.contains('gzip') && hasGzipMagic)
              ? gzip.decode(bytes)
              : bytes;
      return utf8.decode(decodedBytes);
    } on FormatException {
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
