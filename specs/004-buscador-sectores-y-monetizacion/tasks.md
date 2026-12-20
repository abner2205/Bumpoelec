# Tareas de Implementación: 004 - Buscador Jerárquico/Difuso de Sectores y Base de Monetización Desactivada

**Plan:** `specs/004-buscador-sectores-y-monetizacion/plan.md`

> Todas las tareas se ejecutan de forma incremental (una a la vez), manteniendo `flutter analyze` y `flutter test` en verde al cerrar cada tarea. **No modificar `backend/`, `backend/openapi.yaml`, `mobile/pubspec.yaml` ni `mobile/android/app/src/main/AndroidManifest.xml`.** En Windows PowerShell no usar `&&` ni `||`; encadenar con `;` y validar `$LASTEXITCODE`.

- [x] **T1: Extensión de `AppConfig`, contratos/puertos *no-op* de monetización y `LocalEntitlementStore`**
  - **RF Asociados:** RF-10.1, RF-10.2, RF-10.3, RF-11.1, RF-11.5, RF-14.1, RF-14.2
  - **Perfil sugerido:** `flash`
  - **Archivos:** `mobile/lib/core/config/app_config.dart`, `mobile/lib/core/monetization/monetization_models.dart`, `mobile/lib/core/monetization/monetization_ports.dart`, `mobile/lib/core/monetization/local_entitlement_store.dart`, `mobile/test/monetization_config_and_store_test.dart`
  - **Hecho cuando:** `AppConfig` expone `MONETIZATION_ENABLED` (`false` por defecto), `ADMOB_APP_OPEN_AD_UNIT_ID` (`''` con validación regex `^ca-app-pub-\d{16}/\d{10}$`), `ADMOB_ANDROID_APP_ID` (`''`) y `REMOVE_ADS_PRODUCT_ID` (con *fallback* obligatorio a `'remove_ads'` si llega vacío o solo espacios); existen puertos `ConsentClient`, `AppOpenAdClient`, `BillingClient`, `EntitlementStore` e implementaciones `NoOp*`; `LocalEntitlementStore` persiste `bumpoelec_entitlements_v1.json` vía `KeyValueFileStore` con purga silenciosa ante corrupción y degradación en memoria; y el TDD (`flutter test test/monetization_config_and_store_test.dart`) + `flutter analyze` pasan en verde.

- [x] **T2: Orquestador `MonetizationController` y hoja discreta `MonetizationSheet` (condicionada al flag)**
  - **RF Asociados:** RF-10.3, RF-11.1, RF-11.2, RF-11.3, RF-11.4, RF-12.1, RF-12.2, RF-12.3, RF-12.4, RF-12.5, RF-13.1, RF-13.2, RF-13.3, RF-13.4, RF-14.2
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/core/monetization/monetization_controller.dart`, `mobile/lib/core/monetization/widgets/monetization_sheet.dart`, `mobile/test/monetization_controller_test.dart`
  - **Hecho cuando:** Con `MONETIZATION_ENABLED == false`, `0` llamadas a almacén/consentimiento/anuncios/facturación, `0` red, `0` anuncios y `0` UI. Con `MONETIZATION_ENABLED == true` (probado con *fakes*): lectura previa de *entitlement* local (`0` requests a AdMob aun con `restorePurchases` en vuelo), validación de `adUnitId`, espera UMP, 1 único App Open Ad en *cold start* (jamás en `resumed`), timeout `<= 4 s`, descarte por interacción previa o expiración `> 4 h`, supresión/`disposeAd()` al confirmar `remove_ads`, bloqueo *single-flight* en compra, otorgamiento solo en `purchased`/`restored`, reintento de `completePurchase` en el siguiente arranque, reconciliación segura error/offline vs reembolso, y `MonetizationSheet` WCAG AA cubriendo todos los estados en español; `flutter analyze` y `flutter test test/monetization_controller_test.dart` pasan en verde.

- [x] **T3: Modelos de dominio puros de sectores/territorios, normalización y parseo defensivo**
  - **RF Asociados:** RF-02.1, RF-02.5, RF-05.3, RF-05.4, RF-08.1, RF-08.2
  - **Perfil sugerido:** `flash`
  - **Archivos:** `mobile/lib/features/sectors/domain/sector_models.dart`, `mobile/test/sector_models_test.dart`
  - **Hecho cuando:** Existen `SearchResultLevel`, `TerritorialEstadoSummary`, `TerritorialMunicipioSummary`, `TerritorialParroquiaSummary`, `SectorItem`, `SectorSearchItem` (sin `pcode` obligatorio), `SectorSearchPage`, `RecentSearchEntry` (`recent_query` / `recent_territory` sin GPS ni `device_id`), `normalizeSectorQuery` (`trim()`, colapso de espacios, tope `100` chars con `wasTruncated`), `formatHierarchySubtitle` (sin repetir `estado_nombre` en `estado`), `SectorErrorMessages` cerrado en español, y parseo defensivo que descarta ítems individuales malformados y rechaza envoltorios raíz inválidos; `flutter analyze` y `flutter test test/sector_models_test.dart` pasan en verde.

- [x] **T4: Cliente HTTP `SectorsHttpClient` con cobertura completa de estados y codificación segura**
  - **RF Asociados:** RF-03.1, RF-04.1, RF-05.5, RF-08.1
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/core/network/sectors_http_client.dart`, `mobile/test/sectors_http_client_test.dart`
  - **Hecho cuando:** `SectorsHttpClient` consume los 5 endpoints de `Territories`/`Sectors` de `openapi.yaml` con `Accept-Encoding: gzip`, decodificación gzip segura, timeout `10 s` y codificación segura URL (`Chacaíto`, `23 de Enero`, `O'Higgins`, `a&b=1`); diferencia explícitamente `200` (envoltorio válido vs inválido), `400`, `404`, `408`, `429`, otros `4xx`, `5xx`, timeout y sin conexión con mensajes seguros en español sin exponer `error.message` crudo ni logs sensibles; `flutter analyze` y `flutter test test/sectors_http_client_test.dart` pasan en verde.

- [x] **T5: Caché local aislado `SectorsLocalCache` (LRU/TTL + `10` recientes) y `SectorsRepository`**
  - **RF Asociados:** RF-03.2, RF-05.1, RF-05.2, RF-05.3, RF-05.4, RF-08.1, RF-08.2
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/sectors/data/sectors_local_cache.dart`, `mobile/lib/features/sectors/data/sectors_repository.dart`, `mobile/test/sectors_local_cache_and_repo_test.dart`
  - **Hecho cuando:** `SectorsLocalCache` usa `bumpoelec_sectors_cache_v1.json` (aislado de `LocalMapCache`) con LRU `<= 40` entradas y `<= 1 MiB` (`1.048.576` bytes UTF-8), TTL `300 s` (catálogos) / `120 s` (búsquedas), purga silenciosa ante corrupción, degradación en memoria y registro separado de `10` recientes tipados (deduplicados, borrado individual/total, cero GPS/`device_id`); `SectorsRepository` sirve caché vigente, degrada a caché vencido offline con antigüedad, deduplica búsqueda por `(nivel, id)` y detiene paginación en `pageItems.isEmpty || accumulatedRawCount >= total`; `flutter analyze` y `flutter test test/sectors_local_cache_and_repo_test.dart` pasan en verde.

- [x] **T6: Extensión de `mobile/lib/features/reports/` para `sector_id` y compatibilidad `schema_version = 1`**
  - **RF Asociados:** RF-07.2, RF-07.3, RF-07.4, RF-07.5, RF-07.6
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/reports/domain/report_models.dart`, `mobile/lib/features/reports/domain/report_validation.dart`, `mobile/lib/features/reports/domain/queue_policies.dart`, `mobile/lib/features/reports/data/offline_report_queue_store.dart`, `mobile/lib/features/reports/data/report_repository.dart`, `mobile/lib/features/reports/presentation/widgets/report_modal_sheet.dart`, `mobile/lib/features/reports/presentation/widgets/pending_reports_sheet.dart`, `mobile/test/reports_sector_id_test.dart`
  - **Hecho cuando:** `LocationSelectionMode.sector` y `ReportLocationSpec.sector` generan payload exclusivo `origen: "manual"` + `sector_id > 0`; `QueuedReportItem` y `OfflineReportQueueStore` mantienen `schema_version = 1` (leyendo pendientes de Spec `003` sin purgarlos), aplican exclusividad estricta 1-de-3 (`h3_index` Res 8 / `parroquia_id` / `sector_id`) y cero `lat`/`lng`/`device_id`; `cooldownKeyForSector` (`sector:<id>`) realiza renovación dual (`h3:<response_h3_index>` + `sector:<sector_id>`) en `200 OK` y renueva la clave de la referencia enviada en `409`; un `404 NOT_FOUND` al drenar un `sector_id` se descarta sin bucle liberando cooldown `pending` y emitiendo aviso; y `flutter analyze` + `flutter test test/reports_sector_id_test.dart` (+ tests existentes de Spec `003`) pasan en verde.

- [x] **T7: ViewModel `SectorsViewModel` (*debounce* `300 ms`, *stale responses*, jerarquía y paginación)**
  - **RF Asociados:** RF-01.3, RF-02.1, RF-02.2, RF-02.3, RF-02.4, RF-03.1, RF-03.2, RF-03.3, RF-03.4, RF-04.2, RF-04.4, RF-05.2, RF-05.3
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/sectors/presentation/sectors_view_model.dart`, `mobile/test/sectors_view_model_test.dart`
  - **Hecho cuando:** `SectorsViewModel` omite HTTP con `< 2` chars normalizados (mostrando recientes), aplica *debounce* `300 ms`, descarta *stale responses* vía generación monotónica, pagina bajo demanda con `limit=20` conservando ítems y ofreciendo `retryNextPage()` ante error en `page > 1`, navega `Estado → Municipio → Parroquia → Sector` respetando el orden del servidor con *breadcrumbs* y estado vacío en parroquias sin sectores, gestiona `recent_query`/`recent_territory` (incl. offline) y libera timers/secuencias en `dispose()`; `flutter analyze` y `flutter test test/sectors_view_model_test.dart` pasan en verde.

- [x] **T8: Widgets accesibles del buscador y navegador jerárquico (`WCAG AA`, controladores persistentes)**
  - **RF Asociados:** RF-01.3, RF-02.5, RF-03.3, RF-03.4, RF-04.2, RF-04.3, RF-04.4, RF-05.2, RF-05.3, RF-09.1, RF-09.2, RF-09.3
  - **Perfil sugerido:** `flash`
  - **Archivos:** `mobile/lib/features/sectors/presentation/widgets/sectors_search_sheet.dart`, `mobile/lib/features/sectors/presentation/widgets/sector_result_tile.dart`, `mobile/lib/features/sectors/presentation/widgets/recent_searches_section.dart`, `mobile/test/sectors_and_monetization_widgets_test.dart`
  - **Hecho cuando:** `SectorsSearchSheet` mantiene `TextEditingController` y `FocusNode` persistentes fuera de `LayoutBuilder` (verificado ante cambio de tamaño/rotación), alterna entre `"Buscar"` y `"Explorar"`, muestra recientes eliminables individualmente y en bloque, estado vacío accionable en parroquia sin sectores, errores/offline en español con `"Reintentar"`, áreas táctiles `>= 48 × 48 dp`, contraste WCAG AA `>= 4,5:1` en claro y oscuro, icono + texto, `Semantics` y scroll con teclado virtual/escalado de fuente; `MonetizationSheet` también queda validado (oculto con flag `false`, visible con flag `true`); `flutter analyze` y `flutter test test/sectors_and_monetization_widgets_test.dart` pasan en verde.

- [x] **T9: Integración con Mapa (`SearchTerritorySelection`, zooms, guardián global modal, `_ActionButtonsBar`) y `main.dart`**
  - **RF Asociados:** RF-01.1, RF-01.2, RF-04.4, RF-06.1, RF-06.2, RF-06.3, RF-06.4, RF-07.1, RF-07.2, RF-11.4, RF-13.1
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/map/domain/map_models.dart`, `mobile/lib/features/map/presentation/widgets/map_canvas_adapter.dart`, `mobile/lib/features/map/presentation/map_view_model.dart`, `mobile/lib/features/map/presentation/widgets/map_detail_bottom_sheet.dart`, `mobile/lib/features/map/presentation/widgets/map_controls_overlay.dart`, `mobile/lib/features/map/presentation/map_screen.dart`, `mobile/lib/main.dart`, `mobile/test/map_sectors_integration_test.dart`
  - **Hecho cuando:** `SearchTerritorySelection` (sin `pcode` obligatorio) se integra en `MapCanvasAdapter`, `MapViewModel` (`estado = 6.2`, `municipio = 8.5`, `parroquia = 10.2`, `sector = 14.0`, manejo de `centroide` inválido sin mover cámara y prohibición de `item.h3_index`) y `MapDetailBottomSheet` (métricas, subtítulo sin repetir `estado_nombre`, `"Reportar en esta zona"` vs `"Acercar para reportar"`); `_hasAnyModalOpenOrOpening` protege buscador, hoja de monetización (solo flag `true`), `ReportModalSheet`, `PendingReportsSheet` e `isPickingManualPin` ejecutando cierre ordenado + `clearSelection()` antes de reportar (incl. estado vacío de parroquia); `_ActionButtonsBar` no desborda ni tapa `MapAttributionBar` en `< 520 dp`; `main.dart` ensambla y libera ambos módulos; y `flutter analyze` + `flutter test test/map_sectors_integration_test.dart` pasan en verde.

- [x] **T10: Auditoría de privacidad, verificación de *merged manifest*, compilación APK y actualización de `MEMORY.md`**
  - **RF Asociados:** RF-01.1–RF-14.4
  - **Perfil sugerido:** `flash`
  - **Archivos:** `mobile/test/spec_004_privacy_and_manifest_test.dart`, `MEMORY.md` *(solo verificación en lectura sobre `backend/`, `backend/openapi.yaml`, `mobile/pubspec.yaml`, `mobile/android/app/src/main/AndroidManifest.xml` y *merged manifest* del APK)*
  - **Hecho cuando:**
    1. `spec_004_privacy_and_manifest_test.dart` verifica cero `device_id`/GPS en caché/recientes/monetización, ausencia de `google_mobile_ads`/`in_app_purchase` en `mobile/pubspec.yaml`, y `android:allowBackup="false"` sin `AD_ID`/`ACCESS_ADSERVICES_*`/`BILLING`/`ACCESS_BACKGROUND_LOCATION` en `AndroidManifest.xml`.
    2. `git status` / `git diff --stat` confirman **cero cambios** en `backend/`, `backend/openapi.yaml`, `mobile/pubspec.yaml` y `mobile/android/app/src/main/AndroidManifest.xml`.
    3. `Push-Location mobile; flutter analyze; if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }; flutter test; if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }; flutter build apk --debug; Pop-Location` termina con código `0` y cero warnings.
    4. La inspección del *merged manifest* generado en `mobile/build/app/intermediates/merged_manifest/` confirma **ausencia total** de `com.google.android.gms.permission.AD_ID`, `ACCESS_ADSERVICES_*`, `com.android.vending.BILLING` y `ACCESS_BACKGROUND_LOCATION`.
    5. `MEMORY.md` queda actualizado con el resumen y métricas finales tras aprobación del Reviewer.
