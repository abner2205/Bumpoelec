# Tareas de Implementación: 001 - Núcleo Backend Geoespacial, Motor de Reportes y Base del Monorepo

**Plan:** `specs/001-nucleo-backend-geoespacial/plan.md`

---

- [ ] **T1: Bootstrap del monorepo, infraestructura PostGIS local, contrato OpenAPI y base estructural móvil**
  - **RF Asociados:** RF-01
  - **Perfil sugerido:** `flash`
  - **Archivos:** `backend/Cargo.toml`, `backend/src/lib.rs`, `backend/src/main.rs`, `backend/src/config.rs`, `backend/openapi.yaml`, `infra/docker-compose.yml`, `infra/Dockerfile`, `infra/.env.example`, `data-pipeline/README.md`, `mobile/pubspec.yaml`, `mobile/analysis_options.yaml`, `mobile/lib/main.dart`, `mobile/lib/core/.gitkeep`, `mobile/lib/features/map/.gitkeep`, `mobile/lib/features/reports/.gitkeep`, `mobile/lib/features/sectors/.gitkeep`, `mobile/test/widget_test.dart`, `mobile/android/`
  - **Hecho cuando:** Existen las cuatro áreas del monorepo (`backend/`, `mobile/`, `data-pipeline/`, `infra/`) junto con el contrato inicial `backend/openapi.yaml`; `cargo check --manifest-path backend/Cargo.toml --all-targets`, `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings` y `cargo test --manifest-path backend/Cargo.toml` pasan con cero errores y cero warnings; y `Push-Location mobile; flutter analyze; flutter test; flutter build apk --debug; Pop-Location` pasa en verde con cero warnings.

- [ ] **T2: Dominio puro — Tipos, validaciones de reporte/ubicación, métricas de episodio y agregaciones territoriales**
  - **RF Asociados:** RF-03, RF-04, RF-05, RF-13, RF-14
  - **Perfil sugerido:** `pro`
  - **Archivos:** `backend/src/domain/mod.rs`, `backend/src/domain/types.rs`, `backend/src/domain/error.rs`, `backend/src/domain/validation.rs`, `backend/src/domain/aggregation.rs`
  - **Hecho cuando:** Las reglas puras de dominio (sin I/O) validan `device_id` (ASCII 16–128), `hora_declarada` ISO-8601 con zona horaria explícita (normalización de adelanto `<= 5 min`, rechazo `> 5 min` y `>= 12 h`), `tiempo_estimado_horas` finito en `[1, 24]`, `franja_habitual` normalizando `mañana` → `manana`, exclusividad estricta `gps` (rechazando cualquier campo manual adicional) vs `manual` (exactamente 1 referencia), *bounding box* WGS84 y límites de área (`h3_res8 <= 0.5°²`, `h3_res7 <= 12.0°²`, `infrastructure <= 4.0°²`), mediana de tiempo estimado, desempate determinista de `franja_habitual` y agregación por severidad máxima + `porcentaje_afectacion` a 2 decimales; `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings` y `cargo test --manifest-path backend/Cargo.toml --lib` pasan en verde cubriendo todos los casos borde.

- [ ] **T3: Dominio puro — Motor de consenso en modo sensible y TTL de 12 horas con reportes retroactivos**
  - **RF Asociados:** RF-06, RF-07, RF-08, RF-09, RF-10
  - **Perfil sugerido:** `pro`
  - **Archivos:** `backend/src/domain/consensus.rs`, `backend/src/domain/ttl.rs`, `backend/src/domain/mod.rs`
  - **Hecho cuando:** El motor puro implementa sin dependencias externas la máquina de estados (`sin_datos`, `con_luz`, `sin_luz_probable`, `sin_luz_confirmado`), ventanas deslizantes de 45 min por hora de recepción del servidor exigiendo dispositivos distintos, restablecimiento con 1 dispositivo (`sin_datos`/`sin_luz_probable`) o 2 dispositivos distintos posteriores al último corte (`sin_luz_confirmado`), evaluación inmediata TTL (`effective_cell_state` cuando `ahora >= expiracion_ttl`), cálculo/reinicio solo hacia adelante del TTL y marcado `solo_historico` para reportes retroactivos con `hora_declarada <= timestamp_restablecimiento`; `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings` y `cargo test --manifest-path backend/Cargo.toml --lib` pasan en verde con pruebas unitarias exhaustivas de cada transición y borde temporal.

- [ ] **T4: Migraciones PostgreSQL/PostGIS, hashing HMAC de dispositivos, pool `SQLx` y endpoint `GET /health`**
  - **RF Asociados:** RF-01, RF-02, RF-16, RF-17
  - **Perfil sugerido:** `pro`
  - **Archivos:** `backend/migrations/0001_initial_schema.sql`, `backend/src/infrastructure/mod.rs`, `backend/src/infrastructure/db.rs`, `backend/src/infrastructure/crypto.rs`, `backend/src/api/mod.rs`, `backend/src/api/health.rs`, `backend/src/api/error.rs`, `backend/tests/health_test.rs`
  - **Hecho cuando:** La migración `0001_initial_schema.sql` crea extensiones (`postgis`, `pg_trgm`, `unaccent`), todas las tablas territoriales/sectores/infraestructura/`celdas_h3_estado`/`reportes_eventos` (sin columnas GPS exactas y con `device_id_hash BYTEA`)/`ingesta_auditoria` y todos los índices (GIST, B-tree en FKs, GIN `gin_trgm_ops`, índice parcial TTL e índices de cooldown/consenso); `HmacDeviceHasher` hashea `device_id` con sal de servidor; `GET /health` retorna `200 OK` cuando PostGIS responde y `503` si falla; y `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings` junto con `cargo test --manifest-path backend/Cargo.toml` pasan en verde.

- [ ] **T5: Pipeline de ingesta territorial idempotente de Venezuela y fixtures locales reproducibles**
  - **RF Asociados:** RF-02
  - **Perfil sugerido:** `pro`
  - **Archivos:** `data-pipeline/fixtures/estados.geojson`, `data-pipeline/fixtures/municipios.geojson`, `data-pipeline/fixtures/parroquias.geojson`, `data-pipeline/fixtures/sectores_osm.geojson`, `data-pipeline/fixtures/infraestructura_electrica.geojson`, `data-pipeline/README.md`, `backend/src/infrastructure/ingestion.rs`, `backend/src/bin/ingest_territories.rs`, `backend/tests/ingestion_test.rs`
  - **Hecho cuando:** El binario `ingest_territories` importa HDX/OCHA (estados, municipios, parroquias continentales/costeras/insulares), sectores OSM (nodos y polígonos) e infraestructura OpenInfraMap (`substation`, `line`), repara geometrías inválidas con `ST_MakeValid`, registra en `ingesta_auditoria` las reparaciones y los descartes (geometrías irrecuperables y OSM sin nombre), calcula `punto_referencia` (`ST_PointOnSurface`) y `h3_res8_ref`; `backend/tests/ingestion_test.rs` ejecuta la ingesta 2 veces seguidas sobre `data-pipeline/fixtures/` sin internet comprobando 0 duplicados y auditoría exacta; y `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings` + `cargo test --manifest-path backend/Cargo.toml` pasan en verde.

- [ ] **T6: Resolución geográfica determinista (costas/islas), persistencia atómica de reportes y cooldown de 30 min**
  - **RF Asociados:** RF-03, RF-04, RF-05, RF-06, RF-07, RF-08, RF-09, RF-10, RF-11, RF-16
  - **Perfil sugerido:** `pro`
  - **Archivos:** `backend/src/application/mod.rs`, `backend/src/application/ports.rs`, `backend/src/application/report_service.rs`, `backend/src/infrastructure/geo_resolver.rs`, `backend/src/infrastructure/report_repo.rs`, `backend/tests/concurrency_and_geo_test.rs`
  - **Hecho cuando:** `GeoBoundaryResolver` resuelve `gps` y `manual` (`lat/lng`, `h3_index`, `sector_id`, `parroquia_id`) mediante `ST_Covers` + respaldo determinista `ST_DWithin` de 15 km rechazando puntos fuera de Venezuela; `ReportRepository` procesa cada reporte en transacción corta con `pg_advisory_xact_lock(h3_res8)`, evalúa TTL inmediato on-write, aplica cooldown de 30 min (`REPORT_COOLDOWN_ACTIVE`) permitiendo tipos distintos en la misma celda y persiste sin coordenadas GPS exactas; `backend/tests/concurrency_and_geo_test.rs` valida zonas costeras/insulares, rechazo fuera de Venezuela y 20 reportes concurrentes simultáneos en la misma celda sin errores ni race conditions; y `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings` + `cargo test --manifest-path backend/Cargo.toml` pasan en verde.

- [ ] **T7: Endpoints HTTP de reportes (`outage`/`restoration`), rate limiting tolerante a CGNAT y privacidad en logs**
  - **RF Asociados:** RF-03, RF-04, RF-05, RF-11, RF-12, RF-16
  - **Perfil sugerido:** `pro`
  - **Archivos:** `backend/src/api/reports.rs`, `backend/src/api/rate_limit.rs`, `backend/src/api/privacy_layer.rs`, `backend/src/api/error.rs`, `backend/src/api/mod.rs`, `backend/tests/reports_api_test.rs`
  - **Hecho cuando:** `POST /api/v1/reports/outage` y `POST /api/v1/reports/restoration` exponen el contrato JSON compacto sin GPS ni `device_id` crudo; `REPORT_COOLDOWN_ACTIVE` responde `409 Conflict` (`retryable: false`, `cooldown_remaining_seconds`) y `RATE_LIMIT_EXCEEDED` responde `429 Too Many Requests` (`retryable: true` + cabecera `Retry-After`) con cuota estricta por `device_id_hash` y cuota holgada configurable por IP para CGNAT sin afectar lecturas; `PrivacyTraceLayer` omite cuerpos, coordenadas y `device_id` de los logs; `backend/tests/reports_api_test.rs` verifica contratos, CGNAT y sanitización de logs; y `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings` + `cargo test --manifest-path backend/Cargo.toml` pasan en verde.

- [ ] **T8: Worker periódico de expiración TTL en Tokio y consulta agregada del mapa (`GET /api/v1/map/state`) con `moka` + `ETag`**
  - **RF Asociados:** RF-09, RF-13, RF-16
  - **Perfil sugerido:** `pro`
  - **Archivos:** `backend/src/application/ttl_service.rs`, `backend/src/application/map_service.rs`, `backend/src/infrastructure/ttl_job.rs`, `backend/src/infrastructure/cache.rs`, `backend/src/infrastructure/map_repo.rs`, `backend/src/api/map.rs`, `backend/src/main.rs`, `backend/tests/map_state_test.rs`
  - **Hecho cuando:** El worker Tokio expira en lotes celdas vencidas a `con_luz` (`ttl_automatico`) con *graceful shutdown* y `GET /api/v1/map/state` atiende los 5 niveles (`estado`, `municipio`, `parroquia`, `h3_res7`, `h3_res8`) aplicando consistencia inmediata TTL on-read, omitiendo `sin_datos` en H3, devolviendo métricas del episodio activo en `h3_res8` y conteos explícitos + `porcentaje_afectacion` (2 decimales) en niveles agregados, validando *bounding box*/límites de área, usando caché `moka` de corta duración, compresión HTTP y `ETag`/`If-None-Match` (`304 Not Modified`); `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings` y `cargo test --manifest-path backend/Cargo.toml` pasan en verde.

- [ ] **T9: Capa referencial OpenInfraMap desacoplada y búsqueda jerárquica/difusa de sectores con estado derivado**
  - **RF Asociados:** RF-14, RF-15, RF-16
  - **Perfil sugerido:** `pro`
  - **Archivos:** `backend/src/application/sector_service.rs`, `backend/src/infrastructure/infra_repo.rs`, `backend/src/infrastructure/sector_repo.rs`, `backend/src/api/infrastructure.rs`, `backend/src/api/sectors.rs`, `backend/src/api/mod.rs`, `backend/tests/sectors_and_infra_test.rs`
  - **Hecho cuando:** `GET /api/v1/map/infrastructure` devuelve subestaciones y líneas en el `bbox` válido (aceptando intersección parcial con Venezuela, lista vacía fuera del país, rechazo de `bbox` inválido o `> 4.0°²`) de forma desacoplada sin afectar reportes ni `/map/state`; `GET /api/v1/territories/...` y `GET /api/v1/sectors/search` soportan navegación jerárquica y búsqueda difusa `pg_trgm` + `unaccent` paginada (lista vacía inmediata para `< 2` caracteres) con estado eléctrico derivado por celda H3 del nodo o agregación de celdas que intersectan el polígono OSM; y `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings` + `cargo test --manifest-path backend/Cargo.toml` pasan en verde.

- [ ] **T10: Suite integral E2E (privacidad, consenso, TTL, CGNAT, búsqueda), sincronización OpenAPI y verificación total del monorepo**
  - **RF Asociados:** RF-01, RF-02, RF-03, RF-04, RF-05, RF-06, RF-07, RF-08, RF-09, RF-10, RF-11, RF-12, RF-13, RF-14, RF-15, RF-16, RF-17
  - **Perfil sugerido:** `flash`
  - **Archivos:** `backend/tests/integration_e2e.rs`, `backend/openapi.yaml`
  - **Hecho cuando:** `backend/openapi.yaml` refleja fielmente todos los endpoints, parámetros y códigos de error implementados; `backend/tests/integration_e2e.rs` valida el recorrido completo extremo a extremo (ingesta idempotente → reportes GPS/manual → consenso 2 dispositivos → cooldown `409` vs rate limit `429` CGNAT → consulta de mapa en los 5 niveles + `304 Not Modified` → búsqueda difusa nodo/polígono → restablecimiento comunitario → reporte retroactivo `solo_historico` → expiración TTL inmediata → auditoría de cero GPS/`device_id` en BD, JSON y logs → `/health`); y todos los comandos de verificación del monorepo pasan limpios con cero errores y cero warnings:
    - `cargo check --manifest-path backend/Cargo.toml --all-targets`
    - `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings`
    - `cargo test --manifest-path backend/Cargo.toml`
    - `Push-Location mobile; flutter analyze; flutter test; flutter build apk --debug; Pop-Location`
