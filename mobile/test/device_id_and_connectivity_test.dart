import 'dart:async';

import 'package:bumpoelec_mobile/core/device/device_id_service.dart';
import 'package:bumpoelec_mobile/core/network/connectivity_monitor.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FailingReadDeviceIdStore implements DeviceIdStore {
  String? writtenValue;

  @override
  Future<String?> read() async {
    throw StateError('Lectura corrupta');
  }

  @override
  Future<void> write(String value) async {
    writtenValue = value;
  }
}

class _FailingWriteDeviceIdStore implements DeviceIdStore {
  int writeAttempts = 0;

  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String value) async {
    writeAttempts++;
    throw StateError('Almacenamiento lleno');
  }
}

class _FakeConnectivity implements Connectivity {
  _FakeConnectivity({required List<ConnectivityResult> initialResults})
    : _currentResults = initialResults;

  final StreamController<List<ConnectivityResult>> _controller =
      StreamController<List<ConnectivityResult>>.broadcast();
  List<ConnectivityResult> _currentResults;
  bool hasActiveListener = false;

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged {
    return Stream<List<ConnectivityResult>>.multi((emitter) {
      hasActiveListener = true;
      final sub = _controller.stream.listen(
        emitter.add,
        onError: emitter.addError,
        onDone: emitter.close,
      );
      emitter.onCancel = () async {
        hasActiveListener = false;
        await sub.cancel();
      };
    }, isBroadcast: true);
  }

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => _currentResults;

  void emit(List<ConnectivityResult> results) {
    _currentResults = results;
    _controller.add(results);
  }

  Future<void> close() => _controller.close();
}

void main() {
  group('DeviceIdService validation and generation', () {
    test('isValidDeviceId accepts valid ASCII printable strings 16..=128', () {
      expect(DeviceIdService.isValidDeviceId('a' * 16), isTrue);
      expect(DeviceIdService.isValidDeviceId('A' * 32), isTrue);
      expect(DeviceIdService.isValidDeviceId('z' * 128), isTrue);
      expect(
        DeviceIdService.isValidDeviceId('abcXYZ_0123456789-!#\$%&*+'),
        isTrue,
      );
    });

    test('isValidDeviceId rejects short, long, whitespace and non-ASCII', () {
      expect(DeviceIdService.isValidDeviceId(''), isFalse);
      expect(DeviceIdService.isValidDeviceId('a' * 15), isFalse);
      expect(DeviceIdService.isValidDeviceId('a' * 129), isFalse);
      expect(DeviceIdService.isValidDeviceId('abcdef12 34567890'), isFalse);
      expect(DeviceIdService.isValidDeviceId('abcdef12\t34567890'), isFalse);
      expect(DeviceIdService.isValidDeviceId('abcdef12\n34567890'), isFalse);
      expect(DeviceIdService.isValidDeviceId('abcdef12\x7F34567890'), isFalse);
      expect(DeviceIdService.isValidDeviceId('abcdef12á4567890'), isFalse);
      expect(DeviceIdService.isValidDeviceId('abcdef12🔒567890'), isFalse);
    });

    test('generateAnonymousDeviceId returns unique 32-char safe tokens', () {
      final safePattern = RegExp(r'^[A-Za-z0-9_-]{32}$');
      final generated = <String>{};

      for (var i = 0; i < 50; i++) {
        final id = DeviceIdService.generateAnonymousDeviceId();
        expect(id.length, 32);
        expect(safePattern.hasMatch(id), isTrue);
        expect(DeviceIdService.isValidDeviceId(id), isTrue);
        generated.add(id);
      }

      expect(generated.length, 50);
    });
  });

  group('DeviceIdService persistence and resilience', () {
    test('persists once and reuses across separate instances', () async {
      final store = InMemoryDeviceIdStore();
      final firstService = DeviceIdService(store: store);

      final firstId = await firstService.getOrCreateDeviceId();
      expect(firstId.length, 32);
      expect(DeviceIdService.isValidDeviceId(firstId), isTrue);
      expect(firstService.hadPersistenceWarning, isFalse);

      final secondService = DeviceIdService(store: store);
      final secondId = await secondService.getOrCreateDeviceId();
      expect(secondId, firstId);
      expect(secondService.hadPersistenceWarning, isFalse);
    });

    test('SharedPreferencesDeviceIdStore uses expected key and persists', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final store = SharedPreferencesDeviceIdStore();
      final service1 = DeviceIdService(store: store);

      final id = await service1.getOrCreateDeviceId();
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(SharedPreferencesDeviceIdStore.storageKey),
        id,
      );

      final service2 = DeviceIdService(store: SharedPreferencesDeviceIdStore());
      expect(await service2.getOrCreateDeviceId(), id);
    });

    test('regenerates and persists when stored value is corrupt', () async {
      const invalidValues = <String>[
        '',
        'short_id',
        'has spaces in id 123456',
        'non_ascii_áéíóú_123456',
      ];

      for (final invalid in invalidValues) {
        final store = InMemoryDeviceIdStore(initialValue: invalid);
        final service = DeviceIdService(store: store);

        final regenerated = await service.getOrCreateDeviceId();
        expect(regenerated, isNot(invalid));
        expect(regenerated.length, 32);
        expect(DeviceIdService.isValidDeviceId(regenerated), isTrue);
        expect(await store.read(), regenerated);
        expect(service.hadPersistenceWarning, isFalse);
      }
    });

    test('regenerates and persists when store read fails', () async {
      final store = _FailingReadDeviceIdStore();
      final service = DeviceIdService(store: store);

      final id = await service.getOrCreateDeviceId();
      expect(id.length, 32);
      expect(DeviceIdService.isValidDeviceId(id), isTrue);
      expect(store.writtenValue, id);
      expect(service.hadPersistenceWarning, isFalse);
    });

    test(
      'keeps generated id in memory and flags warning when write fails',
      () async {
        final store = _FailingWriteDeviceIdStore();
        final service = DeviceIdService(store: store);

        final firstCallId = await service.getOrCreateDeviceId();
        expect(firstCallId.length, 32);
        expect(DeviceIdService.isValidDeviceId(firstCallId), isTrue);
        expect(service.hadPersistenceWarning, isTrue);
        expect(store.writeAttempts, 1);

        final secondCallId = await service.getOrCreateDeviceId();
        expect(secondCallId, firstCallId);
        expect(service.hadPersistenceWarning, isTrue);
        expect(store.writeAttempts, 1);
      },
    );

    test('concurrent getOrCreateDeviceId calls share the same single generation', () async {
      final store = InMemoryDeviceIdStore();
      final service = DeviceIdService(store: store);

      final results = await Future.wait(<Future<String>>[
        service.getOrCreateDeviceId(),
        service.getOrCreateDeviceId(),
        service.getOrCreateDeviceId(),
      ]);

      expect(results[0], results[1]);
      expect(results[1], results[2]);
    });

    test('toString redacts raw device_id', () async {
      final store = InMemoryDeviceIdStore();
      final service = DeviceIdService(store: store);
      final id = await service.getOrCreateDeviceId();

      expect(service.toString(), isNot(contains(id)));
      expect(service.toString(), contains('REDACTED'));
      expect(store.toString(), isNot(contains(id)));
    });
  });

  group('ConnectivityMonitor and hasActiveConnection', () {
    test('hasActiveConnection evaluates ConnectivityResult lists accurately', () {
      expect(hasActiveConnection(const <ConnectivityResult>[]), isFalse);
      expect(
        hasActiveConnection(const <ConnectivityResult>[ConnectivityResult.none]),
        isFalse,
      );
      expect(
        hasActiveConnection(const <ConnectivityResult>[ConnectivityResult.wifi]),
        isTrue,
      );
      expect(
        hasActiveConnection(const <ConnectivityResult>[ConnectivityResult.mobile]),
        isTrue,
      );
      expect(
        hasActiveConnection(const <ConnectivityResult>[
          ConnectivityResult.ethernet,
        ]),
        isTrue,
      );
      expect(
        hasActiveConnection(const <ConnectivityResult>[ConnectivityResult.vpn]),
        isTrue,
      );
      expect(
        hasActiveConnection(const <ConnectivityResult>[
          ConnectivityResult.none,
          ConnectivityResult.wifi,
        ]),
        isTrue,
      );
    });

    test('PlusConnectivityMonitor checks online status and deduplicates stream', () async {
      final fake = _FakeConnectivity(
        initialResults: const <ConnectivityResult>[ConnectivityResult.wifi],
      );
      final monitor = PlusConnectivityMonitor(connectivity: fake);

      expect(await monitor.isOnline(), isTrue);

      final events = <bool>[];
      final sub = monitor.onConnectivityChanged.listen(events.add);
      await Future<void>.delayed(Duration.zero);
      expect(fake.hasActiveListener, isTrue);

      fake.emit(const <ConnectivityResult>[ConnectivityResult.wifi]);
      fake.emit(const <ConnectivityResult>[ConnectivityResult.mobile]);
      fake.emit(const <ConnectivityResult>[ConnectivityResult.none]);
      fake.emit(const <ConnectivityResult>[]);
      fake.emit(const <ConnectivityResult>[ConnectivityResult.ethernet]);

      await Future<void>.delayed(Duration.zero);
      expect(events, const <bool>[true, false, true]);

      await sub.cancel();
      monitor.dispose();
      expect(fake.hasActiveListener, isFalse);

      // Should not throw if platform emits after dispose.
      fake.emit(const <ConnectivityResult>[ConnectivityResult.none]);
      await fake.close();
    });

    test('PlusConnectivityMonitor isOnline returns false when none', () async {
      final fake = _FakeConnectivity(
        initialResults: const <ConnectivityResult>[ConnectivityResult.none],
      );
      final monitor = PlusConnectivityMonitor(connectivity: fake);

      expect(await monitor.isOnline(), isFalse);

      monitor.dispose();
      await fake.close();
    });
  });
}
