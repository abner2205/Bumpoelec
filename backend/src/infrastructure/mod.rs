//! Capa de infraestructura de Bumpoelec (PostgreSQL/PostGIS, caché, worker TTL, criptografía e ingesta territorial).

pub mod cache;
pub mod crypto;
pub mod db;
pub mod geo_resolver;
pub mod infra_repo;
pub mod ingestion;
pub mod map_repo;
pub mod report_repo;
pub mod sector_repo;
pub mod ttl_job;
