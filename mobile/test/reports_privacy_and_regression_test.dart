import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/device/device_id_service.dart';
import 'package:bumpoelec_mobile/core/location/location_service.dart';
import 'package:bumpoelec_mobile/core/network/connectivity_monitor.dart';
import 'package:bumpoelec_mobile/core/network/report_http_client.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/reports/data/offline_report_queue_store.dart';
import 'package:bumpoelec_mobile/features/reports/data/report_repository.dart';
import 'package:bumpoelec_mobile/features/reports/domain/h3_cell_indexer.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/offline_queue_view_model.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/report_form_view_model.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Directory _resolveMobileRoot() {
  final current = Directory.current;
  if (File(
    '${current.path}${Platform.pathSeparator}pubspec.yaml',
  ).existsSync()) {
    return current;
  }
  final mobileDir = Directory(
    '${current.path}${Platform.pathSeparator}mobile',
  );
  if (mobileDir.existsSync()) {
    return mobileDir;
  }
  return current;
}

File _mobileFile(String relativePath) {
  final root = _resolveMobileRoot();
  final normalized = relativePath.replaceAll('/', Platform.pathSeparator);
  return File('${root.path}${Platform.pathSeparator}$normalized');
}

Directory _mobileDirectory(String relativePath) {
  final root = _resolveMobileRoot();
  final normalized = relativePath.replaceAll('/', Platform.pathSeparator);
  return Directory('${root.path}${Platform.pathSeparator}$normalized');
}

bool _containsForbiddenJsonKeyRecursive(Object? node) {
  if (node is Map<Object?, Object?>) {
    for (final entry in node.entries) {
      final key = entry.key?.toString().trim().toLowerCase();
      if (key == 'lat' || key == 'lng' || key == 'device_id') {
        return true;
      }
      if (_containsForbiddenJsonKeyRecursive(entry.value)) {
        return true;
      }
    }
    return false;
  }
  if (node is List<Object?>) {
    for (final item in node) {
      if (_containsForbiddenJsonKeyRecursive(item)) {
        return true;
      }
    }
  }
  return false;
}

List<AdminBoundaryFeature> _buildVenezuelaBoundaries() {
  return [
    AdminBoundaryFeature(
      pcode: 'VE01',
      nombre: 'Distrito Capital',
      bounds: const GeoBounds(
        minLng: -67.5,
        minLat: 10.0,
        maxLng: -66.0,
        maxLat: 11.0,
      ),
      polygons: const [
        [
          [
            GeoPoint(lat: 10.0, lng: -67.5),
            GeoPoint(lat: 10.0, lng: -66.0),
            GeoPoint(lat: 11.0, lng: -66.0),
            GeoPoint(lat: 11.0, lng: -67.5),
            GeoPoint(lat: 10.0, lng: -67.5),
          ],
        ],
      ],
    ),
  ];
}

class _FakeH3CellIndexer implements H3CellIndexer {
  _FakeH3CellIndexer(this.resolvedH3);

  final String resolvedH3;

  @override
  Future<String?> latLngToRes8Index(GeoPoint point) async => resolvedH3;
}

class _FakeLocationService implements LocationService {
  _FakeLocationService(this.outcome);

  final LocationOutcome outcome;

  @override
  Future<bool> hasDeclinedInitialPrompt() async => false;

  @override
  Future<LocationOutcome> requestInitialLocation() async => outcome;

  @override
  Future<LocationOutcome> requestCurrentLocation() async => outcome;

  @override
  Future<bool> openLocationSettings() async => true;

  @override
  Future<bool> openAppSettings() async => true;
}

class _FakeConnectivity implements Connectivity {
  _FakeConnectivity({
    List<ConnectivityResult> initialResults = const [ConnectivityResult.wifi],
  }) : _currentResults = initialResults;

  final StreamController<List<ConnectivityResult>> _controller =
      StreamController<List<ConnectivityResult>>.broadcast();
  final List<ConnectivityResult> _currentResults;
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
}

void main() {
  const canaryLat = 10.489123;
  const canaryLng = -66.851456;
  const canaryLatStr = '10.489123';
  const canaryLngStr = '-66.851456';
  const canaryDeviceId = 'CANARY_DEVICE_ID_9876543210_SECRET_KEY';
  const resolvedH3 = '88664d94b7fffff';

  void expectNoCanaries(String text, {required String context}) {
    expect(text, isNot(contains(canaryLatStr)), reason: context);
    expect(text, isNot(contains(canaryLngStr)), reason: context);
    expect(text, isNot(contains(canaryDeviceId)), reason: context);
  }

  group('AndroidManifest.xml privacy & permissions audit', () {
    test(
      'declares allowBackup="false", required permissions and forbids background location',
      () {
        final manifestFile = _mobileFile(
          'android/app/src/main/AndroidManifest.xml',
        );
        expect(manifestFile.existsSync(), isTrue);

        final xml = manifestFile.readAsStringSync();

        final applicationMatch = RegExp(
          r'<application\b[^>]*>',
          multiLine: true,
          dotAll: true,
        ).firstMatch(xml);
        expect(applicationMatch, isNotNull);

        final applicationTag = applicationMatch!.group(0)!;
        expect(applicationTag, contains('android:allowBackup="false"'));
        expect(applicationTag, isNot(contains('android:allowBackup="true"')));

        expect(
          xml,
          contains(
            '<uses-permission android:name="android.permission.INTERNET" />',
          ),
        );
        expect(
          xml,
          contains(
            '<uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />',
          ),
        );
        expect(
          xml,
          contains(
            '<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" />',
          ),
        );
        expect(
          xml,
          contains(
            '<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" />',
          ),
        );

        expect(xml, isNot(contains('ACCESS_BACKGROUND_LOCATION')));
      },
    );
  });

  group('Static logging audit on reports, device and report HTTP client', () {
    test(
      'contains zero occurrences of print(, debugPrint( or developer.log(',
      () {
        final auditedFiles = <File>[
          ..._mobileDirectory('lib/features/reports')
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.endsWith('.dart')),
          ..._mobileDirectory('lib/core/device')
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.endsWith('.dart')),
          _mobileFile('lib/core/network/report_http_client.dart'),
        ];

        expect(auditedFiles.length, greaterThanOrEqualTo(12));

        final forbiddenPattern = RegExp(
          r'(?<![\w.])(?:print|debugPrint|developer\.log)\s*\(',
        );

        for (final file in auditedFiles) {
          expect(file.existsSync(), isTrue, reason: file.path);
          final source = file.readAsStringSync();
          final matches = forbiddenPattern.allMatches(source).toList();
          expect(
            matches,
            isEmpty,
            reason:
                'Se encontró llamada de logging prohibida en ${file.path}',
          );
        }
      },
    );
  });

  group('End-to-end privacy audit with canary values', () {
    test(
      'GPS submission with 503 offline queueing never leaks lat, lng or device_id to disk, toString, logs or UI messages',
      () async {
        final fixedNow = DateTime.utc(2026, 12, 19, 18, 0, 0);
        final capturedLogs = <String>[];
        final repositoryNotices = <String>[];
        final vmNotices = <String>[];
        Map<String, Object?>? capturedWirePayload;

        final mockClient = MockClient((request) async {
          capturedWirePayload =
              jsonDecode(request.body) as Map<String, Object?>;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'error': {
                  'code': 'SERVICE_UNAVAILABLE',
                  'message':
                      'Upstream 503 for $canaryDeviceId at $canaryLatStr,$canaryLngStr',
                },
              }),
            ),
            503,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        final httpClient = ReportHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: mockClient,
          clock: () => fixedNow,
          onDiagnosticLog: capturedLogs.add,
        );
        final deviceIdService = DeviceIdService(
          store: InMemoryDeviceIdStore(initialValue: canaryDeviceId),
        );
        final queueFileStore = InMemoryFileStore();
        final queueStore = OfflineReportQueueStore(store: queueFileStore);
        final connectivity = _FakeConnectivity(
          initialResults: const [ConnectivityResult.none],
        );
        final connectivityMonitor = PlusConnectivityMonitor(
          connectivity: connectivity,
        );

        final repository = ReportRepository(
          deviceIdService: deviceIdService,
          httpClient: httpClient,
          queueStore: queueStore,
          h3CellIndexer: _FakeH3CellIndexer(resolvedH3),
          clock: () => fixedNow,
          onNotice: repositoryNotices.add,
        );
        final queueVm = OfflineQueueViewModel(
          reportRepository: repository,
          connectivityMonitor: connectivityMonitor,
          clock: () => fixedNow,
        );
        final formVm = ReportFormViewModel(
          reportRepository: repository,
          locationService: _FakeLocationService(
            const LocationOutcome.success(
              point: GeoPoint(lat: canaryLat, lng: canaryLng),
            ),
          ),
          clock: () => fixedNow,
          onResultNotice: vmNotices.add,
          onQueueChanged: queueVm.notifyQueueChanged,
        );

        await queueVm.initialize();
        formVm.openFromFloatingButton(
          estadosBoundaries: _buildVenezuelaBoundaries(),
          initialCenter: const GeoPoint(lat: canaryLat, lng: canaryLng),
        );
        await formVm.requestGpsLocation();
        formVm.setFranjaHabitual(FranjaHabitual.noche);
        formVm.setEstimatedHoursText('2,5');

        final preSubmitLocation = formVm.state.draft.location!;
        final preSubmitDraft = formVm.state.draft;
        final preSubmitState = formVm.state;
        const manualPinLocation = ReportLocationSpec.manualPin(
          GeoPoint(lat: canaryLat, lng: canaryLng),
        );

        final result = await formVm.submit();
        expect(result, isA<ReportSubmissionQueued>());

        // El cable HTTP sí recibe el payload oficial completo.
        expect(capturedWirePayload, isNotNull);
        expect(capturedWirePayload!['device_id'], canaryDeviceId);
        expect(capturedWirePayload!['origen'], 'gps');
        expect(capturedWirePayload!['lat'], canaryLat);
        expect(capturedWirePayload!['lng'], canaryLng);

        // 1. JSON persistido en InMemoryFileStore: cero lat/lng/device_id.
        final persistedJsonRaw = await queueFileStore.read();
        expect(persistedJsonRaw, isNotNull);
        expect(persistedJsonRaw, isNotEmpty);
        expectNoCanaries(
          persistedJsonRaw!,
          context: 'InMemoryFileStore persisted JSON',
        );

        final decoded = jsonDecode(persistedJsonRaw) as Map<String, Object?>;
        expect(_containsForbiddenJsonKeyRecursive(decoded), isFalse);
        final persistedItems = decoded['items'] as List<Object?>;
        expect(persistedItems, hasLength(1));
        final persistedItemMap = persistedItems.first as Map<String, Object?>;
        expect(persistedItemMap['h3_index'], resolvedH3);

        // 2. toString() de modelos y estado: cero valores canarios.
        final queuedItem = queueVm.state.items.single;
        expectNoCanaries(
          preSubmitLocation.toString(),
          context: 'ReportLocationSpec(gps).toString()',
        );
        expectNoCanaries(
          manualPinLocation.toString(),
          context: 'ReportLocationSpec(manualPin).toString()',
        );
        expectNoCanaries(
          preSubmitDraft.toString(),
          context: 'OutageFormDraft.toString()',
        );
        expectNoCanaries(
          queuedItem.toString(),
          context: 'QueuedReportItem.toString()',
        );
        expectNoCanaries(
          deviceIdService.toString(),
          context: 'DeviceIdService.toString()',
        );
        expectNoCanaries(
          preSubmitState.toString(),
          context: 'ReportFormState(preSubmit).toString()',
        );
        expectNoCanaries(
          formVm.state.toString(),
          context: 'ReportFormState(postSubmit).toString()',
        );
        expectNoCanaries(
          queueVm.state.toString(),
          context: 'OfflineQueueUiState.toString()',
        );

        // 3. Logs capturados de SafeLogCallback: existen y no filtran canarios.
        expect(capturedLogs, isNotEmpty);
        for (final logLine in capturedLogs) {
          expectNoCanaries(logLine, context: 'SafeLogCallback: $logLine');
        }

        // 4. Mensajes de error / feedback / etiquetas UI: cero canarios.
        expectNoCanaries(result!.message, context: 'result.message');
        expectNoCanaries(
          formVm.state.submitFeedback?.message ?? '',
          context: 'submitFeedback.message',
        );
        expectNoCanaries(
          queuedItem.readableLocationLabel,
          context: 'queuedItem.readableLocationLabel',
        );
        for (final notice in [...repositoryNotices, ...vmNotices]) {
          expectNoCanaries(notice, context: 'notice: $notice');
        }
        if (queueVm.state.lastNotice != null) {
          expectNoCanaries(
            queueVm.state.lastNotice!,
            context: 'queueVm.state.lastNotice',
          );
        }

        formVm.dispose();
        queueVm.dispose();
        httpClient.dispose();
        connectivityMonitor.dispose();
      },
    );

    test(
      '400 error containing raw server error.message with device_id and coordinates hides raw message and canary values from user and logs',
      () async {
        final fixedNow = DateTime.utc(2026, 12, 19, 18, 30, 0);
        const rawServerMessage =
            'SQL/Validation trace: device=$canaryDeviceId lat=$canaryLatStr lng=$canaryLngStr';
        final capturedLogs = <String>[];

        final mockClient = MockClient((request) async {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'error': {
                  'code': 'VALIDATION_ERROR',
                  'message': rawServerMessage,
                },
              }),
            ),
            400,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        final httpClient = ReportHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: mockClient,
          clock: () => fixedNow,
          onDiagnosticLog: capturedLogs.add,
        );
        final deviceIdService = DeviceIdService(
          store: InMemoryDeviceIdStore(initialValue: canaryDeviceId),
        );
        final queueFileStore = InMemoryFileStore();
        final queueStore = OfflineReportQueueStore(store: queueFileStore);
        final repository = ReportRepository(
          deviceIdService: deviceIdService,
          httpClient: httpClient,
          queueStore: queueStore,
          h3CellIndexer: _FakeH3CellIndexer(resolvedH3),
          clock: () => fixedNow,
        );
        final formVm = ReportFormViewModel(
          reportRepository: repository,
          locationService: _FakeLocationService(
            const LocationOutcome.success(
              point: GeoPoint(lat: canaryLat, lng: canaryLng),
            ),
          ),
          clock: () => fixedNow,
        );

        formVm.openFromFloatingButton(
          estadosBoundaries: _buildVenezuelaBoundaries(),
          initialCenter: const GeoPoint(lat: canaryLat, lng: canaryLng),
        );
        formVm.setLocation(
          const ReportLocationSpec.manualPin(
            GeoPoint(lat: canaryLat, lng: canaryLng),
          ),
        );

        final result = await formVm.submit();
        expect(result, isA<ReportSubmissionRejected>());

        final rejected = result! as ReportSubmissionRejected;
        expect(rejected.errorCode, 'VALIDATION_ERROR');
        expect(
          rejected.message,
          ReportErrorMessages.genericClientErrorMessage,
        );
        expect(rejected.message, isNot(contains(rawServerMessage)));
        expect(rejected.message, isNot(contains('SQL/Validation trace')));
        expectNoCanaries(rejected.message, context: '400 rejected.message');

        final feedbackMessage = formVm.state.submitFeedback?.message ?? '';
        expect(feedbackMessage, isNot(contains(rawServerMessage)));
        expectNoCanaries(
          feedbackMessage,
          context: '400 formVm.state.submitFeedback.message',
        );

        expect(capturedLogs, isNotEmpty);
        for (final logLine in capturedLogs) {
          expect(logLine, isNot(contains(rawServerMessage)));
          expectNoCanaries(logLine, context: '400 logLine');
        }

        // Un 400 no se encola en disco.
        expect(repository.getItemsSnapshot(), isEmpty);
        expect(await queueFileStore.read(), isNull);

        formVm.dispose();
        httpClient.dispose();
      },
    );
  });

  group('Safe resource disposal across report components', () {
    test(
      'dispose() on ReportFormViewModel, OfflineQueueViewModel, ReportHttpClient and ConnectivityMonitor is idempotent and releases subscriptions/timers',
      () async {
        final fixedNow = DateTime.utc(2026, 12, 19, 19, 0, 0);
        final queueStore = OfflineReportQueueStore(
          store: InMemoryFileStore(
            initialContent: jsonEncode({
              'schema_version': 1,
              'retry_until':
                  fixedNow.add(const Duration(minutes: 5)).toIso8601String(),
              'items': const <Object?>[],
              'cooldowns': const <Object?>[],
            }),
          ),
        );

        final mockClient = MockClient(
          (request) async => http.Response('{"error":{}}', 503),
        );
        final ownedHttpClient = ReportHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          clock: () => fixedNow,
        );
        final injectedHttpClient = ReportHttpClient(
          baseUrl: 'https://api.bumpoelec.test',
          httpClient: mockClient,
          clock: () => fixedNow,
        );

        final fakeConnectivity = _FakeConnectivity(
          initialResults: const [ConnectivityResult.wifi],
        );
        final connectivityMonitor = PlusConnectivityMonitor(
          connectivity: fakeConnectivity,
        );

        final repository = ReportRepository(
          deviceIdService: DeviceIdService(
            store: InMemoryDeviceIdStore(initialValue: canaryDeviceId),
          ),
          httpClient: injectedHttpClient,
          queueStore: queueStore,
          h3CellIndexer: _FakeH3CellIndexer(resolvedH3),
          clock: () => fixedNow,
        );

        Timer? capturedTimer;
        var timerCancelled = false;
        final queueVm = OfflineQueueViewModel(
          reportRepository: repository,
          connectivityMonitor: connectivityMonitor,
          clock: () => fixedNow,
          timerFactory: (duration, callback) {
            capturedTimer = Timer(duration, callback);
            return capturedTimer!;
          },
        );
        final formVm = ReportFormViewModel(
          reportRepository: repository,
          locationService: _FakeLocationService(
            const LocationOutcome.success(
              point: GeoPoint(lat: canaryLat, lng: canaryLng),
            ),
          ),
          clock: () => fixedNow,
        );

        await queueVm.initialize();
        expect(fakeConnectivity.hasActiveListener, isTrue);
        expect(capturedTimer, isNotNull);
        expect(capturedTimer!.isActive, isTrue);

        var formNotifyCount = 0;
        var queueNotifyCount = 0;
        formVm.addListener(() => formNotifyCount++);
        queueVm.addListener(() => queueNotifyCount++);

        // Dispose principal + segunda llamada idempotente.
        formVm.dispose();
        formVm.dispose();

        queueVm.dispose();
        queueVm.dispose();

        timerCancelled = !(capturedTimer?.isActive ?? true);
        expect(timerCancelled, isTrue);
        expect(fakeConnectivity.hasActiveListener, isFalse);

        connectivityMonitor.dispose();
        connectivityMonitor.dispose();

        ownedHttpClient.dispose();
        ownedHttpClient.dispose();
        injectedHttpClient.dispose();
        injectedHttpClient.dispose();

        // Llamadas posteriores a dispose() no lanzan ni notifican.
        formVm.onLifecyclePaused();
        await formVm.onLifecycleResumed();
        formVm.setKind(ReportKind.restablecimiento);
        formVm.closeModal();
        expect(formNotifyCount, 0);

        queueVm.onLifecyclePaused();
        await queueVm.onLifecycleResumed();
        await queueVm.drainQueue();
        queueVm.notifyQueueChanged();
        expect(queueNotifyCount, 0);

        final postDisposeHttp = await ownedHttpClient.postOutage(const {
          'origen': 'manual',
          'parroquia_id': 1,
          'device_id': canaryDeviceId,
        });
        expect(postDisposeHttp, isA<ReportHttpRetryableFailure>());
      },
    );
  });
}
