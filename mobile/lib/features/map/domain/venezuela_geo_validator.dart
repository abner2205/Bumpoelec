import 'dart:math' as math;

import '../../../core/config/app_config.dart';
import 'map_models.dart';

/// Radio medio esférico de la Tierra en kilómetros (WGS84).
const double earthMeanRadiusKm = 6371.0088;

/// Resultado de la validación local de pertenencia geográfica a Venezuela.
enum VenezuelaCheckResult {
  /// La posición cae dentro de un polígono de Estado o dentro del margen
  /// costero/insular configurado.
  inside,

  /// La posición es válida pero se encuentra fuera de Venezuela y de su margen.
  outside,

  /// No existen polígonos de Estados válidos cargados localmente (assets
  /// ausentes o corruptos); se debe aplicar fallback seguro sin enviar GPS.
  unavailable,
}

/// Calcula la distancia ortodrómica haversine en kilómetros entre [a] y [b].
///
/// Retorna [double.infinity] si alguna coordenada no es WGS84 válida o finita.
double haversineDistanceKm(GeoPoint a, GeoPoint b) {
  if (!a.isValidWgs84 || !b.isValidWgs84) return double.infinity;
  if (a == b) return 0.0;

  final lat1 = _degToRad(a.lat);
  final lat2 = _degToRad(b.lat);
  final dLat = lat2 - lat1;
  final dLng = _degToRad(b.lng - a.lng);

  final sinHalfLat = math.sin(dLat / 2.0);
  final sinHalfLng = math.sin(dLng / 2.0);
  final h =
      sinHalfLat * sinHalfLat +
      math.cos(lat1) * math.cos(lat2) * sinHalfLng * sinHalfLng;
  final clamped = h.clamp(0.0, 1.0);
  final c = 2.0 * math.atan2(math.sqrt(clamped), math.sqrt(1.0 - clamped));
  return earthMeanRadiusKm * c;
}

/// Calcula la distancia mínima aproximada en kilómetros desde [point] al
/// segmento `[start, end]`, proyectando localmente para hallar el pie de la
/// perpendicular y evaluando la distancia exacta mediante [haversineDistanceKm].
double pointToSegmentDistanceKm(
  GeoPoint point,
  GeoPoint start,
  GeoPoint end,
) {
  if (!point.isValidWgs84 || !start.isValidWgs84 || !end.isValidWgs84) {
    return double.infinity;
  }
  if (start == end) {
    return haversineDistanceKm(point, start);
  }

  final cosLat = math.cos(_degToRad(point.lat));
  final sx = _deltaLngWrapped(start.lng, point.lng) * cosLat;
  final sy = start.lat - point.lat;
  final ex = _deltaLngWrapped(end.lng, point.lng) * cosLat;
  final ey = end.lat - point.lat;

  final dx = ex - sx;
  final dy = ey - sy;
  final lenSq = dx * dx + dy * dy;
  if (lenSq == 0.0 || !lenSq.isFinite) {
    return haversineDistanceKm(point, start);
  }

  final t = (-(sx * dx + sy * dy) / lenSq).clamp(0.0, 1.0);
  final closestLng = _wrapLongitude(
    start.lng + t * _deltaLngWrapped(end.lng, start.lng),
  );
  final closest = GeoPoint(
    lat: start.lat + t * (end.lat - start.lat),
    lng: closestLng,
  );
  return haversineDistanceKm(point, closest);
}

/// Evalúa si [point] está dentro de un anillo poligonal mediante *ray-casting*.
///
/// Funciona tanto para anillos cerrados (`first == last`) como abiertos.
bool isPointInRing(GeoPoint point, List<GeoPoint> ring) {
  if (!point.isValidWgs84 || ring.length < 3) return false;

  final x = point.lng;
  final y = point.lat;
  var inside = false;

  for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    final pi = ring[i];
    final pj = ring[j];
    if (!pi.isFinite || !pj.isFinite) continue;

    final xi = pi.lng;
    final yi = pi.lat;
    final xj = pj.lng;
    final yj = pj.lat;

    final crossesLat = (yi > y) != (yj > y);
    if (!crossesLat) continue;

    final intersectLng = (xj - xi) * (y - yi) / (yj - yi) + xi;
    if (x < intersectLng) {
      inside = !inside;
    }
  }

  return inside;
}

/// Evalúa si [point] está dentro de un polígono GeoJSON con soporte de huecos
/// (`rings[0]` exterior y `rings[1..]` anillos interiores).
bool isPointInPolygonRings(GeoPoint point, List<List<GeoPoint>> rings) {
  if (!point.isValidWgs84 || rings.isEmpty) return false;
  if (!isPointInRing(point, rings.first)) return false;

  for (var i = 1; i < rings.length; i++) {
    if (isPointInRing(point, rings[i])) {
      return false;
    }
  }
  return true;
}

/// Validador 100 % local de pertenencia geográfica a Venezuela continental e
/// insular (incluyendo Dependencias Federales / Los Roques) con margen costero.
class VenezuelaGeoValidator {
  VenezuelaGeoValidator({
    required List<AdminBoundaryFeature> stateBoundaries,
    this.coastMarginKm = AppConfig.defaultVenezuelaCoastMarginKm,
  }) : _polygons = _precomputePolygons(stateBoundaries);

  /// Margen costero/insular aplicado por distancia haversine al borde (km).
  final double coastMarginKm;

  final List<_PrecomputedPolygon> _polygons;

  /// Indica si se cuenta con al menos un polígono estatal válido cargado.
  bool get hasValidBoundaries => _polygons.isNotEmpty;

  /// Verifica si [point] cae dentro de Venezuela o dentro de [coastMarginKm]
  /// de cualquier costa o isla incluida en los polígonos locales.
  ///
  /// Nunca lanza excepción: si no hay polígonos válidos cargados, retorna
  /// [VenezuelaCheckResult.unavailable].
  VenezuelaCheckResult check(GeoPoint point) {
    if (_polygons.isEmpty) {
      return VenezuelaCheckResult.unavailable;
    }
    if (!point.isValidWgs84) {
      return VenezuelaCheckResult.outside;
    }

    // 1. Verificación exacta punto-en-polígono con descarte rápido por bbox.
    for (final polygon in _polygons) {
      if (!polygon.exteriorBounds.contains(point)) continue;
      if (_isInsidePrecomputedPolygon(point, polygon)) {
        return VenezuelaCheckResult.inside;
      }
    }

    // 2. Verificación de margen costero/insular mediante distancia haversine.
    final marginKm = (coastMarginKm.isFinite && coastMarginKm > 0.0)
        ? coastMarginKm
        : 0.0;
    if (marginKm == 0.0) {
      return VenezuelaCheckResult.outside;
    }

    for (final polygon in _polygons) {
      if (!_isWithinExpandedBounds(point, polygon.exteriorBounds, marginKm)) {
        continue;
      }
      for (final ringEntry in polygon.rings) {
        if (!_isWithinExpandedBounds(point, ringEntry.bounds, marginKm)) {
          continue;
        }
        final vertices = ringEntry.vertices;
        for (var i = 0, j = vertices.length - 1; i < vertices.length; j = i++) {
          final dist = pointToSegmentDistanceKm(point, vertices[j], vertices[i]);
          if (dist <= marginKm) {
            return VenezuelaCheckResult.inside;
          }
        }
      }
    }

    return VenezuelaCheckResult.outside;
  }
}

final class _PrecomputedRing {
  const _PrecomputedRing({required this.vertices, required this.bounds});

  final List<GeoPoint> vertices;
  final GeoBounds bounds;
}

final class _PrecomputedPolygon {
  const _PrecomputedPolygon({required this.rings});

  final List<_PrecomputedRing> rings;

  GeoBounds get exteriorBounds => rings.first.bounds;
}

List<_PrecomputedPolygon> _precomputePolygons(
  List<AdminBoundaryFeature> stateBoundaries,
) {
  final result = <_PrecomputedPolygon>[];

  for (final feature in stateBoundaries) {
    for (final polygonRings in feature.polygons) {
      if (polygonRings.isEmpty) continue;

      final exterior = _buildPrecomputedRing(polygonRings.first);
      if (exterior == null) continue;

      final rings = <_PrecomputedRing>[exterior];
      for (var i = 1; i < polygonRings.length; i++) {
        final hole = _buildPrecomputedRing(polygonRings[i]);
        if (hole != null) {
          rings.add(hole);
        }
      }
      result.add(_PrecomputedPolygon(rings: rings));
    }
  }

  return result;
}

_PrecomputedRing? _buildPrecomputedRing(List<GeoPoint> vertices) {
  if (vertices.length < 3) return null;

  var minLng = double.infinity;
  var minLat = double.infinity;
  var maxLng = double.negativeInfinity;
  var maxLat = double.negativeInfinity;

  for (final vertex in vertices) {
    if (!vertex.isValidWgs84) return null;
    minLng = math.min(minLng, vertex.lng);
    minLat = math.min(minLat, vertex.lat);
    maxLng = math.max(maxLng, vertex.lng);
    maxLat = math.max(maxLat, vertex.lat);
  }

  return _PrecomputedRing(
    vertices: vertices,
    bounds: GeoBounds(
      minLng: minLng,
      minLat: minLat,
      maxLng: maxLng,
      maxLat: maxLat,
    ),
  );
}

bool _isInsidePrecomputedPolygon(GeoPoint point, _PrecomputedPolygon polygon) {
  if (!isPointInRing(point, polygon.rings.first.vertices)) {
    return false;
  }
  for (var i = 1; i < polygon.rings.length; i++) {
    final hole = polygon.rings[i];
    if (!hole.bounds.contains(point)) continue;
    if (isPointInRing(point, hole.vertices)) {
      return false;
    }
  }
  return true;
}

bool _isWithinExpandedBounds(
  GeoPoint point,
  GeoBounds bounds,
  double marginKm,
) {
  // Factor 1.05 conservador únicamente para descarte rápido sin falsos negativos.
  final paddedKm = marginKm * 1.05;
  final latPad = paddedKm / 110.574;
  if (point.lat < bounds.minLat - latPad ||
      point.lat > bounds.maxLat + latPad) {
    return false;
  }

  final maxAbsLat = math.max(
    bounds.minLat.abs(),
    math.max(bounds.maxLat.abs(), point.lat.abs()),
  );
  final cosLat = math.cos(_degToRad(maxAbsLat));
  if (cosLat <= 1e-4) {
    return true;
  }

  final lngPad = paddedKm / (111.320 * cosLat);
  return point.lng >= bounds.minLng - lngPad &&
      point.lng <= bounds.maxLng + lngPad;
}

double _degToRad(double degrees) => degrees * (math.pi / 180.0);

double _deltaLngWrapped(double targetLng, double originLng) {
  var delta = targetLng - originLng;
  while (delta > 180.0) {
    delta -= 360.0;
  }
  while (delta < -180.0) {
    delta += 360.0;
  }
  return delta;
}

double _wrapLongitude(double lng) {
  var wrapped = lng;
  while (wrapped > 180.0) {
    wrapped -= 360.0;
  }
  while (wrapped < -180.0) {
    wrapped += 360.0;
  }
  return wrapped;
}
