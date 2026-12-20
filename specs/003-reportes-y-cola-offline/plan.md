# Plan de Implementación: 003 - Flujo de Reportes de Caída/Restablecimiento y Cola Offline

**Spec de referencia:** `specs/003-reportes-y-cola-offline/spec.md`
**Fecha:** 2026-12-19

> **Alcance backend:** Sin modificaciones al backend ni a `backend/openapi.yaml`. Esta implementación vive íntegramente en `mobile/` y consume al 100 % los endpoints públicos vigentes (`POST /api/v1/reports/outage` y `POST /api/v1/reports/restoration`) respetando los contratos de Spec `001` y Spec `002`.

---

## 1. Arquitectura y Componentes Afectados

Se aplica arquitectura **Flutter MVVM + Repositorios** alineada con Spec `002` (`ChangeNotifier` + `ListenableBuilder` + inyección explícita por constructor, sin librerías externas de DI ni estado):

### A. Infraestructura transversal (`mobile/lib/core/`)
- `mobile/lib/core/device/device_id_service.dart`:
  - Interfaz `DeviceIdStore` (implementada sobre `SharedPreferences` en producción e inyectable con fake en tests).
  - `DeviceIdService`: genera una única vez un `device_id` anónimo de **32 caracteres ASCII imprimibles sin espacios** usando `Random.secure()` (alfabeto seguro alfanumérico + `-_`), validando el formato (`16–128` chars ASCII `0x21..0x7E`).
  - Regenera silenciosamente y persiste si el valor guardado está corrupto o fuera de formato; si la escritura falla (p. ej., disco lleno), conserva el `device_id` en memoria para la sesión y reporta bandera de aviso discreto (`hadPersistenceWarning`) sin crash.
  - `toString()` redactado; jamás expone el `device_id` en UI ni logs.
- `mobile/lib/core/network/connectivity_monitor.dart`:
  - Interfaz `ConnectivityMonitor` con `Stream<bool> get onConnectivityChanged` y `Future<bool> isOnline()`.
  - Implementación productiva `PlusConnectivityMonitor` sobre `connectivity_plus` (agrupando `List<ConnectivityResult>` y considerando conectado cuando contiene al menos una interfaz distinta de `ConnectivityResult.none`), inyectable con fake en pruebas unitarias.
- `mobile/lib/core/network/report_http_client.dart`:
  - Cliente HTTP dedicado para `POST /api/v1/reports/outage` y `POST /api/v1/reports/restoration` con `Accept-Encoding: gzip`, `Content-Type: application/json; charset=utf-8` y timeout estricto de **`10 s`** (`AppConfig.httpTimeout`).
  - **Cero logging** de coordenadas GPS, `device_id`, cuerpos de solicitud ni URLs con parámetros sensibles. Callback opcional `SafeLogCallback` idéntico al criterio de `MapHttpClient` que solo recibe categorías agregadas.
  - Respuestas tipadas (`sealed class ReportHttpResponse`):
    - `ReportHttpSuccess`: `200 OK` validado contra campos requeridos de `OutageReportResponse` / `RestorationReportResponse` (`h3_index`, `h3_res7`, `estado`, `ultima_actualizacion`, y `solo_historico` en caídas).
    - `ReportHttpMalformedSuccess`: `200 OK` con cuerpo JSON truncado, no JSON o sin campos requeridos (impide éxito falso y prohíbe re-encolado automático — `RF-06.4`).
    - `ReportHttpCooldown`: `409` con `REPORT_COOLDOWN_ACTIVE`, extrayendo `cooldown_remaining_seconds` con cota `[0, 1800]` y **fallback `1800 s` (`30 min`) si falta, es `<= 0` o inválido** (obs. QA #4).
    - `ReportHttpRateLimited`: **cualquier HTTP `429` incluso emitido por proxy sin `error.code`** (obs. QA #1), calculando `retryAfterSeconds` con precedencia: (1) header `Retry-After` numérico entero/positivo, (2) header `Retry-After` en formato **HTTP-date** (`HttpDate.parse`) convertido a segundos positivos respecto al reloj inyectado, (3) `error.retry_after_seconds` del JSON (`> 0`), (4) **`60 s`** por defecto; aplicando siempre **clamp máximo de `900 s` (`15 min`)**.
    - `ReportHttpClientError`: `400` y `404` mapeando `error.code` (`VALIDATION_ERROR`, `OUTSIDE_VENEZUELA`, `INVALID_LOCATION_COMBINATION`, `NOT_FOUND`) a mensajes propios en español (**nunca `error.message` crudo**), y cualquier otro `4xx` no listado (`403`, `413`, `415`, `422`, etc.) marcado como **no reintentable** (`RF-06.7`, `RF-06.8`).
    - `ReportHttpRetryableFailure`: `408 Request Timeout`, `5xx` (incluido `503`), `TimeoutException`, `SocketException` / fallo de red.

### B. Dominio puro (`mobile/lib/features/reports/domain/`, cero FFI ni I/O)
- `mobile/lib/features/reports/domain/report_models.dart`:
  - `ReportKind` (`caida` / `restablecimiento`), `ReportOrigin` (`gps` / `manual`), `LocationSelectionMode` (`gps`, `manualPin`, `h3Res8`, `parroquia`).
  - `ReportLocationSpec` (inmutable): encapsula la selección elegida en el formulario; las coordenadas `(lat, lng)` existen únicamente en memoria efímera del borrador y su `toString()` nunca las imprime.
  - `OutageFormDraft`: estado inmutable del formulario (`kind`, `location`, `useCurrentTime`, `selectedHourVet`, `franjaHabitual`, `estimatedHoursText`, `estimatedHoursValue`).
  - `QueuedReportStatus`: los 5 estados exactos de `RF-09.2`:
    - `waiting` (`"en espera"`)
    - `sending` (`"enviando"`)
    - `waitingRetry` (`"esperando reintento (error temporal)"`)
    - `pausedByAttempts` (`"pausado por intentos"`)
    - `pausedByRateLimit` (`"pausado por límite de solicitudes"`)
  - `QueuedReportItem`: **jamás posee campos `lat` ni `lng`**; contiene exclusivamente `id`, `kind`, `h3Index` o `parroquiaId` + `parroquiaNombre`, `horaDeclaradaIso` (UTC/VET explícito para caídas), `franjaHabitual`, `tiempoEstimadoHoras`, `savedAt`, `retryCount`, `nextAttemptAt`, `status` y `cooldownKey`.
  - `CooldownSource` (`pending` | `server`) y `CooldownEntry` (`key`, `kind`, `cooldownUntil`, `source` — obs. QA #4).
  - `ReportSubmissionResult` (`sealed class`): éxito normal, éxito `solo_historico`, estado incierto (`200` malformado), encolado (normal o `429`), error de cooldown, error de validación/negocio, error de conversión H3 conservando formulario, error de persistencia en memoria.
  - `ReportErrorMessages`: tabla cerrada de mensajes en español indexados por `error.code` y tipo de fallo (incluyendo el texto exacto de `RF-06.3`: `"Registrado como antecedente histórico; la zona continúa con luz."`).
- `mobile/lib/features/reports/domain/report_validation.dart`:
  - Construcción y validación estricta de payloads JSON alineados con `backend/openapi.yaml`:
    - Exclusividad estricta: si `origen == "gps"` solo `lat` y `lng`; si `origen == "manual"` exactamente una referencia entre `(lat, lng)` de pin manual, `h3_index` Res 8 o `parroquia_id > 0` (omitiendo/anulando el resto).
    - Validación finita y WGS84 (`lat ∈ [-90, 90]`, `lng ∈ [-180, 180]`) **previa** a invocar `VenezuelaGeoValidator` (`15 km`).
    - Resolución de hora específica `VET` (`UTC-4`) independiente de la zona horaria del dispositivo, con **cruce de medianoche** correcto (ej.: a las `01:30 VET`, elegir `23:00` resuelve al día anterior), validando antigüedad **`< 12 h`** y adelanto **`<= 5 min`**.
    - Parseo y serialización invariante de `tiempo_estimado_horas` (`[1.0, 24.0]`, pasos exactos de `0,5 h`), aceptando **coma (`,`) o punto (`.`)** y serializando siempre en JSON con punto decimal invariante.
    - Validación de `franja_habitual` (`manana|tarde|noche|irregular`) y `device_id` (`16–128` ASCII imprimible sin espacios).
    - Serialización ISO-8601 con zona explícita (`-04:00` o `Z`).
- `mobile/lib/features/reports/domain/h3_cell_indexer.dart`:
  - Interfaz `H3CellIndexer` (`Future<String?> latLngToRes8Index(GeoPoint point)`).
  - Implementación productiva `H3FlutterCellIndexer` sobre `h3_flutter_plus` (`geoToCell` / resolución 8, validando finitud, WGS84 y formato hex de 15–16 caracteres mediante `isValidH3HexFormat` de Spec `002`); fake inyectable en tests sobre Windows sin `.dll` nativa.
- `mobile/lib/features/reports/domain/queue_policies.dart`:
  - Expiración: descarta **caídas** con antigüedad respecto a `hora_declarada` **`>= 12 h`** y **restablecimientos** con permanencia en cola **`> 60 min`**.
  - Defensa ante saltos de reloj (`clockSkewThreshold = 5 min`): si detecta diferencia negativa o retroceso anómalo **`> 5 min`**, o espera superior al techo, acota `cooldown_until <= 30 min`, `retry_until <= 15 min (900 s)` y `next_attempt_at <= 5 min (300 s)` desde `nowUtc`, y descarta con aviso discreto los ítems cuya antigüedad no pueda garantizarse.
  - Backoff exponencial: base `30 s`, multiplicador `2×` (`30 → 60 → 120 → 240 → 300 s`), techo `300 s`, máximo `10` intentos fallidos → pasa a `"pausado por intentos"`. **Si un reintento manual sobre un ítem `"pausado por intentos"` falla por error temporal, permanece en `"pausado por intentos"`** (obs. QA #5).
  - Tope FIFO **`<= 20` ítems**: siempre depura expirados/desfasados primero; si aún alcanza el tope, expulsa el ítem más antiguo que **no** esté en estado `"enviando"` (obs. QA #3) y devuelve el elemento expulsado para liberar su cooldown únicamente si `source == pending`.
  - Helper de clave territorial de cooldown (`parroquia:<id>` o `h3:<index>`).

### C. Capa de datos (`mobile/lib/features/reports/data/`)
- `mobile/lib/features/reports/data/offline_report_queue_store.dart`:
  - Reutiliza `KeyValueFileStore` de `mobile/lib/core/cache/local_map_cache.dart` (en producción `PathProviderFileStore(fileName: 'bumpoelec_report_queue_v1.json')`, en tests `InMemoryFileStore` o fake con fallos de escritura).
  - Persiste esquema JSON versionado (`schemaVersion = 1`): `{ schema_version, retry_until, items[], cooldowns[] }` (sin `lat`/`lng` ni `device_id`).
  - Purga silenciosamente ante JSON corrupto, truncado o `schemaVersion` incompatible sin crash.
  - Ante error de escritura en disco (ej. almacenamiento lleno), mantiene el estado consistente en memoria durante la sesión y expone `persistenceDegraded = true` para mostrar aviso discreto (obs. QA #4).
  - Rechaza defensivamente al deserializar cualquier campo `lat`/`lng` inesperado y valida que los timestamps sean parseables.
- `mobile/lib/features/reports/data/report_repository.dart`:
  - Orquesta envío directo (`submitReport`), verificación previa de cooldown unificado (en línea y offline), conversión en memoria `(lat, lng) → h3_index` Res 8 antes de encolar (descartando las coordenadas de inmediato; si falla H3, no persiste nada y devuelve error para conservar el formulario), y fijación de `hora_declarada` al instante del intento inicial cuando una caída con "hora actual" deba encolarse.
  - Reconciliación de cooldown: todo `200 OK` (incluido `solo_historico == true`) registra `CooldownSource.server` por `30 min`; si fue por `parroquia_id` y la respuesta incluye `h3_index`, registra **ambas claves** (`parroquia:<id>` y `h3:<index>`). Todo `409` registra/actualiza `CooldownSource.server`. Un ítem pendiente registra `CooldownSource.pending`, que solo se libera si el ítem se expulsa, se cancela o se descarta por `400`/`404`/`4xx` (nunca se libera un `CooldownSource.server`).
  - Vaciado estrictamente secuencial (`drainQueue` y `retryItem(id)`):
    - Depura expirados/desfasados al iniciar cada ciclo.
    - Lee siempre el `device_id` **vigente** al transmitir cada ítem (`RF-08.4`).
    - Respeta `retry_until` global de `429` incluso en reintento manual.
    - En reintento manual individual (`retryItem`), omite `next_attempt_at` del backoff (e incluso permite reintentar `"pausado por intentos"`, conservándolo así si vuelve a fallar temporalmente).
    - Cancelación segura de ítems `"enviando"` mediante conjunto `_cancelledInFlightIds`: al volver la respuesta HTTP, no actualiza la cola ni la UI y jamás re-encola si falla.
    - Ejecuta **un único refresco inmediato del mapa** (`onMapRefreshNeeded`) al finalizar el ciclo de vaciado cuando al menos un ítem terminó en `200 OK` válido o malformado.

### D. Presentación (`mobile/lib/features/reports/presentation/`)
- `mobile/lib/features/reports/presentation/report_form_view_model.dart`:
  - Gestiona `OutageFormDraft`, errores por campo, resultado de lectura GPS (`8 s`, diferenciando `serviceDisabled`, `permissionDeniedForever`, `permissionDenied`, `timeout`, `sensorError` y `outsideVenezuela`), modo selector de pin manual (`isPickingManualPin`, `manualPinCenter`, validación `15 km`), y guardia síncrona *single-flight* (`_isSubmitting`).
  - Mientras `isSubmitting == true`: deshabilita botón de confirmar, **bloquea cambio de pestaña, cambio de ubicación y controles de hora, franja habitual y tiempo estimado** (obs. QA #6).
  - Conserva estado completo del formulario ante regreso de Ajustes (reevaluando permiso y servicio GPS real), rotación y pantalla dividida (`RF-03.8`).
  - Política consistente ante cierre del modal o `paused` en vuelo (obs. QA #2): no aborta la solicitud ya enviada; mantiene el resultado en cola de avisos pendientes para presentar al volver (`onPendingNoticeReady`), actualiza cooldown, dispara refresco del mapa si `200 OK`, o encola de forma segura ante red/timeout/`408`/`5xx`/interrupción por `paused`/`429`.
- `mobile/lib/features/reports/presentation/offline_queue_view_model.dart`:
  - Expone lista inmutable de `QueuedReportItem`, `pendingCount`, `retryUntil`, `isDraining`, aviso discreto de expiración/descarte/escritura/expulsión FIFO, y controla disparo automático al recuperar conectividad (`ConnectivityMonitor.onConnectivityChanged`) o al regresar de segundo plano (`onLifecycleResumed()`).
  - Reintento manual individual (`retryItem(id)`), cancelación individual (`cancelItem(id)`), depuración previa al abrir la hoja de pendientes y limpieza de `StreamSubscription`/timers en `dispose()`.
- `mobile/lib/features/reports/presentation/widgets/`:
  - `report_modal_sheet.dart`: modal único deslizable/scrolleable con selector `"Sin luz"` / `"Ya volvió la luz"`, controles de ubicación, hora VET (`UTC-4`), chips opcionales de franja habitual, deslizador + campo numérico de `tiempo_estimado_horas` (`1–24`, paso `0,5`, coma/punto), confirmación en 1 toque para `"Ya volvió la luz"` (sin auto-envío al tocar la pestaña), progreso *single-flight*, mensajes por campo y `Semantics`.
  - `manual_pin_picker_overlay.dart`: marcador central fijo sobre el mapa principal interactivo, validación visual inmediata dentro/fuera de Venezuela (`15 km`), botón cancelar y botón `"Usar esta ubicación"`.
  - `pending_reports_badge.dart`: chip/indicador discreto visible solo cuando `pendingCount >= 1`, con conteo exacto, contraste WCAG AA y `Semantics`.
  - `pending_reports_sheet.dart`: lista accesible de pendientes mostrando tipo, referencia legible (`parroquia_nombre` o `h3_index`, jamás GPS exacto), hora `VET` (`hora_declarada` en caídas, `savedAt` en restablecimientos), estado exacto con tiempo restante y botones individuales de reintentar/cancelar.

### E. Integración con Spec `002` y Android
- `mobile/lib/features/map/presentation/map_view_model.dart`:
  - Añadir **`refreshAfterReport()`**: omite el *throttling* de `2 s` de `manualRefresh()` implementando *coalescing* (`_isPostReportRefreshing` + `_pendingPostReportRefresh`) para emitir exactamente un refresco tras ráfagas o lotes de reportes.
  - Añadir getters de solo lectura `List<AdminBoundaryFeature> get estadosBoundaries` y `CameraViewportSnapshot get lastViewport` (reutiliza límites ya cargados sin releer assets ni duplicar parseo, y centra inicialmente el pin manual).
  - Reutilizar `clearSelection()` existente al abrir el formulario desde `"Reportar en esta zona"` (`RF-02.2`).
- `mobile/lib/features/map/presentation/map_screen.dart` y `mobile/lib/main.dart`:
  - FAB principal **`"Reportar"`** siempre visible sin obstruir `MapAttributionBar`, leyenda ni controles en vertical, horizontal o pantalla dividida (`RF-02.1`).
  - Prevención de modales apilados (`_isReportModalOpen` / `_isPendingSheetOpen`) ante toques repetidos (`RF-02.3`).
  - Integración de `onReportRequested` (cierra *bottom sheet* de inspección y abre modal preseleccionado con `h3_res8` o `parroquia_id` + `parroquia_nombre`).
  - Superposición de `ManualPinPickerOverlay` manteniendo `MapCanvasAdapter` interactivo.
  - Integración de `PendingReportsBadge`, `PendingReportsSheet`, `SnackBar`/avisos discretos y enganche de `paused`/`resumed` para `OfflineQueueViewModel` y reevaluación de permisos/GPS en `ReportFormViewModel`.
- `mobile/android/app/src/main/AndroidManifest.xml`:
  - Añadir `android:allowBackup="false"` en `<application>` (`RF-01.3`), manteniendo intacta la ausencia de `ACCESS_BACKGROUND_LOCATION`.
- `mobile/pubspec.yaml`:
  - Añadir `connectivity_plus` (compatible con `sdk: ^3.14.3` y dependencias existentes, verificado con `flutter pub get`).

---

## 2. Decisiones Técnicas y Alternativas Descartadas

| Decisión | Razón | Alternativa descartada y motivo |
| :--- | :--- | :--- |
| **Sin cambios al backend** | `backend/openapi.yaml` ya soporta reportes de caída/restablecimiento, `409`, `429` + `Retry-After` y `solo_historico`. | Agregar endpoint de sincronización en lote: innecesario, rompe el alcance aprobado de Spec `003` y dificulta el manejo individual de `409`/`400`/`solo_historico`. |
| **Cliente `ReportHttpClient` separado de `MapHttpClient`** | Los reportes son `POST` con reglas propias (`409`, `429` + HTTP-date, `200` malformado, `408`, sin cancelación por canal de mapa al pausar). | Reutilizar `MapHttpClient`: su cancelación cooperativa por canal (`RequestChannel`) y manejo `GET`/`ETag` mezclarían responsabilidades y arriesgarían abortar reportes en vuelo. |
| **Reutilizar `KeyValueFileStore` para cola offline** | Patrón ya probado en Spec `002` con escritura atómica `.tmp` + `rename` e `InMemoryFileStore` para tests rápidos en Windows. | Agregar SQLite/Hive/Isar: incrementa tamaño del APK y complejidad nativa sin beneficio real para una cola acotada a `<= 20` ítems JSON. |
| **Conversión `(lat, lng) → h3_index` Res 8 solo en memoria al encolar** | Garantiza cero coordenadas GPS exactas persistidas en disco (`RF-07.3`) usando `h3_flutter_plus` ya incluido en `pubspec.yaml`. | Guardar `lat`/`lng` cifrados en disco: contradice la regla no negociable de privacidad por diseño de la spec y la constitución. |
| **Observación QA #1: Cualquier HTTP `429` sin `error.code`** | Proxies inversos o Cloudflare/Nginx pueden emitir `429` con cuerpo vacío o HTML; tratarlo igual que `RATE_LIMIT_EXCEEDED` evita martillar al servidor en apagones masivos. | Exigir `error.code == RATE_LIMIT_EXCEEDED`: dejaría pasar `429` de proxy hacia la rama de error genérico no encolable. |
| **Observación QA #2: Política consistente en vuelo ante cierre/`paused`** | Como el servidor pudo ya recibir el `POST`, no abortarlo evita inconsistencias; al terminar actualiza cooldown/mapa o encola de forma segura con `hora_declarada` fijada. | Cancelar el socket HTTP al cerrar el modal: generaría reportes fantasma ya persistidos sin cooldown local ni aviso al usuario. |
| **Observación QA #3: FIFO evita expulsar ítems `"enviando"`** | Depurar expirados primero y elegir el más antiguo distinto de `"enviando"` evita desincronizar el estado de una petición activa. | Expulsar ciegamente `items.first`: podría borrar un reporte que justo está esperando `200 OK`. |
| **Observación QA #4: `CooldownEntry.source` (`pending`/`server`) + fallback `30 min` en `409` + degradación en memoria ante fallo de disco** | Evita desactivar accidentalmente un cooldown confirmado por el servidor al cancelar otro pendiente y evita crashes si el almacenamiento está lleno. | Cooldown sin procedencia: al cancelar o expulsar un ítem pendiente se podría borrar un cooldown real de `200 OK`/`409`. |
| **Observación QA #5: Mantener `"pausado por intentos"` si falla reintento manual** | Evita que un intento manual fallido reactive bucles automáticos de backoff en cada `resume`. | Reiniciar `retryCount = 0` en fallo manual: provocaría reintentos automáticos indefinidos sobre un fallo persistente. |
| **Observación QA #6: Bloqueo *single-flight* total en vuelo** | Bloquear confirmación, pestañas, ubicación **y** hora/franja/tiempo estimado evita mutar el borrador mientras se serializa/espera la respuesta de un envío en curso. | Bloquear solo el botón de enviar: permitiría estados inconsistentes en UI frente al payload enviado o encolado. |
| **`refreshAfterReport()` con *coalescing* en `MapViewModel`** | Respeta la necesidad de reflejar inmediatamente el reporte del usuario (sin esperar `2 s`) sin generar ráfagas concurrentes de lectura. | Llamar `manualRefresh()`: silenciaría el refresco si ocurrió otro hace `< 2 s`. |
| **Exclusión de respaldo vía `android:allowBackup="false"`** | Aísla de raíz `device_id`, cola offline y cooldowns del *Android Auto Backup* sin mantener reglas XML frágiles por nombre de archivo. | Mantener `allowBackup="true"` con `fullBackupContent` parcial: propenso a omisiones al añadir nuevas preferencias o archivos de caché. |

---

## 3. Estrategia de Pruebas

Todas las pruebas deben ejecutarse en **Windows PowerShell** sin requerir `.dll` nativa de H3 ni emulador para la suite unitaria/widgets:

- **Suite unitaria y de widgets (`Push-Location mobile; flutter test; Pop-Location`)**:
  - `mobile/test/device_id_and_connectivity_test.dart`: generación única `32` chars ASCII imprimible sin espacios, persistencia, regeneración por corrupción, degradación en memoria ante fallo de escritura, redacción en `toString()`, y `ConnectivityMonitor`.
  - `mobile/test/report_models_and_validation_test.dart`: exclusividad estricta `gps` vs `manual`, finitud/WGS84 previo a `15 km`, cruce de medianoche `VET` (`01:30 → 23:00` día anterior), `< 12 h`, adelanto `<= 5 min`, `tiempo_estimado_horas` `[1, 24]` pasos `0,5 h` con coma/punto y serialización invariante, `franja_habitual`, `device_id`, y `QueuedReportItem` sin `lat`/`lng`.
  - `mobile/test/queue_policies_test.dart`: expiración (`>= 12 h` caída / `> 60 min` restablecimiento), saltos de reloj (`> 5 min` atrás, *clamp* `30 min`/`15 min`/`5 min`), backoff (`30→60→120→240→300 s`, máx. `10` → `"pausado por intentos"`, persistencia de `"pausado por intentos"` tras fallo manual), FIFO `<= 20` con depuración previa y protección de `"enviando"`.
  - `mobile/test/report_http_client_test.dart`: `Accept-Encoding: gzip`, timeout `10 s`, `200 OK` normal y `solo_historico`, `200 OK` truncado/malformado (`MalformedSuccess`), `400`/`404` por `error.code` (nunca `error.message` crudo), `408` reintentable, otros `4xx` (`403`, `413`, `415`, `422`) no reintentables, `409` con y sin `cooldown_remaining_seconds` (fallback `30 min`), `429` con y sin `error.code` (precedencia `Retry-After` numérico > HTTP-date > `retry_after_seconds` > `60 s`, *clamp* `900 s`), `5xx`/red/timeout, cero logs sensibles.
  - `mobile/test/offline_report_queue_store_test.dart`: serialización versionada (`schemaVersion = 1`), persistencia y recarga de `items`, `retry_until` y `cooldowns` (`pending`/`server`), ausencia total de `lat`/`lng`/`device_id` en el JSON persistido, purga silenciosa ante corrupción/versión incompatible, degradación en memoria ante fallo de escritura.
  - `mobile/test/report_repository_test.dart`: envío directo, conversión H3 en memoria al encolar (conservando formulario si falla H3), `hora_declarada` fijada al intento inicial, reconciliación `parroquia_id` + `h3_index` en `200 OK`, cooldown unificado (misma zona/tipo bloqueado, distinto tipo permitido, no liberar `server`), vaciado secuencial con `device_id` vigente, respeto a `retry_until` y `next_attempt_at`, cancelación en vuelo (`"enviando"`), único refresco final del mapa, y manejo de `409`/`400`/`404`/`4xx`/`200` malformado desde cola.
  - `mobile/test/report_view_models_test.dart`: *single-flight* bloqueando confirmación/pestañas/ubicación/controles en vuelo, GPS puntual (`8 s`) diferenciando errores, preservación de estado ante Ajustes/rotación/pantalla dividida, pin manual, cierre de modal/`paused` en vuelo, drenado en reconexión/`resume`, reintento manual individual (omite backoff, respeta `retry_until`), cancelación individual (incl. `"enviando"`) y `dispose()` limpio.
  - `mobile/test/report_widgets_test.dart`: contraste WCAG AA (`>= 4,5:1` claro/oscuro), `Semantics`, scroll en pantallas pequeñas/teclado, selector `"Sin luz"`/`"Ya volvió la luz"` (sin auto-envío), chips deseleccionables, coma/punto en tiempo estimado, `ManualPinPickerOverlay`, `PendingReportsBadge` y `PendingReportsSheet` con los 5 estados exactos.
  - `mobile/test/map_reports_integration_test.dart`: `refreshAfterReport()` omitiendo *throttling* de `2 s` con *coalescing*, FAB `"Reportar"` y badge en vertical/horizontal/pantalla dividida sin tapar atribución, `"Reportar en esta zona"` cerrando *bottom sheet*, anti-apilamiento de modales, ciclo `paused`/`resumed`.
  - `mobile/test/reports_privacy_and_regression_test.dart`: verificación transversal de cero `lat`/`lng`/`device_id` en disco/errores/logs/UI y presencia de `android:allowBackup="false"` (y ausencia de `ACCESS_BACKGROUND_LOCATION`) en `AndroidManifest.xml`.
- **Análisis estático y compilación Android**:
  - `Push-Location mobile; flutter analyze; Pop-Location`
  - `Push-Location mobile; flutter build apk --debug; Pop-Location`
- **Verificación manual recomendada (emulador/dispositivo Android vía `adb`)**:
  - Envío con backend local, corte de red (modo avión) → verificar indicador `1 pendiente` → reconectar → comprobar único refresco del mapa.
  - Revisar layout del FAB `"Reportar"` y badge en orientación horizontal y pantalla dividida, más recorrido básico con TalkBack.

---

## 4. Matriz de Cobertura de RF

| RF | Componentes / Métodos | Pruebas que lo cubren |
| :--- | :--- | :--- |
| **RF-01.1** | `DeviceIdService` (`Random.secure()`, 32 chars ASCII) | `device_id_and_connectivity_test.dart` |
| **RF-01.2** | `DeviceIdService` (persistencia, regeneración, fallback memoria) | `device_id_and_connectivity_test.dart` |
| **RF-01.3** | `AndroidManifest.xml` (`android:allowBackup="false"`) | `reports_privacy_and_regression_test.dart` |
| **RF-01.4** | `DeviceIdService.toString`, `ReportHttpClient` (sin logs sensibles) | `device_id_and_connectivity_test.dart`, `report_http_client_test.dart`, `reports_privacy_and_regression_test.dart` |
| **RF-02.1** | `MapScreen` (FAB `"Reportar"` responsivo sin tapar atribución) | `map_reports_integration_test.dart` |
| **RF-02.2** | `MapScreen`, `MapViewModel.clearSelection()`, `ReportFormViewModel` | `map_reports_integration_test.dart` |
| **RF-02.3** | `MapScreen` (guardia anti-apilamiento de modales) | `map_reports_integration_test.dart`, `report_view_models_test.dart` |
| **RF-03.1** | `MapScreen`, `ReportFormViewModel` (GPS vs pin manual) | `report_view_models_test.dart`, `map_reports_integration_test.dart` |
| **RF-03.2** | `ManualPinPickerOverlay`, `MapScreen` | `report_widgets_test.dart`, `map_reports_integration_test.dart` |
| **RF-03.3** | `ReportFormViewModel` + `LocationService` (`8 s`, one-shot) | `report_view_models_test.dart` |
| **RF-03.4** | `report_validation.dart` + `VenezuelaGeoValidator` (`15 km`) | `report_models_and_validation_test.dart` |
| **RF-03.5** | `ReportFormViewModel`, `ReportModalSheet` (errores GPS diferenciados) | `report_view_models_test.dart`, `report_widgets_test.dart` |
| **RF-03.6** | `ReportFormViewModel`, `ManualPinPickerOverlay` | `report_view_models_test.dart`, `report_widgets_test.dart` |
| **RF-03.7** | `ReportFormViewModel` (cambiar ubicación desde preselección) | `report_view_models_test.dart`, `report_widgets_test.dart` |
| **RF-03.8** | `ReportFormViewModel`, `MapScreen` (preservar estado en Ajustes/rotación) | `report_view_models_test.dart`, `map_reports_integration_test.dart` |
| **RF-04.1** | `ReportModalSheet` (`"Sin luz"` / `"Ya volvió la luz"`) | `report_widgets_test.dart` |
| **RF-04.2** | `report_validation.dart`, `ReportModalSheet` (VET, franja, `0,5 h`) | `report_models_and_validation_test.dart`, `report_widgets_test.dart` |
| **RF-04.3** | `ReportFormViewModel`, `ReportModalSheet` (1 toque sin auto-envío) | `report_view_models_test.dart`, `report_widgets_test.dart` |
| **RF-04.4** | `ReportFormViewModel` (*single-flight* total incl. controles en vuelo) | `report_view_models_test.dart`, `report_widgets_test.dart` |
| **RF-05.1** | `report_validation.dart` (exclusividad estricta `gps`/`manual`) | `report_models_and_validation_test.dart` |
| **RF-05.2** | `report_validation.dart` (ISO-8601 `-04:00`/`Z`, `< 12 h`, `<= 5 min`) | `report_models_and_validation_test.dart` |
| **RF-05.3** | `report_validation.dart` (`franja`, `[1,24]` `0,5 h`, WGS84, `device_id`) | `report_models_and_validation_test.dart` |
| **RF-05.4** | `ReportFormViewModel`, `ReportModalSheet` (mensajes por campo) | `report_view_models_test.dart`, `report_widgets_test.dart` |
| **RF-06.1** | `ReportHttpClient` (timeout `10 s`) | `report_http_client_test.dart` |
| **RF-06.2** | `ReportRepository`, `MapViewModel.refreshAfterReport()` | `report_repository_test.dart`, `map_reports_integration_test.dart` |
| **RF-06.3** | `ReportErrorMessages`, `ReportRepository`, `ReportFormViewModel` | `report_http_client_test.dart`, `report_repository_test.dart`, `map_reports_integration_test.dart` |
| **RF-06.4** | `ReportHttpClient` (`MalformedSuccess`), `ReportRepository` | `report_http_client_test.dart`, `report_repository_test.dart` |
| **RF-06.5** | `ReportHttpClient` (`409`, fallback `30 min`), `ReportRepository` | `report_http_client_test.dart`, `report_repository_test.dart` |
| **RF-06.6** | `ReportHttpClient` (`429` incluso proxy), `OfflineReportQueueStore`, `ReportRepository` | `report_http_client_test.dart`, `report_repository_test.dart` |
| **RF-06.7** | `ReportHttpClient` (`400`/`404` por `error.code`, sin `message` crudo) | `report_http_client_test.dart` |
| **RF-06.8** | `ReportHttpClient` (otros `4xx` no reintentables) | `report_http_client_test.dart` |
| **RF-06.9** | `ReportHttpClient` (`408`/`5xx`/red/timeout), `ReportRepository` | `report_http_client_test.dart`, `report_repository_test.dart` |
| **RF-06.10** | `ReportFormViewModel`, `ReportRepository` (cierre/`paused` en vuelo) | `report_view_models_test.dart`, `report_repository_test.dart` |
| **RF-07.1** | `queue_policies.dart`, `OfflineReportQueueStore` (FIFO `<= 20`, no `"enviando"`) | `queue_policies_test.dart`, `offline_report_queue_store_test.dart` |
| **RF-07.2** | `OfflineReportQueueStore` (purga corrupción, degradación en memoria) | `offline_report_queue_store_test.dart` |
| **RF-07.3** | `QueuedReportItem`, `H3CellIndexer`, `ReportRepository` (cero GPS en disco) | `report_models_and_validation_test.dart`, `offline_report_queue_store_test.dart`, `report_repository_test.dart` |
| **RF-07.4** | `ReportRepository`, `QueuedReportItem` (`hora_declarada`, `parroquia_nombre`) | `report_repository_test.dart`, `offline_report_queue_store_test.dart` |
| **RF-07.5** | `CooldownEntry` (`pending`/`server`), `ReportRepository` (reconciliación) | `queue_policies_test.dart`, `offline_report_queue_store_test.dart`, `report_repository_test.dart` |
| **RF-08.1** | `queue_policies.dart` (`>= 12 h` caída / `> 60 min` restablecimiento) | `queue_policies_test.dart`, `report_repository_test.dart` |
| **RF-08.2** | `queue_policies.dart` (saltos de reloj `> 5 min`, *clamps*) | `queue_policies_test.dart` |
| **RF-08.3** | `ReportRepository`, `OfflineQueueViewModel` (4 puntos de depuración) | `report_repository_test.dart`, `report_view_models_test.dart` |
| **RF-08.4** | `ReportRepository` (lee `device_id` vigente al enviar) | `report_repository_test.dart` |
| **RF-08.5** | `ConnectivityMonitor`, `OfflineQueueViewModel`, `ReportRepository` (secuencial) | `report_repository_test.dart`, `report_view_models_test.dart`, `map_reports_integration_test.dart` |
| **RF-08.6** | `ReportRepository`, `OfflineQueueViewModel` (suspende por `retry_until`) | `report_repository_test.dart`, `report_view_models_test.dart` |
| **RF-08.7** | `queue_policies.dart`, `ReportRepository` (backoff `30→300 s`, `10` intentos) | `queue_policies_test.dart`, `report_repository_test.dart` |
| **RF-08.8** | `ReportRepository` (descarte `409`/`400`/`404`/`4xx`/`200` malformado) | `report_repository_test.dart` |
| **RF-08.9** | `ReportRepository`, `MapViewModel.refreshAfterReport()` (1 refresco coalescido) | `report_repository_test.dart`, `map_reports_integration_test.dart` |
| **RF-09.1** | `PendingReportsBadge`, `MapScreen` | `report_widgets_test.dart`, `map_reports_integration_test.dart` |
| **RF-09.2** | `PendingReportsSheet` (5 estados, `VET`, sin GPS exacto) | `report_widgets_test.dart` |
| **RF-09.3** | `OfflineQueueViewModel`, `ReportRepository`, `PendingReportsSheet` | `report_repository_test.dart`, `report_view_models_test.dart`, `report_widgets_test.dart` |
| **RF-10.1** | Widgets de reporte y cola (`BumpoelecTheme` WCAG AA `>= 4,5:1`) | `report_widgets_test.dart`, `map_reports_integration_test.dart` |
| **RF-10.2** | Etiquetas `Semantics` en controles de reporte y cola | `report_widgets_test.dart`, `map_reports_integration_test.dart` |
| **RF-10.3** | `ReportFormViewModel`, `OfflineQueueViewModel`, `MapScreen` (`dispose`) | `report_view_models_test.dart`, `reports_privacy_and_regression_test.dart` |
| **RF-10.4** | Privacidad transversal en disco, errores, logs y UI | `reports_privacy_and_regression_test.dart` |
