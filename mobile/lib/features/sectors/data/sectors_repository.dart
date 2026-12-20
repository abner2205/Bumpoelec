import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/network/sectors_http_client.dart';
import 'package:bumpoelec_mobile/features/sectors/data/sectors_local_cache.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart';
import 'package:flutter/foundation.dart' show immutable;

/// Resultado tipado de una operación de lectura en [SectorsRepository].
sealed class SectorsRepoResult<T> {
  const SectorsRepoResult();
}

/// Lectura exitosa desde red, caché vigente o caché expirado en modo offline.
@immutable
final class SectorsRepoSuccess<T> extends SectorsRepoResult<T> {
  const SectorsRepoSuccess({
    required this.data,
    required this.isFromCache,
    required this.isStale,
    this.cachedAt,
    this.noticeMessage,
  });

  final T data;
  final bool isFromCache;
  final bool isStale;
  final DateTime? cachedAt;
  final String? noticeMessage;

  /// Alias semántico para indicar degradación offline con caché expirado.
  bool get isOffline => isStale;
}

/// Fallo controlado con mensaje seguro en español sin datos crudos del servidor.
@immutable
final class SectorsRepoFailure<T> extends SectorsRepoResult<T> {
  const SectorsRepoFailure({
    required this.message,
    this.errorKind,
    this.statusCode,
    this.isInvalidPayload = false,
    required this.canRetry,
  });

  final String message;
  final SectorsHttpErrorKind? errorKind;
  final int? statusCode;
  final bool isInvalidPayload;
  final bool canRetry;
}

/// Página de búsqueda junto al conteo bruto recibido antes de filtrar ítems
/// malformados, necesario para evaluar la condición de parada de `RF-03.2`.
@immutable
class SectorSearchPageResult {
  const SectorSearchPageResult({
    required this.page,
    required this.rawItemCount,
    required this.normalizedQuery,
  });

  final SectorSearchPage page;
  final int rawItemCount;
  final NormalizedSectorQuery normalizedQuery;
}

/// Estado inmutable acumulado de paginación de búsqueda (`RF-03.2`).
@immutable
class AccumulatedSearchResults {
  AccumulatedSearchResults({
    required List<SectorSearchItem> items,
    required this.accumulatedRawCount,
    required this.total,
    required this.lastPage,
    required this.hasMore,
  }) : items = List<SectorSearchItem>.unmodifiable(items);

  factory AccumulatedSearchResults.empty() => AccumulatedSearchResults(
    items: const <SectorSearchItem>[],
    accumulatedRawCount: 0,
    total: 0,
    lastPage: 0,
    hasMore: false,
  );

  final List<SectorSearchItem> items;
  final int accumulatedRawCount;
  final int total;
  final int lastPage;
  final bool hasMore;
}

/// Deduplica resultados de búsqueda por clave compuesta `(nivel, id)`
/// conservando la primera aparición recibida (`RF-03.2`).
List<SectorSearchItem> deduplicateSearchItems(
  Iterable<SectorSearchItem> items,
) {
  final seen = <String>{};
  final deduplicated = <SectorSearchItem>[];
  for (final item in items) {
    if (seen.add(item.deduplicationKey)) {
      deduplicated.add(item);
    }
  }
  return List<SectorSearchItem>.unmodifiable(deduplicated);
}

/// Condición estricta de parada de paginación (`RF-03.2`):
/// detiene cuando `pageItems.isEmpty || accumulatedRawCount >= total`.
bool shouldStopSearchPagination({
  required int pageRawItemCount,
  required int accumulatedRawCount,
  required int total,
}) {
  return pageRawItemCount == 0 || accumulatedRawCount >= total;
}

/// Acumula una página nueva sobre [previous], deduplicando por `(nivel, id)`
/// y evaluando la parada segura sobre el conteo bruto recibido (`RF-03.2`).
AccumulatedSearchResults mergeSearchPage({
  required AccumulatedSearchResults previous,
  required SectorSearchPage nextPage,
  int? rawPageItemCount,
}) {
  final effectiveRawCount = rawPageItemCount ?? nextPage.items.length;
  final safeRawCount = effectiveRawCount < 0 ? 0 : effectiveRawCount;
  final nextAccumulatedRawCount = previous.accumulatedRawCount + safeRawCount;
  final mergedItems = deduplicateSearchItems(<SectorSearchItem>[
    ...previous.items,
    ...nextPage.items,
  ]);
  final stop = shouldStopSearchPagination(
    pageRawItemCount: safeRawCount,
    accumulatedRawCount: nextAccumulatedRawCount,
    total: nextPage.total,
  );

  return AccumulatedSearchResults(
    items: mergedItems,
    accumulatedRawCount: nextAccumulatedRawCount,
    total: nextPage.total,
    lastPage: nextPage.page,
    hasMore: !stop,
  );
}

/// Construye el aviso discreto en español para datos servidos desde caché
/// expirado en modo sin conexión (`RF-05.2`).
String formatStaleCacheNotice(Duration age) {
  final safeAge = age.isNegative ? Duration.zero : age;
  if (safeAge.inSeconds < 60) {
    return 'Mostrando datos guardados sin conexión (hace menos de 1 min).';
  }
  if (safeAge.inMinutes < 60) {
    return 'Mostrando datos guardados sin conexión (hace ${safeAge.inMinutes} min).';
  }
  if (safeAge.inHours < 24) {
    return 'Mostrando datos guardados sin conexión (hace ${safeAge.inHours} h).';
  }
  return 'Mostrando datos guardados sin conexión (hace ${safeAge.inDays} d).';
}

/// Repositorio de territorios y búsqueda difusa que orquesta [SectorsLocalCache]
/// y [SectorsHttpClient] (`RF-03.2`, `RF-05.1`–`05.4`, `RF-08.1`–`08.2`).
class SectorsRepository {
  SectorsRepository({
    required this._httpClient,
    required this._localCache,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final SectorsHttpClient _httpClient;
  final SectorsLocalCache _localCache;
  final DateTime Function() _clock;

  /// Lista los estados oficiales preservando el orden del servidor.
  Future<SectorsRepoResult<List<TerritorialEstadoSummary>>> listEstados({
    bool forceRefresh = false,
  }) {
    return _fetchWithCache<List<TerritorialEstadoSummary>>(
      cacheKey: SectorsLocalCache.estadosKey(),
      cacheKind: SectorsCacheKind.catalog,
      forceRefresh: forceRefresh,
      request: _httpClient.listEstados,
      parser: (json) => tryParseCatalogItemsEnvelope(
        json,
        TerritorialEstadoSummary.tryFromJson,
      ),
    );
  }

  /// Lista los municipios de [estadoId] preservando el orden del servidor.
  Future<SectorsRepoResult<List<TerritorialMunicipioSummary>>> listMunicipios(
    int estadoId, {
    bool forceRefresh = false,
  }) {
    if (estadoId <= 0) {
      return Future<SectorsRepoResult<List<TerritorialMunicipioSummary>>>.value(
        _invalidRequestFailure(),
      );
    }
    return _fetchWithCache<List<TerritorialMunicipioSummary>>(
      cacheKey: SectorsLocalCache.municipiosKey(estadoId),
      cacheKind: SectorsCacheKind.catalog,
      forceRefresh: forceRefresh,
      request: () => _httpClient.listMunicipios(estadoId),
      parser: (json) => tryParseCatalogItemsEnvelope(
        json,
        TerritorialMunicipioSummary.tryFromJson,
      ),
    );
  }

  /// Lista las parroquias de [municipioId] preservando el orden del servidor.
  Future<SectorsRepoResult<List<TerritorialParroquiaSummary>>> listParroquias(
    int municipioId, {
    bool forceRefresh = false,
  }) {
    if (municipioId <= 0) {
      return Future<SectorsRepoResult<List<TerritorialParroquiaSummary>>>.value(
        _invalidRequestFailure(),
      );
    }
    return _fetchWithCache<List<TerritorialParroquiaSummary>>(
      cacheKey: SectorsLocalCache.parroquiasKey(municipioId),
      cacheKind: SectorsCacheKind.catalog,
      forceRefresh: forceRefresh,
      request: () => _httpClient.listParroquias(municipioId),
      parser: (json) => tryParseCatalogItemsEnvelope(
        json,
        TerritorialParroquiaSummary.tryFromJson,
      ),
    );
  }

  /// Lista los sectores de [parroquiaId] preservando el orden del servidor.
  Future<SectorsRepoResult<List<SectorItem>>> listSectores(
    int parroquiaId, {
    bool forceRefresh = false,
  }) {
    if (parroquiaId <= 0) {
      return Future<SectorsRepoResult<List<SectorItem>>>.value(
        _invalidRequestFailure(),
      );
    }
    return _fetchWithCache<List<SectorItem>>(
      cacheKey: SectorsLocalCache.sectoresKey(parroquiaId),
      cacheKind: SectorsCacheKind.catalog,
      forceRefresh: forceRefresh,
      request: () => _httpClient.listSectores(parroquiaId),
      parser: (json) =>
          tryParseCatalogItemsEnvelope(json, SectorItem.tryFromJson),
    );
  }

  /// Ejecuta búsqueda difusa paginada aplicando normalización, umbral `< 2`
  /// caracteres sin red, caché TTL (`120 s`), degradación offline y parseo
  /// defensivo por ítem (`RF-02.1`, `RF-02.2`, `RF-05.1`, `RF-05.2`, `RF-08.2`).
  Future<SectorsRepoResult<SectorSearchPageResult>> searchSectors({
    required String query,
    int page = 1,
    int limit = SectorsHttpClient.defaultSearchLimit,
    bool forceRefresh = false,
  }) {
    final normalized = normalizeSectorQuery(query);
    if (!normalized.canTriggerSearch) {
      final safeLimit =
          (limit >= 1 && limit <= SectorsHttpClient.maxSearchLimit)
          ? limit
          : SectorsHttpClient.defaultSearchLimit;
      return Future<SectorsRepoResult<SectorSearchPageResult>>.value(
        SectorsRepoSuccess<SectorSearchPageResult>(
          data: SectorSearchPageResult(
            page: SectorSearchPage(
              items: const <SectorSearchItem>[],
              page: 1,
              limit: safeLimit,
              total: 0,
            ),
            rawItemCount: 0,
            normalizedQuery: normalized,
          ),
          isFromCache: false,
          isStale: false,
        ),
      );
    }

    if (page < 1 || limit < 1 || limit > SectorsHttpClient.maxSearchLimit) {
      return Future<SectorsRepoResult<SectorSearchPageResult>>.value(
        _invalidRequestFailure(),
      );
    }

    final cacheKey = SectorsLocalCache.searchKey(
      normalizedQuery: normalized.query,
      page: page,
      limit: limit,
    );
    return _fetchWithCache<SectorSearchPageResult>(
      cacheKey: cacheKey,
      cacheKind: SectorsCacheKind.search,
      forceRefresh: forceRefresh,
      request: () => _httpClient.searchSectors(
        query: normalized.query,
        page: page,
        limit: limit,
      ),
      parser: (json) {
        final parsedPage = SectorSearchPage.tryFromJson(json);
        if (parsedPage == null) {
          return null;
        }
        final rawItems = json['items'];
        final rawItemCount = rawItems is List<Object?>
            ? rawItems.length
            : parsedPage.items.length;
        return SectorSearchPageResult(
          page: parsedPage,
          rawItemCount: rawItemCount,
          normalizedQuery: normalized,
        );
      },
    );
  }

  /// Devuelve el historial local reciente (máximo `10` entradas tipadas).
  Future<List<RecentSearchEntry>> getRecents() => _localCache.getRecents();

  /// Registra o promueve una consulta reciente normalizada.
  Future<bool> addRecentQuery(String rawQuery, {DateTime? usedAt}) =>
      _localCache.addRecentQuery(rawQuery, usedAt: usedAt);

  /// Registra o promueve una referencia territorial pública reciente.
  Future<bool> addRecentTerritory(RecentTerritoryEntry entry) =>
      _localCache.addRecentTerritory(entry);

  /// Elimina una entrada reciente por índice.
  Future<bool> removeRecentAt(int index) => _localCache.removeRecentAt(index);

  /// Elimina una entrada reciente por su clave de deduplicación.
  Future<bool> removeRecent(RecentSearchEntry entry) =>
      _localCache.removeRecent(entry);

  /// Limpia todo el historial reciente sin afectar el caché LRU de respuestas.
  Future<void> clearRecents() => _localCache.clearRecents();

  Future<SectorsRepoResult<T>> _fetchWithCache<T>({
    required String cacheKey,
    required SectorsCacheKind cacheKind,
    required bool forceRefresh,
    required Future<SectorsHttpResponse> Function() request,
    required T? Function(Map<Object?, Object?> json) parser,
  }) async {
    final now = _clock().toUtc();
    var cachedEntry = await _localCache.get(cacheKey);
    T? cachedData;

    if (cachedEntry != null) {
      cachedData = _tryParseCachedPayload(cachedEntry.payload, parser);
      if (cachedData == null) {
        await _localCache.remove(cacheKey);
        cachedEntry = null;
      } else if (!forceRefresh && !cachedEntry.isExpiredAt(now)) {
        return SectorsRepoSuccess<T>(
          data: cachedData,
          isFromCache: true,
          isStale: false,
          cachedAt: cachedEntry.savedAt,
        );
      }
    }

    final response = await request();
    switch (response) {
      case SectorsHttpSuccess(:final json):
        final parsed = parser(json);
        if (parsed == null) {
          return const SectorsRepoFailure(
            message: SectorErrorMessages.invalidPayload,
            isInvalidPayload: true,
            canRetry: true,
          );
        }
        await _localCache.put(
          key: cacheKey,
          kind: cacheKind,
          payload: jsonEncode(json),
          savedAt: _clock().toUtc(),
        );
        return SectorsRepoSuccess<T>(
          data: parsed,
          isFromCache: false,
          isStale: false,
        );
      case SectorsHttpInvalidPayload(:final message):
        return SectorsRepoFailure<T>(
          message: message,
          isInvalidPayload: true,
          canRetry: true,
        );
      case SectorsHttpFailure(:final errorKind, :final statusCode, :final message):
        if (cachedEntry != null &&
            cachedData != null &&
            _shouldFallbackToStaleCache(errorKind)) {
          return SectorsRepoSuccess<T>(
            data: cachedData,
            isFromCache: true,
            isStale: true,
            cachedAt: cachedEntry.savedAt,
            noticeMessage: formatStaleCacheNotice(cachedEntry.ageAt(now)),
          );
        }
        final canRetry =
            errorKind != SectorsHttpErrorKind.badRequest &&
            errorKind != SectorsHttpErrorKind.cancelled;
        return SectorsRepoFailure<T>(
          message: message,
          errorKind: errorKind,
          statusCode: statusCode,
          canRetry: canRetry,
        );
    }
  }

  T? _tryParseCachedPayload<T>(
    String payload,
    T? Function(Map<Object?, Object?> json) parser,
  ) {
    try {
      final decoded = jsonDecode(payload);
      if (decoded is! Map<Object?, Object?>) {
        return null;
      }
      return parser(decoded);
    } on FormatException {
      return null;
    }
  }

  bool _shouldFallbackToStaleCache(SectorsHttpErrorKind kind) {
    return switch (kind) {
      SectorsHttpErrorKind.timeout ||
      SectorsHttpErrorKind.network ||
      SectorsHttpErrorKind.requestTimeout ||
      SectorsHttpErrorKind.rateLimited ||
      SectorsHttpErrorKind.serverError => true,
      SectorsHttpErrorKind.badRequest ||
      SectorsHttpErrorKind.notFound ||
      SectorsHttpErrorKind.clientError ||
      SectorsHttpErrorKind.cancelled => false,
    };
  }

  SectorsRepoFailure<T> _invalidRequestFailure<T>() {
    return const SectorsRepoFailure(
      message: SectorErrorMessages.badRequest,
      errorKind: SectorsHttpErrorKind.badRequest,
      statusCode: HttpStatus.badRequest,
      canRetry: false,
    );
  }
}
