# Pipeline de Datos Geoespaciales de Venezuela (`data-pipeline/`)

Este directorio centraliza las fuentes reproducibles, convenciones de normalización y conjuntos de datos locales controlados (*fixtures*) para poblar el catálogo territorial, los sectores urbanos y la capa referencial de infraestructura eléctrica de **Bumpoelec** en PostgreSQL/PostGIS.

---

## 1. Fuentes Oficiales y Abiertas

1. **Límites Político-Territoriales Oficiales — HDX / UN OCHA COD-AB Venezuela**
   - Cobertura oficial: **25 Estados**, **336 Municipios** y **1.135 Parroquias**.
   - Clave idempotente: `pcode` (`ADM1_PCODE`, `ADM2_PCODE`, `ADM3_PCODE`).
   - Archivos normalizados esperados:
     - `estados.geojson`
     - `municipios.geojson`
     - `parroquias.geojson`

2. **Sectores y Urbanizaciones — OpenStreetMap (Geofabrik Venezuela)**
   - Extracto de entidades con etiqueta `place=suburb|neighbourhood|quarter` (nodos y polígonos con `name` válido).
   - Clave idempotente: `osm_key` (ej. `node/12345`, `way/67890`, `relation/999`).
   - Archivo normalizado esperado:
     - `sectores_osm.geojson`

3. **Infraestructura Eléctrica Referencial — OpenInfraMap / OSM**
   - Extracto de alta tensión con etiquetas `power=substation` y `power=line` dentro de Venezuela (atributos opcionales: `name`, `voltage`, `operator`).
   - Clave idempotente: `osm_key`.
   - Archivo normalizado esperado:
     - `infraestructura_electrica.geojson`

---

## 2. Saneamiento y Reglas de Ingesta

- Todas las geometrías se reproyectan/normalizan a **WGS84 (`EPSG:4326`)**.
- Geometrías topológicamente inválidas se reparan automáticamente mediante `ST_MakeValid` registrando la acción `reparada` en `ingesta_auditoria`.
- Geometrías irrecuperables y entidades OSM sin nombre válido (`name`) se descartan con registro explícito en `ingesta_auditoria` sin abortar el resto del proceso.
- Para cada polígono/nodo válido se calcula `punto_referencia` (`ST_PointOnSurface`) y su índice determinista Uber H3 de resolución 8 (`h3_res8_ref`).

---

## 3. Fixtures Locales Reproducibles (`data-pipeline/fixtures/`)

Para ejecutar pruebas de integración e ingesta local **sin descargas externas ni acceso a internet**, el repositorio incluye 5 archivos GeoJSON controlados en `data-pipeline/fixtures/`:

- `estados.geojson`: 4 estados representativos (`VE01` Distrito Capital, `VE15` Miranda, `VE23` La Guaira costero y `VE24` Dependencias Federales insular).
- `municipios.geojson`: 5 municipios vinculados por `estado_pcode` (`Libertador`, `Chacao`, `Sucre`, `Vargas` y `Territorio Insular Francisco de Miranda`).
- `parroquias.geojson`: parroquias urbanas continentales (`El Recreo`, `Chacao`, `Petare`), parroquia costera (`Maiquetía`), parroquia insular (`Archipiélago Los Roques`), 1 geometría auto-intersectada reparable (`VE151902` Leoncio Martínez → `reparada`) y 1 geometría degenerada irrecuperable (`VE010199` → `descartada_geometria`).
- `sectores_osm.geojson`: sectores OSM tipo nodo (`Point`, incluyendo tildes como `Chacaíto` y sector costero `Playa Maiquetía`) y polígono (`Polygon`: `La Castellana`, `Palo Verde`), más 2 entidades sin nombre (`descartada_sin_nombre`) y 1 fuera de Venezuela (`descartada_fuera_pais`).
- `infraestructura_electrica.geojson`: subestaciones (`Point`/`Polygon`) y líneas de transmisión (`LineString`) en Venezuela, más 1 línea degenerada descartada con auditoría (`descartada_geometria`).

---

## 4. Descarga Automatizada de Datasets Reales (`data-pipeline/raw/`)

El script `data-pipeline/scripts/fetch_venezuela_datasets.mjs` (solo Node.js estándar, sin dependencias `npm`) descarga y normaliza automáticamente los 5 archivos GeoJSON reales de Venezuela en `data-pipeline/raw/` (ignorado por Git):

1. **HDX/OCHA COD-AB Venezuela** (`estados.geojson`, `municipios.geojson`, `parroquias.geojson`).
2. **OpenStreetMap / Overpass API** (`sectores_osm.geojson`: `suburb`, `neighbourhood`, `quarter`).
3. **OpenInfraMap / Overpass API** (`infraestructura_electrica.geojson`: `power=substation`, `power=line`).

```powershell
node data-pipeline/scripts/fetch_venezuela_datasets.mjs
```

Flags opcionales:

- `--output-dir <ruta>` (por defecto: `data-pipeline/raw`)
- `--skip-hdx`: omitir descarga de límites administrativos HDX/OCHA
- `--skip-osm`: omitir descarga de sectores OSM
- `--skip-infra`: omitir descarga de infraestructura eléctrica OpenInfraMap

Pruebas unitarias del script:

```powershell
node --test data-pipeline/scripts/fetch_venezuela_datasets.test.mjs
```

---

## 5. Comando de Ingesta Reproducible

Con PostgreSQL/PostGIS activo (`docker compose -f infra/docker-compose.yml up -d`) y las variables de entorno configuradas (`DATABASE_URL` y `DEVICE_HASH_SALT`, ver `infra/.env.example`):

```powershell
cargo run --manifest-path backend/Cargo.toml --bin ingest_territories -- --input-dir data-pipeline/fixtures
```

Para conjuntos reales descargados localmente en `data-pipeline/raw/` (ignorado por Git):

```powershell
cargo run --manifest-path backend/Cargo.toml --bin ingest_territories -- --input-dir data-pipeline/raw
```

---

## 6. Exportación de Assets Móviles (`gzip` `<= 2,5 MiB`)

Tras ingerir los límites en PostgreSQL/PostGIS, regenerar los polígonos simplificados y comprimidos (`estados.geojson.gz`, `municipios.geojson.gz`, `parroquias.geojson.gz`) empaquetados en `mobile/assets/boundaries/`:

```powershell
cargo run --manifest-path backend/Cargo.toml --bin export_mobile_boundaries -- --output-dir mobile/assets/boundaries
```

El binario aplica `ST_SimplifyPreserveTopology` en WGS84 (redondeado a 5 decimales, con *fallback* automático a `ST_Multi(geom)` si una geometría quedara vacía o perdiera tipo poligonal), genera GeoJSON compacto (`pcode`, `nombre`) comprimido con `gzip` determinista (`mtime=0`, nivel máximo) y aborta sin escribir archivos si la suma total excede `2_621_440` bytes (`2,5 MiB`).

Opciones disponibles para ajustar al ingerir los 25/336/1.135 polígonos reales de HDX/OCHA:

- `--max-total-bytes <bytes>` (por defecto: `2621440`)
- `--tol-estado <deg>` (por defecto: `0.005`)
- `--tol-municipio <deg>` (por defecto: `0.002`)
- `--tol-parroquia <deg>` (por defecto: `0.001`)

Ejemplo con tolerancias ajustadas:

```powershell
cargo run --manifest-path backend/Cargo.toml --bin export_mobile_boundaries -- --output-dir mobile/assets/boundaries --tol-estado 0.008 --tol-municipio 0.003 --tol-parroquia 0.0015
```
