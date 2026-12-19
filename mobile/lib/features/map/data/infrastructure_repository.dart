import 'dart:convert';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/network/map_http_client.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:flutter/foundation.dart' show immutable;

/// Resultado base de consultar la capa referencial OpenInfraMap.
sealed class InfrastructureResult {
  const InfrastructureResult();
}

/// Respuesta descartada por cancelación (p. ej., toggle apagado) o secuencia previa.
final class InfrastructureStaleResult extends InfrastructureResult {
  const InfrastructureStaleResult();
}

/// Resultado de `GET /api/v1/map/infrastructure`.
@immutable
final class InfrastructureFetchResult extends InfrastructureResult {
  /// Crea un resultado inmutable de infraestructura eléctrica.
  const InfrastructureFetchResult({
    required this.cacheKey,
    required this.payload,
    required this.hasData,
    required this.isFromCache,
    required this.isError,
    this.notModified = false,
    this.freshness,
    this.errorKind,
    this.statusCode,
    this.errorMessage,
  });

  final String cacheKey;
  final InfrastructurePayload? payload;
  final bool hasData;
  final bool isFromCache;
  final bool isError;
  final bool notModified;
  final MapFreshnessInfo? freshness;
  final MapHttpErrorKind? errorKind;
  final int? statusCode;
  final String? errorMessage;
}

/// Repositorio desacoplado para `GET /api/v1/map/infrastructure`.
///
/// Opera sobre [RequestChannel.infrastructure], almacena entradas opcionales
/// dentro del tope global de `5 MB` de [LocalMapCache] usando el prefijo
/// [LocalMapCache.infrastructureKey], permite cancelación inmediata al apagar
/// el *toggle* y nunca ejecuta bucles automáticos de reintento ante `503`,
/// timeout o error de red (RF-08.5).
class InfrastructureRepository {
  /// Crea un repositorio con dependencias inyectables para pruebas.
  InfrastructureRepository({
    required this._config,
    required this._httpClient,
    required this._cache,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final AppConfig _config;
  final MapHttpClient _httpClient;
  final LocalMapCache _cache;
  final DateTime Function() _clock;

  /// Construye la URI para `GET /api/v1/map/infrastructure?bbox=...`.
  Uri buildRequestUri(String formattedBbox) {
    final base = Uri.parse(_config.apiBaseUrl);
    final basePath = base.path.endsWith('/')
        ? base.path.substring(0, base.path.length - 1)
        : base.path;
    final trimmedBbox = formattedBbox.trim();
    final safeBbox = _sanitizeBboxQuery(trimmedBbox);
    return base.replace(
      path: '$basePath/api/v1/map/infrastructure',
      query: 'bbox=$safeBbox',
    );
  }

  /// Consulta subestaciones y líneas eléctricas para [formattedBbox].
  ///
  /// - No reintenta automáticamente ante `503`, timeout o fallos de red.
  /// - Solo ejecuta un reintento único sin `If-None-Match` si recibe `304` con
  ///   la entrada local ausente o corrupta.
  Future<InfrastructureResult> fetchInfrastructure({
    required String formattedBbox,
    int? sequence,
  }) async {
    // Reservamos la secuencia de forma síncrona antes de cualquier `await`
    // para que `cancelPending()` invalide incluso llamadas aún leyendo caché.
    final seq =
        sequence ?? _httpClient.nextSequence(RequestChannel.infrastructure);
    final trimmedBbox = formattedBbox.trim();
    final cacheKey = LocalMapCache.infrastructureKey(trimmedBbox);
    if (trimmedBbox.isEmpty) {
      return InfrastructureFetchResult(
        cacheKey: cacheKey,
        payload: null,
        hasData: false,
        isFromCache: false,
        isError: true,
        errorKind: MapHttpErrorKind.httpError,
        errorMessage: 'Falta bbox válido para consultar infraestructura.',
      );
    }

    await _cache.ensureLoaded();
    if (!_httpClient.isLatest(RequestChannel.infrastructure, seq)) {
      return const InfrastructureStaleResult();
    }
    final uri = buildRequestUri(trimmedBbox);

    final cachedEntry = await _cache.get(cacheKey);
    if (!_httpClient.isLatest(RequestChannel.infrastructure, seq)) {
      return const InfrastructureStaleResult();
    }
    final cachedPayload =
        cachedEntry != null ? _tryParsePayload(cachedEntry.payload) : null;
    final ifNoneMatch = cachedPayload != null ? cachedEntry?.etag : null;

    final response = await _httpClient.get(
      uri: uri,
      channel: RequestChannel.infrastructure,
      sequence: seq,
      ifNoneMatch: ifNoneMatch,
    );

    final now = _clock().toUtc();

    switch (response) {
      case MapHttpStaleDiscarded():
        return const InfrastructureStaleResult();

      case MapHttpSuccess():
        return _handleSuccess(
          cacheKey: cacheKey,
          response: response,
          now: now,
        );

      case MapHttpNotModified():
        return _handleNotModified(
          cacheKey: cacheKey,
          uri: uri,
          sequence: seq,
          response: response,
          now: now,
          cachedEntry: cachedEntry,
          cachedPayload: cachedPayload,
        );

      case MapHttpFailure():
        if (response.errorKind == MapHttpErrorKind.cancelled) {
          return const InfrastructureStaleResult();
        }
        return _buildErrorResult(
          cacheKey: cacheKey,
          errorKind: response.errorKind,
          statusCode: response.statusCode,
          errorMessage: response.message,
          cachedEntry: cachedEntry,
          cachedPayload: cachedPayload,
        );
    }
  }

  /// Cancela/descarta de inmediato cualquier solicitud en vuelo del canal de
  /// infraestructura (RF-08.4).
  void cancelPending() {
    _httpClient.cancelChannel(RequestChannel.infrastructure);
  }

  Future<InfrastructureFetchResult> _handleSuccess({
    required String cacheKey,
    required MapHttpSuccess response,
    required DateTime now,
  }) async {
    final payload = _tryParsePayload(response.body);
    if (payload == null) {
      return InfrastructureFetchResult(
        cacheKey: cacheKey,
        payload: null,
        hasData: false,
        isFromCache: false,
        isError: true,
        errorKind: MapHttpErrorKind.httpError,
        statusCode: response.statusCode,
        errorMessage: 'Respuesta de infraestructura inválida.',
      );
    }

    await _cache.put(
      key: cacheKey,
      etag: response.etag,
      payload: response.body,
      savedAt: now,
      lastVerifiedAt: now,
      maxAgeSeconds: response.maxAgeSeconds,
    );

    return InfrastructureFetchResult(
      cacheKey: cacheKey,
      payload: payload,
      hasData: true,
      isFromCache: false,
      isError: false,
      freshness: MapFreshnessInfo(
        isOffline: false,
        savedAt: now,
        lastVerifiedAt: now,
        maxAgeSeconds: response.maxAgeSeconds,
      ),
    );
  }

  Future<InfrastructureResult> _handleNotModified({
    required String cacheKey,
    required Uri uri,
    required int sequence,
    required MapHttpNotModified response,
    required DateTime now,
    required CachedMapEntry? cachedEntry,
    required InfrastructurePayload? cachedPayload,
  }) async {
    if (cachedEntry != null && cachedPayload != null) {
      final updated = await _cache.markVerified(
        cacheKey,
        verifiedAt: now,
        maxAgeSeconds: response.maxAgeSeconds,
      );
      if (updated != null) {
        return InfrastructureFetchResult(
          cacheKey: cacheKey,
          payload: cachedPayload,
          hasData: true,
          isFromCache: true,
          isError: false,
          notModified: true,
          freshness: MapFreshnessInfo(
            isOffline: false,
            savedAt: updated.savedAt,
            lastVerifiedAt: updated.lastVerifiedAt,
            maxAgeSeconds: updated.maxAgeSeconds,
          ),
        );
      }
    }

    // Reintento único sin If-None-Match si falta caché o está corrupta.
    final retryResponse = await _httpClient.get(
      uri: uri,
      channel: RequestChannel.infrastructure,
      sequence: sequence,
    );
    final retryNow = _clock().toUtc();

    return switch (retryResponse) {
      MapHttpStaleDiscarded() => const InfrastructureStaleResult(),
      MapHttpSuccess() => _handleSuccess(
        cacheKey: cacheKey,
        response: retryResponse,
        now: retryNow,
      ),
      MapHttpNotModified() => InfrastructureFetchResult(
        cacheKey: cacheKey,
        payload: null,
        hasData: false,
        isFromCache: false,
        isError: true,
        errorKind: MapHttpErrorKind.httpError,
        statusCode: 304,
        errorMessage: 'Caché local de infraestructura ausente tras reintento.',
      ),
      MapHttpFailure() => retryResponse.errorKind == MapHttpErrorKind.cancelled
          ? const InfrastructureStaleResult()
          : InfrastructureFetchResult(
              cacheKey: cacheKey,
              payload: null,
              hasData: false,
              isFromCache: false,
              isError: true,
              errorKind: retryResponse.errorKind,
              statusCode: retryResponse.statusCode,
              errorMessage: retryResponse.message,
            ),
    };
  }

  InfrastructureFetchResult _buildErrorResult({
    required String cacheKey,
    required MapHttpErrorKind errorKind,
    int? statusCode,
    required String errorMessage,
    required CachedMapEntry? cachedEntry,
    required InfrastructurePayload? cachedPayload,
  }) {
    if (cachedEntry != null && cachedPayload != null) {
      return InfrastructureFetchResult(
        cacheKey: cacheKey,
        payload: cachedPayload,
        hasData: true,
        isFromCache: true,
        isError: true,
        freshness: MapFreshnessInfo(
          isOffline: true,
          savedAt: cachedEntry.savedAt,
          lastVerifiedAt: cachedEntry.lastVerifiedAt,
          maxAgeSeconds: cachedEntry.maxAgeSeconds,
        ),
        errorKind: errorKind,
        statusCode: statusCode,
        errorMessage: errorMessage,
      );
    }

    return InfrastructureFetchResult(
      cacheKey: cacheKey,
      payload: null,
      hasData: false,
      isFromCache: false,
      isError: true,
      errorKind: errorKind,
      statusCode: statusCode,
      errorMessage: errorMessage,
    );
  }

  InfrastructurePayload? _tryParsePayload(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      return InfrastructurePayload.tryFromJson(decoded);
    } on FormatException {
      return null;
    }
  }

  String _sanitizeBboxQuery(String bbox) {
    final safePattern = RegExp(
      r'^-?\d+(?:\.\d+)?,-?\d+(?:\.\d+)?,-?\d+(?:\.\d+)?,-?\d+(?:\.\d+)?$',
    );
    if (safePattern.hasMatch(bbox)) {
      return bbox;
    }
    return Uri.encodeQueryComponent(bbox);
  }
}
