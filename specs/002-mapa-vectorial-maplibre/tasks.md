# Tareas de Implementación: 002 - Mapa Vectorial MapLibre y Capas Eléctricas (H3 / OpenInfraMap)

**Plan:** `specs/002-mapa-vectorial-maplibre/plan.md`

- [x] **T1: Configurar dependencias móviles, permisos Android, `AppConfig` y `BumpoelecTheme`**
  - **RF Asociados:** RF-01.1, RF-01.2, RF-03.1, RF-04.2, RF-11.1, RF-13.2
  - **Perfil sugerido:** `flash`
  - **Archivos:** `mobile/pubspec.yaml`, `mobile/android/app/src/main/AndroidManifest.xml`, `mobile/lib/core/config/app_config.dart`, `mobile/lib/core/theme/bumpoelec_theme.dart`, `mobile/test/core_config_and_theme_test.dart`
  - **Hecho cuando:** `mobile/pubspec.yaml` incluye `maplibre`, `http`, `geolocator`, `h3_flutter_plus`, `path_provider`, `shared_preferences` y la declaración de `assets/boundaries/` compatibles con `sdk: ^3.14.3` y `material_ui: ^1.1.0`; `AndroidManifest.xml` declara `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_COARSE_LOCATION` y `ACCESS_FINE_LOCATION` sin `ACCESS_BACKGROUND_LOCATION`; `BumpoelecTheme` verifica contraste WCAG AA (`>= 4,5:1`) en claro y oscuro; y `Push-Location mobile; flutter analyze; flutter test test/core_config_and_theme_test.dart; Pop-Location` pasa en verde.

- [x] **T2: Implementar modelos de dominio `openapi.yaml`, formateadores VET y `ZoomLevelResolver`**
  - **RF Asociados:** RF-04.1, RF-05.1, RF-05.2, RF-05.3, RF-05.4, RF-05.5, RF-05.6, RF-05.7, RF-09.1, RF-09.2, RF-14.2
  - **Perfil sugerido:** `flash`
  - **Archivos:** `mobile/lib/features/map/domain/map_models.dart`, `mobile/lib/features/map/domain/map_formatters.dart`, `mobile/lib/features/map/domain/zoom_level_resolver.dart`, `mobile/test/zoom_level_resolver_test.dart`, `mobile/test/map_models_and_formatters_test.dart`
  - **Hecho cuando:** Se cubren rangos nominales e histéresis `±0,3`, envolvente WGS84 con `bearing`/`tilt`, *clamp*, cuantización a 3 decimales hacia afuera, serialización `.` invariante, degradación `h3_res8 → h3_res7 → parroquia`, elegibilidad OpenInfraMap (`z >= 10,0 && area <= 4,0°²`), parseo defensivo fiel a `backend/openapi.yaml` (incluyendo mediana nula con muestras `> 0`) y formato VET (`UTC-4`) sin negativos; y `Push-Location mobile; flutter analyze; flutter test test/zoom_level_resolver_test.dart test/map_models_and_formatters_test.dart; Pop-Location` pasa en verde.

- [x] **T3: Implementar `H3BoundaryService`, `VenezuelaGeoValidator` (15 km) y `TouchHitResolver`**
  - **RF Asociados:** RF-07.1, RF-07.2, RF-07.3, RF-10.1, RF-10.2, RF-10.3, RF-10.4, RF-10.5, RF-10.6, RF-11.2, RF-11.6
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/map/domain/h3_boundary_service.dart`, `mobile/lib/features/map/domain/venezuela_geo_validator.dart`, `mobile/lib/features/map/domain/touch_hit_resolver.dart`, `mobile/test/touch_hit_and_geo_validator_test.dart`
  - **Hecho cuando:** `H3FlutterBoundaryService` usa `h3_flutter_plus` con `Isolate.run` para lotes grandes y descarte individual de índices inválidos; `VenezuelaGeoValidator` valida continental + insular (Los Roques) con margen costero `15 km` y fallback seguro si los polígonos de Estados están corruptos/ausentes (obs. QA #2); `TouchHitResolver` aplica radio `>= 16 dp`, precedencia determinista (`H3/con datos > substation > line > sin_datos`), referencia secundaria y toque vacío; y `Push-Location mobile; flutter analyze; flutter test test/touch_hit_and_geo_validator_test.dart; Pop-Location` pasa en verde.

- [x] **T4: Crear exportador Rust `export_mobile_boundaries` y assets locales `gzip` (`<= 2,5 MB`)**
  - **RF Asociados:** RF-06.1
  - **Perfil sugerido:** `pro`
  - **Archivos:** `backend/Cargo.toml`, `backend/src/bin/export_mobile_boundaries.rs`, `mobile/assets/boundaries/estados.geojson.gz`, `mobile/assets/boundaries/municipios.geojson.gz`, `mobile/assets/boundaries/parroquias.geojson.gz`, `data-pipeline/README.md`
  - **Hecho cuando:** El binario usa PostGIS `ST_SimplifyPreserveTopology` (o fixtures) + `flate2` gzip, incluye `pcode` y `nombre` en WGS84, valida que el tamaño comprimido total sea `<= 2,5 MB`, se generan los 3 archivos `.geojson.gz` reproducibles, se documenta el comando en `data-pipeline/README.md`, y `cargo fmt --manifest-path backend/Cargo.toml --check; cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings; cargo test --manifest-path backend/Cargo.toml` pasa en verde.

- [x] **T5: Implementar `LocalMapCache` (LRU `<= 20` / `<= 5 MB`) y `MapHttpClient` (`gzip`, `ETag`, secuencia)**
  - **RF Asociados:** RF-13.2, RF-14.1, RF-14.3, RF-14.4, RF-14.5, RF-15.1, RF-15.2
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/core/cache/local_map_cache.dart`, `mobile/lib/core/network/map_http_client.dart`, `mobile/test/local_cache_and_http_client_test.dart`
  - **Hecho cuando:** `LocalMapCache` aplica LRU acotada (`<= 20` entradas y `<= 5 MB` totales incluyendo infraestructura), purga silenciosa ante corrupción/esquema incompatible y actualización de `lastVerifiedAt` al recibir `304` (obs. QA #3); `MapHttpClient` envía `Accept-Encoding: gzip`, timeout `10 s`, secuencia monotónica independiente por canal y cero logging de GPS/`device_id`; y `Push-Location mobile; flutter analyze; flutter test test/local_cache_and_http_client_test.dart; Pop-Location` pasa en verde.

- [x] **T6: Implementar repositorios `AdminBoundariesRepository`, `MapStateRepository` e `InfrastructureRepository`**
  - **RF Asociados:** RF-05.5, RF-06.1, RF-06.2, RF-06.3, RF-06.4, RF-07.2, RF-07.3, RF-08.1, RF-08.2, RF-08.3, RF-08.4, RF-08.5, RF-14.3, RF-14.4, RF-14.5, RF-15.1, RF-15.2, RF-15.3, RF-15.4
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/map/data/admin_boundaries_repository.dart`, `mobile/lib/features/map/data/map_state_repository.dart`, `mobile/lib/features/map/data/infrastructure_repository.dart`, `mobile/test/h3_and_repositories_test.dart`
  - **Hecho cuando:** Se cubren descompresión `gzip` fuera del hilo principal, unión por `pcode` (`sin_datos` para ausentes, descarte individual de `pcode` desconocido, assets corruptos no bloqueantes), omisión de `bbox` en niveles administrativos, filtrado defensivo `sin_datos` en H3, reintento único ante `304` sin caché, cancelación de infraestructura al apagar *toggle* y ausencia de bucles tras `503`; y `Push-Location mobile; flutter analyze; flutter test test/h3_and_repositories_test.dart; Pop-Location` pasa en verde.

- [x] **T7: Implementar `LocationService` (GPS puntual `8 s`, Android 12+, privacidad estricta)**
  - **RF Asociados:** RF-11.1, RF-11.2, RF-11.3, RF-11.4, RF-11.5, RF-11.6, RF-12.1, RF-12.2, RF-13.1, RF-13.2, RF-16.2
  - **Perfil sugerido:** `flash`
  - **Archivos:** `mobile/lib/core/location/location_service.dart`, `mobile/test/location_service_test.dart`
  - **Hecho cuando:** El servicio realiza únicamente lecturas puntuales (`8 s`), soporta permiso aproximado y preciso sin ubicación en segundo plano, recuerda solo la bandera booleana de rechazo inicial (cero coordenadas), distingue GPS apagado de permiso denegado permanentemente con accesos a Ajustes; y `Push-Location mobile; flutter analyze; flutter test test/location_service_test.dart; Pop-Location` pasa en verde.

- [x] **T8: Implementar `MapViewModel` (estado MVVM, *debounce*, *throttling*, tema en vivo y ciclo `resume`)**
  - **RF Asociados:** RF-02.1, RF-02.2, RF-03.1, RF-03.2, RF-05.1, RF-05.2, RF-05.3, RF-05.4, RF-05.5, RF-05.6, RF-05.7, RF-08.1, RF-08.2, RF-08.3, RF-08.4, RF-08.5, RF-09.1, RF-09.2, RF-10.1, RF-10.2, RF-10.3, RF-10.4, RF-10.5, RF-10.6, RF-11.3, RF-11.4, RF-11.5, RF-11.6, RF-12.1, RF-12.2, RF-14.1, RF-14.2, RF-14.3, RF-14.4, RF-14.5, RF-15.3, RF-15.4, RF-15.5, RF-16.1, RF-16.2, RF-16.3
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/map/presentation/map_view_model.dart`, `mobile/test/map_view_model_test.dart`
  - **Hecho cuando:** Pasan tests de *debounce* `450 ms`, *throttling* manual `2 s`, descarte de fix GPS tardío tras gesto manual, cambio de tema en vivo sin refetch HTTP, `resume` (`<= 60 s` no refresca, `> 60 s` refresca y si falla activa aviso offline preservando caché — obs. QA #4), `canReportDirectly` (parroquia `sin_datos` sin `parroquia_id` numérico deshabilita reporte — obs. QA #1) y `dispose()` limpio; y `Push-Location mobile; flutter analyze; flutter test test/map_view_model_test.dart; Pop-Location` pasa en verde.

- [x] **T9: Implementar `MapCanvasAdapter` (`maplibre`), estilos OpenFreeMap/PMTiles y capas dinámicas**
  - **RF Asociados:** RF-01.1, RF-01.2, RF-01.3, RF-02.1, RF-02.2, RF-03.1, RF-03.2, RF-04.2, RF-06.2, RF-07.1, RF-08.2, RF-10.1, RF-16.1, RF-16.2
  - **Perfil sugerido:** `pro`
  - **Archivos:** `mobile/lib/features/map/presentation/widgets/map_canvas_adapter.dart`, `mobile/test/map_canvas_adapter_test.dart`
  - **Hecho cuando:** El adaptador envuelve `maplibre` con interfaz testeable, usa OpenFreeMap por defecto y `url: 'pmtiles://...'` cuando `BASEMAP_PMTILES_URL` está definido, aplica timeout de estilo `12 s` con fondo neutro, diferencia estados con borde/guión/opacidad además de color, re-inyecta capas desde memoria al cambiar tema sin refetch HTTP y libera recursos en `dispose`; y `Push-Location mobile; flutter analyze; flutter test test/map_canvas_adapter_test.dart; Pop-Location` pasa en verde.

- [x] **T10: Construir UI completa del mapa, wiring en `main.dart`, tests de widgets y build APK debug**
  - **RF Asociados:** RF-01.3, RF-02.2, RF-03.1, RF-03.2, RF-04.1, RF-04.2, RF-04.3, RF-08.1, RF-08.3, RF-08.5, RF-09.1, RF-09.2, RF-10.4, RF-10.5, RF-10.6, RF-12.1, RF-12.2, RF-15.3, RF-15.4, RF-15.5, RF-16.1, RF-16.2, RF-16.3
  - **Perfil sugerido:** `flash`
  - **Archivos:** `mobile/lib/features/map/presentation/widgets/map_legend_widget.dart`, `mobile/lib/features/map/presentation/widgets/map_controls_overlay.dart`, `mobile/lib/features/map/presentation/widgets/map_detail_bottom_sheet.dart`, `mobile/lib/features/map/presentation/widgets/map_attribution_bar.dart`, `mobile/lib/features/map/presentation/map_screen.dart`, `mobile/lib/main.dart`, `mobile/test/map_screen_widget_test.dart`, `mobile/test/widget_test.dart`
  - **Hecho cuando:** La UI responsiva muestra atribución siempre visible (vertical, horizontal y pantalla dividida), leyenda WCAG AA, *bottom sheet* único no apilable con extensión `"Reportar en esta zona"` / `"Acercar para reportar"`, banners de offline/degradación/infraestructura/estado vacío recuperable, y `Push-Location mobile; flutter analyze; flutter test; flutter build apk --debug; Pop-Location` finaliza con cero errores y cero warnings.
