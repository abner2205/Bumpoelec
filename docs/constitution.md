# Constitución del Proyecto Bumpoelec

Este documento establece los principios técnicos, arquitectónicos y de alcance no negociables para **Bumpoelec** (aplicación móvil para reportar y visualizar fallas del servicio eléctrico en Venezuela). Todo agente (Coordinator, Planner, Implementer, Reviewer) y colaborador humano debe apegarse a estas directrices.

---

## 1. Stack Tecnológico Base

- **Aplicación Móvil (Frontend)**: **Flutter (Dart)** con null-safety estricto, orientada inicialmente a **Android / Google Play Store** (con arquitectura preparada para futura expansión a iOS).
- **Motor de Mapas y Cartografía**: **MapLibre Native** (`maplibre` en Flutter) + mapa base vectorial gratuito (**OpenFreeMap** y/o **Protomaps `.pmtiles`** de Venezuela alojado en almacenamiento estático sin egress como Cloudflare R2).
- **Backend / API**: **Rust** con `Axum`, `Tokio`, `SQLx` y `h3o` (índice espacial hexagonal Uber H3 puro en Rust), optimizado para bajo consumo de RAM/CPU bajo picos súbitos de tráfico en apagones masivos.
- **Persistencia y Datos Geoespaciales**: **PostgreSQL + PostGIS** (con `pg_trgm` para búsqueda difusa de sectores/parroquias y caché en memoria con `moka` en el servidor).
- **Fuentes Geográficas de Delimitación (Modelo Híbrido)**:
  - **Hexágonos Uber H3**: Resolución 8 (~0,73 km², nivel sector/urbanización) y Resolución 7 (~5,16 km², nivel zona/parroquia).
  - **Límites Administrativos Oficiales**: **HDX / UN OCHA COD-AB Venezuela** (25 Estados, 336 Municipios, 1.135 Parroquias) y respaldo GADM.
  - **Sectores y Toponimia**: Extracto de **OpenStreetMap (Geofabrik Venezuela)** (`place=suburb|neighbourhood|quarter`).
  - **Infraestructura Eléctrica de Referencia**: Capa `power=substation` y `power=line` derivada de **OpenInfraMap / OSM**.
- **Monetización (Google Play Store)**:
  - **AdMob App Open Ad** (`google_mobile_ads`): estrictamente 1 anuncio al arranque en frío.
  - **Google Play Billing** (`in_app_purchase`): compra única no consumible (`remove_ads`) para eliminar anuncios de forma permanente.
- **Pruebas Automatizadas**:
  - Backend: `cargo test --manifest-path backend/Cargo.toml` (pruebas unitarias de dominio + integración con PostgreSQL/PostGIS).
  - Móvil: `flutter test` en `mobile/` (pruebas unitarias, de estado y de widgets).

---

## 2. Delimitaciones Iniciales del Proyecto (MVP vs. Fuera de Alcance)

### A. Alcance del MVP
1. **Mapa interactivo de estado eléctrico en Venezuela**: Visualización por niveles de zoom (Estado → Municipio/Parroquia → Hexágono H3/Sector) con estados claros (`con_luz`, `sin_luz_probable`, `sin_luz_confirmado`, `sin_datos`) y capa referencial opcional de subestaciones (OpenInfraMap/OSM).
2. **Reporte de caída de servicio**:
   - Hora actual del reporte o una hora específica seleccionada por el usuario.
   - Indicación de franja habitual de cortes (`mañana`, `tarde`, `noche` o `irregular`).
   - Tiempo estimado de restablecimiento (opcional).
3. **Reporte de restablecimiento**: Permite al usuario confirmar que regresó el servicio en su zona y actualizar el estado del sector/celda.
4. **Motor de Auto-Restablecimiento por TTL**: Si una celda/sector no recibe confirmación de restablecimiento ni nuevos reportes de caída tras un umbral configurable (por defecto **12 horas**), el sistema transiciona automáticamente el estado para evitar un mapa perpetuamente "sin luz".
5. **Resiliencia ante baja conectividad y anti-spam**:
   - Identificador anónimo de dispositivo (sin registro obligatorio), *rate limiting* por ventana temporal y consenso mínimo para elevar severidad.
   - Caché local de catálogo de sectores y cola de reintento ligero para conexiones móviles intermitentes.
6. **Monetización no intrusiva**: 1 App Open Ad al inicio + pago único para quitar anuncios permanentemente.

### B. Fuera de Alcance Inicial (Post-MVP)
- Registro obligatorio con correo/contraseña, perfiles sociales o comentarios abiertos/chat.
- Notificaciones push masivas personalizadas por sector.
- Publicación inmediata en Apple App Store (aunque el código Flutter se mantendrá limpio para habilitarlo a futuro).
- Integración oficial con sistemas internos de CORPOELEC (no existe API pública oficial).

---

## 3. Principios y Reglas No Negociables

### A. Rendimiento y Gestión de Ejecución
1. **Operaciones no bloqueantes**: Toda operación de E/S, red, disco o geolocalización debe ser asíncrona (`Tokio` en Rust, `async`/`await` en Flutter) sin bloquear el hilo principal ni la fluidez del mapa.
2. **Eficiencia bajo picos de apagón**: El backend Rust debe servir el estado del mapa desde consultas indexadas / caché en memoria con payloads compactos (y cero consultas espaciales pesadas por cada request de lectura).
3. **Liberación de recursos**: Controladores de mapa, suscripciones de ubicación, timers, conexiones de BD y objetos de anuncios deben liberarse explícitamente (`dispose` / `Drop`).

### B. Integridad de Datos, Privacidad y Seguridad
1. **Privacidad por diseño**: Las coordenadas exactas del usuario solo se usan para resolver su celda H3 y parroquia; nunca se publican coordenadas exactas de reportes individuales en la API pública.
2. **Operaciones atómicas y validadas**: Ningún reporte, transición de estado ni validación de compra debe dejar estados parciales; validar estrictamente límites geográficos de Venezuela, rangos horarios (sin fechas futuras ni excesivamente antiguas) y aislar la base de datos de pruebas.
3. **Evolución segura del esquema**: Todo cambio en el modelo de datos PostgreSQL/PostGIS debe gestionarse con migraciones SQL verificables en `backend/migrations/`.
4. **Cero secretos en Git**: Nunca versionar `.env`, llaves de firma Android (`.jks`), claves de servicio de Google Play ni IDs de producción sensibles sin gestión de entorno.

### C. Arquitectura y Separación de Responsabilidades
- Mantener límites estrictos entre dominio puro (reglas H3, consenso, TTL de 12 h), casos de uso, infraestructura (`SQLx`/PostGIS/HTTP) e interfaz Flutter.
- Toda regla de negocio (cálculo de estado, expiración TTL, anti-spam, parseo de franjas horarias) debe poder probarse de forma automatizada sin depender de una UI gráfica ni de servicios externos en vivo.
- **Cumplimiento de Google Play y AdMob**: Al confirmarse el SKU `remove_ads`, el cliente debe suprimir completamente la inicialización/exhibición de anuncios. Nunca mostrar anuncios intersticiales encadenados al App Open Ad.

---

## 4. Estándares del Flujo de Trabajo (SDD)

- **Cero código sin spec aprobada**: Salvo correcciones menores puntuales (`/feature`), toda nueva funcionalidad inicia con una especificación EARS en `specs/NNN-nombre/spec.md`.
- **Compilación Limpia**: No se aceptan entregas con errores ni advertencias críticas:
  - Backend: `cargo check --manifest-path backend/Cargo.toml --all-targets` y `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings`.
  - Móvil: `flutter analyze` y `flutter build apk --debug` dentro de `mobile/`.
- **Pruebas Automatizadas**: Toda regla de negocio y flujo crítico debe estar cubierto por pruebas ejecutables con `cargo test --manifest-path backend/Cargo.toml` y/o `flutter test` en `mobile/`.
- **Integración Continua con GitHub (Ramas + PR)**: Ningún cambio se sube directo a `main`. Todo cambio aprobado por el Reviewer y el usuario debe consolidarse en su rama (`feat/NNN-nombre` o `fix/descripcion`) con un commit semántico (`feat`, `fix`, `docs`, `refactor`, `chore`), subirse con `git push -u origin <rama>` e integrarse a `main` mediante **Pull Request**.
