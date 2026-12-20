import 'dart:async';

import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/monetization/local_entitlement_store.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_models.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_ports.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;

/// Orquestador del ciclo de vida de monetización (App Open Ad + `remove_ads`).
///
/// Cuando `config.monetizationEnabled == false`, garantiza cero llamadas a
/// almacén local, consentimiento, anuncios y facturación, cero suscripciones,
/// cero tráfico de red y cero UI.
class MonetizationController extends ChangeNotifier {
  /// Crea un orquestador desacoplado sobre puertos inyectables.
  MonetizationController({
    required AppConfig config,
    EntitlementStore? entitlementStore,
    ConsentClient? consentClient,
    AppOpenAdClient? appOpenAdClient,
    BillingClient? billingClient,
    DateTime Function()? clock,
    Duration startupTimeout = maxStartupTimeout,
  }) : _config = config,
       _entitlementStore = entitlementStore ?? LocalEntitlementStore(),
       _consentClient = consentClient ?? const NoOpConsentClient(),
       _appOpenAdClient = appOpenAdClient ?? const NoOpAppOpenAdClient(),
       _billingClient = billingClient ?? const NoOpBillingClient(),
       _clock = clock ?? DateTime.now,
       _effectiveStartupTimeout = _clampStartupTimeout(startupTimeout),
       _state = config.monetizationEnabled
           ? const MonetizationUiState(enabled: true)
           : const MonetizationUiState.disabled();

  /// Ventana máxima permitida de espera para el App Open Ad en arranque en frío.
  static const Duration maxStartupTimeout = Duration(seconds: 4);

  /// Vigencia máxima de un App Open Ad cargado en memoria (regla de AdMob).
  static const Duration maxAdAge = Duration(hours: 4);

  final AppConfig _config;
  final EntitlementStore _entitlementStore;
  final ConsentClient _consentClient;
  final AppOpenAdClient _appOpenAdClient;
  final BillingClient _billingClient;
  final DateTime Function() _clock;
  final Duration _effectiveStartupTimeout;

  MonetizationUiState _state;
  StreamSubscription<BillingPurchaseUpdate>? _purchaseSubscription;
  Timer? _startupTimer;
  Completer<void>? _adWaitCancelCompleter;

  bool _disposed = false;
  bool _initializeStarted = false;
  bool _startupTimedOut = false;
  bool _userInteracted = false;
  bool _isAppInBackground = false;
  bool _pausedDuringStartup = false;
  bool _coldStartAdAttempted = false;
  bool _isPurchaseInFlight = false;
  bool _isRestoring = false;
  bool _isLoadingProduct = false;
  DateTime? _adLoadedAt;
  int _entitlementGeneration = 0;

  /// Indica si la monetización está habilitada en la compilación actual.
  bool get isEnabled => _config.monetizationEnabled;

  /// Identificador de producto no consumible (`remove_ads` por defecto).
  String get productId => _config.removeAdsProductId;

  /// Snapshot inmutable actual del estado de monetización para la UI.
  MonetizationUiState get state => _state;

  /// Ejecuta el flujo de arranque en frío de monetización una sola vez.
  ///
  /// Cuando [autoShowColdStartAd] es `true` (valor por defecto en producción),
  /// intenta mostrar el único App Open Ad inmediatamente al terminar de cargar
  /// dentro del presupuesto `<= 4 s`.
  Future<void> initialize({bool autoShowColdStartAd = true}) async {
    if (!isEnabled || _disposed || _initializeStarted) {
      return;
    }
    _initializeStarted = true;

    // RF-12.1: leer SIEMPRE el entitlement local antes de UMP o AdMob.
    final persisted = await _loadEntitlementSafely();
    if (_disposed) {
      return;
    }

    _state = _state.copyWith(entitlement: persisted);
    _notify();

    _subscribeToPurchaseUpdates();

    if (persisted.removeAds) {
      _suppressAds();
      await _syncStoreAndReconcile();
      return;
    }

    await Future.wait<void>(<Future<void>>[
      _runColdStartAdFlow(autoShowColdStartAd: autoShowColdStartAd),
      _syncStoreAndReconcile(),
    ]);
  }

  /// Muestra el App Open Ad precargado en arranque en frío si sigue vigente.
  Future<bool> showColdStartAdIfEligible() async {
    if (!isEnabled || _disposed) {
      return false;
    }
    if (_coldStartAdAttempted ||
        _state.removeAds ||
        _userInteracted ||
        _isAppInBackground ||
        _pausedDuringStartup ||
        _startupTimedOut) {
      if (_appOpenAdClient.isAdLoaded) {
        _disposeAdSafely();
      }
      if (!_coldStartAdAttempted &&
          _state.adLoadState != AppOpenAdLoadState.dismissed &&
          _state.adLoadState != AppOpenAdLoadState.expired) {
        _state = _state.copyWith(adLoadState: AppOpenAdLoadState.suppressed);
        _notify();
      }
      return false;
    }

    if (_state.adLoadState != AppOpenAdLoadState.ready ||
        !_appOpenAdClient.isAdLoaded) {
      return false;
    }

    final loadedAt = _adLoadedAt;
    if (loadedAt == null || _clock().toUtc().difference(loadedAt) > maxAdAge) {
      _coldStartAdAttempted = true;
      _adLoadedAt = null;
      _disposeAdSafely();
      _state = _state.copyWith(adLoadState: AppOpenAdLoadState.expired);
      _notify();
      return false;
    }

    _coldStartAdAttempted = true;
    _cancelStartupTimer();
    _state = _state.copyWith(adLoadState: AppOpenAdLoadState.showing);
    _notify();

    bool shown = false;
    try {
      shown = await _appOpenAdClient.showAd();
    } on Object {
      shown = false;
    } finally {
      _adLoadedAt = null;
      _disposeAdSafely();
    }

    if (_disposed) {
      return shown;
    }

    _state = _state.copyWith(
      adLoadState: shown
          ? AppOpenAdLoadState.dismissed
          : AppOpenAdLoadState.failed,
    );
    _notify();
    return shown;
  }

  /// Registra que el usuario ya interactuó con la app y suprime el anuncio.
  void markUserInteracted() {
    if (!isEnabled || _disposed) {
      return;
    }
    _userInteracted = true;

    if (_state.adLoadState == AppOpenAdLoadState.idle ||
        _state.adLoadState == AppOpenAdLoadState.loading ||
        _state.adLoadState == AppOpenAdLoadState.ready) {
      _suppressAds();
    }
  }

  /// Notifica paso a segundo plano; impide exhibir un anuncio al regresar.
  void onAppPaused() {
    if (!isEnabled || _disposed) {
      return;
    }
    _isAppInBackground = true;
    _pausedDuringStartup = true;
    if (_state.adLoadState == AppOpenAdLoadState.loading ||
        _state.adLoadState == AppOpenAdLoadState.ready) {
      _suppressAds();
    }
  }

  /// Notifica reanudación de la app. Jamás carga ni muestra anuncios.
  void onAppResumed() {
    if (!isEnabled || _disposed) {
      return;
    }
    _isAppInBackground = false;
  }

  /// Consulta disponibilidad y precio del producto `REMOVE_ADS_PRODUCT_ID`.
  Future<void> refreshProductInfo() async {
    if (!isEnabled || _disposed || _isLoadingProduct) {
      return;
    }
    _isLoadingProduct = true;
    _state = _state.copyWith(isLoadingProduct: true);
    _notify();

    try {
      final storeAvailable = await _safeIsStoreAvailable();
      if (_disposed) {
        return;
      }
      if (!storeAvailable) {
        _state = _state.copyWith(
          isStoreAvailable: false,
          clearProductInfo: true,
        );
        return;
      }
      final info = await _safeQueryProduct();
      if (_disposed) {
        return;
      }
      _state = _state.copyWith(
        isStoreAvailable: true,
        productInfo: info,
        clearProductInfo: info == null,
      );
    } finally {
      _isLoadingProduct = false;
      if (!_disposed) {
        _state = _state.copyWith(isLoadingProduct: false);
        _notify();
      }
    }
  }

  /// Inicia la compra única no consumible `remove_ads` con bloqueo single-flight.
  Future<void> purchaseRemoveAds() async {
    if (!isEnabled || _disposed || _isPurchaseInFlight) {
      return;
    }
    if (_state.removeAds) {
      _state = _state.copyWith(
        lastPurchaseStatus: BillingPurchaseStatus.purchased,
        statusMessage: MonetizationErrorMessages.purchased,
      );
      _notify();
      return;
    }

    _isPurchaseInFlight = true;
    _state = _state.copyWith(isPurchaseInFlight: true, clearStatusMessage: true);
    _notify();

    try {
      final storeAvailable = await _safeIsStoreAvailable();
      if (_disposed) {
        return;
      }
      if (!storeAvailable) {
        _state = _state.copyWith(
          isStoreAvailable: false,
          lastPurchaseStatus: BillingPurchaseStatus.storeUnavailable,
          statusMessage: MonetizationErrorMessages.storeUnavailable,
        );
        return;
      }

      BillingPurchaseStatus status;
      try {
        status = await _billingClient.buyNonConsumable(productId);
      } on Object {
        status = BillingPurchaseStatus.error;
      }
      if (_disposed) {
        return;
      }

      await _applyPurchaseStatus(status);
    } finally {
      _isPurchaseInFlight = false;
      if (!_disposed) {
        _state = _state.copyWith(isPurchaseInFlight: false);
        _notify();
      }
    }
  }

  /// Restaura compras previas no consumibles de `remove_ads`.
  Future<void> restorePurchases() async {
    if (!isEnabled || _disposed || _isRestoring || _isPurchaseInFlight) {
      return;
    }

    _isRestoring = true;
    _state = _state.copyWith(isRestoring: true, clearStatusMessage: true);
    _notify();

    try {
      final storeAvailable = await _safeIsStoreAvailable();
      if (_disposed) {
        return;
      }
      if (!storeAvailable) {
        _state = _state.copyWith(
          isStoreAvailable: false,
          lastPurchaseStatus: BillingPurchaseStatus.storeUnavailable,
          statusMessage: MonetizationErrorMessages.storeUnavailable,
        );
        return;
      }

      BillingPurchaseStatus status;
      try {
        status = await _billingClient.restorePurchases(productId);
      } on Object {
        status = BillingPurchaseStatus.error;
      }
      if (_disposed) {
        return;
      }

      await _applyPurchaseStatus(status);
    } finally {
      _isRestoring = false;
      if (!_disposed) {
        _state = _state.copyWith(isRestoring: false);
        _notify();
      }
    }
  }

  Future<void> _runColdStartAdFlow({required bool autoShowColdStartAd}) async {
    if (_shouldAbortAdFlow()) {
      _suppressAds();
      return;
    }

    if (!_config.hasValidAppOpenAdUnitId) {
      _suppressAds();
      return;
    }

    final cancelCompleter = Completer<void>();
    _adWaitCancelCompleter = cancelCompleter;
    _startupTimer = Timer(_effectiveStartupTimeout, () {
      _startupTimedOut = true;
      _completeAdWaitCancel();
      _suppressAds();
    });

    try {
      ConsentStatus consentStatus;
      try {
        final resolved = await Future.any<ConsentStatus?>(
          <Future<ConsentStatus?>>[
            _safeResolveConsent(_effectiveStartupTimeout),
            cancelCompleter.future.then((_) => null),
          ],
        );
        if (resolved == null) {
          _suppressAds();
          return;
        }
        consentStatus = resolved;
      } on Object {
        consentStatus = ConsentStatus.error;
      }

      if (_disposed) {
        return;
      }
      _state = _state.copyWith(consentStatus: consentStatus);
      _notify();

      if (_shouldAbortAdFlow() || !_canLoadAdForConsent(consentStatus)) {
        _suppressAds();
        return;
      }

      _state = _state.copyWith(adLoadState: AppOpenAdLoadState.loading);
      _notify();

      final loadFuture = _safeLoadAd(_config.adMobAppOpenAdUnitId);
      unawaited(
        loadFuture.then((loaded) {
          if (loaded &&
              (_disposed ||
                  _startupTimedOut ||
                  _userInteracted ||
                  _state.removeAds ||
                  _pausedDuringStartup)) {
            _disposeAdSafely();
          }
        }),
      );

      final loaded = await Future.any<bool?>(<Future<bool?>>[
        loadFuture,
        cancelCompleter.future.then((_) => null),
      ]);

      if (_disposed) {
        return;
      }

      if (loaded == null || _shouldAbortAdFlow()) {
        if (_appOpenAdClient.isAdLoaded) {
          _disposeAdSafely();
        }
        _suppressAds();
        return;
      }

      _cancelStartupTimer();

      if (!loaded) {
        _coldStartAdAttempted = true;
        _disposeAdSafely();
        _state = _state.copyWith(adLoadState: AppOpenAdLoadState.failed);
        _notify();
        return;
      }

      _adLoadedAt = _clock().toUtc();
      _state = _state.copyWith(adLoadState: AppOpenAdLoadState.ready);
      _notify();

      if (autoShowColdStartAd) {
        await showColdStartAdIfEligible();
      }
    } finally {
      _cancelStartupTimer();
      if (identical(_adWaitCancelCompleter, cancelCompleter)) {
        _adWaitCancelCompleter = null;
      }
    }
  }

  Future<void> _syncStoreAndReconcile() async {
    final generationAtStart = _entitlementGeneration;

    final storeAvailable = await _safeIsStoreAvailable();
    if (_disposed) {
      return;
    }
    _state = _state.copyWith(isStoreAvailable: storeAvailable);
    _notify();

    if (!storeAvailable) {
      return;
    }

    if (_state.entitlement.pendingAcknowledge) {
      await _retryAcknowledge(
        BillingPurchaseUpdate(
          productId: productId,
          status: BillingPurchaseStatus.purchased,
          purchaseTokenOrId: _state.entitlement.pendingPurchaseId,
          needsAcknowledge: true,
        ),
      );
      if (_disposed) {
        return;
      }
    }

    final reconciliation = await _safeReconcileEntitlement();
    if (_disposed) {
      return;
    }

    switch (reconciliation) {
      case ReconciliationResult.activeEntitlement:
        if (!_state.entitlement.removeAds) {
          await _grantEntitlement();
        }
      case ReconciliationResult.revokedByStore:
        if (_entitlementGeneration == generationAtStart &&
            (_state.entitlement.removeAds ||
                _state.entitlement.pendingAcknowledge)) {
          await _revokeEntitlement();
        }
      case ReconciliationResult.inconclusiveOfflineOrError:
        break;
    }

    if (_disposed) {
      return;
    }

    if (!_state.entitlement.removeAds) {
      final info = await _safeQueryProduct();
      if (_disposed) {
        return;
      }
      _state = _state.copyWith(
        productInfo: info,
        clearProductInfo: info == null,
      );
      _notify();
    }
  }

  void _subscribeToPurchaseUpdates() {
    _purchaseSubscription ??= _billingClient.purchaseUpdates.listen(
      (update) {
        unawaited(_handlePurchaseUpdate(update));
      },
      onError: (Object _) {
        // Los errores del stream se absorben sin tumbar el proceso.
      },
    );
  }

  Future<void> _handlePurchaseUpdate(BillingPurchaseUpdate update) async {
    if (_disposed || !isEnabled || update.productId != productId) {
      return;
    }

    final isGrantStatus =
        update.status == BillingPurchaseStatus.purchased ||
        update.status == BillingPurchaseStatus.restored;

    if (isGrantStatus) {
      await _grantEntitlement(
        needsAcknowledge: update.needsAcknowledge ? true : null,
        purchaseTokenOrId: update.purchaseTokenOrId,
        lastStatus: update.status,
      );
      if (update.needsAcknowledge && !_disposed) {
        await _retryAcknowledge(update);
      }
      return;
    }

    _state = _state.copyWith(
      lastPurchaseStatus: update.status,
      statusMessage: MonetizationErrorMessages.forStatus(update.status),
    );
    _notify();
  }

  Future<void> _applyPurchaseStatus(BillingPurchaseStatus status) async {
    if (status == BillingPurchaseStatus.purchased ||
        status == BillingPurchaseStatus.restored) {
      await _grantEntitlement(lastStatus: status);
      return;
    }

    _state = _state.copyWith(
      isStoreAvailable: status == BillingPurchaseStatus.storeUnavailable
          ? false
          : _state.isStoreAvailable,
      lastPurchaseStatus: status,
      statusMessage: MonetizationErrorMessages.forStatus(status),
    );
    _notify();
  }

  Future<void> _grantEntitlement({
    bool? needsAcknowledge,
    String? purchaseTokenOrId,
    BillingPurchaseStatus? lastStatus,
  }) async {
    _entitlementGeneration++;
    final current = _state.entitlement;
    final nextPendingAck = needsAcknowledge ?? current.pendingAcknowledge;
    final nextPendingPurchaseId = needsAcknowledge == true
        ? (purchaseTokenOrId ?? current.pendingPurchaseId)
        : (needsAcknowledge == false ? null : current.pendingPurchaseId);

    final updated = EntitlementState(
      removeAds: true,
      pendingAcknowledge: nextPendingAck,
      pendingPurchaseId: nextPendingPurchaseId,
      updatedAt: _clock().toUtc(),
    );

    _suppressAds();
    _state = _state.copyWith(
      entitlement: updated,
      lastPurchaseStatus: lastStatus ?? _state.lastPurchaseStatus,
      statusMessage: lastStatus != null
          ? MonetizationErrorMessages.forStatus(lastStatus)
          : _state.statusMessage,
    );
    _notify();

    await _saveEntitlementSafely(updated);
  }

  Future<void> _revokeEntitlement() async {
    _entitlementGeneration++;
    final revoked = EntitlementState(
      removeAds: false,
      pendingAcknowledge: false,
      updatedAt: _clock().toUtc(),
    );
    _state = _state.copyWith(entitlement: revoked);
    _notify();
    await _saveEntitlementSafely(revoked);
  }

  Future<void> _retryAcknowledge(BillingPurchaseUpdate purchase) async {
    bool completed = false;
    try {
      completed = await _billingClient.completePurchase(purchase);
    } on Object {
      completed = false;
    }

    if (!completed || _disposed) {
      return;
    }

    final cleared = _state.entitlement.copyWith(
      pendingAcknowledge: false,
      clearPendingPurchaseId: true,
      updatedAt: _clock().toUtc(),
    );
    _state = _state.copyWith(entitlement: cleared);
    _notify();
    await _saveEntitlementSafely(cleared);
  }

  void _suppressAds() {
    _coldStartAdAttempted = true;
    _adLoadedAt = null;
    _cancelStartupTimer();
    _completeAdWaitCancel();
    if (_appOpenAdClient.isAdLoaded) {
      _disposeAdSafely();
    }
    if (_state.adLoadState != AppOpenAdLoadState.suppressed &&
        _state.adLoadState != AppOpenAdLoadState.dismissed &&
        _state.adLoadState != AppOpenAdLoadState.expired) {
      _state = _state.copyWith(adLoadState: AppOpenAdLoadState.suppressed);
      _notify();
    }
  }

  bool _shouldAbortAdFlow() =>
      _disposed ||
      _coldStartAdAttempted ||
      _startupTimedOut ||
      _userInteracted ||
      _isAppInBackground ||
      _pausedDuringStartup ||
      _state.removeAds;

  static bool _canLoadAdForConsent(ConsentStatus status) =>
      status == ConsentStatus.obtained || status == ConsentStatus.notRequired;

  void _completeAdWaitCancel() {
    final completer = _adWaitCancelCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void _cancelStartupTimer() {
    _startupTimer?.cancel();
    _startupTimer = null;
  }

  Future<EntitlementState> _loadEntitlementSafely() async {
    try {
      return await _entitlementStore.load();
    } on Object {
      return const EntitlementState();
    }
  }

  Future<void> _saveEntitlementSafely(EntitlementState entitlement) async {
    try {
      await _entitlementStore.save(entitlement);
    } on Object {
      // Degradación segura en memoria si falla el almacén local.
    }
  }

  Future<ConsentStatus> _safeResolveConsent(Duration timeout) async {
    try {
      return await _consentClient.resolveConsent(timeout: timeout);
    } on Object {
      return ConsentStatus.error;
    }
  }

  Future<bool> _safeLoadAd(String adUnitId) async {
    try {
      return await _appOpenAdClient.loadAd(adUnitId: adUnitId);
    } on Object {
      return false;
    }
  }

  Future<bool> _safeIsStoreAvailable() async {
    try {
      return await _billingClient.isStoreAvailable();
    } on Object {
      return false;
    }
  }

  Future<PurchaseProductInfo?> _safeQueryProduct() async {
    try {
      return await _billingClient.queryProduct(productId);
    } on Object {
      return null;
    }
  }

  Future<ReconciliationResult> _safeReconcileEntitlement() async {
    try {
      return await _billingClient.reconcileEntitlement(productId);
    } on Object {
      return ReconciliationResult.inconclusiveOfflineOrError;
    }
  }

  void _disposeAdSafely() {
    try {
      _appOpenAdClient.disposeAd();
    } on Object {
      // Evitar propagar errores de liberación de recursos externos.
    }
  }

  static Duration _clampStartupTimeout(Duration requested) {
    if (requested <= Duration.zero) {
      return maxStartupTimeout;
    }
    return requested > maxStartupTimeout ? maxStartupTimeout : requested;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _cancelStartupTimer();
    _completeAdWaitCancel();
    if (isEnabled) {
      final sub = _purchaseSubscription;
      _purchaseSubscription = null;
      if (sub != null) {
        unawaited(sub.cancel());
      }
      _disposeAdSafely();
      try {
        _billingClient.dispose();
      } on Object {
        // Evitar propagar errores al cerrar el cliente de facturación.
      }
    }
    super.dispose();
  }
}
