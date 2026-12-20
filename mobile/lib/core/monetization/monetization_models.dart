import 'package:flutter/foundation.dart' show immutable;

/// Estado del flujo de consentimiento regional (UMP).
enum ConsentStatus {
  notRequired,
  unknown,
  obtained,
  denied,
  timeout,
  error,
}

/// Estado del ciclo de carga y exhibición del App Open Ad en arranque en frío.
enum AppOpenAdLoadState {
  idle,
  loading,
  ready,
  showing,
  dismissed,
  expired,
  suppressed,
  failed,
}

/// Información pública del producto no consumible consultado en la tienda.
@immutable
class PurchaseProductInfo {
  /// Crea un descriptor inmutable de producto en Google Play Billing.
  const PurchaseProductInfo({
    required this.productId,
    required this.formattedPrice,
    required this.title,
    required this.isAvailable,
  });

  final String productId;
  final String formattedPrice;
  final String title;
  final bool isAvailable;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PurchaseProductInfo &&
          productId == other.productId &&
          formattedPrice == other.formattedPrice &&
          title == other.title &&
          isAvailable == other.isAvailable;

  @override
  int get hashCode =>
      Object.hash(productId, formattedPrice, title, isAvailable);
}

/// Resultado de una operación de compra o restauración de `remove_ads`.
enum BillingPurchaseStatus {
  purchased,
  restored,
  pending,
  canceled,
  alreadyOwned,
  storeUnavailable,
  offline,
  error,
}

/// Actualización emitida por el puerto de facturación sin datos personales.
@immutable
class BillingPurchaseUpdate {
  /// Crea una actualización tipada de compra o restauración.
  const BillingPurchaseUpdate({
    required this.productId,
    required this.status,
    this.purchaseTokenOrId,
    this.needsAcknowledge = false,
  });

  final String productId;
  final BillingPurchaseStatus status;
  final String? purchaseTokenOrId;
  final bool needsAcknowledge;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BillingPurchaseUpdate &&
          productId == other.productId &&
          status == other.status &&
          purchaseTokenOrId == other.purchaseTokenOrId &&
          needsAcknowledge == other.needsAcknowledge;

  @override
  int get hashCode =>
      Object.hash(productId, status, purchaseTokenOrId, needsAcknowledge);
}

/// Resultado de reconciliación del *entitlement* local contra la tienda.
enum ReconciliationResult {
  activeEntitlement,
  revokedByStore,
  inconclusiveOfflineOrError,
}

/// Estado persistido localmente del derecho `remove_ads`.
@immutable
class EntitlementState {
  /// Crea un estado inmutable de *entitlement* local.
  const EntitlementState({
    this.removeAds = false,
    this.pendingAcknowledge = false,
    this.pendingPurchaseId,
    this.updatedAt,
  });

  final bool removeAds;
  final bool pendingAcknowledge;
  final String? pendingPurchaseId;
  final DateTime? updatedAt;

  /// Devuelve una copia actualizando solo los campos indicados.
  EntitlementState copyWith({
    bool? removeAds,
    bool? pendingAcknowledge,
    String? pendingPurchaseId,
    bool clearPendingPurchaseId = false,
    DateTime? updatedAt,
    bool clearUpdatedAt = false,
  }) {
    return EntitlementState(
      removeAds: removeAds ?? this.removeAds,
      pendingAcknowledge: pendingAcknowledge ?? this.pendingAcknowledge,
      pendingPurchaseId: clearPendingPurchaseId
          ? null
          : (pendingPurchaseId ?? this.pendingPurchaseId),
      updatedAt: clearUpdatedAt ? null : (updatedAt ?? this.updatedAt),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EntitlementState &&
          removeAds == other.removeAds &&
          pendingAcknowledge == other.pendingAcknowledge &&
          pendingPurchaseId == other.pendingPurchaseId &&
          updatedAt?.toUtc() == other.updatedAt?.toUtc();

  @override
  int get hashCode => Object.hash(
    removeAds,
    pendingAcknowledge,
    pendingPurchaseId,
    updatedAt?.toUtc(),
  );
}

/// Snapshot inmutable de estado de monetización consumido por la UI cuando
/// `MONETIZATION_ENABLED == true`.
@immutable
class MonetizationUiState {
  /// Crea un snapshot completo del estado de monetización.
  const MonetizationUiState({
    this.enabled = false,
    this.entitlement = const EntitlementState(),
    this.adLoadState = AppOpenAdLoadState.idle,
    this.consentStatus = ConsentStatus.unknown,
    this.productInfo,
    this.isStoreAvailable = false,
    this.isLoadingProduct = false,
    this.isPurchaseInFlight = false,
    this.isRestoring = false,
    this.lastPurchaseStatus,
    this.statusMessage,
  });

  /// Snapshot seguro para compilaciones con monetización desactivada.
  const MonetizationUiState.disabled() : this(enabled: false);

  final bool enabled;
  final EntitlementState entitlement;
  final AppOpenAdLoadState adLoadState;
  final ConsentStatus consentStatus;
  final PurchaseProductInfo? productInfo;
  final bool isStoreAvailable;
  final bool isLoadingProduct;
  final bool isPurchaseInFlight;
  final bool isRestoring;
  final BillingPurchaseStatus? lastPurchaseStatus;
  final String? statusMessage;

  /// Indica si el usuario posee el derecho permanente sin anuncios.
  bool get removeAds => entitlement.removeAds;

  /// Devuelve una copia actualizando solo los campos indicados.
  MonetizationUiState copyWith({
    bool? enabled,
    EntitlementState? entitlement,
    AppOpenAdLoadState? adLoadState,
    ConsentStatus? consentStatus,
    PurchaseProductInfo? productInfo,
    bool clearProductInfo = false,
    bool? isStoreAvailable,
    bool? isLoadingProduct,
    bool? isPurchaseInFlight,
    bool? isRestoring,
    BillingPurchaseStatus? lastPurchaseStatus,
    bool clearLastPurchaseStatus = false,
    String? statusMessage,
    bool clearStatusMessage = false,
  }) {
    return MonetizationUiState(
      enabled: enabled ?? this.enabled,
      entitlement: entitlement ?? this.entitlement,
      adLoadState: adLoadState ?? this.adLoadState,
      consentStatus: consentStatus ?? this.consentStatus,
      productInfo: clearProductInfo ? null : (productInfo ?? this.productInfo),
      isStoreAvailable: isStoreAvailable ?? this.isStoreAvailable,
      isLoadingProduct: isLoadingProduct ?? this.isLoadingProduct,
      isPurchaseInFlight: isPurchaseInFlight ?? this.isPurchaseInFlight,
      isRestoring: isRestoring ?? this.isRestoring,
      lastPurchaseStatus: clearLastPurchaseStatus
          ? null
          : (lastPurchaseStatus ?? this.lastPurchaseStatus),
      statusMessage: clearStatusMessage
          ? null
          : (statusMessage ?? this.statusMessage),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MonetizationUiState &&
          enabled == other.enabled &&
          entitlement == other.entitlement &&
          adLoadState == other.adLoadState &&
          consentStatus == other.consentStatus &&
          productInfo == other.productInfo &&
          isStoreAvailable == other.isStoreAvailable &&
          isLoadingProduct == other.isLoadingProduct &&
          isPurchaseInFlight == other.isPurchaseInFlight &&
          isRestoring == other.isRestoring &&
          lastPurchaseStatus == other.lastPurchaseStatus &&
          statusMessage == other.statusMessage;

  @override
  int get hashCode => Object.hash(
    enabled,
    entitlement,
    adLoadState,
    consentStatus,
    productInfo,
    isStoreAvailable,
    isLoadingProduct,
    isPurchaseInFlight,
    isRestoring,
    lastPurchaseStatus,
    statusMessage,
  );
}

/// Tabla cerrada de mensajes seguros en español para estados de compra y tienda.
abstract final class MonetizationErrorMessages {
  static const String purchased = 'Anuncios desactivados permanentemente.';
  static const String restored = 'Compra de "Quitar anuncios" restaurada.';
  static const String pending =
      'Tu compra está pendiente de confirmación en Google Play.';
  static const String canceled =
      'Compra cancelada. No se realizó ningún cargo.';
  static const String alreadyOwned =
      'Ya adquiriste "Quitar anuncios". Usa "Restaurar compras" si aún no se refleja.';
  static const String storeUnavailable =
      'Google Play no está disponible en este momento.';
  static const String offline =
      'Sin conexión a internet. Conéctate e intenta nuevamente.';
  static const String billingError =
      'Ocurrió un error de facturación. Intenta más tarde.';

  /// Retorna el mensaje seguro en español asociado al [status] recibido.
  static String forStatus(BillingPurchaseStatus status) {
    return switch (status) {
      BillingPurchaseStatus.purchased => purchased,
      BillingPurchaseStatus.restored => restored,
      BillingPurchaseStatus.pending => pending,
      BillingPurchaseStatus.canceled => canceled,
      BillingPurchaseStatus.alreadyOwned => alreadyOwned,
      BillingPurchaseStatus.storeUnavailable => storeUnavailable,
      BillingPurchaseStatus.offline => offline,
      BillingPurchaseStatus.error => billingError,
    };
  }
}
