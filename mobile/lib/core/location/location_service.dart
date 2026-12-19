import 'dart:async';

import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:flutter/foundation.dart' show immutable;
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Resultado tipado de una lectura puntual de ubicación o verificación de permiso.
enum LocationOutcomeStatus {
  success,
  serviceDisabled,
  permissionDenied,
  permissionDeniedForever,
  timeout,
  sensorError,
}

/// Resultado inmutable y efímero en memoria de una consulta puntual de ubicación.
///
/// Cumple RF-13.2: nunca expone coordenadas exactas en `toString()` ni las
/// conserva cuando `status != LocationOutcomeStatus.success`.
@immutable
class LocationOutcome {
  const LocationOutcome({
    required this.status,
    GeoPoint? point,
    this.isApproximate = false,
  }) : point = status == LocationOutcomeStatus.success ? point : null;

  const LocationOutcome.success({
    required GeoPoint this.point,
    this.isApproximate = false,
  }) : status = LocationOutcomeStatus.success;

  const LocationOutcome.failure(this.status)
    : assert(status != LocationOutcomeStatus.success),
      point = null,
      isApproximate = false;

  final LocationOutcomeStatus status;
  final GeoPoint? point;
  final bool isApproximate;

  bool get isSuccess => status == LocationOutcomeStatus.success && point != null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocationOutcome &&
          status == other.status &&
          point == other.point &&
          isApproximate == other.isApproximate;

  @override
  int get hashCode => Object.hash(status, point, isApproximate);

  @override
  String toString() =>
      'LocationOutcome(status: ${status.name}, isApproximate: $isApproximate)';
}

/// Contrato de servicio de geolocalización puntual (*one-shot*) y privacidad estricta.
abstract class LocationService {
  Future<bool> hasDeclinedInitialPrompt();

  Future<LocationOutcome> requestInitialLocation();

  Future<LocationOutcome> requestCurrentLocation();

  Future<bool> openLocationSettings();

  Future<bool> openAppSettings();
}

/// Adaptador de plataforma para aislar `geolocator` y permitir pruebas sin canal nativo.
abstract class LocationPlatformAdapter {
  Future<bool> isLocationServiceEnabled();

  Future<LocationPermission> checkPermission();

  Future<LocationPermission> requestPermission();

  Future<LocationAccuracyStatus> getLocationAccuracy();

  Future<GeoPoint> getCurrentPosition({
    required Duration timeout,
    required bool isApproximate,
  });

  Future<bool> openLocationSettings();

  Future<bool> openAppSettings();
}

/// Implementación productiva sobre `package:geolocator` sin suscripciones en segundo plano.
class GeolocatorPlatformAdapter implements LocationPlatformAdapter {
  const GeolocatorPlatformAdapter();

  @override
  Future<bool> isLocationServiceEnabled() {
    return Geolocator.isLocationServiceEnabled();
  }

  @override
  Future<LocationPermission> checkPermission() {
    return Geolocator.checkPermission();
  }

  @override
  Future<LocationPermission> requestPermission() {
    return Geolocator.requestPermission();
  }

  @override
  Future<LocationAccuracyStatus> getLocationAccuracy() {
    return Geolocator.getLocationAccuracy();
  }

  @override
  Future<GeoPoint> getCurrentPosition({
    required Duration timeout,
    required bool isApproximate,
  }) async {
    final settings = LocationSettings(
      accuracy: isApproximate ? LocationAccuracy.medium : LocationAccuracy.high,
      timeLimit: timeout,
    );
    final position = await Geolocator.getCurrentPosition(
      locationSettings: settings,
    );
    return GeoPoint(lat: position.latitude, lng: position.longitude);
  }

  @override
  Future<bool> openLocationSettings() {
    return Geolocator.openLocationSettings();
  }

  @override
  Future<bool> openAppSettings() {
    return Geolocator.openAppSettings();
  }
}

/// Almacén mínimo que persiste exclusivamente la bandera booleana de rechazo inicial.
abstract class LocationPreferenceStore {
  Future<bool> isInitialPromptDeclined();

  Future<void> setInitialPromptDeclined(bool declined);
}

/// Implementación en `SharedPreferences` que guarda únicamente un booleano.
class SharedPreferencesLocationStore implements LocationPreferenceStore {
  SharedPreferencesLocationStore({
    Future<SharedPreferences> Function()? preferencesProvider,
  }) : _preferencesProvider =
           preferencesProvider ?? SharedPreferences.getInstance;

  static const String initialPromptDeclinedKey =
      'location_initial_prompt_declined';

  final Future<SharedPreferences> Function() _preferencesProvider;

  @override
  Future<bool> isInitialPromptDeclined() async {
    final prefs = await _preferencesProvider();
    return prefs.getBool(initialPromptDeclinedKey) ?? false;
  }

  @override
  Future<void> setInitialPromptDeclined(bool declined) async {
    final prefs = await _preferencesProvider();
    await prefs.setBool(initialPromptDeclinedKey, declined);
  }
}

/// Implementación por defecto de [LocationService].
///
/// - Ejecuta únicamente lecturas puntuales (*one-shot*) con timeout de `8 s`.
/// - Compatible con ubicación aproximada (`ACCESS_COARSE_LOCATION`) y precisa
///   (`ACCESS_FINE_LOCATION`) en Android 12+.
/// - Nunca crea suscripciones continuas ni solicita permiso en segundo plano.
/// - Jamás persiste ni registra coordenadas GPS.
class DefaultLocationService implements LocationService {
  DefaultLocationService({
    LocationPlatformAdapter? platformAdapter,
    LocationPreferenceStore? preferenceStore,
    this.timeout = AppConfig.defaultGpsTimeout,
  }) : _platform = platformAdapter ?? const GeolocatorPlatformAdapter(),
       _preferenceStore =
           preferenceStore ?? SharedPreferencesLocationStore();

  final LocationPlatformAdapter _platform;
  final LocationPreferenceStore _preferenceStore;
  final Duration timeout;

  @override
  Future<bool> hasDeclinedInitialPrompt() async {
    try {
      return await _preferenceStore.isInitialPromptDeclined();
    } on Object {
      return false;
    }
  }

  @override
  Future<LocationOutcome> requestInitialLocation() async {
    try {
      final currentPermission = await _platform.checkPermission();

      if (_isGranted(currentPermission)) {
        return await _readIfServiceEnabled();
      }

      if (currentPermission == LocationPermission.deniedForever) {
        return const LocationOutcome.failure(
          LocationOutcomeStatus.permissionDeniedForever,
        );
      }

      if (await hasDeclinedInitialPrompt()) {
        return const LocationOutcome.failure(
          LocationOutcomeStatus.permissionDenied,
        );
      }

      final requestedPermission = await _platform.requestPermission();
      if (_isGranted(requestedPermission)) {
        return await _readIfServiceEnabled();
      }

      await _saveInitialPromptDeclined();
      if (requestedPermission == LocationPermission.deniedForever) {
        return const LocationOutcome.failure(
          LocationOutcomeStatus.permissionDeniedForever,
        );
      }
      return const LocationOutcome.failure(
        LocationOutcomeStatus.permissionDenied,
      );
    } on LocationServiceDisabledException {
      return const LocationOutcome.failure(
        LocationOutcomeStatus.serviceDisabled,
      );
    } on PermissionDeniedException {
      return const LocationOutcome.failure(
        LocationOutcomeStatus.permissionDenied,
      );
    } on Object {
      return const LocationOutcome.failure(LocationOutcomeStatus.sensorError);
    }
  }

  @override
  Future<LocationOutcome> requestCurrentLocation() async {
    try {
      final serviceEnabled = await _platform.isLocationServiceEnabled();
      if (!serviceEnabled) {
        return const LocationOutcome.failure(
          LocationOutcomeStatus.serviceDisabled,
        );
      }

      var permission = await _platform.checkPermission();
      if (permission == LocationPermission.deniedForever) {
        return const LocationOutcome.failure(
          LocationOutcomeStatus.permissionDeniedForever,
        );
      }

      if (!_isGranted(permission)) {
        permission = await _platform.requestPermission();
        if (permission == LocationPermission.deniedForever) {
          return const LocationOutcome.failure(
            LocationOutcomeStatus.permissionDeniedForever,
          );
        }
        if (!_isGranted(permission)) {
          return const LocationOutcome.failure(
            LocationOutcomeStatus.permissionDenied,
          );
        }
      }

      return await _readOneShotPosition();
    } on LocationServiceDisabledException {
      return const LocationOutcome.failure(
        LocationOutcomeStatus.serviceDisabled,
      );
    } on PermissionDeniedException {
      return const LocationOutcome.failure(
        LocationOutcomeStatus.permissionDenied,
      );
    } on Object {
      return const LocationOutcome.failure(LocationOutcomeStatus.sensorError);
    }
  }

  @override
  Future<bool> openLocationSettings() async {
    try {
      return await _platform.openLocationSettings();
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> openAppSettings() async {
    try {
      return await _platform.openAppSettings();
    } on Object {
      return false;
    }
  }

  Future<LocationOutcome> _readIfServiceEnabled() async {
    final serviceEnabled = await _platform.isLocationServiceEnabled();
    if (!serviceEnabled) {
      return const LocationOutcome.failure(
        LocationOutcomeStatus.serviceDisabled,
      );
    }
    return await _readOneShotPosition();
  }

  Future<LocationOutcome> _readOneShotPosition() async {
    var isApproximate = false;
    try {
      final accuracyStatus = await _platform.getLocationAccuracy();
      isApproximate = accuracyStatus == LocationAccuracyStatus.reduced;
    } on Object {
      isApproximate = false;
    }

    try {
      final point = await _platform
          .getCurrentPosition(timeout: timeout, isApproximate: isApproximate)
          .timeout(timeout);
      if (!point.isValidWgs84) {
        return const LocationOutcome.failure(
          LocationOutcomeStatus.sensorError,
        );
      }
      return LocationOutcome.success(
        point: point,
        isApproximate: isApproximate,
      );
    } on TimeoutException {
      return const LocationOutcome.failure(LocationOutcomeStatus.timeout);
    } on LocationServiceDisabledException {
      return const LocationOutcome.failure(
        LocationOutcomeStatus.serviceDisabled,
      );
    } on PermissionDeniedException {
      try {
        final current = await _platform.checkPermission();
        if (current == LocationPermission.deniedForever) {
          return const LocationOutcome.failure(
            LocationOutcomeStatus.permissionDeniedForever,
          );
        }
      } on Object {
        // Ignora fallo secundario al consultar estado de permiso.
      }
      return const LocationOutcome.failure(
        LocationOutcomeStatus.permissionDenied,
      );
    } on Object {
      return const LocationOutcome.failure(LocationOutcomeStatus.sensorError);
    }
  }

  Future<void> _saveInitialPromptDeclined() async {
    try {
      await _preferenceStore.setInitialPromptDeclined(true);
    } on Object {
      // No bloquea ni interrumpe la experiencia si falla el almacenamiento local.
    }
  }

  static bool _isGranted(LocationPermission permission) {
    return permission == LocationPermission.whileInUse ||
        permission == LocationPermission.always;
  }
}
