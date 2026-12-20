import 'dart:convert';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart';
import 'package:flutter/foundation.dart' show immutable;

/// Categoría de entrada dentro de [SectorsLocalCache] con TTL diferenciado (`RF-05.1`).
enum SectorsCacheKind {
  catalog('catalog', SectorsLocalCache.catalogTtl),
  search('search', SectorsLocalCache.searchTtl);

  const SectorsCacheKind(this.storageValue, this.defaultTtl);

  final String storageValue;
  final Duration defaultTtl;

  static SectorsCacheKind? tryParse(Object? raw) {
    if (raw is! String) return null;
    for (final value in values) {
      if (value.storageValue == raw) return value;
    }
    return null;
  }
}

/// Entrada inmutable de respuesta HTTP almacenada dentro de [SectorsLocalCache].
@immutable
class SectorsCacheEntry {
  /// Crea una entrada normalizando [savedAt] a UTC y midiendo [sizeBytes].
  SectorsCacheEntry({
    required this.key,
    required this.kind,
    required this.payload,
    required DateTime savedAt,
    int? ttlSeconds,
    int? sizeBytes,
  }) : savedAt = savedAt.toUtc(),
       ttlSeconds = ttlSeconds ?? kind.defaultTtl.inSeconds,
       sizeBytes =
           sizeBytes ??
           _measureEntryBytes(
             key: key,
             kind: kind,
             payload: payload,
             savedAt: savedAt.toUtc(),
             ttlSeconds: ttlSeconds ?? kind.defaultTtl.inSeconds,
           );

  final String key;
  final SectorsCacheKind kind;
  final String payload;
  final DateTime savedAt;
  final int ttlSeconds;
  final int sizeBytes;

  /// Determina si la entrada ya venció respecto a [now] (`<= TTL` sigue vigente).
  ///
  /// Un salto hacia atrás del reloj (`now < savedAt`) se trata como vencido de
  /// forma segura.
  bool isExpiredAt(DateTime now) {
    final age = now.toUtc().difference(savedAt);
    return age.isNegative || age > Duration(seconds: ttlSeconds);
  }

  /// Antigüedad no negativa de la entrada respecto a [now].
  Duration ageAt(DateTime now) {
    final age = now.toUtc().difference(savedAt);
    return age.isNegative ? Duration.zero : age;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'key': key,
    'kind': kind.storageValue,
    'payload': payload,
    'saved_at': savedAt.toUtc().toIso8601String(),
    'ttl_seconds': ttlSeconds,
  };

  /// Valida y deserializa de forma estricta una entrada desde JSON.
  static SectorsCacheEntry? tryFromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    if (SectorsLocalCache._hasForbiddenTopLevelKeys(raw)) return null;

    final key = raw['key'];
    final kind = SectorsCacheKind.tryParse(raw['kind']);
    final payload = raw['payload'];
    final savedAtRaw = raw['saved_at'];
    final ttlSeconds = raw['ttl_seconds'];

    if (key is! String || key.isEmpty) return null;
    if (kind == null) return null;
    if (payload is! String || payload.isEmpty) return null;
    if (savedAtRaw is! String) return null;
    final savedAt = DateTime.tryParse(savedAtRaw)?.toUtc();
    if (savedAt == null) return null;
    if (ttlSeconds is! int || ttlSeconds <= 0) return null;

    return SectorsCacheEntry(
      key: key,
      kind: kind,
      payload: payload,
      savedAt: savedAt,
      ttlSeconds: ttlSeconds,
    );
  }

  static int _measureEntryBytes({
    required String key,
    required SectorsCacheKind kind,
    required String payload,
    required DateTime savedAt,
    required int ttlSeconds,
  }) {
    final encoded = jsonEncode(<String, Object?>{
      'key': key,
      'kind': kind.storageValue,
      'payload': payload,
      'saved_at': savedAt.toIso8601String(),
      'ttl_seconds': ttlSeconds,
    });
    return utf8.encode(encoded).length;
  }
}

/// Caché local dedicada para catálogos territoriales, búsquedas difusas y
/// recientes tipados, completamente aislada de [LocalMapCache] (`RF-05.1`,
/// `RF-05.3`, `RF-05.4`, `RNF-03`).
///
/// - Archivo dedicado: `bumpoelec_sectors_cache_v1.json`.
/// - Respuestas LRU: máximo `40` entradas y `1 MiB` (`1.048.576` bytes UTF-8).
/// - TTL diferenciados: `300 s` para catálogos y `120 s` para búsquedas.
/// - Recientes tipados separados del LRU: máximo `10` entradas deduplicadas.
/// - Rechazo estricto de claves privadas (`lat`, `lng`, `device_id`, `gps`,
///   `user_lat`, `user_lng`).
/// - Purga silenciosa ante corrupción o esquema incompatible y degradación
///   segura en memoria si falla la persistencia en disco.
class SectorsLocalCache {
  /// Crea el caché usando [store] o [PathProviderFileStore] dedicado.
  SectorsLocalCache({
    KeyValueFileStore? store,
    this.maxEntries = defaultMaxEntries,
    this.maxTotalBytes = defaultMaxTotalBytes,
    this.maxRecents = defaultMaxRecents,
    DateTime Function()? clock,
  }) : assert(maxEntries >= 0),
       assert(maxTotalBytes >= 0),
       assert(maxRecents >= 0),
       _store = store ?? PathProviderFileStore(fileName: defaultFileName),
       _clock = clock ?? DateTime.now;

  /// Versión del esquema JSON persistido en disco.
  static const int schemaVersion = 1;

  /// Nombre dedicado del archivo JSON aislado de `bumpoelec_map_cache_v1.json`.
  static const String defaultFileName = 'bumpoelec_sectors_cache_v1.json';

  /// Tope máximo de respuestas cacheadas por política LRU.
  static const int defaultMaxEntries = 40;

  /// Tope máximo de bytes UTF-8 (`1 MiB`) para respuestas cacheadas.
  static const int defaultMaxTotalBytes = 1048576;

  /// Tope exacto de recientes tipados en registro separado.
  static const int defaultMaxRecents = 10;

  /// TTL para catálogos territoriales (`estados`, `municipios`, `parroquias`, `sectores`).
  static const Duration catalogTtl = Duration(seconds: 300);

  /// TTL para resultados de búsqueda difusa.
  static const Duration searchTtl = Duration(seconds: 120);

  static const Set<String> _forbiddenTopLevelKeys = <String>{
    'lat',
    'lng',
    'device_id',
    'gps',
    'user_lat',
    'user_lng',
  };

  static const Set<String> _forbiddenDeepKeys = <String>{
    'device_id',
    'gps',
    'user_lat',
    'user_lng',
  };

  static String estadosKey() => 'catalog:estados';

  static String municipiosKey(int estadoId) => 'catalog:municipios:$estadoId';

  static String parroquiasKey(int municipioId) =>
      'catalog:parroquias:$municipioId';

  static String sectoresKey(int parroquiaId) => 'catalog:sectores:$parroquiaId';

  static String searchKey({
    required String normalizedQuery,
    required int page,
    required int limit,
  }) => 'search:${normalizedQuery.toLowerCase()}:$page:$limit';

  final KeyValueFileStore _store;
  final int maxEntries;
  final int maxTotalBytes;
  final int maxRecents;
  final DateTime Function() _clock;

  // Orden de inserción: primero = LRU (más antiguo), último = MRU (más reciente).
  final Map<String, SectorsCacheEntry> _entries = <String, SectorsCacheEntry>{};
  // Orden: índice 0 = más reciente, último = más antiguo.
  final List<RecentSearchEntry> _recents = <RecentSearchEntry>[];

  int _totalBytes = 0;
  bool _loaded = false;
  bool _persistenceDegraded = false;
  bool _lastLoadPurgedCorrupt = false;
  Future<void>? _loadFuture;

  /// Suma de bytes UTF-8 de todas las entradas de respuesta almacenadas.
  int get totalBytes => _totalBytes;

  /// Cantidad de entradas de respuesta actualmente en caché.
  int get entryCount => _entries.length;

  /// Indica si la última escritura o limpieza falló y se opera en memoria.
  bool get persistenceDegraded => _persistenceDegraded;

  /// Indica si la última carga inicial purgó datos corruptos o incompatibles.
  bool get lastLoadPurgedCorrupt => _lastLoadPurgedCorrupt;

  /// Asegura la carga y validación única desde [KeyValueFileStore].
  Future<void> ensureLoaded() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _loadFuture ??= _loadFromStore();
  }

  /// Obtiene la entrada para [key], la promueve como MRU y persiste si cambió
  /// el orden LRU.
  Future<SectorsCacheEntry?> get(String key) async {
    await ensureLoaded();
    final existing = _entries[key];
    if (existing == null) {
      return null;
    }
    final wasAlreadyMostRecent = _entries.keys.last == key;
    if (!wasAlreadyMostRecent) {
      _entries.remove(key);
      _entries[key] = existing;
      await _persistSafely();
    }
    return existing;
  }

  /// Lectura en memoria sin E/S ni alteración del orden LRU tras [ensureLoaded].
  SectorsCacheEntry? getByKey(String key) => _entries[key];

  /// Inserta o actualiza una entrada aplicando desalojo LRU por conteo y bytes.
  ///
  /// Retorna `false` sin alterar el caché si la entrada individual supera
  /// [maxTotalBytes] o si [maxEntries] es `0`.
  Future<bool> put({
    required String key,
    required SectorsCacheKind kind,
    required String payload,
    DateTime? savedAt,
    int? ttlSeconds,
  }) async {
    await ensureLoaded();
    if (key.isEmpty || payload.isEmpty || maxEntries == 0) {
      return false;
    }

    final resolvedTtl = ttlSeconds ?? kind.defaultTtl.inSeconds;
    if (resolvedTtl <= 0) {
      return false;
    }

    final entry = SectorsCacheEntry(
      key: key,
      kind: kind,
      payload: payload,
      savedAt: (savedAt ?? _clock()).toUtc(),
      ttlSeconds: resolvedTtl,
    );

    if (entry.sizeBytes > maxTotalBytes) {
      return false;
    }

    _removeInMemory(key);
    _insertInMemory(entry);
    _evictIfNeeded();
    await _persistSafely();
    return true;
  }

  /// Elimina una entrada puntual del caché LRU y persiste si existía.
  Future<void> remove(String key) async {
    await ensureLoaded();
    if (_removeInMemory(key)) {
      await _persistSafely();
    }
  }

  /// Devuelve una copia inmutable de los recientes ordenados del más reciente
  /// al más antiguo.
  Future<List<RecentSearchEntry>> getRecents() async {
    await ensureLoaded();
    return List<RecentSearchEntry>.unmodifiable(_recents);
  }

  /// Normaliza, deduplica (case-insensitive) y coloca una consulta al frente.
  ///
  /// Retorna `false` si tras normalizar tiene menos de `2` caracteres o si
  /// [maxRecents] es `0`.
  Future<bool> addRecentQuery(String rawQuery, {DateTime? usedAt}) async {
    await ensureLoaded();
    if (maxRecents == 0) {
      return false;
    }

    final normalized = normalizeSectorQuery(rawQuery);
    if (!normalized.canTriggerSearch) {
      return false;
    }

    final entry = RecentQueryEntry(
      query: normalized.query,
      usedAt: (usedAt ?? _clock()).toUtc(),
    );
    _upsertRecent(entry);
    await _persistSafely();
    return true;
  }

  /// Valida, deduplica por `(nivel, id)` y coloca una referencia territorial
  /// pública al frente del historial reciente.
  Future<bool> addRecentTerritory(RecentTerritoryEntry entry) async {
    await ensureLoaded();
    if (maxRecents == 0) {
      return false;
    }

    final trimmedName = entry.nombre.trim();
    if (entry.id <= 0 || trimmedName.isEmpty) {
      return false;
    }
    final centroide = entry.centroide;
    if (centroide != null && !centroide.isValidWgs84) {
      return false;
    }

    final normalized = RecentTerritoryEntry(
      nivel: entry.nivel,
      id: entry.id,
      nombre: trimmedName,
      tipoLugar: entry.tipoLugar?.trim().isEmpty == true
          ? null
          : entry.tipoLugar?.trim(),
      parroquiaId: entry.parroquiaId,
      parroquiaNombre: entry.parroquiaNombre,
      municipioId: entry.municipioId,
      municipioNombre: entry.municipioNombre,
      estadoId: entry.estadoId,
      estadoNombre: entry.estadoNombre,
      centroide: centroide,
      usedAt: entry.usedAt.toUtc(),
    );

    _upsertRecent(normalized);
    await _persistSafely();
    return true;
  }

  /// Elimina un reciente por índice y persiste el cambio.
  Future<bool> removeRecentAt(int index) async {
    await ensureLoaded();
    if (index < 0 || index >= _recents.length) {
      return false;
    }
    _recents.removeAt(index);
    await _persistSafely();
    return true;
  }

  /// Elimina un reciente por su clave de deduplicación y persiste el cambio.
  Future<bool> removeRecent(RecentSearchEntry entry) async {
    await ensureLoaded();
    final key = entry.deduplicationKey;
    final index = _recents.indexWhere((item) => item.deduplicationKey == key);
    if (index < 0) {
      return false;
    }
    _recents.removeAt(index);
    await _persistSafely();
    return true;
  }

  /// Limpia únicamente el historial de recientes conservando el caché LRU.
  Future<void> clearRecents() async {
    await ensureLoaded();
    if (_recents.isEmpty) {
      return;
    }
    _recents.clear();
    await _persistSafely();
  }

  /// Purga completamente tanto el caché LRU como los recientes.
  Future<void> clearAll() async {
    _entries.clear();
    _recents.clear();
    _totalBytes = 0;
    _loaded = true;
    _loadFuture = null;
    try {
      await _store.clear();
      _persistenceDegraded = false;
    } on Exception {
      _persistenceDegraded = true;
    }
  }

  Future<void> _loadFromStore() async {
    _lastLoadPurgedCorrupt = false;
    try {
      final raw = await _store.read();
      if (raw == null || raw.trim().isEmpty) {
        _loaded = true;
        return;
      }

      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) {
        await _purgeCorrupt();
        return;
      }
      if (_hasForbiddenTopLevelKeys(decoded)) {
        await _purgeCorrupt();
        return;
      }

      final version = decoded['schema_version'];
      final rawEntries = decoded['entries'];
      final rawRecents = decoded['recents'];
      if (version != schemaVersion ||
          rawEntries is! List<Object?> ||
          rawRecents is! List<Object?>) {
        await _purgeCorrupt();
        return;
      }

      final parsedEntries = <SectorsCacheEntry>[];
      final seenEntryKeys = <String>{};
      for (final rawEntry in rawEntries) {
        final entry = SectorsCacheEntry.tryFromJson(rawEntry);
        if (entry == null || !seenEntryKeys.add(entry.key)) {
          await _purgeCorrupt();
          return;
        }
        parsedEntries.add(entry);
      }

      var recentsSanitized = false;
      final parsedRecents = <RecentSearchEntry>[];
      final seenRecentKeys = <String>{};
      for (final rawRecent in rawRecents) {
        final recent = _tryDecodeRecent(rawRecent);
        if (recent == null) {
          recentsSanitized = true;
          continue;
        }
        if (!seenRecentKeys.add(recent.deduplicationKey)) {
          recentsSanitized = true;
          continue;
        }
        if (parsedRecents.length >= maxRecents) {
          recentsSanitized = true;
          break;
        }
        parsedRecents.add(recent);
      }

      _entries.clear();
      _totalBytes = 0;
      for (final entry in parsedEntries) {
        if (entry.sizeBytes > maxTotalBytes || maxEntries == 0) {
          recentsSanitized = true;
          continue;
        }
        _insertInMemory(entry);
      }

      _recents
        ..clear()
        ..addAll(parsedRecents);

      final evicted = _evictIfNeeded();
      _loaded = true;
      if (evicted || recentsSanitized) {
        await _persistSafely();
      }
    } on Exception {
      await _purgeCorrupt();
    }
  }

  Future<void> _purgeCorrupt() async {
    _lastLoadPurgedCorrupt = true;
    await clearAll();
  }

  void _upsertRecent(RecentSearchEntry entry) {
    final dedupKey = entry.deduplicationKey;
    _recents.removeWhere((item) => item.deduplicationKey == dedupKey);
    _recents.insert(0, entry);
    while (_recents.length > maxRecents) {
      _recents.removeLast();
    }
  }

  void _insertInMemory(SectorsCacheEntry entry) {
    _entries[entry.key] = entry;
    _totalBytes += entry.sizeBytes;
  }

  bool _removeInMemory(String key) {
    final removed = _entries.remove(key);
    if (removed == null) {
      return false;
    }
    _totalBytes -= removed.sizeBytes;
    return true;
  }

  bool _evictIfNeeded() {
    var evicted = false;
    while ((_entries.length > maxEntries || _totalBytes > maxTotalBytes) &&
        _entries.isNotEmpty) {
      final oldestKey = _entries.keys.first;
      _removeInMemory(oldestKey);
      evicted = true;
    }
    return evicted;
  }

  Future<void> _persistSafely() async {
    final serialized = jsonEncode(<String, Object?>{
      'schema_version': schemaVersion,
      'entries': _entries.values
          .map((entry) => entry.toJson())
          .toList(growable: false),
      'recents': _recents
          .map((recent) => recent.toJson())
          .toList(growable: false),
    });
    try {
      await _store.write(serialized);
      _persistenceDegraded = false;
    } on Exception {
      _persistenceDegraded = true;
    }
  }

  static RecentSearchEntry? _tryDecodeRecent(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    if (_hasForbiddenTopLevelKeys(raw) || _containsForbiddenDeepKeys(raw)) {
      return null;
    }
    return RecentSearchEntry.tryFromJson(raw);
  }

  static bool _hasForbiddenTopLevelKeys(Map<Object?, Object?> map) {
    for (final key in _forbiddenTopLevelKeys) {
      if (map.containsKey(key)) return true;
    }
    return false;
  }

  static bool _containsForbiddenDeepKeys(Object? node) {
    if (node is Map<Object?, Object?>) {
      for (final entry in node.entries) {
        final key = entry.key;
        if (key is String && _forbiddenDeepKeys.contains(key)) {
          return true;
        }
        if (_containsForbiddenDeepKeys(entry.value)) {
          return true;
        }
      }
    } else if (node is List<Object?>) {
      for (final item in node) {
        if (_containsForbiddenDeepKeys(item)) {
          return true;
        }
      }
    }
    return false;
  }
}
