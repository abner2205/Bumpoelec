//! Tipos fuertes y newtypes del dominio geoespacial y eléctrico de Bumpoelec.

use std::fmt;
use std::str::FromStr;

use h3o::{CellIndex, LatLng, Resolution};
use serde::{Deserialize, Deserializer, Serialize, Serializer};

use crate::domain::error::DomainError;

/// Punto geográfico validado en coordenadas WGS84 (`lat` en `[-90, 90]`, `lng` en `[-180, 180]`).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct GeoPoint {
    /// Latitud WGS84 en grados decimales.
    pub lat: f64,
    /// Longitud WGS84 en grados decimales.
    pub lng: f64,
}

impl GeoPoint {
    /// Crea y valida un punto WGS84 asegurando valores finitos y dentro de rango.
    pub fn new(lat: f64, lng: f64) -> Result<Self, DomainError> {
        if !lat.is_finite() || !(-90.0..=90.0).contains(&lat) {
            return Err(DomainError::validation(
                "lat",
                "lat must be a finite number between -90 and 90",
            ));
        }
        if !lng.is_finite() || !(-180.0..=180.0).contains(&lng) {
            return Err(DomainError::validation(
                "lng",
                "lng must be a finite number between -180 and 180",
            ));
        }
        Ok(Self { lat, lng })
    }
}

/// Índice hexagonal Uber H3 validado de resolución 8 (~0,73 km², nivel sector).
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct H3IndexRes8(CellIndex);

impl H3IndexRes8 {
    /// Construye un índice H3 Res 8 a partir de su representación `u64`.
    pub fn try_from_u64(raw: u64) -> Result<Self, DomainError> {
        let cell = CellIndex::try_from(raw)
            .map_err(|_| DomainError::validation("h3_index", "invalid H3 cell index"))?;
        Self::from_cell(cell)
    }

    /// Construye un índice H3 Res 8 a partir de su representación `i64` almacenada en PostgreSQL `BIGINT`.
    pub fn try_from_i64(raw: i64) -> Result<Self, DomainError> {
        let raw_u64 = u64::try_from(raw)
            .map_err(|_| DomainError::validation("h3_index", "H3 cell index cannot be negative"))?;
        Self::try_from_u64(raw_u64)
    }

    /// Construye un índice H3 Res 8 a partir de un [`CellIndex`] verificando su resolución.
    pub fn from_cell(cell: CellIndex) -> Result<Self, DomainError> {
        if cell.resolution() != Resolution::Eight {
            return Err(DomainError::validation(
                "h3_index",
                "h3_index must be a valid H3 resolution 8 cell",
            ));
        }
        Ok(Self(cell))
    }

    /// Calcula la celda H3 de resolución 8 que contiene un punto WGS84 válido.
    pub fn from_point(point: GeoPoint) -> Result<Self, DomainError> {
        let lat_lng = LatLng::new(point.lat, point.lng)
            .map_err(|_| DomainError::validation("coords", "coordinates are not valid WGS84"))?;
        Ok(Self(lat_lng.to_cell(Resolution::Eight)))
    }

    /// Retorna el [`CellIndex`] subyacente.
    pub const fn as_cell(self) -> CellIndex {
        self.0
    }

    /// Retorna la representación entera `u64` del índice H3.
    pub fn as_u64(self) -> u64 {
        u64::from(self.0)
    }

    /// Retorna la representación entera `i64` compatible con PostgreSQL `BIGINT`.
    ///
    /// Los índices H3 de 64 bits mantienen el bit más significativo en 0.
    pub fn as_i64(self) -> i64 {
        u64::from(self.0) as i64
    }

    /// Devuelve la celda padre de resolución 7 asociada a esta celda Res 8.
    pub fn parent_res7(self) -> Result<H3IndexRes7, DomainError> {
        let parent = self.0.parent(Resolution::Seven).ok_or_else(|| {
            DomainError::validation("h3_index", "unable to resolve H3 Res 7 parent")
        })?;
        H3IndexRes7::from_cell(parent)
    }

    /// Devuelve el centroide geográfico WGS84 del hexágono H3 (nunca el GPS del usuario).
    pub fn centroid(self) -> GeoPoint {
        let lat_lng = LatLng::from(self.0);
        GeoPoint {
            lat: lat_lng.lat(),
            lng: lat_lng.lng(),
        }
    }
}

impl fmt::Display for H3IndexRes8 {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.0)
    }
}

impl FromStr for H3IndexRes8 {
    type Err = DomainError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        let cell = CellIndex::from_str(s)
            .map_err(|_| DomainError::validation("h3_index", "invalid H3 hex string"))?;
        Self::from_cell(cell)
    }
}

impl Serialize for H3IndexRes8 {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        serializer.serialize_str(&self.to_string())
    }
}

impl<'de> Deserialize<'de> for H3IndexRes8 {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        let raw = String::deserialize(deserializer)?;
        Self::from_str(&raw).map_err(serde::de::Error::custom)
    }
}

/// Índice hexagonal Uber H3 validado de resolución 7 (~5,16 km², nivel zona).
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct H3IndexRes7(CellIndex);

impl H3IndexRes7 {
    /// Construye un índice H3 Res 7 a partir de su representación `u64`.
    pub fn try_from_u64(raw: u64) -> Result<Self, DomainError> {
        let cell = CellIndex::try_from(raw)
            .map_err(|_| DomainError::validation("h3_res7", "invalid H3 cell index"))?;
        Self::from_cell(cell)
    }

    /// Construye un índice H3 Res 7 a partir de su representación `i64` almacenada en PostgreSQL `BIGINT`.
    pub fn try_from_i64(raw: i64) -> Result<Self, DomainError> {
        let raw_u64 = u64::try_from(raw)
            .map_err(|_| DomainError::validation("h3_res7", "H3 cell index cannot be negative"))?;
        Self::try_from_u64(raw_u64)
    }

    /// Construye un índice H3 Res 7 a partir de un [`CellIndex`] verificando su resolución.
    pub fn from_cell(cell: CellIndex) -> Result<Self, DomainError> {
        if cell.resolution() != Resolution::Seven {
            return Err(DomainError::validation(
                "h3_res7",
                "h3_res7 must be a valid H3 resolution 7 cell",
            ));
        }
        Ok(Self(cell))
    }

    /// Calcula la celda H3 de resolución 7 que contiene un punto WGS84 válido.
    pub fn from_point(point: GeoPoint) -> Result<Self, DomainError> {
        let lat_lng = LatLng::new(point.lat, point.lng)
            .map_err(|_| DomainError::validation("coords", "coordinates are not valid WGS84"))?;
        Ok(Self(lat_lng.to_cell(Resolution::Seven)))
    }

    /// Retorna el [`CellIndex`] subyacente.
    pub const fn as_cell(self) -> CellIndex {
        self.0
    }

    /// Retorna la representación entera `u64` del índice H3.
    pub fn as_u64(self) -> u64 {
        u64::from(self.0)
    }

    /// Retorna la representación entera `i64` compatible con PostgreSQL `BIGINT`.
    pub fn as_i64(self) -> i64 {
        u64::from(self.0) as i64
    }

    /// Devuelve el centroide geográfico WGS84 del hexágono H3 Res 7.
    pub fn centroid(self) -> GeoPoint {
        let lat_lng = LatLng::from(self.0);
        GeoPoint {
            lat: lat_lng.lat(),
            lng: lat_lng.lng(),
        }
    }
}

impl fmt::Display for H3IndexRes7 {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.0)
    }
}

impl FromStr for H3IndexRes7 {
    type Err = DomainError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        let cell = CellIndex::from_str(s)
            .map_err(|_| DomainError::validation("h3_res7", "invalid H3 hex string"))?;
        Self::from_cell(cell)
    }
}

impl Serialize for H3IndexRes7 {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        serializer.serialize_str(&self.to_string())
    }
}

impl<'de> Deserialize<'de> for H3IndexRes7 {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        let raw = String::deserialize(deserializer)?;
        Self::from_str(&raw).map_err(serde::de::Error::custom)
    }
}

/// Estado eléctrico de una celda H3 o de una entidad territorial agregada.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CellStatus {
    /// Sin historial de reportes registrados.
    SinDatos,
    /// Servicio eléctrico activo (por consenso comunitario o expiración TTL).
    ConLuz,
    /// Posible falla reportada por un primer dispositivo.
    SinLuzProbable,
    /// Falla confirmada por al menos dos dispositivos distintos en ventana de 45 min.
    SinLuzConfirmado,
}

impl CellStatus {
    /// Rango numérico de severidad (`sin_luz_confirmado > sin_luz_probable > con_luz > sin_datos`).
    pub const fn severity(self) -> u8 {
        match self {
            Self::SinDatos => 0,
            Self::ConLuz => 1,
            Self::SinLuzProbable => 2,
            Self::SinLuzConfirmado => 3,
        }
    }

    /// Retorna el estado de mayor severidad entre dos estados.
    pub const fn max_severity(self, other: Self) -> Self {
        if self.severity() >= other.severity() {
            self
        } else {
            other
        }
    }

    /// Indica si el estado corresponde a un episodio de falla activa.
    pub const fn is_outage(self) -> bool {
        matches!(self, Self::SinLuzProbable | Self::SinLuzConfirmado)
    }

    /// Representación canónica en `snake_case`.
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::SinDatos => "sin_datos",
            Self::ConLuz => "con_luz",
            Self::SinLuzProbable => "sin_luz_probable",
            Self::SinLuzConfirmado => "sin_luz_confirmado",
        }
    }
}

impl fmt::Display for CellStatus {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

impl FromStr for CellStatus {
    type Err = DomainError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s {
            "sin_datos" => Ok(Self::SinDatos),
            "con_luz" => Ok(Self::ConLuz),
            "sin_luz_probable" => Ok(Self::SinLuzProbable),
            "sin_luz_confirmado" => Ok(Self::SinLuzConfirmado),
            _ => Err(DomainError::validation(
                "estado",
                "estado must be one of: sin_datos, con_luz, sin_luz_probable, sin_luz_confirmado",
            )),
        }
    }
}

/// Origen mediante el cual una celda alcanzó el estado `con_luz`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ResolutionOrigin {
    /// Restablecimiento confirmado por reportes comunitarios.
    Comunitario,
    /// Restablecimiento automático tras cumplirse el TTL de 12 horas.
    TtlAutomatico,
}

impl ResolutionOrigin {
    /// Representación canónica en `snake_case`.
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Comunitario => "comunitario",
            Self::TtlAutomatico => "ttl_automatico",
        }
    }
}

impl fmt::Display for ResolutionOrigin {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

impl FromStr for ResolutionOrigin {
    type Err = DomainError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s {
            "comunitario" => Ok(Self::Comunitario),
            "ttl_automatico" => Ok(Self::TtlAutomatico),
            _ => Err(DomainError::validation(
                "origen_resolucion",
                "origen_resolucion must be one of: comunitario, ttl_automatico",
            )),
        }
    }
}

/// Tipo de evento reportado por un usuario.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ReportKind {
    /// Reporte de caída del servicio eléctrico.
    Caida,
    /// Reporte de retorno del servicio eléctrico.
    Restablecimiento,
}

impl ReportKind {
    /// Representación canónica en `snake_case`.
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Caida => "caida",
            Self::Restablecimiento => "restablecimiento",
        }
    }
}

impl fmt::Display for ReportKind {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

impl FromStr for ReportKind {
    type Err = DomainError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s {
            "caida" => Ok(Self::Caida),
            "restablecimiento" => Ok(Self::Restablecimiento),
            _ => Err(DomainError::validation(
                "tipo",
                "tipo must be one of: caida, restablecimiento",
            )),
        }
    }
}

/// Origen de la ubicación enviada en un reporte ciudadano.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum LocationOrigin {
    /// Coordenadas obtenidas por GPS del dispositivo.
    Gps,
    /// Referencia seleccionada manualmente en mapa o catálogo territorial.
    Manual,
}

impl LocationOrigin {
    /// Representación canónica en `snake_case`.
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Gps => "gps",
            Self::Manual => "manual",
        }
    }
}

impl fmt::Display for LocationOrigin {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

impl FromStr for LocationOrigin {
    type Err = DomainError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s {
            "gps" => Ok(Self::Gps),
            "manual" => Ok(Self::Manual),
            _ => Err(DomainError::validation(
                "origen",
                "origen must be one of: gps, manual",
            )),
        }
    }
}

/// Franja habitual de cortes eléctricos en formato canónico ASCII.
///
/// El orden de declaración coincide con el orden alfabético canónico usado
/// en el desempate determinista de RF-13: `irregular < manana < noche < tarde`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum FranjaHabitual {
    /// Cortes sin horario fijo o irregular.
    Irregular,
    /// Cortes habituales en la mañana (normaliza `mañana` → `manana`).
    Manana,
    /// Cortes habituales en la noche.
    Noche,
    /// Cortes habituales en la tarde.
    Tarde,
}

impl FranjaHabitual {
    /// Parsea un token de franja habitual normalizando `mañana` a `manana`.
    pub fn parse(raw: &str) -> Result<Self, DomainError> {
        match raw {
            "manana" | "mañana" => Ok(Self::Manana),
            "tarde" => Ok(Self::Tarde),
            "noche" => Ok(Self::Noche),
            "irregular" => Ok(Self::Irregular),
            _ => Err(DomainError::validation(
                "franja_habitual",
                "franja_habitual must be one of: manana, mañana, tarde, noche, irregular",
            )),
        }
    }

    /// Índice determinista en orden alfabético canónico (`0..4`).
    pub const fn canonical_index(self) -> usize {
        match self {
            Self::Irregular => 0,
            Self::Manana => 1,
            Self::Noche => 2,
            Self::Tarde => 3,
        }
    }

    /// Representación canónica ASCII.
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Irregular => "irregular",
            Self::Manana => "manana",
            Self::Noche => "noche",
            Self::Tarde => "tarde",
        }
    }
}

impl fmt::Display for FranjaHabitual {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

impl FromStr for FranjaHabitual {
    type Err = DomainError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        Self::parse(s)
    }
}

impl<'de> Deserialize<'de> for FranjaHabitual {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        let raw = String::deserialize(deserializer)?;
        Self::parse(&raw).map_err(serde::de::Error::custom)
    }
}

/// Ubicación validada y discriminada según el contrato de RF-03 y RF-04.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum LocationInput {
    /// Coordenadas GPS validadas (solo existen en memoria transitoria; jamás se persisten).
    GpsCoords(GeoPoint),
    /// Coordenadas de un punto seleccionado manualmente en el mapa.
    ManualCoords(GeoPoint),
    /// Celda H3 Res 8 seleccionada manualmente.
    ManualH3(H3IndexRes8),
    /// Identificador positivo de un sector/urbanización OSM.
    ManualSector(i64),
    /// Identificador positivo de una parroquia oficial HDX/OCHA.
    ManualParroquia(i64),
}

impl LocationInput {
    /// Retorna el origen (`gps` o `manual`) correspondiente a esta ubicación.
    pub const fn origin(&self) -> LocationOrigin {
        match self {
            Self::GpsCoords(_) => LocationOrigin::Gps,
            Self::ManualCoords(_)
            | Self::ManualH3(_)
            | Self::ManualSector(_)
            | Self::ManualParroquia(_) => LocationOrigin::Manual,
        }
    }
}

/// Nivel territorial de consulta del mapa eléctrico (`GET /api/v1/map/state`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum MapLevel {
    /// Agregación nacional por Estado (25 estados).
    #[serde(rename = "estado")]
    Estado,
    /// Agregación por Municipio (336 municipios).
    #[serde(rename = "municipio")]
    Municipio,
    /// Agregación por Parroquia (1.135 parroquias).
    #[serde(rename = "parroquia")]
    Parroquia,
    /// Agregación por hexágono Uber H3 de resolución 7.
    #[serde(rename = "h3_res7")]
    H3Res7,
    /// Detalle de hexágono Uber H3 de resolución 8.
    #[serde(rename = "h3_res8")]
    H3Res8,
}

impl MapLevel {
    /// Indica si este nivel exige `bbox` obligatorio con límite de área.
    pub const fn requires_bbox(self) -> bool {
        matches!(self, Self::H3Res7 | Self::H3Res8)
    }

    /// Indica si este nivel omite por defecto celdas `sin_datos`.
    pub const fn omits_sin_datos(self) -> bool {
        matches!(self, Self::H3Res7 | Self::H3Res8)
    }

    /// Representación canónica en query/JSON.
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Estado => "estado",
            Self::Municipio => "municipio",
            Self::Parroquia => "parroquia",
            Self::H3Res7 => "h3_res7",
            Self::H3Res8 => "h3_res8",
        }
    }
}

impl fmt::Display for MapLevel {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

impl FromStr for MapLevel {
    type Err = DomainError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s {
            "estado" => Ok(Self::Estado),
            "municipio" => Ok(Self::Municipio),
            "parroquia" => Ok(Self::Parroquia),
            "h3_res7" => Ok(Self::H3Res7),
            "h3_res8" => Ok(Self::H3Res8),
            _ => Err(DomainError::validation(
                "level",
                "level must be one of: estado, municipio, parroquia, h3_res7, h3_res8",
            )),
        }
    }
}

/// Rectángulo geográfico WGS84 (`min_lng, min_lat, max_lng, max_lat`).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct BoundingBox {
    /// Longitud mínima (oeste) en `[-180, 180]`.
    pub min_lng: f64,
    /// Latitud mínima (sur) en `[-90, 90]`.
    pub min_lat: f64,
    /// Longitud máxima (este) en `[-180, 180]`.
    pub max_lng: f64,
    /// Latitud máxima (norte) en `[-90, 90]`.
    pub max_lat: f64,
}

impl BoundingBox {
    /// Calcula el área del rectángulo en grados cuadrados (`deg^2`).
    pub fn area_deg_sq(&self) -> f64 {
        (self.max_lng - self.min_lng) * (self.max_lat - self.min_lat)
    }

    /// Parsea un `bbox` en formato CSV `"min_lng,min_lat,max_lng,max_lat"` sin imponer aún límite de área.
    pub fn parse_csv(raw: &str) -> Result<Self, DomainError> {
        let mut parts = raw.split(',');
        let min_lng = parse_bbox_coord(parts.next(), "min_lng")?;
        let min_lat = parse_bbox_coord(parts.next(), "min_lat")?;
        let max_lng = parse_bbox_coord(parts.next(), "max_lng")?;
        let max_lat = parse_bbox_coord(parts.next(), "max_lat")?;

        if parts.next().is_some() {
            return Err(DomainError::validation(
                "bbox",
                "bbox must contain exactly 4 comma-separated numbers: min_lng,min_lat,max_lng,max_lat",
            ));
        }

        Ok(Self {
            min_lng,
            min_lat,
            max_lng,
            max_lat,
        })
    }
}

fn parse_bbox_coord(part: Option<&str>, name: &'static str) -> Result<f64, DomainError> {
    let raw = part.ok_or_else(|| {
        DomainError::validation(
            "bbox",
            "bbox must contain exactly 4 comma-separated numbers: min_lng,min_lat,max_lng,max_lat",
        )
    })?;
    raw.trim().parse::<f64>().map_err(|_| {
        DomainError::validation(
            "bbox",
            format!("bbox coordinate '{name}' is not a valid number"),
        )
    })
}

/// Límites máximos configurables de área de *bounding box* en grados².
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BboxLimits {
    /// Área máxima permitida para consultas `h3_res8` (por defecto `0.5°²`).
    pub max_area_h3_res8: f64,
    /// Área máxima permitida para consultas `h3_res7` (por defecto `12.0°²`).
    pub max_area_h3_res7: f64,
    /// Área máxima permitida para consultas de infraestructura (por defecto `4.0°²`).
    pub max_area_infrastructure: f64,
}

impl Default for BboxLimits {
    fn default() -> Self {
        Self {
            max_area_h3_res8: 0.5,
            max_area_h3_res7: 12.0,
            max_area_infrastructure: 4.0,
        }
    }
}

/// Ámbito sobre el que se valida un *bounding box* (nivel del mapa o capa de infraestructura).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BboxScope {
    /// Consulta del estado eléctrico del mapa (`GET /api/v1/map/state`).
    MapLevel(MapLevel),
    /// Consulta de capa referencial eléctrica (`GET /api/v1/map/infrastructure`).
    Infrastructure,
}

/// Métricas del episodio de falla eléctrico activo en una celda H3 Res 8 (RF-13).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct EpisodeMetrics {
    /// Cantidad total de reportes de caída contabilizados en el episodio activo.
    pub reportes_episodio_count: u32,
    /// Franja habitual predominante en formato canónico ASCII.
    pub franja_predominante: Option<FranjaHabitual>,
    /// Mediana de `tiempo_estimado_horas` entre las muestras del episodio activo.
    pub tiempo_estimado_mediana: Option<f64>,
    /// Cantidad de reportes con `tiempo_estimado_horas` informado en el episodio activo.
    pub tiempo_estimado_muestras: u32,
}

impl EpisodeMetrics {
    /// Métricas vacías usadas al crear o reiniciar un episodio (ej. al pasar a `con_luz`).
    pub const fn empty() -> Self {
        Self {
            reportes_episodio_count: 0,
            franja_predominante: None,
            tiempo_estimado_mediana: None,
            tiempo_estimado_muestras: 0,
        }
    }
}

/// Métricas agregadas de estado eléctrico para un territorio o celda padre H3 Res 7 (RF-13, RF-15).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct AggregatedTerritoryMetrics {
    /// Estado predominante derivado por severidad máxima.
    pub estado: CellStatus,
    /// Cantidad de celdas H3 Res 8 en estado `sin_luz_confirmado`.
    pub sin_luz_confirmado: u32,
    /// Cantidad de celdas H3 Res 8 en estado `sin_luz_probable`.
    pub sin_luz_probable: u32,
    /// Cantidad de celdas H3 Res 8 en estado `con_luz`.
    pub con_luz: u32,
    /// Total de celdas con datos (`sin_luz_confirmado + sin_luz_probable + con_luz`).
    pub celdas_con_datos: u32,
    /// Porcentaje de afectación redondeado a 2 decimales (`0.0` si `celdas_con_datos == 0`).
    pub porcentaje_afectacion: f64,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn geo_point_accepts_valid_wgs84_and_boundaries() {
        assert!(GeoPoint::new(10.4806, -66.9036).is_ok());
        assert!(GeoPoint::new(-90.0, -180.0).is_ok());
        assert!(GeoPoint::new(90.0, 180.0).is_ok());
    }

    #[test]
    fn geo_point_rejects_out_of_range_and_non_finite() {
        assert!(GeoPoint::new(90.0001, -66.9).is_err());
        assert!(GeoPoint::new(-90.0001, -66.9).is_err());
        assert!(GeoPoint::new(10.5, 180.0001).is_err());
        assert!(GeoPoint::new(10.5, -180.0001).is_err());
        assert!(GeoPoint::new(f64::NAN, -66.9).is_err());
        assert!(GeoPoint::new(10.5, f64::INFINITY).is_err());
        assert!(GeoPoint::new(f64::NEG_INFINITY, -66.9).is_err());
    }

    #[test]
    fn h3_res8_and_res7_roundtrip_and_parent_conversion() {
        let caracas = GeoPoint::new(10.4806, -66.9036).expect("valid Caracas coords");
        let res8 = H3IndexRes8::from_point(caracas).expect("valid res8");
        let res7 = res8.parent_res7().expect("res8 has res7 parent");

        assert_eq!(H3IndexRes8::from_str(&res8.to_string()), Ok(res8));
        assert_eq!(H3IndexRes8::try_from_u64(res8.as_u64()), Ok(res8));
        assert_eq!(H3IndexRes8::try_from_i64(res8.as_i64()), Ok(res8));

        assert_eq!(H3IndexRes7::from_str(&res7.to_string()), Ok(res7));
        assert_eq!(H3IndexRes7::try_from_u64(res7.as_u64()), Ok(res7));
        assert_eq!(H3IndexRes7::try_from_i64(res7.as_i64()), Ok(res7));

        let centroid = res8.centroid();
        assert!((centroid.lat - caracas.lat).abs() < 0.05);
        assert!((centroid.lng - caracas.lng).abs() < 0.05);

        // JSON serialization roundtrips cleanly as hex string.
        let json8 = serde_json::to_string(&res8).expect("serialize res8");
        let parsed8: H3IndexRes8 = serde_json::from_str(&json8).expect("deserialize res8");
        assert_eq!(parsed8, res8);

        let json7 = serde_json::to_string(&res7).expect("serialize res7");
        let parsed7: H3IndexRes7 = serde_json::from_str(&json7).expect("deserialize res7");
        assert_eq!(parsed7, res7);
    }

    #[test]
    fn h3_types_reject_wrong_resolution_and_invalid_strings() {
        let caracas = GeoPoint::new(10.4806, -66.9036).expect("valid coords");
        let res8 = H3IndexRes8::from_point(caracas).expect("res8");
        let res7 = res8.parent_res7().expect("res7");

        // Resolution mismatch must be rejected on string, integer and JSON deserialization.
        assert!(H3IndexRes8::from_str(&res7.to_string()).is_err());
        assert!(H3IndexRes8::try_from_u64(res7.as_u64()).is_err());
        assert!(H3IndexRes7::from_str(&res8.to_string()).is_err());
        assert!(H3IndexRes7::try_from_u64(res8.as_u64()).is_err());

        let json_res7 = serde_json::to_string(&res7).expect("serialize res7");
        assert!(serde_json::from_str::<H3IndexRes8>(&json_res7).is_err());

        // Malformed inputs.
        assert!(H3IndexRes8::from_str("").is_err());
        assert!(H3IndexRes8::from_str("not-an-h3-index").is_err());
        assert!(H3IndexRes8::try_from_u64(0).is_err());
        assert!(H3IndexRes8::try_from_i64(-1).is_err());
    }

    #[test]
    fn franja_habitual_normalizes_manana_and_preserves_canonical_order() {
        assert_eq!(FranjaHabitual::parse("manana"), Ok(FranjaHabitual::Manana));
        assert_eq!(FranjaHabitual::parse("mañana"), Ok(FranjaHabitual::Manana));
        assert_eq!(FranjaHabitual::parse("tarde"), Ok(FranjaHabitual::Tarde));
        assert_eq!(FranjaHabitual::parse("noche"), Ok(FranjaHabitual::Noche));
        assert_eq!(
            FranjaHabitual::parse("irregular"),
            Ok(FranjaHabitual::Irregular)
        );

        assert!(FranjaHabitual::parse("madrugada").is_err());
        assert!(FranjaHabitual::parse("MANANA").is_err());
        assert!(FranjaHabitual::parse("").is_err());

        // JSON deserialization normalizes `mañana` and serialization outputs ASCII `manana`.
        let deserialized: FranjaHabitual =
            serde_json::from_str("\"mañana\"").expect("mañana should deserialize");
        assert_eq!(deserialized, FranjaHabitual::Manana);
        assert_eq!(
            serde_json::to_string(&deserialized).expect("serialize franja"),
            "\"manana\""
        );

        // Canonical alphabetical order for RF-13 tie-break.
        assert!(FranjaHabitual::Irregular < FranjaHabitual::Manana);
        assert!(FranjaHabitual::Manana < FranjaHabitual::Noche);
        assert!(FranjaHabitual::Noche < FranjaHabitual::Tarde);
    }

    #[test]
    fn enums_serialize_matching_openapi_contract() {
        assert_eq!(
            serde_json::to_string(&CellStatus::SinLuzConfirmado).expect("json"),
            "\"sin_luz_confirmado\""
        );
        assert_eq!(
            serde_json::to_string(&ResolutionOrigin::TtlAutomatico).expect("json"),
            "\"ttl_automatico\""
        );
        assert_eq!(
            serde_json::to_string(&ReportKind::Restablecimiento).expect("json"),
            "\"restablecimiento\""
        );
        assert_eq!(
            serde_json::to_string(&LocationOrigin::Gps).expect("json"),
            "\"gps\""
        );
        assert_eq!(
            serde_json::to_string(&MapLevel::H3Res7).expect("json"),
            "\"h3_res7\""
        );
        assert_eq!(
            serde_json::to_string(&MapLevel::H3Res8).expect("json"),
            "\"h3_res8\""
        );
        assert_eq!(MapLevel::from_str("h3_res8"), Ok(MapLevel::H3Res8));
        assert!(MapLevel::H3Res8.requires_bbox());
        assert!(MapLevel::H3Res7.omits_sin_datos());
        assert!(!MapLevel::Estado.requires_bbox());
        assert!(!MapLevel::Parroquia.omits_sin_datos());

        // Severity ordering, outage flags, and FromStr parsing.
        assert_eq!(
            CellStatus::SinDatos.max_severity(CellStatus::ConLuz),
            CellStatus::ConLuz
        );
        assert_eq!(
            CellStatus::ConLuz.max_severity(CellStatus::SinLuzProbable),
            CellStatus::SinLuzProbable
        );
        assert_eq!(
            CellStatus::SinLuzProbable.max_severity(CellStatus::SinLuzConfirmado),
            CellStatus::SinLuzConfirmado
        );
        assert!(CellStatus::SinLuzProbable.is_outage());
        assert!(CellStatus::SinLuzConfirmado.is_outage());
        assert!(!CellStatus::ConLuz.is_outage());
        assert!(!CellStatus::SinDatos.is_outage());

        assert_eq!(CellStatus::from_str("con_luz"), Ok(CellStatus::ConLuz));
        assert!(CellStatus::from_str("unknown").is_err());
        assert_eq!(
            ResolutionOrigin::from_str("comunitario"),
            Ok(ResolutionOrigin::Comunitario)
        );
        assert!(ResolutionOrigin::from_str("manual").is_err());
        assert_eq!(ReportKind::from_str("caida"), Ok(ReportKind::Caida));
        assert!(ReportKind::from_str("other").is_err());
        assert_eq!(
            LocationOrigin::from_str("manual"),
            Ok(LocationOrigin::Manual)
        );
        assert!(LocationOrigin::from_str("wifi").is_err());

        let gps = LocationInput::GpsCoords(GeoPoint {
            lat: 10.48,
            lng: -66.90,
        });
        assert_eq!(gps.origin(), LocationOrigin::Gps);
        assert_eq!(
            LocationInput::ManualSector(1).origin(),
            LocationOrigin::Manual
        );
    }

    #[test]
    fn bounding_box_csv_parsing_and_area() {
        let bbox = BoundingBox::parse_csv("-66.98,10.42,-66.80,10.55").expect("valid csv");
        assert!((bbox.min_lng - (-66.98)).abs() < f64::EPSILON);
        assert!((bbox.max_lat - 10.55).abs() < f64::EPSILON);
        assert!((bbox.area_deg_sq() - (0.18 * 0.13)).abs() < 1e-12);

        assert!(BoundingBox::parse_csv("-66.98,10.42,-66.80").is_err());
        assert!(BoundingBox::parse_csv("-66.98,10.42,-66.80,10.55,1.0").is_err());
        assert!(BoundingBox::parse_csv("a,b,c,d").is_err());
    }
}
