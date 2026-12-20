import 'dart:convert';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/features/reports/domain/queue_policies.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_validation.dart';
import 'package:flutter/foundation.dart' show immutable, listEquals;

/// Snapshot inmutable del estado persistido de la cola offline y sus marcas de control.
@immutable
class OfflineQueueState {
  /// Crea un snapshot inmutable normalizando [retryUntil] a UTC.
  OfflineQueueState({
    List<QueuedReportItem> items = const [],
    DateTime? retryUntil,
    List<CooldownEntry> cooldowns = const [],
  }) : items = List<QueuedReportItem>.unmodifiable(items),
       retryUntil = retryUntil?.toUtc(),
       cooldowns = List<CooldownEntry>.unmodifiable(cooldowns);

  /// Snapshot vacío reutilizable.
  static final OfflineQueueState empty = OfflineQueueState();

  /// Reportes pendientes en cola (sin `lat`, `lng` ni `device_id`).
  final List<QueuedReportItem> items;

  /// Plazo global de espera impuesto por `429 RATE_LIMIT_EXCEEDED`, si aplica.
  final DateTime? retryUntil;

  /// Marcas locales de cooldown territorial (`pending` o `server`).
  final List<CooldownEntry> cooldowns;

  /// Devuelve una copia actualizando solo los campos indicados.
  OfflineQueueState copyWith({
    List<QueuedReportItem>? items,
    DateTime? retryUntil,
    bool clearRetryUntil = false,
    List<CooldownEntry>? cooldowns,
  }) {
    return OfflineQueueState(
      items: items ?? this.items,
      retryUntil: clearRetryUntil ? null : (retryUntil ?? this.retryUntil),
      cooldowns: cooldowns ?? this.cooldowns,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OfflineQueueState &&
          listEquals(items, other.items) &&
          retryUntil == other.retryUntil &&
          listEquals(cooldowns, other.cooldowns);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(items),
    retryUntil,
    Object.hashAll(cooldowns),
  );

  @override
  String toString() =>
      'OfflineQueueState(items: ${items.length}, '
      'hasRetryUntil: ${retryUntil != null}, cooldowns: ${cooldowns.length})';
}

/// Almacén persistido versionado para la cola offline, `retry_until` global y
/// cooldowns territoriales (`RF-01.3`, `RF-07.1–07.5`, `RF-08.2`, `RF-10.4`).
///
/// Garantiza:
/// - Esquema JSON versionado (`schemaVersion = 1`) sobre [KeyValueFileStore].
/// - **Privacidad estricta**: jamás escribe `lat`, `lng` ni `device_id`, y
///   rechaza/purga silenciosamente cualquier carga que contenga esas claves.
/// - Purga silenciosa ante JSON corrupto, versión incompatible, IDs duplicados
///   o error de lectura.
/// - Recuperación de ítems que hayan quedado persistidos en `sending` tras un
///   cierre abrupto (reiniciados a `waiting`).
/// - Degradación segura en memoria (`persistenceDegraded = true`) si falla la
///   escritura en disco.
class OfflineReportQueueStore {
  /// Crea el almacén reutilizando [store] o [PathProviderFileStore] en producción.
  OfflineReportQueueStore({KeyValueFileStore? store})
    : _store = store ?? PathProviderFileStore(fileName: defaultFileName);

  /// Versión del esquema JSON persistido en disco.
  static const int schemaVersion = 1;

  /// Nombre por defecto del archivo JSON en `getApplicationSupportDirectory()`.
  static const String defaultFileName = 'bumpoelec_report_queue_v1.json';

  static const Set<String> _forbiddenKeys = <String>{
    'lat',
    'lng',
    'device_id',
  };

  final KeyValueFileStore _store;

  OfflineQueueState _currentState = OfflineQueueState.empty;
  bool _persistenceDegraded = false;
  bool _lastLoadPurgedCorrupt = false;
  List<DiscardedQueueItem> _lastLoadDiscarded = const [];

  /// Último snapshot consistente mantenido en memoria durante la sesión.
  OfflineQueueState get currentState => _currentState;

  /// Indica si la última escritura o borrado falló y se trabaja en memoria.
  bool get persistenceDegraded => _persistenceDegraded;

  /// Indica si la última invocación a [load] purgó datos corruptos o inválidos.
  bool get lastLoadPurgedCorrupt => _lastLoadPurgedCorrupt;

  /// Ítems descartados por expiración o salto de reloj en la última carga.
  List<DiscardedQueueItem> get lastLoadDiscarded => _lastLoadDiscarded;

  /// Carga, valida estrictamente y normaliza el estado persistido.
  ///
  /// Purga silenciosamente ante corrupción, `schema_version` incompatible,
  /// presencia de claves prohibidas (`lat`, `lng`, `device_id`), IDs duplicados
  /// o errores de lectura.
  Future<OfflineQueueState> load({required DateTime nowUtc}) async {
    _lastLoadPurgedCorrupt = false;
    _lastLoadDiscarded = const [];

    final String? raw;
    try {
      raw = await _store.read();
    } on Exception {
      await _purgeCorruptStore();
      return OfflineQueueState.empty;
    }

    if (raw == null || raw.trim().isEmpty) {
      _currentState = OfflineQueueState.empty;
      return _currentState;
    }

    final OfflineQueueState? parsed = _tryDecodeState(raw);
    if (parsed == null) {
      await _purgeCorruptStore();
      return OfflineQueueState.empty;
    }

    final utcNow = nowUtc.toUtc();
    var mutated = false;

    // Recuperación tras cierre abrupto: ningún ítem puede quedar en `sending`.
    final recoveredItems = <QueuedReportItem>[];
    for (final item in parsed.items) {
      if (item.status == QueuedReportStatus.sending) {
        mutated = true;
        recoveredItems.add(
          item.copyWith(
            status: QueuedReportStatus.waiting,
            clearNextAttemptAt: true,
          ),
        );
        continue;
      }

      if (item.nextAttemptAt != null) {
        final clampedNext = clampNextAttemptAt(
          item.nextAttemptAt,
          nowUtc: utcNow,
        );
        if (clampedNext != item.nextAttemptAt) {
          mutated = true;
          recoveredItems.add(
            clampedNext == null
                ? item.copyWith(clearNextAttemptAt: true)
                : item.copyWith(nextAttemptAt: clampedNext),
          );
          continue;
        }
      }

      recoveredItems.add(item);
    }

    final fifoResult = enforceFifoLimit(recoveredItems, nowUtc: utcNow);
    _lastLoadDiscarded = fifoResult.discardedExpired;
    if (fifoResult.discardedExpired.isNotEmpty ||
        fifoResult.evictedFifo.isNotEmpty) {
      mutated = true;
    }

    final clampedRetryUntil = clampRetryUntil(
      parsed.retryUntil,
      nowUtc: utcNow,
    );
    if (clampedRetryUntil != parsed.retryUntil) {
      mutated = true;
    }

    final prunedCooldowns = pruneCooldowns(parsed.cooldowns, utcNow);
    if (!listEquals(prunedCooldowns, parsed.cooldowns)) {
      mutated = true;
    }

    final normalized = OfflineQueueState(
      items: fifoResult.remaining,
      retryUntil: clampedRetryUntil,
      cooldowns: prunedCooldowns,
    );

    _currentState = normalized;
    if (mutated) {
      await save(normalized);
    }
    return normalized;
  }

  /// Persiste [state] de forma atómica a través de [KeyValueFileStore.write].
  ///
  /// Jamás escribe `lat`, `lng` ni `device_id`. Si la escritura falla, no
  /// lanza excepción, conserva [state] en memoria y marca
  /// [persistenceDegraded] en `true`, retornando `false`.
  Future<bool> save(OfflineQueueState state) async {
    _currentState = state;
    final encoded = _encodeState(state);
    try {
      await _store.write(encoded);
      _persistenceDegraded = false;
      return true;
    } on Exception {
      _persistenceDegraded = true;
      return false;
    }
  }

  /// Limpia el estado en memoria y elimina el archivo persistido sin lanzar
  /// excepciones.
  Future<void> clearAll() async {
    _currentState = OfflineQueueState.empty;
    _lastLoadDiscarded = const [];
    try {
      await _store.clear();
    } on Exception {
      _persistenceDegraded = true;
    }
  }

  Future<void> _purgeCorruptStore() async {
    _lastLoadPurgedCorrupt = true;
    await clearAll();
  }

  String _encodeState(OfflineQueueState state) {
    final map = <String, Object?>{
      'schema_version': schemaVersion,
      if (state.retryUntil != null)
        'retry_until': state.retryUntil!.toUtc().toIso8601String(),
      'items': state.items.map(_encodeItem).toList(growable: false),
      'cooldowns': state.cooldowns
          .map(_encodeCooldown)
          .toList(growable: false),
    };
    return jsonEncode(map);
  }

  Map<String, Object?> _encodeItem(QueuedReportItem item) {
    return <String, Object?>{
      'id': item.id,
      'kind': item.kind.apiValue,
      if (item.h3Index != null) 'h3_index': item.h3Index!.trim().toLowerCase(),
      if (item.parroquiaId != null) 'parroquia_id': item.parroquiaId,
      if (item.parroquiaNombre != null)
        'parroquia_nombre': item.parroquiaNombre,
      if (item.sectorId != null) 'sector_id': item.sectorId,
      if (item.sectorNombre != null) 'sector_nombre': item.sectorNombre,
      if (item.horaDeclaradaIso != null)
        'hora_declarada': item.horaDeclaradaIso,
      if (item.franjaHabitual != null)
        'franja_habitual': item.franjaHabitual!.apiValue,
      if (item.tiempoEstimadoHoras != null)
        'tiempo_estimado_horas': item.tiempoEstimadoHoras,
      'saved_at': item.savedAt.toUtc().toIso8601String(),
      'retry_count': item.retryCount,
      if (item.nextAttemptAt != null)
        'next_attempt_at': item.nextAttemptAt!.toUtc().toIso8601String(),
      'status': item.status.storageValue,
      'cooldown_key': item.cooldownKey,
    };
  }

  Map<String, Object?> _encodeCooldown(CooldownEntry entry) {
    return <String, Object?>{
      'key': entry.key,
      'kind': entry.kind.apiValue,
      'cooldown_until': entry.cooldownUntil.toUtc().toIso8601String(),
      'source': entry.source.apiValue,
    };
  }

  OfflineQueueState? _tryDecodeState(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }

    if (decoded is! Map<String, Object?>) {
      return null;
    }
    if (_containsForbiddenKey(decoded)) {
      return null;
    }

    final version = decoded['schema_version'];
    if (version is! int || version != schemaVersion) {
      return null;
    }

    final retryUntilResult = _parseOptionalIsoUtc(decoded['retry_until']);
    if (!retryUntilResult.isValid) {
      return null;
    }

    final rawItems = decoded['items'];
    if (rawItems is! List<Object?>) {
      return null;
    }

    final rawCooldowns = decoded['cooldowns'];
    if (rawCooldowns is! List<Object?>) {
      return null;
    }

    final items = <QueuedReportItem>[];
    final seenIds = <String>{};
    for (final rawItem in rawItems) {
      final item = _tryDecodeItem(rawItem);
      if (item == null || !seenIds.add(item.id)) {
        return null;
      }
      items.add(item);
    }

    final cooldowns = <CooldownEntry>[];
    for (final rawCooldown in rawCooldowns) {
      final entry = _tryDecodeCooldown(rawCooldown);
      if (entry == null) {
        return null;
      }
      cooldowns.add(entry);
    }

    return OfflineQueueState(
      items: items,
      retryUntil: retryUntilResult.value,
      cooldowns: cooldowns,
    );
  }

  QueuedReportItem? _tryDecodeItem(Object? raw) {
    if (raw is! Map<String, Object?>) {
      return null;
    }
    if (_containsForbiddenKey(raw)) {
      return null;
    }

    final id = raw['id'];
    if (id is! String || id.trim().isEmpty) {
      return null;
    }

    final kind = ReportKind.tryParse(raw['kind']);
    if (kind == null) {
      return null;
    }

    final rawH3 = raw['h3_index'];
    String? h3Index;
    if (rawH3 != null) {
      if (rawH3 is! String || !isValidH3Res8Index(rawH3)) {
        return null;
      }
      h3Index = rawH3.trim().toLowerCase();
    }

    final rawParroquiaId = raw['parroquia_id'];
    int? parroquiaId;
    if (rawParroquiaId != null) {
      if (rawParroquiaId is! int || rawParroquiaId <= 0) {
        return null;
      }
      parroquiaId = rawParroquiaId;
    }

    final rawSectorId = raw['sector_id'];
    int? sectorId;
    if (rawSectorId != null) {
      if (rawSectorId is! int || rawSectorId <= 0) {
        return null;
      }
      sectorId = rawSectorId;
    }

    // Exclusividad estricta 1-de-3: exactamente una referencia agregada válida.
    // Registros schema_version = 1 de Spec 003 sin `sector_id` siguen siendo válidos.
    final presentCount =
        (h3Index != null ? 1 : 0) +
        (parroquiaId != null ? 1 : 0) +
        (sectorId != null ? 1 : 0);
    if (presentCount != 1) {
      return null;
    }

    final rawParroquiaNombre = raw['parroquia_nombre'];
    if (rawParroquiaNombre != null && rawParroquiaNombre is! String) {
      return null;
    }

    final rawSectorNombre = raw['sector_nombre'];
    if (rawSectorNombre != null && rawSectorNombre is! String) {
      return null;
    }

    final rawHoraDeclarada = raw['hora_declarada'];
    String? horaDeclaradaIso;
    if (rawHoraDeclarada != null) {
      if (rawHoraDeclarada is! String ||
          rawHoraDeclarada.trim().isEmpty ||
          DateTime.tryParse(rawHoraDeclarada.trim()) == null) {
        return null;
      }
      horaDeclaradaIso = rawHoraDeclarada.trim();
    }

    final rawFranja = raw['franja_habitual'];
    final franjaHabitual =
        rawFranja == null ? null : parseCanonicalFranja(rawFranja);
    if (rawFranja != null && franjaHabitual == null) {
      return null;
    }

    final rawEstimated = raw['tiempo_estimado_horas'];
    double? tiempoEstimadoHoras;
    if (rawEstimated != null) {
      if (rawEstimated is! num) {
        return null;
      }
      final parsedHours = validateEstimatedHoursValue(rawEstimated.toDouble());
      if (!parsedHours.isValid) {
        return null;
      }
      tiempoEstimadoHoras = parsedHours.value;
    }

    final savedAtResult = _parseRequiredIsoUtc(raw['saved_at']);
    if (savedAtResult == null) {
      return null;
    }

    final retryCount = raw['retry_count'];
    if (retryCount is! int || retryCount < 0) {
      return null;
    }

    final nextAttemptResult = _parseOptionalIsoUtc(raw['next_attempt_at']);
    if (!nextAttemptResult.isValid) {
      return null;
    }

    final status = QueuedReportStatus.tryParse(raw['status']);
    if (status == null) {
      return null;
    }

    final cooldownKey = raw['cooldown_key'];
    if (cooldownKey is! String || cooldownKey.trim().isEmpty) {
      return null;
    }

    return QueuedReportItem(
      id: id,
      kind: kind,
      h3Index: h3Index,
      parroquiaId: parroquiaId,
      parroquiaNombre: rawParroquiaNombre as String?,
      sectorId: sectorId,
      sectorNombre: rawSectorNombre as String?,
      horaDeclaradaIso: horaDeclaradaIso,
      franjaHabitual: franjaHabitual,
      tiempoEstimadoHoras: tiempoEstimadoHoras,
      savedAt: savedAtResult,
      retryCount: retryCount,
      nextAttemptAt: nextAttemptResult.value,
      status: status,
      cooldownKey: cooldownKey.trim().toLowerCase(),
    );
  }

  CooldownEntry? _tryDecodeCooldown(Object? raw) {
    if (raw is! Map<String, Object?>) {
      return null;
    }
    if (_containsForbiddenKey(raw)) {
      return null;
    }

    final key = raw['key'];
    if (key is! String || key.trim().isEmpty) {
      return null;
    }

    final kind = ReportKind.tryParse(raw['kind']);
    if (kind == null) {
      return null;
    }

    final cooldownUntil = _parseRequiredIsoUtc(raw['cooldown_until']);
    if (cooldownUntil == null) {
      return null;
    }

    final source = CooldownSource.tryParse(raw['source']);
    if (source == null) {
      return null;
    }

    return CooldownEntry(
      key: key.trim().toLowerCase(),
      kind: kind,
      cooldownUntil: cooldownUntil,
      source: source,
    );
  }

  bool _containsForbiddenKey(Map<String, Object?> map) {
    for (final key in map.keys) {
      if (_forbiddenKeys.contains(key.trim().toLowerCase())) {
        return true;
      }
    }
    return false;
  }

  _OptionalIsoResult _parseOptionalIsoUtc(Object? raw) {
    if (raw == null) {
      return const _OptionalIsoResult.valid(null);
    }
    final parsed = _parseRequiredIsoUtc(raw);
    if (parsed == null) {
      return const _OptionalIsoResult.invalid();
    }
    return _OptionalIsoResult.valid(parsed);
  }

  DateTime? _parseRequiredIsoUtc(Object? raw) {
    if (raw is! String) {
      return null;
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty || !hasExplicitIso8601Timezone(trimmed)) {
      return null;
    }
    return DateTime.tryParse(trimmed)?.toUtc();
  }
}

class _OptionalIsoResult {
  const _OptionalIsoResult.valid(this.value) : isValid = true;
  const _OptionalIsoResult.invalid() : value = null, isValid = false;

  final DateTime? value;
  final bool isValid;
}
