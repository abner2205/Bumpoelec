# Memoria del Proyecto Bumpoelec

Este documento almacena el estado persistente, decisiones técnicas y el historial de progreso de **Bumpoelec**.

---

## 1. Estado Actual del Sistema

- **Versión / Stack**: Monorepo operativo — Backend en **Rust (`Axum` + `Tokio` + `SQLx` + `h3o` + `moka`) + PostgreSQL/PostGIS** y base estructural móvil en **Flutter (Dart) + MapLibre Native** (Android / Google Play Store).
- **Estado de Compilación y Pruebas**:
  - Spec `001-nucleo-backend-geoespacial` **Completada** (`T1` a `T10`, `VEREDICTO: APROBADO` por el Reviewer — 17/17 RF conformes; `111/111` tests Rust + `Dockerfile` multi-stage verificados).
  - Spec `002-mapa-vectorial-maplibre` **Completada** (`T1` a `T10`, `VEREDICTO: APROBADO` por el Reviewer — 16/16 RF conformes): `flutter analyze` limpio, `145/145` tests Flutter en verde, `flutter build apk --debug` exitoso (`app-debug.apk`), `118/118` tests Rust (incluyendo `export_mobile_boundaries`), `AndroidManifest.xml` sin `ACCESS_BACKGROUND_LOCATION` y 3 assets `.geojson.gz` generados (`954` bytes sobre fixtures, `<= 2,5 MiB`).
  - Spec `003-reportes-y-cola-offline` **Completada** (`T1` a `T10`, `VEREDICTO: APROBADO` por el Reviewer — 10/10 RF conformes): `flutter analyze` limpio, `315/315` tests Flutter en verde, `flutter build apk --debug` exitoso (`app-debug.apk`), `android:allowBackup="false"` sin `ACCESS_BACKGROUND_LOCATION` en `AndroidManifest.xml`, cero cambios en `backend/` y auditoría de privacidad sin exposición de `lat`/`lng`/`device_id`.
  - Spec `004-buscador-sectores-y-monetizacion` **Completada** (`T1` a `T10`, `VEREDICTO: APROBADO` por el Reviewer — 14/14 RF conformes): `flutter analyze` limpio (0 issues), `450/450` tests Flutter en verde (incluye corrección y 4 tests de integración offline/online de `RF-05.3`), `flutter build apk --debug` exitoso (`app-debug.apk` compilado en `T10`, `234.253.215` bytes / `223,4 MB`), *merged manifest* verificado con `android:allowBackup="false"` y ausencia de `AD_ID`, `ACCESS_ADSERVICES_*`, `BILLING`, `APPLICATION_ID`, `MobileAdsInitProvider` y `ACCESS_BACKGROUND_LOCATION`, cero logs prohibidos en `mobile/lib/`, y `git diff --stat` vacío en `backend/`, `backend/openapi.yaml`, `mobile/pubspec.yaml`, `mobile/pubspec.lock` y `mobile/android/app/src/main/AndroidManifest.xml`.
- **Entorno Local Detectado**: `rustc`/`cargo` (`1.100.1`), `Flutter SDK` (`3.50.3` + Android SDK), `Docker` con contenedor `bumpoelec-postgis` (`postgis/postgis:16-3.4-alpine` en `localhost:5432`), `node`, `npm`, `npx`, `java`, `git` y `adb` disponibles.
- **Persistencia / Datos**: PostgreSQL 16 + PostGIS 3.4 (`0001_initial_schema.sql` con `postgis`, `pg_trgm`, `unaccent`), ingesta idempotente (`ingest_territories`) sobre HDX/OCHA Venezuela, sectores OSM, capa referencial OpenInfraMap (`power=*`) y fixtures locales reproducibles en `data-pipeline/fixtures/`.
- **Servicios / Interfaces**: API REST geoespacial documentada fielmente en `backend/openapi.yaml` (`/health`, `/api/v1/reports/outage`, `/api/v1/reports/restoration`, `/api/v1/map/state`, `/api/v1/map/infrastructure`, `/api/v1/territories/*`, `/api/v1/sectors/search`), consenso sensible (45 min), TTL de 12 h con consistencia inmediata on-read/on-write + worker Tokio, cooldown 30 min (`409`), rate limit CGNAT (`429`), caché `moka` + `ETag` y privacidad por diseño (`HmacDeviceHasher` + `PrivacyTraceLayer`).

---

## 2. Decisiones Arquitectónicas Registradas

| Fecha | Decisión | Razón / Impacto |
| :--- | :--- | :--- |
| 2026-12-18 | Adopción de arquitectura Multiagente SDD | Separación de roles (Coordinator, Planner, Implementer, Reviewer) para garantizar especificaciones EARS claras y pruebas en verde antes de publicar cambios. |
| 2026-12-18 | Backend en **Rust (`Axum` + `SQLx` + `h3o`)** + **PostgreSQL/PostGIS** | Máxima eficiencia de RAM/CPU para soportar picos súbitos durante apagones masivos en un VPS económico, con cálculo H3 ultrarrápido y motor TTL integrado. |
| 2026-12-18 | Frontend móvil en **Flutter + MapLibre Native** | Alto rendimiento en Android gama baja/media (mercado venezolano), soporte nativo de `pmtiles://` y OpenFreeMap sin costos por carga de mapas, y base lista para iOS futuro. |
| 2026-12-18 | Delimitación híbrida de sectores (**H3 + HDX/OCHA + OSM + OpenInfraMap**) | OpenInfraMap cubre bien alta tensión pero no circuitos locales completos; combinar H3 (Res 8/7) con parroquias oficiales HDX/OCHA y sectores OSM garantiza cobertura 100% de Venezuela, precisión comunitaria y privacidad. |
| 2026-12-18 | Monetización no intrusiva (1 App Open Ad al inicio + IAP `remove_ads`) | Cumple políticas de Google Play/AdMob sin degradar la experiencia de consulta rápida durante emergencias eléctricas. |

---

## 3. Registro de Especificaciones (Specs)

| ID | Nombre | Estado | Resumen |
| :--- | :--- | :--- | :--- |
| `001` | `001-nucleo-backend-geoespacial` | Completada | Implementación y validación RF por RF (`RF-01`–`RF-17`, `VEREDICTO: APROBADO`): base del monorepo, PostGIS + ingesta idempotente, motor de consenso/TTL/cooldown, rate limit CGNAT, `/map/state` (5 niveles + `ETag`), OpenInfraMap desacoplado, búsqueda `pg_trgm`/`unaccent`, privacidad por diseño, `openapi.yaml` sincronizado, `Dockerfile` multi-stage verificado y 111/111 tests Rust + 1/1 Flutter en verde. |
| `002` | `002-mapa-vectorial-maplibre` | Completada | Implementación y validación RF por RF (`RF-01`–`RF-16`, `VEREDICTO: APROBADO`): mapa vectorial `maplibre` (OpenFreeMap / `.pmtiles`), assets locales `gzip` (`estados`, `municipios`, `parroquias`) exportados desde Rust (`954` bytes sobre fixtures, `<= 2,5 MiB`), temas claro/oscuro WCAG AA en vivo sin refetch HTTP, leyenda no cromática, zoom con histéresis `±0,3` y degradación WGS84, H3 Res 7/8 en `Isolate.run`, OpenInfraMap desacoplado con precedencia táctil `>= 16 dp`, *bottom sheet* único no apilable con extensión `"Reportar en esta zona"` / `"Acercar para reportar"`, GPS *one-shot* con validación local Venezuela (`15 km`), caché LRU (`<= 20` entradas / `<= 5 MB`) + `ETag`/`304`, y `145/145` tests Flutter + `118/118` tests Rust + `flutter build apk --debug` en verde. |
| `003` | `003-reportes-y-cola-offline` | Completada | Implementación y validación RF por RF (`RF-01`–`RF-10`, `VEREDICTO: APROBADO`, cero cambios en `backend/`): `DeviceIdService` (ASCII 32 chars, `allowBackup="false"`), `ConnectivityMonitor`, `ReportHttpClient` (`10 s`, gzip, `200`/`200` malformado/`400`/`404`/`408`/`409`/`429`/otros `4xx`/`5xx`), validación `VET` (`UTC-4`) / `0,5 h` / WGS84 `15 km`, `OfflineReportQueueStore` versionado sin `lat`/`lng`/`device_id`, `ReportRepository` (H3 Res 8 en memoria, cooldown unificado, FIFO `<= 20`, backoff exponencial, saltos de reloj, drenado secuencial), `ReportFormViewModel`/`OfflineQueueViewModel`, 4 widgets WCAG AA, integración con `MapViewModel`/`MapScreen`, auditoría de privacidad con canarios y `315/315` tests Flutter + `flutter analyze` + `flutter build apk --debug` en verde. |
| `004` | `004-buscador-sectores-y-monetizacion` | Completada | Implementación y validación RF por RF (`RF-01`–`RF-14`, `VEREDICTO: APROBADO`, cero cambios en `backend/`, `backend/openapi.yaml`, `mobile/pubspec.yaml` y `AndroidManifest.xml`): buscador difuso (`normalizeSectorQuery` 100 chars, `< 2` sin HTTP, *debounce* `300 ms`, *stale responses*, `limit=20`, deduplicación `(nivel, id)`), navegador jerárquico (`Estado → Municipio → Parroquia → Sector`, estado vacío de parroquia), `SectorsLocalCache` aislado (`bumpoelec_sectors_cache_v1.json`, `<= 40` / `<= 1 MiB`, TTL `300 s`/`120 s`, `10` recientes tipados sin GPS/`device_id`, propagación offline de `recent_territory` en `RF-05.3`), `SearchTerritorySelection` sin `pcode` + zooms (`6.2`/`8.5`/`10.2`/`14.0`), guardián global modal, `sector_id` en reportes con compatibilidad `schema_version = 1` y `404` limpio, capa de monetización desacoplada tras `MONETIZATION_ENABLED=false` (`NoOp*` + `LocalEntitlementStore` `bumpoelec_entitlements_v1.json` + `MonetizationController`/`MonetizationSheet`), `450/450` tests Flutter + `flutter analyze` + `flutter build apk --debug` (`T10`) + verificación de *merged manifest* en verde. |

---

## 4. Deuda Técnica y Pendientes Inmediatos

1. **Pull Request y fusión de Spec `004`**: Revisar y fusionar el PR de `feat/004-buscador-sectores-y-monetizacion` hacia `main` con el equipo (Specs `001`, `002` y `003` ya fusionadas en `main` mediante PR #1, PR #2 y PR #3).
2. **Ingesta de datasets productivos reales**: Descargar y cargar los datasets completos de Venezuela (HDX/OCHA COD-AB 25 Estados / 336 Municipios / 1.135 Parroquias, Geofabrik OSM sectores y OpenInfraMap `power=*`) usando `data-pipeline/README.md` y `ingest_territories`, y regenerar los assets móviles con `export_mobile_boundaries` verificando `<= 2,5 MiB`.
3. **Futura Spec de Activación de Monetización**: Conectar los plugins nativos `google_mobile_ads` e `in_app_purchase` en `mobile/pubspec.yaml` sobre los puertos ya creados en `mobile/lib/core/monetization/`, configurar `ADMOB_ANDROID_APP_ID` vía Gradle/entorno fuera de Git, actualizar `AD_ID` y Seguridad de Datos en Google Play Console (cuando exista cuenta bancaria compatible con *payouts*) y evaluar validación en servidor contra Google Play Developer API (`RF-14.4`).
