#!/usr/bin/env node
/**
 * Descarga y normaliza los datasets geoespaciales reales de Venezuela
 * para `backend/src/bin/ingest_territories.rs`.
 *
 * Fuentes abiertas (sin dependencias npm externas — solo Node.js estándar):
 * 1. HDX / UN OCHA COD-AB Venezuela -> `estados.geojson`, `municipios.geojson`, `parroquias.geojson`
 * 2. OpenStreetMap (Overpass API)    -> `sectores_osm.geojson`
 * 3. OpenInfraMap / OSM (Overpass)   -> `infraestructura_electrica.geojson`
 *
 * Uso:
 *   node data-pipeline/scripts/fetch_venezuela_datasets.mjs [--output-dir data-pipeline/raw] [--skip-hdx] [--skip-osm] [--skip-infra]
 */

import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

export const HDX_PACKAGE_URL =
  "https://data.humdata.org/api/3/action/package_show?id=cod-ab-ven";

export const OVERPASS_MIRRORS = [
  "https://overpass-api.de/api/interpreter",
  "https://overpass.kumi.systems/api/interpreter",
  "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
];

export const SECTORES_OVERPASS_QUERY = `[out:json][timeout:180];
area["ISO3166-1"="VE"][admin_level=2]->.ve;
(
  nwr["place"~"^(suburb|neighbourhood|quarter)$"]["name"](area.ve);
);
out geom;`;

export const INFRA_OVERPASS_QUERY = `[out:json][timeout:180];
area["ISO3166-1"="VE"][admin_level=2]->.ve;
(
  nwr["power"="substation"](area.ve);
  way["power"="line"](area.ve);
);
out geom;`;

const USER_AGENT = "BumpoelecDataPipeline/1.0 (+https://github.com/abner2205/Bumpoelec)";

export function parseArgs(argv) {
  const options = {
    outputDir: path.join("data-pipeline", "raw"),
    skipHdx: false,
    skipOsm: false,
    skipInfra: false,
    help: false,
  };

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "-h" || arg === "--help") {
      options.help = true;
    } else if (arg === "--skip-hdx") {
      options.skipHdx = true;
    } else if (arg === "--skip-osm") {
      options.skipOsm = true;
    } else if (arg === "--skip-infra") {
      options.skipInfra = true;
    } else if (arg === "--output-dir") {
      const next = argv[i + 1];
      if (!next || next.trim().length === 0) {
        throw new Error("Falta la ruta después de --output-dir");
      }
      options.outputDir = next.trim();
      i += 1;
    } else if (arg.startsWith("--output-dir=")) {
      const val = arg.slice("--output-dir=".length).trim();
      if (!val) {
        throw new Error("--output-dir no puede estar vacío");
      }
      options.outputDir = val;
    } else {
      throw new Error(`Argumento no reconocido: '${arg}'`);
    }
  }

  return options;
}

export function selectHdxGeoJsonResource(packagePayload) {
  const resources = packagePayload?.result?.resources;
  if (!Array.isArray(resources)) {
    throw new Error("La respuesta de HDX no contiene result.resources");
  }

  const candidates = resources.filter((res) => {
    const name = String(res?.name ?? "").toLowerCase();
    const format = String(res?.format ?? "").toLowerCase();
    const url = String(res?.download_url ?? res?.url ?? "").toLowerCase();
    return (
      url.startsWith("http") &&
      (format.includes("geojson") ||
        name.includes("geojson") ||
        url.includes(".geojson"))
    );
  });

  if (candidates.length === 0) {
    throw new Error(
      "No se encontró un recurso GeoJSON en el dataset HDX cod-ab-ven",
    );
  }

  // Preferir archivo comprimido de límites administrativos completos (adm1/2/3).
  candidates.sort((a, b) => {
    const score = (res) => {
      const text = `${res?.name ?? ""} ${res?.download_url ?? res?.url ?? ""}`.toLowerCase();
      let s = 0;
      if (text.includes("ven_admin_boundaries.geojson.zip")) s += 100;
      if (text.includes("geojson.zip")) s += 50;
      if (text.includes("admin_boundaries")) s += 20;
      if (text.includes(".zip")) s += 10;
      return s;
    };
    return score(b) - score(a);
  });

  const chosen = candidates[0];
  return {
    name: chosen.name ?? "cod-ab-ven.geojson.zip",
    url: chosen.download_url ?? chosen.url,
  };
}

export function detectAdminLevelFiles(filePaths) {
  const geojsonFiles = filePaths.filter((p) => {
    const lower = path.basename(p).toLowerCase();
    return lower.endsWith(".geojson") || lower.endsWith(".json");
  });

  const pick = (patterns, levelLabel) => {
    const match = geojsonFiles.find((p) => {
      const base = path.basename(p).toLowerCase();
      return patterns.some((re) => re.test(base));
    });
    if (!match) {
      throw new Error(
        `No se detectó archivo GeoJSON para ${levelLabel}. Archivos encontrados: ${geojsonFiles.map((f) => path.basename(f)).join(", ")}`,
      );
    }
    return match;
  };

  return {
    adm1: pick([/(?:^|[_\-.])(adm|admin)1(?:[_\-.]|$)/, /estado/], "ADM1 (estados)"),
    adm2: pick([/(?:^|[_\-.])(adm|admin)2(?:[_\-.]|$)/, /municipio/], "ADM2 (municipios)"),
    adm3: pick([/(?:^|[_\-.])(adm|admin)3(?:[_\-.]|$)/, /parroquia/], "ADM3 (parroquias)"),
  };
}

function firstNonEmptyString(props, keys) {
  if (!props || typeof props !== "object") return null;
  for (const key of keys) {
    const val = props[key];
    if (typeof val === "string" && val.trim().length > 0) {
      return val.trim();
    }
    if (typeof val === "number" && Number.isFinite(val)) {
      return String(val);
    }
  }
  return null;
}

export function normalizeHdxAdminCollection(collection, level) {
  if (!collection || collection.type !== "FeatureCollection" || !Array.isArray(collection.features)) {
    throw new Error(`GeoJSON inválido para nivel ${level}: se esperaba FeatureCollection`);
  }

  const features = [];
  for (const feat of collection.features) {
    if (!feat?.geometry) continue;
    const props = feat.properties ?? {};

    if (level === "adm1") {
      const pcode = firstNonEmptyString(props, ["pcode", "ADM1_PCODE", "adm1_pcode"]);
      const nombre = firstNonEmptyString(props, [
        "nombre",
        "ADM1_ES",
        "adm1_name",
        "adm1_name1",
        "ADM1_EN",
        "name",
      ]);
      if (!pcode || !nombre) continue;
      features.push({
        type: "Feature",
        properties: { pcode, nombre },
        geometry: feat.geometry,
      });
    } else if (level === "adm2") {
      const pcode = firstNonEmptyString(props, ["pcode", "ADM2_PCODE", "adm2_pcode"]);
      const estadoPcode = firstNonEmptyString(props, ["estado_pcode", "ADM1_PCODE", "adm1_pcode"]);
      const nombre = firstNonEmptyString(props, [
        "nombre",
        "ADM2_ES",
        "adm2_name",
        "adm2_name1",
        "ADM2_EN",
        "name",
      ]);
      if (!pcode || !estadoPcode || !nombre) continue;
      features.push({
        type: "Feature",
        properties: { pcode, estado_pcode: estadoPcode, nombre },
        geometry: feat.geometry,
      });
    } else if (level === "adm3") {
      const pcode = firstNonEmptyString(props, ["pcode", "ADM3_PCODE", "adm3_pcode"]);
      const municipioPcode = firstNonEmptyString(props, [
        "municipio_pcode",
        "ADM2_PCODE",
        "adm2_pcode",
      ]);
      const estadoPcode = firstNonEmptyString(props, ["estado_pcode", "ADM1_PCODE", "adm1_pcode"]);
      const nombre = firstNonEmptyString(props, [
        "nombre",
        "ADM3_ES",
        "adm3_name",
        "adm3_name1",
        "ADM3_EN",
        "name",
      ]);
      if (!pcode || !municipioPcode || !nombre) continue;
      const outProps = { pcode, municipio_pcode: municipioPcode, nombre };
      if (estadoPcode) {
        outProps.estado_pcode = estadoPcode;
      }
      features.push({
        type: "Feature",
        properties: outProps,
        geometry: feat.geometry,
      });
    } else {
      throw new Error(`Nivel administrativo no soportado: ${level}`);
    }
  }

  return { type: "FeatureCollection", features };
}

function roundCoord(n) {
  return Math.round(n * 1e6) / 1e6;
}

function toCoordPair(pt) {
  if (!pt || !Number.isFinite(pt.lon) || !Number.isFinite(pt.lat)) return null;
  if (pt.lat < -90 || pt.lat > 90 || pt.lon < -180 || pt.lon > 180) return null;
  return [roundCoord(pt.lon), roundCoord(pt.lat)];
}

function sameCoord(a, b) {
  return a && b && a[0] === b[0] && a[1] === b[1];
}

function closeRing(coords) {
  if (coords.length < 3) return null;
  const ring = [...coords];
  if (!sameCoord(ring[0], ring[ring.length - 1])) {
    ring.push(ring[0]);
  }
  return ring.length >= 4 ? ring : null;
}

function isClosedWayCoords(coords) {
  return coords.length >= 4 && sameCoord(coords[0], coords[coords.length - 1]);
}

function computeCentroidPoint(coords) {
  if (coords.length === 0) return null;
  let sumLon = 0;
  let sumLat = 0;
  for (const [lon, lat] of coords) {
    sumLon += lon;
    sumLat += lat;
  }
  return {
    type: "Point",
    coordinates: [roundCoord(sumLon / coords.length), roundCoord(sumLat / coords.length)],
  };
}

function extractOuterRingsFromRelation(element) {
  const members = Array.isArray(element?.members) ? element.members : [];
  const outerSegments = [];

  for (const member of members) {
    if (member?.type !== "way" || !Array.isArray(member.geometry)) continue;
    const role = member.role ?? "";
    if (role !== "outer" && role !== "") continue;
    const coords = member.geometry.map(toCoordPair).filter(Boolean);
    if (coords.length >= 2) {
      outerSegments.push(coords);
    }
  }

  const rings = [];
  const remaining = [...outerSegments];

  while (remaining.length > 0) {
    let current = remaining.shift();
    if (isClosedWayCoords(current)) {
      rings.push(current);
      continue;
    }

    let progressed = true;
    while (progressed && !sameCoord(current[0], current[current.length - 1])) {
      progressed = false;
      const tail = current[current.length - 1];
      for (let i = 0; i < remaining.length; i += 1) {
        const seg = remaining[i];
        const head = seg[0];
        const end = seg[seg.length - 1];
        if (sameCoord(tail, head)) {
          current = current.concat(seg.slice(1));
          remaining.splice(i, 1);
          progressed = true;
          break;
        }
        if (sameCoord(tail, end)) {
          const reversed = [...seg].reverse();
          current = current.concat(reversed.slice(1));
          remaining.splice(i, 1);
          progressed = true;
          break;
        }
      }
    }

    const closed = closeRing(current);
    if (closed) {
      rings.push(closed);
    }
  }

  return rings;
}

function overpassElementToPointOrPolygon(element) {
  if (!element) return null;

  if (element.type === "node") {
    const pair = toCoordPair(element);
    return pair ? { type: "Point", coordinates: pair } : null;
  }

  if (element.type === "way" && Array.isArray(element.geometry)) {
    const coords = element.geometry.map(toCoordPair).filter(Boolean);
    if (coords.length === 0) return null;
    if (isClosedWayCoords(coords)) {
      return { type: "Polygon", coordinates: [coords] };
    }
    return computeCentroidPoint(coords);
  }

  if (element.type === "relation") {
    const outerRings = extractOuterRingsFromRelation(element);
    if (outerRings.length === 1) {
      return { type: "Polygon", coordinates: [outerRings[0]] };
    }
    if (outerRings.length > 1) {
      return { type: "MultiPolygon", coordinates: outerRings.map((ring) => [ring]) };
    }
    if (element.center) {
      const pair = toCoordPair(element.center);
      return pair ? { type: "Point", coordinates: pair } : null;
    }
  }

  return null;
}

function hasAtLeastTwoDistinctCoords(coords) {
  if (coords.length < 2) return false;
  const first = coords[0];
  return coords.some((c) => !sameCoord(c, first));
}

export function convertOverpassToSectoresGeoJson(overpassJson) {
  const elements = Array.isArray(overpassJson?.elements) ? overpassJson.elements : [];
  const validPlaces = new Set(["suburb", "neighbourhood", "quarter"]);
  const features = [];

  for (const el of elements) {
    if (!el?.type || el.id === undefined || el.id === null) continue;
    const tags = el.tags ?? {};
    const nombre = typeof tags.name === "string" ? tags.name.trim() : "";
    const tipoLugar = typeof tags.place === "string" ? tags.place.trim().toLowerCase() : "";
    if (!nombre || !validPlaces.has(tipoLugar)) continue;

    const geometry = overpassElementToPointOrPolygon(el);
    if (!geometry) continue;

    features.push({
      type: "Feature",
      properties: {
        osm_key: `${el.type}/${el.id}`,
        nombre,
        tipo_lugar: tipoLugar,
      },
      geometry,
    });
  }

  return { type: "FeatureCollection", features };
}

export function convertOverpassToInfraGeoJson(overpassJson) {
  const elements = Array.isArray(overpassJson?.elements) ? overpassJson.elements : [];
  const features = [];

  for (const el of elements) {
    if (!el?.type || el.id === undefined || el.id === null) continue;
    const tags = el.tags ?? {};
    const power = typeof tags.power === "string" ? tags.power.trim().toLowerCase() : "";
    if (power !== "substation" && power !== "line") continue;

    let geometry = null;
    if (power === "substation") {
      geometry = overpassElementToPointOrPolygon(el);
    } else if (el.type === "way" && Array.isArray(el.geometry)) {
      const coords = el.geometry.map(toCoordPair).filter(Boolean);
      if (hasAtLeastTwoDistinctCoords(coords)) {
        geometry = { type: "LineString", coordinates: coords };
      }
    }

    if (!geometry) continue;

    const props = {
      osm_key: `${el.type}/${el.id}`,
      tipo: power,
    };
    if (typeof tags.name === "string" && tags.name.trim()) {
      props.nombre = tags.name.trim();
    }
    if (typeof tags.voltage === "string" && tags.voltage.trim()) {
      props.voltaje = tags.voltage.trim();
    }
    if (typeof tags.operator === "string" && tags.operator.trim()) {
      props.operador = tags.operator.trim();
    }

    features.push({
      type: "Feature",
      properties: props,
      geometry,
    });
  }

  return { type: "FeatureCollection", features };
}

async function fetchWithTimeout(url, init = {}, timeoutMs = 180_000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetch(url, {
      ...init,
      headers: {
        "User-Agent": USER_AGENT,
        ...(init.headers ?? {}),
      },
      signal: controller.signal,
    });
  } finally {
    clearTimeout(timer);
  }
}

async function queryOverpass(query, label) {
  let lastError = null;
  for (const endpoint of OVERPASS_MIRRORS) {
    console.log(`[overpass] Consultando ${label} en ${endpoint} ...`);
    try {
      const body = new URLSearchParams({ data: query }).toString();
      const res = await fetchWithTimeout(
        endpoint,
        {
          method: "POST",
          headers: { "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8" },
          body,
        },
        240_000,
      );
      if (!res.ok) {
        throw new Error(`HTTP ${res.status} ${res.statusText}`);
      }
      const json = await res.json();
      if (!Array.isArray(json?.elements)) {
        throw new Error("Respuesta Overpass inválida (falta arreglo elements)");
      }
      console.log(`[overpass] ${label}: ${json.elements.length} elementos recibidos.`);
      return json;
    } catch (err) {
      lastError = err;
      console.warn(`[overpass] Falló ${endpoint} para ${label}: ${err.message}`);
    }
  }
  throw new Error(
    `Todos los mirrors de Overpass fallaron para ${label}. Último error: ${lastError?.message ?? "desconocido"}`,
  );
}

function listFilesRecursive(dir) {
  const entries = fs.readdirSync(dir, { withFileTypes: true });
  const results = [];
  for (const entry of entries) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      results.push(...listFilesRecursive(full));
    } else if (entry.isFile()) {
      results.push(full);
    }
  }
  return results;
}

function extractZipArchive(zipPath, destDir) {
  fs.rmSync(destDir, { recursive: true, force: true });
  fs.mkdirSync(destDir, { recursive: true });

  if (process.platform === "win32") {
    const escapePs = (s) => s.replaceAll("'", "''");
    execFileSync(
      "powershell.exe",
      [
        "-NoProfile",
        "-NonInteractive",
        "-Command",
        `Expand-Archive -LiteralPath '${escapePs(zipPath)}' -DestinationPath '${escapePs(destDir)}' -Force`,
      ],
      { stdio: "inherit" },
    );
  } else {
    execFileSync("unzip", ["-o", zipPath, "-d", destDir], { stdio: "inherit" });
  }
}

function writeGeoJsonFile(filePath, featureCollection) {
  const content = JSON.stringify(featureCollection);
  fs.writeFileSync(filePath, content, "utf8");
  const sizeKb = (Buffer.byteLength(content, "utf8") / 1024).toFixed(1);
  console.log(
    `[ok] ${path.basename(filePath)}: ${featureCollection.features.length} features (${sizeKb} KiB)`,
  );
}

async function fetchHdxDatasets(outputDir) {
  console.log(`[hdx] Consultando metadatos en ${HDX_PACKAGE_URL} ...`);
  const metaRes = await fetchWithTimeout(HDX_PACKAGE_URL, {}, 60_000);
  if (!metaRes.ok) {
    throw new Error(`No se pudo consultar HDX: HTTP ${metaRes.status} ${metaRes.statusText}`);
  }
  const packagePayload = await metaRes.json();
  const resource = selectHdxGeoJsonResource(packagePayload);
  console.log(`[hdx] Recurso seleccionado: ${resource.name} -> ${resource.url}`);

  const downloadsDir = path.join(outputDir, "_downloads");
  fs.mkdirSync(downloadsDir, { recursive: true });
  const zipPath = path.join(downloadsDir, "ven_admin_boundaries.geojson.zip");
  const extractDir = path.join(downloadsDir, "hdx_extracted");

  const fileRes = await fetchWithTimeout(resource.url, { redirect: "follow" }, 180_000);
  if (!fileRes.ok) {
    throw new Error(`No se pudo descargar recurso HDX: HTTP ${fileRes.status} ${fileRes.statusText}`);
  }
  const arrayBuf = await fileRes.arrayBuffer();
  fs.writeFileSync(zipPath, Buffer.from(arrayBuf));
  console.log(`[hdx] Descargado ${(arrayBuf.byteLength / (1024 * 1024)).toFixed(2)} MiB`);

  extractZipArchive(zipPath, extractDir);
  const extractedFiles = listFilesRecursive(extractDir);
  const levels = detectAdminLevelFiles(extractedFiles);

  const mappings = [
    { src: levels.adm1, level: "adm1", out: "estados.geojson" },
    { src: levels.adm2, level: "adm2", out: "municipios.geojson" },
    { src: levels.adm3, level: "adm3", out: "parroquias.geojson" },
  ];

  for (const m of mappings) {
    const raw = JSON.parse(fs.readFileSync(m.src, "utf8"));
    const normalized = normalizeHdxAdminCollection(raw, m.level);
    writeGeoJsonFile(path.join(outputDir, m.out), normalized);
  }
}

function printHelp() {
  console.log(`Uso: node data-pipeline/scripts/fetch_venezuela_datasets.mjs [opciones]

Opciones:
  --output-dir <ruta>   Carpeta destino (por defecto: data-pipeline/raw)
  --skip-hdx            Omitir descarga HDX/OCHA (estados, municipios, parroquias)
  --skip-osm            Omitir descarga de sectores OSM
  --skip-infra          Omitir descarga de infraestructura eléctrica OpenInfraMap
  -h, --help            Mostrar esta ayuda`);
}

async function main() {
  const options = parseArgs(process.argv.slice(2));
  if (options.help) {
    printHelp();
    return;
  }

  const outputDir = path.resolve(options.outputDir);
  fs.mkdirSync(outputDir, { recursive: true });
  console.log(`[pipeline] Directorio destino: ${outputDir}`);

  if (!options.skipHdx) {
    await fetchHdxDatasets(outputDir);
  }

  if (!options.skipOsm) {
    const osmJson = await queryOverpass(SECTORES_OVERPASS_QUERY, "sectores OSM");
    const sectores = convertOverpassToSectoresGeoJson(osmJson);
    writeGeoJsonFile(path.join(outputDir, "sectores_osm.geojson"), sectores);
  }

  if (!options.skipInfra) {
    const infraJson = await queryOverpass(INFRA_OVERPASS_QUERY, "infraestructura eléctrica");
    const infra = convertOverpassToInfraGeoJson(infraJson);
    writeGeoJsonFile(path.join(outputDir, "infraestructura_electrica.geojson"), infra);
  }

  console.log("[pipeline] Descarga y normalización completadas.");
}

const isDirectExecution =
  process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href;

if (isDirectExecution) {
  main().catch((err) => {
    console.error(`[error] ${err.message}`);
    process.exitCode = 1;
  });
}
