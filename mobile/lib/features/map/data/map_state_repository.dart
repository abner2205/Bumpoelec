import 'dart:convert';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/network/map_http_client.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:flutter/foundation.dart' show immutable;

/// Resultado base de consultar el estado eléctrico del mapa.
sealed class MapStateResult {
  const MapStateResult();
}

/// Respuesta descartada por secuencia obsoleta o cancelación del canal.
final class MapStateStaleResult extends MapStateResult {
  const MapStateStaleResult();
}

/// Resultado procesado de `GET /api/v1/map/state` (fresco, offline o vacío).
@immutable
final class MapStateFetchResult extends MapStateResult {
  /// Crea un resultado con metadatos de frescura, fallback y diagnóstico seguro.
  const MapStateFetchResult({
    required this.requestedLevel,
    required this.cacheKey,
    required this.payload,
    required this.freshness,
    required this.hasData,
    required this.isOffline,
    this.isFallbackLayer = false,
    this.isStaleOver12h = false,
    this.notModified = false,
    this.errorKind,
    this.statusCode,
    this.errorMessage,
  });

  final MapLevel requestedLevel;
  final String cacheKey;
  final MapStatePayload? payload;
  final MapFreshnessInfo freshness;
  final bool hasData;
  final bool isOffline;
  final bool isFallbackLayer;
  final bool isStaleOver12h;
  final bool notModified;
  final MapHttpErrorKind? errorKind;
  final int? statusCode;
  final String? errorMessage;

  DateTime? get savedAt => freshness.savedAt;
  DateTime? get lastVerifiedAt => freshness.lastVerifiedAt;
}

/// Repositorio de estado eléctrico del mapa (`GET /api/v1/map/state`).
///
/// Gestiona claves de caché (omitiendo `bbox` en niveles administrativos),
/// revalidación `ETag`/`If-None-Match` (`304`) con reintento único ante caché
/// local ausente o corrupta, filtrado defensivo de `sin_datos` en H3 y
/// fallback offline con indicador de antigüedad (`> 12 h`).
class MapStateRepository {
  /// Crea un repositorio con dependencias inyectables para pruebas.
  MapStateRepository({
    required this._config,
    required this._httpClient,
    required this._cache,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final AppConfig _config;
  final MapHttpClient _httpClient;
  final LocalMapCache _cache;
  final DateTime Function() _clock;

  /// Construye la clave canónica de caché LRU para [level] y [formattedBbox].
  static String buildCacheKey({
    required MapLevel level,
    String? formattedBbox,
  }) {
    if (level.isAdministrative) {
      return level.apiValue;
    }
    final bbox = formattedBbox?.trim() ?? '';
    return '${level.apiValue}|$bbox';
  }

  /// Construye la URI de `GET /api/v1/map/state`, omitiendo `bbox` en niveles
  /// administrativos (RF-05.5).
  Uri buildRequestUri({
    required MapLevel level,
    String? formattedBbox,
  }) {
    final base = Uri.parse(_config.apiBaseUrl);
    final basePath = base.path.endsWith('/')
        ? base.path.substring(0, base.path.length - 1)
        : base.path;
    final encodedLevel = Uri.encodeQueryComponent(level.apiValue);
    final trimmedBbox = formattedBbox?.trim();
    final includeBbox =
        !level.isAdministrative && trimmedBbox != null && trimmedBbox.isNotEmpty;
    final query = includeBbox
        ? 'level=$encodedLevel&bbox=${_sanitizeBboxQuery(trimmedBbox)}'
        : 'level=$encodedLevel';

    return base.replace(
      path: '$basePath/api/v1/map/state',
      query: query,
    );
  }

  /// Consulta el estado para [level] (y [formattedBbox] solo en niveles H3).
  Future<MapStateResult> fetchState({
    required MapLevel level,
    String? formattedBbox,
    int? sequence,
  }) async {
    // Reservamos la secuencia de forma síncrona antes de cualquier `await`
    // para que `cancelPending()` invalide incluso llamadas aún leyendo caché.
    final seq = sequence ?? _httpClient.nextSequence(RequestChannel.mapState);
    final trimmedBbox = formattedBbox?.trim();
    if (!level.isAdministrative && (trimmedBbox == null || trimmedBbox.isEmpty)) {
      await _cache.ensureLoaded();
      if (!_httpClient.isLatest(RequestChannel.mapState, seq)) {
        return const MapStateStaleResult();
      }
      return _buildFallbackResult(
        requestedLevel: level,
        cacheKey: buildCacheKey(level: level, formattedBbox: trimmedBbox),
        errorKind: MapHttpErrorKind.httpError,
        errorMessage: 'Falta bbox válido para el nivel solicitado.',
      );
    }

    await _cache.ensureLoaded();
    if (!_httpClient.isLatest(RequestChannel.mapState, seq)) {
      return const MapStateStaleResult();
    }
    final cacheKey = buildCacheKey(level: level, formattedBbox: trimmedBbox);
    final uri = buildRequestUri(level: level, formattedBbox: trimmedBbox);

    final existingEntry = await _cache.get(cacheKey);
    if (!_httpClient.isLatest(RequestChannel.mapState, seq)) {
      return const MapStateStaleResult();
    }
    final existingPayload = existingEntry != null
        ? _tryParsePayload(existingEntry.payload, expectedLevel: level)
        : null;
    final ifNoneMatch =
        existingPayload != null ? existingEntry?.etag : null;

    final response = await _httpClient.get(
      uri: uri,
      channel: RequestChannel.mapState,
      sequence: seq,
      ifNoneMatch: ifNoneMatch,
    );

    final now = _clock().toUtc();

    switch (response) {
      case MapHttpStaleDiscarded():
        return const MapStateStaleResult();

      case MapHttpSuccess():
        return _handleSuccess(
          level: level,
          cacheKey: cacheKey,
          response: response,
          now: now,
        );

      case MapHttpNotModified():
        return _handleNotModified(
          level: level,
          cacheKey: cacheKey,
          uri: uri,
          sequence: seq,
          response: response,
          now: now,
          cachedEntry: existingEntry,
          cachedPayload: existingPayload,
          allowRetry: true,
        );

      case MapHttpFailure():
        if (response.errorKind == MapHttpErrorKind.cancelled) {
          return const MapStateStaleResult();
        }
        return _buildFallbackResult(
          requestedLevel: level,
          cacheKey: cacheKey,
          errorKind: response.errorKind,
          statusCode: response.statusCode,
          errorMessage: response.message,
        );
    }
  }

  /// Cancela cualquier solicitud en vuelo en el canal de estado del mapa.
  void cancelPending() {
    _httpClient.cancelChannel(RequestChannel.mapState);
  }

  Future<MapStateFetchResult> _handleSuccess({
    required MapLevel level,
    required String cacheKey,
    required MapHttpSuccess response,
    required DateTime now,
  }) async {
    final payload = _tryParsePayload(response.body, expectedLevel: level);
    if (payload == null) {
      return _buildFallbackResult(
        requestedLevel: level,
        cacheKey: cacheKey,
        errorKind: MapHttpErrorKind.httpError,
        statusCode: response.statusCode,
        errorMessage: 'Respuesta de estado del mapa inválida.',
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

    return MapStateFetchResult(
      requestedLevel: level,
      cacheKey: cacheKey,
      payload: payload,
      freshness: MapFreshnessInfo(
        isOffline: false,
        savedAt: now,
        lastVerifiedAt: now,
        maxAgeSeconds: response.maxAgeSeconds,
        serverGeneratedAt: payload.generadoAt,
      ),
      hasData: true,
      isOffline: false,
      isFallbackLayer: false,
      isStaleOver12h: false,
      notModified: false,
    );
  }

  Future<MapStateResult> _handleNotModified({
    required MapLevel level,
    required String cacheKey,
    required Uri uri,
    required int sequence,
    required MapHttpNotModified response,
    required DateTime now,
    required CachedMapEntry? cachedEntry,
    required MapStatePayload? cachedPayload,
    required bool allowRetry,
  }) async {
    if (cachedEntry != null && cachedPayload != null) {
      final updated = await _cache.markVerified(
        cacheKey,
        verifiedAt: now,
        maxAgeSeconds: response.maxAgeSeconds,
      );
      if (updated != null) {
        return MapStateFetchResult(
          requestedLevel: level,
          cacheKey: cacheKey,
          payload: cachedPayload,
          freshness: MapFreshnessInfo(
            isOffline: false,
            savedAt: updated.savedAt,
            lastVerifiedAt: updated.lastVerifiedAt,
            maxAgeSeconds: updated.maxAgeSeconds,
            serverGeneratedAt: cachedPayload.generadoAt,
          ),
          hasData: true,
          isOffline: false,
          isFallbackLayer: false,
          isStaleOver12h: false,
          notModified: true,
        );
      }
    }

    if (!allowRetry) {
      return _buildFallbackResult(
        requestedLevel: level,
        cacheKey: cacheKey,
        errorKind: MapHttpErrorKind.httpError,
        statusCode: 304,
        errorMessage: 'Caché local ausente o corrupta tras revalidación.',
      );
    }

    // Reintento único sin If-None-Match (RF-14.5).
    final retryResponse = await _httpClient.get(
      uri: uri,
      channel: RequestChannel.mapState,
      sequence: sequence,
    );
    final retryNow = _clock().toUtc();

    return switch (retryResponse) {
      MapHttpStaleDiscarded() => const MapStateStaleResult(),
      MapHttpSuccess() => _handleSuccess(
        level: level,
        cacheKey: cacheKey,
        response: retryResponse,
        now: retryNow,
      ),
      MapHttpNotModified() => _buildFallbackResult(
        requestedLevel: level,
        cacheKey: cacheKey,
        errorKind: MapHttpErrorKind.httpError,
        statusCode: 304,
        errorMessage: 'Caché local ausente tras reintento sin ETag.',
      ),
      MapHttpFailure() => retryResponse.errorKind == MapHttpErrorKind.cancelled
          ? const MapStateStaleResult()
          : _buildFallbackResult(
              requestedLevel: level,
              cacheKey: cacheKey,
              errorKind: retryResponse.errorKind,
              statusCode: retryResponse.statusCode,
              errorMessage: retryResponse.message,
            ),
    };
  }

  MapStateFetchResult _buildFallbackResult({
    required MapLevel requestedLevel,
    required String cacheKey,
    required MapHttpErrorKind errorKind,
    int? statusCode,
    required String errorMessage,
  }) {
    final now = _clock().toUtc();

    final exactEntry = _cache.getByKey(cacheKey);
    if (exactEntry != null) {
      final parsedExact = _tryParsePayload(
        exactEntry.payload,
        expectedLevel: requestedLevel,
      );
      if (parsedExact != null) {
        final freshness = MapFreshnessInfo(
          isOffline: true,
          savedAt: exactEntry.savedAt,
          lastVerifiedAt: exactEntry.lastVerifiedAt,
          maxAgeSeconds: exactEntry.maxAgeSeconds,
          serverGeneratedAt: parsedExact.generadoAt,
        );
        return MapStateFetchResult(
          requestedLevel: requestedLevel,
          cacheKey: cacheKey,
          payload: parsedExact,
          freshness: freshness,
          hasData: true,
          isOffline: true,
          isFallbackLayer: false,
          isStaleOver12h: freshness.isStaleOver(
            now,
            _config.offlineStaleWarningThreshold,
          ),
          errorKind: errorKind,
          statusCode: statusCode,
          errorMessage: errorMessage,
        );
      }
    }

    if (!requestedLevel.isAdministrative) {
      final fallbackEntry = _cache.findLatestMapStateEntry(
        predicate: (entry) {
          final level = MapLevel.tryParse(entry.key);
          return level != null && level.isAdministrative;
        },
      );
      if (fallbackEntry != null) {
        final fallbackLevel = MapLevel.tryParse(fallbackEntry.key);
        final parsedFallback = fallbackLevel != null
            ? _tryParsePayload(
                fallbackEntry.payload,
                expectedLevel: fallbackLevel,
              )
            : null;
        if (parsedFallback != null) {
          final freshness = MapFreshnessInfo(
            isOffline: true,
            savedAt: fallbackEntry.savedAt,
            lastVerifiedAt: fallbackEntry.lastVerifiedAt,
            maxAgeSeconds: fallbackEntry.maxAgeSeconds,
            serverGeneratedAt: parsedFallback.generadoAt,
          );
          return MapStateFetchResult(
            requestedLevel: requestedLevel,
            cacheKey: fallbackEntry.key,
            payload: parsedFallback,
            freshness: freshness,
            hasData: true,
            isOffline: true,
            isFallbackLayer: true,
            isStaleOver12h: freshness.isStaleOver(
              now,
              _config.offlineStaleWarningThreshold,
            ),
            errorKind: errorKind,
            statusCode: statusCode,
            errorMessage: errorMessage,
          );
        }
      }
    }

    return MapStateFetchResult(
      requestedLevel: requestedLevel,
      cacheKey: cacheKey,
      payload: null,
      freshness: const MapFreshnessInfo(isOffline: true),
      hasData: false,
      isOffline: true,
      isFallbackLayer: false,
      isStaleOver12h: false,
      errorKind: errorKind,
      statusCode: statusCode,
      errorMessage: errorMessage,
    );
  }

  MapStatePayload? _tryParsePayload(
    String rawJson, {
    required MapLevel expectedLevel,
  }) {
    try {
      final decoded = jsonDecode(rawJson);
      final payload = MapStatePayload.tryFromJson(decoded);
      if (payload == null || payload.level != expectedLevel) {
        return null;
      }
      return payload;
    } on FormatException {
      return null;
    }
  }

  String _sanitizeBboxQuery(String bbox) {
    final safePattern = RegExp(r'^-?\d+(?:\.\d+)?,-?\d+(?:\.\d+)?,-?\d+(?:\.\d+)?,-?\d+(?:\.\d+)?$');
    if (safePattern.hasMatch(bbox)) {
      return bbox;
    }
    return Uri.encodeQueryComponent(bbox);
  }
}
