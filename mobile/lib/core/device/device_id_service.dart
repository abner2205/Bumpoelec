import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// Abstracción de almacenamiento local para el identificador anónimo de dispositivo.
abstract class DeviceIdStore {
  /// Lee el identificador persistido o devuelve `null` si no existe.
  Future<String?> read();

  /// Persiste [value] en almacenamiento local.
  Future<void> write(String value);
}

/// Implementación productiva sobre [SharedPreferences] excluida de respaldo
/// mediante `android:allowBackup="false"` en AndroidManifest.
class SharedPreferencesDeviceIdStore implements DeviceIdStore {
  /// Crea el almacén usando la clave oficial [storageKey] por defecto.
  SharedPreferencesDeviceIdStore({
    Future<SharedPreferences> Function()? preferencesProvider,
    this.key = storageKey,
  }) : _preferencesProvider =
           preferencesProvider ?? SharedPreferences.getInstance;

  /// Clave de almacenamiento local para el `device_id` anónimo.
  static const String storageKey = 'bumpoelec_anonymous_device_id';

  final Future<SharedPreferences> Function() _preferencesProvider;
  final String key;

  @override
  Future<String?> read() async {
    final prefs = await _preferencesProvider();
    return prefs.getString(key);
  }

  @override
  Future<void> write(String value) async {
    final prefs = await _preferencesProvider();
    final saved = await prefs.setString(key, value);
    if (!saved) {
      throw StateError('No se pudo persistir el identificador local.');
    }
  }

  @override
  String toString() =>
      'SharedPreferencesDeviceIdStore(key: $key, [REDACTED])';
}

/// Implementación en memoria de [DeviceIdStore] para pruebas unitarias.
class InMemoryDeviceIdStore implements DeviceIdStore {
  /// Crea un almacén en memoria con un valor inicial opcional.
  InMemoryDeviceIdStore({String? initialValue}) : _value = initialValue;

  String? _value;

  @override
  Future<String?> read() async => _value;

  @override
  Future<void> write(String value) async {
    _value = value;
  }

  @override
  String toString() =>
      'InMemoryDeviceIdStore(hasValue: ${_value != null}, [REDACTED])';
}

/// Servicio encargado de generar, validar y persistir el `device_id` anónimo.
class DeviceIdService {
  /// Crea el servicio con un [store] inyectable y un generador [random] opcional.
  DeviceIdService({DeviceIdStore? store, this._random})
    : _store = store ?? SharedPreferencesDeviceIdStore();

  static const int minLength = 16;
  static const int maxLength = 128;
  static const int generatedLength = 32;
  static const String _safeAlphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-';

  final DeviceIdStore _store;
  final Random? _random;

  String? _cachedDeviceId;
  Future<String>? _inFlightResolution;
  bool _hadPersistenceWarning = false;

  /// Indica si la última escritura a disco falló y el ID vive solo en memoria.
  bool get hadPersistenceWarning => _hadPersistenceWarning;

  /// Verifica que [value] tenga entre 16 y 128 caracteres ASCII imprimibles sin espacios.
  static bool isValidDeviceId(String value) {
    if (value.length < minLength || value.length > maxLength) {
      return false;
    }
    for (final unit in value.codeUnits) {
      if (unit < 0x21 || unit > 0x7E) {
        return false;
      }
    }
    return true;
  }

  /// Genera un identificador anónimo aleatorio de 32 caracteres seguros `[A-Za-z0-9_-]`.
  static String generateAnonymousDeviceId({Random? random}) {
    final rng = random ?? Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < generatedLength; i++) {
      buffer.write(_safeAlphabet[rng.nextInt(_safeAlphabet.length)]);
    }
    return buffer.toString();
  }

  /// Obtiene el `device_id` persistido si es válido, o regenera y persiste uno nuevo.
  Future<String> getOrCreateDeviceId() {
    final cached = _cachedDeviceId;
    if (cached != null && isValidDeviceId(cached)) {
      return Future<String>.value(cached);
    }
    final existing = _inFlightResolution;
    if (existing != null) {
      return existing;
    }
    final resolution = _resolveDeviceId();
    _inFlightResolution = resolution;
    return resolution.whenComplete(() {
      if (identical(_inFlightResolution, resolution)) {
        _inFlightResolution = null;
      }
    });
  }

  Future<String> _resolveDeviceId() async {
    String? stored;
    try {
      stored = await _store.read();
    } catch (_) {
      stored = null;
    }

    if (stored != null && isValidDeviceId(stored)) {
      _cachedDeviceId = stored;
      _hadPersistenceWarning = false;
      return stored;
    }

    final generated = generateAnonymousDeviceId(random: _random);
    _cachedDeviceId = generated;
    try {
      await _store.write(generated);
      _hadPersistenceWarning = false;
    } catch (_) {
      // Si el almacenamiento falla (p. ej. disco lleno), conservamos en memoria
      // para la sesión y exponemos aviso discreto sin interrumpir el flujo.
      _hadPersistenceWarning = true;
    }
    return generated;
  }

  @override
  String toString() =>
      'DeviceIdService(initialized: ${_cachedDeviceId != null}, '
      'hadPersistenceWarning: $_hadPersistenceWarning, '
      'deviceId: [REDACTED])';
}
