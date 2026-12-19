import 'dart:math' as math;

import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:flutter/foundation.dart' show immutable;

/// Resultado determinista de resolver el *viewport* para consultar el mapa.
@immutable
class ResolvedViewportQuery {
  const ResolvedViewportQuery({
    required this.requestedLevel,
    required this.effectiveLevel,
    required this.wasDegraded,
    required this.quantizedBbox,
    required this.formattedBbox,
    required this.omitBboxInRequest,
  });

  final MapLevel requestedLevel;
  final MapLevel effectiveLevel;
  final bool wasDegraded;
  final GeoBounds? quantizedBbox;
  final String? formattedBbox;
  final bool omitBboxInRequest;

  /// `true` cuando la consulta requiere `bbox` (`h3_res7`/`h3_res8`) pero el
  /// rectángulo resultó inválido, degenerado o ausente (RF-05.7).
  bool get shouldOmitQuery => !omitBboxInRequest && quantizedBbox == null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ResolvedViewportQuery &&
          requestedLevel == other.requestedLevel &&
          effectiveLevel == other.effectiveLevel &&
          wasDegraded == other.wasDegraded &&
          quantizedBbox == other.quantizedBbox &&
          formattedBbox == other.formattedBbox &&
          omitBboxInRequest == other.omitBboxInRequest;

  @override
  int get hashCode => Object.hash(
    requestedLevel,
    effectiveLevel,
    wasDegraded,
    quantizedBbox,
    formattedBbox,
    omitBboxInRequest,
  );
}

/// Resuelve el nivel de mapa por zoom con histéresis `±0.3`, cuantización de
/// `bbox` WGS84, degradación preventiva por área y elegibilidad OpenInfraMap.
@immutable
class ZoomLevelResolver {
  const ZoomLevelResolver({
    this.maxAreaH3Res8 = AppConfig.defaultMaxAreaH3Res8,
    this.maxAreaH3Res7 = AppConfig.defaultMaxAreaH3Res7,
    this.maxAreaInfrastructure = AppConfig.defaultMaxAreaInfrastructure,
    this.hysteresis = defaultHysteresis,
  });

  factory ZoomLevelResolver.fromConfig(AppConfig config) {
    return ZoomLevelResolver(
      maxAreaH3Res8: config.maxAreaH3Res8,
      maxAreaH3Res7: config.maxAreaH3Res7,
      maxAreaInfrastructure: config.maxAreaInfrastructure,
    );
  }

  static const double boundaryEstadoMunicipio = 7.0;
  static const double boundaryMunicipioParroquia = 9.5;
  static const double boundaryParroquiaH3Res7 = 11.5;
  static const double boundaryH3Res7H3Res8 = 13.5;
  static const double defaultHysteresis = 0.3;
  static const double minInfrastructureZoom = 10.0;

  static const int _quantizeScale = 1000;
  static const double _floatEpsilon = 1e-9;

  final double maxAreaH3Res8;
  final double maxAreaH3Res7;
  final double maxAreaInfrastructure;
  final double hysteresis;

  /// Determina el [MapLevel] aplicando rangos nominales e histéresis `±0.3`
  /// respecto a [previousLevel].
  MapLevel resolveLevel(double zoom, {MapLevel? previousLevel}) {
    if (!zoom.isFinite) {
      return previousLevel ?? MapLevel.estado;
    }

    if (previousLevel == null) {
      return _nominalLevel(zoom);
    }

    final stayInPrevious = switch (previousLevel) {
      MapLevel.estado => zoom < boundaryEstadoMunicipio + hysteresis,
      MapLevel.municipio =>
        zoom >= boundaryEstadoMunicipio - hysteresis &&
            zoom < boundaryMunicipioParroquia + hysteresis,
      MapLevel.parroquia =>
        zoom >= boundaryMunicipioParroquia - hysteresis &&
            zoom < boundaryParroquiaH3Res7 + hysteresis,
      MapLevel.h3Res7 =>
        zoom >= boundaryParroquiaH3Res7 - hysteresis &&
            zoom < boundaryH3Res7H3Res8 + hysteresis,
      MapLevel.h3Res8 => zoom >= boundaryH3Res7H3Res8 - hysteresis,
    };

    return stayInPrevious ? previousLevel : _nominalLevel(zoom);
  }

  MapLevel _nominalLevel(double zoom) {
    if (zoom < boundaryEstadoMunicipio) return MapLevel.estado;
    if (zoom < boundaryMunicipioParroquia) return MapLevel.municipio;
    if (zoom < boundaryParroquiaH3Res7) return MapLevel.parroquia;
    if (zoom < boundaryH3Res7H3Res8) return MapLevel.h3Res7;
    return MapLevel.h3Res8;
  }

  /// Calcula la envolvente alineada a ejes WGS84 a partir de los vértices
  /// visibles de la cámara (compensando rotación `bearing` e inclinación `tilt`).
  GeoBounds? computeAxisAlignedBounds(Iterable<GeoPoint> visibleCorners) {
    var minLng = double.infinity;
    var minLat = double.infinity;
    var maxLng = double.negativeInfinity;
    var maxLat = double.negativeInfinity;
    var count = 0;

    for (final corner in visibleCorners) {
      if (!corner.isFinite) return null;
      count++;
      minLng = math.min(minLng, corner.lng);
      minLat = math.min(minLat, corner.lat);
      maxLng = math.max(maxLng, corner.lng);
      maxLat = math.max(maxLat, corner.lat);
    }

    if (count == 0) return null;

    return GeoBounds(
      minLng: minLng,
      minLat: minLat,
      maxLng: maxLng,
      maxLat: maxLat,
    );
  }

  /// Aplica *clamp* a `lng ∈ [-180, 180]` y `lat ∈ [-90, 90]`, rechaza
  /// límites no finitos o degenerados (`min >= max`) y cuantiza a 3 decimales
  /// hacia afuera (`floor` en mínimos, `ceil` en máximos) sin `-0.0`.
  GeoBounds? clampAndQuantize(GeoBounds raw) {
    if (!raw.isFinite) return null;

    final clampedMinLng = raw.minLng.clamp(-180.0, 180.0);
    final clampedMaxLng = raw.maxLng.clamp(-180.0, 180.0);
    final clampedMinLat = raw.minLat.clamp(-90.0, 90.0);
    final clampedMaxLat = raw.maxLat.clamp(-90.0, 90.0);

    if (clampedMinLng >= clampedMaxLng || clampedMinLat >= clampedMaxLat) {
      return null;
    }

    final minLngMillis = _floorMillis(clampedMinLng).clamp(-180000, 180000);
    final maxLngMillis = _ceilMillis(clampedMaxLng).clamp(-180000, 180000);
    final minLatMillis = _floorMillis(clampedMinLat).clamp(-90000, 90000);
    final maxLatMillis = _ceilMillis(clampedMaxLat).clamp(-90000, 90000);

    if (minLngMillis >= maxLngMillis || minLatMillis >= maxLatMillis) {
      return null;
    }

    return GeoBounds(
      minLng: _fromMillis(minLngMillis),
      minLat: _fromMillis(minLatMillis),
      maxLng: _fromMillis(maxLngMillis),
      maxLat: _fromMillis(maxLatMillis),
    );
  }

  /// Serializa [bounds] como `min_lng,min_lat,max_lng,max_lat` usando punto
  /// decimal invariante (`.`) independiente del *locale* del dispositivo.
  String formatBbox(GeoBounds bounds) {
    return '${_formatCoord(bounds.minLng)},'
        '${_formatCoord(bounds.minLat)},'
        '${_formatCoord(bounds.maxLng)},'
        '${_formatCoord(bounds.maxLat)}';
  }

  /// Resuelve el nivel efectivo, la cuantización de `bbox` y la degradación
  /// preventiva `h3_res8 → h3_res7 → parroquia` tras cuantización.
  ResolvedViewportQuery resolveViewport({
    required double zoom,
    MapLevel? previousLevel,
    Iterable<GeoPoint>? visibleCorners,
    GeoBounds? rawBounds,
  }) {
    final requestedLevel = resolveLevel(zoom, previousLevel: previousLevel);
    final effectiveRawBounds =
        rawBounds ??
        (visibleCorners != null
            ? computeAxisAlignedBounds(visibleCorners)
            : null);

    final quantized =
        effectiveRawBounds != null ? clampAndQuantize(effectiveRawBounds) : null;

    var effectiveLevel = requestedLevel;
    if (requestedLevel.isH3 && quantized != null) {
      final area = quantized.areaDegSq;
      if (effectiveLevel == MapLevel.h3Res8 && area > maxAreaH3Res8) {
        effectiveLevel = MapLevel.h3Res7;
      }
      if (effectiveLevel == MapLevel.h3Res7 && area > maxAreaH3Res7) {
        effectiveLevel = MapLevel.parroquia;
      }
    }

    final omitBbox = effectiveLevel.isAdministrative;
    final formatted =
        (omitBbox || quantized == null) ? null : formatBbox(quantized);

    return ResolvedViewportQuery(
      requestedLevel: requestedLevel,
      effectiveLevel: effectiveLevel,
      wasDegraded: effectiveLevel != requestedLevel,
      quantizedBbox: quantized,
      formattedBbox: formatted,
      omitBboxInRequest: omitBbox,
    );
  }

  /// Verifica elegibilidad para consultar/renderizar la capa OpenInfraMap.
  bool isInfrastructureEligible({
    required bool toggleEnabled,
    required double zoom,
    required GeoBounds? quantizedBounds,
    required double maxAreaInfrastructure,
  }) {
    return toggleEnabled &&
        zoom.isFinite &&
        zoom >= minInfrastructureZoom &&
        quantizedBounds != null &&
        quantizedBounds.isValid &&
        quantizedBounds.areaDegSq <= maxAreaInfrastructure;
  }

  int _floorMillis(double value) =>
      (value * _quantizeScale + _floatEpsilon).floor();

  int _ceilMillis(double value) =>
      (value * _quantizeScale - _floatEpsilon).ceil();

  double _fromMillis(int millis) {
    if (millis == 0) return 0.0;
    return millis / _quantizeScale;
  }

  String _formatCoord(double value) {
    final normalized = value == 0.0 ? 0.0 : value;
    return normalized.toStringAsFixed(3).replaceAll(',', '.');
  }
}
