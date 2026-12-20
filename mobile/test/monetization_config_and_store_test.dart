import 'dart:convert';
import 'dart:io';

import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/monetization/local_entitlement_store.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_models.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_ports.dart';
import 'package:flutter_test/flutter_test.dart';

class _FailingKeyValueFileStore implements KeyValueFileStore {
  _FailingKeyValueFileStore({this.failOnWrite = false});

  bool failOnRead = false;
  bool failOnWrite;
  bool failOnClear = false;
  String? _content;
  int clearCalls = 0;

  @override
  Future<String?> read() async {
    if (failOnRead) {
      throw const FileSystemException('Error simulado de lectura');
    }
    return _content;
  }

  @override
  Future<void> write(String value) async {
    if (failOnWrite) {
      throw const FileSystemException('Error simulado de escritura');
    }
    _content = value;
  }

  @override
  Future<void> clear() async {
    clearCalls++;
    if (failOnClear) {
      throw const FileSystemException('Error simulado de borrado');
    }
    _content = null;
  }
}

void main() {
  group('AppConfig monetización', () {
    test('expone valores por defecto seguros y desactivados', () {
      const config = AppConfig();

      expect(config.monetizationEnabled, isFalse);
      expect(config.adMobAppOpenAdUnitId, isEmpty);
      expect(config.adMobAndroidAppId, isEmpty);
      expect(config.removeAdsProductId, 'remove_ads');
      expect(config.hasValidAppOpenAdUnitId, isFalse);
    });

    test('AppConfig.fromEnvironment() resuelve defaults desactivados', () {
      final config = AppConfig.fromEnvironment();

      expect(config.monetizationEnabled, isFalse);
      expect(config.adMobAppOpenAdUnitId, isEmpty);
      expect(config.adMobAndroidAppId, isEmpty);
      expect(config.removeAdsProductId, 'remove_ads');
      expect(config.hasValidAppOpenAdUnitId, isFalse);
    });

    test(
      'REMOVE_ADS_PRODUCT_ID aplica fallback a remove_ads si es vacío o espacios',
      () {
        const empty = AppConfig(removeAdsProductId: '');
        const whitespace = AppConfig(removeAdsProductId: '   \t\n  ');
        const custom = AppConfig(removeAdsProductId: '  bumpoelec_pro  ');

        expect(empty.removeAdsProductId, 'remove_ads');
        expect(whitespace.removeAdsProductId, 'remove_ads');
        expect(custom.removeAdsProductId, 'bumpoelec_pro');
      },
    );

    test(
      'valida formato de ADMOB_APP_OPEN_AD_UNIT_ID solo cuando MONETIZATION_ENABLED es true',
      () {
        const validUnitId = 'ca-app-pub-1234567890123456/1234567890';

        const disabledWithValidId = AppConfig(
          monetizationEnabled: false,
          adMobAppOpenAdUnitId: validUnitId,
        );
        expect(disabledWithValidId.hasValidAppOpenAdUnitId, isFalse);
        expect(AppConfig.isValidAppOpenAdUnitId(validUnitId), isTrue);

        const enabledWithValidId = AppConfig(
          monetizationEnabled: true,
          adMobAppOpenAdUnitId: validUnitId,
        );
        expect(enabledWithValidId.hasValidAppOpenAdUnitId, isTrue);

        const invalidIds = <String>[
          '',
          '   ',
          'ca-app-pub-123456789012345/1234567890',
          'ca-app-pub-12345678901234567/1234567890',
          'ca-app-pub-1234567890123456/123456789',
          'ca-app-pub-1234567890123456/12345678901',
          'ca-app-pub-1234567890123456~1234567890',
          'ca-app-pub-1234567890123456/1234567890 ',
          'invalid-ad-unit',
        ];

        for (final invalidId in invalidIds) {
          final config = AppConfig(
            monetizationEnabled: true,
            adMobAppOpenAdUnitId: invalidId,
          );
          expect(
            config.hasValidAppOpenAdUnitId,
            isFalse,
            reason: 'ID "$invalidId" no debe ser aceptado',
          );
        }
      },
    );
  });

  group('Modelos y adaptadores no-op de monetización', () {
    test('MonetizationErrorMessages cubre todos los estados de compra en español', () {
      for (final status in BillingPurchaseStatus.values) {
        final message = MonetizationErrorMessages.forStatus(status);
        expect(message.trim(), isNotEmpty);
      }

      expect(
        MonetizationErrorMessages.forStatus(BillingPurchaseStatus.pending),
        contains('pendiente'),
      );
      expect(
        MonetizationErrorMessages.forStatus(BillingPurchaseStatus.canceled),
        contains('cancelada'),
      );
      expect(
        MonetizationErrorMessages.forStatus(BillingPurchaseStatus.alreadyOwned),
        contains('adquiriste'),
      );
      expect(
        MonetizationErrorMessages.forStatus(
          BillingPurchaseStatus.storeUnavailable,
        ),
        contains('disponible'),
      );
      expect(
        MonetizationErrorMessages.forStatus(BillingPurchaseStatus.offline),
        contains('conexión'),
      );
      expect(
        MonetizationErrorMessages.forStatus(BillingPurchaseStatus.error),
        contains('error'),
      );
    });

    test('MonetizationUiState.disabled() arranca completamente apagado', () {
      const uiState = MonetizationUiState.disabled();

      expect(uiState.enabled, isFalse);
      expect(uiState.removeAds, isFalse);
      expect(uiState.adLoadState, AppOpenAdLoadState.idle);
      expect(uiState.consentStatus, ConsentStatus.unknown);
      expect(uiState.productInfo, isNull);
      expect(uiState.isStoreAvailable, isFalse);
      expect(uiState.isPurchaseInFlight, isFalse);
      expect(uiState.isRestoring, isFalse);
    });

    test('adaptadores NoOp ejecutan sin red, sin streams activos ni excepciones', () async {
      const consentClient = NoOpConsentClient();
      const adClient = NoOpAppOpenAdClient();
      const billingClient = NoOpBillingClient();

      expect(
        await consentClient.resolveConsent(
          timeout: const Duration(seconds: 4),
        ),
        ConsentStatus.notRequired,
      );

      expect(adClient.isAdLoaded, isFalse);
      expect(
        await adClient.loadAd(
          adUnitId: 'ca-app-pub-1234567890123456/1234567890',
        ),
        isFalse,
      );
      expect(await adClient.showAd(), isFalse);
      adClient.disposeAd();

      expect(await billingClient.purchaseUpdates.isEmpty, isTrue);
      expect(await billingClient.isStoreAvailable(), isFalse);
      expect(await billingClient.queryProduct('remove_ads'), isNull);
      expect(
        await billingClient.buyNonConsumable('remove_ads'),
        BillingPurchaseStatus.storeUnavailable,
      );
      expect(
        await billingClient.restorePurchases('remove_ads'),
        BillingPurchaseStatus.storeUnavailable,
      );
      expect(
        await billingClient.completePurchase(
          const BillingPurchaseUpdate(
            productId: 'remove_ads',
            status: BillingPurchaseStatus.purchased,
            purchaseTokenOrId: 'tok_1',
            needsAcknowledge: true,
          ),
        ),
        isFalse,
      );
      expect(
        await billingClient.reconcileEntitlement('remove_ads'),
        ReconciliationResult.inconclusiveOfflineOrError,
      );
      billingClient.dispose();
    });
  });

  group('LocalEntitlementStore', () {
    test('usa archivo dedicado aislado y estado vacío inicial', () async {
      expect(
        LocalEntitlementStore.defaultFileName,
        'bumpoelec_entitlements_v1.json',
      );
      expect(
        LocalEntitlementStore.defaultFileName,
        isNot(equals(PathProviderFileStore.defaultFileName)),
      );

      final fileStore = InMemoryFileStore();
      final store = LocalEntitlementStore(store: fileStore);
      final loaded = await store.load();

      expect(loaded, const EntitlementState());
      expect(loaded.removeAds, isFalse);
      expect(loaded.pendingAcknowledge, isFalse);
      expect(loaded.pendingPurchaseId, isNull);
      expect(loaded.updatedAt, isNull);
      expect(store.lastLoadPurgedCorrupt, isFalse);
      expect(store.persistenceDegraded, isFalse);
    });

    test('persiste y restaura entitlement con schema_version = 1 sin GPS ni device_id', () async {
      final fileStore = InMemoryFileStore();
      final store = LocalEntitlementStore(store: fileStore);
      final updatedAt = DateTime(2026, 12, 20, 10, 30, 0);

      final saved = await store.save(
        EntitlementState(
          removeAds: true,
          pendingAcknowledge: true,
          pendingPurchaseId: 'gpa.1234-5678',
          updatedAt: updatedAt,
        ),
      );

      expect(saved, isTrue);
      expect(store.persistenceDegraded, isFalse);

      final rawText = await fileStore.read();
      expect(rawText, isNotNull);
      final rawJson = jsonDecode(rawText!) as Map<String, Object?>;
      expect(rawJson['schema_version'], LocalEntitlementStore.schemaVersion);
      expect(rawJson['remove_ads'], isTrue);
      expect(rawJson['pending_acknowledge'], isTrue);
      expect(rawJson['pending_purchase_id'], 'gpa.1234-5678');
      expect(rawJson['updated_at'], updatedAt.toUtc().toIso8601String());
      expect(rawJson.containsKey('device_id'), isFalse);
      expect(rawJson.containsKey('lat'), isFalse);
      expect(rawJson.containsKey('lng'), isFalse);

      final reloadedStore = LocalEntitlementStore(store: fileStore);
      final reloaded = await reloadedStore.load();
      expect(reloaded.removeAds, isTrue);
      expect(reloaded.pendingAcknowledge, isTrue);
      expect(reloaded.pendingPurchaseId, 'gpa.1234-5678');
      expect(reloaded.updatedAt, updatedAt.toUtc());
      expect(reloaded.updatedAt?.isUtc, isTrue);
    });

    test('purga silenciosamente JSON corrupto, versión incompatible o claves prohibidas', () async {
      final corruptPayloads = <String>[
        '{not-valid-json',
        '[]',
        jsonEncode(<String, Object?>{
          'schema_version': 99,
          'remove_ads': true,
          'pending_acknowledge': false,
        }),
        jsonEncode(<String, Object?>{
          'schema_version': 1,
          'remove_ads': 'true',
          'pending_acknowledge': false,
        }),
        jsonEncode(<String, Object?>{
          'schema_version': 1,
          'remove_ads': true,
          'pending_acknowledge': false,
          'updated_at': 'fecha-invalida',
        }),
        jsonEncode(<String, Object?>{
          'schema_version': 1,
          'remove_ads': true,
          'pending_acknowledge': false,
          'device_id': 'secret-device',
        }),
        jsonEncode(<String, Object?>{
          'schema_version': 1,
          'remove_ads': true,
          'pending_acknowledge': false,
          'lat': 10.5,
          'lng': -66.9,
        }),
      ];

      for (final payload in corruptPayloads) {
        final fileStore = InMemoryFileStore(initialContent: payload);
        final store = LocalEntitlementStore(store: fileStore);

        final loaded = await store.load();
        expect(loaded, const EntitlementState());
        expect(store.lastLoadPurgedCorrupt, isTrue);
        expect(await fileStore.read(), isNull);
      }
    });

    test('degrada de forma segura a memoria ante fallos de disco y permite limpiar', () async {
      final failingStore = _FailingKeyValueFileStore(failOnWrite: true);
      final store = LocalEntitlementStore(store: failingStore);

      final saved = await store.save(
        EntitlementState(
          removeAds: true,
          updatedAt: DateTime.utc(2026, 12, 20, 12, 0),
        ),
      );
      expect(saved, isFalse);
      expect(store.persistenceDegraded, isTrue);
      expect(store.currentState.removeAds, isTrue);

      failingStore.failOnWrite = false;
      final savedAgain = await store.save(
        EntitlementState(
          removeAds: true,
          updatedAt: DateTime.utc(2026, 12, 20, 12, 5),
        ),
      );
      expect(savedAgain, isTrue);
      expect(store.persistenceDegraded, isFalse);

      failingStore.failOnRead = true;
      final loadedOnError = await store.load();
      expect(loadedOnError, const EntitlementState());
      expect(store.lastLoadPurgedCorrupt, isTrue);
      expect(failingStore.clearCalls, 1);

      failingStore.failOnClear = true;
      await store.clear();
      expect(store.currentState, const EntitlementState());
      expect(store.persistenceDegraded, isTrue);

      failingStore.failOnClear = false;
      await store.clear();
      expect(store.persistenceDegraded, isFalse);
    });
  });
}
