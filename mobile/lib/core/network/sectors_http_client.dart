import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/network/map_http_client.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart';
import 'package:flutter/foundation.dart' show immutable;
import 'package:http/http.dart' as http;

export 'package:bumpoelec_mobile/core/network/map_http_client.dart'
    show SafeLogCallback;

/// Categoría segura de fallo HTTP en consultas de territorios y sectores.
enum SectorsHttpErrorKind {
  badRequest,
  notFound,
  requestTimeout,
  rateLimited,
  clientError,
  serverError,
  timeout,
  network,
  cancelled,
}

/// Resultado tipado y cerrado de un `GET` emitido por [SectorsHttpClient].
sealed class SectorsHttpResponse {
  const SectorsHttpResponse();
}

/// Respuesta `200 OK` con envoltorio raíz válido decodificado en JSON.
@immutable
final class SectorsHttpSuccess extends SectorsHttpResponse {
  const SectorsHttpSuccess({required this.json});

  final Map<Object?, Object?> json;

  @override
  String toString() => 'SectorsHttpSuccess()';
}

/// Respuesta `200 OK` con cuerpo no-JSON, truncado, gzip corrupto o envoltorio
/// raíz incompatible con `backend/openapi.yaml`.
@immutable
final class SectorsHttpInvalidPayload extends SectorsHttpResponse {
  const SectorsHttpInvalidPayload({
    this.message = SectorErrorMessages.invalidPayload,
  });

  final String message;

  @override
  String toString() => 'SectorsHttpInvalidPayload()';
}

/// Fallo HTTP, timeout, error de red o cliente cerrado con mensaje seguro en
/// español sin exponer `error.message` ni cuerpo crudo del servidor.
@immutable
final class SectorsHttpFailure extends SectorsHttpResponse {
  const SectorsHttpFailure({
    required this.errorKind,
    required this.message,
    this.statusCode,
  });

  final SectorsHttpErrorKind errorKind;
  final int? statusCode;
  final String message;

  @override
  String toString() =>
      'SectorsHttpFailure(errorKind: ${errorKind.name}, statusCode: $statusCode)';
}

/// Cliente HTTP dedicado para los 5 endpoints de `Territories` y `Sectors`
/// definidos en `backend/openapi.yaml`.
///
/// Garantiza `Accept-Encoding: gzip`, decodificación gzip segura, timeout
/// estricto (`10 s`), codificación segura de parámetros URL, validación del
/// envoltorio raíz `200 OK`, mensajes cerrados en español y cero registro en
/// logs de consultas crudas, URLs, cuerpos ni `error.message`.
class SectorsHttpClient {
  SectorsHttpClient({
    required String baseUrl,
    http.Client? httpClient,
    this.timeout = defaultTimeout,
    this._onDiagnosticLog,
  }) : _baseUrl = baseUrl.trim().replaceFirst(RegExp(r'/+$'), ''),
       _ownsClient = httpClient == null,
       _client = httpClient ?? http.Client();

  /// Timeout HTTP por defecto alineado con `AppConfig.httpTimeout` (`10 s`).
  static const Duration defaultTimeout = AppConfig.defaultHttpTimeout;

  /// Ruta oficial del catálogo de estados.
  static const String estadosPath = '/api/v1/territories/estados';

  /// Ruta oficial de búsqueda difusa paginada de sectores y territorios.
  static const String searchPath = '/api/v1/sectors/search';

  /// Tamaño de página fijo recomendado por `RF-03.1`.
  static const int defaultSearchLimit = 20;

  /// Límite máximo de página permitido por `backend/openapi.yaml`.
  static const int maxSearchLimit = 50;

  final String _baseUrl;
  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;
  final SafeLogCallback? _onDiagnosticLog;
  bool _disposed = false;

  /// Lista los estados oficiales (`GET /api/v1/territories/estados`).
  Future<SectorsHttpResponse> listEstados() {
    return _get(
      endpointLabel: 'estados',
      path: estadosPath,
      isSearchEnvelope: false,
    );
  }

  /// Lista los municipios de un estado
  /// (`GET /api/v1/territories/estados/{estado_id}/municipios`).
  Future<SectorsHttpResponse> listMunicipios(int estadoId) {
    if (estadoId <= 0) {
      return Future<SectorsHttpResponse>.value(_invalidRequestFailure());
    }
    return _get(
      endpointLabel: 'municipios',
      path: '/api/v1/territories/estados/$estadoId/municipios',
      isSearchEnvelope: false,
    );
  }

  /// Lista las parroquias de un municipio
  /// (`GET /api/v1/territories/municipios/{municipio_id}/parroquias`).
  Future<SectorsHttpResponse> listParroquias(int municipioId) {
    if (municipioId <= 0) {
      return Future<SectorsHttpResponse>.value(_invalidRequestFailure());
    }
    return _get(
      endpointLabel: 'parroquias',
      path: '/api/v1/territories/municipios/$municipioId/parroquias',
      isSearchEnvelope: false,
    );
  }

  /// Lista los sectores OSM de una parroquia
  /// (`GET /api/v1/territories/parroquias/{parroquia_id}/sectores`).
  Future<SectorsHttpResponse> listSectores(int parroquiaId) {
    if (parroquiaId <= 0) {
      return Future<SectorsHttpResponse>.value(_invalidRequestFailure());
    }
    return _get(
      endpointLabel: 'sectores',
      path: '/api/v1/territories/parroquias/$parroquiaId/sectores',
      isSearchEnvelope: false,
    );
  }

  /// Ejecuta la búsqueda difusa paginada
  /// (`GET /api/v1/sectors/search?q=<q>&page=<p>&limit=<l>`).
  Future<SectorsHttpResponse> searchSectors({
    required String query,
    int page = 1,
    int limit = defaultSearchLimit,
  }) {
    if (page < 1 || limit < 1 || limit > maxSearchLimit) {
      return Future<SectorsHttpResponse>.value(_invalidRequestFailure());
    }
    return _get(
      endpointLabel: 'search',
      path: searchPath,
      queryParameters: <String, String>{
        'q': query,
        'page': '$page',
        'limit': '$limit',
      },
      isSearchEnvelope: true,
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

  SectorsHttpFailure _invalidRequestFailure() {
    return const SectorsHttpFailure(
      errorKind: SectorsHttpErrorKind.badRequest,
      statusCode: HttpStatus.badRequest,
      message: SectorErrorMessages.badRequest,
    );
  }

  Future<SectorsHttpResponse> _get({
    required String endpointLabel,
    required String path,
    Map<String, String>? queryParameters,
    required bool isSearchEnvelope,
  }) async {
    if (_disposed) {
      return const SectorsHttpFailure(
        errorKind: SectorsHttpErrorKind.cancelled,
        message: SectorErrorMessages.cancelled,
      );
    }

    final baseUri = Uri.parse('$_baseUrl$path');
    final uri = queryParameters == null
        ? baseUri
        : baseUri.replace(queryParameters: queryParameters);
    const headers = <String, String>{
      'Accept-Encoding': 'gzip',
    };

    _log('sectors_http_start endpoint=$endpointLabel');

    try {
      final response = await _client.get(uri, headers: headers).timeout(timeout);
      return _handleResponse(
        endpointLabel: endpointLabel,
        response: response,
        isSearchEnvelope: isSearchEnvelope,
      );
    } on TimeoutException {
      _log(
        'sectors_http_error endpoint=$endpointLabel '
        'kind=${SectorsHttpErrorKind.timeout.name}',
      );
      return const SectorsHttpFailure(
        errorKind: SectorsHttpErrorKind.timeout,
        message: SectorErrorMessages.timeout,
      );
    } on http.ClientException {
      _log(
        'sectors_http_error endpoint=$endpointLabel '
        'kind=${SectorsHttpErrorKind.network.name}',
      );
      return const SectorsHttpFailure(
        errorKind: SectorsHttpErrorKind.network,
        message: SectorErrorMessages.network,
      );
    } on SocketException {
      _log(
        'sectors_http_error endpoint=$endpointLabel '
        'kind=${SectorsHttpErrorKind.network.name}',
      );
      return const SectorsHttpFailure(
        errorKind: SectorsHttpErrorKind.network,
        message: SectorErrorMessages.network,
      );
    } on HandshakeException {
      _log(
        'sectors_http_error endpoint=$endpointLabel '
        'kind=${SectorsHttpErrorKind.network.name}',
      );
      return const SectorsHttpFailure(
        errorKind: SectorsHttpErrorKind.network,
        message: SectorErrorMessages.network,
      );
    } on HttpException {
      _log(
        'sectors_http_error endpoint=$endpointLabel '
        'kind=${SectorsHttpErrorKind.network.name}',
      );
      return const SectorsHttpFailure(
        errorKind: SectorsHttpErrorKind.network,
        message: SectorErrorMessages.network,
      );
    }
  }

  SectorsHttpResponse _handleResponse({
    required String endpointLabel,
    required http.Response response,
    required bool isSearchEnvelope,
  }) {
    final statusCode = response.statusCode;

    if (statusCode == HttpStatus.ok) {
      final jsonMap = _decodeJsonMap(response);
      final isValidEnvelope =
          jsonMap != null &&
          (isSearchEnvelope
              ? SectorSearchPage.tryFromJson(jsonMap) != null
              : jsonMap['items'] is List<Object?>);

      if (!isValidEnvelope) {
        _log(
          'sectors_http_invalid_payload endpoint=$endpointLabel status=$statusCode',
        );
        return const SectorsHttpInvalidPayload();
      }

      _log('sectors_http_ok endpoint=$endpointLabel status=$statusCode');
      return SectorsHttpSuccess(json: jsonMap);
    }

    final errorKind = _classifyStatusCode(statusCode);
    final message = SectorErrorMessages.forStatusCode(statusCode);
    _log(
      'sectors_http_error endpoint=$endpointLabel '
      'kind=${errorKind.name} status=$statusCode',
    );
    return SectorsHttpFailure(
      errorKind: errorKind,
      statusCode: statusCode,
      message: message,
    );
  }

  SectorsHttpErrorKind _classifyStatusCode(int statusCode) {
    if (statusCode == HttpStatus.badRequest) {
      return SectorsHttpErrorKind.badRequest;
    }
    if (statusCode == HttpStatus.notFound) {
      return SectorsHttpErrorKind.notFound;
    }
    if (statusCode == HttpStatus.requestTimeout) {
      return SectorsHttpErrorKind.requestTimeout;
    }
    if (statusCode == HttpStatus.tooManyRequests) {
      return SectorsHttpErrorKind.rateLimited;
    }
    if (statusCode >= 400 && statusCode < 500) {
      return SectorsHttpErrorKind.clientError;
    }
    return SectorsHttpErrorKind.serverError;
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
      final decodedBytes = (contentEncoding.contains('gzip') && hasGzipMagic)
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
