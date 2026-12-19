import 'dart:async';

import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/location/location_service.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeLocationPlatformAdapter implements LocationPlatformAdapter {
  _FakeLocationPlatformAdapter({
    this.serviceEnabled = true,
    this.permission = LocationPermission.whileInUse,
    this.permissionOnRequest,
    this.accuracyStatus = LocationAccuracyStatus.precise,
    this.positionToReturn = const GeoPoint(lat: 10.4806, lng: -66.9036),
    this.positionFutureOverride,
    this.positionError,
    this.serviceEnabledError,
    this.checkPermissionError,
    this.requestPermissionError,
    this.accuracyError,
    this.openLocationSettingsResult = true,
    this.openAppSettingsResult = true,
    this.settingsError,
  });

  bool serviceEnabled;
  LocationPermission permission;
  LocationPermission? permissionOnRequest;
  LocationAccuracyStatus accuracyStatus;
  GeoPoint positionToReturn;
  Future<GeoPoint>? positionFutureOverride;
  Object? positionError;
  Object? serviceEnabledError;
  Object? checkPermissionError;
  Object? requestPermissionError;
  Object? accuracyError;
  bool openLocationSettingsResult;
  bool openAppSettingsResult;
  Object? settingsError;

  int isServiceEnabledCalls = 0;
  int checkPermissionCalls = 0;
  int requestPermissionCalls = 0;
  int getLocationAccuracyCalls = 0;
  int getCurrentPositionCalls = 0;
  int openLocationSettingsCalls = 0;
  int openAppSettingsCalls = 0;
  Duration? lastTimeout;
  bool? lastIsApproximate;

  @override
  Future<bool> isLocationServiceEnabled() async {
    isServiceEnabledCalls++;
    if (serviceEnabledError != null) {
      throw serviceEnabledError!;
    }
    return serviceEnabled;
  }

  @override
  Future<LocationPermission> checkPermission() async {
    checkPermissionCalls++;
    if (checkPermissionError != null) {
      throw checkPermissionError!;
    }
    return permission;
  }

  @override
  Future<LocationPermission> requestPermission() async {
    requestPermissionCalls++;
    if (requestPermissionError != null) {
      throw requestPermissionError!;
    }
    permission = permissionOnRequest ?? permission;
    return permission;
  }

  @override
  Future<LocationAccuracyStatus> getLocationAccuracy() async {
    getLocationAccuracyCalls++;
    if (accuracyError != null) {
      throw accuracyError!;
    }
    return accuracyStatus;
  }

  @override
  Future<GeoPoint> getCurrentPosition({
    required Duration timeout,
    required bool isApproximate,
  }) async {
    getCurrentPositionCalls++;
    lastTimeout = timeout;
    lastIsApproximate = isApproximate;
    if (positionFutureOverride != null) {
      return positionFutureOverride!;
    }
    if (positionError != null) {
      throw positionError!;
    }
    return positionToReturn;
  }

  @override
  Future<bool> openLocationSettings() async {
    openLocationSettingsCalls++;
    if (settingsError != null) {
      throw settingsError!;
    }
    return openLocationSettingsResult;
  }

  @override
  Future<bool> openAppSettings() async {
    openAppSettingsCalls++;
    if (settingsError != null) {
      throw settingsError!;
    }
    return openAppSettingsResult;
  }
}

class _InMemoryLocationPreferenceStore implements LocationPreferenceStore {
  _InMemoryLocationPreferenceStore({bool initialDeclined = false})
    : _declined = initialDeclined;

  bool _declined;
  int readCalls = 0;
  int writeCalls = 0;
  final List<bool> writtenValues = <bool>[];

  @override
  Future<bool> isInitialPromptDeclined() async {
    readCalls++;
    return _declined;
  }

  @override
  Future<void> setInitialPromptDeclined(bool declined) async {
    writeCalls++;
    writtenValues.add(declined);
    _declined = declined;
  }
}

void main() {
  group('LocationOutcome', () {
    test('descarta punto cuando el estado no es success y no expone coords en toString', () {
      const success = LocationOutcome(
        status: LocationOutcomeStatus.success,
        point: GeoPoint(lat: 10.4806, lng: -66.9036),
        isApproximate: false,
      );
      const nonSuccess = LocationOutcome(
        status: LocationOutcomeStatus.permissionDenied,
        point: GeoPoint(lat: 10.4806, lng: -66.9036),
        isApproximate: true,
      );

      expect(success.point, const GeoPoint(lat: 10.4806, lng: -66.9036));
      expect(success.toString(), isNot(contains('10.4806')));
      expect(success.toString(), isNot(contains('-66.9036')));
      expect(nonSuccess.point, isNull);
    });
  });

  group('SharedPreferencesLocationStore', () {
    test('persiste únicamente el booleano location_initial_prompt_declined', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final store = SharedPreferencesLocationStore();

      expect(await store.isInitialPromptDeclined(), isFalse);

      await store.setInitialPromptDeclined(true);
      expect(await store.isInitialPromptDeclined(), isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getKeys(),
        equals(<String>{SharedPreferencesLocationStore.initialPromptDeclinedKey}),
      );
      expect(
        prefs.getBool(SharedPreferencesLocationStore.initialPromptDeclinedKey),
        isTrue,
      );
    });
  });

  group('DefaultLocationService - lectura puntual y precisión Android 12+', () {
    test('lectura puntual precisa exitosa usa timeout 8 s por defecto', () async {
      final platform = _FakeLocationPlatformAdapter(
        serviceEnabled: true,
        permission: LocationPermission.whileInUse,
        accuracyStatus: LocationAccuracyStatus.precise,
        positionToReturn: const GeoPoint(lat: 10.4806, lng: -66.9036),
      );
      final prefs = _InMemoryLocationPreferenceStore();
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: prefs,
      );

      final outcome = await service.requestCurrentLocation();

      expect(outcome.status, LocationOutcomeStatus.success);
      expect(outcome.point, const GeoPoint(lat: 10.4806, lng: -66.9036));
      expect(outcome.isApproximate, isFalse);
      expect(platform.getCurrentPositionCalls, 1);
      expect(platform.lastTimeout, AppConfig.defaultGpsTimeout);
      expect(platform.lastTimeout, const Duration(seconds: 8));
      expect(platform.lastIsApproximate, isFalse);
    });

    test('lectura puntual aproximada Android 12+ marca isApproximate = true', () async {
      final platform = _FakeLocationPlatformAdapter(
        serviceEnabled: true,
        permission: LocationPermission.whileInUse,
        accuracyStatus: LocationAccuracyStatus.reduced,
        positionToReturn: const GeoPoint(lat: 10.50, lng: -66.91),
      );
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );

      final outcome = await service.requestCurrentLocation();

      expect(outcome.status, LocationOutcomeStatus.success);
      expect(outcome.point, const GeoPoint(lat: 10.50, lng: -66.91));
      expect(outcome.isApproximate, isTrue);
      expect(platform.lastIsApproximate, isTrue);
    });

    test('si getLocationAccuracy falla, continúa con lectura puntual sin fallar', () async {
      final platform = _FakeLocationPlatformAdapter(
        serviceEnabled: true,
        permission: LocationPermission.whileInUse,
        accuracyError: UnsupportedError('no supported'),
        positionToReturn: const GeoPoint(lat: 10.48, lng: -66.90),
      );
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );

      final outcome = await service.requestCurrentLocation();

      expect(outcome.status, LocationOutcomeStatus.success);
      expect(outcome.isApproximate, isFalse);
    });
  });

  group('DefaultLocationService - timeout y errores de sensor/WGS84', () {
    test('TimeoutException del adaptador retorna LocationOutcomeStatus.timeout', () async {
      final platform = _FakeLocationPlatformAdapter(
        positionError: TimeoutException('GPS timeout'),
      );
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );

      final outcome = await service.requestCurrentLocation();

      expect(outcome.status, LocationOutcomeStatus.timeout);
      expect(outcome.point, isNull);
    });

    test('timeout interno corta lectura colgada sin superar el límite configurado', () async {
      final completer = Completer<GeoPoint>();
      final platform = _FakeLocationPlatformAdapter(
        positionFutureOverride: completer.future,
      );
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: _InMemoryLocationPreferenceStore(),
        timeout: const Duration(milliseconds: 25),
      );

      final outcome = await service.requestCurrentLocation();

      expect(outcome.status, LocationOutcomeStatus.timeout);
      expect(outcome.point, isNull);
      expect(platform.lastTimeout, const Duration(milliseconds: 25));
    });

    test('error de plataforma en lectura GPS retorna LocationOutcomeStatus.sensorError', () async {
      final platform = _FakeLocationPlatformAdapter(
        positionError: PlatformException(code: 'SENSOR_FAILURE'),
      );
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );

      final outcome = await service.requestCurrentLocation();

      expect(outcome.status, LocationOutcomeStatus.sensorError);
      expect(outcome.point, isNull);
    });

    test('errores inesperados al consultar servicio o permisos retornan sensorError', () async {
      final serviceErr = DefaultLocationService(
        platformAdapter: _FakeLocationPlatformAdapter(
          serviceEnabledError: PlatformException(code: 'SERVICE_ERR'),
        ),
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );
      expect(
        (await serviceErr.requestCurrentLocation()).status,
        LocationOutcomeStatus.sensorError,
      );

      final checkErr = DefaultLocationService(
        platformAdapter: _FakeLocationPlatformAdapter(
          checkPermissionError: PlatformException(code: 'PERM_ERR'),
        ),
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );
      expect(
        (await checkErr.requestInitialLocation()).status,
        LocationOutcomeStatus.sensorError,
      );

      final reqErr = DefaultLocationService(
        platformAdapter: _FakeLocationPlatformAdapter(
          permission: LocationPermission.denied,
          requestPermissionError: PlatformException(code: 'REQ_ERR'),
        ),
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );
      expect(
        (await reqErr.requestCurrentLocation()).status,
        LocationOutcomeStatus.sensorError,
      );
    });

    test('coordenadas no finitas o fuera de rango WGS84 retornan sensorError', () async {
      const invalidPoints = <GeoPoint>[
        GeoPoint(lat: double.nan, lng: -66.9),
        GeoPoint(lat: 10.5, lng: double.infinity),
        GeoPoint(lat: 91.0, lng: -66.9),
        GeoPoint(lat: -90.1, lng: -66.9),
        GeoPoint(lat: 10.5, lng: 180.1),
        GeoPoint(lat: 10.5, lng: -180.1),
      ];

      for (final badPoint in invalidPoints) {
        final platform = _FakeLocationPlatformAdapter(
          positionToReturn: badPoint,
        );
        final service = DefaultLocationService(
          platformAdapter: platform,
          preferenceStore: _InMemoryLocationPreferenceStore(),
        );

        final outcome = await service.requestCurrentLocation();

        expect(
          outcome.status,
          LocationOutcomeStatus.sensorError,
          reason: 'Debería rechazar $badPoint como sensorError',
        );
        expect(outcome.point, isNull);
      }
    });
  });

  group('DefaultLocationService - arranque inicial y privacidad (RF-11.3, RF-11.4, RF-13.2)', () {
    test('primer arranque con rechazo persiste solo declined = true y cero coordenadas', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final store = SharedPreferencesLocationStore();
      final platform = _FakeLocationPlatformAdapter(
        permission: LocationPermission.denied,
        permissionOnRequest: LocationPermission.denied,
      );
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: store,
      );

      final outcome = await service.requestInitialLocation();

      expect(outcome.status, LocationOutcomeStatus.permissionDenied);
      expect(outcome.point, isNull);
      expect(platform.requestPermissionCalls, 1);
      expect(platform.getCurrentPositionCalls, 0);
      expect(await service.hasDeclinedInitialPrompt(), isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getKeys(),
        equals(<String>{SharedPreferencesLocationStore.initialPromptDeclinedKey}),
      );
      expect(
        prefs.getBool(SharedPreferencesLocationStore.initialPromptDeclinedKey),
        isTrue,
      );
    });

    test('segundo arranque tras rechazo previo NO llama a requestPermission()', () async {
      final platform = _FakeLocationPlatformAdapter(
        permission: LocationPermission.denied,
      );
      final store = _InMemoryLocationPreferenceStore(initialDeclined: true);
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: store,
      );

      final outcome = await service.requestInitialLocation();

      expect(outcome.status, LocationOutcomeStatus.permissionDenied);
      expect(outcome.point, isNull);
      expect(platform.requestPermissionCalls, 0);
      expect(platform.getCurrentPositionCalls, 0);
      expect(store.writeCalls, 0);
    });

    test('segundo arranque con permiso ya concedido SÍ obtiene ubicación sin re-pedir permiso', () async {
      final platform = _FakeLocationPlatformAdapter(
        serviceEnabled: true,
        permission: LocationPermission.whileInUse,
        accuracyStatus: LocationAccuracyStatus.precise,
        positionToReturn: const GeoPoint(lat: 10.6427, lng: -71.6125),
      );
      final store = _InMemoryLocationPreferenceStore(initialDeclined: false);
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: store,
      );

      final outcome = await service.requestInitialLocation();

      expect(outcome.status, LocationOutcomeStatus.success);
      expect(outcome.point, const GeoPoint(lat: 10.6427, lng: -71.6125));
      expect(platform.requestPermissionCalls, 0);
      expect(platform.getCurrentPositionCalls, 1);
      expect(store.writeCalls, 0);
    });

    test('primer arranque donde usuario concede permiso obtiene ubicación y no marca declined', () async {
      final platform = _FakeLocationPlatformAdapter(
        serviceEnabled: true,
        permission: LocationPermission.denied,
        permissionOnRequest: LocationPermission.whileInUse,
        positionToReturn: const GeoPoint(lat: 10.1620, lng: -68.0077),
      );
      final store = _InMemoryLocationPreferenceStore(initialDeclined: false);
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: store,
      );

      final outcome = await service.requestInitialLocation();

      expect(outcome.status, LocationOutcomeStatus.success);
      expect(outcome.point, const GeoPoint(lat: 10.1620, lng: -68.0077));
      expect(platform.requestPermissionCalls, 1);
      expect(platform.getCurrentPositionCalls, 1);
      expect(await service.hasDeclinedInitialPrompt(), isFalse);
      expect(store.writeCalls, 0);
    });
  });

  group('DefaultLocationService - botón "Mi ubicación" (RF-12.1, RF-12.2)', () {
    test('distingue serviceDisabled de permissionDeniedForever y permissionDenied', () async {
      final gpsOffPlatform = _FakeLocationPlatformAdapter(
        serviceEnabled: false,
        permission: LocationPermission.whileInUse,
      );
      final gpsOffService = DefaultLocationService(
        platformAdapter: gpsOffPlatform,
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );
      final gpsOffOutcome = await gpsOffService.requestCurrentLocation();
      expect(gpsOffOutcome.status, LocationOutcomeStatus.serviceDisabled);
      expect(gpsOffPlatform.requestPermissionCalls, 0);
      expect(gpsOffPlatform.getCurrentPositionCalls, 0);

      final foreverPlatform = _FakeLocationPlatformAdapter(
        serviceEnabled: true,
        permission: LocationPermission.deniedForever,
      );
      final foreverService = DefaultLocationService(
        platformAdapter: foreverPlatform,
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );
      final foreverOutcome = await foreverService.requestCurrentLocation();
      expect(foreverOutcome.status, LocationOutcomeStatus.permissionDeniedForever);
      expect(foreverPlatform.requestPermissionCalls, 0);
      expect(foreverPlatform.getCurrentPositionCalls, 0);

      final deniedPlatform = _FakeLocationPlatformAdapter(
        serviceEnabled: true,
        permission: LocationPermission.denied,
        permissionOnRequest: LocationPermission.denied,
      );
      final deniedService = DefaultLocationService(
        platformAdapter: deniedPlatform,
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );
      final deniedOutcome = await deniedService.requestCurrentLocation();
      expect(deniedOutcome.status, LocationOutcomeStatus.permissionDenied);
      expect(deniedPlatform.requestPermissionCalls, 1);
      expect(deniedPlatform.getCurrentPositionCalls, 0);
    });

    test('si getCurrentPosition lanza LocationServiceDisabledException retorna serviceDisabled', () async {
      final platform = _FakeLocationPlatformAdapter(
        serviceEnabled: true,
        permission: LocationPermission.whileInUse,
        positionError: const LocationServiceDisabledException(),
      );
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );

      final outcome = await service.requestCurrentLocation();

      expect(outcome.status, LocationOutcomeStatus.serviceDisabled);
      expect(outcome.point, isNull);
    });

    test('si usuario concede permiso al pulsar "Mi ubicación" ejecuta lectura puntual', () async {
      final platform = _FakeLocationPlatformAdapter(
        serviceEnabled: true,
        permission: LocationPermission.denied,
        permissionOnRequest: LocationPermission.whileInUse,
        accuracyStatus: LocationAccuracyStatus.reduced,
        positionToReturn: const GeoPoint(lat: 8.5979, lng: -71.1449),
      );
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );

      final outcome = await service.requestCurrentLocation();

      expect(outcome.status, LocationOutcomeStatus.success);
      expect(outcome.point, const GeoPoint(lat: 8.5979, lng: -71.1449));
      expect(outcome.isApproximate, isTrue);
      expect(platform.requestPermissionCalls, 1);
      expect(platform.getCurrentPositionCalls, 1);
    });
  });

  group('DefaultLocationService - delegación a Ajustes', () {
    test('openLocationSettings y openAppSettings delegan al adaptador de plataforma', () async {
      final platform = _FakeLocationPlatformAdapter(
        openLocationSettingsResult: true,
        openAppSettingsResult: false,
      );
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );

      expect(await service.openLocationSettings(), isTrue);
      expect(await service.openAppSettings(), isFalse);
      expect(platform.openLocationSettingsCalls, 1);
      expect(platform.openAppSettingsCalls, 1);
    });

    test('retorna false de forma segura si abrir Ajustes lanza excepción', () async {
      final platform = _FakeLocationPlatformAdapter(
        settingsError: PlatformException(code: 'UNAVAILABLE'),
      );
      final service = DefaultLocationService(
        platformAdapter: platform,
        preferenceStore: _InMemoryLocationPreferenceStore(),
      );

      expect(await service.openLocationSettings(), isFalse);
      expect(await service.openAppSettings(), isFalse);
    });
  });
}
