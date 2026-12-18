-- ==============================================================================
-- Bumpoelec — Migración Inicial del Esquema Geoespacial y Motor de Reportes
-- Spec 001 (RF-01, RF-02, RF-16, RF-17)
-- ==============================================================================

CREATE EXTENSION IF NOT EXISTS postgis;
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE EXTENSION IF NOT EXISTS unaccent;

-- ------------------------------------------------------------------------------
-- 1. División Político-Territorial Oficial de Venezuela (HDX / UN OCHA COD-AB)
-- ------------------------------------------------------------------------------

CREATE TABLE estados (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    pcode TEXT NOT NULL UNIQUE,
    nombre TEXT NOT NULL,
    nombre_normalizado TEXT NOT NULL,
    geom GEOMETRY(MultiPolygon, 4326) NOT NULL,
    punto_referencia GEOMETRY(Point, 4326) NOT NULL,
    h3_res8_ref BIGINT NOT NULL
);

CREATE INDEX idx_estados_geom ON estados USING GIST (geom);
CREATE INDEX idx_estados_nombre_trgm ON estados USING GIN (nombre_normalizado gin_trgm_ops);

CREATE TABLE municipios (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    pcode TEXT NOT NULL UNIQUE,
    estado_id BIGINT NOT NULL REFERENCES estados(id),
    nombre TEXT NOT NULL,
    nombre_normalizado TEXT NOT NULL,
    geom GEOMETRY(MultiPolygon, 4326) NOT NULL,
    punto_referencia GEOMETRY(Point, 4326) NOT NULL,
    h3_res8_ref BIGINT NOT NULL
);

CREATE INDEX idx_municipios_estado_id ON municipios (estado_id);
CREATE INDEX idx_municipios_geom ON municipios USING GIST (geom);
CREATE INDEX idx_municipios_nombre_trgm ON municipios USING GIN (nombre_normalizado gin_trgm_ops);

CREATE TABLE parroquias (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    pcode TEXT NOT NULL UNIQUE,
    municipio_id BIGINT NOT NULL REFERENCES municipios(id),
    estado_id BIGINT NOT NULL REFERENCES estados(id),
    nombre TEXT NOT NULL,
    nombre_normalizado TEXT NOT NULL,
    geom GEOMETRY(MultiPolygon, 4326) NOT NULL,
    punto_referencia GEOMETRY(Point, 4326) NOT NULL,
    h3_res8_ref BIGINT NOT NULL
);

CREATE INDEX idx_parroquias_municipio_id ON parroquias (municipio_id);
CREATE INDEX idx_parroquias_estado_id ON parroquias (estado_id);
CREATE INDEX idx_parroquias_geom ON parroquias USING GIST (geom);
CREATE INDEX idx_parroquias_geom_geog ON parroquias USING GIST ((geom::geography));
CREATE INDEX idx_parroquias_nombre_trgm ON parroquias USING GIN (nombre_normalizado gin_trgm_ops);

-- ------------------------------------------------------------------------------
-- 2. Catálogo de Sectores y Urbanizaciones (OpenStreetMap)
-- ------------------------------------------------------------------------------

CREATE TABLE sectores_osm (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    osm_key TEXT NOT NULL UNIQUE,
    nombre TEXT NOT NULL,
    nombre_normalizado TEXT NOT NULL,
    tipo_lugar TEXT NOT NULL CHECK (tipo_lugar IN ('suburb', 'neighbourhood', 'quarter')),
    parroquia_id BIGINT NOT NULL REFERENCES parroquias(id),
    municipio_id BIGINT NOT NULL REFERENCES municipios(id),
    estado_id BIGINT NOT NULL REFERENCES estados(id),
    es_poligono BOOLEAN NOT NULL,
    geom GEOMETRY(Geometry, 4326) NOT NULL,
    punto_referencia GEOMETRY(Point, 4326) NOT NULL,
    h3_res8_ref BIGINT NOT NULL
);

CREATE INDEX idx_sectores_osm_parroquia_id ON sectores_osm (parroquia_id);
CREATE INDEX idx_sectores_osm_municipio_id ON sectores_osm (municipio_id);
CREATE INDEX idx_sectores_osm_estado_id ON sectores_osm (estado_id);
CREATE INDEX idx_sectores_osm_h3_res8_ref ON sectores_osm (h3_res8_ref);
CREATE INDEX idx_sectores_osm_geom ON sectores_osm USING GIST (geom);
CREATE INDEX idx_sectores_osm_nombre_trgm ON sectores_osm USING GIN (nombre_normalizado gin_trgm_ops);

-- ------------------------------------------------------------------------------
-- 3. Capa Referencial de Infraestructura Eléctrica (OpenInfraMap / OSM)
-- ------------------------------------------------------------------------------

CREATE TABLE infraestructura_electrica (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    osm_key TEXT NOT NULL UNIQUE,
    tipo TEXT NOT NULL CHECK (tipo IN ('substation', 'line')),
    nombre TEXT,
    voltaje TEXT,
    operador TEXT,
    geom GEOMETRY(Geometry, 4326) NOT NULL
);

CREATE INDEX idx_infraestructura_electrica_geom ON infraestructura_electrica USING GIST (geom);
CREATE INDEX idx_infraestructura_electrica_tipo ON infraestructura_electrica (tipo);

-- ------------------------------------------------------------------------------
-- 4. Estado Materializado por Celda Uber H3 Res 8 (Cero GPS de usuarios)
-- ------------------------------------------------------------------------------

CREATE TABLE celdas_h3_estado (
    h3_res8 BIGINT PRIMARY KEY,
    h3_res7 BIGINT NOT NULL,
    parroquia_id BIGINT NOT NULL REFERENCES parroquias(id),
    municipio_id BIGINT NOT NULL REFERENCES municipios(id),
    estado_id BIGINT NOT NULL REFERENCES estados(id),
    centroide GEOMETRY(Point, 4326) NOT NULL,
    estado TEXT NOT NULL CHECK (estado IN ('con_luz', 'sin_luz_probable', 'sin_luz_confirmado')),
    origen_resolucion TEXT CHECK (origen_resolucion IN ('comunitario', 'ttl_automatico')),
    episodio_id BIGINT NOT NULL DEFAULT 0,
    ultimo_corte_declarado_at TIMESTAMPTZ,
    ultimo_corte_recibido_at TIMESTAMPTZ,
    expiracion_ttl_at TIMESTAMPTZ,
    ultimo_restablecimiento_at TIMESTAMPTZ,
    ultima_actualizacion_at TIMESTAMPTZ NOT NULL,
    reportes_episodio_count INT NOT NULL DEFAULT 0 CHECK (reportes_episodio_count >= 0),
    franja_predominante TEXT CHECK (franja_predominante IN ('manana', 'tarde', 'noche', 'irregular')),
    tiempo_estimado_mediana NUMERIC(4,2) CHECK (tiempo_estimado_mediana >= 1.0 AND tiempo_estimado_mediana <= 24.0),
    tiempo_estimado_muestras INT NOT NULL DEFAULT 0 CHECK (tiempo_estimado_muestras >= 0)
);

CREATE INDEX idx_celdas_h3_estado_centroide ON celdas_h3_estado USING GIST (centroide);
CREATE INDEX idx_celdas_h3_estado_h3_res7 ON celdas_h3_estado (h3_res7);
CREATE INDEX idx_celdas_h3_estado_parroquia_id ON celdas_h3_estado (parroquia_id);
CREATE INDEX idx_celdas_h3_estado_municipio_id ON celdas_h3_estado (municipio_id);
CREATE INDEX idx_celdas_h3_estado_estado_id ON celdas_h3_estado (estado_id);
CREATE INDEX idx_celdas_h3_ttl_activas
    ON celdas_h3_estado (expiracion_ttl_at)
    WHERE estado IN ('sin_luz_probable', 'sin_luz_confirmado');

-- ------------------------------------------------------------------------------
-- 5. Bitácora de Eventos de Reportes (Sin coordenadas GPS exactas, device_id hasheado)
-- ------------------------------------------------------------------------------

CREATE TABLE reportes_eventos (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    h3_res8 BIGINT NOT NULL REFERENCES celdas_h3_estado(h3_res8),
    episodio_id BIGINT NOT NULL,
    tipo TEXT NOT NULL CHECK (tipo IN ('caida', 'restablecimiento')),
    origen_ubicacion TEXT NOT NULL CHECK (origen_ubicacion IN ('gps', 'manual')),
    device_id_hash BYTEA NOT NULL CHECK (octet_length(device_id_hash) = 32),
    hora_declarada_at TIMESTAMPTZ NOT NULL,
    hora_recibida_at TIMESTAMPTZ NOT NULL,
    franja_habitual TEXT CHECK (franja_habitual IN ('manana', 'tarde', 'noche', 'irregular')),
    tiempo_estimado_horas NUMERIC(4,2) CHECK (tiempo_estimado_horas >= 1.0 AND tiempo_estimado_horas <= 24.0),
    solo_historico BOOLEAN NOT NULL DEFAULT FALSE
);

CREATE INDEX idx_reportes_eventos_cooldown
    ON reportes_eventos (h3_res8, device_id_hash, tipo, hora_recibida_at DESC);

CREATE INDEX idx_reportes_eventos_consenso
    ON reportes_eventos (h3_res8, episodio_id, tipo, hora_recibida_at DESC)
    WHERE NOT solo_historico;

-- ------------------------------------------------------------------------------
-- 6. Auditoría del Pipeline de Ingesta Territorial
-- ------------------------------------------------------------------------------

CREATE TABLE ingesta_auditoria (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ejecucion_id UUID NOT NULL,
    fuente TEXT NOT NULL CHECK (
        fuente IN (
            'hdx_estados',
            'hdx_municipios',
            'hdx_parroquias',
            'osm_sectores',
            'openinframap'
        )
    ),
    clave_origen TEXT NOT NULL,
    accion TEXT NOT NULL CHECK (
        accion IN (
            'reparada',
            'descartada_geometria',
            'descartada_sin_nombre',
            'descartada_fuera_pais'
        )
    ),
    detalle TEXT,
    creado_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_ingesta_auditoria_ejecucion_id ON ingesta_auditoria (ejecucion_id);
CREATE INDEX idx_ingesta_auditoria_fuente_creado ON ingesta_auditoria (fuente, creado_at DESC);
