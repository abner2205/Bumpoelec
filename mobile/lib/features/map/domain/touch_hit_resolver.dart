import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable;

import 'map_models.dart';
import 'venezuela_geo_validator.dart';

/// Coordenada en píxeles lógicos (`dp`) sobre el *viewport* del mapa.
@immutable
class ScreenPoint {
  const ScreenPoint({required this.x, required this.y});

  final double x;
  final double y;

  bool get isFinite => x.isFinite && y.isFinite;

  double distanceTo(ScreenPoint other) {
    final dx = x - other.x;
    final dy = y - other.y;
    return math.sqrt(dx * dx + dy * dy);
  }
}

/// Función proyectora opcional WGS84 → píxeles lógicos (`dp`) del mapa.
typedef GeoToScreenProjector = ScreenPoint Function(GeoPoint point);

/// Candidato táctil para una celda Uber H3 Res 8 con su límite cerrado.
@immutable
class H3Res8HitCandidate {
  const H3Res8HitCandidate({required this.item, required this.boundary});

  final MapH3Res8Item item;
  final List<GeoPoint> boundary;
}

/// Candidato táctil para una celda Uber H3 Res 7 con su límite cerrado.
@immutable
class H3Res7HitCandidate {
  const H3Res7HitCandidate({required this.item, required this.boundary});

  final MapAggregatedItem item;
  final List<GeoPoint> boundary;
}

/// Candidato táctil para un territorio administrativo (`estado`, `municipio` o `parroquia`).
@immutable
class AdminHitCandidate {
  const AdminHitCandidate({
    required this.level,
    required this.feature,
    this.stateItem,
  });

  final MapLevel level;
  final AdminBoundaryFeature feature;
  final MapAggregatedItem? stateItem;

  CellStatus get estado => stateItem?.estado ?? CellStatus.sinDatos;

  AdminTerritorySelection toSelection({required GeoPoint focusPoint}) {
    final item = stateItem;
    return AdminTerritorySelection(
      level: level,
      pcode: feature.pcode,
      nombre: item?.nombre ?? feature.nombre,
      parroquiaId: level == MapLevel.parroquia ? item?.numericId : null,
      estado: item?.estado ?? CellStatus.sinDatos,
      conteos: item?.conteos ?? AggregatedCounts.zero,
      porcentajeAfectacion: item?.porcentajeAfectacion ?? 0.0,
      ultimaActualizacion: item?.ultimaActualizacion,
      focusPoint: focusPoint,
    );
  }
}

/// Resolvedor determinista de toques sobre capas eléctricas y de infraestructura.
///
/// Precedencia obligatoria (RF-10.1–10.6):
/// 1. Celda H3 (`h3_res8`/`h3_res7`) o territorio administrativo con datos (`estado != sin_datos`).
/// 2. Infraestructura referencial (`substation` > `line`, a igual tipo la más cercana en `dp`).
/// 3. Territorio administrativo en estado `sin_datos`.
/// 4. `null` si no intersecta ningún elemento (cierra el *bottom sheet*).
///
/// Cuando coincide un elemento con datos y uno de infraestructura dentro del
/// radio táctil (`>= 16 dp`), retorna la selección primaria con
/// [MapSelection.secondaryInfrastructure] adjunta.
class TouchHitResolver {
  const TouchHitResolver({this.minTouchRadiusDp = defaultMinTouchRadiusDp});

  /// Radio táctil mínimo en píxeles lógicos (`dp`) exigido por RF-10.1.
  static const double defaultMinTouchRadiusDp = 16.0;

  final double minTouchRadiusDp;

  double get effectiveTouchRadiusDp =>
      minTouchRadiusDp.isFinite && minTouchRadiusDp > defaultMinTouchRadiusDp
      ? minTouchRadiusDp
      : defaultMinTouchRadiusDp;

  /// Resuelve el elemento seleccionado para un toque en [tapGeo].
  ///
  /// Se puede proporcionar [project] (proyector nativo/real que compensa zoom,
  /// rotación e inclinación) o [metersPerLogicalPixel] para proyección local
  /// equirectangular aproximada centrada en [tapGeo].
  MapSelection? resolve({
    required GeoPoint tapGeo,
    GeoToScreenProjector? project,
    double? metersPerLogicalPixel,
    List<H3Res8HitCandidate> h3Res8Candidates = const [],
    List<H3Res7HitCandidate> h3Res7Candidates = const [],
    List<AdminHitCandidate> adminCandidates = const [],
    List<InfrastructureItem> infrastructureItems = const [],
  }) {
    if (!tapGeo.isValidWgs84) return null;

    final GeoToScreenProjector? effectiveProjector =
        project ?? _buildLocalProjector(tapGeo, metersPerLogicalPixel);
    final ScreenPoint? tapScreen = effectiveProjector?.call(tapGeo);

    final InfrastructureItem? bestInfrastructure =
        (effectiveProjector != null && tapScreen != null && tapScreen.isFinite)
        ? _findBestInfrastructure(
            tapGeo: tapGeo,
            tapScreen: tapScreen,
            project: effectiveProjector,
            items: infrastructureItems,
            maxDistanceDp: effectiveTouchRadiusDp,
          )
        : null;

    final MapSelection? primaryDataSelection = _findPrimaryDataSelection(
      tapGeo: tapGeo,
      h3Res8Candidates: h3Res8Candidates,
      h3Res7Candidates: h3Res7Candidates,
      adminCandidates: adminCandidates,
    );

    if (primaryDataSelection != null) {
      return primaryDataSelection.copyWithSecondaryInfrastructure(
        bestInfrastructure,
      );
    }

    if (bestInfrastructure != null) {
      return InfrastructureSelection(item: bestInfrastructure);
    }

    for (final candidate in adminCandidates) {
      if (candidate.estado.hasData) continue;
      if (_isPointInAdminFeature(tapGeo, candidate.feature)) {
        return candidate.toSelection(focusPoint: tapGeo);
      }
    }

    return null;
  }

  MapSelection? _findPrimaryDataSelection({
    required GeoPoint tapGeo,
    required List<H3Res8HitCandidate> h3Res8Candidates,
    required List<H3Res7HitCandidate> h3Res7Candidates,
    required List<AdminHitCandidate> adminCandidates,
  }) {
    for (final candidate in h3Res8Candidates) {
      if (!candidate.item.estado.hasData) continue;
      if (isPointInRing(tapGeo, candidate.boundary)) {
        return H3Res8Selection(item: candidate.item, focusPoint: tapGeo);
      }
    }

    for (final candidate in h3Res7Candidates) {
      if (!candidate.item.estado.hasData) continue;
      if (isPointInRing(tapGeo, candidate.boundary)) {
        return H3Res7Selection(item: candidate.item, focusPoint: tapGeo);
      }
    }

    for (final candidate in adminCandidates) {
      if (!candidate.estado.hasData) continue;
      if (_isPointInAdminFeature(tapGeo, candidate.feature)) {
        return candidate.toSelection(focusPoint: tapGeo);
      }
    }

    return null;
  }

  InfrastructureItem? _findBestInfrastructure({
    required GeoPoint tapGeo,
    required ScreenPoint tapScreen,
    required GeoToScreenProjector project,
    required List<InfrastructureItem> items,
    required double maxDistanceDp,
  }) {
    InfrastructureItem? bestItem;
    var bestDistanceDp = double.infinity;

    for (final item in items) {
      final distanceDp = _distanceToGeometryDp(
        tapGeo: tapGeo,
        tapScreen: tapScreen,
        geometry: item.geometry,
        project: project,
      );
      if (!distanceDp.isFinite || distanceDp > maxDistanceDp) {
        continue;
      }

      if (bestItem == null ||
          _outranksInfrastructure(
            candidate: item,
            candidateDistanceDp: distanceDp,
            current: bestItem,
            currentDistanceDp: bestDistanceDp,
          )) {
        bestItem = item;
        bestDistanceDp = distanceDp;
      }
    }

    return bestItem;
  }

  bool _outranksInfrastructure({
    required InfrastructureItem candidate,
    required double candidateDistanceDp,
    required InfrastructureItem current,
    required double currentDistanceDp,
  }) {
    // RF-10.3: `substation` tiene prioridad sobre `line`.
    if (candidate.tipo != current.tipo) {
      return candidate.tipo == InfrastructureKind.substation;
    }

    const epsilon = 1e-6;
    if ((candidateDistanceDp - currentDistanceDp).abs() > epsilon) {
      return candidateDistanceDp < currentDistanceDp;
    }

    return candidate.id < current.id;
  }

  double _distanceToGeometryDp({
    required GeoPoint tapGeo,
    required ScreenPoint tapScreen,
    required GeoJsonGeometry geometry,
    required GeoToScreenProjector project,
  }) {
    return switch (geometry) {
      GeoJsonPoint(:final point) => _pointDistanceDp(tapScreen, point, project),
      GeoJsonMultiPoint(:final points) => _minPointDistanceDp(
        tapScreen,
        points,
        project,
      ),
      GeoJsonLineString(:final points) => _polylineDistanceDp(
        tapScreen,
        points,
        project,
      ),
      GeoJsonMultiLineString(:final lines) => _minPolylineDistanceDp(
        tapScreen,
        lines,
        project,
      ),
      GeoJsonPolygon(:final rings) => _polygonDistanceDp(
        tapGeo: tapGeo,
        tapScreen: tapScreen,
        rings: rings,
        project: project,
      ),
      GeoJsonMultiPolygon(:final polygons) => _minPolygonDistanceDp(
        tapGeo: tapGeo,
        tapScreen: tapScreen,
        polygons: polygons,
        project: project,
      ),
    };
  }

  double _pointDistanceDp(
    ScreenPoint tapScreen,
    GeoPoint point,
    GeoToScreenProjector project,
  ) {
    final projected = project(point);
    if (!projected.isFinite) return double.infinity;
    return tapScreen.distanceTo(projected);
  }

  double _minPointDistanceDp(
    ScreenPoint tapScreen,
    List<GeoPoint> points,
    GeoToScreenProjector project,
  ) {
    var best = double.infinity;
    for (final point in points) {
      final d = _pointDistanceDp(tapScreen, point, project);
      if (d < best) best = d;
    }
    return best;
  }

  double _polylineDistanceDp(
    ScreenPoint tapScreen,
    List<GeoPoint> points,
    GeoToScreenProjector project,
  ) {
    if (points.isEmpty) return double.infinity;
    if (points.length == 1) {
      return _pointDistanceDp(tapScreen, points.first, project);
    }

    var best = double.infinity;
    var prev = project(points.first);
    for (var i = 1; i < points.length; i++) {
      final curr = project(points[i]);
      if (prev.isFinite && curr.isFinite) {
        final d = _pointToSegmentDistanceDp(tapScreen, prev, curr);
        if (d < best) best = d;
      }
      prev = curr;
    }
    return best;
  }

  double _minPolylineDistanceDp(
    ScreenPoint tapScreen,
    List<List<GeoPoint>> lines,
    GeoToScreenProjector project,
  ) {
    var best = double.infinity;
    for (final line in lines) {
      final d = _polylineDistanceDp(tapScreen, line, project);
      if (d < best) best = d;
    }
    return best;
  }

  double _polygonDistanceDp({
    required GeoPoint tapGeo,
    required ScreenPoint tapScreen,
    required List<List<GeoPoint>> rings,
    required GeoToScreenProjector project,
  }) {
    if (isPointInPolygonRings(tapGeo, rings)) {
      return 0.0;
    }

    var best = double.infinity;
    for (final ring in rings) {
      final d = _ringBoundaryDistanceDp(tapScreen, ring, project);
      if (d < best) best = d;
    }
    return best;
  }

  double _minPolygonDistanceDp({
    required GeoPoint tapGeo,
    required ScreenPoint tapScreen,
    required List<List<List<GeoPoint>>> polygons,
    required GeoToScreenProjector project,
  }) {
    var best = double.infinity;
    for (final rings in polygons) {
      final d = _polygonDistanceDp(
        tapGeo: tapGeo,
        tapScreen: tapScreen,
        rings: rings,
        project: project,
      );
      if (d == 0.0) return 0.0;
      if (d < best) best = d;
    }
    return best;
  }

  double _ringBoundaryDistanceDp(
    ScreenPoint tapScreen,
    List<GeoPoint> ring,
    GeoToScreenProjector project,
  ) {
    if (ring.isEmpty) return double.infinity;
    if (ring.length == 1) {
      return _pointDistanceDp(tapScreen, ring.first, project);
    }

    var best = double.infinity;
    for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
      final a = project(ring[j]);
      final b = project(ring[i]);
      if (!a.isFinite || !b.isFinite) continue;
      final d = _pointToSegmentDistanceDp(tapScreen, a, b);
      if (d < best) best = d;
    }
    return best;
  }
}

GeoToScreenProjector? _buildLocalProjector(
  GeoPoint origin,
  double? metersPerLogicalPixel,
) {
  if (metersPerLogicalPixel == null ||
      !metersPerLogicalPixel.isFinite ||
      metersPerLogicalPixel <= 0.0) {
    return null;
  }

  const metersPerDegreeLat = (math.pi / 180.0) * earthMeanRadiusKm * 1000.0;
  final metersPerDegreeLng =
      metersPerDegreeLat * math.cos(origin.lat * (math.pi / 180.0));

  return (GeoPoint point) {
    if (!point.isValidWgs84) {
      return const ScreenPoint(x: double.nan, y: double.nan);
    }
    var dLng = point.lng - origin.lng;
    while (dLng > 180.0) {
      dLng -= 360.0;
    }
    while (dLng < -180.0) {
      dLng += 360.0;
    }
    final dLat = point.lat - origin.lat;

    return ScreenPoint(
      x: (dLng * metersPerDegreeLng) / metersPerLogicalPixel,
      y: -(dLat * metersPerDegreeLat) / metersPerLogicalPixel,
    );
  };
}

bool _isPointInAdminFeature(GeoPoint point, AdminBoundaryFeature feature) {
  if (!feature.bounds.contains(point)) return false;
  for (final polygonRings in feature.polygons) {
    if (isPointInPolygonRings(point, polygonRings)) {
      return true;
    }
  }
  return false;
}

double _pointToSegmentDistanceDp(
  ScreenPoint p,
  ScreenPoint a,
  ScreenPoint b,
) {
  final dx = b.x - a.x;
  final dy = b.y - a.y;
  final lenSq = dx * dx + dy * dy;
  if (lenSq == 0.0 || !lenSq.isFinite) {
    return p.distanceTo(a);
  }
  final t = (((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq).clamp(0.0, 1.0);
  final projX = a.x + t * dx;
  final projY = a.y + t * dy;
  final pdx = p.x - projX;
  final pdy = p.y - projY;
  return math.sqrt(pdx * pdx + pdy * pdy);
}
