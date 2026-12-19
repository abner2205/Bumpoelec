import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:path_provider/path_provider.dart';

/// Abstracción mínima de persistencia clave-valor en archivo para la caché local.
///
/// Permite usar `path_provider` en producción y [InMemoryFileStore] en pruebas
/// unitarias sin depender de plataforma nativa.
abstract interface class KeyValueFileStore {
  /// Lee el contenido serializado completo, o `null` si aún no existe.
  Future<String?> read();

  /// Persiste de forma íntegra el contenido [value].
  Future<void> write(String value);

  /// Elimina el contenido persistido si existe.
  Future<void> clear();
}

/// Implementación en disco sobre `getApplicationSupportDirectory()`.
class PathProviderFileStore implements KeyValueFileStore {
  /// Crea un almacén de archivo con nombre [fileName].
  PathProviderFileStore({this.fileName = defaultFileName});

  /// Nombre por defecto del archivo JSON versionado.
  static const String defaultFileName = 'bumpoelec_map_cache_v1.json';

  final String fileName;

  Future<File> _resolveFile() async {
    final directory = await getApplicationSupportDirectory();
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return File('${directory.path}${Platform.pathSeparator}$fileName');
  }

  @override
  Future<String?> read() async {
    final file = await _resolveFile();
    if (!await file.exists()) {
      return null;
    }
    return file.readAsString();
  }

  @override
  Future<void> write(String value) async {
    final target = await _resolveFile();
    final tmpFile = File('${target.path}.tmp');
    await tmpFile.writeAsString(value, flush: true);
    try {
      await tmpFile.rename(target.path);
    } on FileSystemException {
      // Respaldo seguro si el sistema de archivos rechaza rename sobre destino.
      await target.writeAsString(value, flush: true);
      if (await tmpFile.exists()) {
        await tmpFile.delete();
      }
    }
  }

  @override
  Future<void> clear() async {
    final target = await _resolveFile();
    final tmpFile = File('${target.path}.tmp');
    if (await target.exists()) {
      await target.delete();
    }
    if (await tmpFile.exists()) {
      await tmpFile.delete();
    }
  }
}

/// Almacén en memoria para pruebas unitarias deterministas sin E/S de disco.
class InMemoryFileStore implements KeyValueFileStore {
  /// Crea un almacén opcionalmente precargado con [initialContent].
  InMemoryFileStore({String? initialContent}) : _content = initialContent;

  String? _content;

  @override
  Future<String?> read() async => _content;

  @override
  Future<void> write(String value) async {
    _content = value;
  }

  @override
  Future<void> clear() async {
    _content = null;
  }
}

/// Entrada inmutable persistida dentro de [LocalMapCache].
class CachedMapEntry {
  /// Crea una entrada normalizando timestamps a UTC y calculando [sizeBytes].
  CachedMapEntry({
    required this.key,
    required this.etag,
    required this.payload,
    required DateTime savedAt,
    required DateTime lastVerifiedAt,
    this.maxAgeSeconds,
    int? sizeBytes,
  }) : savedAt = savedAt.toUtc(),
       lastVerifiedAt = lastVerifiedAt.toUtc(),
       sizeBytes = sizeBytes ??
           _measureEntryBytes(
             key: key,
             etag: etag,
             payload: payload,
             savedAt: savedAt.toUtc(),
             lastVerifiedAt: lastVerifiedAt.toUtc(),
             maxAgeSeconds: maxAgeSeconds,
           );

  final String key;
  final String? etag;
  final String payload;
  final DateTime savedAt;
  final DateTime lastVerifiedAt;
  final int? maxAgeSeconds;
  final int sizeBytes;

  /// Indica si la entrada pertenece al prefijo opcional de infraestructura.
  bool get isInfrastructure =>
      key.startsWith(LocalMapCache.infrastructureKeyPrefix);

  /// Devuelve una copia actualizando solo los campos indicados.
  CachedMapEntry copyWith({
    String? etag,
    String? payload,
    DateTime? savedAt,
    DateTime? lastVerifiedAt,
    int? maxAgeSeconds,
  }) {
    final nextEtag = etag ?? this.etag;
    final nextPayload = payload ?? this.payload;
    final nextSavedAt = (savedAt ?? this.savedAt).toUtc();
    final nextVerifiedAt = (lastVerifiedAt ?? this.lastVerifiedAt).toUtc();
    final nextMaxAge = maxAgeSeconds ?? this.maxAgeSeconds;
    return CachedMapEntry(
      key: key,
      etag: nextEtag,
      payload: nextPayload,
      savedAt: nextSavedAt,
      lastVerifiedAt: nextVerifiedAt,
      maxAgeSeconds: nextMaxAge,
    );
  }

  /// Serializa la entrada a un objeto JSON compatible con el esquema v1.
  Map<String, Object?> toJson() => <String, Object?>{
    'key': key,
    'etag': etag,
    'payload': payload,
    'savedAt': savedAt.toUtc().toIso8601String(),
    'lastVerifiedAt': lastVerifiedAt.toUtc().toIso8601String(),
    'maxAgeSeconds': maxAgeSeconds,
  };

  /// Valida y deserializa de forma estricta una entrada desde JSON.
  ///
  /// Retorna `null` si algún campo falta o no cumple el contrato de esquema.
  static CachedMapEntry? tryFromJson(Object? raw) {
    if (raw is! Map<String, Object?>) {
      return null;
    }

    final key = raw['key'];
    final etag = raw['etag'];
    final payload = raw['payload'];
    final savedAtRaw = raw['savedAt'];
    final verifiedAtRaw = raw['lastVerifiedAt'];
    final maxAgeRaw = raw['maxAgeSeconds'];

    if (key is! String || key.isEmpty) {
      return null;
    }
    if (etag != null && etag is! String) {
      return null;
    }
    if (payload is! String) {
      return null;
    }
    if (savedAtRaw is! String || verifiedAtRaw is! String) {
      return null;
    }
    final savedAt = DateTime.tryParse(savedAtRaw)?.toUtc();
    final lastVerifiedAt = DateTime.tryParse(verifiedAtRaw)?.toUtc();
    if (savedAt == null || lastVerifiedAt == null) {
      return null;
    }
    if (maxAgeRaw != null && (maxAgeRaw is! int || maxAgeRaw < 0)) {
      return null;
    }

    return CachedMapEntry(
      key: key,
      etag: etag as String?,
      payload: payload,
      savedAt: savedAt,
      lastVerifiedAt: lastVerifiedAt,
      maxAgeSeconds: maxAgeRaw as int?,
    );
  }

  static int _measureEntryBytes({
    required String key,
    required String? etag,
    required String payload,
    required DateTime savedAt,
    required DateTime lastVerifiedAt,
    required int? maxAgeSeconds,
  }) {
    final encoded = jsonEncode(<String, Object?>{
      'key': key,
      'etag': etag,
      'payload': payload,
      'savedAt': savedAt.toIso8601String(),
      'lastVerifiedAt': lastVerifiedAt.toIso8601String(),
      'maxAgeSeconds': maxAgeSeconds,
    });
    return utf8.encode(encoded).length;
  }
}

/// Caché local persistida con política LRU acotada y esquema versionado.
///
/// Limita las entradas de estado de mapa a [maxEntries] (`<= 20`) y el tamaño
/// total serializado (incluyendo infraestructura opcional bajo [infrastructureKeyPrefix])
/// a [maxTotalBytes] (`<= 5 MB`). Ante corrupción o versión incompatible se purga
/// silenciosamente sin lanzar excepciones.
class LocalMapCache {
  /// Crea una caché local sobre el [store] provisto.
  LocalMapCache({
    required this._store,
    this.maxEntries = AppConfig.defaultLocalCacheMaxEntries,
    this.maxTotalBytes = AppConfig.defaultLocalCacheMaxBytes,
    DateTime Function()? clock,
  }) : assert(maxEntries >= 0),
       assert(maxTotalBytes >= 0),
       _clock = clock ?? DateTime.now;

  /// Versión de esquema persistido en disco.
  static const int schemaVersion = 1;

  /// Prefijo que separa entradas opcionales de infraestructura dentro del mismo
  /// tope global de bytes.
  static const String infrastructureKeyPrefix = 'infra:';

  /// Construye una clave canónica para una entrada opcional de infraestructura.
  static String infrastructureKey(String rawKey) =>
      '$infrastructureKeyPrefix$rawKey';

  final KeyValueFileStore _store;
  final int maxEntries;
  final int maxTotalBytes;
  final DateTime Function() _clock;

  // Orden de inserción: primero = LRU (más antiguo), último = MRU (más reciente).
  final Map<String, CachedMapEntry> _entries = <String, CachedMapEntry>{};
  int _totalBytes = 0;
  int _mapStateEntryCount = 0;
  bool _loaded = false;
  Future<void>? _loadFuture;

  /// Suma de bytes UTF-8 de todas las entradas actualmente almacenadas.
  int get totalBytes => _totalBytes;

  /// Cantidad de entradas de estado de mapa (excluyendo infraestructura).
  int get mapStateEntryCount => _mapStateEntryCount;

  /// Cantidad total de entradas (estado de mapa + infraestructura).
  int get entryCount => _entries.length;

  /// Copia inmutable ordenada de menos reciente (LRU) a más reciente (MRU).
  List<CachedMapEntry> get entriesSnapshot =>
      List<CachedMapEntry>.unmodifiable(_entries.values);

  /// Asegura que la caché fue cargada y validada desde [KeyValueFileStore].
  Future<void> ensureLoaded() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _loadFuture ??= _loadFromStore();
  }

  /// Obtiene la entrada para [key], la promueve como MRU y persiste si el orden cambió.
  Future<CachedMapEntry?> get(String key) async {
    await ensureLoaded();
    final existing = _entries[key];
    if (existing == null) {
      return null;
    }
    final wasAlreadyMostRecent = _entries.keys.last == key;
    if (!wasAlreadyMostRecent) {
      _promoteToMostRecent(existing);
      await _persistSafely();
    }
    return existing;
  }

  /// Lectura en memoria sin E/S ni modificación del orden LRU.
  ///
  /// Útil tras [ensureLoaded] para consultas síncronas o fallback offline.
  CachedMapEntry? getByKey(String key) => _entries[key];

  /// Retorna la entrada de estado de mapa más reciente que cumpla [predicate],
  /// excluyendo entradas de infraestructura.
  CachedMapEntry? findLatestMapStateEntry({
    bool Function(CachedMapEntry entry)? predicate,
  }) {
    final values = _entries.values.toList(growable: false);
    for (var i = values.length - 1; i >= 0; i--) {
      final entry = values[i];
      if (entry.isInfrastructure) {
        continue;
      }
      if (predicate == null || predicate(entry)) {
        return entry;
      }
    }
    return null;
  }

  /// Inserta o actualiza una entrada aplicando desalojo LRU por conteo y bytes.
  ///
  /// Retorna `false` sin alterar la caché si la entrada individual supera
  /// [maxTotalBytes].
  Future<bool> put({
    required String key,
    String? etag,
    required String payload,
    DateTime? savedAt,
    DateTime? lastVerifiedAt,
    int? maxAgeSeconds,
  }) async {
    await ensureLoaded();
    if (key.isEmpty) {
      return false;
    }

    final nowUtc = _clock().toUtc();
    final resolvedSavedAt = (savedAt ?? nowUtc).toUtc();
    final resolvedVerifiedAt = (lastVerifiedAt ?? resolvedSavedAt).toUtc();
    final normalizedMaxAge =
        (maxAgeSeconds != null && maxAgeSeconds >= 0) ? maxAgeSeconds : null;

    final entry = CachedMapEntry(
      key: key,
      etag: etag,
      payload: payload,
      savedAt: resolvedSavedAt,
      lastVerifiedAt: resolvedVerifiedAt,
      maxAgeSeconds: normalizedMaxAge,
    );

    if (entry.sizeBytes > maxTotalBytes) {
      return false;
    }
    if (!entry.isInfrastructure && maxEntries == 0) {
      return false;
    }

    _removeInMemory(key);
    _insertInMemory(entry);
    _evictIfNeeded();
    await _persistSafely();
    return true;
  }

  /// Actualiza `lastVerifiedAt` (y `maxAgeSeconds` si se provee) tras recibir
  /// `304 Not Modified`, promueve la entrada como MRU y persiste en disco.
  Future<CachedMapEntry?> markVerified(
    String key, {
    required DateTime verifiedAt,
    int? maxAgeSeconds,
  }) async {
    await ensureLoaded();
    final existing = _entries[key];
    if (existing == null) {
      return null;
    }

    final updatedMaxAge = (maxAgeSeconds != null && maxAgeSeconds >= 0)
        ? maxAgeSeconds
        : existing.maxAgeSeconds;
    final updated = existing.copyWith(
      lastVerifiedAt: verifiedAt.toUtc(),
      maxAgeSeconds: updatedMaxAge,
    );

    if (updated.sizeBytes > maxTotalBytes) {
      return null;
    }

    _removeInMemory(key);
    _insertInMemory(updated);
    _evictIfNeeded();
    await _persistSafely();
    return updated;
  }

  /// Elimina una entrada puntual y persiste el cambio si existía.
  Future<void> remove(String key) async {
    await ensureLoaded();
    if (_removeInMemory(key)) {
      await _persistSafely();
    }
  }

  /// Purga completamente la caché en memoria y en el almacén persistido.
  Future<void> clearAll() async {
    _entries.clear();
    _totalBytes = 0;
    _mapStateEntryCount = 0;
    _loaded = true;
    _loadFuture = null;
    try {
      await _store.clear();
    } on FileSystemException {
      // Purga silenciosa ante errores de disco.
    }
  }

  Future<void> _loadFromStore() async {
    try {
      final raw = await _store.read();
      if (raw == null || raw.trim().isEmpty) {
        _loaded = true;
        return;
      }

      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) {
        await clearAll();
        return;
      }

      final version = decoded['schemaVersion'];
      final rawEntries = decoded['entries'];
      if (version != schemaVersion || rawEntries is! List<Object?>) {
        await clearAll();
        return;
      }

      final parsedEntries = <CachedMapEntry>[];
      final seenKeys = <String>{};
      for (final rawEntry in rawEntries) {
        final entry = CachedMapEntry.tryFromJson(rawEntry);
        if (entry == null || !seenKeys.add(entry.key)) {
          await clearAll();
          return;
        }
        parsedEntries.add(entry);
      }

      _entries.clear();
      _totalBytes = 0;
      _mapStateEntryCount = 0;
      for (final entry in parsedEntries) {
        if (entry.sizeBytes > maxTotalBytes) {
          continue;
        }
        if (!entry.isInfrastructure && maxEntries == 0) {
          continue;
        }
        _insertInMemory(entry);
      }

      final evicted = _evictIfNeeded();
      _loaded = true;
      if (evicted) {
        await _persistSafely();
      }
    } on Exception {
      await clearAll();
    }
  }

  void _insertInMemory(CachedMapEntry entry) {
    _entries[entry.key] = entry;
    _totalBytes += entry.sizeBytes;
    if (!entry.isInfrastructure) {
      _mapStateEntryCount++;
    }
  }

  bool _removeInMemory(String key) {
    final removed = _entries.remove(key);
    if (removed == null) {
      return false;
    }
    _totalBytes -= removed.sizeBytes;
    if (!removed.isInfrastructure) {
      _mapStateEntryCount--;
    }
    return true;
  }

  void _promoteToMostRecent(CachedMapEntry entry) {
    _entries.remove(entry.key);
    _entries[entry.key] = entry;
  }

  bool _evictIfNeeded() {
    var evicted = false;

    while (_mapStateEntryCount > maxEntries) {
      String? lruMapStateKey;
      for (final entry in _entries.values) {
        if (!entry.isInfrastructure) {
          lruMapStateKey = entry.key;
          break;
        }
      }
      if (lruMapStateKey == null) {
        break;
      }
      _removeInMemory(lruMapStateKey);
      evicted = true;
    }

    while (_totalBytes > maxTotalBytes && _entries.isNotEmpty) {
      final oldestKey = _entries.keys.first;
      _removeInMemory(oldestKey);
      evicted = true;
    }

    return evicted;
  }

  Future<void> _persistSafely() async {
    final serialized = jsonEncode(<String, Object?>{
      'schemaVersion': schemaVersion,
      'entries': _entries.values
          .map((entry) => entry.toJson())
          .toList(growable: false),
    });
    try {
      await _store.write(serialized);
    } on FileSystemException {
      // Mantiene operable la caché en memoria si el almacenamiento falla.
    }
  }
}
