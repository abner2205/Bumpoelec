# Plan de Implementación: 002 - Mapa Vectorial MapLibre y Capas Eléctricas (H3 / OpenInfraMap)

**Spec de referencia:** `specs/002-mapa-vectorial-maplibre/spec.md` (`Estado: Aprobado`)
**Fecha:** 2026-12-19

---

## 1. Arquitectura y Componentes Afectados

La aplicación móvil adopta una arquitectura **Flutter MVVM por capas** alineada con `AGENTS.md` §1 y la skill `flutter-apply-architecture-best-practices`, manteniendo el dominio 100 % en Dart puro (sin plugins nativos ni FFI obligatorios en pruebas) para garantizar ejecución rápida y determinista de `flutter test` en Windows.

### A. `mobile/lib/core/` (Configuración, Red, Caché, Ubicación y Tema)

- `mobile/lib/core/config/app_config.dart`:
  - Lectura tipada de parámetros `--dart-define`: `API_BASE_URL`, `BASEMAP_PMTILES_URL` (URL HTTPS o ruta local `file://` opcional; vacío usa OpenFreeMap por defecto), `BASEMAP_STYLE_LIGHT_URL`, `BASEMAP_STYLE_DARK_URL`.
  - Constantes configurables y validadas:
    - Topes de área WGS84 alineados con el backend: `maxAreaH3Res8 = 0.5`, `maxAreaH3Res7 = 12.0`, `maxAreaInfrastructure = 4.0`.
    - `mapDebounceMs = 450` (acotado al rango `300..600 ms`).
    - `httpTimeout = Duration(seconds: 10)`, `basemapStyleTimeout = Duration(seconds: 12)`, `gpsTimeout = Duration(seconds: 8)`.
    - `manualRefreshCooldown = Duration(seconds: 2)`, `resumeStaleThreshold = Duration(seconds: 60)`, `offlineStaleWarningThreshold = Duration(hours: 12)`.
    - Cuotas: `tileCacheMaxBytes = 50 * 1024 * 1024` (`50 MB`), `localCacheMaxEntries = 20`, `localCacheMaxBytes = 5 * 1024 * 1024` (`5 MB`), `adminAssetsMaxBytes = 2621440` (`2,5 MB`).
    - Margen costero/insular de Venezuela: `venezuelaCoastMarginKm = 15.0`.
- `mobile/lib/core/network/map_http_client.dart`:
  - Cliente HTTP asíncrono basado en `http` / `dart:io` con soporte transparente de compresión `gzip`/`br` (`Accept-Encoding: gzip`).
  - Timeout estricto de `10 s` por petición, soporte de `ETag` / `If-None-Match` → `304 Not Modified` y lectura de `Cache-Control: max-age=...`.
  - Cancelación cooperativa mediante tokens/contadores de secuencia monotónica independiente por canal (`mapState`, `infrastructure`) para descartar respuestas obsoletas o fuera de orden.
  - Política de **cero logging** de coordenadas GPS exactas, `device_id` o cabeceras sensibles; solo registra parámetros agregados/diagnóstico seguros cuando sea necesario.
- `mobile/lib/core/cache/local_map_cache.dart`:
  - Caché persistida local con política **LRU** (`<= 20` entradas de estado de mapa y `<= 5 MB` totales incluyendo cualquier entrada opcional de infraestructura).
  - Esquema versionado (`schemaVersion = 1`) almacenando por clave: `key`, `etag`, `payload` (texto JSON compacto), `savedAt` (`guardado_at`), `lastVerifiedAt` y `maxAgeSeconds`.
  - **Actualización de verificación en `304`** (cierre de observación QA #3): al recibir `304 Not Modified` con entrada íntegra, actualiza `lastVerifiedAt` (y `maxAgeSeconds` si vino en la cabecera `Cache-Control`) en memoria y disco para mantener coherencia con el refresco en `resume (> 60 s)` y el aviso de obsolescencia (`> 12 h`).
  - Detección de corrupción o versión incompatible con purga silenciosa y segura (`clearAll()`), sin provocar cierres inesperados.
  - Almacenamiento abstraído mediante una interfaz `KeyValueFileStore` (implementación de disco con `path_provider` en producción y `InMemoryFileStore` en pruebas).
- `mobile/lib/core/location/location_service.dart`:
  - Adaptador sobre `geolocator` (con interfaz abstracta `LocationService` inyectable para tests) que ejecuta exclusivamente lecturas puntuales (*one-shot*) con timeout de `8 s`.
  - Compatible con permisos aproximado (`ACCESS_COARSE_LOCATION`) y preciso (`ACCESS_FINE_LOCATION`) en Android 12+; **sin suscripciones ni permisos en segundo plano**.
  - Persiste únicamente una bandera booleana local de si el usuario ya rechazó el diálogo inicial de permiso (`shared_preferences`), **nunca coordenadas GPS**.
  - Diferencia explícitamente `LocationOutcome`: `success(lat, lng)` (efímero en memoria), `serviceDisabled`, `permissionDenied`, `permissionDeniedForever`, `timeout`, `sensorError`.
  - Expone accesos seguros para abrir Ajustes de Ubicación (`openLocationSettings`) o Ajustes de la aplicación (`openAppSettings`).
- `mobile/lib/core/theme/bumpoelec_theme.dart`:
  - Temas claro y oscuro `ThemeData` (sobre `material_ui: ^1.1.0`) sincronizados con `Brightness` del sistema operativo.
  - Paleta semántica verificada por pruebas unitarias de luminancia relativa para cumplir **WCAG AA (`>= 4,5:1`)** en textos, etiquetas y controles superpuestos.
  - Tokens visuales no cromáticos por estado (`con_luz`, `sin_luz_probable`, `sin_luz_confirmado`, `sin_datos`): color, color de borde, grosor de borde, patrón/guión, opacidad de relleno, icono Material y etiqueta en español.

### B. `mobile/lib/features/map/domain/` (Dart Puro — 100 % Testeable sin Plugins)

- `mobile/lib/features/map/domain/map_models.dart`:
  - Modelos inmutables fieles a `backend/openapi.yaml`: `MapLevel`, `CellStatus`, `ResolutionOrigin`, `FranjaHabitual`, `InfrastructureKind`, `AggregatedCounts`, `MapH3Res8Item`, `MapAggregatedItem`, `MapStatePayload`, `InfrastructureItem`, `InfrastructurePayload`, `GeoBounds`, `GeoPoint`, `AdminBoundaryFeature`, `AdminGeometryCollection`, `MapSelection`, `MapFreshnessInfo`.
  - Parseo defensivo: omite valores nulos/inesperados sin producir `null`/`NaN`, acepta `items: []`, ignora geometrías de infraestructura malformadas individualmente y preserva campos opcionales como `null`.
- `mobile/lib/features/map/domain/zoom_level_resolver.dart`:
  - Rangos nominales: `estado (< 7,0)`, `municipio (7,0..9,5)`, `parroquia (9,5..11,5)`, `h3_res7 (11,5..13,5)`, `h3_res8 (>= 13,5)`.
  - Histéresis `±0,3` en cada frontera `{7.0, 9.5, 11.5, 13.5}` (`>= B + 0.3` para bajar a nivel más fino; `< B - 0.3` para subir a nivel más grueso).
  - Cálculo de envolvente WGS84 alineada a ejes desde los vértices visibles del *viewport* (compensando `bearing` y `tilt`).
  - *Clamp* (`lng ∈ [-180, 180]`, `lat ∈ [-90, 90]`), rechazo de valores no finitos o degenerados (`min >= max`), cuantización determinista a **3 decimales hacia afuera** (`floor` en `min`, `ceil` en `max`) y serialización CSV con **punto decimal invariante (`.`)** independiente del *locale*.
  - Cadena preventiva de degradación tras cuantización: `h3_res8 (> 0.5°²) → h3_res7 (> 12.0°²) → parroquia`, exponiendo bandera `wasDegraded` para aviso discreto.
  - Elegibilidad de OpenInfraMap: `toggleEnabled && zoom >= 10.0 && quantizedArea <= maxAreaInfrastructure (4.0°²)`.
- `mobile/lib/features/map/domain/h3_boundary_service.dart`:
  - Interfaz abstracta `H3BoundaryService` que convierte lotes de índices H3 (`List<String>`) a polígonos WGS84 cerrados (`Map<String, List<GeoPoint>>`), descartando individualmente índices inválidos o corruptos.
  - Implementación productiva `H3FlutterBoundaryService` sobre `h3_flutter_plus` ejecutando lotes grandes fuera del hilo principal mediante `Isolate.run` (cuando el lote supera un umbral práctico, p. ej., 40 celdas) para mantener 60 fps en gama baja/media.
  - Inyectable con una implementación pura/fake en `flutter test` para evitar dependencia de `.dll` nativas FFI en Windows.
- `mobile/lib/features/map/domain/venezuela_geo_validator.dart`:
  - Validador 100 % local (*ray-casting* sobre polígonos/multipolígonos de Estados de Venezuela + cálculo de distancia haversine punto-segmento para aplicar el margen costero/insular de `15 km`, incluyendo Dependencias Federales).
  - **Resiliencia ante assets de Estados corruptos** (cierre de observación QA #2): si no se cargaron polígonos de Estados válidos, retorna `VenezuelaCheckResult.unavailable` y la capa de presentación aplica fallback seguro a la vista nacional sin transmitir coordenadas GPS al servidor.
- `mobile/lib/features/map/domain/touch_hit_resolver.dart`:
  - Conversión de radio táctil mínimo **`>= 16 dp`** a tolerancia geográfica/pantalla para subestaciones (puntos/polígonos) y líneas (`LineString`/`MultiLineString`).
  - Precedencia determinista: **celda H3 / territorio con datos > infraestructura (`substation > line`, más cercano) > territorio administrativo `sin_datos`**.
  - Si un toque intercepta simultáneamente una celda/territorio con datos e infraestructura dentro del radio, devuelve la selección primaria junto con `secondaryInfrastructure`.
  - Toque en área vacía devuelve `null` para cerrar el *bottom sheet*.
- `mobile/lib/features/map/domain/map_formatters.dart`:
  - Formateo de `expiracion_ttl` en **hora local de Venezuela (`UTC-4` / VET)** + tiempo restante aproximado sin valores negativos.
  - Redondeo de `tiempo_estimado_mediana` a **1 decimal** en horas (oculto defensivamente si la mediana es nula/ausente aunque `tiempo_estimado_muestras > 0`, o si `muestras == 0`).
  - Traducciones exactas: `manana → Mañana`, `tarde → Tarde`, `noche → Noche`, `irregular → Irregular`, `comunitario → "Confirmado por la comunidad"`, `ttl_automatico → "Restablecido automáticamente tras 12 h"`.
  - Etiqueta de ausencia temporal: `"Sin reportes registrados"`; indicador de antigüedad offline (`"Sin conexión · Hace X min/h"`) y bandera de obsolescencia cuando supera `12 h`.

### C. `mobile/lib/features/map/data/` (Repositorios y Assets Locales)

- `mobile/lib/features/map/data/admin_boundaries_repository.dart`:
  - Carga y descomprime (`gzip` vía `dart:io` / `ZLibCodec` en `Isolate.run`) los assets locales empaquetados `mobile/assets/boundaries/{estados,municipios,parroquias}.geojson.gz`.
  - Une cada polígono local por `pcode` con `MapStatePayload`: polígonos ausentes en la API se marcan `sin_datos`; `pcode` retornado por la API sin geometría local se descarta individualmente.
  - Preserva `parroquia_id` numérico cuando el backend lo reporta (o desde el campo `id` de `MapAggregatedItem` en nivel `parroquia`).
  - Si un asset falla al leerse o está corrupto, registra el error de forma no bloqueante y retorna estado degradado sin bloquear mapa base ni capas H3.
- `mobile/lib/features/map/data/map_state_repository.dart`:
  - Construye la clave de caché por `level` (omitiendo `bbox` en `estado`, `municipio` y `parroquia`) o por `level|bbox_cuantizado` (`h3_res7`, `h3_res8`).
  - Envía `If-None-Match` cuando hay entrada LRU válida.
  - Ante `304 Not Modified`: si existe caché íntegra, actualiza `lastVerifiedAt` (y `maxAgeSeconds`) y conserva datos en memoria; si falta o está corrupta, ejecuta **un único reintento** sin `If-None-Match`.
  - Ante error de red/timeout/`5xx`/`400`, intenta servir entrada LRU aplicable o capa administrativa general cacheada, retornando metadatos `isOffline`/`savedAt`/`lastVerifiedAt`/`isStaleOver12h`; en primer arranque sin caché devuelve estado vacío recuperable.
- `mobile/lib/features/map/data/infrastructure_repository.dart`:
  - Canal totalmente desacoplado de `MapStateRepository` para `GET /api/v1/map/infrastructure`.
  - Cancelable/descartable al instante mediante secuencia monotónica cuando se apaga el *toggle*.
  - Sin bucles automáticos de reintento ante `503 SERVICE_UNAVAILABLE`, timeout o error de red; reintenta solo por acción manual (botón refresco o reactivar *toggle*) o tras el siguiente cambio válido de *viewport* con *debounce*.

### D. `mobile/lib/features/map/presentation/` (MVVM + Widgets MapLibre)

- `mobile/lib/features/map/presentation/map_view_model.dart`:
  - `ChangeNotifier` con snapshot inmutable `MapUiState`.
  - Orquesta *debounce* de `450 ms`, *throttling* de refresco manual (`2 s` + bloqueo mientras hay refresco en vuelo), cambio de tema en vivo (`setBrightness`) con re-inyección de capas desde memoria **sin refetch HTTP**, y selección única en *bottom sheet*.
  - **Cierre de observación QA #1**: expone `canReportDirectly` como `true` únicamente en `h3_res8` (con `h3_index`) y en `parroquia` cuando existe `parroquiaId` numérico válido; si una parroquia local está en `sin_datos` sin `parroquia_id` numérico, el botón `"Reportar en esta zona"` se deshabilita/oculta mostrando una guía breve (`"Acerca al sector para reportar o espera datos de red"`).
  - **Cierre de observación QA #4**: cuando `onLifecycleResumed()` dispara refresco automático (porque `elapsed > 60 s` o `max-age`) y la petición falla por conectividad/timeout, activa inmediatamente el indicador offline preservando la caché visible y su antigüedad.
  - Descarta cualquier fix GPS inicial si `userInteracted` es `true` antes de completarse la lectura.
  - `onLifecyclePaused()` cancela timers/peticiones en vuelo; `dispose()` libera recursos y cancela todo explícitamente.
- `mobile/lib/features/map/presentation/widgets/map_canvas_adapter.dart`:
  - Envuelve el paquete moderno `maplibre` tras una abstracción `MapCanvasAdapter` para mantener `MapScreen` testeable en `flutter test` sin plataforma nativa Android.
  - Configura estilo claro/oscuro (OpenFreeMap por defecto o `pmtiles://` si `BASEMAP_PMTILES_URL` está definido), cuota de caché de teselas LRU (`50 MB` en configuración de red/MapLibre cuando el SDK lo exponga y documentando cualquier ajuste nativo), y *timeout* de `12 s` con fondo neutro coherente con el tema activo y aviso de reintento no bloqueante.
  - Inyecta fuentes GeoJSON separadas sobre el mapa base (patrón de dos fuentes de `maplibre-tile-sources`): coropleta administrativa, hexágonos H3 (`fill` + `line` con grosor/guión/opacidad diferenciados no solo por color), resaltado de selección e infraestructura (`line` + `circle`/polígono).
  - En `onStyleLoaded` (incluyendo cambio de tema en vivo), re-inyecta todas las capas activas desde memoria sin refetch HTTP.
- `mobile/lib/features/map/presentation/widgets/map_legend_widget.dart`:
  - Leyenda compacta accesible con los 4 estados (`con_luz`, `sin_luz_probable`, `sin_luz_confirmado`, `sin_datos`): color + icono + texto en español, adaptable en vertical, horizontal y pantalla dividida.
- `mobile/lib/features/map/presentation/widgets/map_controls_overlay.dart`:
  - Botón/chip de *toggle* de infraestructura OpenInfraMap (apagado por defecto), botón **"Mi ubicación"** (siempre visible), botón de **refresco manual** (indicador de carga/*throttling*), banners no bloqueantes (offline + antigüedad + aviso `> 12 h`, degradación por amplitud de vista, `"Acércate para ver subestaciones y líneas"`, error de estilo base / assets locales / infraestructura, estado vacío inicial con **"Reintentar"**).
- `mobile/lib/features/map/presentation/widgets/map_detail_bottom_sheet.dart`:
  - Único panel inferior deslizable (no apilable) para territorio administrativo, `h3_res7`, `h3_res8` e infraestructura referencial.
  - Incluye referencia secundaria de infraestructura cuando coexiste con una celda/territorio con datos.
  - Botón **"Reportar en esta zona"** (callback desacoplado listo para Spec `003`; deshabilitado con guía si es parroquia `sin_datos` sin `parroquia_id` numérico) o **"Acercar para reportar"** en `estado`, `municipio` y `h3_res7`.
- `mobile/lib/features/map/presentation/widgets/map_attribution_bar.dart`:
  - Barra compacta siempre visible y sin obstrucciones con atribución obligatoria de **OpenStreetMap**, proveedor cartográfico vectorial activo (OpenFreeMap o Protomaps) y **OpenInfraMap** cuando la capa esté activa, respetando `SafeArea` en vertical, horizontal y pantalla dividida.
- `mobile/lib/features/map/presentation/map_screen.dart` y `mobile/lib/main.dart`:
  - Ensamblaje de dependencias, observador `WidgetsBindingObserver` (ciclo de vida `paused`/`resumed` + `didChangePlatformBrightness`), disposición responsiva (`OrientationBuilder` / `LayoutBuilder`) y callback de extensión `onReportRequested` desacoplado.

### E. Generación Reproducible de Assets Locales y Configuración Android

- `backend/src/bin/export_mobile_boundaries.rs`:
  - Binario Rust auxiliar que consulta `estados`, `municipios` y `parroquias` en PostGIS (o carga desde `data-pipeline/fixtures` vía flujo existente), aplica `ST_SimplifyPreserveTopology` con tolerancia calibrada por nivel (`estado`, `municipio`, `parroquia`) en WGS84, serializa GeoJSON compacto (`pcode`, `nombre`, geometría redondeada a 5 decimales) y comprime con `flate2` (gzip nivel 9).
  - Verifica que la suma de los tres archivos `{estados,municipios,parroquias}.geojson.gz` sea **`<= 2,5 MB`** y falla explícitamente si excede el presupuesto.
  - Añade dependencia `flate2 = "1"` en `backend/Cargo.toml` (sin tocar endpoints ni esquema SQL).
- `mobile/assets/boundaries/{estados,municipios,parroquias}.geojson.gz`:
  - Assets iniciales reproducibles generados desde los fixtures locales de PostGIS/Venezuela para desarrollo, pruebas y compilación APK; declarados en `mobile/pubspec.yaml`.
- `data-pipeline/README.md`:
  - Documentación del comando PowerShell para regenerar los assets móviles cuando se ingesten los 25/336/1.135 polígonos reales de HDX/OCHA.
- `mobile/android/app/src/main/AndroidManifest.xml`:
  - Permisos explícitos: `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_COARSE_LOCATION`, `ACCESS_FINE_LOCATION`.
  - Verificación explícita de ausencia total de `ACCESS_BACKGROUND_LOCATION`.

### F. Paquetes Nuevos en `mobile/pubspec.yaml`

Compatibles con `sdk: ^3.14.3` y `material_ui: ^1.1.0`:
- `maplibre` (paquete moderno de MapLibre Native en Flutter).
- `http` (peticiones REST compactas con compresión y cabeceras `ETag`/`If-None-Match`).
- `geolocator` (lectura GPS puntual y detección de estado de servicio/permisos Android 12+).
- `h3_flutter_plus` (generación local de límites hexagonales Uber H3 Res 7/8).
- `path_provider` (directorio local seguro para caché LRU `<= 5 MB`).
- `shared_preferences` (bandera booleana de permiso inicial rechazado; cero coordenadas).

---

## 2. Decisiones Técnicas y Alternativas Descartadas

- **Decisión 1 — Paquete moderno `maplibre` detrás de `MapCanvasAdapter`**:
  - *Elegido*: Usar `maplibre` encapsulado en `MapCanvasAdapter` con interfaz desacoplada para `flutter test`.
  - *Descartado*: `maplibre_gl` heredado o acoplar widgets directamente al controlador nativo (dificulta pruebas automatizadas en Windows y genera deuda ante cambios de API en Flutter 3.50).
- **Decisión 2 — Patrón de dos fuentes (Mapa base vectorial + GeoJSON dinámico separado)**:
  - *Elegido*: Mantener OpenFreeMap/`.pmtiles` como estilo base independiente e inyectar coropletas, H3 e infraestructura como fuentes GeoJSON separadas desde memoria (alineado con `maplibre-tile-sources`).
  - *Descartado*: Fusionar datos eléctricos dentro del `.pmtiles` (inviable porque el estado cambia en tiempo real y obligaría a regenerar el tileset).
- **Decisión 3 — Protocolo `.pmtiles` configurable vía `--dart-define` usando `url:`**:
  - *Elegido*: Inyectar `BASEMAP_PMTILES_URL` por compilación/entorno usando `url: 'pmtiles://...'` en la fuente vectorial para leer `minzoom`/`maxzoom` del encabezado (alineado con `maplibre-pmtiles-patterns`).
  - *Descartado*: Plantilla manual `tiles: ['pmtiles://.../{z}/{x}/{y}']` (rompe el *overzoom* automático) o pantalla de ajustes en esta spec (fuera de alcance).
- **Decisión 4 — Polígonos administrativos locales `gzip` exportados por Rust (`export_mobile_boundaries`)**:
  - *Elegido*: Reutilizar PostGIS `ST_SimplifyPreserveTopology` + `flate2` desde un binario Rust auxiliar para generar `{estados,municipios,parroquias}.geojson.gz` (`<= 2,5 MB`) y unir en cliente por `pcode`.
  - *Descartado*: Añadir nuevos endpoints de geometrías en el backend (descartado por spec) o depender de scripts Python/GDAL en Windows (rompe reproducibilidad del entorno actual).
- **Decisión 5 — Abstracción `H3BoundaryService` + `Isolate.run`**:
  - *Elegido*: Desacoplar `h3_flutter_plus` detrás de una interfaz abstracta e invocar `Isolate.run` para lotes grandes.
  - *Descartado*: Llamar directamente al binding FFI desde el ViewModel o en pruebas unitarias (bloquea el hilo UI en gama baja y rompe `flutter test` en Windows sin `.dll` nativa).
- **Decisión 6 — Caché local LRU acotada + cuantización de `bbox` + `ETag` en vez de BD pesada**:
  - *Elegido*: Almacén ligero de archivos JSON versionado (`<= 20` entradas, `<= 5 MB`, LRU) + `lastVerifiedAt` actualizado en `304`.
  - *Descartado*: SQLite/Drift o Isar (sobre-ingeniería para <= 20 payloads compactos y mayor peso de binario).
- **Decisión 7 — Privacidad y GPS *one-shot* con validación local (`15 km`)**:
  - *Elegido*: Lectura puntual `8 s`, validación ray-casting + haversine contra polígonos locales de Estados con fallback seguro a vista nacional si los assets están corruptos, y bandera local sin coordenadas.
  - *Descartado*: `getPositionStream` continuo o consultar al backend para validar si el usuario está en Venezuela (expone ubicación exacta y consume batería/red).
- **Decisión 8 — Cierre explícito de las 4 observaciones QA del Reviewer**:
  - Parroquia `sin_datos` sin `parroquia_id` numérico → botón `"Reportar en esta zona"` deshabilitado/guiado.
  - Assets de Estados corruptos → validación GPS retorna no disponible y aplica fallback a vista nacional sin enviar coordenadas.
  - Respuesta `304` → actualiza `lastVerifiedAt` en la entrada LRU para `resume (> 60 s)` y obsolescencia (`> 12 h`).
  - Fallo de refresco en `resume` sin red → activa indicador offline inmediatamente conservando la caché visible.

---

## 3. Estrategia de Pruebas

- **Pruebas unitarias y de widgets en `mobile/test/` (`Push-Location mobile; flutter test; Pop-Location`)**:
  - `zoom_level_resolver_test.dart`: rangos nominales, histéresis `±0,3`, rotación/inclinación WGS84, *clamp*, formato CSV con `.` invariante bajo *locale* coma, cuantización 3 decimales hacia afuera, degradación `h3_res8 → h3_res7 → parroquia`, rechazo de `bbox` degenerado/no finito y elegibilidad OpenInfraMap.
  - `map_models_and_formatters_test.dart`: parseo fiel a `openapi.yaml`, `items: []`, `sin_datos` defensivo, mediana nula con muestras `> 0`, `expiracion_ttl` en VET (`UTC-4`) sin negativos, traducciones (`Mañana`, `comunitario`, `ttl_automatico`, `"Sin reportes registrados"`), antigüedad y aviso `> 12 h`, verificación WCAG AA (`>= 4,5:1`) en claro/oscuro.
  - `touch_hit_and_geo_validator_test.dart`: radio `>= 16 dp`, precedencia `H3/territorio con datos > infraestructura (substation > line, más cercano) > sin_datos`, referencia secundaria de infraestructura, toque vacío, validación local de Venezuela continental + insular (Los Roques) + margen `15 km`, fuera del país, y fallback cuando assets de Estados están corruptos.
  - `h3_and_repositories_test.dart`: descarte individual de índices H3 inválidos, unión por `pcode` (`sin_datos` para ausentes, descarte de `pcode` desconocido), assets corruptos no bloqueantes, omisión de `bbox` en niveles administrativos, `ETag`/`304` con actualización de `lastVerifiedAt`, reintento único en `304` sin caché, cancelación de infraestructura al apagar *toggle*, ausencia de bucles tras `503`.
  - `local_cache_and_http_client_test.dart`: LRU `<= 20` entradas y `<= 5 MB` (incluyendo infraestructura), purga silenciosa ante corrupción/versión incompatible, timeout `10 s`, secuencia monotónica por canal, `Accept-Encoding: gzip`, cero logging de GPS/`device_id`.
  - `location_service_test.dart`: timeout `8 s`, aproximado vs preciso, no repite diálogo tras rechazo, diferenciación GPS apagado vs permiso denegado permanentemente, cero llamadas de persistencia de coordenadas.
  - `map_view_model_test.dart`: *debounce* `450 ms`, *throttling* manual `2 s`, descarte de fix GPS tardío tras gesto manual, cambio de tema en vivo sin refetch HTTP, `resume` (`<= 60 s` no refresca, `> 60 s` refresca, fallo de red activa banner offline preservando caché), `canReportDirectly` (parroquia sin `parroquia_id` numérico deshabilita reporte), `dispose()` sin timers/suscripciones huérfanas.
  - `map_screen_widget_test.dart`: leyenda accesible (color + icono + texto), atribución visible en vertical/horizontal/pantalla dividida (y OpenInfraMap al activar toggle), *bottom sheet* único no apilable, botones `"Reportar en esta zona"` / `"Acercar para reportar"`, aviso `"Acércate para ver subestaciones y líneas"`, estado vacío recuperable `"Reintentar"`, banner offline y timeout de estilo `12 s` con fondo neutro.
- **Pruebas automatizadas en Rust (`backend/`)**:
  - `cargo fmt --manifest-path backend/Cargo.toml --check`, `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings` y `cargo test --manifest-path backend/Cargo.toml` cubriendo la serialización, simplificación y validación de presupuesto `<= 2,5 MB` del binario `export_mobile_boundaries` (unitarias + integración con PostGIS si el contenedor local está activo).
- **Verificación de análisis y compilación Android**:
  - `Push-Location mobile; flutter analyze; flutter build apk --debug; Pop-Location`.
  - Verificación de `AndroidManifest.xml` (presencia de permisos esperados y ausencia de `ACCESS_BACKGROUND_LOCATION`).
  - Smoke test manual opcional en emulador/dispositivo vía `adb` cuando el entorno gráfico esté disponible (comprobación visual de OpenFreeMap, zoom, rotación, tema oscuro y GPS).

---

## 4. Matriz de Cobertura de RF

| RF / Sub-requisito | Componentes / Métodos | Pruebas que lo cubren |
| :--- | :--- | :--- |
| **RF-01.1** (OpenFreeMap por defecto + caché teselas 50 MB LRU) | `AppConfig`, `MapCanvasAdapter` | `map_screen_widget_test.dart` (verificación config/cuota) + verificación APK |
| **RF-01.2** (`.pmtiles` vía entorno/compilación con `url:`) | `AppConfig.basemapPmtilesUrl`, `MapCanvasAdapter` | `map_screen_widget_test.dart` (inyección de config `pmtiles://`) |
| **RF-01.3** (Atribución OSM/proveedor/OpenInfraMap siempre visible) | `MapAttributionBar`, `MapScreen` | `map_screen_widget_test.dart` (vertical, horizontal, toggle activo) |
| **RF-02.1** (Timeout de estilo/teselas 12 s) | `AppConfig.basemapStyleTimeout`, `MapCanvasAdapter`, `MapViewModel` | `map_view_model_test.dart` / `map_screen_widget_test.dart` |
| **RF-02.2** (Aviso no bloqueante + fondo neutro + capas operativas) | `MapCanvasAdapter`, `MapControlsOverlay`, `MapViewModel` | `map_screen_widget_test.dart` |
| **RF-03.1** (Adaptación automática claro/oscuro) | `BumpoelecTheme`, `MapCanvasAdapter`, `MapScreen` | `map_models_and_formatters_test.dart`, `map_screen_widget_test.dart` |
| **RF-03.2** (Cambio de tema en vivo sin refetch HTTP) | `MapViewModel.setBrightness`, `MapCanvasAdapter.reapplyLayers` | `map_view_model_test.dart` |
| **RF-04.1** (Leyenda 4 estados: color + icono + texto) | `BumpoelecTheme`, `MapLegendWidget` | `map_screen_widget_test.dart` |
| **RF-04.2** (Diferenciación no solo cromática + WCAG AA `>= 4,5:1`) | `BumpoelecTheme`, `MapCanvasAdapter` | `map_models_and_formatters_test.dart` (ratio de contraste) + `map_screen_widget_test.dart` |
| **RF-04.3** (Layout en horizontal/pantalla dividida) | `MapScreen`, `MapLegendWidget`, `MapDetailBottomSheet` | `map_screen_widget_test.dart` |
| **RF-05.1** (Rangos nominales de zoom) | `ZoomLevelResolver` | `zoom_level_resolver_test.dart` |
| **RF-05.2** (Histéresis `±0,3`) | `ZoomLevelResolver.resolve` | `zoom_level_resolver_test.dart` |
| **RF-05.3** (Envolvente WGS84 compensando `bearing`/`tilt` y topes) | `ZoomLevelResolver.computeAxisAlignedBounds` | `zoom_level_resolver_test.dart` |
| **RF-05.4** (Degradación `h3_res8 → h3_res7 → parroquia` + aviso) | `ZoomLevelResolver`, `MapViewModel`, `MapControlsOverlay` | `zoom_level_resolver_test.dart`, `map_view_model_test.dart` |
| **RF-05.5** (Omisión de `bbox` en niveles administrativos) | `MapStateRepository` | `h3_and_repositories_test.dart` |
| **RF-05.6** (*Clamp* + serialización `.` invariante) | `ZoomLevelResolver.formatBbox` | `zoom_level_resolver_test.dart` |
| **RF-05.7** (Omisión ante valores no finitos o `min >= max`) | `ZoomLevelResolver.validateAndQuantize` | `zoom_level_resolver_test.dart` |
| **RF-06.1** (Assets locales `gzip`, WGS84, `pcode`, `<= 2,5 MB`) | `export_mobile_boundaries.rs`, `mobile/assets/boundaries/*`, `AdminBoundariesRepository` | Tests Rust de exportador + `h3_and_repositories_test.dart` |
| **RF-06.2** (Coropleta por `pcode`, ausentes `sin_datos`) | `AdminBoundariesRepository`, `MapCanvasAdapter` | `h3_and_repositories_test.dart` |
| **RF-06.3** (Descarte individual de `pcode` desconocido) | `AdminBoundariesRepository` | `h3_and_repositories_test.dart` |
| **RF-06.4** (Assets corruptos no bloquean mapa base ni H3) | `AdminBoundariesRepository`, `MapViewModel`, `MapControlsOverlay` | `h3_and_repositories_test.dart`, `map_view_model_test.dart` |
| **RF-07.1** (Generación local de hexágonos H3 Res 7/8) | `H3BoundaryService`, `H3FlutterBoundaryService`, `MapCanvasAdapter` | `h3_and_repositories_test.dart` |
| **RF-07.2** (Filtrado defensivo de `sin_datos` en H3) | `MapStateRepository`, `MapModels` | `h3_and_repositories_test.dart` |
| **RF-07.3** (Descarte individual de índices H3 inválidos) | `H3BoundaryService` | `h3_and_repositories_test.dart` |
| **RF-08.1** (OpenInfraMap apagada por defecto + *toggle*) | `MapViewModel`, `MapControlsOverlay` | `map_view_model_test.dart`, `map_screen_widget_test.dart` |
| **RF-08.2** (Consulta solo con `toggle && area <= 4,0°² && z >= 10,0`) | `ZoomLevelResolver`, `InfrastructureRepository`, `MapCanvasAdapter` | `zoom_level_resolver_test.dart`, `h3_and_repositories_test.dart` |
| **RF-08.3** (Limpiar y avisar fuera de rango; re-consultar al volver) | `MapViewModel`, `MapControlsOverlay` | `map_view_model_test.dart`, `map_screen_widget_test.dart` |
| **RF-08.4** (Cancelar/descartar y limpiar al apagar *toggle*) | `InfrastructureRepository`, `MapViewModel` | `h3_and_repositories_test.dart`, `map_view_model_test.dart` |
| **RF-08.5** (`503`/red/timeout sin bucles automáticos) | `InfrastructureRepository`, `MapViewModel` | `h3_and_repositories_test.dart`, `map_view_model_test.dart` |
| **RF-09.1** (*Bottom sheet* único con campos exactos, VET, traducciones) | `MapFormatters`, `MapDetailBottomSheet`, `MapViewModel` | `map_models_and_formatters_test.dart`, `map_screen_widget_test.dart` |
| **RF-09.2** (`"Reportar en esta zona"` / `"Acercar para reportar"`, obs. QA #1) | `MapViewModel.canReportDirectly`, `MapDetailBottomSheet` | `map_view_model_test.dart`, `map_screen_widget_test.dart` |
| **RF-10.1** (Radio táctil `>= 16 dp`) | `TouchHitResolver`, `MapCanvasAdapter` | `touch_hit_and_geo_validator_test.dart` |
| **RF-10.2** (Precedencia H3/con datos > infra > `sin_datos`) | `TouchHitResolver` | `touch_hit_and_geo_validator_test.dart` |
| **RF-10.3** (`substation` > `line`, más cercano) | `TouchHitResolver` | `touch_hit_and_geo_validator_test.dart` |
| **RF-10.4** (Referencia secundaria a infraestructura) | `TouchHitResolver`, `MapDetailBottomSheet` | `touch_hit_and_geo_validator_test.dart`, `map_screen_widget_test.dart` |
| **RF-10.5** (Inspección referencial sobre `sin_datos`) | `TouchHitResolver`, `MapDetailBottomSheet` | `touch_hit_and_geo_validator_test.dart`, `map_screen_widget_test.dart` |
| **RF-10.6** (Toque vacío cierra *bottom sheet*) | `TouchHitResolver`, `MapViewModel` | `map_view_model_test.dart` |
| **RF-11.1** (GPS *one-shot* `8 s`, Android 12+, cero background) | `LocationService`, `AndroidManifest.xml` | `location_service_test.dart` + inspección `AndroidManifest.xml` |
| **RF-11.2** (Validación local Venezuela `15 km`, obs. QA #2) | `VenezuelaGeoValidator` | `touch_hit_and_geo_validator_test.dart` |
| **RF-11.3** (Solicitud inicial si no hubo interacción manual) | `MapViewModel`, `LocationService` | `map_view_model_test.dart` |
| **RF-11.4** (No repetir diálogo si rechazó; centrar si concedido) | `LocationService`, `MapViewModel` | `location_service_test.dart`, `map_view_model_test.dart` |
| **RF-11.5** (Descartar fix tardío tras interacción manual) | `MapViewModel` | `map_view_model_test.dart` |
| **RF-11.6** (Fallback vista nacional ante rechazo/GPS/timeout/fuera/error) | `MapViewModel`, `VenezuelaGeoValidator` | `map_view_model_test.dart`, `touch_hit_and_geo_validator_test.dart` |
| **RF-12.1** (Botón `"Mi ubicación"` puntual `8 s`) | `MapControlsOverlay`, `MapViewModel`, `LocationService` | `map_screen_widget_test.dart`, `map_view_model_test.dart` |
| **RF-12.2** (GPS apagado vs permiso denegado permanentemente) | `LocationService`, `MapViewModel`, `MapControlsOverlay` | `location_service_test.dart`, `map_screen_widget_test.dart` |
| **RF-13.1** (Indicador de ubicación efímero en memoria) | `MapViewModel`, `MapCanvasAdapter` | `map_view_model_test.dart` |
| **RF-13.2** (Cero persistencia/logging/envío de GPS exacto) | `LocationService`, `MapHttpClient`, `MapStateRepository` | `location_service_test.dart`, `local_cache_and_http_client_test.dart` |
| **RF-14.1** (*Debounce* `450 ms`, timeout `10 s`, `gzip`/`br`) | `AppConfig`, `MapHttpClient`, `MapViewModel` | `local_cache_and_http_client_test.dart`, `map_view_model_test.dart` |
| **RF-14.2** (Cuantización 3 decimales hacia afuera + re-chequeo área) | `ZoomLevelResolver` | `zoom_level_resolver_test.dart` |
| **RF-14.3** (Secuencia monotónica por canal + verificación `level`) | `MapHttpClient`, `MapStateRepository`, `InfrastructureRepository` | `local_cache_and_http_client_test.dart`, `h3_and_repositories_test.dart` |
| **RF-14.4** (`If-None-Match` + `304` + actualización `lastVerifiedAt`, obs. QA #3) | `LocalMapCache`, `MapStateRepository` | `h3_and_repositories_test.dart`, `local_cache_and_http_client_test.dart` |
| **RF-14.5** (Reintento único sin `If-None-Match` ante `304` sin caché) | `MapStateRepository` | `h3_and_repositories_test.dart` |
| **RF-15.1** (Caché LRU `<= 20` entradas y `<= 5 MB`) | `LocalMapCache` | `local_cache_and_http_client_test.dart` |
| **RF-15.2** (Purga silenciosa ante corrupción/versión incompatible) | `LocalMapCache` | `local_cache_and_http_client_test.dart` |
| **RF-15.3** (Modo offline + antigüedad + aviso `> 12 h`) | `MapStateRepository`, `MapFormatters`, `MapControlsOverlay` | `h3_and_repositories_test.dart`, `map_screen_widget_test.dart` |
| **RF-15.4** (Estado vacío recuperable con `"Reintentar"`) | `MapViewModel`, `MapControlsOverlay` | `map_screen_widget_test.dart` |
| **RF-15.5** (Refresco manual sin *debounce* + *throttling* `2 s`) | `MapViewModel`, `MapControlsOverlay` | `map_view_model_test.dart`, `map_screen_widget_test.dart` |
| **RF-16.1** (Ejecución asíncrona / `Isolate.run` para H3 y gzip) | `H3FlutterBoundaryService`, `AdminBoundariesRepository`, `MapHttpClient` | `h3_and_repositories_test.dart` |
| **RF-16.2** (Cancelación en background, cero GPS background, `dispose`) | `MapViewModel`, `MapScreen`, `LocationService` | `map_view_model_test.dart` |
| **RF-16.3** (`resume`: preserva estado, refresca solo si `> 60 s` / `max-age`, obs. QA #4) | `MapViewModel`, `MapScreen` | `map_view_model_test.dart` |
