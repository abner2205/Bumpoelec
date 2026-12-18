//! Puertos (traits) desacoplados y tipos de transferencia de la capa de aplicación.
//!
//! Todos los puertos de persistencia y resolución geoespacial garantizan privacidad por diseño
//! (RF-16): las coordenadas GPS exactas del usuario solo entran en [`GeoBoundaryResolver`] y
//! jamás cruzan hacia [`ReportRepository`].

use std::fmt;
use std::future::Future;
use std::pin::Pin;
use std::str::FromStr;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::domain::consensus::DeviceHash;
use crate::domain::error::DomainError;
use crate::domain::ttl::CellStateRecord;
use crate::domain::types::{
    BoundingBox, CellStatus, FranjaHabitual, GeoPoint, H3IndexRes7, H3IndexRes8, LocationInput,
    LocationOrigin,
};
use crate::infrastructure::crypto::CryptoError;

/// Futuro encajonado y `Send` utilizado en los límites de los puertos asíncronos.
pub type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

/// Errores unificados de la capa de aplicación y adaptadores de infraestructura.
#[derive(Debug, Error)]
pub enum ApplicationError {
    /// Error tipado de reglas de dominio (validación, límites de Venezuela, cooldown, inexistencia).
    #[error(transparent)]
    Domain(#[from] DomainError),

    /// Error criptográfico al calcular el hash `HMAC-SHA256` del dispositivo.
    #[error("device hashing error: {0}")]
    Crypto(#[from] CryptoError),

    /// Error de acceso o transacción contra PostgreSQL/PostGIS.
    #[error("storage error during {context}: {source}")]
    Storage {
        /// Descripción estática de la operación (sin datos sensibles del usuario).
        context: &'static str,
        /// Error subyacente de `SQLx`.
        #[source]
        source: sqlx::Error,
    },

    /// Inconsistencia interna inesperada al decodificar registros almacenados.
    #[error("internal data integrity error: {message}")]
    Internal {
        /// Detalle seguro sin coordenadas ni identificadores de usuario.
        message: String,
    },
}

/// Proveedor de hora UTC del servidor (permite pruebas deterministas sin reloj real).
pub trait Clock: Send + Sync {
    /// Devuelve la hora UTC actual del servidor.
    fn now(&self) -> DateTime<Utc>;
}

/// Implementación productiva de [`Clock`] basada en `Utc::now()`.
#[derive(Debug, Clone, Copy, Default)]
pub struct SystemClock;

impl Clock for SystemClock {
    fn now(&self) -> DateTime<Utc> {
        Utc::now()
    }
}

/// Puerto criptográfico para transformar un `device_id` validado en su [`DeviceHash`] irreversible.
pub trait DeviceHasher: Send + Sync {
    /// Calcula el hash de 32 bytes con sal secreta del servidor.
    fn hash(&self, device_id: &str) -> Result<DeviceHash, CryptoError>;
}

/// Resultado determinista de resolver una ubicación dentro de Venezuela (RF-03).
///
/// Contiene únicamente el hexágono H3 y su centroide geométrico — jamás las coordenadas GPS del usuario.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ResolvedCell {
    /// Celda Uber H3 de resolución 8 (~0,73 km²).
    pub h3_res8: H3IndexRes8,
    /// Celda padre Uber H3 de resolución 7 (~5,16 km²).
    pub h3_res7: H3IndexRes7,
    /// Identificador de la parroquia oficial HDX/OCHA asignada.
    pub parroquia_id: i64,
    /// Identificador del municipio oficial HDX/OCHA asignado.
    pub municipio_id: i64,
    /// Identificador del estado oficial HDX/OCHA asignado.
    pub estado_id: i64,
    /// Centroide geográfico del hexágono H3 Res 8 (nunca el GPS exacto del usuario).
    pub centroide: GeoPoint,
}

/// Puerto geoespacial que convierte un [`LocationInput`] validado en [`ResolvedCell`] (RF-03, RF-04).
pub trait GeoBoundaryResolver: Send + Sync {
    /// Resuelve la ubicación verificando pertenencia territorial a Venezuela (incluyendo tolerancia costera).
    fn resolve(
        &self,
        location: LocationInput,
    ) -> BoxFuture<'_, Result<ResolvedCell, ApplicationError>>;
}

/// Comando de persistencia de un reporte de caída eléctrica (sin GPS exacto ni `device_id` crudo).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PersistOutageCommand {
    /// Celda H3 Res 8 resuelta junto con su jerarquía administrativa venezolana.
    pub cell: ResolvedCell,
    /// Hash irreversible de 32 bytes del dispositivo anónimo.
    pub device_hash: DeviceHash,
    /// Origen de ubicación declarado (`gps` o `manual`).
    pub location_origin: LocationOrigin,
    /// Hora declarada efectiva del corte (ya validada y normalizada en dominio).
    pub hora_declarada_at: DateTime<Utc>,
    /// Hora de recepción del reporte en el servidor.
    pub received_at: DateTime<Utc>,
    /// Franja habitual normalizada en ASCII (opcional).
    pub franja_habitual: Option<FranjaHabitual>,
    /// Tiempo estimado de restablecimiento en horas dentro de `[1, 24]` (opcional).
    pub tiempo_estimado_horas: Option<f64>,
}

/// Resultado de persistir atómicamente un reporte de caída eléctrica.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PersistedOutage {
    /// Estado materializado vigente de la celda tras procesar el evento.
    pub state: CellStateRecord,
    /// Episodio al que quedó asociado el evento en `reportes_eventos`.
    pub event_episodio_id: i64,
    /// `true` si el reporte se almacenó solo como antecedente histórico retroactivo (RF-10).
    pub solo_historico: bool,
    /// `true` si `celdas_h3_estado` fue creada o modificada por esta operación.
    pub state_changed: bool,
}

/// Comando de persistencia de un reporte de restablecimiento (sin GPS exacto ni `device_id` crudo).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PersistRestorationCommand {
    /// Celda H3 Res 8 resuelta junto con su jerarquía administrativa venezolana.
    pub cell: ResolvedCell,
    /// Hash irreversible de 32 bytes del dispositivo anónimo.
    pub device_hash: DeviceHash,
    /// Origen de ubicación declarado (`gps` o `manual`).
    pub location_origin: LocationOrigin,
    /// Hora de recepción asignada exclusivamente por el servidor (RF-05).
    pub received_at: DateTime<Utc>,
}

/// Resultado de persistir atómicamente un reporte de restablecimiento eléctrico.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PersistedRestoration {
    /// Estado materializado vigente de la celda tras procesar el evento.
    pub state: CellStateRecord,
    /// Episodio al que quedó asociado el evento en `reportes_eventos`.
    pub event_episodio_id: i64,
    /// `true` si este reporte provocó el paso efectivo hacia `con_luz`.
    pub transitioned_to_con_luz: bool,
    /// `true` si `celdas_h3_estado` fue creada o modificada por esta operación.
    pub state_changed: bool,
}

/// Puerto de persistencia atómica de reportes y estados de celdas H3 Res 8 (RF-06..RF-11).
pub trait ReportRepository: Send + Sync {
    /// Registra un reporte de caída evaluando cooldown, TTL inmediato y consenso en transacción atómica.
    fn record_outage(
        &self,
        cmd: PersistOutageCommand,
    ) -> BoxFuture<'_, Result<PersistedOutage, ApplicationError>>;

    /// Registra un reporte de restablecimiento evaluando cooldown, TTL inmediato y consenso en transacción atómica.
    fn record_restoration(
        &self,
        cmd: PersistRestorationCommand,
    ) -> BoxFuture<'_, Result<PersistedRestoration, ApplicationError>>;
}

/// Puerto de notificación para invalidar cachés de lectura cuando cambia el estado del mapa.
pub trait StateInvalidator: Send + Sync {
    /// Invalida todas las vistas cacheadas del mapa y avanza la versión global de estado.
    fn invalidate_map_state(&self);

    /// Notifica que la celda `h3_res8` registró un cambio o evento activo que invalida vistas cacheadas.
    fn invalidate_cell(&self, _h3_res8: H3IndexRes8) {
        self.invalidate_map_state();
    }
}

/// Implementación sin efecto de [`StateInvalidator`] útil para pruebas unitarias aisladas.
#[derive(Debug, Clone, Copy, Default)]
pub struct NoopStateInvalidator;

impl StateInvalidator for NoopStateInvalidator {
    fn invalidate_map_state(&self) {}
}

/// Puerto de expiración por lotes de celdas H3 Res 8 cuyo TTL de 12 h ha vencido (RF-09).
pub trait TtlExpirationRepository: Send + Sync {
    /// Materializa hasta `limit` celdas vencidas (`expiracion_ttl_at <= now`) hacia `con_luz`
    /// (`origen_resolucion = ttl_automatico`) sin bloquear escrituras concurrentes.
    fn expire_batch(
        &self,
        now: DateTime<Utc>,
        limit: u32,
    ) -> BoxFuture<'_, Result<u64, ApplicationError>>;
}

/// Nivel administrativo oficial (HDX/OCHA) para consultas agregadas del mapa.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum AdminLevel {
    /// Nivel estatal (tabla `estados`).
    Estado,
    /// Nivel municipal (tabla `municipios`).
    Municipio,
    /// Nivel parroquial (tabla `parroquias`).
    Parroquia,
}

/// Fila materializada de `celdas_h3_estado` leída para construir el nivel `h3_res8`.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct StoredH3CellRow {
    /// Celda Uber H3 de resolución 8.
    pub h3_res8: H3IndexRes8,
    /// Celda padre Uber H3 de resolución 7.
    pub h3_res7: H3IndexRes7,
    /// Identificador de parroquia oficial asignada.
    pub parroquia_id: i64,
    /// Identificador de municipio oficial asignado.
    pub municipio_id: i64,
    /// Identificador de estado oficial asignado.
    pub estado_id: i64,
    /// Estado almacenado (antes de evaluar consistencia TTL on-read).
    pub state: CellStateRecord,
}

/// Fila agregada por celda padre `h3_res7` ya evaluada con TTL inmediato on-read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AggregatedH3Res7Row {
    /// Celda padre Uber H3 de resolución 7.
    pub h3_res7: H3IndexRes7,
    /// Cantidad efectiva de celdas hijas Res 8 en `sin_luz_confirmado`.
    pub sin_luz_confirmado: u32,
    /// Cantidad efectiva de celdas hijas Res 8 en `sin_luz_probable`.
    pub sin_luz_probable: u32,
    /// Cantidad efectiva de celdas hijas Res 8 en `con_luz`.
    pub con_luz: u32,
    /// Marca temporal más reciente entre las celdas hijas del grupo.
    pub ultima_actualizacion_at: DateTime<Utc>,
    /// Próxima expiración TTL más temprana entre las celdas activas del grupo (para coherencia de caché).
    pub earliest_next_ttl: Option<DateTime<Utc>>,
}

/// Fila agregada para un territorio administrativo (`estado`, `municipio`, `parroquia`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AggregatedTerritoryRow {
    /// Identificador numérico interno del territorio.
    pub id: i64,
    /// Código oficial HDX/OCHA (`pcode`).
    pub pcode: String,
    /// Nombre oficial del territorio.
    pub nombre: String,
    /// Cantidad efectiva de celdas H3 Res 8 en `sin_luz_confirmado`.
    pub sin_luz_confirmado: u32,
    /// Cantidad efectiva de celdas H3 Res 8 en `sin_luz_probable`.
    pub sin_luz_probable: u32,
    /// Cantidad efectiva de celdas H3 Res 8 en `con_luz`.
    pub con_luz: u32,
    /// Marca temporal más reciente entre sus celdas con datos (`None` si `sin_datos`).
    pub ultima_actualizacion_at: Option<DateTime<Utc>>,
    /// Próxima expiración TTL más temprana entre sus celdas en falla activa.
    pub earliest_next_ttl: Option<DateTime<Utc>>,
}

/// Puerto de consulta de estado eléctrico agregado del mapa (RF-09, RF-13).
pub trait MapQueryRepository: Send + Sync {
    /// Obtiene las celdas H3 Res 8 existentes cuyo centroide intersecta `bbox`.
    fn fetch_h3_res8_in_bbox(
        &self,
        bbox: BoundingBox,
    ) -> BoxFuture<'_, Result<Vec<StoredH3CellRow>, ApplicationError>>;

    /// Obtiene el agregado por `h3_res7` de las celdas en `bbox` evaluando TTL inmediato contra `now`.
    fn fetch_h3_res7_in_bbox(
        &self,
        bbox: BoundingBox,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<Vec<AggregatedH3Res7Row>, ApplicationError>>;

    /// Obtiene los territorios administrativos (país completo o filtrados por `bbox`) con su
    /// agregado eléctrico evaluando TTL inmediato contra `now`.
    fn fetch_admin_territories(
        &self,
        level: AdminLevel,
        bbox: Option<BoundingBox>,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<Vec<AggregatedTerritoryRow>, ApplicationError>>;
}

/// Entrada cacheada de una respuesta compacta de `/api/v1/map/state` (RF-09, RF-13, RF-16).
#[derive(Debug, Clone)]
pub struct MapCacheEntry {
    /// Versión global de estado con la que se construyó la entrada.
    pub state_version: u64,
    /// Etiqueta `ETag` compacta y determinista lista para cabecera HTTP.
    pub etag: String,
    /// Cuerpo JSON ya serializado compartido por referencia (`Arc<[u8]>`).
    pub body_json: std::sync::Arc<[u8]>,
    /// Instante más próximo en el que alguna celda activa de esta respuesta vencerá por TTL.
    ///
    /// Si `now >= earliest_next_ttl`, la entrada se descarta automáticamente para garantizar
    /// consistencia inmediata on-read incluso con caché caliente.
    pub earliest_next_ttl: Option<DateTime<Utc>>,
}

/// Puerto de caché de corta duración e invalidación versionada para consultas del mapa.
pub trait MapCache: StateInvalidator {
    /// Retorna la versión atómica vigente del estado del mapa.
    fn state_version(&self) -> u64;

    /// Retorna la entrada cacheada si sigue vigente para `state_version` y `now < earliest_next_ttl`.
    fn get(&self, key: &str, now: DateTime<Utc>) -> BoxFuture<'_, Option<MapCacheEntry>>;

    /// Almacena una entrada cacheada únicamente si su `state_version` coincide con la versión vigente.
    fn insert(&self, key: String, entry: MapCacheEntry) -> BoxFuture<'_, ()>;

    /// Duración de `Cache-Control: public, max-age=<secs>` anunciada a clientes HTTP.
    fn max_age_secs(&self) -> u64;
}

/// Conteos explícitos de celdas H3 Res 8 con datos dentro de una unidad agregada (RF-13, RF-15).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct AggregatedCounts {
    /// Celdas en estado efectivo `sin_luz_confirmado`.
    pub sin_luz_confirmado: u32,
    /// Celdas en estado efectivo `sin_luz_probable`.
    pub sin_luz_probable: u32,
    /// Celdas en estado efectivo `con_luz`.
    pub con_luz: u32,
    /// Suma total de celdas con datos (`sin_luz_confirmado + sin_luz_probable + con_luz`).
    pub celdas_con_datos: u32,
}

/// Tipo de elemento de la capa referencial de infraestructura eléctrica (OpenInfraMap / OSM, RF-14).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum InfrastructureKind {
    /// Subestación eléctrica (`power=substation`).
    Substation,
    /// Línea de transmisión eléctrica (`power=line`).
    Line,
}

impl InfrastructureKind {
    /// Representación canónica en `snake_case`.
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Substation => "substation",
            Self::Line => "line",
        }
    }
}

impl fmt::Display for InfrastructureKind {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

impl FromStr for InfrastructureKind {
    type Err = DomainError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s {
            "substation" => Ok(Self::Substation),
            "line" => Ok(Self::Line),
            _ => Err(DomainError::validation(
                "tipo",
                "infrastructure tipo must be one of: substation, line",
            )),
        }
    }
}

/// Elemento compacto de la capa referencial OpenInfraMap/OSM (RF-14).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct InfrastructureItem {
    /// Identificador numérico interno del registro.
    pub id: i64,
    /// Clave estable OSM (`node/...`, `way/...`, `relation/...`).
    pub osm_key: String,
    /// Tipo de infraestructura (`substation` o `line`).
    pub tipo: InfrastructureKind,
    /// Nombre legible de la subestación o línea, si está disponible.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub nombre: Option<String>,
    /// Tensión nominal declarada en OSM (ej. `230000`, `69000`), si está disponible.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub voltaje: Option<String>,
    /// Operador declarado en OSM (ej. `CORPOELEC`), si está disponible.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub operador: Option<String>,
    /// Geometría GeoJSON compacta (`ST_AsGeoJSON(geom, 5)`).
    pub geometry: serde_json::Value,
}

/// Puerto desacoplado de consulta de la capa referencial OpenInfraMap (RF-14).
pub trait InfrastructureRepository: Send + Sync {
    /// Lista subestaciones y líneas eléctricas de Venezuela que intersectan `bbox`.
    fn list_in_bbox(
        &self,
        bbox: BoundingBox,
    ) -> BoxFuture<'_, Result<Vec<InfrastructureItem>, ApplicationError>>;
}

/// Resumen de un Estado venezolano con ubicación de referencia y estado eléctrico agregado (RF-15).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EstadoSummary {
    /// Identificador numérico interno del estado.
    pub id: i64,
    /// Código oficial HDX/OCHA (`pcode`).
    pub pcode: String,
    /// Nombre oficial del estado.
    pub nombre: String,
    /// Punto representativo interior (`ST_PointOnSurface`).
    pub centroide: GeoPoint,
    /// Celda H3 de resolución 8 asociada al punto representativo.
    pub h3_index: H3IndexRes8,
    /// Estado eléctrico predominante agregado (aplicando TTL inmediato).
    pub estado: CellStatus,
    /// Conteos explícitos por estado efectivo.
    pub conteos: AggregatedCounts,
    /// Porcentaje de afectación redondeado a 2 decimales (`0.0` si `celdas_con_datos == 0`).
    pub porcentaje_afectacion: f64,
    /// Marca temporal más reciente de actualización eléctrica (`None` si `sin_datos`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ultima_actualizacion: Option<DateTime<Utc>>,
}

/// Resumen de un Municipio venezolano con ubicación de referencia y estado eléctrico agregado (RF-15).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MunicipioSummary {
    /// Identificador numérico interno del municipio.
    pub id: i64,
    /// Código oficial HDX/OCHA (`pcode`).
    pub pcode: String,
    /// Identificador del estado padre.
    pub estado_id: i64,
    /// Nombre oficial del municipio.
    pub nombre: String,
    /// Punto representativo interior (`ST_PointOnSurface`).
    pub centroide: GeoPoint,
    /// Celda H3 de resolución 8 asociada al punto representativo.
    pub h3_index: H3IndexRes8,
    /// Estado eléctrico predominante agregado (aplicando TTL inmediato).
    pub estado: CellStatus,
    /// Conteos explícitos por estado efectivo.
    pub conteos: AggregatedCounts,
    /// Porcentaje de afectación redondeado a 2 decimales (`0.0` si `celdas_con_datos == 0`).
    pub porcentaje_afectacion: f64,
    /// Marca temporal más reciente de actualización eléctrica (`None` si `sin_datos`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ultima_actualizacion: Option<DateTime<Utc>>,
}

/// Resumen de una Parroquia venezolana con ubicación de referencia y estado eléctrico agregado (RF-15).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ParroquiaSummary {
    /// Identificador numérico interno de la parroquia.
    pub id: i64,
    /// Código oficial HDX/OCHA (`pcode`).
    pub pcode: String,
    /// Identificador del municipio padre.
    pub municipio_id: i64,
    /// Identificador del estado padre.
    pub estado_id: i64,
    /// Nombre oficial de la parroquia.
    pub nombre: String,
    /// Punto representativo interior (`ST_PointOnSurface`).
    pub centroide: GeoPoint,
    /// Celda H3 de resolución 8 asociada al punto representativo.
    pub h3_index: H3IndexRes8,
    /// Estado eléctrico predominante agregado (aplicando TTL inmediato).
    pub estado: CellStatus,
    /// Conteos explícitos por estado efectivo.
    pub conteos: AggregatedCounts,
    /// Porcentaje de afectación redondeado a 2 decimales (`0.0` si `celdas_con_datos == 0`).
    pub porcentaje_afectacion: f64,
    /// Marca temporal más reciente de actualización eléctrica (`None` si `sin_datos`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ultima_actualizacion: Option<DateTime<Utc>>,
}

/// Sector/urbanización OSM con jerarquía administrativa y estado eléctrico derivado (RF-15).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SectorItem {
    /// Identificador numérico interno del sector OSM.
    pub id: i64,
    /// Clave estable OSM (`node/...`, `way/...`, `relation/...`).
    pub osm_key: String,
    /// Nombre legible del sector o urbanización.
    pub nombre: String,
    /// Clasificación OSM (`suburb`, `neighbourhood`, `quarter`).
    pub tipo_lugar: String,
    /// `true` si proviene de un polígono OSM; `false` si es un nodo puntual.
    pub es_poligono: bool,
    /// Punto representativo interior (nodo OSM o `ST_PointOnSurface` del polígono).
    pub centroide: GeoPoint,
    /// Celda H3 de resolución 8 asociada al punto representativo.
    pub h3_index: H3IndexRes8,
    /// Identificador de la parroquia oficial asignada.
    pub parroquia_id: i64,
    /// Nombre oficial de la parroquia asignada.
    pub parroquia_nombre: String,
    /// Identificador del municipio oficial asignado.
    pub municipio_id: i64,
    /// Nombre oficial del municipio asignado.
    pub municipio_nombre: String,
    /// Identificador del estado oficial asignado.
    pub estado_id: i64,
    /// Nombre oficial del estado asignado.
    pub estado_nombre: String,
    /// Estado eléctrico derivado (por `h3_res8_ref` en nodos o intersección de celdas en polígonos).
    pub estado: CellStatus,
    /// Conteos explícitos de celdas H3 Res 8 con datos que sustentan el estado derivado.
    pub conteos: AggregatedCounts,
    /// Porcentaje de afectación redondeado a 2 decimales (`0.0` si `celdas_con_datos == 0`).
    pub porcentaje_afectacion: f64,
    /// Marca temporal más reciente de actualización eléctrica (`None` si `sin_datos`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ultima_actualizacion: Option<DateTime<Utc>>,
}

/// Nivel territorial al que corresponde un resultado de `GET /api/v1/sectors/search` (RF-15).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SearchResultLevel {
    /// Sector o urbanización proveniente de OpenStreetMap.
    Sector,
    /// Parroquia oficial HDX/OCHA.
    Parroquia,
    /// Municipio oficial HDX/OCHA.
    Municipio,
    /// Estado oficial HDX/OCHA.
    Estado,
}

impl SearchResultLevel {
    /// Representación canónica en `snake_case`.
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Sector => "sector",
            Self::Parroquia => "parroquia",
            Self::Municipio => "municipio",
            Self::Estado => "estado",
        }
    }
}

impl fmt::Display for SearchResultLevel {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

impl FromStr for SearchResultLevel {
    type Err = DomainError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s {
            "sector" => Ok(Self::Sector),
            "parroquia" => Ok(Self::Parroquia),
            "municipio" => Ok(Self::Municipio),
            "estado" => Ok(Self::Estado),
            _ => Err(DomainError::validation(
                "nivel",
                "search result nivel must be one of: sector, parroquia, municipio, estado",
            )),
        }
    }
}

/// Resultado unificado de la búsqueda difusa `GET /api/v1/sectors/search` (RF-15).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SectorSearchItem {
    /// Identificador numérico interno de la entidad en su tabla correspondiente.
    pub id: i64,
    /// Nivel territorial del resultado (`sector`, `parroquia`, `municipio`, `estado`).
    pub nivel: SearchResultLevel,
    /// Nombre legible de la entidad.
    pub nombre: String,
    /// Clasificación OSM (`suburb`, `neighbourhood`, `quarter`), presente cuando `nivel == sector`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tipo_lugar: Option<String>,
    /// `true` si el sector es polígono y `false` si es nodo, presente cuando `nivel == sector`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub es_poligono: Option<bool>,
    /// Punto representativo interior de referencia.
    pub centroide: GeoPoint,
    /// Celda H3 de resolución 8 asociada al punto representativo.
    pub h3_index: H3IndexRes8,
    /// Identificador de la parroquia asociada (presente en `sector` y `parroquia`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub parroquia_id: Option<i64>,
    /// Nombre oficial de la parroquia asociada (presente en `sector` y `parroquia`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub parroquia_nombre: Option<String>,
    /// Identificador del municipio asociado (presente en `sector`, `parroquia` y `municipio`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub municipio_id: Option<i64>,
    /// Nombre oficial del municipio asociado (presente en `sector`, `parroquia` y `municipio`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub municipio_nombre: Option<String>,
    /// Identificador del estado oficial asociado.
    pub estado_id: i64,
    /// Nombre oficial del estado asociado.
    pub estado_nombre: String,
    /// Estado eléctrico derivado o agregado actual (aplicando TTL inmediato).
    pub estado: CellStatus,
    /// Conteos explícitos de celdas H3 Res 8 con datos que sustentan el estado.
    pub conteos: AggregatedCounts,
    /// Porcentaje de afectación redondeado a 2 decimales (`0.0` si `celdas_con_datos == 0`).
    pub porcentaje_afectacion: f64,
    /// Marca temporal más reciente de actualización eléctrica (`None` si `sin_datos`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ultima_actualizacion: Option<DateTime<Utc>>,
}

/// Respuesta paginada genérica compacta (RF-15).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PaginatedResponse<T> {
    /// Elementos de la página solicitada.
    pub items: Vec<T>,
    /// Número de página actual (base 1).
    pub page: u32,
    /// Tamaño máximo de página solicitado (`1..=50`).
    pub limit: u32,
    /// Cantidad total de coincidencias disponibles en todas las páginas.
    pub total: u64,
}

/// Puerto de navegación jerárquica territorial y búsqueda difusa de sectores (RF-15).
pub trait SectorSearchRepository: Send + Sync {
    /// Lista todos los estados de Venezuela con su estado eléctrico agregado evaluado contra `now`.
    fn list_estados(
        &self,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<Vec<EstadoSummary>, ApplicationError>>;

    /// Lista los municipios de `estado_id` (`Ok(None)` si `estado_id` no existe).
    fn list_municipios_by_estado(
        &self,
        estado_id: i64,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<Option<Vec<MunicipioSummary>>, ApplicationError>>;

    /// Lista las parroquias de `municipio_id` (`Ok(None)` si `municipio_id` no existe).
    fn list_parroquias_by_municipio(
        &self,
        municipio_id: i64,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<Option<Vec<ParroquiaSummary>>, ApplicationError>>;

    /// Lista los sectores OSM de `parroquia_id` (`Ok(None)` si `parroquia_id` no existe).
    fn list_sectores_by_parroquia(
        &self,
        parroquia_id: i64,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<Option<Vec<SectorItem>>, ApplicationError>>;

    /// Ejecuta búsqueda difusa (`pg_trgm` + `unaccent`) paginada evaluando estado eléctrico contra `now`.
    fn search_sectors(
        &self,
        query: &str,
        page: u32,
        limit: u32,
        now: DateTime<Utc>,
    ) -> BoxFuture<'_, Result<PaginatedResponse<SectorSearchItem>, ApplicationError>>;
}
