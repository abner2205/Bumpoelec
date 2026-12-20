import assert from "node:assert/strict";
import path from "node:path";
import test from "node:test";

import {
  convertOverpassToInfraGeoJson,
  convertOverpassToSectoresGeoJson,
  detectAdminLevelFiles,
  normalizeHdxAdminCollection,
  parseArgs,
  selectHdxGeoJsonResource,
} from "./fetch_venezuela_datasets.mjs";

test("parseArgs soporta flags y valores por defecto", () => {
  const defaults = parseArgs([]);
  assert.equal(defaults.outputDir, path.join("data-pipeline", "raw"));
  assert.equal(defaults.skipHdx, false);
  assert.equal(defaults.skipOsm, false);
  assert.equal(defaults.skipInfra, false);

  const custom = parseArgs(["--output-dir", "tmp/raw", "--skip-hdx", "--skip-infra"]);
  assert.equal(custom.outputDir, "tmp/raw");
  assert.equal(custom.skipHdx, true);
  assert.equal(custom.skipOsm, false);
  assert.equal(custom.skipInfra, true);

  assert.throws(() => parseArgs(["--output-dir"]));
  assert.throws(() => parseArgs(["--unknown"]));
});

test("selectHdxGeoJsonResource prioriza ven_admin_boundaries.geojson.zip", () => {
  const payload = {
    result: {
      resources: [
        {
          name: "ven_admin_boundaries.shp.zip",
          format: "SHP",
          download_url: "https://example.org/ven.shp.zip",
        },
        {
          name: "ven_admin_boundaries.geojson.zip",
          format: "GeoJSON",
          download_url: "https://example.org/ven_admin_boundaries.geojson.zip",
        },
      ],
    },
  };

  const chosen = selectHdxGeoJsonResource(payload);
  assert.equal(chosen.url, "https://example.org/ven_admin_boundaries.geojson.zip");
  assert.throws(() => selectHdxGeoJsonResource({ result: { resources: [] } }));
});

test("detectAdminLevelFiles identifica ADM1, ADM2 y ADM3", () => {
  const detected = detectAdminLevelFiles([
    "/tmp/hdx/ven_admin0.geojson",
    "/tmp/hdx/ven_admin1.geojson",
    "/tmp/hdx/ven_admin2.geojson",
    "/tmp/hdx/ven_admin3.geojson",
  ]);
  assert.equal(path.basename(detected.adm1), "ven_admin1.geojson");
  assert.equal(path.basename(detected.adm2), "ven_admin2.geojson");
  assert.equal(path.basename(detected.adm3), "ven_admin3.geojson");
});

test("normalizeHdxAdminCollection normaliza ADM1, ADM2 y ADM3", () => {
  const poly = {
    type: "Polygon",
    coordinates: [
      [
        [-66.9, 10.4],
        [-66.8, 10.4],
        [-66.8, 10.5],
        [-66.9, 10.5],
        [-66.9, 10.4],
      ],
    ],
  };

  const adm1 = normalizeHdxAdminCollection(
    {
      type: "FeatureCollection",
      features: [
        {
          type: "Feature",
          properties: { adm1_pcode: "VE01", adm1_name: "Distrito Capital" },
          geometry: poly,
        },
        { type: "Feature", properties: { adm1_pcode: "VE99" }, geometry: poly },
      ],
    },
    "adm1",
  );
  assert.equal(adm1.features.length, 1);
  assert.deepEqual(adm1.features[0].properties, {
    pcode: "VE01",
    nombre: "Distrito Capital",
  });

  const adm2 = normalizeHdxAdminCollection(
    {
      type: "FeatureCollection",
      features: [
        {
          type: "Feature",
          properties: { ADM2_PCODE: "VE0101", ADM1_PCODE: "VE01", ADM2_ES: "Libertador" },
          geometry: poly,
        },
      ],
    },
    "adm2",
  );
  assert.deepEqual(adm2.features[0].properties, {
    pcode: "VE0101",
    estado_pcode: "VE01",
    nombre: "Libertador",
  });

  const adm3 = normalizeHdxAdminCollection(
    {
      type: "FeatureCollection",
      features: [
        {
          type: "Feature",
          properties: {
            ADM3_PCODE: "VE010110",
            ADM2_PCODE: "VE0101",
            ADM1_PCODE: "VE01",
            ADM3_ES: "El Recreo",
          },
          geometry: poly,
        },
      ],
    },
    "adm3",
  );
  assert.deepEqual(adm3.features[0].properties, {
    pcode: "VE010110",
    municipio_pcode: "VE0101",
    estado_pcode: "VE01",
    nombre: "El Recreo",
  });
});

test("convertOverpassToSectoresGeoJson convierte nodos, polygons, relaciones y descarta inválidos", () => {
  const result = convertOverpassToSectoresGeoJson({
    elements: [
      {
        type: "node",
        id: 101,
        lat: 10.491,
        lon: -66.865,
        tags: { place: "quarter", name: "Chacaíto" },
      },
      {
        type: "way",
        id: 202,
        geometry: [
          { lat: 10.498, lon: -66.856 },
          { lat: 10.498, lon: -66.846 },
          { lat: 10.508, lon: -66.846 },
          { lat: 10.498, lon: -66.856 },
        ],
        tags: { place: "neighbourhood", name: "La Castellana" },
      },
      {
        type: "relation",
        id: 303,
        members: [
          {
            type: "way",
            role: "outer",
            geometry: [
              { lat: 10.4, lon: -66.8 },
              { lat: 10.4, lon: -66.79 },
            ],
          },
          {
            type: "way",
            role: "outer",
            geometry: [
              { lat: 10.41, lon: -66.79 },
              { lat: 10.4, lon: -66.79 },
            ],
          },
          {
            type: "way",
            role: "outer",
            geometry: [
              { lat: 10.41, lon: -66.79 },
              { lat: 10.4, lon: -66.8 },
            ],
          },
        ],
        tags: { place: "suburb", name: "Sector Ensamblado" },
      },
      {
        type: "node",
        id: 404,
        lat: 10.5,
        lon: -66.9,
        tags: { place: "neighbourhood", name: "   " },
      },
      {
        type: "node",
        id: 505,
        lat: 10.5,
        lon: -66.9,
        tags: { place: "city", name: "Caracas" },
      },
    ],
  });

  assert.equal(result.features.length, 3);
  assert.equal(result.features[0].geometry.type, "Point");
  assert.equal(result.features[0].properties.osm_key, "node/101");
  assert.equal(result.features[1].geometry.type, "Polygon");
  assert.equal(result.features[1].properties.osm_key, "way/202");
  assert.equal(result.features[2].geometry.type, "Polygon");
  assert.equal(result.features[2].properties.osm_key, "relation/303");
});

test("convertOverpassToInfraGeoJson convierte subestaciones y líneas válidas", () => {
  const result = convertOverpassToInfraGeoJson({
    elements: [
      {
        type: "node",
        id: 10,
        lat: 10.493,
        lon: -66.815,
        tags: {
          power: "substation",
          name: "Subestación El Marqués",
          voltage: "230000",
          operator: "CORPOELEC",
        },
      },
      {
        type: "way",
        id: 20,
        geometry: [
          { lat: 10.5, lon: -66.9 },
          { lat: 10.51, lon: -66.89 },
        ],
        tags: { power: "line", voltage: "115000" },
      },
      {
        type: "way",
        id: 30,
        geometry: [
          { lat: 10.5, lon: -66.9 },
          { lat: 10.5, lon: -66.9 },
        ],
        tags: { power: "line", name: "Degenerada" },
      },
    ],
  });

  assert.equal(result.features.length, 2);
  assert.deepEqual(result.features[0].properties, {
    osm_key: "node/10",
    tipo: "substation",
    nombre: "Subestación El Marqués",
    voltaje: "230000",
    operador: "CORPOELEC",
  });
  assert.equal(result.features[1].geometry.type, "LineString");
  assert.deepEqual(result.features[1].properties, {
    osm_key: "way/20",
    tipo: "line",
    voltaje: "115000",
  });
});
