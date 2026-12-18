# Reglas y Guía del Proyecto Bumpoelec

Repositorio de **Bumpoelec**, aplicación móvil de monitoreo y reporte comunitario de fallas eléctricas en Venezuela, desarrollada como monorepo con **Flutter + MapLibre** (app móvil para Google Play Store) y **Rust (`Axum` + `Tokio` + `SQLx` + `h3o`) + PostgreSQL/PostGIS** (backend geoespacial de alto rendimiento).

---

## 1. Estructura del Repositorio

- `backend/`: API REST y motor geoespacial en Rust.
  - `backend/src/domain/`: Entidades, estados de celdas/sectores, reglas de consenso y TTL de auto-restablecimiento (sin dependencias de I/O).
  - `backend/src/application/`: Casos de uso y servicios de dominio.
  - `backend/src/infrastructure/`: Repositorios PostgreSQL/PostGIS (`SQLx`), caché en memoria (`moka`), jobs de expiración TTL y validación de compras de Google Play.
  - `backend/src/api/`: Rutas HTTP `Axum`, validación de payloads, *rate limiting* y serialización compacta.
  - `backend/migrations/`: Migraciones SQL verificables (PostGIS, límites administrativos, índices H3, reportes).
  - `backend/tests/`: Pruebas de integración y contrato en Rust.
- `mobile/`: Aplicación móvil en Flutter (Dart) enfocada inicialmente en Android / Google Play Store.
  - `mobile/lib/core/`: Configuración, cliente HTTP tolerante a baja conectividad, cola local offline, geolocalización y monetización (AdMob App Open Ad + Google Play Billing).
  - `mobile/lib/features/map/`: Mapa vectorial `MapLibre` (OpenFreeMap / Protomaps `.pmtiles`), capas de hexágonos H3, parroquias e infraestructura OpenInfraMap.
  - `mobile/lib/features/reports/`: Flujo de reporte de caída (hora actual/específica, franja habitual, tiempo estimado) y restablecimiento.
  - `mobile/lib/features/sectors/`: Búsqueda jerárquica de Estados, Municipios, Parroquias y urbanizaciones/sectores OSM.
  - `mobile/test/`: Pruebas unitarias y de widgets en Flutter/Dart.
- `data-pipeline/`: Scripts y documentación reproducible para ingerir datasets geoespaciales de Venezuela (HDX/OCHA COD-AB, Geofabrik OSM sectores e infraestructura `power=*` de OpenInfraMap, generación de `.pmtiles`).
- `infra/`: `docker-compose.yml` (PostgreSQL + PostGIS local), Dockerfile multi-stage para el backend Rust y scripts de despliegue.
- `docs/`: Documentación técnica y `docs/constitution.md`.
- `specs/`: Especificaciones SDD (`specs/NNN-nombre/spec.md`, `plan.md`, `tasks.md`).
- `.agents/`:
  - `agents/`: Definición de subagentes especializados (`coordinator.md`, `planner.md`, `implementer.md`, `reviewer.md`).
  - `skills/`: Habilidades y procedimientos (`sdd`, `feature`, `find-skills` y skills del stack).
  - `commands/`: Comandos ejecutables o flujos rápidos.
- `MEMORY.md`: Registro vivo de contexto, decisiones de arquitectura y estado del proyecto.

---

## 2. Comandos de Terminal (Windows PowerShell)

> Ejecutar según el módulo modificado (`backend/`, `mobile/` o ambos).

- **Backend Rust — Compilar y analizar (cero warnings)**:
  ```powershell
  cargo check --manifest-path backend/Cargo.toml --all-targets
  cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings
  ```
- **Backend Rust — Ejecutar Pruebas**:
  ```powershell
  cargo test --manifest-path backend/Cargo.toml
  ```
- **Backend Rust — Ejecutar Servidor**:
  ```powershell
  cargo run --manifest-path backend/Cargo.toml
  ```
- **Móvil Flutter — Analizar y compilar**:
  ```powershell
  Push-Location mobile; flutter analyze; flutter build apk --debug; Pop-Location
  ```
- **Móvil Flutter — Ejecutar Pruebas**:
  ```powershell
  Push-Location mobile; flutter test; Pop-Location
  ```
- **Móvil Flutter — Ejecutar Aplicación**:
  ```powershell
  Push-Location mobile; flutter run; Pop-Location
  ```
- **Infraestructura Local (PostgreSQL + PostGIS)**:
  ```powershell
  docker compose -f infra/docker-compose.yml up -d
  ```
- **Flujo de Ramas y Sincronización con GitHub (Equipo de 3 personas)**:
  - **No hacer `push` directo a `main`**: crear una rama desde `main` actualizado por cada spec (`feat/NNN-nombre`) o ajuste rápido (`fix/descripcion`).
  ```powershell
  git checkout main; git pull origin main
  git checkout -b feat/NNN-nombre
  git add .
  git commit -m "tipo(alcance): descripción concisa"
  git push -u origin feat/NNN-nombre
  ```
  - Abrir un **Pull Request hacia `main`** en GitHub y fusionar tras revisión del equipo.

---

## 3. Convenciones de Desarrollo

1. **Lenguaje y Estilo**:
   - **Rust**: Tipado estricto, manejo explícito de errores (`thiserror` / `anyhow`), prohibido `.unwrap()`/`.expect()` en código de producción, `cargo fmt` y `cargo clippy -- -D warnings` limpios; nombres en `snake_case` para funciones/módulos y `PascalCase` para tipos/traits.
   - **Flutter / Dart**: Null-safety estricto, reglas de análisis activas (`flutter analyze` sin warnings), `camelCase` para miembros/variables, `PascalCase` para clases/widgets y `snake_case` para nombres de archivos.
2. **Arquitectura y Capas**:
   - Mantener desacoplada la lógica de dominio (cálculo de estado por hexágono H3, consenso anti-spam, expiración TTL de 12 h) de la capa HTTP (`Axum`), la base de datos (`SQLx`) y la interfaz móvil (`Flutter`).
   - Toda operación de E/S, red, disco o GPS debe ejecutarse de forma asíncrona (`async`/`await` en `Tokio` y `Future`/`Stream` en Dart) sin bloquear el hilo principal ni el renderizado del mapa.
   - Diseñar payloads y consultas pensando en **baja conectividad móvil** (redes degradadas durante apagones en Venezuela): respuestas compactas, caché local y reintentos/cola offline para reportes.
3. **Geoespacial, Privacidad y Persistencia**:
   - **Delimitación híbrida de sectores**: Indexar reportes en celdas **Uber H3** (`Res 8` ≈ 0,73 km² para sector y `Res 7` ≈ 5,16 km² para zona), vinculadas a polígonos oficiales de **HDX/OCHA Venezuela** (25 Estados, 336 Municipios, 1.135 Parroquias), catálogo de sectores **OSM** y capa referencial de **OpenInfraMap** (`power=substation`, `power=line`).
   - **Privacidad**: Nunca exponer coordenadas GPS exactas de usuarios en endpoints públicos ni en el mapa; publicar únicamente estados agregados por celda H3 / parroquia / sector.
   - **Persistencia**: Transacciones atómicas en PostgreSQL/PostGIS, migraciones versionadas en `backend/migrations/`, y jamás subir secretos, llaves de firma (`.jks`), archivos `.env` ni credenciales de AdMob/Play Store al repositorio.
4. **Monetización y Políticas de Google Play**:
   - Mostrar **únicamente un anuncio al iniciar la aplicación** (**AdMob App Open Ad** en arranque en frío, sin encadenar con intersticiales).
   - Compra única no consumible (`remove_ads`) vía **Google Play Billing** que desactiva de inmediato la carga y exhibición de anuncios.

---

## 4. Flujo de Trabajo Multiagente (SDD)

El desarrollo de nuevas funcionalidades complejas sigue estrictamente el ciclo SDD:
1. **Coordinator**: Orquesta el flujo, selecciona el perfil de modelo por tarea y actúa como interlocutor con el usuario.
2. **Planner**: Redacta `spec.md` (formato EARS) y, tras aprobación, `plan.md` y `tasks.md`.
3. **Reviewer**: Valida la spec como QA en fase de clarificación; valida la implementación RF por RF al finalizar.
4. **Implementer**: Implementa una sola tarea a la vez bajo enfoque guiado por pruebas, garantizando compilación y tests en verde antes de marcarla como completada.
5. **Cierre, Rama y Pull Request en GitHub**: Con el `VEREDICTO: APROBADO` del Reviewer y la confirmación del usuario, el Coordinator actualiza `MEMORY.md`, genera el commit semántico en la rama de la spec (`feat/NNN-nombre`), publica con `git push -u origin feat/NNN-nombre` y deja listo el Pull Request hacia `main`.
