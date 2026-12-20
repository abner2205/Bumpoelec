import 'dart:convert';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_models.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_ports.dart';

/// Almacén local versionado para el *entitlement* `remove_ads`.
///
/// Reutiliza [KeyValueFileStore] (`bumpoelec_entitlements_v1.json`) con purga
/// silenciosa ante corrupción o esquema incompatible, degradación segura en
/// memoria ante errores de disco y rechazo explícito de datos personales
/// (`lat`, `lng`, `device_id`).
class LocalEntitlementStore implements EntitlementStore {
  /// Crea el almacén usando [store] o [PathProviderFileStore] en producción.
  LocalEntitlementStore({KeyValueFileStore? store})
    : _store = store ?? PathProviderFileStore(fileName: defaultFileName);

  /// Versión del esquema JSON persistido en disco.
  static const int schemaVersion = 1;

  /// Nombre dedicado del archivo JSON aislado de otras cachés de la app.
  static const String defaultFileName = 'bumpoelec_entitlements_v1.json';

  static const Set<String> _forbiddenKeys = <String>{
    'lat',
    'lng',
    'device_id',
  };

  final KeyValueFileStore _store;

  EntitlementState _currentState = const EntitlementState();
  bool _persistenceDegraded = false;
  bool _lastLoadPurgedCorrupt = false;

  /// Último estado válido mantenido en memoria durante la sesión.
  EntitlementState get currentState => _currentState;

  /// Indica si la última escritura o limpieza falló y se opera en memoria.
  bool get persistenceDegraded => _persistenceDegraded;

  /// Indica si la última invocación a [load] purgó datos corruptos o inválidos.
  bool get lastLoadPurgedCorrupt => _lastLoadPurgedCorrupt;

  @override
  Future<EntitlementState> load() async {
    _lastLoadPurgedCorrupt = false;

    final String? raw;
    try {
      raw = await _store.read();
    } on Exception {
      await _purgeCorruptStore();
      return const EntitlementState();
    }

    if (raw == null || raw.trim().isEmpty) {
      _currentState = const EntitlementState();
      return _currentState;
    }

    final parsed = _tryDecode(raw);
    if (parsed == null) {
      await _purgeCorruptStore();
      return const EntitlementState();
    }

    _currentState = parsed;
    return _currentState;
  }

  @override
  Future<bool> save(EntitlementState state) async {
    final normalized = EntitlementState(
      removeAds: state.removeAds,
      pendingAcknowledge: state.pendingAcknowledge,
      pendingPurchaseId: state.pendingPurchaseId,
      updatedAt: state.updatedAt?.toUtc(),
    );
    _currentState = normalized;

    final encoded = jsonEncode(<String, Object?>{
      'schema_version': schemaVersion,
      'remove_ads': normalized.removeAds,
      'pending_acknowledge': normalized.pendingAcknowledge,
      'pending_purchase_id': normalized.pendingPurchaseId,
      'updated_at': normalized.updatedAt?.toIso8601String(),
    });

    try {
      await _store.write(encoded);
      _persistenceDegraded = false;
      return true;
    } on Exception {
      _persistenceDegraded = true;
      return false;
    }
  }

  @override
  Future<void> clear() async {
    _currentState = const EntitlementState();
    try {
      await _store.clear();
      _persistenceDegraded = false;
    } on Exception {
      _persistenceDegraded = true;
    }
  }

  EntitlementState? _tryDecode(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on Exception {
      return null;
    }

    if (decoded is! Map<String, Object?>) {
      return null;
    }

    for (final forbiddenKey in _forbiddenKeys) {
      if (decoded.containsKey(forbiddenKey)) {
        return null;
      }
    }

    final version = decoded['schema_version'];
    final removeAds = decoded['remove_ads'];
    final pendingAcknowledge = decoded['pending_acknowledge'];
    final pendingPurchaseId = decoded['pending_purchase_id'];
    final updatedAtRaw = decoded['updated_at'];

    if (version != schemaVersion ||
        removeAds is! bool ||
        pendingAcknowledge is! bool) {
      return null;
    }
    if (pendingPurchaseId != null && pendingPurchaseId is! String) {
      return null;
    }

    DateTime? updatedAt;
    if (updatedAtRaw != null) {
      if (updatedAtRaw is! String) {
        return null;
      }
      updatedAt = DateTime.tryParse(updatedAtRaw)?.toUtc();
      if (updatedAt == null) {
        return null;
      }
    }

    return EntitlementState(
      removeAds: removeAds,
      pendingAcknowledge: pendingAcknowledge,
      pendingPurchaseId: pendingPurchaseId as String?,
      updatedAt: updatedAt,
    );
  }

  Future<void> _purgeCorruptStore() async {
    _lastLoadPurgedCorrupt = true;
    _currentState = const EntitlementState();
    try {
      await _store.clear();
    } on Exception {
      // Purga silenciosa sin propagar errores de disco.
    }
  }
}
