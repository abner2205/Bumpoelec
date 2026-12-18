# Plan de Implementación: 001 - Núcleo Backend Geoespacial, Motor de Reportes y Base del Monorepo

**Spec de referencia:** `specs/001-nucleo-backend-geoespacial/spec.md`

---

## 1. Arquitectura y Componentes Afectados

El diseño mantiene separación estricta de capas (Dominio puro sin I/O → Casos de uso → Infraestructura PostgreSQL/PostGIS + caché + worker Tokio → API HTTP Axum) y establece la estructura base verificable del monorepo (`backend/`, `mobile/`, `data-pipeline/`, `infra/`).

### 1.1 Dominio Puro (`backend/src/domain/`) — Cero dependencias de I/O ni BD
- `backend/src/domain/types.rs`: Tipos fuertemente tipados y *newtypes*:
  - `H3IndexRes8(u64)` / `H3IndexRes7(u64)` (wrapper validado sobre `h3o::CellIndex`).
  - `CellStatus`: `SinDatos`, `ConLuz`, `SinLuzProbable`, `SinLuzConfirmado`.
  - `ResolutionOrigin`: `Comunitario`, `TtlAutomatico`.
  - `ReportKind`: `Caida`, `Restablecimiento`.
  - `LocationOrigin`: `Gps`, `Manual`.
  - `FranjaHabitual`: `Manana`, `Tarde`, `Noche`, `Irregular` (con parser que normaliza `mañana` → `manana` y rechaza valores fuera de catálogo).
  - `LocationInput`: enum discriminado (`GpsCoords { lat, lng }`, `ManualCoords { lat, lng }`, `ManualH3(H3IndexRes8)`, `ManualSector(i64)`, `ManualParroquia(i64)`).
  - `MapLevel`: `Estado`, `Municipio`, `Parroquia`, `H3Res7`, `H3Res8`.
  - `BoundingBox`: `{ min_lng, min_lat, max_lng, max_lat }` con cálculo de área en grados² y validación WGS84.
- `backend/src/domain/validation.rs`: Reglas puras de validación (RF-04, RF-13, RF-14):
  - Validación de `device_id` (ASCII imprimible `0x21..=0x7E` o `0x20..=0x7E` sin caracteres de control, longitud `16..=128`).
  - Validación de `hora_declarada` ISO-8601 con zona horaria explícita (`Z` o desplazamiento ±HH:MM); normalización a `now` si se omite o si está adelantada `<= 5 min`; rechazo si adelanto `> 5 min` o antigüedad `>= 12 h`.
  - Validación de `tiempo_estimado_horas`: finito y dentro de `[1.0, 24.0]` (o `None`).
  - Validación de exclusividad de ubicación: cuando `origen == gps`, exige `(lat, lng)` y **rechaza** cualquier campo manual (`h3_index`, `sector_id`, `parroquia_id`); cuando `origen == manual`, exige **exactamente una** referencia válida.
  - Validación de *bounding box*: finitos, `min_lng < max_lng`, `min_lat < max_lat`, rangos `[-180, 180]` / `[-90, 90]`, y topes máximos de área por nivel.
- `backend/src/domain/consensus.rs`: Máquina de estados del modo sensible (RF-06, RF-07, RF-08):
  - Evaluación de ventanas deslizantes de **45 minutos** sobre `hora_recibida_at` (reloj del servidor), contando `device_id_hash` distintos.
  - Reglas de caída: `sin_datos`/`con_luz` + 1 reporte → `sin_luz_probable`; `sin_luz_probable` + `>= 2` dispositivos distintos en ventana deslizante de 45 min dentro del episodio activo → `sin_luz_confirmado`.
  - Reglas de restablecimiento: `sin_datos` + 1 → `con_luz` (`comunitario`); `sin_luz_probable` + 1 estrictamente posterior a `ultimo_corte_recibido_at` → `con_luz` (`comunitario`); `sin_luz_confirmado` + `>= 2` dispositivos distintos en ventana deslizante de 45 min estrictamente posteriores a `ultimo_corte_recibido_at` → `con_luz` (`comunitario`); `con_luz` + 1 → conserva `con_luz` (`comunitario`) y actualiza `ultima_actualizacion_at`.
  - Cálculo de métricas del episodio activo: conteo de reportes del episodio, `franja_predominante` (moda; desempate por más reciente y luego orden alfabético canónico `irregular`, `manana`, `noche`, `tarde`), mediana y conteo de muestras de `tiempo_estimado_horas`.
- `backend/src/domain/ttl.rs`: Motor TTL de 12 horas y reportes retroactivos (RF-09, RF-10):
  - `effective_cell_state(cell, now)`: si `cell.estado` es falla activa y `now >= cell.expiracion_ttl_at`, retorna vista efectiva `con_luz` con `origen_resolucion = ttl_automatico` y métricas de episodio reiniciadas.
  - Cálculo de `expiracion_ttl_at = hora_declarada + 12h` al iniciar episodio; avance solo si `nueva_hora_declarada > ultimo_corte_declarado_at`; no retrocede ante reportes tardíos.
  - Detección de antecedente histórico retroactivo: si la celda efectiva está en `con_luz` con `origen_resolucion == comunitario` y `hora_declarada <= ultimo_restablecimiento_at`, marca `solo_historico = true` sin degradar el estado vigente.
- `backend/src/domain/aggregation.rs`: Derivación territorial (RF-13, RF-15):
  - Severidad máxima: `sin_luz_confirmado > sin_luz_probable > con_luz > sin_datos`.
  - Conteos explícitos (`sin_luz_confirmado`, `sin_luz_probable`, `con_luz`, `celdas_con_datos`) y `porcentaje_afectacion` redondeado a **2 decimales** (`0.0` si `celdas_con_datos == 0`).
- `backend/src/domain/error.rs`: Errores tipados de dominio (`thiserror`) con códigos estables (`VALIDATION_ERROR`, `OUTSIDE_VENEZUELA`, `INVALID_LOCATION_COMBINATION`, `REPORT_COOLDOWN_ACTIVE`, `NOT_FOUND`, etc.).

### 1.2 Casos de Uso y Puertos (`backend/src/application/`)
- `backend/src/application/ports.rs`: Traits asíncronos desacoplados (`Clock`, `DeviceHasher`, `GeoBoundaryResolver`, `ReportRepository`, `MapQueryRepository`, `InfrastructureRepository`, `SectorSearchRepository`, `MapCache`).
- `backend/src/application/report_service.rs`: Orquesta validación, hashing de `device_id`, resolución geográfica a H3 Res 8/7 + jerarquía administrativa (descartando las coordenadas GPS exactas inmediatamente tras resolver `H3IndexRes8`), ejecución atómica de consenso/TTL/cooldown y señalización de invalidación de caché.
- `backend/src/application/map_service.rs`: Consulta de estado por nivel y *bounding box* con caché `moka`, cálculo de `ETag` compacto y aplicación de consistencia inmediata TTL (`ahora >= expiracion_ttl`).
- `backend/src/application/sector_service.rs`: Navegación jerárquica (`Estado → Municipio → Parroquia → Sector`) y búsqueda difusa paginada (cortocircuito `< 2` caracteres a lista vacía sin tocar BD).
- `backend/src/application/ttl_service.rs`: Servicio invocable por el job Tokio para materializar expiraciones vencidas en lotes sin bloquear lecturas.

### 1.3 Persistencia PostgreSQL/PostGIS e Infraestructura (`backend/migrations/`, `backend/src/infrastructure/`)

#### Esquema PostgreSQL/PostGIS (`backend/migrations/0001_initial_schema.sql`)
Extensiones habilitadas al inicio de la migración: `postgis`, `pg_trgm`, `unaccent`. Siguiendo buenas prácticas de PostgreSQL (`BIGINT` para IDs, `TEXT` con `CHECK`, `TIMESTAMPTZ` siempre con zona horaria, FKs indexadas, índices parciales y transacciones cortas):

1. **`estados`**
   - `id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY`
   - `pcode TEXT NOT NULL UNIQUE` (clave oficial HDX/OCHA para idempotencia)
   - `nombre TEXT NOT NULL`, `nombre_normalizado TEXT NOT NULL` (minúsculas sin tildes)
   - `geom GEOMETRY(MultiPolygon, 4326) NOT NULL`
   - `punto_referencia GEOMETRY(Point, 4326) NOT NULL` (`ST_PointOnSurface(geom)`)
   - `h3_res8_ref BIGINT NOT NULL`
   - Índices: `GIST(geom)`, `GIN(nombre_normalizado gin_trgm_ops)`.

2. **`municipios`**
   - `id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY`
   - `pcode TEXT NOT NULL UNIQUE`
   - `estado_id BIGINT NOT NULL REFERENCES estados(id)`
   - `nombre TEXT NOT NULL`, `nombre_normalizado TEXT NOT NULL`
   - `geom GEOMETRY(MultiPolygon, 4326) NOT NULL`
   - `punto_referencia GEOMETRY(Point, 4326) NOT NULL`
   - `h3_res8_ref BIGINT NOT NULL`
   - Índices: `B-tree(estado_id)`, `GIST(geom)`, `GIN(nombre_normalizado gin_trgm_ops)`.

3. **`parroquias`**
   - `id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY`
   - `pcode TEXT NOT NULL UNIQUE`
   - `municipio_id BIGINT NOT NULL REFERENCES municipios(id)`
   - `estado_id BIGINT NOT NULL REFERENCES estados(id)` (desnormalizado para lecturas rápidas sin doble join)
   - `nombre TEXT NOT NULL`, `nombre_normalizado TEXT NOT NULL`
   - `geom GEOMETRY(MultiPolygon, 4326) NOT NULL`
   - `geom_geog GEOGRAPHY(MultiPolygon, 4326) GENERATED ALWAYS AS (geom::geography) STORED` (o índice funcional `GIST((geom::geography))` para `ST_DWithin` costero ultrarrápido de 15 km)
   - `punto_referencia GEOMETRY(Point, 4326) NOT NULL` (`ST_PointOnSurface(geom)`)
   - `h3_res8_ref BIGINT NOT NULL`
   - Índices: `B-tree(municipio_id)`, `B-tree(estado_id)`, `GIST(geom)`, `GIST((geom::geography))`, `GIN(nombre_normalizado gin_trgm_ops)`.

4. **`sectores_osm`**
   - `id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY`
   - `osm_key TEXT NOT NULL UNIQUE` (ej. `node/12345`, `way/67890`, `relation/999`)
   - `nombre TEXT NOT NULL`, `nombre_normalizado TEXT NOT NULL`
   - `tipo_lugar TEXT NOT NULL` (`suburb`, `neighbourhood`, `quarter`)
   - `parroquia_id BIGINT NOT NULL REFERENCES parroquias(id)`
   - `municipio_id BIGINT NOT NULL REFERENCES municipios(id)`
   - `estado_id BIGINT NOT NULL REFERENCES estados(id)`
   - `es_poligono BOOLEAN NOT NULL`
   - `geom GEOMETRY(Geometry, 4326) NOT NULL`
   - `punto_referencia GEOMETRY(Point, 4326) NOT NULL` (`ST_PointOnSurface(geom)` o punto del nodo)
   - `h3_res8_ref BIGINT NOT NULL`
   - Índices: `B-tree(parroquia_id)`, `B-tree(h3_res8_ref)`, `GIST(geom)`, `GIN(nombre_normalizado gin_trgm_ops)`.

5. **`infraestructura_electrica`**
   - `id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY`
   - `osm_key TEXT NOT NULL UNIQUE`
   - `tipo TEXT NOT NULL CHECK (tipo IN ('substation', 'line'))`
   - `nombre TEXT`
   - `voltaje TEXT`
   - `operador TEXT`
   - `geom GEOMETRY(Geometry, 4326) NOT NULL`
   - Índices: `GIST(geom)`, `B-tree(tipo)`.

6. **`celdas_h3_estado`** (estado materializado por celda H3 Res 8; jamás almacena GPS de usuarios)
   - `h3_res8 BIGINT PRIMARY KEY`
   - `h3_res7 BIGINT NOT NULL`
   - `parroquia_id BIGINT NOT NULL REFERENCES parroquias(id)`
   - `municipio_id BIGINT NOT NULL REFERENCES municipios(id)`
   - `estado_id BIGINT NOT NULL REFERENCES estados(id)`
   - `centroide GEOMETRY(Point, 4326) NOT NULL` (centroide del hexágono H3, nunca del usuario)
   - `estado TEXT NOT NULL CHECK (estado IN ('con_luz', 'sin_luz_probable', 'sin_luz_confirmado'))` *(celdas sin registros históricos no existen en la tabla y se representan como `sin_datos`)*
   - `origen_resolucion TEXT CHECK (origen_resolucion IN ('comunitario', 'ttl_automatico'))`
   - `episodio_id BIGINT NOT NULL DEFAULT 0`
   - `ultimo_corte_declarado_at TIMESTAMPTZ`
   - `ultimo_corte_recibido_at TIMESTAMPTZ`
   - `expiracion_ttl_at TIMESTAMPTZ`
   - `ultimo_restablecimiento_at TIMESTAMPTZ`
   - `ultima_actualizacion_at TIMESTAMPTZ NOT NULL`
   - `reportes_episodio_count INT NOT NULL DEFAULT 0`
   - `franja_predominante TEXT CHECK (franja_predominante IN ('manana', 'tarde', 'noche', 'irregular'))`
   - `tiempo_estimado_mediana NUMERIC(4,2)`
   - `tiempo_estimado_muestras INT NOT NULL DEFAULT 0`
   - Índices:
     - `GIST(centroide)` (consultas por *bounding box* de `h3_res8` y `h3_res7`, y `ST_Intersects` con polígonos de `sectores_osm`).
     - `B-tree(h3_res7)`, `B-tree(parroquia_id)`, `B-tree(municipio_id)`, `B-tree(estado_id)`.
     - **Índice parcial TTL**: `CREATE INDEX idx_celdas_h3_ttl_activas ON celdas_h3_estado (expiracion_ttl_at) WHERE estado IN ('sin_luz_probable', 'sin_luz_confirmado');` (acelera el worker Tokio y mantiene el índice pequeño).

7. **`reportes_eventos`** (bitácora de eventos **sin coordenadas GPS exactas** y con `device_id_hash`)
   - `id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY`
   - `h3_res8 BIGINT NOT NULL REFERENCES celdas_h3_estado(h3_res8)`
   - `episodio_id BIGINT NOT NULL`
   - `tipo TEXT NOT NULL CHECK (tipo IN ('caida', 'restablecimiento'))`
   - `origen_ubicacion TEXT NOT NULL CHECK (origen_ubicacion IN ('gps', 'manual'))`
   - `device_id_hash BYTEA NOT NULL` (32 bytes HMAC-SHA256 con sal secreta de servidor)
   - `hora_declarada_at TIMESTAMPTZ NOT NULL`
   - `hora_recibida_at TIMESTAMPTZ NOT NULL`
   - `franja_habitual TEXT CHECK (franja_habitual IN ('manana', 'tarde', 'noche', 'irregular'))`
   - `tiempo_estimado_horas NUMERIC(4,2) CHECK (tiempo_estimado_horas >= 1.0 AND tiempo_estimado_horas <= 24.0)`
   - `solo_historico BOOLEAN NOT NULL DEFAULT FALSE`
   - Índices:
     - Cooldown 30 min (RF-11): `B-tree(h3_res8, device_id_hash, tipo, hora_recibida_at DESC)`.
     - Consenso 45 min y métricas de episodio (RF-06/RF-07/RF-13): `B-tree(h3_res8, episodio_id, tipo, hora_recibida_at DESC) WHERE NOT solo_historico`.

8. **`ingesta_auditoria`**
   - `id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY`
   - `ejecucion_id UUID NOT NULL`
   - `fuente TEXT NOT NULL` (`hdx_estados`, `hdx_municipios`, `hdx_parroquias`, `osm_sectores`, `openinframap`)
   - `clave_origen TEXT NOT NULL`
   - `accion TEXT NOT NULL CHECK (accion IN ('reparada', 'descartada_geometria', 'descartada_sin_nombre', 'descartada_fuera_pais'))`
   - `detalle TEXT`
   - `creado_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`.

#### Concurrencia Atómica por Celda (RF-08)
Dentro de una transacción corta PostgreSQL (`SET LOCAL statement_timeout = '5s'`):
1. Todas las validaciones puras, la conversión `(lat, lng) → H3 Res 8` y el cálculo de `HMAC-SHA256(device_id)` ocurren **antes** de abrir la transacción.
2. Al iniciar la transacción, se ejecuta `SELECT pg_advisory_xact_lock($1)` usando el valor `i64` del índice `h3_res8`. Esto serializa de forma liviana y libre de *deadlocks* (un único lock por transacción) tanto el primer `INSERT` de una celda nueva como las actualizaciones simultáneas en picos de apagón.
3. Se lee el estado actual de `celdas_h3_estado` (`FOR UPDATE` si existe), se verifica el cooldown de 30 min en `reportes_eventos`, se aplica `effective_cell_state(now)` (TTL inmediato), se recuperan los eventos del episodio activo necesarios para la ventana de 45 min y métricas, se evalúa la transición pura en dominio, se inserta el evento en `reportes_eventos` y se realiza `UPSERT` en `celdas_h3_estado`.
4. `COMMIT` libera automáticamente `pg_advisory_xact_lock` en milisegundos.

#### Otros Componentes de Infraestructura (`backend/src/infrastructure/`)
- `db.rs`: Pool `sqlx::PgPool` con `max_connections` configurable, `acquire_timeout`, `idle_timeout` y migrador embebido (`sqlx::migrate!`).
- `crypto.rs`: `HmacDeviceHasher` (HMAC-SHA256 con `DEVICE_HASH_SALT` obligatoria por entorno).
- `geo_resolver.rs`: Resolución de `LocationInput` → `ResolvedCell { h3_res8, h3_res7, parroquia_id, municipio_id, estado_id, centroide }` con contención exacta `ST_Covers` + respaldo costero `ST_DWithin(..., 15000)` determinista.
- `cache.rs`: Caché en memoria `moka::future::Cache` (TTL 5–10 s configurable, tope de entradas acotado) para respuestas de `/map/state` y `/map/infrastructure`, con contador atómico `state_version` (`AtomicU64`) incrementado en cada escritura o expiración TTL para invalidación instantánea y generación de `ETag`.
- `ttl_job.rs`: Tarea en segundo plano `Tokio` (intervalo configurable, default 60 s, cancelable vía `CancellationToken`) que expira lotes (`LIMIT 500`) de celdas vencidas usando el índice parcial `idx_celdas_h3_ttl_activas`, bloqueando por `pg_advisory_xact_lock(h3_res8)` o `FOR UPDATE SKIP LOCKED` para no bloquear escrituras de usuarios.
- `ingestion.rs` y `backend/src/bin/ingest_territories.rs`: Importador idempotente en Rust para GeoJSON normalizados de HDX/OCHA, sectores OSM y OpenInfraMap (`ST_MakeValid`, `ST_PointOnSurface`, cálculo `h3o` Res 8, registro en `ingesta_auditoria`, `ON CONFLICT (...) DO UPDATE`).

### 1.4 API REST (`backend/src/api/`) y Contrato (`backend/openapi.yaml`)
- **Rutas HTTP (`Axum`)**:
  - `GET /health` (RF-17): Verifica servidor + `SELECT 1` con timeout de 2 s; responde `200 OK` `{ "status": "ok", "db": "ok" }` o `503 Service Unavailable`.
  - `POST /api/v1/reports/outage` (RF-03, RF-04, RF-06, RF-08, RF-09, RF-10, RF-11, RF-12, RF-16):
    - Payload compacto: `{ "device_id", "origen", "lat"?, "lng"?, "h3_index"?, "sector_id"?, "parroquia_id"?, "hora_declarada"?, "franja_habitual"?, "tiempo_estimado_horas"? }`.
    - Respuesta `200 OK`: `{ "h3_index", "h3_res7", "estado", "origen_resolucion"?, "solo_historico", "expiracion_ttl"?, "ultima_actualizacion" }` (sin `lat`/`lng` del usuario ni `device_id`).
  - `POST /api/v1/reports/restoration` (RF-04, RF-05, RF-07, RF-08, RF-09, RF-11, RF-12, RF-16):
    - Payload compacto: `{ "device_id", "origen", "lat"?, "lng"?, "h3_index"?, "sector_id"?, "parroquia_id"? }` (hora siempre del servidor).
    - Respuesta `200 OK`: `{ "h3_index", "h3_res7", "estado", "origen_resolucion"?, "ultima_actualizacion" }`.
  - `GET /api/v1/map/state?level=...&bbox=min_lng,min_lat,max_lng,max_lat` (RF-09, RF-13, RF-16):
    - `level`: `estado | municipio | parroquia | h3_res7 | h3_res8`.
    - `bbox`: opcional para `estado|municipio|parroquia` (consulta país completo); obligatorio y con límite de área para `h3_res7|h3_res8`.
    - Omite celdas `sin_datos` en `h3_res7` y `h3_res8`.
    - Incluye cabeceras `ETag`, `Cache-Control: public, max-age=5` y soporta `If-None-Match` → `304 Not Modified`.
    - Compresión `gzip`/`br` vía `tower-http::compression::CompressionLayer`.
  - `GET /api/v1/map/infrastructure?bbox=min_lng,min_lat,max_lng,max_lat` (RF-14, RF-16):
    - Desacoplado del estado eléctrico; devuelve lista compacta de `substation` y `line` (geometría GeoJSON simplificada/compacta) que intersectan `bbox`, o lista vacía fuera de Venezuela. Soporta `ETag` / `304`.
  - `GET /api/v1/territories/estados`
  - `GET /api/v1/territories/estados/{estado_id}/municipios`
  - `GET /api/v1/territories/municipios/{municipio_id}/parroquias`
  - `GET /api/v1/territories/parroquias/{parroquia_id}/sectores`
  - `GET /api/v1/sectors/search?q=...&page=1&limit=20` (RF-15): paginado (`limit` acotado a `1..=50`), devuelve lista vacía sin consultar BD si `q.trim().chars().count() < 2`; incluye `centroide` referencial, `h3_index`, jerarquía y estado eléctrico derivado (por `h3_res8_ref` para nodos o agregación de `celdas_h3_estado` que intersectan `geom` para polígonos).
- **Rate Limiting (`backend/src/api/rate_limit.rs`)**:
  - Aplicado únicamente sobre rutas de escritura (`/api/v1/reports/*`), preservando siempre la disponibilidad de lecturas del mapa (RF-12).
  - Dos niveles en memoria (`moka` con contadores por ventana fija/deslizante):
    1. **Por `device_id_hash`** (estricto, configurable; default: `10` reportes cada `900 s`).
    2. **Por IP cliente** (holgado para CGNAT de Digitel/Movistar/Movilnet, configurable; default: `300` escrituras cada `60 s`, con extracción segura de `X-Forwarded-For` solo si `TRUST_PROXY=true`).
  - Exceso responde `429 Too Many Requests` + cabecera `Retry-After: <seg>` + JSON `{ "error": { "code": "RATE_LIMIT_EXCEEDED", "retryable": true, "retry_after_seconds": N, "message": "..." } }`.
  - Cooldown de dominio (RF-11, mismo dispositivo + mismo tipo + misma celda en `< 30 min`) responde `409 Conflict` sin `Retry-After` automático + JSON `{ "error": { "code": "REPORT_COOLDOWN_ACTIVE", "retryable": false, "cooldown_remaining_seconds": N, "message": "..." } }`.
- **Privacidad en Logs (`backend/src/api/privacy_layer.rs`)**:
  - `TraceLayer` personalizado que registra únicamente método, ruta normalizada, código HTTP, latencia y `request_id`; **jamás** registra cuerpo de solicitudes, parámetros `lat`/`lng` ni `device_id` crudos.

### 1.5 Pipeline de Datos, Infraestructura y Base Móvil
- **`data-pipeline/`**:
  - `data-pipeline/README.md`: Procedimiento reproducible paso a paso para obtener los datasets reales (HDX/OCHA COD-AB Venezuela, Geofabrik OSM y OpenInfraMap) y ejecutar `cargo run --manifest-path backend/Cargo.toml --bin ingest_territories -- --input-dir ...`.
  - `data-pipeline/fixtures/`: Conjunto local controlado en GeoJSON (estados, municipios, parroquias continentales + costera + insular tipo Dependencias Federales, sectores OSM nodo y polígono, casos con geometría auto-intersectada reparable, geometría irrecuperable y entidad OSM sin nombre, más subestaciones y líneas de transmisión de prueba) para ejecutar ingesta y tests sin acceso a internet.
- **`infra/`**:
  - `infra/docker-compose.yml`: PostgreSQL 16 + PostGIS 3.4 (`postgis/postgis:16-3.4-alpine`), puertos/volumen persistente y `healthcheck` (`pg_isready`).
  - `infra/Dockerfile`: Build multi-stage (`rust:1.83-slim` → `debian:bookworm-slim` con usuario no root).
  - `infra/.env.example`: Variables de entorno documentadas sin secretos reales.
- **`mobile/`** (solo base estructural verificable en Spec 001, RF-01):
  - Proyecto Flutter mínimo (`mobile/pubspec.yaml`, `mobile/analysis_options.yaml` con reglas estrictas, `mobile/lib/main.dart`, carpetas base `lib/core/`, `lib/features/map/`, `lib/features/reports/`, `lib/features/sectors/`, proyecto Android en `mobile/android/` y prueba base `mobile/test/widget_test.dart`). Sin pantallas de negocio aún.

---

## 2. Decisiones Técnicas y Alternativas Descartadas

| # | Decisión Adoptada | Parámetros Concretos | Alternativa Descartada y Justificación |
| :--- | :--- | :--- | :--- |
| 1 | **Tolerancia costera/insular para asignación administrativa H3 Res 8** | 1) `ST_Covers(parroquias.geom, centroide_h3)` exacto; 2) Respaldo determinista `ST_DWithin(parroquias.geom::geography, centroide_h3::geography, 15000)` (**15 km**, configurable por `COASTAL_TOLERANCE_METERS=15000`), ordenado por `ST_Distance ASC, pcode ASC`. Fuera de ese margen se rechaza como `OUTSIDE_VENEZUELA`. | Descartado un *bounding box* rectangular (aceptaría zonas de Colombia, Brasil y Guyana) y descartada contención estricta sin margen costero (rechazaría celdas H3 legítimas en costas, golfos y Dependencias Federales / Los Roques cuyo centroide cae sobre agua cercana). |
| 2 | **Límites máximos de área de *bounding box*** | En grados² (1°² ≈ 12.150 km² en latitud ~8°N): `h3_res8 <= 0.5°²` (~6.000 km², cubre Caracas/Valencia/Maracaibo completos); `h3_res7 <= 12.0°²` (~145.000 km², cubre estados/regiones); `infrastructure <= 4.0°²` (~48.600 km²); `estado`/`municipio`/`parroquia` **sin límite de área** (`bbox` opcional). Todos configurables por entorno. | Descartado permitir `h3_res8` sin límite (riesgo de payloads multi-megabyte y saturación de CPU/red en apagones masivos) y descartado exigir `bbox` pequeño en niveles administrativos (impediría renderizar el mapa nacional al abrir la app). |
| 3 | **Precisión decimal de `porcentaje_afectacion`** | Redondeo determinista a **2 decimales** (`((afectadas / celdas_con_datos) * 10000.0).round() / 100.0`, y `0.0` cuando `celdas_con_datos == 0`). | Descartados flotantes crudos IEEE-754 (`33.333333333333336`, inflan el JSON) y enteros truncados (ocultan afectaciones incipientes `< 1%` en estados grandes). |
| 4 | **Rechazo explícito de campos de ubicación adicionales cuando `origen == gps`** | Si `origen == "gps"`, exige `lat` y `lng` y **rechaza** (`400 Bad Request`, `INVALID_LOCATION_COMBINATION`) la presencia de `h3_index`, `sector_id` o `parroquia_id`. Si `origen == "manual"`, exige exactamente una referencia entre `(lat, lng)`, `h3_index`, `sector_id` o `parroquia_id`. | Descartado ignorar silenciosamente campos sobrantes porque oculta errores del cliente móvil y genera ambigüedad sobre qué ubicación prevalece. |
| 5 | **Diferenciación de errores anti-spam (`REPORT_COOLDOWN_ACTIVE` vs `RATE_LIMIT_EXCEEDED`)** | `REPORT_COOLDOWN_ACTIVE` → HTTP `409 Conflict` (`retryable: false`, `cooldown_remaining_seconds`, sin `Retry-After`). `RATE_LIMIT_EXCEEDED` → HTTP `429 Too Many Requests` (`retryable: true`, cabecera `Retry-After` + `retry_after_seconds`), con cuota IP holgada para CGNAT venezolano (default `300 req/min/IP`) y cuota estricta por `device_id_hash` (`10 req/15min`). | Descartado devolver `429` indiferenciado para ambos casos, porque la futura cola offline del cliente móvil reintentaría automáticamente reportes en cooldown de 30 min consumiendo batería y datos innecesariamente. |
| 6 | **Bloqueo atómico por celda H3 Res 8 con `pg_advisory_xact_lock(h3_res8)`** | Transacción corta (`statement_timeout = 5s`) iniciada con `pg_advisory_xact_lock(h3_res8)` (clave `i64` nativa del hexágono H3), precedida de toda validación y hashing fuera de BD. | Descartado aislamiento `SERIALIZABLE` (provoca oleadas de errores de serialización durante apagones masivos) y descartado depender únicamente de `SELECT ... FOR UPDATE` (no evita carreras en el primer `INSERT` concurrente de una celda nueva). |
| 7 | **Evaluación dual del TTL (consistencia inmediata + worker Tokio)** | Toda lectura y escritura aplica `effective_cell_state(cell, now)` en memoria/SQL antes de responder o transicionar; un worker Tokio cada 60 s materializa lotes (`LIMIT 500`) usando el índice parcial `idx_celdas_h3_ttl_activas`. | Descartado depender solo de un cron/job periódico (dejaría ventanas donde celdas vencidas se mostrarían sin luz o reactivarían episodios cerrados). |
| 8 | **Ingesta territorial implementada en Rust + fixtures locales** | Binario `ingest_territories` en Rust que reutiliza `sqlx` + `h3o` + funciones PostGIS (`ST_MakeValid`, `ST_PointOnSurface`) sobre archivos GeoJSON normalizados, con fixtures controlados en `data-pipeline/fixtures/`. | Descartado introducir un stack adicional de Python + GDAL/Fiona en Windows para el MVP, reduciendo fricción de entorno local y manteniendo una única toolchain para el backend y la ingesta. |
| 9 | **Privacidad y caché condicional en baja conectividad** | `device_id` hasheado con `HMAC-SHA256(DEVICE_HASH_SALT, device_id)` en `BYTEA`; cero columnas de lat/lng de usuario en BD; middleware sanitizado de logs; caché `moka` de 5 s + `ETag` basado en versión de estado + compresión HTTP. | Descartado guardar coordenadas de reportes "solo para auditoría interna" (viola privacidad por diseño RF-16) y descartado servir GeoJSON completos sin `ETag` ni omisión de `sin_datos` (excesivo consumo de datos bajo 3G/4G degradado). |

---

## 3. Estrategia de Pruebas

> **Prerrequisito de entorno local**: Para ejecutar la verificación completa se requiere `rustup` (`rustc`/`cargo`), `Flutter SDK` (con Android SDK para `flutter build apk --debug`) y `Docker` (`docker compose -f infra/docker-compose.yml up -d`) o una instancia local de PostgreSQL 16 + PostGIS 3.4 configurada vía `TEST_DATABASE_URL`. Las pruebas unitarias de dominio y las pruebas HTTP con repositorios simulados se ejecutan sin necesidad de Docker ni base de datos.

### 3.1 Pruebas Unitarias Puras de Dominio (`cargo test --manifest-path backend/Cargo.toml --lib`)
Ejecución instantánea sin BD ni red:
- **Validaciones (RF-04, RF-13, RF-14)**: `device_id` (longitudes 15, 16, 128, 129, no-ASCII), `hora_declarada` sin TZ vs `Z`/`-04:00`, adelanto `+4m59s` normalizado a `now` vs `+5m01s` rechazado, antigüedad `11h59m` aceptada vs `12h00m` rechazada, `tiempo_estimado_horas` (`0.99`, `1.0`, `4.5`, `24.0`, `24.01`, `NaN`, `Infinity`), `franja_habitual` (`mañana` → `manana`, valores inválidos), exclusividad `gps` + campo extra rechazado, `manual` con 0 o 2 referencias rechazado, *bounding box* invertido/fuera de WGS84/área excesiva.
- **Consenso modo sensible (RF-06, RF-07)**: primer reporte → `sin_luz_probable`; 2 reportes mismo dispositivo en 45 min → permanece `sin_luz_probable`; 2 dispositivos distintos en 44 min → `sin_luz_confirmado`; 2 dispositivos distintos separados por 46 min → permanece `sin_luz_probable`; restablecimiento con 1 dispositivo desde `sin_datos` y `sin_luz_probable` → `con_luz` (`comunitario`); restablecimiento desde `sin_luz_confirmado` requiere 2 dispositivos distintos en 45 min **estrictamente posteriores** al último corte; restablecimiento en `con_luz` actualiza marca de verificación.
- **TTL de 12 horas y retroactivos (RF-09, RF-10)**: cálculo inicial con hora pasada (`hora_declarada + 12h`), reinicio hacia adelante con reporte más reciente, no acortamiento con reporte tardío, expiración inmediata cuando `ahora >= expiracion_ttl` (lectura retorna `con_luz`/`ttl_automatico`; escritura abre nuevo episodio en `sin_luz_probable`), y reporte retroactivo con `hora_declarada <= timestamp_restablecimiento` registrado como `solo_historico` sin degradar `con_luz`.
- **Métricas y agregaciones (RF-13)**: mediana par/impar de `tiempo_estimado_horas`, moda y desempate determinista de `franja_habitual` (más reciente → `irregular`, `manana`, `noche`, `tarde`), severidad máxima y `porcentaje_afectacion` a 2 decimales (incluyendo división por cero → `0.0`).

### 3.2 Pruebas de Integración PostgreSQL/PostGIS y Contrato HTTP (`backend/tests/`)
Ejecutadas con `cargo test --manifest-path backend/Cargo.toml` contra PostGIS local (`infra/docker-compose.yml`) usando `data-pipeline/fixtures/` (cero internet):
- **`ingestion_test.rs` (RF-02)**: Importa fixtures territoriales 2 veces seguidas verificando idempotencia exacta (0 duplicados), reparación con `ST_MakeValid`, auditoría en `ingesta_auditoria` de geometrías irrecuperables y entidades OSM sin nombre, y cálculo correcto de `punto_referencia` + `h3_res8_ref`.
- **`concurrency_and_geo_test.rs` (RF-03, RF-04, RF-08, RF-11)**:
  - Coordenadas continentales, costeras (<15 km), insulares y fuera de Venezuela (Colombia, Brasil, Guyana, mar abierto >15 km).
  - Resolución determinista por `sector_id`, `parroquia_id`, `h3_index` y `(lat, lng)`.
  - 20 reportes concurrentes (`tokio::join!`) sobre la misma celda H3 Res 8 verificando serialización sin errores, sin duplicación de celda y conteos exactos.
- **`api_contract_test.rs` (RF-05, RF-09, RF-10, RF-11, RF-12, RF-13, RF-14, RF-15, RF-16, RF-17)**:
  - Flujo completo HTTP vía `tower::ServiceExt::oneshot` sobre el router real `Axum`: `/health`, `/api/v1/reports/outage`, `/api/v1/reports/restoration`, `/api/v1/map/state` (5 niveles, `ETag` → `304`, omisión de `sin_datos` en H3, expiración inmediata sin correr worker), `/api/v1/map/infrastructure` (aislamiento de fallos, bbox parcial fuera de Venezuela), `/api/v1/territories/*` y `/api/v1/sectors/search` (tildes, typos, `< 2` chars lista vacía, estado por nodo y por polígono).
  - Verificación explícita de `409 REPORT_COOLDOWN_ACTIVE` vs `429 RATE_LIMIT_EXCEEDED` + `Retry-After` y simulación de múltiples dispositivos compartiendo una misma IP CGNAT sin bloqueo falso.
  - Auditoría de privacidad (RF-16): captura de trazas/logs de prueba y consulta directa de columnas de BD + respuestas JSON confirmando ausencia total de `(lat, lng)` de usuario y `device_id` crudo.

### 3.3 Verificación Base Móvil (`mobile/`)
Ejecutada en Windows PowerShell:
```powershell
Push-Location mobile; flutter analyze; flutter test; flutter build apk --debug; Pop-Location
```

---

## 4. Matriz de Cobertura de RF

| RF | Descripción Resumida | Componentes / Capas | Métodos / Endpoints Clave | Pruebas Verificables |
| :--- | :--- | :--- | :--- | :--- |
| **RF-01** | Base estructural verificable del monorepo | `backend/`, `mobile/`, `data-pipeline/`, `infra/`, `backend/openapi.yaml` | Estructura Cargo/Flutter/Docker + contrato OpenAPI | `cargo check/clippy/test`, `flutter analyze/test/build apk --debug` |
| **RF-02** | Ingesta territorial idempotente de Venezuela con saneamiento y fixtures | `backend/migrations/`, `backend/src/infrastructure/ingestion.rs`, `backend/src/bin/ingest_territories.rs`, `data-pipeline/fixtures/` | `ingest_territories`, `ST_MakeValid`, `ST_PointOnSurface`, tabla `ingesta_auditoria` | `backend/tests/ingestion_test.rs` (doble ejecución idempotente, reparaciones y descartes) |
| **RF-03** | Registro de reporte de caída (`gps`/`manual`, H3 Res 8/7, pertenencia administrativa, franja y tiempo estimado) | `domain/types.rs`, `infrastructure/geo_resolver.rs`, `application/report_service.rs`, `api/reports.rs` | `POST /api/v1/reports/outage`, `GeoBoundaryResolver::resolve` (`ST_Covers` + `ST_DWithin` 15 km) | Tests unitarios `domain::validation` + `concurrency_and_geo_test.rs` + `api_contract_test.rs` |
| **RF-04** | Validación geográfica, temporal y de dominio (incl. normalización <=5 min y rechazo de campos extra en `gps`) | `domain/validation.rs`, `infrastructure/geo_resolver.rs`, `api/error.rs` | `validate_outage_input`, `validate_restoration_input`, `validate_location_exclusivity` | Suite unitaria exhaustiva en `domain::validation::tests` + tests HTTP 400 en `api_contract_test.rs` |
| **RF-05** | Registro de reporte de restablecimiento (hora siempre del servidor) | `domain/consensus.rs`, `application/report_service.rs`, `api/reports.rs` | `POST /api/v1/reports/restoration`, `ReportService::submit_restoration` | Tests unitarios `domain::consensus` + `api_contract_test.rs` |
| **RF-06** | Estado inicial `sin_datos` y escalamiento en modo sensible (1 → probable, 2 distintos en 45 min → confirmado) | `domain/consensus.rs`, `infrastructure/report_repo.rs` | `apply_outage_event`, ventana deslizante 45 min sobre `hora_recibida_at` | Suite unitaria `domain::consensus::tests` (mismo vs distinto dispositivo, bordes 44/45/46 min) |
| **RF-07** | Transición a restablecimiento comunitario (1 en `sin_datos`/`probable`, 2 distintos en 45 min post-último corte en `confirmado`) | `domain/consensus.rs`, `infrastructure/report_repo.rs` | `apply_restoration_event` | Suite unitaria `domain::consensus::tests` + `api_contract_test.rs` |
| **RF-08** | Atomicidad y consistencia ante reportes concurrentes o contradictorios | `infrastructure/report_repo.rs`, `domain/consensus.rs` | Transacción corta con `pg_advisory_xact_lock(h3_res8)` + ordenamiento por `hora_recibida_at` | `concurrency_and_geo_test.rs` (20 tareas concurrentes sobre misma celda) |
| **RF-09** | Auto-restablecimiento TTL 12 h con consistencia inmediata on-read/on-write + worker Tokio | `domain/ttl.rs`, `infrastructure/ttl_job.rs`, `infrastructure/map_repo.rs`, `infrastructure/report_repo.rs` | `effective_cell_state(cell, now)`, `TtlExpirationWorker::run_batch` | Tests unitarios `domain::ttl::tests` + tests de expiración inmediata sin worker y con worker en `api_contract_test.rs` |
| **RF-10** | Cálculo, reinicio de TTL hacia adelante y manejo de reportes retroactivos post-restablecimiento | `domain/ttl.rs`, `domain/consensus.rs`, `infrastructure/report_repo.rs` | `compute_next_ttl`, `is_historical_retroactive_outage` (`solo_historico = true`) | Suite unitaria `domain::ttl::tests` + `api_contract_test.rs` |
| **RF-11** | Cooldown 30 min por dispositivo/celda/tipo (`REPORT_COOLDOWN_ACTIVE`) | `infrastructure/report_repo.rs`, `api/error.rs` | Verificación en índice `(h3_res8, device_id_hash, tipo, hora_recibida_at DESC)` → HTTP `409` | `concurrency_and_geo_test.rs` + `api_contract_test.rs` (mismo tipo bloqueado, tipo distinto permitido) |
| **RF-12** | Protección global contra inundación tolerante a CGNAT (`RATE_LIMIT_EXCEEDED` + `Retry-After`) | `api/rate_limit.rs`, `api/error.rs` | `RateLimiterLayer` (cuota estricta por `device_id_hash` + holgada por IP, solo escrituras) → HTTP `429` | `api_contract_test.rs` (simulación CGNAT multi-dispositivo misma IP, exceso dispositivo, lecturas sin bloqueo) |
| **RF-13** | Consulta agregada del mapa por nivel y *bounding box* con métricas, severidad máxima y porcentaje | `domain/aggregation.rs`, `infrastructure/map_repo.rs`, `infrastructure/cache.rs`, `application/map_service.rs`, `api/map.rs` | `GET /api/v1/map/state` (5 niveles, omisión `sin_datos` en H3, `ETag`/`304`, validación bbox/área) | Tests unitarios `domain::aggregation::tests` + `api_contract_test.rs` |
| **RF-14** | Capa referencial OpenInfraMap desacoplada por *bounding box* | `infrastructure/infra_repo.rs`, `api/infrastructure.rs` | `GET /api/v1/map/infrastructure` (bbox parcial válido, límite 4.0°², aislamiento de fallos) | `api_contract_test.rs` (rectángulo parcial, fuera de Venezuela → vacío, bbox inválido/excesivo → 400) |
| **RF-15** | Búsqueda jerárquica y difusa (`pg_trgm` + `unaccent`) con estado eléctrico derivado | `infrastructure/sector_repo.rs`, `application/sector_service.rs`, `api/sectors.rs` | `GET /api/v1/territories/...`, `GET /api/v1/sectors/search` (lista vacía `<2` chars, estado nodo/polígono) | `api_contract_test.rs` (tildes, errores tipográficos, paginación, `<2` chars, nodo vs polígono) |
| **RF-16** | Privacidad por diseño (cero GPS en BD/caché/logs, `device_id` hasheado) y eficiencia (`ETag`, compresión) | `infrastructure/crypto.rs`, `api/privacy_layer.rs`, `infrastructure/cache.rs`, esquema BD | `HmacDeviceHasher`, `PrivacyTraceLayer`, `ETag`/`If-None-Match`, compresión `tower-http` | Test de auditoría de privacidad (BD + logs capturados + JSON) y `304 Not Modified` en `api_contract_test.rs` y `integration_e2e.rs` |
| **RF-17** | Verificación de salud operativa del servicio y PostGIS | `infrastructure/db.rs`, `api/health.rs` | `GET /health` (`SELECT 1` con timeout) | `api_contract_test.rs` (`200 OK` saludable, `503` si falla BD) |
