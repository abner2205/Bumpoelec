# Especificación: 004 - Buscador Jerárquico/Difuso de Sectores y Base de Monetización Desactivada

**Estado:** Aprobada
**Fecha:** 2026-12-20

## 1. Propósito y Contexto

- **Qué**: Incorporar en la aplicación móvil dos capacidades desacopladas, operando estrictamente dentro de `mobile/lib/` y consumiendo al 100 % el contrato público vigente (`backend/openapi.yaml`, cero cambios en el servidor, sin nuevas dependencias nativas de anuncios/facturación ni cambios en `AndroidManifest.xml`):
  1. **Buscador difuso y navegador jerárquico de sectores** (Estado → Municipio → Parroquia → Sector) con caché local dedicado y acotado (LRU/TTL), búsquedas recientes privadas, paginación bajo demanda, presentación accesible del estado eléctrico agregado e integración directa con la cámara del mapa, la ficha inferior de inspección única, el guardián global de modales y el flujo de reportes ciudadanos.
  2. **Capa desacoplada de monetización no intrusiva presente pero desactivada por defecto** mediante *feature flag* de compilación (`MONETIZATION_ENABLED=false`), implementada únicamente con contratos/puertos Dart e implementaciones *no-op* en `mobile/lib/core/monetization/`, lista para conectar los plugins nativos en una futura spec cuando se habilite **1 AdMob App Open Ad en arranque en frío** y la compra única no consumible **`remove_ads`** de **Google Play Billing**.
- **Por qué**:
  - En Venezuela muchos usuarios desean consultar rápidamente el estado eléctrico de una urbanización, parroquia o ciudad donde viven familiares o a la que se dirigen, sin necesidad de arrastrar ni hacer zoom manualmente sobre todo el mapa nacional ni depender de GPS.
  - Respecto a la monetización, el desarrollador opera desde Venezuela y activará cobros y anuncios únicamente cuando resuelva una cuenta bancaria receptora compatible con *payouts* de Google Play / AdMob. Mantener los adaptadores nativos fuera de `pubspec.yaml` y la capa Dart tras un *feature flag* apagado por defecto garantiza hoy cero regresiones, cero impacto en Seguridad de Datos, cero tráfico a terceros y cero riesgo de *crashes* pre-Dart.
- **Delimitación de alcance de esta spec (`004`)**:
  - **Incluye**:
    - Consumo estricto de los 5 endpoints de `Territories` y `Sectors` ya definidos en `backend/openapi.yaml`.
    - Búsqueda difusa con normalización, umbral mínimo de longitud, tope máximo de longitud, *debounce*, descarte de respuestas fuera de orden, deduplicación y paginación bajo demanda (`limit=20`).
    - Navegador jerárquico paso a paso (**Estado → Municipio → Parroquia → Sector**) respetando el orden del servidor, con métricas agregadas y navegación de regreso.
    - Caché local dedicado y acotado (TTL/LRU, aislado de `LocalMapCache`) y lista local de búsquedas/accesos recientes (sin GPS del usuario ni `device_id`, excluida de *Android Auto Backup*).
    - Integración con el mapa (modelo explícito de selección sin `pcode` obligatorio, encuadre por `centroide` con zooms numéricos alineados a `ZoomLevelResolver`, ficha única sin apilar hojas y guardián global de modal único) y con el flujo de reportes (soporte de `sector_id` en `ReportLocationSpec` y `QueuedReportItem` con compatibilidad hacia atrás `schema_version = 1`).
    - Accesibilidad WCAG AA y manejo estructurado de errores HTTP (`400`, `404`, `408`, `429`, otros `4xx`, `5xx`, *timeout*, sin conexión y `200 OK` malformado) en español.
    - Capa Dart de monetización en `mobile/lib/core/monetization/` (configuración `--dart-define`, puertos `AppOpenAdClient` y `BillingClient`, orquestador, persistencia local del *entitlement* `remove_ads`, entrada discreta en UI condicionada al flag y adaptadores *no-op* por defecto), más el contrato de configuración y pasos de activación futura.
  - **Fuera de alcance en esta spec**:
    - Cualquier modificación, nuevo campo, nuevo endpoint o cambio en `backend/` o `backend/openapi.yaml`.
    - **Incorporar los plugins nativos `google_mobile_ads` o `in_app_purchase` en `mobile/pubspec.yaml` o modificar `mobile/android/app/src/main/AndroidManifest.xml`** (diferido íntegramente a una futura spec de activación).
    - Validación en servidor de recibos/tokens de compra de Google Play (limitación conocida: verificación solo cliente en esta spec).
    - Notificaciones push, favoritos/suscripciones persistidas en la nube, cuentas de usuario o perfiles.
    - Anuncios intersticiales, *banners*, anuncios recompensados o cualquier formato adicional al App Open Ad único de arranque en frío.
    - Publicación o integración con Apple App Store / StoreKit.
    - Activación real de monetización en producción, alta de IDs productivos de AdMob o configuración de cuenta bancaria/Google Play Console.

## 2. Requisitos Funcionales (EARS)

### A. Buscador Difuso de Sectores y Territorios

- **RF-01 (Acceso al buscador, exclusividad modal global y ciclo de vida visual)**:
  - **RF-01.1**: El sistema DEBERÁ ofrecer en la pantalla principal del mapa un acceso claro y siempre alcanzable para abrir el buscador/navegador de sectores dentro de `MapControlsOverlay` (barra de acciones `_ActionButtonsBar` en la zona superior, compartiendo `Wrap` responsive junto a los botones de infraestructura, refresco y ubicación). MIENTRAS `MONETIZATION_ENABLED` sea `true`, la entrada discreta de monetización también se integrará en esa misma barra o menú superior compacto sin desbordar ni cubrir `MapAttributionBar` en altura compacta (`< 520 dp`), manteniendo siempre `>= 48 × 48 dp` de área táctil.
  - **RF-01.2**: El buscador/navegador de sectores y la hoja discreta de monetización (cuando `MONETIZATION_ENABLED == true`) DEBERÁN integrarse en el **mismo guardián global de modal único** de `MapScreen` (`_hasAnyModalOpenOrOpening` o su generalización) junto con `ReportModalSheet`, `PendingReportsSheet` y el bloqueo durante `isPickingManualPin`, impidiendo abrir más de una hoja modal simultáneamente ante toques repetidos o eventos concurrentes.
  - **RF-01.3**: La vista del buscador DEBERÁ permitir alternar con claridad entre la **búsqueda difusa** y la **navegación jerárquica** dentro de la misma hoja, instanciar y mantener `TextEditingController` y `FocusNode` persistentes **fuera de `LayoutBuilder`** (en el `State` contenedor) para preservar foco y texto escrito ante rotación, cambio de tamaño o *split-screen*, y liberar explícitamente temporizadores de *debounce*, controladores, nodos de foco y solicitudes lógicas pendientes en `dispose()`.

- **RF-02 (Normalización, consultas cortas, *debounce* y descarte de respuestas fuera de orden)**:
  - **RF-02.1**: Antes de evaluar la longitud, disparar peticiones o generar claves de caché, el sistema DEBERÁ normalizar la consulta `q` aplicando `trim()` y colapsando secuencias de espacios en blanco consecutivos a un único espacio. La entrada del cliente DEBERÁ imponer un tope máximo de **`100` caracteres** tras normalización (impidiendo exceder dicho límite con aviso discreto en español si el usuario pega texto más largo).
  - **RF-02.2**: CUANDO la consulta normalizada esté vacía o tenga longitud estrictamente menor a **`2` caracteres**, el sistema NO DEBERÁ disparar ninguna petición HTTP hacia `GET /api/v1/sectors/search`; en su lugar DEBERÁ mostrar el estado inicial con las **búsquedas y accesos recientes locales** (si existen) y el acceso a la navegación jerárquica.
  - **RF-02.3**: CUANDO el usuario modifique la consulta alcanzando `>= 2` caracteres normalizados (`<= 100`), el sistema DEBERÁ esperar un ***debounce* de `300 ms`** antes de invocar `GET /api/v1/sectors/search?q=<consulta_codificada>&page=1&limit=20`.
  - **RF-02.4**: SI el usuario altera la consulta, la borra (`< 2` caracteres) o cierra el buscador mientras existe una petición en vuelo, ENTONCES el sistema DEBERÁ descartar cualquier respuesta tardía o fuera de orden (*stale response*) mediante control de secuencia o cancelación lógica, garantizando que únicamente se muestren resultados correspondientes a la consulta vigente.
  - **RF-02.5**: El sistema DEBERÁ mostrar en cada resultado de búsqueda: nombre, nivel territorial (`Estado`, `Municipio`, `Parroquia` o `Sector`, incluyendo `tipo_lugar` cuando esté presente para `sector`), subtítulo jerárquico **sin repetir el nombre propio ni `estado_nombre` en `nivel == estado`**:
    - `estado` → sin subtítulo padre (solo etiqueta de nivel `Estado`).
    - `municipio` → `estado_nombre`.
    - `parroquia` → `municipio_nombre · estado_nombre`.
    - `sector` → `parroquia_nombre · municipio_nombre · estado_nombre`.
    Además, estado eléctrico (`estado`) con diferenciación no solo cromática (texto + icono), `%` de afectación (`porcentaje_afectacion`), conteos resumidos (`conteos`) y fecha/antigüedad de `ultima_actualizacion` (indicando `"Sin datos"` cuando corresponda).

- **RF-03 (Paginación bajo demanda y deduplicación)**:
  - **RF-03.1**: El sistema DEBERÁ solicitar `GET /api/v1/sectors/search` utilizando un tamaño de página fijo de **`limit=20`** (acotado al rango válido `[1, 50]` del contrato).
  - **RF-03.2**: El sistema DEBERÁ deduplicar los resultados acumulados entre páginas usando la clave compuesta **`(nivel, id)`**, conservando la primera aparición recibida, y **detener** la paginación cuando se cumpla **`pageItems.isEmpty || accumulatedRawCount >= total`** (donde `pageItems` son los elementos recibidos en la última página antes de deduplicar y `accumulatedRawCount` el total bruto de ítems entregados por el servidor hasta esa página), evitando bucles infinitos incluso si el servidor repite registros o devuelve menos elementos que `total`.
  - **RF-03.3**: CUANDO no se cumpla la condición de parada y el usuario alcance el final de la lista o pulse `"Cargar más"`, el sistema DEBERÁ solicitar bajo demanda la página siguiente (`page + 1`) manteniendo visibles los resultados ya cargados y evitando solicitudes duplicadas de la misma página mientras haya una carga en vuelo.
  - **RF-03.4**: SI falla la carga de una página adicional (`page > 1`) por error de red, *timeout* o error HTTP, ENTONCES el sistema DEBERÁ conservar los resultados ya cargados, mostrar un mensaje claro de error en español al pie de la lista y ofrecer un botón para reintentar esa misma página sin reiniciar la búsqueda.

### B. Navegador Jerárquico de Territorios

- **RF-04 (Navegación paso a paso Estado → Municipio → Parroquia → Sector)**:
  - **RF-04.1**: El sistema DEBERÁ permitir explorar de forma escalonada la división político-territorial y sectores consumiendo exclusivamente los endpoints existentes:
    - Nivel 1 (**Estados**): `GET /api/v1/territories/estados`
    - Nivel 2 (**Municipios**): `GET /api/v1/territories/estados/{estado_id}/municipios`
    - Nivel 3 (**Parroquias**): `GET /api/v1/territories/municipios/{municipio_id}/parroquias`
    - Nivel 4 (**Sectores**): `GET /api/v1/territories/parroquias/{parroquia_id}/sectores`
  - **RF-04.2**: En cada nivel, el sistema DEBERÁ **respetar exactamente el orden devuelto por el servidor** (sin reordenar localmente), mostrar una ruta de migas de pan (*breadcrumbs*) que refleje el camino seleccionado, permitir retroceder a cualquier nivel superior sin perder innecesariamente datos ya cacheados, y presentar cada elemento con su **estado eléctrico agregado**, **`%` de afectación (`porcentaje_afectacion`)**, desglose de **`conteos`** (`sin_luz_confirmado`, `sin_luz_probable`, `con_luz`, `celdas_con_datos`) y **`ultima_actualizacion`** (o `"Sin datos"` cuando `celdas_con_datos == 0` o falte `ultima_actualizacion`).
  - **RF-04.3**: Para cada elemento de cualquier nivel (Estado, Municipio, Parroquia o Sector), el sistema DEBERÁ ofrecer tanto **descender al siguiente nivel** (cuando existan hijos posibles: `estado`, `municipio`, `parroquia`) como **seleccionar/ver en el mapa** ese territorio o sector directamente.
  - **RF-04.4**: CUANDO una parroquia no devuelva sectores (`items` vacío en `.../sectores`), el sistema DEBERÁ mostrar un estado vacío informativo en español ofreciendo **`"Ver en el mapa"`** o **`"Reportar en esta parroquia"`**; al elegir reportar desde este estado vacío, DEBERÁ ejecutar la secuencia ordenada de cierre de modal definida en `RF-07.1`.

### C. Caché Local Acotado y Búsquedas Recientes

- **RF-05 (Caché local TTL/LRU aislado y recientes tipados privados)**:
  - **RF-05.1**: Dado que los endpoints de `Territories` y `Sectors` no declaran cabeceras `ETag`/`If-None-Match` en `backend/openapi.yaml`, el sistema DEBERÁ mantener un almacén persistido **dedicado y completamente aislado de `LocalMapCache`** (`bumpoelec_map_cache_v1.json`) para evitar desalojos mutuos con el estado del mapa. Este caché territorial/búsqueda (p. ej., `bumpoelec_sectors_cache_v1.json`) DEBERÁ aplicar política LRU con límites estrictos de **máximo `40` entradas** y **máximo `1 MiB` (`1.048.576` bytes UTF-8)** totales, y TTL diferenciados:
    - **Catálogos territoriales** (`estados`, `municipios/{id}`, `parroquias/{id}`, `sectores/{id}`): **TTL de `300 s` (`5 min`)**.
    - **Resultados de búsqueda difusa** (clave normalizada `(q.toLowerCase(), page, limit)`): **TTL de `120 s` (`2 min`)**.
  - **RF-05.2**: CUANDO un catálogo o búsqueda exacta se sirva desde caché vencido tras un fallo de red o *timeout* (modo sin conexión), el sistema DEBERÁ mostrar los datos guardados acompañados de un indicador discreto de **modo sin conexión / antigüedad de los datos**, ofreciendo acción para **`"Reintentar"`** en línea.
  - **RF-05.3**: El sistema DEBERÁ persistir localmente en un registro separado del LRU de respuestas (con tope exacto de **`10` entradas** más recientes, deduplicadas y movidas al frente al reutilizarse) únicamente elementos pertenecientes a uno de estos dos tipos discriminados:
    - **`recent_query`**: texto normalizado (`2..100` caracteres, deduplicado en minúsculas) y marca temporal `used_at`. Al tocarla sin conexión, ejecuta la consulta contra el caché exacto (`page=1, limit=20`); si no existe entrada cacheada, muestra aviso de baja conectividad y botón **`"Reintentar"`**.
    - **`recent_territory`**: referencia agregada pública proveniente del catálogo/servidor (`nivel`, `id`, `nombre`, `tipo_lugar` opcional, jerarquía padre opcional `estado_id`/`estado_nombre`/`municipio_id`/`municipio_nombre`/`parroquia_id`/`parroquia_nombre`, `centroide` público agregado y `used_at`). Al tocarla sin conexión, cierra el buscador, encuadra la cámara en el `centroide` (validado) y abre la ficha indicando modo sin conexión / antigüedad de los datos (o `"Sin datos"` en línea si nunca hubo lectura de estado eléctrico).
    El usuario DEBERÁ poder **eliminar entradas individuales o limpiar todo el historial**; ante corrupción o versión incompatible en disco, el almacenamiento se purgará silenciosamente sin lanzar excepciones.
  - **RF-05.4**: El almacenamiento del caché territorial y de los recientes NO DEBERÁ incluir jamás coordenadas GPS exactas del usuario ni `device_id`, y DEBERÁ permanecer excluido del respaldo automático en la nube del sistema operativo (`android:allowBackup="false"`).
  - **RF-05.5**: El sistema DEBERÁ aplicar un tiempo máximo de espera HTTP de **`10 segundos`** para todas las solicitudes de búsqueda y navegación territorial, y usar codificación segura de parámetros URL para consultas con espacios, acentos o caracteres especiales (p. ej., `Chacaíto`, `23 de Enero`, `O'Higgins`, `a&b=1`).

### D. Integración con el Mapa, Ficha Única y Flujo de Reportes

- **RF-06 (Modelo explícito de selección sin `pcode`, encuadre de cámara y ficha única)**:
  - **RF-06.1**: El sistema DEBERÁ definir un modelo explícito de selección de territorio/sector proveniente del buscador o navegador jerárquico que **no requiera `pcode` obligatorio**, preservando: `nivel` (`estado`, `municipio`, `parroquia`, `sector`), `id` numérico positivo, `nombre`, `tipo_lugar` y `es_poligono` (cuando aplique a `sector`), jerarquía padre disponible (`estado_id`/`estado_nombre`, `municipio_id`/`municipio_nombre`, `parroquia_id`/`parroquia_nombre`), `estado`, `conteos`, `porcentaje_afectacion`, `ultima_actualizacion` opcional y `focusPoint` (`centroide`). Este modelo DEBERÁ integrarse en `MapDetailBottomSheet` y en `MapViewModel.zoomToReportSelection` (con fallback a `focusPoint` para acercar a nivel reportable).
  - **RF-06.2**: CUANDO el usuario seleccione un resultado válido desde la búsqueda difusa, navegador jerárquico o `recent_territory`, el sistema DEBERÁ:
    1. Cerrar el buscador liberando su flag en el guardián global de modales.
    2. Validar que el `centroide` (`lat`, `lng`) sea finito y esté dentro del rango WGS84 (`[-90, 90]`, `[-180, 180]`).
    3. Emitir un comando de cámara centrado en su `centroide` con el zoom exacto correspondiente al nivel (alineado con `ZoomLevelResolver`: umbrales `7.0`, `9.5`, `11.5`, `13.5` con histéresis `±0.3`, y constantes existentes de `MapViewModel`):
       - **`estado`**: zoom **`6.2`** (dentro de `[5.2, 6.7)`, bajo `7.0 - 0.3`).
       - **`municipio`**: zoom **`8.5`** (dentro de `[7.3, 9.2)`, entre `7.0 + 0.3` y `9.5 - 0.3`).
       - **`parroquia`**: zoom **`10.2`** (reutilizando `MapViewModel.zoomForReportParroquia`, dentro de `[9.8, 11.2)`).
       - **`sector`**: zoom **`14.0`** (reutilizando `MapViewModel.zoomForReportH3Res8`, `>= 13.5 + 0.3`).
    4. Mostrar su ficha de estado eléctrico integrándola en el **panel inferior único no apilable** (`MapDetailBottomSheet`), reemplazando cualquier selección previa sin abrir dos hojas superpuestas.
  - **RF-06.3**: SI un resultado seleccionado carece de `centroide` válido, finito o dentro de WGS84, ENTONCES el sistema DEBERÁ **cerrar el buscador**, **abrir la ficha de estado eléctrico** en `MapDetailBottomSheet` **sin mover la cámara** y mostrar un aviso discreto en español indicando que no fue posible centrar el mapa en esa ubicación.
  - **RF-06.4**: La ficha inferior para esta selección DEBERÁ presentar: nombre, nivel (`Estado`, `Municipio`, `Parroquia` o `Sector` + `tipo_lugar` cuando aplique), jerarquía padre formateada según `RF-02.5`, estado eléctrico (`estado`) con icono + texto, `porcentaje_afectacion`, desglose de `conteos` (`sin_luz_confirmado`, `sin_luz_probable`, `con_luz`, `celdas_con_datos`) y `ultima_actualizacion` (o `"Sin datos"`).

- **RF-07 (Integración con reportes ciudadanos, `sector_id`, compatibilidad `schema_version = 1` y secuencia modal)**:
  - **RF-07.1**: CUANDO el usuario pulse la acción de reporte desde la ficha de un elemento seleccionado en el buscador/navegador o desde el estado vacío de una parroquia (`RF-04.4`), el sistema DEBERÁ ejecutar la siguiente **secuencia ordenada de exclusividad modal**:
    1. Cerrar completamente la hoja activa de búsqueda/navegación (si sigue abierta) y esperar la finalización de su cierre de ruta.
    2. Liberar su bandera en el guardián global de modales (`_hasAnyModalOpenOrOpening`).
    3. Invocar `clearSelection()` en el mapa para cerrar la ficha inferior y evitar datos obsoletos o dos hojas superpuestas.
    4. Abrir `ReportModalSheet` respetando las reglas de exclusividad de `origen == "manual"` de `backend/openapi.yaml`:
       - **`sector`**: pasar **`sector_id > 0`** y `sector_nombre` legible en `ReportLocationSpec`.
       - **`parroquia`**: pasar **`parroquia_id > 0`** y `parroquia_nombre` en `ReportLocationSpec`.
       - **Celda `h3_index` directa**: únicamente desde una selección de capa H3 Res 8 del mapa (`H3Res8Selection`).
       - **`estado` o `municipio`**: NO habilitar envío directo de reporte; presentar **`"Acercar para reportar"`** (invocando `zoomToReportSelection`).
  - **RF-07.2**: El sistema **PROHÍBE explícitamente** utilizar `item.h3_index` de `EstadoSummary`, `MunicipioSummary`, `ParroquiaSummary`, `SectorItem` o `SectorSearchItem` como sustituto de `sector_id`/`parroquia_id` o para habilitar reportes en `estado`/`municipio`, **aun cuando la validación local `isValidH3Res8Index` devolviera `true`**.
  - **RF-07.3**: Para soportar reportes de `sector` sin conexión, `QueuedReportItem` y el almacén de cola offline DEBERÁN extenderse cumpliendo:
    - **Exclusividad estricta 1-de-3**: exactamente uno de los campos `h3_index` (Res 8 válido), `parroquia_id > 0` o `sector_id > 0` DEBERÁ estar presente, y los otros dos en `null`.
    - **Privacidad estricta**: prohibido persistir `lat`, `lng` o `device_id`.
    - **Compatibilidad hacia atrás obligatoria**: el lector de cola DEBERÁ continuar aceptando registros existentes **`schema_version = 1`** creados por la Spec `003` (sin campo `sector_id`, interpretado como `null`) **sin purgar los reportes pendientes existentes**.
  - **RF-07.4**: El cooldown local unificado DEBERÁ incorporar la clave **`sector:<sector_id>`** (junto a `h3:<res8>` y `parroquia:<id>`), reconciliándola con el servidor al recibir **`200 OK`** o **`409 REPORT_COOLDOWN_ACTIVE`**: registrar/renovar el cooldown de servidor tanto para `h3:<response_h3_index>` como para `sector:<sector_id>` cuando el reporte haya partido de `sector_id`, y al cancelar/descartar un ítem pendiente liberar únicamente claves con `source == pending` si no queda otro pendiente compartiendo el mismo `(kind, cooldownKey)`.
  - **RF-07.5**: SI al drenar la cola offline un reporte con `sector_id` recibe **`404 NOT_FOUND`** (p. ej., un `sector_id` cacheado que ya no existe en el catálogo del servidor), ENTONCES el sistema NO DEBERÁ reencolarlo ni reintentarlo indefinidamente: DEBERÁ descartarlo de la cola, liberar su cooldown `pending` (si no hay otro pendiente con la misma clave) y mostrar un aviso claro en español al usuario.
  - **RF-07.6**: Al abrir el formulario con una referencia preseleccionada desde el buscador (`sector_id` o `parroquia_id`), el usuario DEBERÁ poder cambiar opcionalmente la ubicación a GPS actual o pin manual antes de confirmar, conservando todas las validaciones, *single-flight*, cooldown y cola offline existentes.

### E. Manejo de Errores y Accesibilidad del Buscador

- **RF-08 (Cobertura HTTP completa, parseo defensivo y estados vacíos)**:
  - **RF-08.1**: El sistema DEBERÁ diferenciar y comunicar en español comprensible (nunca exponiendo cuerpo HTTP crudo, `error.message` del servidor, trazas técnicas ni códigos internos) cada escenario:
    - **`400`**: solicitud/parámetro territorial o de paginación inválido, con mensaje seguro y opción de ajustar la consulta o regresar.
    - **`404`**: territorio padre no encontrado en el catálogo vigente, sugiriendo actualizar el nivel superior.
    - **`408`**: tiempo de espera agotado en el servidor, con mensaje claro y opción de **`"Reintentar"`**.
    - **`429`**: límite temporal de solicitudes alcanzado, indicando esperar un momento antes de reintentar (y usando caché local si existe).
    - **Otros `4xx`** (`401`, `403`, `413`, `415`, etc.): mensaje seguro en español de solicitud no autorizada/no aceptada sin filtrar detalles internos.
    - **Timeout (`10 s`) / Sin conexión**: aviso de baja o nula conectividad mostrando caché local si existe, o estado vacío con botón **`"Reintentar"`** si no hay caché.
    - **`5xx` / envoltorio JSON de `200 OK` inválido** (raíz inválida, ausencia de `items` o, en búsqueda, ausencia/tipo inválido de `page`, `limit` o `total`): mensaje temporal de servicio no disponible con opción de **`"Reintentar"`** sin cerrar la aplicación.
    - **Resultados vacíos**: mensaje claro indicando que no se encontraron coincidencias para la consulta y sugiriendo revisar la ortografía o usar la navegación jerárquica.
  - **RF-08.2**: CUANDO una respuesta `200 OK` posea un envoltorio válido pero uno o varios **ítems individuales dentro de `items`** estén malformados o les falten campos obligatorios, el sistema DEBERÁ **descartar de forma segura únicamente esos ítems** sin tumbar ni vaciar el resto de la lista válida (consistente con `MapStatePayload.tryFromJson`).

- **RF-09 (Accesibilidad WCAG AA en buscador y navegación jerárquica)**:
  - **RF-09.1**: Todos los textos, chips, migas de pan, insignias de estado, contadores y botones del buscador/navegador DEBERÁN cumplir contraste mínimo **WCAG AA (`>= 4,5:1`)** tanto en tema claro como en tema oscuro, y nunca depender únicamente del color para comunicar el estado eléctrico (siempre icono + etiqueta textual).
  - **RF-09.2**: Todos los controles interactivos (abrir buscador, limpiar texto, regresar en jerarquía, entradas de resultado, cargar más, eliminar reciente y cerrar) DEBERÁN contar con áreas táctiles mínimas de **`48 × 48 dp`** y etiquetas semánticas claras para lectores de pantalla.
  - **RF-09.3**: La interfaz DEBERÁ permitir desplazamiento vertical fluido con teclado virtual abierto y escalado de fuente del sistema sin desbordamientos (*overflow*) ni recortes de información crítica.

### F. Monetización Desacoplada y Desactivada por Defecto

- **RF-10 (Configuración explícita, validación y ausencia de plugins nativos en Spec `004`)**:
  - **RF-10.1**: En esta spec (`004`), toda la capa de monetización residirá exclusivamente en **`mobile/lib/core/monetization/`** (configuración `--dart-define`, puertos/interfaces Dart `AppOpenAdClient` y `BillingClient`, orquestador de monetización, persistencia local del *entitlement* `remove_ads`, entrada discreta en UI condicionada al flag y adaptadores *no-op* por defecto). **NO se agregarán `google_mobile_ads` ni `in_app_purchase` a `mobile/pubspec.yaml` ni se modificará `mobile/android/app/src/main/AndroidManifest.xml`**.
  - **RF-10.2**: La configuración `AppConfig` DEBERÁ exponer vía `--dart-define`:
    - **`MONETIZATION_ENABLED`** (booleano, **`false` por defecto**).
    - **`ADMOB_APP_OPEN_AD_UNIT_ID`** (cadena, vacía por defecto).
    - **`REMOVE_ADS_PRODUCT_ID`** (cadena, con ***fallback* obligatorio a `'remove_ads'`** si no se define, llega vacía o contiene únicamente espacios en blanco).
  - **RF-10.3**: Cuando `MONETIZATION_ENABLED` sea `true`, el sistema DEBERÁ validar el formato de `ADMOB_APP_OPEN_AD_UNIT_ID` (patrón `^ca-app-pub-\d{16}/\d{10}$`); si está vacío o no cumple el formato, DEBERÁ omitir de forma segura la carga y exhibición de anuncios sin lanzar excepciones, sin bloquear el arranque y sin afectar la compra/restauración de `remove_ads`.

- **RF-11 (Comportamiento estricto con `MONETIZATION_ENABLED == false`)**:
  - **RF-11.1**: MIENTRAS `MONETIZATION_ENABLED` sea `false` (valor por defecto de esta especificación), el sistema NO DEBERÁ inicializar SDKs de anuncios (AdMob) ni de facturación (Google Play Billing) y utilizará únicamente adaptadores *no-op*.
  - **RF-11.2**: MIENTRAS `MONETIZATION_ENABLED` sea `false`, el sistema NO DEBERÁ emitir ninguna llamada de red hacia servidores de AdMob ni de Google Play Billing.
  - **RF-11.3**: MIENTRAS `MONETIZATION_ENABLED` sea `false`, el sistema NO DEBERÁ cargar ni mostrar ningún anuncio ni en arranque en frío ni en reanudación.
  - **RF-11.4**: MIENTRAS `MONETIZATION_ENABLED` sea `false`, el sistema NO DEBERÁ exponer en la interfaz controles, menús ni botones de pago o `"Quitar anuncios"` / `"Restaurar compras"`.
  - **RF-11.5**: MIENTRAS `MONETIZATION_ENABLED` sea `false`, el APK resultante DEBERÁ garantizar: **`0` *crashes* pre-Dart** (`IllegalStateException` por falta de `APPLICATION_ID`), **`0` fusión de permisos** `com.google.android.gms.permission.AD_ID`, `ACCESS_ADSERVICES_*` o `com.android.vending.BILLING`, **`0` impacto en Seguridad de Datos de Google Play** y **`0` retraso perceptible** en arranque en frío o flujos del mapa/búsqueda/reportes.

- **RF-12 (Contrato del orquestador para `MONETIZATION_ENABLED == true`: App Open Ad)**:
  - **RF-12.1**: DONDE `MONETIZATION_ENABLED` sea `true`, el orquestador DEBERÁ leer el *entitlement* local `remove_ads` **antes** de invocar cualquier solicitud de consentimiento o carga de anuncio, garantizando **`0` requests a AdMob para usuarios pagadores**, incluso mientras `restorePurchases` esté en vuelo.
  - **RF-12.2**: DONDE `MONETIZATION_ENABLED` sea `true` y el usuario **NO** posea el derecho `remove_ads`, el orquestador DEBERÁ intentar cargar y mostrar **estrictamente un único App Open Ad en arranque en frío (*cold start*)**, sin encadenarlo jamás con intersticiales, *banners* ni otros formatos publicitarios. **Se prohíbe mostrar App Open Ad en `AppLifecycleState.resumed`** (ni al volver de Ajustes del sistema, selector de hora u otras apps).
  - **RF-12.3**: Cuando aplique consentimiento **UMP** (*User Messaging Platform*) por región bajo `MONETIZATION_ENABLED == true`, el orquestador DEBERÁ esperar la resolución del consentimiento antes de solicitar la carga del anuncio (siempre acotado por el timeout global de arranque).
  - **RF-12.4**: El orquestador DEBERÁ aplicar un **tiempo de espera corto (`<= 4 s`)** y **NO mostrar** el App Open Ad si: (a) vence el timeout `<= 4 s`, (b) el usuario ya interactuó con el mapa, buscador o reportes antes de que el anuncio esté listo, o (c) el anuncio cargado ha expirado (**`> 4 horas`** desde su carga, regla de expiración de AdMob). Ante timeout, error de red o ausencia de conexión, el usuario continúa en el mapa sin errores invasivos.
  - **RF-12.5**: SI en cualquier momento se confirma la posesión del derecho `remove_ads` (compra nueva, restauración o estado persistido), ENTONCES el orquestador DEBERÁ cancelar/suprimir de inmediato cualquier carga pendiente y toda exhibición futura de anuncios, liberando explícitamente los recursos del anuncio tras mostrarse, cerrarse, expirar o fallar.

- **RF-13 (Contrato del orquestador para `MONETIZATION_ENABLED == true`: Compra `remove_ads`)**:
  - **RF-13.1**: DONDE `MONETIZATION_ENABLED` sea `true`, el sistema DEBERÁ integrar la compra única no consumible `REMOVE_ADS_PRODUCT_ID` (por defecto `'remove_ads'`) a través del puerto `BillingClient`, exponiendo una entrada **discreta** en `MapControlsOverlay` que abra una hoja modal sujeta al **mismo guardián global de modal único** (`RF-01.2`) para consultar estado, comprar o restaurar `"Quitar anuncios"`.
  - **RF-13.2**: El flujo de compra DEBERÁ implementar **bloqueo *single-flight*** contra dobles toques o inicios simultáneos de compra, y cubrir de forma explícita y legible en español: consulta de disponibilidad/precio, inicio de compra, confirmación/reconocimiento obligatorio (*acknowledge* / `completePurchase`), y estados **`pendiente`**, **`cancelada`**, **`ya adquirido`**, **`tienda no disponible`**, **`sin conexión`** y **`error de facturación`**.
  - **RF-13.3**: El orquestador DEBERÁ otorgar el *entitlement* `remove_ads = true` **únicamente** ante estados **`purchased`** o **`restored`** (nunca para `pending` ni `canceled`), y DEBERÁ **reintentar automáticamente `completePurchase` pendiente en el siguiente arranque** con conectividad para evitar el auto-reembolso de **3 días** de Google Play.
  - **RF-13.4**: El sistema DEBERÁ ofrecer la acción **`"Restaurar compras"`** (`restorePurchases`) y reconciliar el estado de `remove_ads` con Google Play al iniciar la app cuando `MONETIZATION_ENABLED == true`. La reconciliación DEBERÁ distinguir estrictamente:
    - **Error, sin conexión o respuesta no concluyente**: **conservar** el *entitlement* local persistido (`remove_ads`).
    - **Respuesta concluyente de la tienda confirmando ausencia o reembolso**: **revocar** y persistir `remove_ads = false`.

### G. Privacidad, Políticas de Google Play y Seguridad

- **RF-14 (Privacidad, ausencia de secretos, permisos mínimos y deuda técnica explícita)**:
  - **RF-14.1**: El repositorio NO DEBERÁ contener secretos, llaves de firma, credenciales de Google Play ni IDs productivos de AdMob *hardcodeados* en código fuente ni en manifiestos versionados.
  - **RF-14.2**: El sistema NO DEBERÁ enviar jamás el `device_id` del subsistema de reportes, coordenadas GPS exactas del usuario ni datos personales hacia AdMob, Google Play Billing ni ningún otro SDK de terceros.
  - **RF-14.3**: En esta spec (`004`), `AndroidManifest.xml` NO DEBERÁ modificarse: permanecerán ausentes `ACCESS_BACKGROUND_LOCATION`, `com.google.android.gms.permission.AD_ID`, `ACCESS_ADSERVICES_*` y `com.android.vending.BILLING`, y se conservará `android:allowBackup="false"`.
  - **RF-14.4**: **Limitación conocida / deuda técnica documentada**: la verificación de compras `remove_ads` especificada en esta fase es **únicamente en cliente**; la validación criptográfica/API en servidor contra Google Play Developer API se difiere explícitamente a una futura spec que autorice cambios en `backend/`.

## 3. Requisitos No Funcionales (RNF)

- **RNF-01 (Baja conectividad y payloads compactos)**: El buscador y navegador operan fluidamente en redes degradadas durante apagones en Venezuela (`timeout 10 s`, caché LRU/TTL dedicado, paginación `limit=20`, *debounce* `300 ms`, tope `100` chars y cero solicitudes redundantes con `< 2` caracteres).
- **RNF-02 (Rendimiento y no bloqueo)**: Toda operación de red, serialización JSON, lectura/escritura de caché y llamadas a los puertos de monetización se ejecutan de forma asíncrona sin bloquear el hilo de interfaz ni el renderizado del mapa.
- **RNF-03 (Almacenamiento aislado y acotado)**: El caché territorial/búsqueda (`<= 40` entradas y `<= 1 MiB` UTF-8, TTL `300 s` / `120 s`) está aislado de `LocalMapCache` (`bumpoelec_map_cache_v1.json`) y el historial de recientes está acotado a **`10` entradas**, con purga silenciosa ante corrupción y degradación a memoria si falla el disco.
- **RNF-04 (Liberación de recursos)**: Temporizadores de *debounce*, `TextEditingController`, `FocusNode`, suscripciones de `purchaseStream` y referencias a anuncios se liberan explícitamente al salir de la pantalla o cerrar la aplicación.
- **RNF-05 (Accesibilidad WCAG AA)**: Contraste `>= 4,5:1` en tema claro y oscuro, diferenciación no solo cromática, áreas táctiles `>= 48 × 48 dp` y etiquetas semánticas consistentes.
- **RNF-06 (Calidad y verificabilidad)**: Cero errores/warnings en `flutter analyze`, pruebas automatizadas completas en `flutter test` (incluyendo monetización con `false` y `true` usando *fakes*, `schema_version = 1` de la cola offline, exclusividad modal, todos los códigos HTTP y parseo defensivo) y compilación limpia con `flutter build apk --debug`.

## 4. Casos Límite y Restricciones

- **Consultas extremas y caracteres especiales**:
  - Consultas de `0` o `1` carácter tras normalización (`""`, `"   "`, `"a"`, `" a "`) nunca disparan HTTP y restauran la vista de recientes/jerarquía.
  - Consultas de `> 100` caracteres se acotan en el cliente a `100` caracteres normalizados con aviso discreto.
  - Consultas con tildes, eñes, espacios múltiples, apóstrofos o símbolos (`"Chacaíto"`, `"23  de   Enero"`, `"O'Higgins"`, `"a&b=1"`) se normalizan y codifican correctamente sin romper la URL.
  - Respuestas fuera de orden (`"car"` llega después de `"caracas"`) se descartan; páginas que repiten elementos `(nivel, id)` se deduplican y respetan la parada `pageItems.isEmpty || accumulatedRawCount >= total`.
- **Jerarquía, selección y datos parciales**:
  - Parroquia sin sectores (`items: []`), territorio `sin_datos` (`celdas_con_datos == 0`, sin `ultima_actualizacion`) o búsqueda sin `tipo_lugar`/`es_poligono` renderizan limpiamente sin excepciones.
  - Un `200 OK` con ítems individuales malformados descarta solo esos ítems; si falla el envoltorio raíz (`items`/`page`/`limit`/`total`), se muestra error + `"Reintentar"`.
  - Un resultado con `centroide` inválido/no finito/fuera de WGS84 cierra el buscador, abre su ficha de estado eléctrico **sin mover la cámara** y muestra aviso discreto.
- **Conectividad degradada y reportes offline**:
  - Si un `recent_territory` se toca sin conexión, encuadra el mapa en su `centroide` público y abre la ficha indicando estado offline/antigüedad.
  - Si un `recent_query` se toca sin conexión sin entrada en caché, informa baja conectividad y ofrece `"Reintentar"`.
  - Un reporte `sector_id` en cola offline de un sector ya eliminado devuelve `404 NOT_FOUND`: se descarta sin bucle de reintentos, se libera el cooldown `pending` si no hay otro pendiente con esa clave y se avisa al usuario.
  - Un archivo de cola existente `schema_version = 1` de la Spec `003` (sin campo `sector_id`) se carga intacto sin purgar pendientes.
- **Monetización desactivada vs. activada (vía *fakes*)**:
  - Con `MONETIZATION_ENABLED=false`: `0` plugins nativos en `pubspec.yaml`, `0` permisos de anuncios/billing en `AndroidManifest.xml`, `0` inicializaciones, `0` red, `0` anuncios y `0` botones/textos de pago.
  - Con `MONETIZATION_ENABLED=true`: no se muestra App Open Ad tras timeout `<= 4 s`, tras interacción previa del usuario, tras expirar `> 4 h` ni en `resumed`; si `remove_ads` está persistido, `0` requests a AdMob aun con `restorePurchases` en vuelo; si `REMOVE_ADS_PRODUCT_ID` llega vacío/espacios usa `'remove_ads'`; doble toque simultáneo bloqueado por *single-flight*; solo `purchased`/`restored` otorgan derecho; `completePurchase` pendiente se reintenta al siguiente arranque; error/offline en reconciliación conserva el *entitlement* local.

## 5. Hallazgos de Contrato y Contrato de Activación Futura (Sin Cambios en Backend)

1. **`backend/openapi.yaml` — Sin cambios requeridos**:
   - Los 5 endpoints (`GET /api/v1/territories/estados`, `.../municipios`, `.../parroquias`, `.../sectores` y `GET /api/v1/sectors/search`) cubren el 100 % de los campos necesarios sin `pcode` obligatorio en búsqueda.
   - `h3_index` expuesto por estos esquemas **no garantiza resolución 8** y no debe usarse como sustituto de `sector_id`/`parroquia_id` ni para habilitar reportes en `estado`/`municipio` (`RF-07.2`).
   - Ninguno declara `ETag`/`Cache-Control` ni `bbox`, por lo que se usa caché TTL/LRU dedicado y encuadre por `centroide` + zoom numérico por nivel.
2. **Contrato de configuración futura para activar monetización (futura spec cuando exista cuenta bancaria)**:
   - Variables de compilación / entorno fuera de Git:
     - `MONETIZATION_ENABLED=true`
     - `ADMOB_ANDROID_APP_ID` → inyectado vía *manifest placeholder* en Gradle/entorno como `com.google.android.gms.ads.APPLICATION_ID` (**prohibido usar el ID oficial de pruebas en *release***; solo permitido en *debug* local).
     - `ADMOB_APP_OPEN_AD_UNIT_ID` (formato válido `^ca-app-pub-\d{16}/\d{10}$`).
     - `REMOVE_ADS_PRODUCT_ID` (con *fallback* a `'remove_ads'`).
   - **Pasos de activación en la futura spec**:
     1. Agregar `google_mobile_ads` e `in_app_purchase` (y UMP si aplica por región) en `mobile/pubspec.yaml`.
     2. Configurar el *manifest placeholder* `ADMOB_ANDROID_APP_ID` en Gradle/CI sin versionar IDs productivos y mantener `android:allowBackup="false"` y cero `ACCESS_BACKGROUND_LOCATION`.
     3. Reemplazar los adaptadores *no-op* de `AppOpenAdClient` y `BillingClient` por las implementaciones reales sobre los plugins, reutilizando el orquestador, *entitlement* persistido y pruebas de contrato ya construidos en la Spec `004`.
     4. Declarar `AD_ID` y actualizar el formulario de **Seguridad de Datos** y ficha de Google Play Console, además del producto único no consumible `remove_ads`.
     5. Evaluar en una spec backend posterior la validación en servidor de tokens de compra (cerrando la deuda técnica de `RF-14.4`).

## 6. Criterios de Aceptación

- [ ] El buscador normaliza `q` (`trim()`, colapso de espacios, tope `100` chars), omite HTTP con `< 2` chars, aplica *debounce* `300 ms`, descarta *stale responses*, pagina con `limit=20`, deduplica por `(nivel, id)` y detiene al cumplirse `pageItems.isEmpty || accumulatedRawCount >= total`.
- [ ] El navegador jerárquico consume los 4 endpoints de `Territories`, respeta el orden del servidor, muestra *breadcrumbs*, subtítulos sin repetir `estado_nombre` en `nivel == estado`, métricas completas y estado vacío accionable en parroquias sin sectores.
- [ ] El caché territorial/búsqueda está aislado de `LocalMapCache` (`<= 40` entradas, `<= 1 MiB` UTF-8, TTL `300 s` catálogos / `120 s` búsquedas) y los recientes están acotados a `10` entradas tipadas (`recent_query` / `recent_territory`), eliminables individualmente y en bloque, con comportamiento offline definido, purga silenciosa ante corrupción y cero GPS/`device_id`.
- [ ] El modelo explícito de selección sin `pcode` integra `MapDetailBottomSheet` y `zoomToReportSelection` usando zooms exactos (`estado = 6.2`, `municipio = 8.5`, `parroquia = 10.2`, `sector = 14.0`); ante `centroide` inválido cierra el buscador, abre la ficha sin mover cámara y avisa discretamente.
- [ ] `ReportLocationSpec` y `QueuedReportItem` soportan `sector_id > 0` con exclusividad estricta **1-de-3** (`h3_index` Res 8 / `parroquia_id` / `sector_id`), prohibiendo usar `item.h3_index` de resúmenes/sectores como sustituto, manteniendo compatibilidad hacia atrás con `schema_version = 1` de la Spec `003`, cooldown unificado `sector:<id>` reconciliado con `h3:<res8>` en `200`/`409`, y descarte limpio ante `404 NOT_FOUND` al drenar.
- [ ] El buscador y la hoja de monetización (con flag `true`) comparten el guardián global de modal único (`_hasAnyModalOpenOrOpening` o generalización), cierran ordenadamente la hoja previa antes de abrir `ReportModalSheet`, mantienen `TextEditingController`/`FocusNode` fuera de `LayoutBuilder` y no desbordan ni cubren `MapAttributionBar` en `< 520 dp`.
- [ ] Los códigos `400`, `404`, `408`, `429`, otros `4xx`, `timeout` (`10 s`), sin conexión, `5xx` y `200 OK` con envoltorio inválido muestran mensajes seguros propios en español con reintento; ítems malformados individuales dentro de `items` se descartan sin tumbar la lista.
- [ ] La UI cumple WCAG AA (`>= 4,5:1`) en claro/oscuro, diferenciación no solo cromática, áreas táctiles `>= 48 × 48 dp` y etiquetas semánticas.
- [ ] `mobile/pubspec.yaml` **NO** incluye `google_mobile_ads` ni `in_app_purchase`, y `AndroidManifest.xml` **NO** se modifica (`0` `AD_ID`/`ACCESS_ADSERVICES_*`/`BILLING`, sin `ACCESS_BACKGROUND_LOCATION`, `android:allowBackup="false"`).
- [ ] Con `MONETIZATION_ENABLED == false`: `0` inicializaciones, `0` red, `0` anuncios, `0` controles de pago y `0` *crashes* pre-Dart; con `MONETIZATION_ENABLED == true` (vía *fakes*): `fallback` a `'remove_ads'`, validación de `ADMOB_APP_OPEN_AD_UNIT_ID`, lectura previa de *entitlement*, UMP cuando aplique, máximo `1` App Open Ad solo en *cold start* (nunca en `resumed`, ni tras timeout `<= 4 s`, interacción previa o expiración `> 4 h`), *single-flight* en compra, otorgamiento solo en `purchased`/`restored`, reintento de `completePurchase` y reconciliación segura error-vs-reembolso.
- [ ] No se modificó `backend/` ni `backend/openapi.yaml`, y la implementación final supera `flutter analyze`, `flutter test` y `flutter build apk --debug`.
