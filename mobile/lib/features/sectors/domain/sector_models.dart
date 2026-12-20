import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:flutter/foundation.dart' show immutable, listEquals;

/// Nivel territorial de un resultado de búsqueda o navegación jerárquica
/// alineado con `SearchResultLevel` en `backend/openapi.yaml`.
enum SearchResultLevel {
  estado('estado', 'Estado'),
  municipio('municipio', 'Municipio'),
  parroquia('parroquia', 'Parroquia'),
  sector('sector', 'Sector');

  const SearchResultLevel(this.apiValue, this.labelEs);

  final String apiValue;
  final String labelEs;

  /// Indica si este nivel admite navegación descendente hacia entidades hijas.
  bool get canDescend => this != sector;

  /// Parsea de forma segura el valor de API (`estado`, `municipio`, `parroquia`, `sector`).
  static SearchResultLevel? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.apiValue == normalized) return value;
    }
    return null;
  }
}

/// Resultado inmutable de normalizar una consulta libre de búsqueda (`RF-02.1`).
@immutable
class NormalizedSectorQuery {
  const NormalizedSectorQuery({
    required this.query,
    required this.wasTruncated,
  });

  /// Longitud mínima requerida tras normalización para disparar búsqueda remota.
  static const int minSearchLength = 2;

  /// Tope máximo de caracteres permitidos tras normalización en el cliente.
  static const int maxLength = 100;

  final String query;
  final bool wasTruncated;

  bool get isEmpty => query.isEmpty;

  bool get canTriggerSearch => query.length >= minSearchLength;

  String get cacheKeyPart => query.toLowerCase();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is NormalizedSectorQuery &&
          query == other.query &&
          wasTruncated == other.wasTruncated;

  @override
  int get hashCode => Object.hash(query, wasTruncated);
}

final RegExp _whitespaceSequencePattern = RegExp(r'\s+');

/// Normaliza la consulta de búsqueda aplicando `trim()`, colapso de espacios
/// consecutivos a un único espacio y tope máximo de 100 caracteres (`RF-02.1`).
NormalizedSectorQuery normalizeSectorQuery(String raw) {
  final collapsed = raw.trim().replaceAll(_whitespaceSequencePattern, ' ');
  if (collapsed.length <= NormalizedSectorQuery.maxLength) {
    return NormalizedSectorQuery(query: collapsed, wasTruncated: false);
  }

  var cutIndex = NormalizedSectorQuery.maxLength;
  // Evita dividir un par sustituto UTF-16 al truncar exactamente en el límite.
  if (cutIndex > 0) {
    final lastUnit = collapsed.codeUnitAt(cutIndex - 1);
    if (lastUnit >= 0xD800 && lastUnit <= 0xDBFF) {
      cutIndex -= 1;
    }
  }

  final truncated = collapsed.substring(0, cutIndex).trimRight();
  return NormalizedSectorQuery(query: truncated, wasTruncated: true);
}

/// Formatea el subtítulo jerárquico para tarjetas y fichas (`RF-02.5`).
///
/// - `estado` -> `null` (no repite `estado_nombre`).
/// - `municipio` -> `estado_nombre`.
/// - `parroquia` -> `municipio_nombre · estado_nombre`.
/// - `sector` -> `parroquia_nombre · municipio_nombre · estado_nombre`.
String? formatHierarchySubtitle({
  required SearchResultLevel nivel,
  String? nombre,
  String? parroquiaNombre,
  String? municipioNombre,
  String? estadoNombre,
}) {
  if (nivel == SearchResultLevel.estado) {
    return null;
  }

  final parts = <String>[];
  void addIfNonEmpty(String? raw) {
    final clean = _tryParseNonEmptyString(raw);
    if (clean != null) {
      parts.add(clean);
    }
  }

  switch (nivel) {
    case SearchResultLevel.estado:
      return null;
    case SearchResultLevel.municipio:
      addIfNonEmpty(estadoNombre);
    case SearchResultLevel.parroquia:
      addIfNonEmpty(municipioNombre);
      addIfNonEmpty(estadoNombre);
    case SearchResultLevel.sector:
      addIfNonEmpty(parroquiaNombre);
      addIfNonEmpty(municipioNombre);
      addIfNonEmpty(estadoNombre);
  }

  if (parts.isEmpty) return null;
  return parts.join(' · ');
}

/// Formatea el subtítulo jerárquico de un [SectorSearchItem] según `RF-02.5`.
String? formatSearchItemSubtitle(SectorSearchItem item) {
  return formatHierarchySubtitle(
    nivel: item.nivel,
    nombre: item.nombre,
    parroquiaNombre: item.parroquiaNombre,
    municipioNombre: item.municipioNombre,
    estadoNombre: item.estadoNombre,
  );
}

/// Resumen de un Estado oficial (`EstadoSummary` en `backend/openapi.yaml`).
@immutable
class TerritorialEstadoSummary {
  const TerritorialEstadoSummary({
    required this.id,
    required this.pcode,
    required this.nombre,
    required this.centroide,
    required this.h3Index,
    required this.estado,
    required this.conteos,
    required this.porcentajeAfectacion,
    this.ultimaActualizacion,
  });

  final int id;
  final String pcode;
  final String nombre;
  final GeoPoint centroide;

  /// Campo meramente informativo del contrato; prohibido usarlo para reportar (`RF-07.2`).
  final String h3Index;
  final CellStatus estado;
  final AggregatedCounts conteos;
  final double porcentajeAfectacion;
  final DateTime? ultimaActualizacion;

  static TerritorialEstadoSummary? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final id = _tryParsePositiveInt64(json['id']);
    final pcode = _tryParseNonEmptyString(json['pcode']);
    final nombre = _tryParseNonEmptyString(json['nombre']);
    final centroide = GeoPoint.tryFromJson(json['centroide']);
    final h3Index = _tryParseNonEmptyString(json['h3_index']);
    final summary = _tryParseElectricalSummary(json);

    if (id == null ||
        pcode == null ||
        nombre == null ||
        centroide == null ||
        h3Index == null ||
        summary == null) {
      return null;
    }

    return TerritorialEstadoSummary(
      id: id,
      pcode: pcode,
      nombre: nombre,
      centroide: centroide,
      h3Index: h3Index,
      estado: summary.estado,
      conteos: summary.conteos,
      porcentajeAfectacion: summary.porcentajeAfectacion,
      ultimaActualizacion: summary.ultimaActualizacion,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TerritorialEstadoSummary &&
          id == other.id &&
          pcode == other.pcode &&
          nombre == other.nombre &&
          centroide == other.centroide &&
          h3Index == other.h3Index &&
          estado == other.estado &&
          conteos == other.conteos &&
          porcentajeAfectacion == other.porcentajeAfectacion &&
          ultimaActualizacion == other.ultimaActualizacion;

  @override
  int get hashCode => Object.hash(
    id,
    pcode,
    nombre,
    centroide,
    h3Index,
    estado,
    conteos,
    porcentajeAfectacion,
    ultimaActualizacion,
  );
}

/// Resumen de un Municipio oficial (`MunicipioSummary` en `backend/openapi.yaml`).
@immutable
class TerritorialMunicipioSummary {
  const TerritorialMunicipioSummary({
    required this.id,
    required this.pcode,
    required this.estadoId,
    required this.nombre,
    required this.centroide,
    required this.h3Index,
    required this.estado,
    required this.conteos,
    required this.porcentajeAfectacion,
    this.ultimaActualizacion,
  });

  final int id;
  final String pcode;
  final int estadoId;
  final String nombre;
  final GeoPoint centroide;

  /// Campo meramente informativo del contrato; prohibido usarlo para reportar (`RF-07.2`).
  final String h3Index;
  final CellStatus estado;
  final AggregatedCounts conteos;
  final double porcentajeAfectacion;
  final DateTime? ultimaActualizacion;

  static TerritorialMunicipioSummary? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final id = _tryParsePositiveInt64(json['id']);
    final pcode = _tryParseNonEmptyString(json['pcode']);
    final estadoId = _tryParsePositiveInt64(json['estado_id']);
    final nombre = _tryParseNonEmptyString(json['nombre']);
    final centroide = GeoPoint.tryFromJson(json['centroide']);
    final h3Index = _tryParseNonEmptyString(json['h3_index']);
    final summary = _tryParseElectricalSummary(json);

    if (id == null ||
        pcode == null ||
        estadoId == null ||
        nombre == null ||
        centroide == null ||
        h3Index == null ||
        summary == null) {
      return null;
    }

    return TerritorialMunicipioSummary(
      id: id,
      pcode: pcode,
      estadoId: estadoId,
      nombre: nombre,
      centroide: centroide,
      h3Index: h3Index,
      estado: summary.estado,
      conteos: summary.conteos,
      porcentajeAfectacion: summary.porcentajeAfectacion,
      ultimaActualizacion: summary.ultimaActualizacion,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TerritorialMunicipioSummary &&
          id == other.id &&
          pcode == other.pcode &&
          estadoId == other.estadoId &&
          nombre == other.nombre &&
          centroide == other.centroide &&
          h3Index == other.h3Index &&
          estado == other.estado &&
          conteos == other.conteos &&
          porcentajeAfectacion == other.porcentajeAfectacion &&
          ultimaActualizacion == other.ultimaActualizacion;

  @override
  int get hashCode => Object.hash(
    id,
    pcode,
    estadoId,
    nombre,
    centroide,
    h3Index,
    estado,
    conteos,
    porcentajeAfectacion,
    ultimaActualizacion,
  );
}

/// Resumen de una Parroquia oficial (`ParroquiaSummary` en `backend/openapi.yaml`).
@immutable
class TerritorialParroquiaSummary {
  const TerritorialParroquiaSummary({
    required this.id,
    required this.pcode,
    required this.municipioId,
    required this.estadoId,
    required this.nombre,
    required this.centroide,
    required this.h3Index,
    required this.estado,
    required this.conteos,
    required this.porcentajeAfectacion,
    this.ultimaActualizacion,
  });

  final int id;
  final String pcode;
  final int municipioId;
  final int estadoId;
  final String nombre;
  final GeoPoint centroide;

  /// Campo meramente informativo del contrato; prohibido usarlo para reportar (`RF-07.2`).
  final String h3Index;
  final CellStatus estado;
  final AggregatedCounts conteos;
  final double porcentajeAfectacion;
  final DateTime? ultimaActualizacion;

  static TerritorialParroquiaSummary? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final id = _tryParsePositiveInt64(json['id']);
    final pcode = _tryParseNonEmptyString(json['pcode']);
    final municipioId = _tryParsePositiveInt64(json['municipio_id']);
    final estadoId = _tryParsePositiveInt64(json['estado_id']);
    final nombre = _tryParseNonEmptyString(json['nombre']);
    final centroide = GeoPoint.tryFromJson(json['centroide']);
    final h3Index = _tryParseNonEmptyString(json['h3_index']);
    final summary = _tryParseElectricalSummary(json);

    if (id == null ||
        pcode == null ||
        municipioId == null ||
        estadoId == null ||
        nombre == null ||
        centroide == null ||
        h3Index == null ||
        summary == null) {
      return null;
    }

    return TerritorialParroquiaSummary(
      id: id,
      pcode: pcode,
      municipioId: municipioId,
      estadoId: estadoId,
      nombre: nombre,
      centroide: centroide,
      h3Index: h3Index,
      estado: summary.estado,
      conteos: summary.conteos,
      porcentajeAfectacion: summary.porcentajeAfectacion,
      ultimaActualizacion: summary.ultimaActualizacion,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TerritorialParroquiaSummary &&
          id == other.id &&
          pcode == other.pcode &&
          municipioId == other.municipioId &&
          estadoId == other.estadoId &&
          nombre == other.nombre &&
          centroide == other.centroide &&
          h3Index == other.h3Index &&
          estado == other.estado &&
          conteos == other.conteos &&
          porcentajeAfectacion == other.porcentajeAfectacion &&
          ultimaActualizacion == other.ultimaActualizacion;

  @override
  int get hashCode => Object.hash(
    id,
    pcode,
    municipioId,
    estadoId,
    nombre,
    centroide,
    h3Index,
    estado,
    conteos,
    porcentajeAfectacion,
    ultimaActualizacion,
  );
}

/// Sector o urbanización OSM (`SectorItem` en `backend/openapi.yaml`).
@immutable
class SectorItem {
  const SectorItem({
    required this.id,
    required this.osmKey,
    required this.nombre,
    required this.tipoLugar,
    required this.esPoligono,
    required this.centroide,
    required this.h3Index,
    required this.parroquiaId,
    required this.parroquiaNombre,
    required this.municipioId,
    required this.municipioNombre,
    required this.estadoId,
    required this.estadoNombre,
    required this.estado,
    required this.conteos,
    required this.porcentajeAfectacion,
    this.ultimaActualizacion,
  });

  final int id;
  final String osmKey;
  final String nombre;
  final String tipoLugar;
  final bool esPoligono;
  final GeoPoint centroide;

  /// Campo meramente informativo del contrato; prohibido usarlo para reportar (`RF-07.2`).
  final String h3Index;
  final int parroquiaId;
  final String parroquiaNombre;
  final int municipioId;
  final String municipioNombre;
  final int estadoId;
  final String estadoNombre;
  final CellStatus estado;
  final AggregatedCounts conteos;
  final double porcentajeAfectacion;
  final DateTime? ultimaActualizacion;

  static SectorItem? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final id = _tryParsePositiveInt64(json['id']);
    final osmKey = _tryParseNonEmptyString(json['osm_key']);
    final nombre = _tryParseNonEmptyString(json['nombre']);
    final tipoLugar = _tryParseNonEmptyString(json['tipo_lugar']);
    final rawEsPoligono = json['es_poligono'];
    final centroide = GeoPoint.tryFromJson(json['centroide']);
    final h3Index = _tryParseNonEmptyString(json['h3_index']);
    final parroquiaId = _tryParsePositiveInt64(json['parroquia_id']);
    final parroquiaNombre = _tryParseNonEmptyString(json['parroquia_nombre']);
    final municipioId = _tryParsePositiveInt64(json['municipio_id']);
    final municipioNombre = _tryParseNonEmptyString(json['municipio_nombre']);
    final estadoId = _tryParsePositiveInt64(json['estado_id']);
    final estadoNombre = _tryParseNonEmptyString(json['estado_nombre']);
    final summary = _tryParseElectricalSummary(json);

    if (id == null ||
        osmKey == null ||
        nombre == null ||
        tipoLugar == null ||
        rawEsPoligono is! bool ||
        centroide == null ||
        h3Index == null ||
        parroquiaId == null ||
        parroquiaNombre == null ||
        municipioId == null ||
        municipioNombre == null ||
        estadoId == null ||
        estadoNombre == null ||
        summary == null) {
      return null;
    }

    return SectorItem(
      id: id,
      osmKey: osmKey,
      nombre: nombre,
      tipoLugar: tipoLugar,
      esPoligono: rawEsPoligono,
      centroide: centroide,
      h3Index: h3Index,
      parroquiaId: parroquiaId,
      parroquiaNombre: parroquiaNombre,
      municipioId: municipioId,
      municipioNombre: municipioNombre,
      estadoId: estadoId,
      estadoNombre: estadoNombre,
      estado: summary.estado,
      conteos: summary.conteos,
      porcentajeAfectacion: summary.porcentajeAfectacion,
      ultimaActualizacion: summary.ultimaActualizacion,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SectorItem &&
          id == other.id &&
          osmKey == other.osmKey &&
          nombre == other.nombre &&
          tipoLugar == other.tipoLugar &&
          esPoligono == other.esPoligono &&
          centroide == other.centroide &&
          h3Index == other.h3Index &&
          parroquiaId == other.parroquiaId &&
          parroquiaNombre == other.parroquiaNombre &&
          municipioId == other.municipioId &&
          municipioNombre == other.municipioNombre &&
          estadoId == other.estadoId &&
          estadoNombre == other.estadoNombre &&
          estado == other.estado &&
          conteos == other.conteos &&
          porcentajeAfectacion == other.porcentajeAfectacion &&
          ultimaActualizacion == other.ultimaActualizacion;

  @override
  int get hashCode => Object.hash(
    id,
    osmKey,
    nombre,
    tipoLugar,
    esPoligono,
    centroide,
    h3Index,
    parroquiaId,
    parroquiaNombre,
    municipioId,
    municipioNombre,
    estadoId,
    estadoNombre,
    estado,
    conteos,
    porcentajeAfectacion,
    ultimaActualizacion,
  );
}

/// Elemento unificado devuelto por `GET /api/v1/sectors/search` sin `pcode`
/// obligatorio (`SectorSearchItem` en `backend/openapi.yaml`).
@immutable
class SectorSearchItem {
  const SectorSearchItem({
    required this.id,
    required this.nivel,
    required this.nombre,
    this.tipoLugar,
    this.esPoligono,
    required this.centroide,
    required this.h3Index,
    this.parroquiaId,
    this.parroquiaNombre,
    this.municipioId,
    this.municipioNombre,
    this.estadoId,
    this.estadoNombre,
    required this.estado,
    required this.conteos,
    required this.porcentajeAfectacion,
    this.ultimaActualizacion,
  });

  final int id;
  final SearchResultLevel nivel;
  final String nombre;
  final String? tipoLugar;
  final bool? esPoligono;
  final GeoPoint centroide;

  /// Campo meramente informativo del contrato; prohibido usarlo para reportar (`RF-07.2`).
  final String h3Index;
  final int? parroquiaId;
  final String? parroquiaNombre;
  final int? municipioId;
  final String? municipioNombre;
  final int? estadoId;
  final String? estadoNombre;
  final CellStatus estado;
  final AggregatedCounts conteos;
  final double porcentajeAfectacion;
  final DateTime? ultimaActualizacion;

  /// Clave compuesta `(nivel, id)` usada para deduplicar entre páginas (`RF-03.2`).
  String get deduplicationKey => '${nivel.apiValue}:$id';

  static SectorSearchItem? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final id = _tryParsePositiveInt64(json['id']);
    final nivel = SearchResultLevel.tryParse(json['nivel']);
    final nombre = _tryParseNonEmptyString(json['nombre']);
    final centroide = GeoPoint.tryFromJson(json['centroide']);
    final h3Index = _tryParseNonEmptyString(json['h3_index']);
    final summary = _tryParseElectricalSummary(json);

    if (id == null ||
        nivel == null ||
        nombre == null ||
        centroide == null ||
        h3Index == null ||
        summary == null) {
      return null;
    }

    final rawEsPoligono = json['es_poligono'];
    final esPoligono = rawEsPoligono is bool ? rawEsPoligono : null;

    return SectorSearchItem(
      id: id,
      nivel: nivel,
      nombre: nombre,
      tipoLugar: _tryParseNonEmptyString(json['tipo_lugar']),
      esPoligono: esPoligono,
      centroide: centroide,
      h3Index: h3Index,
      parroquiaId: _tryParsePositiveInt64(json['parroquia_id']),
      parroquiaNombre: _tryParseNonEmptyString(json['parroquia_nombre']),
      municipioId: _tryParsePositiveInt64(json['municipio_id']),
      municipioNombre: _tryParseNonEmptyString(json['municipio_nombre']),
      estadoId: _tryParsePositiveInt64(json['estado_id']),
      estadoNombre: _tryParseNonEmptyString(json['estado_nombre']),
      estado: summary.estado,
      conteos: summary.conteos,
      porcentajeAfectacion: summary.porcentajeAfectacion,
      ultimaActualizacion: summary.ultimaActualizacion,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SectorSearchItem &&
          id == other.id &&
          nivel == other.nivel &&
          nombre == other.nombre &&
          tipoLugar == other.tipoLugar &&
          esPoligono == other.esPoligono &&
          centroide == other.centroide &&
          h3Index == other.h3Index &&
          parroquiaId == other.parroquiaId &&
          parroquiaNombre == other.parroquiaNombre &&
          municipioId == other.municipioId &&
          municipioNombre == other.municipioNombre &&
          estadoId == other.estadoId &&
          estadoNombre == other.estadoNombre &&
          estado == other.estado &&
          conteos == other.conteos &&
          porcentajeAfectacion == other.porcentajeAfectacion &&
          ultimaActualizacion == other.ultimaActualizacion;

  @override
  int get hashCode => Object.hash(
    id,
    nivel,
    nombre,
    tipoLugar,
    esPoligono,
    centroide,
    h3Index,
    parroquiaId,
    parroquiaNombre,
    municipioId,
    municipioNombre,
    estadoId,
    estadoNombre,
    estado,
    conteos,
    porcentajeAfectacion,
    ultimaActualizacion,
  );
}

/// Página parseada de `SectorSearchResponse` (`backend/openapi.yaml`).
@immutable
class SectorSearchPage {
  SectorSearchPage({
    required List<SectorSearchItem> items,
    required this.page,
    required this.limit,
    required this.total,
  }) : items = List.unmodifiable(items);

  final List<SectorSearchItem> items;
  final int page;
  final int limit;
  final int total;

  bool get isEmpty => items.isEmpty;

  /// Parsea de forma defensiva `SectorSearchResponse`.
  ///
  /// Rechaza el envoltorio raíz si faltan o son inválidos `items`, `page`,
  /// `limit` o `total` (`RF-08.1`), pero descarta ítems individuales malformados
  /// sin tumbar la lista (`RF-08.2`).
  static SectorSearchPage? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final rawItems = json['items'];
    final page = _tryParsePositiveInt64(json['page']);
    final limit = _tryParsePositiveInt64(json['limit']);
    final total = _tryParseNonNegativeInt64(json['total']);

    if (rawItems is! List<Object?> ||
        page == null ||
        limit == null ||
        limit > 50 ||
        total == null) {
      return null;
    }

    final parsedItems = <SectorSearchItem>[];
    for (final rawItem in rawItems) {
      final parsed = SectorSearchItem.tryFromJson(rawItem);
      if (parsed != null) {
        parsedItems.add(parsed);
      }
    }

    return SectorSearchPage(
      items: parsedItems,
      page: page,
      limit: limit,
      total: total,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SectorSearchPage &&
          listEquals(items, other.items) &&
          page == other.page &&
          limit == other.limit &&
          total == other.total;

  @override
  int get hashCode => Object.hash(Object.hashAll(items), page, limit, total);
}

/// Parsea defensivamente un envoltorio `{ "items": [...] }` de los catálogos
/// jerárquicos (`/api/v1/territories/*`).
///
/// Retorna `null` si el envoltorio raíz es inválido (`RF-08.1`) y descarta
/// ítems individuales malformados preservando el orden del servidor (`RF-08.2`).
List<T>? tryParseCatalogItemsEnvelope<T>(
  Object? json,
  T? Function(Object? rawItem) itemParser,
) {
  if (json is! Map<Object?, Object?>) return null;
  final rawItems = json['items'];
  if (rawItems is! List<Object?>) return null;

  final parsed = <T>[];
  for (final rawItem in rawItems) {
    final item = itemParser(rawItem);
    if (item != null) {
      parsed.add(item);
    }
  }
  return List.unmodifiable(parsed);
}

/// Entrada discriminada del historial local reciente (`RF-05.3`, `RF-05.4`).
///
/// Nunca almacena `device_id` ni coordenadas GPS del usuario.
sealed class RecentSearchEntry {
  const RecentSearchEntry({required this.usedAt});

  final DateTime usedAt;

  String get deduplicationKey;

  Map<String, Object?> toJson();

  static RecentSearchEntry? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    if (_containsForbiddenPrivateKeys(json)) return null;

    final type = _tryParseNonEmptyString(json['type']);
    return switch (type) {
      'recent_query' => RecentQueryEntry.tryFromJson(json),
      'recent_territory' => RecentTerritoryEntry.tryFromJson(json),
      _ => null,
    };
  }
}

/// Consulta de texto normalizada guardada localmente en recientes (`RF-05.3`).
@immutable
final class RecentQueryEntry extends RecentSearchEntry {
  const RecentQueryEntry({required this.query, required super.usedAt});

  final String query;

  @override
  String get deduplicationKey => 'query:${query.toLowerCase()}';

  @override
  Map<String, Object?> toJson() => {
    'type': 'recent_query',
    'query': query,
    'used_at': usedAt.toUtc().toIso8601String(),
  };

  static RecentQueryEntry? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    if (_containsForbiddenPrivateKeys(json)) return null;
    if (json.containsKey('lat') || json.containsKey('lng')) return null;

    final rawQuery = json['query'];
    final usedAt = _tryParseUtcDateTime(json['used_at']);
    if (rawQuery is! String || usedAt == null) return null;

    final normalized = normalizeSectorQuery(rawQuery);
    if (!normalized.canTriggerSearch || normalized.wasTruncated) {
      return null;
    }

    return RecentQueryEntry(query: normalized.query, usedAt: usedAt);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RecentQueryEntry &&
          query == other.query &&
          usedAt.toUtc() == other.usedAt.toUtc();

  @override
  int get hashCode => Object.hash(query, usedAt.toUtc());
}

/// Referencia territorial pública agregada guardada localmente en recientes (`RF-05.3`).
@immutable
final class RecentTerritoryEntry extends RecentSearchEntry {
  const RecentTerritoryEntry({
    required this.nivel,
    required this.id,
    required this.nombre,
    this.tipoLugar,
    this.parroquiaId,
    this.parroquiaNombre,
    this.municipioId,
    this.municipioNombre,
    this.estadoId,
    this.estadoNombre,
    this.centroide,
    required super.usedAt,
  });

  final SearchResultLevel nivel;
  final int id;
  final String nombre;
  final String? tipoLugar;
  final int? parroquiaId;
  final String? parroquiaNombre;
  final int? municipioId;
  final String? municipioNombre;
  final int? estadoId;
  final String? estadoNombre;

  /// Centroide público agregado proveniente del servidor (nunca GPS de usuario).
  final GeoPoint? centroide;

  @override
  String get deduplicationKey => 'territory:${nivel.apiValue}:$id';

  @override
  Map<String, Object?> toJson() => {
    'type': 'recent_territory',
    'nivel': nivel.apiValue,
    'id': id,
    'nombre': nombre,
    if (tipoLugar != null) 'tipo_lugar': tipoLugar,
    if (parroquiaId != null) 'parroquia_id': parroquiaId,
    if (parroquiaNombre != null) 'parroquia_nombre': parroquiaNombre,
    if (municipioId != null) 'municipio_id': municipioId,
    if (municipioNombre != null) 'municipio_nombre': municipioNombre,
    if (estadoId != null) 'estado_id': estadoId,
    if (estadoNombre != null) 'estado_nombre': estadoNombre,
    if (centroide != null)
      'centroide': {'lat': centroide!.lat, 'lng': centroide!.lng},
    'used_at': usedAt.toUtc().toIso8601String(),
  };

  static RecentTerritoryEntry? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    if (_containsForbiddenPrivateKeys(json)) return null;

    final nivel = SearchResultLevel.tryParse(json['nivel']);
    final id = _tryParsePositiveInt64(json['id']);
    final nombre = _tryParseNonEmptyString(json['nombre']);
    final usedAt = _tryParseUtcDateTime(json['used_at']);
    if (nivel == null || id == null || nombre == null || usedAt == null) {
      return null;
    }

    GeoPoint? centroide;
    if (json.containsKey('centroide') && json['centroide'] != null) {
      centroide = GeoPoint.tryFromJson(json['centroide']);
      if (centroide == null) return null;
    }

    return RecentTerritoryEntry(
      nivel: nivel,
      id: id,
      nombre: nombre,
      tipoLugar: _tryParseNonEmptyString(json['tipo_lugar']),
      parroquiaId: _tryParsePositiveInt64(json['parroquia_id']),
      parroquiaNombre: _tryParseNonEmptyString(json['parroquia_nombre']),
      municipioId: _tryParsePositiveInt64(json['municipio_id']),
      municipioNombre: _tryParseNonEmptyString(json['municipio_nombre']),
      estadoId: _tryParsePositiveInt64(json['estado_id']),
      estadoNombre: _tryParseNonEmptyString(json['estado_nombre']),
      centroide: centroide,
      usedAt: usedAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RecentTerritoryEntry &&
          nivel == other.nivel &&
          id == other.id &&
          nombre == other.nombre &&
          tipoLugar == other.tipoLugar &&
          parroquiaId == other.parroquiaId &&
          parroquiaNombre == other.parroquiaNombre &&
          municipioId == other.municipioId &&
          municipioNombre == other.municipioNombre &&
          estadoId == other.estadoId &&
          estadoNombre == other.estadoNombre &&
          centroide == other.centroide &&
          usedAt.toUtc() == other.usedAt.toUtc();

  @override
  int get hashCode => Object.hash(
    nivel,
    id,
    nombre,
    tipoLugar,
    parroquiaId,
    parroquiaNombre,
    municipioId,
    municipioNombre,
    estadoId,
    estadoNombre,
    centroide,
    usedAt.toUtc(),
  );
}

/// Tabla cerrada de mensajes seguros en español para búsqueda y territorios (`RF-08.1`).
///
/// Nunca expone `error.message` del servidor, URLs ni trazas técnicas.
abstract final class SectorErrorMessages {
  static const String badRequest =
      'La consulta o selección territorial no es válida. Ajusta tu búsqueda o regresa.';
  static const String notFound =
      'No encontramos ese territorio en el catálogo vigente. Actualiza el nivel anterior.';
  static const String requestTimeout =
      'El servidor tardó demasiado en responder. Intenta nuevamente.';
  static const String rateLimited =
      'Demasiadas solicitudes en poco tiempo. Espera un momento antes de reintentar.';
  static const String clientError =
      'No se pudo procesar la solicitud en este momento.';
  static const String serverError =
      'El servicio de sectores no está disponible temporalmente. Intenta de nuevo.';
  static const String timeout =
      'Tiempo de espera agotado. Revisa tu conexión e intenta nuevamente.';
  static const String network =
      'Sin conexión a internet. Verifica tu red e intenta nuevamente.';
  static const String invalidPayload =
      'Recibimos una respuesta incompleta del servicio. Intenta nuevamente.';
  static const String cancelled = 'Solicitud cancelada.';
  static const String emptySearchResults =
      'No se encontraron coincidencias. Revisa la ortografía o usa la exploración por estado.';
  static const String emptyParroquiaSectors =
      'Esta parroquia no tiene sectores registrados todavía. Puedes verla en el mapa o reportar directamente.';
  static const String invalidCentroid =
      'No fue posible centrar el mapa en esa ubicación.';
  static const String queryTruncatedNotice =
      'La búsqueda se ajustó al máximo de 100 caracteres.';

  /// Devuelve el mensaje seguro en español asociado al [statusCode] HTTP.
  static String forStatusCode(int statusCode) {
    if (statusCode == 400) return badRequest;
    if (statusCode == 404) return notFound;
    if (statusCode == 408) return requestTimeout;
    if (statusCode == 429) return rateLimited;
    if (statusCode >= 400 && statusCode < 500) return clientError;
    return serverError;
  }
}

@immutable
class _ParsedElectricalSummary {
  const _ParsedElectricalSummary({
    required this.estado,
    required this.conteos,
    required this.porcentajeAfectacion,
    this.ultimaActualizacion,
  });

  final CellStatus estado;
  final AggregatedCounts conteos;
  final double porcentajeAfectacion;
  final DateTime? ultimaActualizacion;
}

_ParsedElectricalSummary? _tryParseElectricalSummary(
  Map<Object?, Object?> json,
) {
  final estado = CellStatus.tryParse(json['estado']);
  final conteos = AggregatedCounts.tryFromJson(json['conteos']);
  final rawPct = _tryParseFiniteDouble(json['porcentaje_afectacion']);
  if (estado == null || conteos == null || rawPct == null) {
    return null;
  }
  return _ParsedElectricalSummary(
    estado: estado,
    conteos: conteos,
    porcentajeAfectacion: rawPct.clamp(0.0, 100.0),
    ultimaActualizacion: _tryParseUtcDateTime(json['ultima_actualizacion']),
  );
}

bool _containsForbiddenPrivateKeys(Map<Object?, Object?> json) {
  return json.containsKey('device_id') ||
      json.containsKey('gps') ||
      json.containsKey('user_lat') ||
      json.containsKey('user_lng');
}

String? _tryParseNonEmptyString(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int? _tryParseInt64(Object? raw) {
  if (raw is int) return raw;
  if (raw is num && raw.isFinite && raw == raw.truncateToDouble()) {
    return raw.toInt();
  }
  return null;
}

int? _tryParsePositiveInt64(Object? raw) {
  final value = _tryParseInt64(raw);
  if (value == null || value <= 0) return null;
  return value;
}

int? _tryParseNonNegativeInt64(Object? raw) {
  final value = _tryParseInt64(raw);
  if (value == null || value < 0) return null;
  return value;
}

double? _tryParseFiniteDouble(Object? raw) {
  if (raw is num) {
    final value = raw.toDouble();
    return value.isFinite ? value : null;
  }
  return null;
}

DateTime? _tryParseUtcDateTime(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  return DateTime.tryParse(trimmed)?.toUtc();
}
