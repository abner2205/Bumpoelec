# Tareas de Implementación: 003 - Flujo de Reportes de Caída/Restablecimiento y Cola Offline

**Plan:** `specs/003-reportes-y-cola-offline/plan.md`

> Todas las tareas se ejecutan de forma incremental (una a la vez), manteniendo `flutter analyze` y `flutter test` en verde al cerrar cada tarea. En Windows PowerShell no usar `&&` ni `||`; encadenar con `;` y validar `$LASTEXITCODE`.

- [ ] **T1: Dependencia `connectivity_plus`, exclusión de respaldo Android, `DeviceIdService` y `ConnectivityMonitor`**
  - **RF Asociados:** RF-01.1, RF-01.2, RF-01.3, RF-01.4, RF-08.5, RF-10.3, RF-10.4
  - **Perfil sugerido:** `flash`
  - **Archivos:** `mobile/pubspec.yaml`, `mobile/android/app/src/main/AndroidManifest.xml`, `mobile/lib/core/device/device_id_service.dart`, `mobile/lib/core/network/connectivity_monitor.dart`, `mobile/test/device_id_and_connectivity_test.dart`
  - **Hecho cuando:** `connectivity_plus` queda agregado y resuelto sin conflictos (`Push-Location mobile; flutter pub get; Pop-Location`), `AndroidManifest.xml` declara `android:allowBackup="false"` en `<application>` sin `ACCESS_BACKGROUND_LOCATION`, `DeviceIdService` genera/persiste un `device_id` de 32 chars ASCII imprimibles sin espacios (`Random.secure()`), regenera si está corrupto, tolera fallos de escritura en memoria con aviso discreto y jamás lo expone en `toString()`/logs; `ConnectivityMonitor` queda abstraído con implementación `connectivity_plus` y fake; y `Push-Location mobile; flutter analyze; flutter test test/device_id_and_connectivity_test.dart; Pop-Location` pasa en verde.

- [ ] **T2: Modelos de dominio puros, validación estricta en cliente (`VET`, `0,5 h`, WGS84/Venezuela `15 km`) e indexador H3**
  - **RF Asociados:** RF-03.4, RF-03.6, RF-04.2, RF-05.1, RF-05.2, RF-05.3, RF-05.4, RF-07.3, RF-07.4
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/reports/domain/report_models.dart`, `mobile/lib/features/reports/domain/report_validation.dart`, `mobile/lib/features/reports/domain/h3_cell_indexer.dart`, `mobile/test/report_models_and_validation_test.dart`
  - **Hecho cuando:** Existen `ReportKind`, `ReportLocationSpec`, `OutageFormDraft`, `QueuedReportItem` (sin campos `lat`/`lng`), `QueuedReportStatus` (los 5 estados exactos), `CooldownEntry` (`source: pending | server`), `ReportSubmissionResult`, `ReportErrorMessages`, `H3CellIndexer`/`H3FlutterCellIndexer` y validadores puros que verifican exclusividad estricta `gps` vs `manual`, finitud/WGS84 previo a `15 km`, cruce de medianoche `VET` (`UTC-4`), `< 12 h`, adelanto `<= 5 min`, `tiempo_estimado_horas` `[1.0, 24.0]` pasos `0,5 h` aceptando `,` o `.` con serialización invariante en JSON, y `franja_habitual` canónica; `Push-Location mobile; flutter analyze; flutter test test/report_models_and_validation_test.dart; Pop-Location` pasa en verde.

- [ ] **T3: Políticas puras de cola offline (expiración, saltos de reloj, backoff exponencial y FIFO)**
  - **RF Asociados:** RF-07.1, RF-07.5, RF-08.1, RF-08.2, RF-08.3, RF-08.7, RF-09.3
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/reports/domain/queue_policies.dart`, `mobile/test/queue_policies_test.dart`
  - **Hecho cuando:** `queue_policies.dart` implementa y prueba unitariamente: expiración (`>= 12 h` caída / `> 60 min` restablecimiento), defensa ante saltos de reloj (`> 5 min`, *clamp* `cooldown_until <= 30 min`, `retry_until <= 15 min`, `next_attempt_at <= 5 min`, descarte inseguro), backoff exponencial (`30→60→120→240→300 s`, máx. `10` intentos → `"pausado por intentos"`, manteniéndolo así si falla un reintento manual), y FIFO `<= 20` ítems depurando expirados primero y evitando expulsar ítems `"enviando"`; `Push-Location mobile; flutter analyze; flutter test test/queue_policies_test.dart; Pop-Location` pasa en verde.

- [ ] **T4: Cliente HTTP `ReportHttpClient` con manejo exhaustivo de respuestas y cero logging sensible**
  - **RF Asociados:** RF-01.4, RF-06.1, RF-06.2, RF-06.3, RF-06.4, RF-06.5, RF-06.6, RF-06.7, RF-06.8, RF-06.9, RF-10.4
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/core/network/report_http_client.dart`, `mobile/test/report_http_client_test.dart`
  - **Hecho cuando:** `ReportHttpClient` envía `POST` con `Accept-Encoding: gzip` y timeout `10 s`, valida `200 OK` devolviendo `ReportHttpMalformedSuccess` ante JSON truncado/malformado, mapea `400`/`404` desde `error.code` (sin `error.message` crudo), marca `408` como reintentable y otros `4xx` como no reintentables, procesa `409 REPORT_COOLDOWN_ACTIVE` con fallback `30 min` si `cooldown_remaining_seconds <= 0` o inválido, trata cualquier HTTP `429` incluso sin `error.code` aplicando precedencia `Retry-After` numérico > HTTP-date > `retry_after_seconds` > `60 s` con *clamp* `900 s`, maneja `5xx`/red/timeout sin loguear jamás GPS, `device_id` ni body; y `Push-Location mobile; flutter analyze; flutter test test/report_http_client_test.dart; Pop-Location` pasa en verde.

- [ ] **T5: Almacén persistido versionado `OfflineReportQueueStore` sin coordenadas exactas**
  - **RF Asociados:** RF-01.3, RF-07.1, RF-07.2, RF-07.3, RF-07.4, RF-07.5, RF-08.2, RF-10.4
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/reports/data/offline_report_queue_store.dart`, `mobile/test/offline_report_queue_store_test.dart`
  - **Hecho cuando:** `OfflineReportQueueStore` reutiliza `KeyValueFileStore` de Spec `002`, persiste JSON versionado (`schemaVersion = 1`) con cola (`<= 20`), `retry_until` global y cooldowns (`source: pending | server`) excluyendo totalmente `lat`/`lng`/`device_id`, purga silenciosamente ante corrupción o versión incompatible y tolera fallos de escritura manteniéndose en memoria con aviso discreto sin crash; `Push-Location mobile; flutter analyze; flutter test test/offline_report_queue_store_test.dart; Pop-Location` pasa en verde.

- [ ] **T6: Repositorio `ReportRepository` (envío directo, H3 en memoria, cooldown reconciliado y vaciado secuencial)**
  - **RF Asociados:** RF-05.1, RF-05.2, RF-05.3, RF-05.4, RF-06.2, RF-06.3, RF-06.4, RF-06.5, RF-06.6, RF-06.7, RF-06.8, RF-06.9, RF-06.10, RF-07.1, RF-07.2, RF-07.3, RF-07.4, RF-07.5, RF-08.1, RF-08.2, RF-08.3, RF-08.4, RF-08.5, RF-08.6, RF-08.7, RF-08.8, RF-08.9, RF-09.3
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/reports/data/report_repository.dart`, `mobile/test/report_repository_test.dart`
  - **Hecho cuando:** `ReportRepository` ejecuta envíos directos `/outage` y `/restoration`, convierte `(lat, lng) → h3_index` Res 8 solo en memoria al encolar (conservando formulario si falla H3), fija `hora_declarada` al intento inicial para caídas con "hora actual" offline, reconcilia cooldown (`parroquia_id` + `h3_index` tras `200 OK`), bloquea duplicados en línea y offline (permitiendo tipos distintos en la misma zona), solo libera cooldown `source: pending`, vacía la cola de forma secuencial leyendo el `device_id` vigente, respeta `retry_until` y `next_attempt_at`, soporta cancelación segura de ítems `"enviando"` y dispara un único refresco final del mapa; `Push-Location mobile; flutter analyze; flutter test test/report_repository_test.dart; Pop-Location` pasa en verde.

- [ ] **T7: ViewModels `ReportFormViewModel` y `OfflineQueueViewModel`**
  - **RF Asociados:** RF-02.3, RF-03.1, RF-03.2, RF-03.3, RF-03.5, RF-03.6, RF-03.7, RF-03.8, RF-04.1, RF-04.2, RF-04.3, RF-04.4, RF-05.4, RF-06.10, RF-08.5, RF-08.6, RF-08.9, RF-09.2, RF-09.3, RF-10.3
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/reports/presentation/report_form_view_model.dart`, `mobile/lib/features/reports/presentation/offline_queue_view_model.dart`, `mobile/test/report_view_models_test.dart`
  - **Hecho cuando:** `ReportFormViewModel` aplica guardia síncrona *single-flight* que bloquea confirmación, pestañas, ubicación y controles de hora/franja/tiempo estimado en vuelo, diferencia fallos GPS (`8 s`), preserva el estado ante Ajustes/rotación/pantalla dividida reevaluando permisos reales, gestiona el modo pin manual y aplica política consistente ante cierre de modal/`paused` en vuelo; `OfflineQueueViewModel` drena en reconexión/`resume`, expone reintento manual individual (omite backoff, respeta `retry_until`), cancela incluso `"enviando"`, emite avisos discretos y libera suscripciones/timers en `dispose()`; `Push-Location mobile; flutter analyze; flutter test test/report_view_models_test.dart; Pop-Location` pasa en verde.

- [ ] **T8: Widgets del flujo de reportes y cola offline accesibles (WCAG AA)**
  - **RF Asociados:** RF-03.2, RF-03.5, RF-03.6, RF-04.1, RF-04.2, RF-04.3, RF-04.4, RF-09.1, RF-09.2, RF-09.3, RF-10.1, RF-10.2
  - **Perfil sugerido:** `flash`
  - **Archivos:** `mobile/lib/features/reports/presentation/widgets/report_modal_sheet.dart`, `mobile/lib/features/reports/presentation/widgets/manual_pin_picker_overlay.dart`, `mobile/lib/features/reports/presentation/widgets/pending_reports_badge.dart`, `mobile/lib/features/reports/presentation/widgets/pending_reports_sheet.dart`, `mobile/test/report_widgets_test.dart`
  - **Hecho cuando:** Los 4 widgets implementan formulario único (`"Sin luz"`/`"Ya volvió la luz"` sin auto-envío al cambiar pestaña, scroll en pantallas pequeñas/teclado, coma/punto en tiempo estimado), pin manual fijo con `"Usar esta ubicación"`, badge discreto visible solo con `>= 1` pendiente, lista con los 5 estados exactos y hora `VET` sin GPS exacto, contraste WCAG AA (`>= 4,5:1` en claro y oscuro) con diferenciación no solo cromática y etiquetas `Semantics`; `Push-Location mobile; flutter analyze; flutter test test/report_widgets_test.dart; Pop-Location` pasa en verde.

- [ ] **T9: Integración con Spec `002` (`MapViewModel`, `MapScreen` y `main.dart`)**
  - **RF Asociados:** RF-02.1, RF-02.2, RF-02.3, RF-03.1, RF-03.2, RF-03.8, RF-06.2, RF-06.3, RF-08.5, RF-08.9, RF-09.1, RF-10.1, RF-10.2, RF-10.3
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/map/presentation/map_view_model.dart`, `mobile/lib/features/map/presentation/map_screen.dart`, `mobile/lib/main.dart`, `mobile/test/map_reports_integration_test.dart`
  - **Hecho cuando:** `MapViewModel` expone `refreshAfterReport()` (omitiendo *throttling* de `2 s` con *coalescing*), `estadosBoundaries` y `lastViewport` reutilizando `clearSelection()`; `MapScreen` muestra FAB `"Reportar"` y `PendingReportsBadge` sin tapar atribución en vertical/horizontal/pantalla dividida, conecta `onReportRequested` cerrando el panel de inspección sin apilar modales, habilita el modo pin manual interactivo y coordina `paused`/`resumed` para drenar cola y avisos; `main.dart` ensambla el módulo completo; y `Push-Location mobile; flutter analyze; flutter test test/map_reports_integration_test.dart; Pop-Location` pasa en verde.

- [ ] **T10: Auditoría de privacidad, no regresión y validación completa de compilación Android**
  - **RF Asociados:** RF-01.1, RF-01.2, RF-01.3, RF-01.4, RF-02.1–RF-02.3, RF-03.1–RF-03.8, RF-04.1–RF-04.4, RF-05.1–RF-05.4, RF-06.1–RF-06.10, RF-07.1–RF-07.5, RF-08.1–RF-08.9, RF-09.1–RF-09.3, RF-10.1–RF-10.4
  - **Perfil sugerido:** `flash`
  - **Archivos:** `mobile/test/reports_privacy_and_regression_test.dart` (verificando `mobile/android/app/src/main/AndroidManifest.xml` y `mobile/lib/features/reports/`)
  - **Hecho cuando:** Las pruebas transversales confirman ausencia total de `lat`/`lng`/`device_id` en disco/errores/logs/UI, `android:allowBackup="false"` y ausencia de `ACCESS_BACKGROUND_LOCATION` en `AndroidManifest.xml`, y `Push-Location mobile; flutter analyze; if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }; flutter test; if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }; flutter build apk --debug; Pop-Location` finaliza con código 0 y cero warnings.
