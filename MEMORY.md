# Memoria del Proyecto Bumpoelec

Este documento almacena el estado persistente, decisiones técnicas y el historial de progreso de **Bumpoelec**.

---

## 1. Estado Actual del Sistema

- **Versión / Stack**: Monorepo en fase de inicialización — Móvil en **Flutter (Dart) + MapLibre Native** (Android / Google Play Store) y Backend en **Rust (`Axum` + `Tokio` + `SQLx` + `h3o`) + PostgreSQL/PostGIS**.
- **Estado de Compilación y Pruebas**: Estructura SDD configurada y adaptada al stack; pendiente inicializar los paquetes `backend/` (Cargo), `mobile/` (Flutter) e `infra/` (PostGIS) en las primeras specs.
- **Entorno Local Detectado**: `node`, `npm`, `npx`, `java`, `git` y `adb` disponibles en PATH; pendiente instalar en la estación de trabajo `rustup` (`rustc`/`cargo`), `Flutter SDK` y `Docker` (o PostgreSQL/PostGIS local).
- **Persistencia / Datos**: PostgreSQL + PostGIS con modelo híbrido de delimitación territorial (Uber H3 Res 8/7 + HDX/OCHA COD-AB Venezuela + sectores OSM Geofabrik + capa referencial OpenInfraMap `power=*`).
- **Servicios / Interfaces**: API REST geoespacial en Rust + App móvil Flutter con mapa vectorial (OpenFreeMap / Protomaps `.pmtiles`), reportes de caída/restablecimiento con TTL automático (12 h por defecto), 1 AdMob App Open Ad al inicio y compra única `remove_ads` (Google Play Billing).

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
| - | *(Sin specs activas aún)* | - | El proyecto está listo para iniciar su primera spec (ej. `001-bootstrap-y-datos-geoespaciales` o `001-dominio-reportes-y-ttl`) con `/sdd` o `@coordinator`. |

---

## 4. Deuda Técnica y Pendientes Inmediatos

1. **Preparar toolchain local**: Instalar `rustup` (`rustc`/`cargo`), `Flutter SDK` (con Android SDK) y `Docker Desktop` (o PostgreSQL + PostGIS local) para poder ejecutar los comandos de compilación y prueba del monorepo.
2. **Primera Spec SDD (`001-*`)**: Definir la spec inicial para el bootstrap del monorepo (`backend/`, `mobile/`, `infra/`) y el pipeline de carga de límites de Venezuela (HDX/OCHA + OSM + OpenInfraMap) junto con el modelo de dominio de reportes y TTL de 12 horas.
3. **Cuenta y cumplimiento Google Play / AdMob**: Verificar país/cuenta bancaria compatible para *payouts* de Google Play Console y configurar IDs de prueba de AdMob y SKU `remove_ads` antes de la fase de monetización.
