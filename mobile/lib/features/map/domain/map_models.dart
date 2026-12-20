import 'dart:math' as math;

import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart'
    show SearchResultLevel;
import 'package:flutter/foundation.dart' show immutable, listEquals;

/// Niveles de agregación del mapa eléctrico alineados con `openapi.yaml`.
enum MapLevel {
  estado('estado', isAdministrative: true),
  municipio('municipio', isAdministrative: true),
  parroquia('parroquia', isAdministrative: true),
  h3Res7('h3_res7', isAdministrative: false),
  h3Res8('h3_res8', isAdministrative: false);

  const MapLevel(this.apiValue, {required this.isAdministrative});

  final String apiValue;
  final bool isAdministrative;

  bool get isH3 => !isAdministrative;

  static MapLevel? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.apiValue == normalized) return value;
    }
    return null;
  }
}

/// Estado eléctrico de un territorio o celda H3 según `openapi.yaml`.
enum CellStatus {
  sinDatos('sin_datos'),
  conLuz('con_luz'),
  sinLuzProbable('sin_luz_probable'),
  sinLuzConfirmado('sin_luz_confirmado');

  const CellStatus(this.apiValue);

  final String apiValue;

  bool get hasData => this != sinDatos;

  bool get isOutage => this == sinLuzProbable || this == sinLuzConfirmado;

  static CellStatus? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.apiValue == normalized) return value;
    }
    return null;
  }
}

/// Origen de resolución hacia `con_luz` en una celda H3 Res 8.
enum ResolutionOrigin {
  comunitario('comunitario'),
  ttlAutomatico('ttl_automatico');

  const ResolutionOrigin(this.apiValue);

  final String apiValue;

  static ResolutionOrigin? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.apiValue == normalized) return value;
    }
    return null;
  }
}

/// Franja horaria habitual de cortes en formato canónico ASCII.
enum FranjaHabitual {
  manana('manana'),
  tarde('tarde'),
  noche('noche'),
  irregular('irregular');

  const FranjaHabitual(this.apiValue);

  final String apiValue;

  static FranjaHabitual? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    if (normalized == 'mañana') return manana;
    for (final value in values) {
      if (value.apiValue == normalized) return value;
    }
    return null;
  }
}

/// Tipo de elemento en la capa referencial de infraestructura OpenInfraMap.
enum InfrastructureKind {
  substation('substation'),
  line('line');

  const InfrastructureKind(this.apiValue);

  final String apiValue;

  static InfrastructureKind? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.apiValue == normalized) return value;
    }
    return null;
  }
}

/// Coordenada geográfica WGS84 (latitud y longitud).
@immutable
class GeoPoint {
  const GeoPoint({required this.lat, required this.lng});

  final double lat;
  final double lng;

  bool get isFinite => lat.isFinite && lng.isFinite;

  bool get isValidWgs84 =>
      isFinite && lat >= -90.0 && lat <= 90.0 && lng >= -180.0 && lng <= 180.0;

  static GeoPoint? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final lat = _tryParseFiniteDouble(json['lat']);
    final lng = _tryParseFiniteDouble(json['lng']);
    if (lat == null || lng == null) return null;
    return GeoPoint(lat: lat, lng: lng);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GeoPoint && lat == other.lat && lng == other.lng;

  @override
  int get hashCode => Object.hash(lat, lng);

  @override
  String toString() => 'GeoPoint(lat: $lat, lng: $lng)';
}

/// Rectángulo envolvente alineado a ejes WGS84.
@immutable
class GeoBounds {
  const GeoBounds({
    required this.minLng,
    required this.minLat,
    required this.maxLng,
    required this.maxLat,
  });

  final double minLng;
  final double minLat;
  final double maxLng;
  final double maxLat;

  bool get isFinite =>
      minLng.isFinite && minLat.isFinite && maxLng.isFinite && maxLat.isFinite;

  bool get isValid => isFinite && minLng < maxLng && minLat < maxLat;

  double get widthLng => maxLng - minLng;

  double get heightLat => maxLat - minLat;

  /// Área WGS84 en grados cuadrados: `(maxLng - minLng) * (maxLat - minLat)`.
  double get areaDegSq => (maxLng - minLng) * (maxLat - minLat);

  GeoPoint get center => GeoPoint(
    lat: (minLat + maxLat) / 2.0,
    lng: (minLng + maxLng) / 2.0,
  );

  bool contains(GeoPoint point) {
    if (!point.isFinite || !isFinite) return false;
    return point.lng >= minLng &&
        point.lng <= maxLng &&
        point.lat >= minLat &&
        point.lat <= maxLat;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GeoBounds &&
          minLng == other.minLng &&
          minLat == other.minLat &&
          maxLng == other.maxLng &&
          maxLat == other.maxLat;

  @override
  int get hashCode => Object.hash(minLng, minLat, maxLng, maxLat);

  @override
  String toString() =>
      'GeoBounds($minLng, $minLat, $maxLng, $maxLat)';
}

/// Conteos explícitos por estado dentro de un elemento agregado.
@immutable
class AggregatedCounts {
  const AggregatedCounts({
    required this.sinLuzConfirmado,
    required this.sinLuzProbable,
    required this.conLuz,
    required this.celdasConDatos,
  });

  static const zero = AggregatedCounts(
    sinLuzConfirmado: 0,
    sinLuzProbable: 0,
    conLuz: 0,
    celdasConDatos: 0,
  );

  final int sinLuzConfirmado;
  final int sinLuzProbable;
  final int conLuz;
  final int celdasConDatos;

  static AggregatedCounts? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final confirmado = _tryParseNonNegativeInt(json['sin_luz_confirmado']);
    final probable = _tryParseNonNegativeInt(json['sin_luz_probable']);
    final conLuz = _tryParseNonNegativeInt(json['con_luz']);
    final total = _tryParseNonNegativeInt(json['celdas_con_datos']);
    if (confirmado == null ||
        probable == null ||
        conLuz == null ||
        total == null) {
      return null;
    }
    return AggregatedCounts(
      sinLuzConfirmado: confirmado,
      sinLuzProbable: probable,
      conLuz: conLuz,
      celdasConDatos: total,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AggregatedCounts &&
          sinLuzConfirmado == other.sinLuzConfirmado &&
          sinLuzProbable == other.sinLuzProbable &&
          conLuz == other.conLuz &&
          celdasConDatos == other.celdasConDatos;

  @override
  int get hashCode =>
      Object.hash(sinLuzConfirmado, sinLuzProbable, conLuz, celdasConDatos);
}

/// Detalle de una celda H3 Res 8 (`MapH3Res8Item` en `openapi.yaml`).
@immutable
class MapH3Res8Item {
  const MapH3Res8Item({
    required this.id,
    required this.h3Res7,
    required this.parroquiaId,
    required this.municipioId,
    required this.estadoId,
    required this.estado,
    this.origenResolucion,
    required this.ultimaActualizacion,
    this.expiracionTtl,
    required this.reportesEpisodioCount,
    this.franjaHabitualPredominante,
    this.tiempoEstimadoMediana,
    required this.tiempoEstimadoMuestras,
  });

  final String id;
  final String h3Res7;
  final int parroquiaId;
  final int municipioId;
  final int estadoId;
  final CellStatus estado;
  final ResolutionOrigin? origenResolucion;
  final DateTime ultimaActualizacion;
  final DateTime? expiracionTtl;
  final int reportesEpisodioCount;
  final FranjaHabitual? franjaHabitualPredominante;
  final double? tiempoEstimadoMediana;
  final int tiempoEstimadoMuestras;

  static MapH3Res8Item? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final id = _tryParseNonEmptyString(json['id']);
    final h3Res7 = _tryParseNonEmptyString(json['h3_res7']);
    final parroquiaId = _tryParseInt64(json['parroquia_id']);
    final municipioId = _tryParseInt64(json['municipio_id']);
    final estadoId = _tryParseInt64(json['estado_id']);
    final estado = CellStatus.tryParse(json['estado']);
    final ultimaActualizacion =
        _tryParseUtcDateTime(json['ultima_actualizacion']);
    final reportesCount =
        _tryParseNonNegativeInt(json['reportes_episodio_count']);
    final muestras = _tryParseNonNegativeInt(json['tiempo_estimado_muestras']);

    if (id == null ||
        h3Res7 == null ||
        parroquiaId == null ||
        municipioId == null ||
        estadoId == null ||
        estado == null ||
        ultimaActualizacion == null ||
        reportesCount == null ||
        muestras == null) {
      return null;
    }

    final mediana = _tryParseFiniteDouble(json['tiempo_estimado_mediana']);

    return MapH3Res8Item(
      id: id,
      h3Res7: h3Res7,
      parroquiaId: parroquiaId,
      municipioId: municipioId,
      estadoId: estadoId,
      estado: estado,
      origenResolucion: ResolutionOrigin.tryParse(json['origen_resolucion']),
      ultimaActualizacion: ultimaActualizacion,
      expiracionTtl: _tryParseUtcDateTime(json['expiracion_ttl']),
      reportesEpisodioCount: reportesCount,
      franjaHabitualPredominante:
          FranjaHabitual.tryParse(json['franja_habitual_predominante']),
      tiempoEstimadoMediana: mediana,
      tiempoEstimadoMuestras: muestras,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MapH3Res8Item &&
          id == other.id &&
          h3Res7 == other.h3Res7 &&
          parroquiaId == other.parroquiaId &&
          municipioId == other.municipioId &&
          estadoId == other.estadoId &&
          estado == other.estado &&
          origenResolucion == other.origenResolucion &&
          ultimaActualizacion == other.ultimaActualizacion &&
          expiracionTtl == other.expiracionTtl &&
          reportesEpisodioCount == other.reportesEpisodioCount &&
          franjaHabitualPredominante == other.franjaHabitualPredominante &&
          tiempoEstimadoMediana == other.tiempoEstimadoMediana &&
          tiempoEstimadoMuestras == other.tiempoEstimadoMuestras;

  @override
  int get hashCode => Object.hash(
    id,
    h3Res7,
    parroquiaId,
    municipioId,
    estadoId,
    estado,
    origenResolucion,
    ultimaActualizacion,
    expiracionTtl,
    reportesEpisodioCount,
    franjaHabitualPredominante,
    tiempoEstimadoMediana,
    tiempoEstimadoMuestras,
  );
}

/// Elemento agregado para `estado`, `municipio`, `parroquia` o `h3_res7`.
@immutable
class MapAggregatedItem {
  const MapAggregatedItem({
    required this.id,
    this.pcode,
    this.nombre,
    required this.estado,
    required this.conteos,
    required this.porcentajeAfectacion,
    this.ultimaActualizacion,
  });

  final String id;
  final String? pcode;
  final String? nombre;
  final CellStatus estado;
  final AggregatedCounts conteos;
  final double porcentajeAfectacion;
  final DateTime? ultimaActualizacion;

  /// Identificador numérico territorial cuando [id] representa un ID entero.
  int? get numericId => int.tryParse(id);

  static MapAggregatedItem? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;

    final rawId = json['id'];
    final String? id;
    if (rawId is String) {
      id = _tryParseNonEmptyString(rawId);
    } else if (rawId is int) {
      id = rawId.toString();
    } else {
      id = null;
    }

    final estado = CellStatus.tryParse(json['estado']);
    final conteos = AggregatedCounts.tryFromJson(json['conteos']);
    final rawPct = _tryParseFiniteDouble(json['porcentaje_afectacion']);

    if (id == null || estado == null || conteos == null || rawPct == null) {
      return null;
    }

    final clampedPct = rawPct.clamp(0.0, 100.0);

    return MapAggregatedItem(
      id: id,
      pcode: _tryParseNonEmptyString(json['pcode']),
      nombre: _tryParseNonEmptyString(json['nombre']),
      estado: estado,
      conteos: conteos,
      porcentajeAfectacion: clampedPct,
      ultimaActualizacion: _tryParseUtcDateTime(json['ultima_actualizacion']),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MapAggregatedItem &&
          id == other.id &&
          pcode == other.pcode &&
          nombre == other.nombre &&
          estado == other.estado &&
          conteos == other.conteos &&
          porcentajeAfectacion == other.porcentajeAfectacion &&
          ultimaActualizacion == other.ultimaActualizacion;

  @override
  int get hashCode => Object.hash(
    id,
    pcode,
    nombre,
    estado,
    conteos,
    porcentajeAfectacion,
    ultimaActualizacion,
  );
}

/// Respuesta parseada de `GET /api/v1/map/state`.
@immutable
class MapStatePayload {
  MapStatePayload({
    required this.level,
    required this.generadoAt,
    List<MapH3Res8Item> h3Res8Items = const [],
    List<MapAggregatedItem> aggregatedItems = const [],
  }) : h3Res8Items = List.unmodifiable(h3Res8Items),
       aggregatedItems = List.unmodifiable(aggregatedItems);

  final MapLevel level;
  final DateTime generadoAt;
  final List<MapH3Res8Item> h3Res8Items;
  final List<MapAggregatedItem> aggregatedItems;

  bool get isEmpty => h3Res8Items.isEmpty && aggregatedItems.isEmpty;

  int get itemCount =>
      level == MapLevel.h3Res8 ? h3Res8Items.length : aggregatedItems.length;

  /// Parsea de forma defensiva `MapStateResponse`.
  ///
  /// - Acepta `items: []` como respuesta válida.
  /// - Descarta ítems individuales malformados.
  /// - Filtra defensivamente ítems con `sin_datos` en `h3_res7` y `h3_res8` (RF-07.2).
  static MapStatePayload? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final level = MapLevel.tryParse(json['level']);
    final generadoAt = _tryParseUtcDateTime(json['generado_at']);
    final rawItems = json['items'];
    if (level == null || generadoAt == null || rawItems is! List<Object?>) {
      return null;
    }

    if (level == MapLevel.h3Res8) {
      final parsed = <MapH3Res8Item>[];
      for (final rawItem in rawItems) {
        final item = MapH3Res8Item.tryFromJson(rawItem);
        if (item != null && item.estado != CellStatus.sinDatos) {
          parsed.add(item);
        }
      }
      return MapStatePayload(
        level: level,
        generadoAt: generadoAt,
        h3Res8Items: parsed,
      );
    }

    final parsed = <MapAggregatedItem>[];
    for (final rawItem in rawItems) {
      final item = MapAggregatedItem.tryFromJson(rawItem);
      if (item == null) continue;
      if (level == MapLevel.h3Res7 && item.estado == CellStatus.sinDatos) {
        continue;
      }
      parsed.add(item);
    }

    return MapStatePayload(
      level: level,
      generadoAt: generadoAt,
      aggregatedItems: parsed,
    );
  }
}

/// Geometría GeoJSON validada para elementos de infraestructura eléctrica.
sealed class GeoJsonGeometry {
  const GeoJsonGeometry({required this.bounds});

  final GeoBounds bounds;

  Map<String, Object?> toGeoJson();

  static GeoJsonGeometry? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final type = _tryParseNonEmptyString(json['type']);
    final coords = json['coordinates'];
    if (type == null || coords == null) return null;

    return switch (type) {
      'Point' => _parsePoint(coords),
      'MultiPoint' => _parseMultiPoint(coords),
      'LineString' => _parseLineString(coords),
      'MultiLineString' => _parseMultiLineString(coords),
      'Polygon' => _parsePolygon(coords),
      'MultiPolygon' => _parseMultiPolygon(coords),
      _ => null,
    };
  }

  static GeoJsonPoint? _parsePoint(Object? coords) {
    final point = _tryParseGeoJsonCoord(coords);
    if (point == null) return null;
    return GeoJsonPoint(
      point: point,
      bounds: GeoBounds(
        minLng: point.lng,
        minLat: point.lat,
        maxLng: point.lng,
        maxLat: point.lat,
      ),
    );
  }

  static GeoJsonMultiPoint? _parseMultiPoint(Object? coords) {
    final points = _tryParseCoordList(coords, minPoints: 1);
    if (points == null) return null;
    final bounds = _computePointBounds(points);
    if (bounds == null) return null;
    return GeoJsonMultiPoint(points: points, bounds: bounds);
  }

  static GeoJsonLineString? _parseLineString(Object? coords) {
    final points = _tryParseCoordList(coords, minPoints: 2);
    if (points == null) return null;
    final bounds = _computePointBounds(points);
    if (bounds == null) return null;
    return GeoJsonLineString(points: points, bounds: bounds);
  }

  static GeoJsonMultiLineString? _parseMultiLineString(Object? coords) {
    if (coords is! List<Object?> || coords.isEmpty) return null;
    final lines = <List<GeoPoint>>[];
    final allPoints = <GeoPoint>[];
    for (final rawLine in coords) {
      final line = _tryParseCoordList(rawLine, minPoints: 2);
      if (line == null) return null;
      lines.add(List.unmodifiable(line));
      allPoints.addAll(line);
    }
    final bounds = _computePointBounds(allPoints);
    if (bounds == null) return null;
    return GeoJsonMultiLineString(lines: lines, bounds: bounds);
  }

  static GeoJsonPolygon? _parsePolygon(Object? coords) {
    final rings = _tryParsePolygonRings(coords);
    if (rings == null) return null;
    final bounds = _computePointBounds(rings.first);
    if (bounds == null) return null;
    return GeoJsonPolygon(rings: rings, bounds: bounds);
  }

  static GeoJsonMultiPolygon? _parseMultiPolygon(Object? coords) {
    if (coords is! List<Object?> || coords.isEmpty) return null;
    final polygons = <List<List<GeoPoint>>>[];
    final allPoints = <GeoPoint>[];
    for (final rawPoly in coords) {
      final rings = _tryParsePolygonRings(rawPoly);
      if (rings == null) return null;
      polygons.add(rings);
      allPoints.addAll(rings.first);
    }
    final bounds = _computePointBounds(allPoints);
    if (bounds == null) return null;
    return GeoJsonMultiPolygon(polygons: polygons, bounds: bounds);
  }
}

@immutable
final class GeoJsonPoint extends GeoJsonGeometry {
  const GeoJsonPoint({required this.point, required super.bounds});

  final GeoPoint point;

  @override
  Map<String, Object?> toGeoJson() => {
    'type': 'Point',
    'coordinates': [point.lng, point.lat],
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GeoJsonPoint && point == other.point;

  @override
  int get hashCode => point.hashCode;
}

@immutable
final class GeoJsonMultiPoint extends GeoJsonGeometry {
  GeoJsonMultiPoint({required List<GeoPoint> points, required super.bounds})
    : points = List.unmodifiable(points);

  final List<GeoPoint> points;

  @override
  Map<String, Object?> toGeoJson() => {
    'type': 'MultiPoint',
    'coordinates': [for (final p in points) [p.lng, p.lat]],
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GeoJsonMultiPoint && listEquals(points, other.points);

  @override
  int get hashCode => Object.hashAll(points);
}

@immutable
final class GeoJsonLineString extends GeoJsonGeometry {
  GeoJsonLineString({required List<GeoPoint> points, required super.bounds})
    : points = List.unmodifiable(points);

  final List<GeoPoint> points;

  @override
  Map<String, Object?> toGeoJson() => {
    'type': 'LineString',
    'coordinates': [for (final p in points) [p.lng, p.lat]],
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GeoJsonLineString && listEquals(points, other.points);

  @override
  int get hashCode => Object.hashAll(points);
}

@immutable
final class GeoJsonMultiLineString extends GeoJsonGeometry {
  GeoJsonMultiLineString({
    required List<List<GeoPoint>> lines,
    required super.bounds,
  }) : lines = List.unmodifiable(lines);

  final List<List<GeoPoint>> lines;

  @override
  Map<String, Object?> toGeoJson() => {
    'type': 'MultiLineString',
    'coordinates': [
      for (final line in lines) [for (final p in line) [p.lng, p.lat]],
    ],
  };
}

@immutable
final class GeoJsonPolygon extends GeoJsonGeometry {
  GeoJsonPolygon({required List<List<GeoPoint>> rings, required super.bounds})
    : rings = List.unmodifiable(rings);

  final List<List<GeoPoint>> rings;

  @override
  Map<String, Object?> toGeoJson() => {
    'type': 'Polygon',
    'coordinates': [
      for (final ring in rings) [for (final p in ring) [p.lng, p.lat]],
    ],
  };
}

@immutable
final class GeoJsonMultiPolygon extends GeoJsonGeometry {
  GeoJsonMultiPolygon({
    required List<List<List<GeoPoint>>> polygons,
    required super.bounds,
  }) : polygons = List.unmodifiable(polygons);

  final List<List<List<GeoPoint>>> polygons;

  @override
  Map<String, Object?> toGeoJson() => {
    'type': 'MultiPolygon',
    'coordinates': [
      for (final poly in polygons)
        [
          for (final ring in poly) [for (final p in ring) [p.lng, p.lat]],
        ],
    ],
  };
}

/// Elemento referencial de infraestructura eléctrica (`InfrastructureItem` en `openapi.yaml`).
@immutable
class InfrastructureItem {
  const InfrastructureItem({
    required this.id,
    required this.osmKey,
    required this.tipo,
    this.nombre,
    this.voltaje,
    this.operador,
    required this.geometry,
  });

  final int id;
  final String osmKey;
  final InfrastructureKind tipo;
  final String? nombre;
  final String? voltaje;
  final String? operador;
  final GeoJsonGeometry geometry;

  static InfrastructureItem? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final id = _tryParseInt64(json['id']);
    final osmKey = _tryParseNonEmptyString(json['osm_key']);
    final tipo = InfrastructureKind.tryParse(json['tipo']);
    final geometry = GeoJsonGeometry.tryFromJson(json['geometry']);

    if (id == null || osmKey == null || tipo == null || geometry == null) {
      return null;
    }

    return InfrastructureItem(
      id: id,
      osmKey: osmKey,
      tipo: tipo,
      nombre: _tryParseNonEmptyString(json['nombre']),
      voltaje: _tryParseNonEmptyString(json['voltaje']),
      operador: _tryParseNonEmptyString(json['operador']),
      geometry: geometry,
    );
  }
}

/// Respuesta parseada de `GET /api/v1/map/infrastructure`.
@immutable
class InfrastructurePayload {
  InfrastructurePayload({required List<InfrastructureItem> items})
    : items = List.unmodifiable(items);

  final List<InfrastructureItem> items;

  bool get isEmpty => items.isEmpty;

  static InfrastructurePayload? tryFromJson(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final rawItems = json['items'];
    if (rawItems is! List<Object?>) return null;

    final parsed = <InfrastructureItem>[];
    for (final rawItem in rawItems) {
      final item = InfrastructureItem.tryFromJson(rawItem);
      if (item != null) {
        parsed.add(item);
      }
    }
    return InfrastructurePayload(items: parsed);
  }
}

/// Polígono administrativo local (Estado, Municipio o Parroquia) con `pcode` oficial.
@immutable
class AdminBoundaryFeature {
  AdminBoundaryFeature({
    required this.pcode,
    required this.nombre,
    required List<List<List<GeoPoint>>> polygons,
    required this.bounds,
  }) : polygons = List.unmodifiable(polygons);

  final String pcode;
  final String nombre;

  /// Lista de polígonos (MultiPolygon normalizado); cada polígono contiene
  /// anillos `[exterior, ...holes]`.
  final List<List<List<GeoPoint>>> polygons;

  final GeoBounds bounds;

  GeoPoint get centroid => bounds.center;

  static AdminBoundaryFeature? tryFromGeoJsonFeature(Object? json) {
    if (json is! Map<Object?, Object?>) return null;
    final props = json['properties'];
    final geom = json['geometry'];
    if (props is! Map<Object?, Object?> || geom is! Map<Object?, Object?>) {
      return null;
    }

    final pcode = _tryParseNonEmptyString(props['pcode']);
    final nombre = _tryParseNonEmptyString(props['nombre']) ?? pcode;
    if (pcode == null || nombre == null) return null;

    final parsedGeometry = GeoJsonGeometry.tryFromJson(geom);
    final List<List<List<GeoPoint>>> polygons;
    final GeoBounds bounds;

    switch (parsedGeometry) {
      case GeoJsonPolygon(:final rings, bounds: final b):
        polygons = [rings];
        bounds = b;
      case GeoJsonMultiPolygon(polygons: final polys, bounds: final b):
        polygons = polys;
        bounds = b;
      default:
        return null;
    }

    return AdminBoundaryFeature(
      pcode: pcode,
      nombre: nombre,
      polygons: polygons,
      bounds: bounds,
    );
  }
}

/// Colección de polígonos administrativos locales para un nivel dado.
@immutable
class AdminGeometryCollection {
  AdminGeometryCollection({
    required this.level,
    required List<AdminBoundaryFeature> features,
  }) : features = List.unmodifiable(features),
       byPcode = Map.unmodifiable({
         for (final feature in features) feature.pcode: feature,
       });

  final MapLevel level;
  final List<AdminBoundaryFeature> features;
  final Map<String, AdminBoundaryFeature> byPcode;

  bool get isEmpty => features.isEmpty;

  static AdminGeometryCollection? tryFromGeoJson(
    MapLevel level,
    Object? json,
  ) {
    if (!level.isAdministrative) return null;
    if (json is! Map<Object?, Object?>) return null;
    final rawFeatures = json['features'];
    if (rawFeatures is! List<Object?>) return null;

    final parsed = <AdminBoundaryFeature>[];
    for (final rawFeature in rawFeatures) {
      final feature = AdminBoundaryFeature.tryFromGeoJsonFeature(rawFeature);
      if (feature != null) {
        parsed.add(feature);
      }
    }

    return AdminGeometryCollection(level: level, features: parsed);
  }
}

/// Metadatos de frescura, caché y estado offline del estado visible del mapa.
@immutable
class MapFreshnessInfo {
  const MapFreshnessInfo({
    required this.isOffline,
    this.savedAt,
    this.lastVerifiedAt,
    this.maxAgeSeconds,
    this.serverGeneratedAt,
  });

  final bool isOffline;
  final DateTime? savedAt;
  final DateTime? lastVerifiedAt;
  final int? maxAgeSeconds;
  final DateTime? serverGeneratedAt;

  DateTime? get effectiveTimestamp => lastVerifiedAt ?? savedAt;

  /// Antigüedad respecto a [nowUtc], acotada a `>= Duration.zero`.
  Duration ageAt(DateTime nowUtc) {
    final reference = effectiveTimestamp;
    if (reference == null) return Duration.zero;
    final diff = nowUtc.toUtc().difference(reference.toUtc());
    return diff.isNegative ? Duration.zero : diff;
  }

  bool isStaleOver(DateTime nowUtc, Duration threshold) {
    if (effectiveTimestamp == null) return false;
    return ageAt(nowUtc) > threshold;
  }
}

/// Selección activa en el mapa para inspeccionar en el *bottom sheet*.
sealed class MapSelection {
  const MapSelection({this.secondaryInfrastructure});

  final InfrastructureItem? secondaryInfrastructure;

  MapSelection copyWithSecondaryInfrastructure(
    InfrastructureItem? secondaryInfrastructure,
  );
}

@immutable
final class AdminTerritorySelection extends MapSelection {
  const AdminTerritorySelection({
    required this.level,
    required this.pcode,
    this.nombre,
    this.parroquiaId,
    required this.estado,
    required this.conteos,
    required this.porcentajeAfectacion,
    this.ultimaActualizacion,
    this.focusPoint,
    super.secondaryInfrastructure,
  });

  final MapLevel level;
  final String pcode;
  final String? nombre;
  final int? parroquiaId;
  final CellStatus estado;
  final AggregatedCounts conteos;
  final double porcentajeAfectacion;
  final DateTime? ultimaActualizacion;
  final GeoPoint? focusPoint;

  @override
  AdminTerritorySelection copyWithSecondaryInfrastructure(
    InfrastructureItem? secondaryInfrastructure,
  ) {
    return AdminTerritorySelection(
      level: level,
      pcode: pcode,
      nombre: nombre,
      parroquiaId: parroquiaId,
      estado: estado,
      conteos: conteos,
      porcentajeAfectacion: porcentajeAfectacion,
      ultimaActualizacion: ultimaActualizacion,
      focusPoint: focusPoint,
      secondaryInfrastructure: secondaryInfrastructure,
    );
  }
}

@immutable
final class H3Res7Selection extends MapSelection {
  const H3Res7Selection({
    required this.item,
    this.focusPoint,
    super.secondaryInfrastructure,
  });

  final MapAggregatedItem item;
  final GeoPoint? focusPoint;

  @override
  H3Res7Selection copyWithSecondaryInfrastructure(
    InfrastructureItem? secondaryInfrastructure,
  ) {
    return H3Res7Selection(
      item: item,
      focusPoint: focusPoint,
      secondaryInfrastructure: secondaryInfrastructure,
    );
  }
}

@immutable
final class H3Res8Selection extends MapSelection {
  const H3Res8Selection({
    required this.item,
    this.focusPoint,
    super.secondaryInfrastructure,
  });

  final MapH3Res8Item item;
  final GeoPoint? focusPoint;

  @override
  H3Res8Selection copyWithSecondaryInfrastructure(
    InfrastructureItem? secondaryInfrastructure,
  ) {
    return H3Res8Selection(
      item: item,
      focusPoint: focusPoint,
      secondaryInfrastructure: secondaryInfrastructure,
    );
  }
}

@immutable
final class InfrastructureSelection extends MapSelection {
  const InfrastructureSelection({required this.item})
    : super(secondaryInfrastructure: null);

  final InfrastructureItem item;

  @override
  InfrastructureSelection copyWithSecondaryInfrastructure(
    InfrastructureItem? secondaryInfrastructure,
  ) {
    return this;
  }
}

/// Selección proveniente del buscador difuso o navegador jerárquico sin
/// requerir `pcode` obligatorio ni exponer `h3_index` para reportes (`RF-06.1`,
/// `RF-07.2`).
@immutable
final class SearchTerritorySelection extends MapSelection {
  const SearchTerritorySelection({
    required this.nivel,
    required this.id,
    required this.nombre,
    this.tipoLugar,
    this.esPoligono,
    this.estadoId,
    this.estadoNombre,
    this.municipioId,
    this.municipioNombre,
    this.parroquiaId,
    this.parroquiaNombre,
    required this.estado,
    required this.conteos,
    required this.porcentajeAfectacion,
    this.ultimaActualizacion,
    this.focusPoint,
    this.isOffline = false,
    this.cachedSavedAt,
    super.secondaryInfrastructure,
  });

  final SearchResultLevel nivel;
  final int id;
  final String nombre;
  final String? tipoLugar;
  final bool? esPoligono;
  final int? estadoId;
  final String? estadoNombre;
  final int? municipioId;
  final String? municipioNombre;
  final int? parroquiaId;
  final String? parroquiaNombre;
  final CellStatus estado;
  final AggregatedCounts conteos;
  final double porcentajeAfectacion;
  final DateTime? ultimaActualizacion;
  final GeoPoint? focusPoint;
  final bool isOffline;
  final DateTime? cachedSavedAt;

  /// Identificador de sector reportable cuando `nivel == sector && id > 0`.
  int? get reportableSectorId =>
      nivel == SearchResultLevel.sector && id > 0 ? id : null;

  /// Identificador de parroquia reportable cuando `nivel == parroquia && id > 0`.
  int? get reportableParroquiaId =>
      nivel == SearchResultLevel.parroquia && id > 0 ? id : null;

  @override
  SearchTerritorySelection copyWithSecondaryInfrastructure(
    InfrastructureItem? secondaryInfrastructure,
  ) {
    return SearchTerritorySelection(
      nivel: nivel,
      id: id,
      nombre: nombre,
      tipoLugar: tipoLugar,
      esPoligono: esPoligono,
      estadoId: estadoId,
      estadoNombre: estadoNombre,
      municipioId: municipioId,
      municipioNombre: municipioNombre,
      parroquiaId: parroquiaId,
      parroquiaNombre: parroquiaNombre,
      estado: estado,
      conteos: conteos,
      porcentajeAfectacion: porcentajeAfectacion,
      ultimaActualizacion: ultimaActualizacion,
      focusPoint: focusPoint,
      isOffline: isOffline,
      cachedSavedAt: cachedSavedAt,
      secondaryInfrastructure: secondaryInfrastructure,
    );
  }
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

int? _tryParseNonNegativeInt(Object? raw) {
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

GeoPoint? _tryParseGeoJsonCoord(Object? raw) {
  if (raw is! List<Object?> || raw.length < 2) return null;
  final lng = _tryParseFiniteDouble(raw[0]);
  final lat = _tryParseFiniteDouble(raw[1]);
  if (lng == null || lat == null) return null;
  final point = GeoPoint(lat: lat, lng: lng);
  return point.isValidWgs84 ? point : null;
}

List<GeoPoint>? _tryParseCoordList(Object? raw, {required int minPoints}) {
  if (raw is! List<Object?> || raw.length < minPoints) return null;
  final points = <GeoPoint>[];
  for (final entry in raw) {
    final point = _tryParseGeoJsonCoord(entry);
    if (point == null) return null;
    points.add(point);
  }
  return List.unmodifiable(points);
}

List<List<GeoPoint>>? _tryParsePolygonRings(Object? raw) {
  if (raw is! List<Object?> || raw.isEmpty) return null;
  final rings = <List<GeoPoint>>[];
  for (final rawRing in raw) {
    final ring = _tryParseCoordList(rawRing, minPoints: 4);
    if (ring == null) return null;
    rings.add(ring);
  }
  return List.unmodifiable(rings);
}

GeoBounds? _computePointBounds(Iterable<GeoPoint> points) {
  var minLng = double.infinity;
  var minLat = double.infinity;
  var maxLng = double.negativeInfinity;
  var maxLat = double.negativeInfinity;
  var hasAny = false;

  for (final point in points) {
    if (!point.isFinite) return null;
    hasAny = true;
    minLng = math.min(minLng, point.lng);
    minLat = math.min(minLat, point.lat);
    maxLng = math.max(maxLng, point.lng);
    maxLat = math.max(maxLat, point.lat);
  }

  if (!hasAny) return null;
  return GeoBounds(
    minLng: minLng,
    minLat: minLat,
    maxLng: maxLng,
    maxLat: maxLat,
  );
}
