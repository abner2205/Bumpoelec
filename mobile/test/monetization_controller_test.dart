import 'dart:async';
import 'dart:convert';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/monetization/local_entitlement_store.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_controller.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_models.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_ports.dart';
import 'package:bumpoelec_mobile/core/monetization/widgets/monetization_sheet.dart';
import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const String _validAdUnitId = 'ca-app-pub-1234567890123456/1234567890';

class _FakeEntitlementStore implements EntitlementStore {
  _FakeEntitlementStore({
    EntitlementState initialState = const EntitlementState(),
    this.log,
  }) : _state = initialState;

  final List<String>? log;
  EntitlementState _state;
  int loadCalls = 0;
  int saveCalls = 0;
  int clearCalls = 0;
  final List<EntitlementState> savedHistory = <EntitlementState>[];

  EntitlementState get current => _state;

  @override
  Future<EntitlementState> load() async {
    loadCalls++;
    log?.add('entitlement.load');
    return _state;
  }

  @override
  Future<bool> save(EntitlementState state) async {
    saveCalls++;
    log?.add('entitlement.save:${state.removeAds}:${state.pendingAcknowledge}');
    _state = state;
    savedHistory.add(state);
    return true;
  }

  @override
  Future<void> clear() async {
    clearCalls++;
    log?.add('entitlement.clear');
    _state = const EntitlementState();
  }
}

class _FakeConsentClient implements ConsentClient {
  _FakeConsentClient({
    this.status = ConsentStatus.obtained,
    this.log,
  });

  final List<String>? log;
  ConsentStatus status;
  Object? errorToThrow;
  Completer<ConsentStatus>? pendingCompleter;
  int calls = 0;
  final List<Duration> receivedTimeouts = <Duration>[];

  @override
  Future<ConsentStatus> resolveConsent({required Duration timeout}) async {
    calls++;
    receivedTimeouts.add(timeout);
    log?.add('consent.resolve');
    if (errorToThrow != null) {
      throw errorToThrow!;
    }
    if (pendingCompleter != null) {
      return pendingCompleter!.future;
    }
    return status;
  }
}

class _FakeAppOpenAdClient implements AppOpenAdClient {
  _FakeAppOpenAdClient({this.log});

  final List<String>? log;
  bool loadResult = true;
  bool showResult = true;
  Object? loadError;
  Object? showError;
  Completer<bool>? loadCompleter;
  int loadCalls = 0;
  int showCalls = 0;
  int disposeCalls = 0;
  final List<String> loadedAdUnitIds = <String>[];
  bool _loaded = false;

  @override
  bool get isAdLoaded => _loaded;

  @override
  Future<bool> loadAd({required String adUnitId}) async {
    loadCalls++;
    loadedAdUnitIds.add(adUnitId);
    log?.add('ad.load');
    if (loadError != null) {
      throw loadError!;
    }
    final result = loadCompleter != null ? await loadCompleter!.future : loadResult;
    _loaded = result;
    return result;
  }

  @override
  Future<bool> showAd() async {
    showCalls++;
    log?.add('ad.show');
    if (showError != null) {
      throw showError!;
    }
    return showResult;
  }

  @override
  void disposeAd() {
    disposeCalls++;
    log?.add('ad.dispose');
    _loaded = false;
  }
}

class _FakeBillingClient implements BillingClient {
  _FakeBillingClient({this.log});

  final List<String>? log;
  final StreamController<BillingPurchaseUpdate> _updatesController =
      StreamController<BillingPurchaseUpdate>.broadcast();

  bool storeAvailable = true;
  Object? storeAvailableError;
  PurchaseProductInfo? productInfo = const PurchaseProductInfo(
    productId: 'remove_ads',
    formattedPrice: r'$2,99',
    title: 'Quitar anuncios',
    isAvailable: true,
  );
  BillingPurchaseStatus buyResult = BillingPurchaseStatus.purchased;
  BillingPurchaseStatus restoreResult = BillingPurchaseStatus.restored;
  bool completeResult = true;
  ReconciliationResult reconciliationResult =
      ReconciliationResult.inconclusiveOfflineOrError;
  Object? buyError;
  Object? restoreError;
  Object? completeError;
  Object? reconcileError;
  Completer<BillingPurchaseStatus>? buyCompleter;
  Completer<BillingPurchaseStatus>? restoreCompleter;
  Completer<ReconciliationResult>? reconcileCompleter;

  int purchaseUpdatesAccessCount = 0;
  int isStoreAvailableCalls = 0;
  int queryProductCalls = 0;
  int buyCalls = 0;
  int restoreCalls = 0;
  int completeCalls = 0;
  int reconcileCalls = 0;
  int disposeCalls = 0;
  final List<String> boughtProductIds = <String>[];
  final List<BillingPurchaseUpdate> completedPurchases =
      <BillingPurchaseUpdate>[];

  void emitUpdate(BillingPurchaseUpdate update) {
    _updatesController.add(update);
  }

  @override
  Stream<BillingPurchaseUpdate> get purchaseUpdates {
    purchaseUpdatesAccessCount++;
    return _updatesController.stream;
  }

  @override
  Future<bool> isStoreAvailable() async {
    isStoreAvailableCalls++;
    log?.add('billing.isStoreAvailable');
    if (storeAvailableError != null) {
      throw storeAvailableError!;
    }
    return storeAvailable;
  }

  @override
  Future<PurchaseProductInfo?> queryProduct(String productId) async {
    queryProductCalls++;
    log?.add('billing.queryProduct:$productId');
    return productInfo;
  }

  @override
  Future<BillingPurchaseStatus> buyNonConsumable(String productId) async {
    buyCalls++;
    boughtProductIds.add(productId);
    log?.add('billing.buy:$productId');
    if (buyError != null) {
      throw buyError!;
    }
    if (buyCompleter != null) {
      return buyCompleter!.future;
    }
    return buyResult;
  }

  @override
  Future<BillingPurchaseStatus> restorePurchases(String productId) async {
    restoreCalls++;
    log?.add('billing.restore:$productId');
    if (restoreError != null) {
      throw restoreError!;
    }
    if (restoreCompleter != null) {
      return restoreCompleter!.future;
    }
    return restoreResult;
  }

  @override
  Future<bool> completePurchase(BillingPurchaseUpdate purchase) async {
    completeCalls++;
    completedPurchases.add(purchase);
    log?.add('billing.complete:${purchase.purchaseTokenOrId}');
    if (completeError != null) {
      throw completeError!;
    }
    return completeResult;
  }

  @override
  Future<ReconciliationResult> reconcileEntitlement(String productId) async {
    reconcileCalls++;
    log?.add('billing.reconcile:$productId');
    if (reconcileError != null) {
      throw reconcileError!;
    }
    if (reconcileCompleter != null) {
      return reconcileCompleter!.future;
    }
    return reconciliationResult;
  }

  @override
  void dispose() {
    disposeCalls++;
    log?.add('billing.dispose');
    unawaited(_updatesController.close());
  }
}

void main() {
  group('MonetizationController con MONETIZATION_ENABLED == false', () {
    test('realiza cero llamadas a almacén, consentimiento, anuncios y facturación', () async {
      final store = _FakeEntitlementStore();
      final consent = _FakeConsentClient();
      final ad = _FakeAppOpenAdClient();
      final billing = _FakeBillingClient();
      final controller = MonetizationController(
        config: const AppConfig(
          monetizationEnabled: false,
          adMobAppOpenAdUnitId: _validAdUnitId,
        ),
        entitlementStore: store,
        consentClient: consent,
        appOpenAdClient: ad,
        billingClient: billing,
      );

      expect(controller.isEnabled, isFalse);
      expect(controller.state.enabled, isFalse);
      expect(controller.state.removeAds, isFalse);

      await controller.initialize();
      await controller.refreshProductInfo();
      await controller.purchaseRemoveAds();
      await controller.restorePurchases();
      await controller.showColdStartAdIfEligible();
      controller.markUserInteracted();
      controller.onAppPaused();
      controller.onAppResumed();
      controller.dispose();

      expect(store.loadCalls, 0);
      expect(store.saveCalls, 0);
      expect(store.clearCalls, 0);
      expect(consent.calls, 0);
      expect(ad.loadCalls, 0);
      expect(ad.showCalls, 0);
      expect(ad.disposeCalls, 0);
      expect(billing.purchaseUpdatesAccessCount, 0);
      expect(billing.isStoreAvailableCalls, 0);
      expect(billing.queryProductCalls, 0);
      expect(billing.buyCalls, 0);
      expect(billing.restoreCalls, 0);
      expect(billing.completeCalls, 0);
      expect(billing.reconcileCalls, 0);
      expect(billing.disposeCalls, 0);
    });
  });

  group('MonetizationController con MONETIZATION_ENABLED == true', () {
    test('lee entitlement local antes de consentimiento o anuncios; removeAds=true genera 0 requests a AdMob aun con restorePurchases en vuelo', () async {
      final log = <String>[];
      final store = _FakeEntitlementStore(
        initialState: EntitlementState(
          removeAds: true,
          updatedAt: DateTime.utc(2026, 12, 20, 10, 0),
        ),
        log: log,
      );
      final consent = _FakeConsentClient(log: log);
      final ad = _FakeAppOpenAdClient(log: log);
      final billing = _FakeBillingClient(log: log);
      final restoreCompleter = Completer<BillingPurchaseStatus>();
      billing.restoreCompleter = restoreCompleter;

      final controller = MonetizationController(
        config: const AppConfig(
          monetizationEnabled: true,
          adMobAppOpenAdUnitId: _validAdUnitId,
        ),
        entitlementStore: store,
        consentClient: consent,
        appOpenAdClient: ad,
        billingClient: billing,
      );

      final restoreFuture = controller.restorePurchases();
      expect(controller.state.isRestoring, isTrue);

      await controller.initialize();

      expect(log, contains('entitlement.load'));
      expect(controller.state.removeAds, isTrue);
      expect(controller.state.adLoadState, AppOpenAdLoadState.suppressed);
      expect(consent.calls, 0);
      expect(ad.loadCalls, 0);
      expect(ad.showCalls, 0);

      restoreCompleter.complete(BillingPurchaseStatus.offline);
      await restoreFuture;

      expect(controller.state.removeAds, isTrue);
      expect(consent.calls, 0);
      expect(ad.loadCalls, 0);
      expect(ad.showCalls, 0);

      controller.dispose();
    });

    test('formato inválido de ADMOB_APP_OPEN_AD_UNIT_ID omite anuncios sin crash y permite compra', () async {
      final store = _FakeEntitlementStore();
      final consent = _FakeConsentClient();
      final ad = _FakeAppOpenAdClient();
      final billing = _FakeBillingClient();

      final controller = MonetizationController(
        config: const AppConfig(
          monetizationEnabled: true,
          adMobAppOpenAdUnitId: 'formato-invalido',
        ),
        entitlementStore: store,
        consentClient: consent,
        appOpenAdClient: ad,
        billingClient: billing,
      );

      await controller.initialize();

      expect(controller.state.adLoadState, AppOpenAdLoadState.suppressed);
      expect(consent.calls, 0);
      expect(ad.loadCalls, 0);
      expect(ad.showCalls, 0);

      await controller.purchaseRemoveAds();
      expect(controller.state.removeAds, isTrue);
      expect(billing.buyCalls, 1);

      controller.dispose();
    });

    test('espera resolución UMP antes de cargar el único App Open Ad en cold start y libera al cerrar', () async {
      final log = <String>[];
      final store = _FakeEntitlementStore(log: log);
      final consent = _FakeConsentClient(log: log);
      final consentCompleter = Completer<ConsentStatus>();
      consent.pendingCompleter = consentCompleter;
      final ad = _FakeAppOpenAdClient(log: log);
      final billing = _FakeBillingClient(log: log);

      final controller = MonetizationController(
        config: const AppConfig(
          monetizationEnabled: true,
          adMobAppOpenAdUnitId: _validAdUnitId,
        ),
        entitlementStore: store,
        consentClient: consent,
        appOpenAdClient: ad,
        billingClient: billing,
        startupTimeout: const Duration(seconds: 10),
      );

      final initFuture = controller.initialize();
      await Future<void>.delayed(Duration.zero);

      expect(store.loadCalls, 1);
      expect(consent.calls, 1);
      expect(consent.receivedTimeouts.single, const Duration(seconds: 4));
      expect(ad.loadCalls, 0, reason: 'No debe cargar anuncio antes de UMP');

      consentCompleter.complete(ConsentStatus.obtained);
      await initFuture;

      expect(ad.loadCalls, 1);
      expect(ad.showCalls, 1);
      expect(ad.disposeCalls, 1);
      expect(controller.state.adLoadState, AppOpenAdLoadState.dismissed);

      expect(
        log.indexOf('entitlement.load'),
        lessThan(log.indexOf('consent.resolve')),
      );
      expect(
        log.indexOf('consent.resolve'),
        lessThan(log.indexOf('ad.load')),
      );
      expect(log.indexOf('ad.load'), lessThan(log.indexOf('ad.show')));
      expect(log.indexOf('ad.show'), lessThan(log.indexOf('ad.dispose')));

      controller.onAppPaused();
      controller.onAppResumed();
      await controller.initialize();
      await controller.showColdStartAdIfEligible();

      expect(ad.loadCalls, 1);
      expect(ad.showCalls, 1);

      controller.dispose();
    });

    test('no carga anuncio si UMP devuelve denied, timeout, error, unknown o excepción', () async {
      for (final status in <ConsentStatus>[
        ConsentStatus.denied,
        ConsentStatus.timeout,
        ConsentStatus.error,
        ConsentStatus.unknown,
      ]) {
        final store = _FakeEntitlementStore();
        final consent = _FakeConsentClient(status: status);
        final ad = _FakeAppOpenAdClient();
        final billing = _FakeBillingClient();

        final controller = MonetizationController(
          config: const AppConfig(
            monetizationEnabled: true,
            adMobAppOpenAdUnitId: _validAdUnitId,
          ),
          entitlementStore: store,
          consentClient: consent,
          appOpenAdClient: ad,
          billingClient: billing,
        );

        await controller.initialize();

        expect(controller.state.consentStatus, status);
        expect(controller.state.adLoadState, AppOpenAdLoadState.suppressed);
        expect(ad.loadCalls, 0);
        expect(ad.showCalls, 0);
        controller.dispose();
      }

      final throwingConsent = _FakeConsentClient()
        ..errorToThrow = StateError('UMP boom');
      final ad = _FakeAppOpenAdClient();
      final controller = MonetizationController(
        config: const AppConfig(
          monetizationEnabled: true,
          adMobAppOpenAdUnitId: _validAdUnitId,
        ),
        entitlementStore: _FakeEntitlementStore(),
        consentClient: throwingConsent,
        appOpenAdClient: ad,
        billingClient: _FakeBillingClient(),
      );

      await controller.initialize();
      expect(controller.state.consentStatus, ConsentStatus.error);
      expect(controller.state.adLoadState, AppOpenAdLoadState.suppressed);
      expect(ad.loadCalls, 0);
      controller.dispose();
    });

    test('timeout de arranque suprime exhibición sin bloquear y descarta anuncio tardío', () async {
      final ad = _FakeAppOpenAdClient();
      final lateLoad = Completer<bool>();
      ad.loadCompleter = lateLoad;

      final controller = MonetizationController(
        config: const AppConfig(
          monetizationEnabled: true,
          adMobAppOpenAdUnitId: _validAdUnitId,
        ),
        entitlementStore: _FakeEntitlementStore(),
        consentClient: _FakeConsentClient(status: ConsentStatus.notRequired),
        appOpenAdClient: ad,
        billingClient: _FakeBillingClient(),
        startupTimeout: const Duration(milliseconds: 30),
      );

      await controller.initialize();

      expect(controller.state.adLoadState, AppOpenAdLoadState.suppressed);
      expect(ad.showCalls, 0);

      lateLoad.complete(true);
      await Future<void>.delayed(Duration.zero);

      expect(ad.showCalls, 0);
      expect(ad.disposeCalls, greaterThanOrEqualTo(1));

      controller.dispose();
    });

    test('markUserInteracted() suprime exhibición antes y durante carga del anuncio', () async {
      final adBefore = _FakeAppOpenAdClient();
      final controllerBefore = MonetizationController(
        config: const AppConfig(
          monetizationEnabled: true,
          adMobAppOpenAdUnitId: _validAdUnitId,
        ),
        entitlementStore: _FakeEntitlementStore(),
        consentClient: _FakeConsentClient(status: ConsentStatus.notRequired),
        appOpenAdClient: adBefore,
        billingClient: _FakeBillingClient(),
      );

      controllerBefore.markUserInteracted();
      await controllerBefore.initialize();

      expect(controllerBefore.state.adLoadState, AppOpenAdLoadState.suppressed);
      expect(adBefore.loadCalls, 0);
      expect(adBefore.showCalls, 0);
      controllerBefore.dispose();

      final adDuring = _FakeAppOpenAdClient();
      final loadCompleter = Completer<bool>();
      adDuring.loadCompleter = loadCompleter;
      final controllerDuring = MonetizationController(
        config: const AppConfig(
          monetizationEnabled: true,
          adMobAppOpenAdUnitId: _validAdUnitId,
        ),
        entitlementStore: _FakeEntitlementStore(),
        consentClient: _FakeConsentClient(status: ConsentStatus.notRequired),
        appOpenAdClient: adDuring,
        billingClient: _FakeBillingClient(),
      );

      final initFuture = controllerDuring.initialize();
      await Future<void>.delayed(Duration.zero);
      controllerDuring.markUserInteracted();
      loadCompleter.complete(true);
      await initFuture;
      await Future<void>.delayed(Duration.zero);

      expect(controllerDuring.state.adLoadState, AppOpenAdLoadState.suppressed);
      expect(adDuring.showCalls, 0);
      expect(adDuring.disposeCalls, greaterThanOrEqualTo(1));
      controllerDuring.dispose();
    });

    test('anuncio expirado (> 4 horas desde su carga) no se muestra y se libera', () async {
      var now = DateTime.utc(2026, 12, 20, 8, 0, 0);
      final adExpired = _FakeAppOpenAdClient();
      final controllerExpired = MonetizationController(
        config: const AppConfig(
          monetizationEnabled: true,
          adMobAppOpenAdUnitId: _validAdUnitId,
        ),
        entitlementStore: _FakeEntitlementStore(),
        consentClient: _FakeConsentClient(status: ConsentStatus.notRequired),
        appOpenAdClient: adExpired,
        billingClient: _FakeBillingClient(),
        clock: () => now,
      );

      await controllerExpired.initialize(autoShowColdStartAd: false);
      expect(controllerExpired.state.adLoadState, AppOpenAdLoadState.ready);

      now = now.add(const Duration(hours: 4, seconds: 1));
      final shownExpired = await controllerExpired.showColdStartAdIfEligible();
      expect(shownExpired, isFalse);
      expect(controllerExpired.state.adLoadState, AppOpenAdLoadState.expired);
      expect(adExpired.showCalls, 0);
      expect(adExpired.disposeCalls, 1);
      controllerExpired.dispose();

      now = DateTime.utc(2026, 12, 20, 8, 0, 0);
      final adExactBoundary = _FakeAppOpenAdClient();
      final controllerBoundary = MonetizationController(
        config: const AppConfig(
          monetizationEnabled: true,
          adMobAppOpenAdUnitId: _validAdUnitId,
        ),
        entitlementStore: _FakeEntitlementStore(),
        consentClient: _FakeConsentClient(status: ConsentStatus.notRequired),
        appOpenAdClient: adExactBoundary,
        billingClient: _FakeBillingClient(),
        clock: () => now,
      );

      await controllerBoundary.initialize(autoShowColdStartAd: false);
      now = now.add(const Duration(hours: 4));
      final shownBoundary = await controllerBoundary.showColdStartAdIfEligible();
      expect(shownBoundary, isTrue);
      expect(controllerBoundary.state.adLoadState, AppOpenAdLoadState.dismissed);
      expect(adExactBoundary.showCalls, 1);
      expect(adExactBoundary.disposeCalls, 1);
      controllerBoundary.dispose();
    });

    test('prohíbe mostrar App Open Ad tras pausa/reanudación durante el arranque', () async {
      final ad = _FakeAppOpenAdClient();
      final controller = MonetizationController(
        config: const AppConfig(
          monetizationEnabled: true,
          adMobAppOpenAdUnitId: _validAdUnitId,
        ),
        entitlementStore: _FakeEntitlementStore(),
        consentClient: _FakeConsentClient(status: ConsentStatus.notRequired),
        appOpenAdClient: ad,
        billingClient: _FakeBillingClient(),
      );

      await controller.initialize(autoShowColdStartAd: false);
      expect(controller.state.adLoadState, AppOpenAdLoadState.ready);

      controller.onAppPaused();
      controller.onAppResumed();
      expect(ad.showCalls, 0);

      final shown = await controller.showColdStartAdIfEligible();
      expect(shown, isFalse);
      expect(controller.state.adLoadState, AppOpenAdLoadState.suppressed);
      expect(ad.showCalls, 0);
      expect(ad.disposeCalls, 1);
      controller.dispose();
    });

    test('confirmar remove_ads suprime y ejecuta disposeAd() si había anuncio listo', () async {
      final ad = _FakeAppOpenAdClient();
      final billing = _FakeBillingClient();
      final controller = MonetizationController(
        config: const AppConfig(
          monetizationEnabled: true,
          adMobAppOpenAdUnitId: _validAdUnitId,
        ),
        entitlementStore: _FakeEntitlementStore(),
        consentClient: _FakeConsentClient(status: ConsentStatus.notRequired),
        appOpenAdClient: ad,
        billingClient: billing,
      );

      await controller.initialize(autoShowColdStartAd: false);
      expect(controller.state.adLoadState, AppOpenAdLoadState.ready);
      expect(ad.isAdLoaded, isTrue);

      await controller.purchaseRemoveAds();
      expect(controller.state.removeAds, isTrue);
      expect(controller.state.adLoadState, AppOpenAdLoadState.suppressed);
      expect(ad.isAdLoaded, isFalse);
      expect(ad.disposeCalls, 1);

      final shown = await controller.showColdStartAdIfEligible();
      expect(shown, isFalse);
      expect(ad.showCalls, 0);
      controller.dispose();
    });

    test('compra remove_ads es single-flight ante doble toque concurrente', () async {
      final billing = _FakeBillingClient();
      final buyCompleter = Completer<BillingPurchaseStatus>();
      billing.buyCompleter = buyCompleter;

      final controller = MonetizationController(
        config: const AppConfig(
          monetizationEnabled: true,
          removeAdsProductId: '   ',
        ),
        entitlementStore: _FakeEntitlementStore(),
        consentClient: _FakeConsentClient(),
        appOpenAdClient: _FakeAppOpenAdClient(),
        billingClient: billing,
      );

      await controller.initialize();

      final first = controller.purchaseRemoveAds();
      expect(controller.state.isPurchaseInFlight, isTrue);
      final second = controller.purchaseRemoveAds();
      await second;

      expect(billing.buyCalls, 1);
      expect(billing.boughtProductIds.single, 'remove_ads');

      buyCompleter.complete(BillingPurchaseStatus.canceled);
      await first;

      expect(controller.state.isPurchaseInFlight, isFalse);
      expect(controller.state.removeAds, isFalse);
      expect(
        controller.state.statusMessage,
        MonetizationErrorMessages.canceled,
      );

      billing.buyCompleter = null;
      billing.buyResult = BillingPurchaseStatus.purchased;
      await controller.purchaseRemoveAds();
      expect(billing.buyCalls, 2);
      expect(controller.state.removeAds, isTrue);

      controller.dispose();
    });

    test('otorga remove_ads únicamente para purchased o restored', () async {
      for (final status in BillingPurchaseStatus.values) {
        final store = _FakeEntitlementStore();
        final billing = _FakeBillingClient()..buyResult = status;
        final controller = MonetizationController(
          config: const AppConfig(monetizationEnabled: true),
          entitlementStore: store,
          consentClient: _FakeConsentClient(),
          appOpenAdClient: _FakeAppOpenAdClient(),
          billingClient: billing,
        );

        await controller.initialize();
        await controller.purchaseRemoveAds();

        final shouldGrant =
            status == BillingPurchaseStatus.purchased ||
            status == BillingPurchaseStatus.restored;
        expect(
          controller.state.removeAds,
          shouldGrant,
          reason: 'Estado $status debe otorgar=$shouldGrant',
        );
        expect(store.current.removeAds, shouldGrant);
        expect(controller.state.lastPurchaseStatus, status);
        expect(
          controller.state.statusMessage,
          MonetizationErrorMessages.forStatus(status),
        );
        controller.dispose();
      }
    });

    test('reintenta completePurchase pendiente en el siguiente arranque (regla de 3 días)', () async {
      final fileStore = InMemoryFileStore();
      final storeSession1 = LocalEntitlementStore(store: fileStore);
      final billing1 = _FakeBillingClient()..completeResult = false;
      final controller1 = MonetizationController(
        config: const AppConfig(monetizationEnabled: true),
        entitlementStore: storeSession1,
        consentClient: _FakeConsentClient(),
        appOpenAdClient: _FakeAppOpenAdClient(),
        billingClient: billing1,
      );

      await controller1.initialize();

      final buyCompleter = Completer<BillingPurchaseStatus>();
      billing1.buyCompleter = buyCompleter;
      final buyFuture = controller1.purchaseRemoveAds();
      await Future<void>.delayed(Duration.zero);

      billing1.emitUpdate(
        const BillingPurchaseUpdate(
          productId: 'otro_producto',
          status: BillingPurchaseStatus.purchased,
          purchaseTokenOrId: 'ignored_tok',
          needsAcknowledge: true,
        ),
      );
      billing1.emitUpdate(
        const BillingPurchaseUpdate(
          productId: 'remove_ads',
          status: BillingPurchaseStatus.purchased,
          purchaseTokenOrId: 'gpa.pending-ack-1',
          needsAcknowledge: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      buyCompleter.complete(BillingPurchaseStatus.purchased);
      await buyFuture;

      expect(billing1.completeCalls, 1);
      expect(controller1.state.removeAds, isTrue);
      expect(controller1.state.entitlement.pendingAcknowledge, isTrue);
      expect(
        controller1.state.entitlement.pendingPurchaseId,
        'gpa.pending-ack-1',
      );
      controller1.dispose();

      final rawJson = jsonDecode((await fileStore.read())!) as Map<String, Object?>;
      expect(rawJson.containsKey('device_id'), isFalse);
      expect(rawJson.containsKey('lat'), isFalse);
      expect(rawJson.containsKey('lng'), isFalse);
      expect(rawJson['pending_acknowledge'], isTrue);
      expect(rawJson['pending_purchase_id'], 'gpa.pending-ack-1');

      final storeSession2 = LocalEntitlementStore(store: fileStore);
      final billing2 = _FakeBillingClient()..completeResult = true;
      final controller2 = MonetizationController(
        config: const AppConfig(monetizationEnabled: true),
        entitlementStore: storeSession2,
        consentClient: _FakeConsentClient(),
        appOpenAdClient: _FakeAppOpenAdClient(),
        billingClient: billing2,
      );

      await controller2.initialize();

      expect(billing2.completeCalls, 1);
      expect(
        billing2.completedPurchases.single.purchaseTokenOrId,
        'gpa.pending-ack-1',
      );
      expect(controller2.state.removeAds, isTrue);
      expect(controller2.state.entitlement.pendingAcknowledge, isFalse);
      expect(controller2.state.entitlement.pendingPurchaseId, isNull);
      controller2.dispose();
    });

    test('reconciliación conservadora preserva entitlement ante error/offline y solo revoca ante revokedByStore', () async {
      final persisted = EntitlementState(
        removeAds: true,
        updatedAt: DateTime.utc(2026, 12, 20, 9, 0),
      );

      final storeOffline = _FakeEntitlementStore(initialState: persisted);
      final billingOffline = _FakeBillingClient()
        ..reconciliationResult = ReconciliationResult.inconclusiveOfflineOrError;
      final controllerOffline = MonetizationController(
        config: const AppConfig(monetizationEnabled: true),
        entitlementStore: storeOffline,
        consentClient: _FakeConsentClient(),
        appOpenAdClient: _FakeAppOpenAdClient(),
        billingClient: billingOffline,
      );
      await controllerOffline.initialize();
      expect(controllerOffline.state.removeAds, isTrue);
      expect(storeOffline.current.removeAds, isTrue);
      controllerOffline.dispose();

      final storeThrow = _FakeEntitlementStore(initialState: persisted);
      final billingThrow = _FakeBillingClient()
        ..reconcileError = Exception('network error');
      final controllerThrow = MonetizationController(
        config: const AppConfig(monetizationEnabled: true),
        entitlementStore: storeThrow,
        consentClient: _FakeConsentClient(),
        appOpenAdClient: _FakeAppOpenAdClient(),
        billingClient: billingThrow,
      );
      await controllerThrow.initialize();
      expect(controllerThrow.state.removeAds, isTrue);
      expect(storeThrow.current.removeAds, isTrue);
      controllerThrow.dispose();

      final storeUnavailable = _FakeEntitlementStore(initialState: persisted);
      final billingUnavailable = _FakeBillingClient()..storeAvailable = false;
      final controllerUnavailable = MonetizationController(
        config: const AppConfig(monetizationEnabled: true),
        entitlementStore: storeUnavailable,
        consentClient: _FakeConsentClient(),
        appOpenAdClient: _FakeAppOpenAdClient(),
        billingClient: billingUnavailable,
      );
      await controllerUnavailable.initialize();
      expect(controllerUnavailable.state.removeAds, isTrue);
      expect(billingUnavailable.reconcileCalls, 0);
      controllerUnavailable.dispose();

      final storeRevoked = _FakeEntitlementStore(initialState: persisted);
      final billingRevoked = _FakeBillingClient()
        ..reconciliationResult = ReconciliationResult.revokedByStore;
      final controllerRevoked = MonetizationController(
        config: const AppConfig(monetizationEnabled: true),
        entitlementStore: storeRevoked,
        consentClient: _FakeConsentClient(),
        appOpenAdClient: _FakeAppOpenAdClient(),
        billingClient: billingRevoked,
      );
      await controllerRevoked.initialize();
      expect(controllerRevoked.state.removeAds, isFalse);
      expect(storeRevoked.current.removeAds, isFalse);
      controllerRevoked.dispose();
    });

    test('reconciliación obsoleta (revokedByStore) no revoca una compra recién confirmada en la sesión', () async {
      final store = _FakeEntitlementStore(
        initialState: const EntitlementState(removeAds: true),
      );
      final billing = _FakeBillingClient();
      final reconcileCompleter = Completer<ReconciliationResult>();
      billing.reconcileCompleter = reconcileCompleter;

      final controller = MonetizationController(
        config: const AppConfig(monetizationEnabled: true),
        entitlementStore: store,
        consentClient: _FakeConsentClient(),
        appOpenAdClient: _FakeAppOpenAdClient(),
        billingClient: billing,
      );

      final initFuture = controller.initialize();
      await Future<void>.delayed(Duration.zero);

      billing.emitUpdate(
        const BillingPurchaseUpdate(
          productId: 'remove_ads',
          status: BillingPurchaseStatus.purchased,
          purchaseTokenOrId: 'fresh-tok',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      reconcileCompleter.complete(ReconciliationResult.revokedByStore);
      await initFuture;

      expect(controller.state.removeAds, isTrue);
      expect(store.current.removeAds, isTrue);
      controller.dispose();
    });
  });

  group('MonetizationSheet', () {
    testWidgets('no renderiza UI cuando MONETIZATION_ENABLED == false', (tester) async {
      final controller = MonetizationController(
        config: const AppConfig(monetizationEnabled: false),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: BumpoelecTheme.light(),
          home: Scaffold(
            body: MonetizationSheet(controller: controller),
          ),
        ),
      );

      expect(find.byKey(const Key('monetization-sheet')), findsNothing);
      expect(find.text('Quitar anuncios'), findsNothing);
      expect(find.text('Restaurar compras'), findsNothing);
      controller.dispose();
    });

    testWidgets('renderiza precio, controles >= 48x48 dp, mensajes en español y estado desactivado', (tester) async {
      final store = _FakeEntitlementStore();
      final billing = _FakeBillingClient();
      final controller = MonetizationController(
        config: const AppConfig(monetizationEnabled: true),
        entitlementStore: store,
        consentClient: _FakeConsentClient(),
        appOpenAdClient: _FakeAppOpenAdClient(),
        billingClient: billing,
      );
      await controller.initialize();

      for (final theme in <ThemeData>[
        BumpoelecTheme.light(),
        BumpoelecTheme.dark(),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: MonetizationSheet(
                  controller: controller,
                  onClose: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('monetization-sheet')), findsOneWidget);
        expect(find.textContaining(r'$2,99'), findsOneWidget);
        expect(find.text('Quitar anuncios'), findsAtLeastNWidgets(1));
        expect(find.text('Restaurar compras'), findsOneWidget);

        final buySize = tester.getSize(
          find.byKey(const Key('monetization-buy-button')),
        );
        final restoreSize = tester.getSize(
          find.byKey(const Key('monetization-restore-button')),
        );
        final closeSize = tester.getSize(
          find.byKey(const Key('monetization-sheet-close-button')),
        );
        expect(buySize.height, greaterThanOrEqualTo(48));
        expect(buySize.width, greaterThanOrEqualTo(48));
        expect(restoreSize.height, greaterThanOrEqualTo(48));
        expect(restoreSize.width, greaterThanOrEqualTo(48));
        expect(closeSize.height, greaterThanOrEqualTo(48));
        expect(closeSize.width, greaterThanOrEqualTo(48));
      }

      billing.buyResult = BillingPurchaseStatus.pending;
      await tester.tap(find.byKey(const Key('monetization-buy-button')));
      await tester.pumpAndSettle();
      expect(find.text(MonetizationErrorMessages.pending), findsOneWidget);

      for (final status in <BillingPurchaseStatus>[
        BillingPurchaseStatus.canceled,
        BillingPurchaseStatus.alreadyOwned,
        BillingPurchaseStatus.offline,
        BillingPurchaseStatus.error,
      ]) {
        billing.buyResult = status;
        await tester.tap(find.byKey(const Key('monetization-buy-button')));
        await tester.pumpAndSettle();
        expect(
          find.text(MonetizationErrorMessages.forStatus(status)),
          findsOneWidget,
        );
      }

      billing.buyResult = BillingPurchaseStatus.purchased;
      await tester.tap(find.byKey(const Key('monetization-buy-button')));
      await tester.pumpAndSettle();
      expect(find.text('Anuncios desactivados'), findsOneWidget);
      expect(find.text(MonetizationErrorMessages.purchased), findsOneWidget);
      expect(find.byKey(const Key('monetization-buy-button')), findsNothing);

      controller.dispose();
    });

    testWidgets('muestra estado de tienda no disponible y cumple contraste WCAG AA', (tester) async {
      final billing = _FakeBillingClient()..storeAvailable = false;
      final controller = MonetizationController(
        config: const AppConfig(monetizationEnabled: true),
        entitlementStore: _FakeEntitlementStore(),
        consentClient: _FakeConsentClient(),
        appOpenAdClient: _FakeAppOpenAdClient(),
        billingClient: billing,
      );
      await controller.initialize();

      for (final theme in <ThemeData>[
        BumpoelecTheme.light(),
        BumpoelecTheme.dark(),
      ]) {
        final palette =
            theme.extension<BumpoelecStatusPalette>() ??
            BumpoelecTheme.statusPalette(theme.brightness);
        final scheme = theme.colorScheme;
        expect(
          BumpoelecTheme.contrastRatio(scheme.onSurface, scheme.surface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(
            scheme.onSurfaceVariant,
            scheme.surfaceContainerHighest,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(
            palette.conLuz.badgeFgColor,
            palette.conLuz.badgeBgColor,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(
            palette.sinLuzProbable.badgeFgColor,
            palette.sinLuzProbable.badgeBgColor,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(
            palette.sinLuzConfirmado.badgeFgColor,
            palette.sinLuzConfirmado.badgeBgColor,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          BumpoelecTheme.contrastRatio(
            scheme.onPrimaryContainer,
            scheme.primaryContainer,
          ),
          greaterThanOrEqualTo(4.5),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: MonetizationSheet(controller: controller),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(MonetizationErrorMessages.storeUnavailable),
          findsOneWidget,
        );
      }

      billing.restoreResult = BillingPurchaseStatus.restored;
      billing.storeAvailable = true;
      await tester.tap(find.byKey(const Key('monetization-restore-button')));
      await tester.pumpAndSettle();
      expect(find.text(MonetizationErrorMessages.restored), findsOneWidget);
      expect(find.text('Anuncios desactivados'), findsOneWidget);

      controller.dispose();
    });
  });
}
