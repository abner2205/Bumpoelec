# Plan de Implementación: 004 - Buscador Jerárquico/Difuso de Sectores y Base de Monetización Desactivada

**Spec de referencia:** `specs/004-buscador-sectores-y-monetizacion/spec.md`
**Fecha:** 2026-12-20

> **Alcance estricto en `mobile/`:** Cero cambios en `backend/`, `backend/openapi.yaml`, `mobile/pubspec.yaml` ni `mobile/android/app/src/main/AndroidManifest.xml`. Esta implementación consume al 100 % los 5 endpoints de `Territories`/`Sectors` y los 2 endpoints de `Reports` ya vigentes en `backend/openapi.yaml`, y deja la capa de monetización en `mobile/lib/core/monetization/` desacoplada y desactivada por defecto (`MONETIZATION_ENABLED=false`) mediante puertos Dart e implementaciones *no-op*.

---

## 1. Arquitectura y Componentes Afectados

Se mantiene la arquitectura **Flutter MVVM + Repositorios** establecida en las Specs `002` y `003` (`ChangeNotifier` + `ListenableBuilder` + inyección explícita por constructor, sin librerías adicionales de DI, estado, anuncios ni facturación).

### A. Configuración y Monetización Desacoplada (`mobile/lib/core/`)

- `mobile/lib/core/config/app_config.dart`:
  - Extender `AppConfig` y `AppConfig.fromEnvironment()` con variables `--dart-define`:
    - `MONETIZATION_ENABLED` (`bool`, por defecto `false`).
    - `ADMOB_APP_OPEN_AD_UNIT_ID` (`String`, por defecto `''`).
    - `ADMOB_ANDROID_APP_ID` (`String`, por defecto `''`; documentado únicamente para inyección futura vía Gradle/entorno fuera de Git como *manifest placeholder* `com.google.android.gms.ads.APPLICATION_ID`).
    - `REMOVE_ADS_PRODUCT_ID` (`String`, con ***fallback* obligatorio a `'remove_ads'`** si no se define, llega vacío o contiene únicamente espacios en blanco).
  - Exponer helper/regex de validación `adMobAppOpenAdUnitIdPattern = RegExp(r'^ca-app-pub-\d{16}/\d{10}$')` y getter `bool get hasValidAppOpenAdUnitId` (evaluado únicamente cuando `monetizationEnabled == true`).
  - No lanzar excepciones si `ADMOB_APP_OPEN_AD_UNIT_ID` es inválido o vacío con el flag activo: simplemente deshabilita la carga de anuncios sin afectar `remove_ads` (`RF-10.3`).

- `mobile/lib/core/monetization/monetization_models.dart`:
  - Tipos inmutables y enums puros (sin dependencias nativas):
    - `ConsentStatus` (`notRequired`, `unknown`, `obtained`, `denied`, `timeout`, `error`).
    - `AppOpenAdLoadState` (`idle`, `loading`, `ready`, `showing`, `dismissed`, `expired`, `suppressed`, `failed`).
    - `PurchaseProductInfo` (`productId`, `formattedPrice`, `title`, `isAvailable`).
    - `BillingPurchaseStatus` (`purchased`, `restored`, `pending`, `canceled`, `alreadyOwned`, `storeUnavailable`, `offline`, `error`).
    - `BillingPurchaseUpdate` (`productId`, `status`, `purchaseTokenOrId`, `needsAcknowledge`).
    - `ReconciliationResult` (`activeEntitlement`, `revokedByStore`, `inconclusiveOfflineOrError`).
    - `EntitlementState` (`removeAds`, `pendingAcknowledge`, `updatedAt`).
    - `MonetizationUiState`: snapshot inmutable para UI (solo consumido cuando `MONETIZATION_ENABLED == true`).
    - `MonetizationErrorMessages`: tabla cerrada en español para todos los estados de compra (`pendiente`, `cancelada`, `ya adquirido`, `tienda no disponible`, `sin conexión`, `error de facturación`).

- `mobile/lib/core/monetization/monetization_ports.dart`:
  - Contratos/puertos abstractos listos para conectar plugins nativos en una futura spec:
    - `ConsentClient` (`Future<ConsentStatus> resolveConsent({required Duration timeout})`).
    - `AppOpenAdClient` (`Future<bool> loadAd({required String adUnitId})`, `Future<bool> showAd()`, `void disposeAd()`, `bool get isAdLoaded`).
    - `BillingClient`: `Stream<BillingPurchaseUpdate> get purchaseUpdates`, `Future<bool> isStoreAvailable()`, `Future<PurchaseProductInfo?> queryProduct(String productId)`, `Future<BillingPurchaseStatus> buyNonConsumable(String productId)`, `Future<BillingPurchaseStatus> restorePurchases(String productId)`, `Future<bool> completePurchase(BillingPurchaseUpdate purchase)`, `Future<ReconciliationResult> reconcileEntitlement(String productId)`, `void dispose()`.
    - `EntitlementStore` (`Future<EntitlementState> load()`, `Future<bool> save(EntitlementState state)`, `Future<void> clear()`).
  - Adaptadores ***no-op* por defecto**: `NoOpConsentClient`, `NoOpAppOpenAdClient`, `NoOpBillingClient` (sin red, sin inicialización nativa, sin streams activos).

- `mobile/lib/core/monetization/local_entitlement_store.dart`:
  - Implementa `EntitlementStore` reutilizando `KeyValueFileStore` de `mobile/lib/core/cache/local_map_cache.dart` (`PathProviderFileStore(fileName: 'bumpoelec_entitlements_v1.json')` en producción e `InMemoryFileStore` en tests).
  - Esquema JSON versionado (`schema_version = 1`): `{ schema_version, remove_ads, pending_acknowledge, pending_purchase_id, updated_at }`.
  - Excluido de *Android Auto Backup* gracias a `android:allowBackup="false"` ya declarado en `AndroidManifest.xml` (Spec `003`).
  - Purga silenciosa ante JSON corrupto o versión incompatible; degradación segura a memoria si falla escritura en disco.

- `mobile/lib/core/monetization/monetization_controller.dart`:
  - `ChangeNotifier` orquestador del ciclo de vida de monetización:
    - Con `config.monetizationEnabled == false`: **`0` llamadas a `EntitlementStore`, `ConsentClient`, `AppOpenAdClient` ni `BillingClient`**, `0` red, `0` suscripciones, `0` anuncios, `0` UI (`RF-11.1`–`RF-11.4`).
    - Con `config.monetizationEnabled == true`:
      1. **Lectura previa obligatoria del *entitlement* local** (`RF-12.1`) antes de invocar UMP o `AppOpenAdClient.loadAd()`. Si `removeAds == true`, **0 requests a AdMob** incluso mientras `restorePurchases` esté en vuelo.
      2. **Reintento automático de `completePurchase` pendiente** (`RF-13.3`) al iniciar con conectividad para evitar el auto-reembolso de 3 días de Google Play.
      3. **Reconciliación segura al arranque** (`RF-13.4`): conserva `remove_ads` ante error, sin conexión o respuesta no concluyente; solo revoca y persiste `remove_ads = false` ante `ReconciliationResult.revokedByStore`.
      4. **Un único App Open Ad en *cold start*** (`RF-12.2`–`RF-12.5`): valida `hasValidAppOpenAdUnitId`, espera UMP si aplica, aplica timeout global **`<= 4 s`**, descarta si vence el timeout, si el usuario ya interactuó (`markUserInteracted()`) o si pasaron **`> 4 horas`** desde `loadedAt`. **Prohibido mostrar App Open Ad en `AppLifecycleState.resumed`**.
      5. **Supresión inmediata y liberación explícita**: al confirmarse `removeAds = true` (compra/restauración/persistencia), cancela cualquier carga pendiente, descarta el anuncio y libera `disposeAd()`.
      6. **Compra *single-flight*** (`RF-13.2`): guardia síncrona `_isPurchaseInFlight` contra dobles toques; otorga `removeAds = true` **únicamente** en `purchased` o `restored` (nunca en `pending` ni `canceled`).
      7. **Privacidad**: jamás recibe ni propaga `device_id`, coordenadas GPS ni datos personales (`RF-14.2`).
      8. Libera suscripción a `purchaseUpdates`, timers y anuncio en `dispose()`.

- `mobile/lib/core/monetization/widgets/monetization_sheet.dart`:
  - Hoja modal discreta y accesible (WCAG AA `>= 4,5:1`, `>= 48 × 48 dp`, `Semantics`) renderizada **solo** cuando `MONETIZATION_ENABLED == true`.
  - Muestra estado actual (`"Anuncios desactivados"` o precio/disponibilidad del producto `REMOVE_ADS_PRODUCT_ID`), botón **`"Quitar anuncios"`**, acción **`"Restaurar compras"`**, mensajes explícitos en español para todos los estados y botón cerrar.
  - Sujeta al mismo guardián global de modal único (`_hasAnyModalOpenOrOpening`) de `MapScreen`.

### B. Módulo de Búsqueda y Navegación Territorial (`mobile/lib/features/sectors/`)

- `mobile/lib/features/sectors/domain/sector_models.dart`:
  - `SearchResultLevel` (`estado`, `municipio`, `parroquia`, `sector`) alineado con `openapi.yaml`.
  - Modelos inmutables con `tryFromJson` defensivo por ítem (descarta ítems individuales malformados sin tumbar el listado — `RF-08.2`):
    - `TerritorialEstadoSummary` (`id`, `pcode`, `nombre`, `centroide`, `h3Index` solo informativo, `estado`, `conteos`, `porcentajeAfectacion`, `ultimaActualizacion`).
    - `TerritorialMunicipioSummary` (`id`, `pcode`, `estadoId`, `nombre`, `centroide`, `h3Index` solo informativo, `estado`, `conteos`, `porcentajeAfectacion`, `ultimaActualizacion`).
    - `TerritorialParroquiaSummary` (`id`, `pcode`, `municipioId`, `estadoId`, `nombre`, `centroide`, `h3Index` solo informativo, `estado`, `conteos`, `porcentajeAfectacion`, `ultimaActualizacion`).
    - `SectorItem` (`id`, `osmKey`, `nombre`, `tipoLugar`, `esPoligono`, `centroide`, `h3Index` solo informativo, `parroquiaId`, `parroquiaNombre`, `municipioId`, `municipioNombre`, `estadoId`, `estadoNombre`, `estado`, `conteos`, `porcentajeAfectacion`, `ultimaActualizacion`).
    - `SectorSearchItem` (sin `pcode` obligatorio; `id`, `nivel`, `nombre`, `tipoLugar?`, `esPoligono?`, `centroide`, `h3Index` solo informativo, jerarquía padre opcional `parroquiaId`/`parroquiaNombre`/`municipioId`/`municipioNombre`/`estadoId`/`estadoNombre`, `estado`, `conteos`, `porcentajeAfectacion`, `ultimaActualizacion`).
    - `SectorSearchPage` (`items`, `page`, `limit`, `total`).
  - **Envoltorio estricto**: `tryFromJson` del envoltorio raíz retorna `null` si falta `items` (o `page`/`limit`/`total` con tipo inválido en búsqueda) para disparar estado de error con `"Reintentar"` (`RF-08.1`).
  - **Normalización de consulta (`normalizeSectorQuery`)**: `trim()`, colapso de secuencias de espacios en blanco (`\s+`) a `' '` y truncado/tope máximo de **`100` caracteres** con bandera `wasTruncated` (`RF-02.1`).
  - **Formateo de subtítulo jerárquico (`formatHierarchySubtitle`)** sin repetir nombre propio ni `estado_nombre` en `nivel == estado` (`RF-02.5`):
    - `estado` → `null` (solo etiqueta de nivel `Estado`).
    - `municipio` → `estado_nombre`.
    - `parroquia` → `municipio_nombre · estado_nombre`.
    - `sector` → `parroquia_nombre · municipio_nombre · estado_nombre`.
  - **Recientes tipados (`sealed class RecentSearchEntry`)**:
    - `RecentQueryEntry` (`query`, `usedAt`).
    - `RecentTerritoryEntry` (`nivel`, `id`, `nombre`, `tipoLugar?`, jerarquía padre opcional, `centroide` público agregado, `usedAt`).
    - Jamás contiene GPS del usuario ni `device_id` (`RF-05.4`).
  - `SectorErrorMessages`: tabla cerrada en español para `400`, `404`, `408`, `429`, otros `4xx`, `5xx`, timeout (`10 s`), sin conexión, envoltorio inválido y vacío (nunca expone cuerpo crudo ni `error.message`).

- `mobile/lib/core/network/sectors_http_client.dart`:
  - Alineado con `MapHttpClient` y `ReportHttpClient`:
    - `Accept-Encoding: gzip`, decodificación gzip segura, timeout estricto de **`10 s`** (`AppConfig.httpTimeout`).
    - Codificación segura de parámetros URL mediante `Uri.replace(queryParameters: ...)` (soporta `"Chacaíto"`, `"23 de Enero"`, `"O'Higgins"`, `"a&b=1"`).
    - Endpoints consumidos estrictamente según `openapi.yaml`:
      - `GET /api/v1/territories/estados`
      - `GET /api/v1/territories/estados/{estado_id}/municipios`
      - `GET /api/v1/territories/municipios/{municipio_id}/parroquias`
      - `GET /api/v1/territories/parroquias/{parroquia_id}/sectores`
      - `GET /api/v1/sectors/search?q=<q>&page=<p>&limit=<l>`
    - Respuestas tipadas (`sealed class SectorsHttpResponse`):
      - `SectorsHttpSuccess` (`200 OK` con JSON raíz decodificado como `Map<Object?, Object?>`).
      - `SectorsHttpInvalidPayload` (`200 OK` con cuerpo no-JSON o envoltorio inválido).
      - `SectorsHttpFailure` (`errorKind`: `badRequest` `400`, `notFound` `404`, `requestTimeout` `408`, `rateLimited` `429`, `clientError` otros `4xx`, `serverError` `5xx`, `timeout`, `network`, `cancelled`, con mensaje seguro propio en español).
    - Cero logging de consultas crudas sensibles, cuerpos ni `error.message` del servidor.

- `mobile/lib/features/sectors/data/sectors_local_cache.dart`:
  - Reutiliza `KeyValueFileStore` de `LocalMapCache`, usando archivo **dedicado y aislado**: **`bumpoelec_sectors_cache_v1.json`** (nunca comparte entradas ni presupuesto LRU con `bumpoelec_map_cache_v1.json` — `RF-05.1`).
  - Esquema JSON versionado (`schema_version = 1`): `{ schema_version, entries[], recents[] }`.
  - **Caché LRU de respuestas**:
    - Máximo **`40` entradas** y máximo **`1 MiB` (`1.048.576` bytes UTF-8)** totales.
    - TTL diferenciados: **`300 s` (`5 min`)** para catálogos territoriales y **`120 s` (`2 min`)** para búsquedas difusas (clave normalizada `search:<q.toLowerCase()>:<page>:<limit>`).
    - Exposición de `isExpired` y `savedAt` para servir entradas vencidas en modo sin conexión con indicador de antigüedad (`RF-05.2`).
  - **Registro separado de recientes tipados** (fuera del desalojo LRU de respuestas):
    - Tope exacto de **`10` entradas** más recientes, deduplicadas (por `q.toLowerCase()` en `recent_query` y por `(nivel, id)` en `recent_territory`) y movidas al frente al reutilizarse.
    - Métodos `addRecentQuery`, `addRecentTerritory`, `removeRecentAt` / `removeRecent`, `clearRecents`.
    - Valida defensivamente al deserializar y rechaza claves prohibidas (`device_id`).
  - Purga silenciosa ante corrupción o `schema_version` incompatible; degradación segura a memoria ante fallo de escritura en disco (`FileSystemException`).

- `mobile/lib/features/sectors/data/sectors_repository.dart`:
  - Orquesta caché (`SectorsLocalCache`) + red (`SectorsHttpClient`) + `clock` inyectable:
    - En caché vigente (`<= TTL`): devuelve inmediatamente sin golpear la red.
    - En caché vencido o ausente: consulta HTTP; si `200 OK` con envoltorio válido, parsea defensivamente por ítem (`RF-08.2`), guarda en caché y devuelve resultado fresco.
    - Si falla por timeout, red, `408`, `429` o `5xx` y existe entrada cacheada (aunque vencida): devuelve datos cacheados con `isOffline = true`, `savedAt` y mensaje discreto de modo sin conexión + antigüedad (`RF-05.2`, `RF-08.1`).
    - Si no existe caché: devuelve error tipado con mensaje seguro en español y `canRetry = true`.
  - Helper puro de paginación y deduplicación para búsqueda:
    - `deduplicateSearchItems` por clave compuesta **`(nivel, id)`** conservando la primera aparición.
    - Condición de parada explícita: **`pageItems.isEmpty || accumulatedRawCount >= total`** (`RF-03.2`).
  - Acceso al historial de recientes (lectura, alta, borrado individual y limpieza total) y búsqueda offline por `recent_query` (consulta clave exacta `page=1, limit=20`).

- `mobile/lib/features/sectors/presentation/sectors_view_model.dart`:
  - `ChangeNotifier` que gestiona ambos modos (`search` / `browse`) dentro de la misma hoja:
    - **Modo búsqueda difusa**:
      - Normaliza `q` (`trim()`, colapso espacios, tope `100` chars con aviso discreto `queryWasTruncated`).
      - Con `< 2` caracteres normalizados: cancela *debounce*/generación activa, **`0` peticiones HTTP**, restaura recientes locales (`RF-02.2`).
      - Con `2..100` caracteres: *debounce* de **`300 ms`** (`TimerFactory` inyectable para tests) → invoca `page=1&limit=20`.
      - **Control de secuencia / descarte de *stale responses*** (`_searchGeneration++`): altera consulta, borra (`< 2`) o cierra la hoja → cualquier respuesta tardía se descarta (`RF-02.4`).
      - Paginación bajo demanda (`loadNextPage()`): usa `limit=20`, evita cargas duplicadas en vuelo, deduplica por `(nivel, id)`, evalúa `hasMore = !(pageItems.isEmpty || accumulatedRawCount >= total)`. Si falla `page > 1`, conserva ítems ya cargados y expone `loadMoreError` + `retryNextPage()` (`RF-03.4`).
      - `selectRecentQuery(entry)`: coloca la consulta normalizada y dispara búsqueda inmediata (usando caché exacto `page=1, limit=20` si no hay red).
    - **Modo navegador jerárquico**:
      - Niveles `estados → municipios(estado) → parroquias(municipio) → sectores(parroquia)` respetando **exactamente el orden del servidor** (`RF-04.2`).
      - Mantiene ruta de *breadcrumbs* (`selectedEstado`, `selectedMunicipio`, `selectedParroquia`) y retroceso a cualquier nivel superior sin perder datos cacheados.
      - Control de secuencia (`_browseGeneration++`) para descartar respuestas obsoletas al navegar rápido.
      - Detecta estado vacío de parroquia (`sectores.isEmpty`) para ofrecer `"Ver en el mapa"` o `"Reportar en esta parroquia"` (`RF-04.4`).
    - Liberación explícita de timer de *debounce* e invalidación de secuencias en `onSheetClosed()` y `dispose()`.

- `mobile/lib/features/sectors/presentation/widgets/`:
  - `sectors_search_sheet.dart`: contenedor principal modal con `TextEditingController` y `FocusNode` persistentes creados y liberados en el `State` **fuera de `LayoutBuilder`** (`RF-01.3`). Incluye conmutador claro `"Buscar"` / `"Explorar"`, aviso discreto si se truncó la consulta a `100` chars, indicador offline/antigüedad con botón `"Reintentar"`, soporte fluido con teclado virtual abierto y escalado de fuente.
  - `sector_result_tile.dart`: tarjeta reutilizable para resultados difusos e ítems jerárquicos. Muestra nombre, etiqueta de nivel (+ `tipo_lugar` en `sector`), subtítulo sin repetir `estado_nombre` en `estado`, insignia de estado eléctrico **icono + texto**, `%` afectación, `conteos`, `ultima_actualizacion` (o `"Sin datos"`), botón de descender (en niveles padre) y selección para mapa.
  - `recent_searches_section.dart`: sección de hasta `10` recientes tipados (`recent_query` / `recent_territory`) con botón eliminar individual y `"Limpiar historial"`.
  - Cumplimiento estricto WCAG AA (`>= 4,5:1` en tema claro/oscuro, diferenciación no cromática, áreas táctiles **`>= 48 × 48 dp`**, `Semantics`).

### C. Extensión de Reportes para `sector_id` (`mobile/lib/features/reports/`)

- `mobile/lib/features/reports/domain/report_models.dart`:
  - Añadir `LocationSelectionMode.sector`.
  - Extender `ReportLocationSpec` con `sectorId`, `sectorNombre` y constructor `ReportLocationSpec.sector({required int sectorId, String? sectorNombre})`; `origin` continúa siendo `ReportOrigin.manual` y `readableLabel` devuelve `sectorNombre` (o `'Sector #$sectorId'`).
  - Extender `QueuedReportItem` con `sectorId` y `sectorNombre` opcionales (manteniendo cero `lat`/`lng`/`device_id`).
- `mobile/lib/features/reports/domain/report_validation.dart`:
  - En `validateAndBuildReportPayload`: manejar `LocationSelectionMode.sector` validando `sectorId != null && sectorId > 0`, emitiendo exclusivamente `origen: "manual"` y `sector_id: sectorId` (sin `h3_index`, `parroquia_id`, `lat` ni `lng`).
  - En `buildPayloadFromQueuedItem`: exigir **exclusividad estricta 1-de-3** (`h3Index` Res 8 válido / `parroquiaId > 0` / `sectorId > 0`, exactamente `1` presente y los otros `2` en `null`).
- `mobile/lib/features/reports/domain/queue_policies.dart`:
  - Añadir `String cooldownKeyForSector(int sectorId) => 'sector:$sectorId';`.
- `mobile/lib/features/reports/data/offline_report_queue_store.dart`:
  - Mantener **`schemaVersion = 1`** (sin migrar destructivamente ni purgar reportes pendientes existentes de Spec `003` — `RF-07.3`).
  - `_encodeItem`: persistir `'sector_id'` y `'sector_nombre'` solo si no son `null`.
  - `_tryDecodeItem`: aceptar ausencia de `'sector_id'` (interpretado como `null` para registros de Spec `003`), validar `sector_id is int && sector_id > 0` si está presente, y exigir exclusividad **1-de-3** (`presentCount == 1` entre `h3Index`, `parroquiaId`, `sectorId`).
- `mobile/lib/features/reports/data/report_repository.dart`:
  - En `submitReport`: calcular `precomputedH3 = null` y `cooldownKey = cooldownKeyForSector(location.sectorId!)` para `LocationSelectionMode.sector`.
  - **Reconciliación de cooldown (nota QA R2 alineada con `backend/openapi.yaml`)**:
    - En **`200 OK`** (`_recordServerSuccessCooldowns` y `_transmitQueuedItem`): renovación dual registrando `CooldownSource.server` tanto para **`h3:<response.h3Index>`** como para **`sector:<sector_id>`** (cuando el reporte partió de `sector_id`), idéntico al patrón existente de `parroquia:<id>`.
    - En **`409 REPORT_COOLDOWN_ACTIVE`**: como `CooldownErrorResponse` en `backend/openapi.yaml` **no devuelve `h3_index`**, renovar la clave de la referencia enviada (`sector:<id>`, `parroquia:<id>` o `h3:<idx>` — en `_collectKnownServerKeys` y `_transmitQueuedItem`).
  - En `_enqueueFromDraft`: manejar `LocationSelectionMode.sector` guardando `sectorId`, `sectorNombre` y `cooldownKey = cooldownKeyForSector(location.sectorId!)`, dejando `h3Index = null` y `parroquiaId = null`.
  - En `_transmitQueuedItem`: ante **`404 NOT_FOUND`** al drenar un `sector_id` inexistente, descartar el ítem sin reencolarlo ni reintentarlo, liberar su cooldown `source == pending` si ningún otro pendiente comparte `(kind, cooldownKey)` y emitir aviso claro en español al usuario (`RF-07.5`).
- `mobile/lib/features/reports/presentation/widgets/report_modal_sheet.dart` y `pending_reports_sheet.dart`:
  - Actualizar `_formatSafeLocationLabel` para `LocationSelectionMode.sector` y la etiqueta legible en `PendingReportsSheet` para priorizar `sectorNombre`/`Sector #$sectorId` junto a `parroquia` y `h3`.

### D. Integración con Mapa (`mobile/lib/features/map/`) y `main.dart`

- `mobile/lib/features/map/domain/map_models.dart`:
  - Añadir subclase `SearchTerritorySelection extends MapSelection` (sin `pcode` obligatorio):
    - `nivel` (`SearchResultLevel`), `id` (`int > 0`), `nombre`, `tipoLugar?`, `esPoligono?`, `estadoId?`, `estadoNombre?`, `municipioId?`, `municipioNombre?`, `parroquiaId?`, `parroquiaNombre?`, `estado`, `conteos`, `porcentajeAfectacion`, `ultimaActualizacion?`, `focusPoint?`, `isOffline` (`bool`), `cachedSavedAt?` (`DateTime?`), `secondaryInfrastructure?`.
    - **Prohibido** exponer o usar `h3_index` como campo de reporte (`RF-07.2`).
  - Extender `copyWithSecondaryInfrastructure`.
- `mobile/lib/features/map/presentation/widgets/map_canvas_adapter.dart`:
  - Actualizar el `switch` exhaustivo en `buildSelectionGeoJson` para manejar `SearchTerritorySelection` (resaltando un marcador `Point` cuando `focusPoint` sea finito y válido WGS84, sin requerir `pcode`).
- `mobile/lib/features/map/presentation/map_view_model.dart`:
  - Añadir constantes verificadas con `ZoomLevelResolver`:
    - `zoomForEstadoFocus = 6.2` (`< 7.0 - 0.3`).
    - `zoomForMunicipioFocus = 8.5` (entre `7.0 + 0.3` y `9.5 - 0.3`).
    - Reutilizar `zoomForReportParroquia = 10.2` (para `parroquia`) y `zoomForReportH3Res8 = 14.0` (para `sector`).
  - `evaluateCanReportDirectly(MapSelection?)`: habilitar `true` para `SearchTerritorySelection` **solo** cuando `nivel == sector && id > 0` o `nivel == parroquia && id > 0` (nunca `estado` ni `municipio`, jamás consultando `item.h3_index`).
  - `MapUiState.canZoomToReport`: incluir `SearchTerritorySelection` con `nivel == estado || nivel == municipio`.
  - Añadir `selectSearchResult(SearchTerritorySelection selection, {required bool moveCameraIfValid}) -> bool`:
    - Actualiza `state.selection` (reemplazando cualquier selección previa — ficha única).
    - Si `selection.focusPoint` es finito y válido WGS84 (`isValidWgs84`), emite `CameraCommand` con el zoom exacto del nivel (`6.2`/`8.5`/`10.2`/`14.0`) y retorna `true`.
    - Si el `centroide` es inválido/no finito/fuera de WGS84, **no emite comando de cámara**, conserva la ficha abierta y retorna `false` para que `MapScreen` muestre el aviso discreto en español (`RF-06.3`).
  - Extender `zoomToReportSelection()` para `SearchTerritorySelection` (`estado`/`municipio` → `focusPoint ?? _lastViewport.center` con `zoomForReportParroquia = 10.2`).
- `mobile/lib/features/map/presentation/widgets/map_detail_bottom_sheet.dart`:
  - Añadir `_buildSearchTerritoryBody` para `SearchTerritorySelection`: nombre, nivel (`Estado`/`Municipio`/`Parroquia`/`Sector` + `tipo_lugar`), subtítulo jerárquico sin repetir `estado_nombre` en `estado`, insignia de estado (icono + texto), `%` afectación, `conteos`, `ultima_actualizacion` (o `"Sin datos"`), aviso discreto si `isOffline` (con antigüedad de `cachedSavedAt`), y botón `"Reportar en esta zona"` (para `sector`/`parroquia`) vs `"Acercar para reportar"` (para `estado`/`municipio`).
- `mobile/lib/features/map/presentation/widgets/map_controls_overlay.dart`:
  - Añadir callbacks opcionales `onOpenSearch` y `onOpenMonetization` (`showMonetizationEntry = false` por defecto).
  - En `_ActionButtonsBar`: integrar botón accesible de búsqueda (`>= 48 × 48 dp`, `Key('open-search-button')`) y, **solo cuando `showMonetizationEntry == true`**, entrada discreta de monetización (`>= 48 × 48 dp`, `Key('open-monetization-button')`) dentro del `Wrap` responsive para no desbordar ni tapar `MapAttributionBar` en altura compacta (`< 520 dp`).
- `mobile/lib/features/map/presentation/map_screen.dart`:
  - Generalizar el guardián global `_hasAnyModalOpenOrOpening` para cubrir:
    - `_isReportModalOpen || _openingReportModal`
    - `_isPendingSheetOpen || _openingPendingSheet`
    - `_isSearchSheetOpen || _openingSearchSheet`
    - `_isMonetizationSheetOpen || _openingMonetizationSheet` (solo con `MONETIZATION_ENABLED == true`)
    - Además del bloqueo durante `isPickingManualPin`.
  - Conectar `sectorsViewModel` y `monetizationController` opcionales.
  - Secuencia ordenada al elegir reportar desde ficha de búsqueda o estado vacío de parroquia (`RF-07.1`):
    1. Cerrar hoja de búsqueda si está abierta y `await` finalización de su ruta.
    2. Liberar bandera en guardián global.
    3. Invocar `widget.viewModel.clearSelection()`.
    4. Abrir `ReportModalSheet` con `ReportLocationSpec.sector` (`sector_id > 0`) o `ReportLocationSpec.parroquia` (`parroquia_id > 0`).
  - Conectar ciclo de vida `paused`/`resumed` a `monetizationController` (`onAppResumed` jamás muestra App Open Ad) y `markUserInteracted()` ante primer gesto/tap en mapa, buscador o reportes.
- `mobile/lib/main.dart`:
  - Instanciar `SectorsHttpClient`, `SectorsLocalCache`, `SectorsRepository`, `SectorsViewModel`.
  - Instanciar `MonetizationController` con `NoOpConsentClient`, `NoOpAppOpenAdClient`, `NoOpBillingClient` y `LocalEntitlementStore` (solo se inicializa y muestra UI cuando `_config.monetizationEnabled == true`).
  - Liberar todos los recursos propios en `dispose()`.

---

## 2. Decisiones Técnicas y Alternativas Descartadas

| Decisión | Razón | Alternativa descartada y motivo |
| :--- | :--- | :--- |
| **Cero plugins nativos (`google_mobile_ads`, `in_app_purchase`) y cero cambios en `AndroidManifest.xml` en Spec `004`** | Permite entregar búsqueda/navegación hoy con `0` riesgo de *crashes* pre-Dart (`APPLICATION_ID`), `0` fusión de permisos `AD_ID`/`ACCESS_ADSERVICES_*`/`BILLING` y `0` impacto en Seguridad de Datos mientras no exista cuenta bancaria compatible con *payouts*. | Añadir plugins desactivados por código: los manifiestos Gradle igualmente fusionan permisos y el SDK de AdMob puede disparar `IllegalStateException` pre-Dart si falta `APPLICATION_ID`. |
| **`LocalEntitlementStore` sobre `KeyValueFileStore` (`bumpoelec_entitlements_v1.json`)** | Reutiliza el patrón atómico `.tmp` + `rename` ya probado en `LocalMapCache` y `OfflineReportQueueStore`, soporta esquema JSON versionado y tests deterministas con `InMemoryFileStore`, y queda protegido por `android:allowBackup="false"`. | Claves sueltas en `SharedPreferences`: menos cohesivo para evolucionar el esquema (`pending_acknowledge`, `pending_purchase_id`) y más difícil de aislar corrupción atómicamente. |
| **Caché territorial aislado (`bumpoelec_sectors_cache_v1.json`)** | Los endpoints de `Territories`/`Sectors` no declaran `ETag`/`Cache-Control` en `openapi.yaml`; aislarlo de `bumpoelec_map_cache_v1.json` evita desalojos mutuos entre estados del mapa y búsquedas. | Reutilizar `LocalMapCache`: el tope de `20` entradas del mapa desalojaría catálogos/búsquedas y viceversa. |
| **Modelo `SearchTerritorySelection` sin `pcode` obligatorio** | `SectorSearchItem` y `SectorItem` en `openapi.yaml` no siempre devuelven `pcode`; inventar un `pcode` ficticio rompería contratos y consultas futuras. | Reutilizar `AdminTerritorySelection` con `pcode` falso/vacío: contamina `byPcode` en `map_canvas_adapter.dart` y genera bugs silenciosos. |
| **Prohibición explícita de usar `item.h3_index` de resúmenes/sectores** | `openapi.yaml` no garantiza que `h3_index` en resúmenes/sectores sea resolución 8 ni represente el polígono del usuario. | Usar `item.h3_index` como fallback cuando falta `sector_id`/`parroquia_id`: podría enviar reportes a una celda equivocada o habilitar reportes en `estado`/`municipio`. |
| **Reconciliación dual en `200 OK` y de clave enviada en `409` (nota QA R2)** | `OutageReportResponse`/`RestorationReportResponse` devuelven `h3_index` (permitiendo registrar `h3:<res8>` + `sector:<id>`), pero `CooldownErrorResponse` (`409`) **no** devuelve `h3_index`, por lo que solo se puede renovar la clave enviada (`sector:<id>`, `parroquia:<id>` o `h3:<idx>`). | Asumir `h3_index` en `409`: incompatible con `backend/openapi.yaml`. |
| **Compatibilidad `schema_version = 1` en `OfflineReportQueueStore`** | Preserva reportes pendientes ya guardados en dispositivos con la Spec `003` (sin campo `sector_id`) evitando pérdidas de datos durante apagones. | Subir a `schema_version = 2` sin migrador o purgar: borraría reportes ciudadanos pendientes legítimos. |
| **`TextEditingController` y `FocusNode` fuera de `LayoutBuilder`** | En cambios de tamaño, rotación o *split-screen*, `LayoutBuilder` reconstruye su subárbol y reiniciaría el texto/foco si se instanciaran allí. | Crearlos dentro del `builder` de `LayoutBuilder` o en un `StatelessWidget`: pérdida de foco y fuga de recursos. |
| **Verificación de *entitlement* local antes de UMP/AdMob y reconciliación conservadora** | Garantiza `0` requests a AdMob para usuarios pagadores y evita revocar erróneamente `remove_ads` durante apagones o fallos de red en Venezuela. | Reconciliar revocando ante cualquier error de tienda: penalizaría injustamente a usuarios que ya pagaron. |

---

## 3. Estrategia de Pruebas

Todas las pruebas se ejecutan en **Windows PowerShell** sin requerir `.dll` nativa, red real ni plugins nativos de anuncios/facturación:

- **Suite unitaria y de widgets (`Push-Location mobile; flutter test; Pop-Location`)**:
  - `mobile/test/monetization_config_and_store_test.dart`: `AppConfig` con `MONETIZATION_ENABLED` `false`/`true`, `REMOVE_ADS_PRODUCT_ID` vacío/espacios → fallback `'remove_ads'`, regex `ADMOB_APP_OPEN_AD_UNIT_ID`, `LocalEntitlementStore` (persistencia, purga silenciosa ante corrupción/versión, degradación en memoria).
  - `mobile/test/monetization_controller_test.dart`: con flag `false` (`0` inicializaciones, `0` red, `0` anuncios, `0` UI); con flag `true` y *fakes* (`remove_ads` persistido → `0` requests aun con `restorePurchases` en vuelo; UMP antes de carga; timeout `<= 4 s`; descarte tras interacción previa y `> 4 h`; prohibición en `resumed`; supresión y `disposeAd()` al comprar; bloqueo *single-flight*; otorgamiento solo en `purchased`/`restored`; reintento automático de `completePurchase`; todos los estados en español; reconciliación segura error/offline vs reembolso).
  - `mobile/test/sector_models_test.dart`: normalización `q` (`trim`, colapso de espacios, tope `100` chars con `wasTruncated`), subtítulos jerárquicos (sin repetir `estado_nombre` en `estado`), parseo defensivo (`tryFromJson` descarta ítems malformados vs fallo de envoltorio raíz en catálogos y búsqueda), `RecentSearchEntry` sin `device_id`/GPS.
  - `mobile/test/sectors_http_client_test.dart`: `Accept-Encoding: gzip`, timeout `10 s`, codificación URL (`Chacaíto`, `23 de Enero`, `O'Higgins`, `a&b=1`), `200` válido e inválido (`page`/`limit`/`total`/`items`), `400`, `404`, `408`, `429`, otros `4xx` (`401`/`403`/`413`/`415`), `5xx`, timeout/red, cero exposición de `error.message` crudo.
  - `mobile/test/sectors_local_cache_and_repo_test.dart`: archivo aislado de `LocalMapCache`, LRU `<= 40` entradas y `<= 1 MiB` UTF-8, TTL `300 s` catálogos / `120 s` búsquedas, `10` recientes tipados (deduplicación, mover al frente, borrado individual y total, corrupción silenciosa, cero GPS/`device_id`), fallback offline con indicador de antigüedad, deduplicación `(nivel, id)` y condición de parada `pageItems.isEmpty || accumulatedRawCount >= total`.
  - `mobile/test/reports_sector_id_test.dart`: `LocationSelectionMode.sector`, `ReportLocationSpec.sector`, exclusividad estricta **1-de-3** (`h3_index` / `parroquia_id` / `sector_id`), retrocompatibilidad leyendo cola **`schema_version = 1`** de Spec `003` sin purgar pendientes, prohibición de `item.h3_index` de resúmenes/sectores, `cooldownKeyForSector`, renovación dual en `200 OK` (`h3:<idx>` + `sector:<id>`) y clave enviada en `409`, descarte limpio ante `404 NOT_FOUND` al drenar (sin bucle, liberando cooldown `pending` y emitiendo aviso), cambio opcional a GPS/pin manual desde preselección.
  - `mobile/test/sectors_view_model_test.dart`: `< 2` chars sin HTTP, *debounce* `300 ms`, descarte de *stale responses*, paginación `limit=20` y error en `page > 1` con reintento conservando resultados previos, navegación jerárquica respetando orden del servidor, *breadcrumbs*, estado vacío de parroquia, `recent_query`/`recent_territory` offline y `dispose()` limpio.
  - `mobile/test/sectors_and_monetization_widgets_test.dart`: `SectorsSearchSheet` (alternancia buscar/explorar, `TextEditingController`/`FocusNode` fuera de `LayoutBuilder` tras cambio de tamaño, WCAG AA `>= 4,5:1` en claro y oscuro, icono + texto, `>= 48 × 48 dp`, `Semantics`, scroll con teclado virtual y escalado de fuente, estado vacío de parroquia), `MonetizationSheet` (oculta con flag `false`, visible con flag `true`, estados de compra/restauración y WCAG AA).
  - `mobile/test/map_sectors_integration_test.dart`: `SearchTerritorySelection` sin `pcode`, zooms exactos (`6.2`, `8.5`, `10.2`, `14.0`), `centroide` inválido (cierra buscador, abre ficha sin mover cámara, avisa discretamente), `MapDetailBottomSheet` (subtítulo, métricas, `"Reportar en esta zona"` vs `"Acercar para reportar"`), guardián global `_hasAnyModalOpenOrOpening` entre buscador/monetización/reporte/pendientes/pin manual, secuencia ordenada de cierre antes de `ReportModalSheet` (incluyendo estado vacío de parroquia) y `_ActionButtonsBar` en `< 520 dp` sin desbordar ni tapar `MapAttributionBar`.
  - `mobile/test/spec_004_privacy_and_manifest_test.dart`: verificación transversal de cero `device_id`/GPS en caché, recientes y monetización; ausencia de `google_mobile_ads`/`in_app_purchase` en `pubspec.yaml`; ausencia de `AD_ID`, `ACCESS_ADSERVICES_*`, `BILLING` y `ACCESS_BACKGROUND_LOCATION` y presencia de `android:allowBackup="false"` en `AndroidManifest.xml` (más verificación del *merged manifest* del APK en `T10`).
- **Análisis estático y compilación Android**:
  - `Push-Location mobile; flutter analyze; Pop-Location`
  - `Push-Location mobile; flutter test; Pop-Location`
  - `Push-Location mobile; flutter build apk --debug; Pop-Location`
  - Verificación explícita sobre el *merged manifest* en `mobile/build/app/intermediates/merged_manifest/` confirmando cero `AD_ID`, `ACCESS_ADSERVICES_*`, `BILLING` y `ACCESS_BACKGROUND_LOCATION`.

---

## 4. Matriz de Cobertura de RF

| RF | Componentes / Métodos | Pruebas que lo cubren |
| :--- | :--- | :--- |
| **RF-01.1** | `MapControlsOverlay._ActionButtonsBar`, `MapScreen` (`< 520 dp`, `>= 48 × 48 dp`) | `map_sectors_integration_test.dart` |
| **RF-01.2** | `MapScreen` (`_hasAnyModalOpenOrOpening` extendido a buscador/monetización/reporte/pendientes/pin) | `map_sectors_integration_test.dart` |
| **RF-01.3** | `SectorsSearchSheet` (`TextEditingController`/`FocusNode` fuera de `LayoutBuilder`), `SectorsViewModel.dispose()` | `sectors_and_monetization_widgets_test.dart`, `sectors_view_model_test.dart` |
| **RF-02.1** | `normalizeSectorQuery` (`trim`, colapso espacios, tope `100` chars + aviso) | `sector_models_test.dart`, `sectors_view_model_test.dart` |
| **RF-02.2** | `SectorsViewModel` (`< 2` chars sin HTTP, muestra recientes y acceso jerarquía) | `sectors_view_model_test.dart` |
| **RF-02.3** | `SectorsViewModel` (*debounce* `300 ms`, `limit=20`) | `sectors_view_model_test.dart` |
| **RF-02.4** | `SectorsViewModel` (`_searchGeneration` descarta *stale responses*) | `sectors_view_model_test.dart` |
| **RF-02.5** | `formatHierarchySubtitle`, `SectorResultTile` (icono+texto, `%`, conteos, fecha) | `sector_models_test.dart`, `sectors_and_monetization_widgets_test.dart` |
| **RF-03.1** | `SectorsHttpClient`, `SectorsViewModel` (`limit=20`) | `sectors_http_client_test.dart`, `sectors_view_model_test.dart` |
| **RF-03.2** | `SectorsRepository` (deduplicación `(nivel, id)`, parada `pageItems.isEmpty \|\| accumulatedRawCount >= total`) | `sectors_local_cache_and_repo_test.dart`, `sectors_view_model_test.dart` |
| **RF-03.3** | `SectorsViewModel.loadNextPage()` (sin duplicar en vuelo) | `sectors_view_model_test.dart` |
| **RF-03.4** | `SectorsViewModel.retryNextPage()`, `SectorsSearchSheet` (conserva lista en error `page > 1`) | `sectors_view_model_test.dart`, `sectors_and_monetization_widgets_test.dart` |
| **RF-04.1** | `SectorsHttpClient` (4 endpoints `Territories`) | `sectors_http_client_test.dart` |
| **RF-04.2** | `SectorsViewModel`, `SectorsSearchSheet` (orden del servidor, *breadcrumbs*, métricas) | `sectors_view_model_test.dart`, `sectors_and_monetization_widgets_test.dart` |
| **RF-04.3** | `SectorResultTile` (descender o ver en mapa) | `sectors_and_monetization_widgets_test.dart` |
| **RF-04.4** | `SectorsSearchSheet`, `MapScreen` (estado vacío parroquia → mapa o reporte ordenado) | `sectors_and_monetization_widgets_test.dart`, `map_sectors_integration_test.dart` |
| **RF-05.1** | `SectorsLocalCache` (`bumpoelec_sectors_cache_v1.json`, `<= 40`, `<= 1 MiB`, TTL `300 s`/`120 s`) | `sectors_local_cache_and_repo_test.dart` |
| **RF-05.2** | `SectorsRepository`, `SectorsSearchSheet` (offline con antigüedad + `"Reintentar"`) | `sectors_local_cache_and_repo_test.dart`, `sectors_view_model_test.dart` |
| **RF-05.3** | `RecentSearchEntry` (`recent_query`/`recent_territory`, tope `10`, borrado individual/total, corrupción) | `sectors_local_cache_and_repo_test.dart`, `sectors_view_model_test.dart` |
| **RF-05.4** | `SectorsLocalCache`, `AndroidManifest.xml` (cero GPS/`device_id`, `allowBackup="false"`) | `sectors_local_cache_and_repo_test.dart`, `spec_004_privacy_and_manifest_test.dart` |
| **RF-05.5** | `SectorsHttpClient` (`10 s`, codificación URL segura) | `sectors_http_client_test.dart` |
| **RF-06.1** | `SearchTerritorySelection` (sin `pcode`), `MapViewModel.zoomToReportSelection` | `map_sectors_integration_test.dart` |
| **RF-06.2** | `MapViewModel.selectSearchResult` (`6.2`, `8.5`, `10.2`, `14.0`), `MapCanvasAdapter` | `map_sectors_integration_test.dart` |
| **RF-06.3** | `MapViewModel.selectSearchResult`, `MapScreen` (`centroide` inválido sin mover cámara + aviso) | `map_sectors_integration_test.dart` |
| **RF-06.4** | `MapDetailBottomSheet._buildSearchTerritoryBody` | `map_sectors_integration_test.dart` |
| **RF-07.1** | `MapScreen` (secuencia ordenada de cierre + `clearSelection()` + `ReportModalSheet`) | `map_sectors_integration_test.dart` |
| **RF-07.2** | `MapViewModel.evaluateCanReportDirectly`, `SearchTerritorySelection` (prohíbe `item.h3_index`) | `reports_sector_id_test.dart`, `map_sectors_integration_test.dart` |
| **RF-07.3** | `QueuedReportItem`, `OfflineReportQueueStore` (1-de-3, retrocompatible `schema_version = 1`) | `reports_sector_id_test.dart` |
| **RF-07.4** | `cooldownKeyForSector`, `ReportRepository` (`200` dual `h3`+`sector`; `409` clave enviada) | `reports_sector_id_test.dart` |
| **RF-07.5** | `ReportRepository._transmitQueuedItem` (`404 NOT_FOUND` en `sector_id` sin bucle) | `reports_sector_id_test.dart` |
| **RF-07.6** | `ReportFormViewModel` (cambio opcional a GPS/pin desde `sector`/`parroquia`) | `reports_sector_id_test.dart` |
| **RF-08.1** | `SectorsHttpClient`, `SectorErrorMessages` (`400`/`404`/`408`/`429`/otros `4xx`/`5xx`/timeout/red/vacío) | `sectors_http_client_test.dart`, `sectors_view_model_test.dart` |
| **RF-08.2** | `sector_models.dart` (`tryFromJson` defensivo por ítem vs error de envoltorio) | `sector_models_test.dart` |
| **RF-09.1** | `SectorsSearchSheet`, `SectorResultTile` (WCAG AA `>= 4,5:1` claro/oscuro, icono+texto) | `sectors_and_monetization_widgets_test.dart` |
| **RF-09.2** | Controles interactivos `>= 48 × 48 dp` + `Semantics` | `sectors_and_monetization_widgets_test.dart` |
| **RF-09.3** | Scroll vertical fluido con teclado virtual y escalado de fuente | `sectors_and_monetization_widgets_test.dart` |
| **RF-10.1** | `mobile/lib/core/monetization/*` sin plugins nativos en `pubspec.yaml` ni cambios en manifest | `spec_004_privacy_and_manifest_test.dart` |
| **RF-10.2** | `AppConfig` (`MONETIZATION_ENABLED`, `ADMOB_APP_OPEN_AD_UNIT_ID`, `ADMOB_ANDROID_APP_ID`, `REMOVE_ADS_PRODUCT_ID` → `'remove_ads'`) | `monetization_config_and_store_test.dart` |
| **RF-10.3** | `AppConfig.hasValidAppOpenAdUnitId`, `MonetizationController` (regex sin crash ni afectar IAP) | `monetization_config_and_store_test.dart`, `monetization_controller_test.dart` |
| **RF-11.1–11.5** | `MonetizationController`, `NoOp*Client`, `MapControlsOverlay`, APK *merged manifest* | `monetization_controller_test.dart`, `sectors_and_monetization_widgets_test.dart`, `spec_004_privacy_and_manifest_test.dart` |
| **RF-12.1–12.5** | `MonetizationController` (*entitlement* previo, 1 *cold start*, UMP, `<= 4 s`, `> 4 h`, no `resumed`, supresión/`disposeAd`) | `monetization_controller_test.dart` |
| **RF-13.1–13.4** | `MonetizationController`, `MonetizationSheet` (*single-flight*, `purchased`/`restored`, `completePurchase`, reconciliación) | `monetization_controller_test.dart`, `sectors_and_monetization_widgets_test.dart`, `map_sectors_integration_test.dart` |
| **RF-14.1–14.4** | Auditoría de secretos/privacidad, `AndroidManifest.xml` intacto y deuda técnica documentada | `spec_004_privacy_and_manifest_test.dart` |
