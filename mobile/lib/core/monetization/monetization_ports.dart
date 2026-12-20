import 'package:bumpoelec_mobile/core/monetization/monetization_models.dart';

/// Puerto desacoplado para resolver consentimiento regional (UMP).
abstract interface class ConsentClient {
  /// Resuelve el consentimiento dentro de la ventana máxima [timeout].
  Future<ConsentStatus> resolveConsent({required Duration timeout});
}

/// Puerto desacoplado para cargar y mostrar un único App Open Ad.
abstract interface class AppOpenAdClient {
  /// Indica si existe un anuncio cargado y listo para mostrarse.
  bool get isAdLoaded;

  /// Solicita la carga del anuncio para [adUnitId].
  Future<bool> loadAd({required String adUnitId});

  /// Muestra el anuncio previamente cargado y retorna si llegó a exhibirse.
  Future<bool> showAd();

  /// Libera explícitamente cualquier referencia nativa o en memoria del anuncio.
  void disposeAd();
}

/// Puerto desacoplado para consultar, comprar y reconciliar `remove_ads`.
abstract interface class BillingClient {
  /// Flujo de actualizaciones emitidas por la tienda durante la sesión.
  Stream<BillingPurchaseUpdate> get purchaseUpdates;

  /// Verifica si el servicio de tienda está disponible en el dispositivo.
  Future<bool> isStoreAvailable();

  /// Consulta disponibilidad, título y precio formateado de [productId].
  Future<PurchaseProductInfo?> queryProduct(String productId);

  /// Inicia el flujo de compra única no consumible para [productId].
  Future<BillingPurchaseStatus> buyNonConsumable(String productId);

  /// Restaura compras previas no consumibles para [productId].
  Future<BillingPurchaseStatus> restorePurchases(String productId);

  /// Confirma (*acknowledge*) una compra pendiente para evitar auto-reembolso.
  Future<bool> completePurchase(BillingPurchaseUpdate purchase);

  /// Reconcilia contra la tienda el estado vigente del producto [productId].
  Future<ReconciliationResult> reconcileEntitlement(String productId);

  /// Libera recursos o suscripciones del cliente de facturación.
  void dispose();
}

/// Puerto desacoplado de persistencia local para el *entitlement* `remove_ads`.
abstract interface class EntitlementStore {
  /// Carga y valida el estado persistido del derecho local.
  Future<EntitlementState> load();

  /// Persiste de forma atómica [state], retornando `false` si degrada a memoria.
  Future<bool> save(EntitlementState state);

  /// Limpia completamente el estado local y persistido.
  Future<void> clear();
}

/// Implementación *no-op* de [ConsentClient] para compilaciones desactivadas.
class NoOpConsentClient implements ConsentClient {
  /// Crea un cliente *no-op* de consentimiento sin red ni SDK nativo.
  const NoOpConsentClient();

  @override
  Future<ConsentStatus> resolveConsent({required Duration timeout}) async =>
      ConsentStatus.notRequired;
}

/// Implementación *no-op* de [AppOpenAdClient] sin SDK nativo ni red.
class NoOpAppOpenAdClient implements AppOpenAdClient {
  /// Crea un cliente *no-op* de App Open Ad.
  const NoOpAppOpenAdClient();

  @override
  bool get isAdLoaded => false;

  @override
  Future<bool> loadAd({required String adUnitId}) async => false;

  @override
  Future<bool> showAd() async => false;

  @override
  void disposeAd() {}
}

/// Implementación *no-op* de [BillingClient] sin streams activos ni red.
class NoOpBillingClient implements BillingClient {
  /// Crea un cliente *no-op* de facturación.
  const NoOpBillingClient();

  @override
  Stream<BillingPurchaseUpdate> get purchaseUpdates =>
      const Stream<BillingPurchaseUpdate>.empty();

  @override
  Future<bool> isStoreAvailable() async => false;

  @override
  Future<PurchaseProductInfo?> queryProduct(String productId) async => null;

  @override
  Future<BillingPurchaseStatus> buyNonConsumable(String productId) async =>
      BillingPurchaseStatus.storeUnavailable;

  @override
  Future<BillingPurchaseStatus> restorePurchases(String productId) async =>
      BillingPurchaseStatus.storeUnavailable;

  @override
  Future<bool> completePurchase(BillingPurchaseUpdate purchase) async =>
      false;

  @override
  Future<ReconciliationResult> reconcileEntitlement(String productId) async =>
      ReconciliationResult.inconclusiveOfflineOrError;

  @override
  void dispose() {}
}
