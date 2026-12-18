# Memoria del Proyecto Bumpoelec

Este documento almacena el estado persistente, decisiones técnicas y el historial de progreso de **Bumpoelec**.

---

## 1. Estado Actual del Sistema

- **Versión / Stack**: Monorepo operativo — Backend en **Rust (`Axum` + `Tokio` + `SQLx` + `h3o` + `moka`) + PostgreSQL/PostGIS** y base estructural móvil en **Flutter (Dart) + MapLibre Native** (Android / Google Play Store).
- **Estado de Compilación y Pruebas**: Spec `001-nucleo-backend-geoespacial` **Completada** (`T1` a `T10`, `VEREDICTO: APROBADO` por el Reviewer — 17/17 RF conformes). Backend (`cargo fmt --check`, `cargo check --all-targets`, `cargo clippy --all-targets -- -D warnings`, `cargo test`: **111/111** en verde), base móvil (`flutter analyze`, `flutter test` **1/1**, `flutter build apk --debug`) e imagen multi-stage (`docker build -f infra/Dockerfile`) verificados con cero warnings.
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

---

## 4. Deuda Técnica y Pendientes Inmediatos

1. **Pull Request y fusión de Spec `001`**: Revisar y fusionar el PR de `feat/001-nucleo-backend-geoespacial` hacia `main` con el equipo.
2. **Ingesta de datasets productivos reales**: Descargar y cargar los datasets completos de Venezuela (HDX/OCHA COD-AB 25 Estados / 336 Municipios / 1.135 Parroquias, Geofabrik OSM sectores y OpenInfraMap `power=*`) usando `data-pipeline/README.md` y `ingest_territories`.
3. **Specs Móviles y Monetización (`002+`)**: Implementar mapa vectorial `MapLibre`, flujo de reportes + cola offline, búsqueda jerárquica/difusa en Flutter, AdMob App Open Ad único al inicio y compra `remove_ads` de Google Play Billing (verificando país/cuenta bancaria compatible para *payouts* de Google Play Console).
