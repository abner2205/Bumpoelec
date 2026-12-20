import 'dart:async';
import 'dart:convert';

import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/data/admin_boundaries_repository.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/domain/touch_hit_resolver.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_view_model.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:maplibre/maplibre.dart';

/// Identificadores estables de fuentes y capas GeoJSON inyectadas sobre el
/// mapa base vectorial (patrón de dos fuentes).
abstract final class MapCanvasLayerIds {
  static const String basemapSource = 'basemap';

  static const String adminSource = 'bumpoelec-admin-source';
  static const String h3Source = 'bumpoelec-h3-source';
  static const String selectionSource = 'bumpoelec-selection-source';
  static const String infrastructureLinesSource =
      'bumpoelec-infra-lines-source';
  static const String infrastructurePointsSource =
      'bumpoelec-infra-points-source';
  static const String userLocationSource = 'bumpoelec-user-location-source';

  static const String adminFillLayer = 'bumpoelec-admin-fill';
  static const String h3FillLayer = 'bumpoelec-h3-fill';

  static const String selectionFillLayer = 'bumpoelec-selection-fill';
  static const String selectionOutlineLayer = 'bumpoelec-selection-outline';
  static const String selectionPointLayer = 'bumpoelec-selection-point';

  static const String infrastructureLinesLayer = 'bumpoelec-infra-lines';
  static const String infrastructurePolygonFillLayer =
      'bumpoelec-infra-polygon-fill';
  static const String infrastructurePolygonOutlineLayer =
      'bumpoelec-infra-polygon-outline';
  static const String infrastructurePointsLayer = 'bumpoelec-infra-points';
  static const String userLocationLayer = 'bumpoelec-user-location-circle';

  static String adminOutlineLayerFor(CellStatus status) =>
      'bumpoelec-admin-outline-${status.apiValue}';

  static String h3OutlineLayerFor(CellStatus status) =>
      'bumpoelec-h3-outline-${status.apiValue}';
}

/// Evento normalizado de toque sobre el lienzo del mapa.
@immutable
class MapCanvasTapEvent {
  const MapCanvasTapEvent({
    required this.tapGeo,
    required this.screenPoint,
    this.metersPerLogicalPixel,
    this.project,
  });

  final GeoPoint tapGeo;
  final ScreenPoint screenPoint;
  final double? metersPerLogicalPixel;
  final GeoToScreenProjector? project;
}

/// Callbacks desde el lienzo (MapLibre o fake de pruebas) hacia [MapCanvasAdapter].
@immutable
class MapCanvasCallbacks {
  const MapCanvasCallbacks({
    required this.onUserGestureStarted,
    required this.onCameraIdle,
    required this.onTap,
    required this.onBasemapLoadStarted,
    required this.onBasemapStyleLoaded,
    required this.onBasemapStyleFailed,
  });

  final VoidCallback onUserGestureStarted;
  final ValueChanged<CameraViewportSnapshot> onCameraIdle;
  final ValueChanged<MapCanvasTapEvent> onTap;
  final VoidCallback onBasemapLoadStarted;
  final VoidCallback onBasemapStyleLoaded;
  final ValueChanged<String?> onBasemapStyleFailed;
}

/// Snapshot puro e inmutable de las fuentes GeoJSON y configuración visual
/// generadas desde [MapUiState] para inyectar sobre el mapa base.
///
/// La ubicación del usuario se representa únicamente en memoria efímera
/// (`userLocationGeoJson`), sin persistencia ni logging (RF-13.1, RF-13.2).
@immutable
class MapCanvasLayerData {
  MapCanvasLayerData({
    required this.brightness,
    required this.basemapStyleUrl,
    required this.usesPmtiles,
    required this.pmtilesSourceUrl,
    required this.pmtilesInlineStyleJson,
    required this.fallbackInlineStyleJson,
    required this.fallbackBackgroundColor,
    required this.basemapTimedOut,
    required this.infrastructureVisible,
    required this.styleGeneration,
    required this.basemapRetryGeneration,
    required Map<String, Object?> adminGeoJson,
    required Map<String, Object?> h3GeoJson,
    required Map<String, Object?> selectionGeoJson,
    required Map<String, Object?> infrastructureLinesGeoJson,
    required Map<String, Object?> infrastructurePointsGeoJson,
    required Map<String, Object?> userLocationGeoJson,
    required this.palette,
  }) : adminGeoJson = Map.unmodifiable(adminGeoJson),
       h3GeoJson = Map.unmodifiable(h3GeoJson),
       selectionGeoJson = Map.unmodifiable(selectionGeoJson),
       infrastructureLinesGeoJson = Map.unmodifiable(
         infrastructureLinesGeoJson,
       ),
       infrastructurePointsGeoJson = Map.unmodifiable(
         infrastructurePointsGeoJson,
       ),
       userLocationGeoJson = Map.unmodifiable(userLocationGeoJson);

  /// Construye un snapshot completo desde [state] y [config].
  factory MapCanvasLayerData.fromState({
    required MapUiState state,
    required AppConfig config,
  }) {
    final palette = BumpoelecTheme.statusPalette(state.brightness);
    final infraVisible =
        state.infrastructureEnabled && !state.infrastructureOutOfRange;
    final infraItems = infraVisible
        ? state.infrastructureItems
        : const <InfrastructureItem>[];
    final usesPmtiles = config.usesPmtiles;
    final pmtilesSourceUrl = config.pmtilesSourceUrl;

    return MapCanvasLayerData(
      brightness: state.brightness,
      basemapStyleUrl: state.basemapStyleUrl,
      usesPmtiles: usesPmtiles,
      pmtilesSourceUrl: pmtilesSourceUrl,
      pmtilesInlineStyleJson: usesPmtiles
          ? buildPmtilesInlineStyleJson(
              pmtilesSourceUrl: pmtilesSourceUrl,
              brightness: state.brightness,
              backgroundColor: palette.mapFallbackBackground,
            )
          : null,
      fallbackInlineStyleJson: buildFallbackInlineStyleJson(
        brightness: state.brightness,
        backgroundColor: palette.mapFallbackBackground,
      ),
      fallbackBackgroundColor: palette.mapFallbackBackground,
      basemapTimedOut: state.basemapTimedOut,
      infrastructureVisible: infraVisible,
      styleGeneration: state.styleGeneration,
      basemapRetryGeneration: state.basemapRetryGeneration,
      adminGeoJson: buildAdminGeoJson(
        state.joinedAdminFeatures,
        palette: palette,
      ),
      h3GeoJson: buildH3GeoJson(
        level: state.level,
        h3Res7Items: state.h3Res7Items,
        h3Res8Items: state.h3Res8Items,
        h3Polygons: state.h3Polygons,
        palette: palette,
      ),
      selectionGeoJson: buildSelectionGeoJson(
        selection: state.selection,
        adminBoundaries: state.adminBoundaries,
        h3Polygons: state.h3Polygons,
        palette: palette,
      ),
      infrastructureLinesGeoJson: buildInfrastructureLinesGeoJson(
        infraItems,
        brightness: state.brightness,
      ),
      infrastructurePointsGeoJson: buildInfrastructurePointsGeoJson(
        infraItems,
        brightness: state.brightness,
      ),
      userLocationGeoJson: _buildUserLocationGeoJson(
        point: state.userLocation,
        isApproximate: state.userLocationIsApproximate,
      ),
      palette: palette,
    );
  }

  final Brightness brightness;
  final String basemapStyleUrl;
  final bool usesPmtiles;
  final String pmtilesSourceUrl;
  final String? pmtilesInlineStyleJson;
  final String fallbackInlineStyleJson;
  final Color fallbackBackgroundColor;
  final bool basemapTimedOut;
  final bool infrastructureVisible;
  final int styleGeneration;
  final int basemapRetryGeneration;
  final Map<String, Object?> adminGeoJson;
  final Map<String, Object?> h3GeoJson;
  final Map<String, Object?> selectionGeoJson;
  final Map<String, Object?> infrastructureLinesGeoJson;
  final Map<String, Object?> infrastructurePointsGeoJson;
  final Map<String, Object?> userLocationGeoJson;
  final BumpoelecStatusPalette palette;

  /// Estilo MapLibre efectivo según fallback por timeout, `.pmtiles` u OpenFreeMap.
  MapStyle resolveMapStyle() {
    if (basemapTimedOut) {
      return MapStyle.json(fallbackInlineStyleJson);
    }
    if (usesPmtiles && pmtilesInlineStyleJson != null) {
      return MapStyle.json(pmtilesInlineStyleJson!);
    }
    return MapStyle.url(basemapStyleUrl);
  }
}

/// Contrato abstracto para desacoplar la lógica del adaptador de la plataforma
/// nativa Android/MapLibre y habilitar pruebas unitarias/widgets en Windows.
abstract interface class MapCanvasDelegate {
  /// Aplica la cuota máxima del caché LRU de teselas vectoriales (`50 MB`).
  Future<void> configureTileCacheQuota(int maxBytes);

  /// Inyecta o actualiza todas las fuentes y capas eléctricas desde memoria.
  Future<void> applyLayers(MapCanvasLayerData layers);

  /// Mueve o anima la cámara hacia el destino indicado.
  Future<void> executeCameraCommand(CameraCommand command);

  /// Libera recursos nativos o en memoria asociados al lienzo.
  void dispose();
}

/// Fábrica de [MapCanvasDelegate] inyectable para pruebas.
typedef MapCanvasDelegateFactory = MapCanvasDelegate Function();

/// Constructor de widget de lienzo inyectable para pruebas sin plataforma nativa.
typedef MapCanvasBuilder =
    Widget Function(
      BuildContext context,
      MapCanvasLayerData layers,
      MapCanvasCallbacks callbacks,
      MapCanvasDelegate delegate,
    );

/// Convierte un [Color] en representación hexadecimal `#RRGGBB`.
String colorToHex(Color color) {
  final r = (color.r * 255.0).round().clamp(0, 255);
  final g = (color.g * 255.0).round().clamp(0, 255);
  final b = (color.b * 255.0).round().clamp(0, 255);
  return '#'
      '${r.toRadixString(16).padLeft(2, '0')}'
      '${g.toRadixString(16).padLeft(2, '0')}'
      '${b.toRadixString(16).padLeft(2, '0')}';
}

/// Construye el `FeatureCollection` GeoJSON para la coropleta administrativa.
///
/// Incluye tokens cromáticos y no cromáticos (`borderWidth`, `dashPattern`,
/// `fillOpacity`) para cumplir RF-04.2.
Map<String, Object?> buildAdminGeoJson(
  List<JoinedAdminFeature> features, {
  required BumpoelecStatusPalette palette,
}) {
  final geoFeatures = <Map<String, Object?>>[];

  for (final joined in features) {
    final geometry = _adminPolygonsToGeoJson(joined.feature.polygons);
    if (geometry == null) continue;

    final statusKey = joined.estado.apiValue;
    final visual = palette.byKey(statusKey);

    geoFeatures.add({
      'type': 'Feature',
      'id': joined.pcode,
      'geometry': geometry,
      'properties': _buildStatusProperties(
        statusKey: statusKey,
        visual: visual,
        extra: {
          'pcode': joined.pcode,
          'nombre': joined.displayName,
          'level': joined.level.apiValue,
          'porcentaje_afectacion': joined.porcentajeAfectacion,
          if (joined.parroquiaId != null) 'parroquia_id': joined.parroquiaId,
        },
      ),
    });
  }

  return _featureCollection(geoFeatures);
}

/// Construye el `FeatureCollection` GeoJSON para hexágonos H3 (`h3_res7`/`h3_res8`).
///
/// Filtra defensivamente cualquier ítem `sin_datos` (RF-07.2) y omite índices
/// sin polígono resuelto válido (RF-07.3).
Map<String, Object?> buildH3GeoJson({
  required MapLevel level,
  required List<MapAggregatedItem> h3Res7Items,
  required List<MapH3Res8Item> h3Res8Items,
  required Map<String, List<GeoPoint>> h3Polygons,
  required BumpoelecStatusPalette palette,
}) {
  final geoFeatures = <Map<String, Object?>>[];

  if (level == MapLevel.h3Res7) {
    for (final item in h3Res7Items) {
      if (item.estado == CellStatus.sinDatos) continue;
      final ring = _ensureClosedRing(h3Polygons[item.id]);
      if (ring == null) continue;

      final statusKey = item.estado.apiValue;
      final visual = palette.byKey(statusKey);
      geoFeatures.add({
        'type': 'Feature',
        'id': item.id,
        'geometry': {
          'type': 'Polygon',
          'coordinates': [_pointsToCoordinates(ring)],
        },
        'properties': _buildStatusProperties(
          statusKey: statusKey,
          visual: visual,
          extra: {
            'id': item.id,
            'level': MapLevel.h3Res7.apiValue,
            'porcentaje_afectacion': item.porcentajeAfectacion,
          },
        ),
      });
    }
  } else if (level == MapLevel.h3Res8) {
    for (final item in h3Res8Items) {
      if (item.estado == CellStatus.sinDatos) continue;
      final ring = _ensureClosedRing(h3Polygons[item.id]);
      if (ring == null) continue;

      final statusKey = item.estado.apiValue;
      final visual = palette.byKey(statusKey);
      geoFeatures.add({
        'type': 'Feature',
        'id': item.id,
        'geometry': {
          'type': 'Polygon',
          'coordinates': [_pointsToCoordinates(ring)],
        },
        'properties': _buildStatusProperties(
          statusKey: statusKey,
          visual: visual,
          extra: {
            'id': item.id,
            'level': MapLevel.h3Res8.apiValue,
            'reportes_episodio_count': item.reportesEpisodioCount,
          },
        ),
      });
    }
  }

  return _featureCollection(geoFeatures);
}

/// Construye el `FeatureCollection` GeoJSON para líneas de transmisión
/// (`LineString` / `MultiLineString`) de infraestructura OpenInfraMap.
Map<String, Object?> buildInfrastructureLinesGeoJson(
  List<InfrastructureItem> items, {
  Brightness brightness = Brightness.light,
}) {
  final lineColor = brightness == Brightness.dark ? '#FBBF24' : '#B45309';
  final geoFeatures = <Map<String, Object?>>[];

  for (final item in items) {
    if (item.geometry is! GeoJsonLineString &&
        item.geometry is! GeoJsonMultiLineString) {
      continue;
    }

    geoFeatures.add({
      'type': 'Feature',
      'id': item.id,
      'geometry': item.geometry.toGeoJson(),
      'properties': {
        'id': item.id,
        'osm_key': item.osmKey,
        'tipo': item.tipo.apiValue,
        'color': lineColor,
        'strokeWidth': 2.5,
        'dashPattern': const <double>[4.0, 2.0],
        if (item.nombre != null) 'nombre': item.nombre,
        if (item.voltaje != null) 'voltaje': item.voltaje,
        if (item.operador != null) 'operador': item.operador,
      },
    });
  }

  return _featureCollection(geoFeatures);
}

/// Construye el `FeatureCollection` GeoJSON para subestaciones/nodos de
/// infraestructura (`Point`, `MultiPoint`, `Polygon`, `MultiPolygon`).
Map<String, Object?> buildInfrastructurePointsGeoJson(
  List<InfrastructureItem> items, {
  Brightness brightness = Brightness.light,
}) {
  final fillColor = brightness == Brightness.dark ? '#38BDF8' : '#0369A1';
  final borderColor = brightness == Brightness.dark ? '#E0F2FE' : '#0C4A6E';
  final geoFeatures = <Map<String, Object?>>[];

  for (final item in items) {
    if (item.geometry is GeoJsonLineString ||
        item.geometry is GeoJsonMultiLineString) {
      continue;
    }

    geoFeatures.add({
      'type': 'Feature',
      'id': item.id,
      'geometry': item.geometry.toGeoJson(),
      'properties': {
        'id': item.id,
        'osm_key': item.osmKey,
        'tipo': item.tipo.apiValue,
        'fillColor': fillColor,
        'borderColor': borderColor,
        'borderWidth': 2.0,
        'fillOpacity': 0.7,
        if (item.nombre != null) 'nombre': item.nombre,
        if (item.voltaje != null) 'voltaje': item.voltaje,
        if (item.operador != null) 'operador': item.operador,
      },
    });
  }

  return _featureCollection(geoFeatures);
}

/// Construye el `FeatureCollection` GeoJSON para resaltar la selección activa.
Map<String, Object?> buildSelectionGeoJson({
  required MapSelection? selection,
  required AdminGeometryCollection? adminBoundaries,
  required Map<String, List<GeoPoint>> h3Polygons,
  required BumpoelecStatusPalette palette,
}) {
  if (selection == null) {
    return _featureCollection(const []);
  }

  final features = <Map<String, Object?>>[];
  switch (selection) {
    case AdminTerritorySelection(:final pcode, :final estado):
      final boundary = adminBoundaries?.byPcode[pcode];
      final geometry = boundary == null
          ? null
          : _adminPolygonsToGeoJson(boundary.polygons);
      if (geometry != null) {
        final visual = palette.byKey(estado.apiValue);
        features.add({
          'type': 'Feature',
          'id': pcode,
          'geometry': geometry,
          'properties': _buildStatusProperties(
            statusKey: estado.apiValue,
            visual: visual,
            extra: {'selectionKind': 'admin', 'pcode': pcode},
          ),
        });
      }

    case H3Res7Selection(:final item):
      final ring = _ensureClosedRing(h3Polygons[item.id]);
      if (ring != null) {
        final visual = palette.byKey(item.estado.apiValue);
        features.add({
          'type': 'Feature',
          'id': item.id,
          'geometry': {
            'type': 'Polygon',
            'coordinates': [_pointsToCoordinates(ring)],
          },
          'properties': _buildStatusProperties(
            statusKey: item.estado.apiValue,
            visual: visual,
            extra: {'selectionKind': 'h3_res7', 'id': item.id},
          ),
        });
      }

    case H3Res8Selection(:final item):
      final ring = _ensureClosedRing(h3Polygons[item.id]);
      if (ring != null) {
        final visual = palette.byKey(item.estado.apiValue);
        features.add({
          'type': 'Feature',
          'id': item.id,
          'geometry': {
            'type': 'Polygon',
            'coordinates': [_pointsToCoordinates(ring)],
          },
          'properties': _buildStatusProperties(
            statusKey: item.estado.apiValue,
            visual: visual,
            extra: {'selectionKind': 'h3_res8', 'id': item.id},
          ),
        });
      }

    case InfrastructureSelection(:final item):
      features.add({
        'type': 'Feature',
        'id': item.id,
        'geometry': item.geometry.toGeoJson(),
        'properties': {
          'selectionKind': 'infrastructure',
          'id': item.id,
          'tipo': item.tipo.apiValue,
          'borderColor': colorToHex(palette.sinLuzProbable.borderColor),
          'borderWidth': 4.0,
          'fillColor': colorToHex(palette.sinLuzProbable.fillColor),
          'fillOpacity': 0.25,
          'dashPattern': const <double>[],
        },
      });

    case SearchTerritorySelection(
      :final nivel,
      :final id,
      :final estado,
      :final focusPoint,
    ):
      if (focusPoint != null && focusPoint.isValidWgs84) {
        final visual = palette.byKey(estado.apiValue);
        features.add({
          'type': 'Feature',
          'id': '${nivel.apiValue}:$id',
          'geometry': {
            'type': 'Point',
            'coordinates': [focusPoint.lng, focusPoint.lat],
          },
          'properties': _buildStatusProperties(
            statusKey: estado.apiValue,
            visual: visual,
            extra: {
              'selectionKind': 'search_territory',
              'nivel': nivel.apiValue,
              'id': id,
            },
          ),
        });
      }
  }

  return _featureCollection(features);
}

/// Construye un estilo MapLibre v8 inline válido para una fuente `.pmtiles`.
///
/// Usa exclusivamente `url: 'pmtiles://...'` (nunca `tiles: [...]`) para
/// preservar la lectura de `minzoom`/`maxzoom` del encabezado PMTiles y el
/// *overzoom* automático (RF-01.2).
String buildPmtilesInlineStyleJson({
  required String pmtilesSourceUrl,
  required Brightness brightness,
  Color? backgroundColor,
}) {
  final trimmed = pmtilesSourceUrl.trim();
  final normalizedUrl = trimmed.startsWith('pmtiles://')
      ? trimmed
      : 'pmtiles://$trimmed';
  final isDark = brightness == Brightness.dark;
  final palette = BumpoelecTheme.statusPalette(brightness);
  final bgHex = colorToHex(backgroundColor ?? palette.mapFallbackBackground);
  final earthHex = isDark ? '#1E293B' : '#F8FAFC';
  final waterHex = isDark ? '#0F172A' : '#CBD5E1';
  final roadHex = isDark ? '#475569' : '#94A3B8';
  final boundaryHex = isDark ? '#64748B' : '#475569';

  final style = <String, Object?>{
    'version': 8,
    'name': isDark ? 'bumpoelec-pmtiles-dark' : 'bumpoelec-pmtiles-light',
    'sources': {
      MapCanvasLayerIds.basemapSource: {
        'type': 'vector',
        'url': normalizedUrl,
        'attribution': '© OpenStreetMap contributors · Protomaps',
      },
    },
    'layers': [
      {
        'id': 'background',
        'type': 'background',
        'paint': {'background-color': bgHex},
      },
      {
        'id': 'earth',
        'type': 'fill',
        'source': MapCanvasLayerIds.basemapSource,
        'source-layer': 'earth',
        'paint': {'fill-color': earthHex},
      },
      {
        'id': 'water',
        'type': 'fill',
        'source': MapCanvasLayerIds.basemapSource,
        'source-layer': 'water',
        'paint': {'fill-color': waterHex},
      },
      {
        'id': 'roads',
        'type': 'line',
        'source': MapCanvasLayerIds.basemapSource,
        'source-layer': 'roads',
        'paint': {'line-color': roadHex, 'line-width': 1.0},
      },
      {
        'id': 'boundaries',
        'type': 'line',
        'source': MapCanvasLayerIds.basemapSource,
        'source-layer': 'boundaries',
        'paint': {'line-color': boundaryHex, 'line-width': 0.8},
      },
    ],
  };

  return jsonEncode(style);
}

/// Construye un estilo MapLibre v8 neutro en memoria para mantener operativas
/// y tocables las capas eléctricas cuando el mapa base falla o expira (RF-02.2).
String buildFallbackInlineStyleJson({
  required Brightness brightness,
  required Color backgroundColor,
}) {
  final isDark = brightness == Brightness.dark;
  final style = <String, Object?>{
    'version': 8,
    'name': isDark ? 'bumpoelec-fallback-dark' : 'bumpoelec-fallback-light',
    'sources': <String, Object?>{},
    'layers': [
      {
        'id': 'fallback-background',
        'type': 'background',
        'paint': {'background-color': colorToHex(backgroundColor)},
      },
    ],
  };
  return jsonEncode(style);
}

Map<String, Object?> _buildUserLocationGeoJson({
  required GeoPoint? point,
  required bool isApproximate,
}) {
  if (point == null || !point.isValidWgs84) {
    return _featureCollection(const []);
  }
  return _featureCollection([
    {
      'type': 'Feature',
      'geometry': {
        'type': 'Point',
        'coordinates': [point.lng, point.lat],
      },
      'properties': {'approximate': isApproximate},
    },
  ]);
}

Map<String, Object?> _buildStatusProperties({
  required String statusKey,
  required ElectricalStatusVisual visual,
  Map<String, Object?> extra = const {},
}) {
  return {
    'estado': statusKey,
    'fillColor': colorToHex(visual.fillColor),
    'borderColor': colorToHex(visual.borderColor),
    'borderWidth': visual.borderWidth,
    'fillOpacity': visual.fillOpacity,
    'dashPattern': List<double>.from(visual.dashPattern),
    'isDashed': visual.dashPattern.isNotEmpty,
    ...extra,
  };
}

Map<String, Object?> _featureCollection(List<Map<String, Object?>> features) {
  return {'type': 'FeatureCollection', 'features': features};
}

Map<String, Object?>? _adminPolygonsToGeoJson(
  List<List<List<GeoPoint>>> polygons,
) {
  final validPolys = <List<List<List<double>>>>[];

  for (final polygonRings in polygons) {
    final validRings = <List<List<double>>>[];
    for (final ring in polygonRings) {
      final closed = _ensureClosedRing(ring);
      if (closed == null) continue;
      validRings.add(_pointsToCoordinates(closed));
    }
    if (validRings.isNotEmpty) {
      validPolys.add(validRings);
    }
  }

  if (validPolys.isEmpty) return null;
  if (validPolys.length == 1) {
    return {'type': 'Polygon', 'coordinates': validPolys.first};
  }
  return {'type': 'MultiPolygon', 'coordinates': validPolys};
}

List<GeoPoint>? _ensureClosedRing(List<GeoPoint>? ring) {
  if (ring == null || ring.length < 3) return null;
  for (final point in ring) {
    if (!point.isValidWgs84) return null;
  }
  final closed = ring.first == ring.last ? ring : [...ring, ring.first];
  return closed.length >= 4 ? closed : null;
}

List<List<double>> _pointsToCoordinates(List<GeoPoint> points) {
  return [
    for (final point in points) [point.lng, point.lat],
  ];
}

/// Implementación real del delegado respaldada por `maplibre ^0.4.1`.
///
/// La cuota de caché de teselas de `50 MB` (RF-01.1) se configura mediante
/// [OfflineManager.setMaximumAmbientCacheSize]; la política de revalidación
/// HTTP/ETag interna de recursos queda gestionada por el caché nativo de
/// MapLibre Native.
class MapLibreCanvasDelegate implements MapCanvasDelegate {
  MapLibreCanvasDelegate({this.minZoom = 4.0, this.maxZoom = 18.0});

  final double minZoom;
  final double maxZoom;

  MapController? _controller;
  StyleController? _styleController;
  OfflineManager? _offlineManager;
  MapCanvasLayerData? _latestLayers;
  bool _styleReady = false;
  bool _disposed = false;
  bool _showingFallbackStyle = false;
  MapStyle? _lastAppliedMapStyle;
  final GlobalKey _mapKey = GlobalKey();

  /// Actualiza el estilo base y retorna el widget [MapLibreMap] listo para montar.
  Widget buildMapWidget({
    required MapCanvasLayerData layers,
    required MapCanvasCallbacks callbacks,
  }) {
    final nextStyle = layers.resolveMapStyle();
    if (_lastAppliedMapStyle != nextStyle) {
      _lastAppliedMapStyle = nextStyle;
      _styleReady = false;
    }
    _latestLayers = layers;
    _showingFallbackStyle = layers.basemapTimedOut;

    return MapLibreMap(
      key: _mapKey,
      options: MapOptions(
        style: nextStyle,
        initCamera: CameraUpdate.position(
          center: Geographic(
            lon: MapViewModel.venezuelaNationalCenter.lng,
            lat: MapViewModel.venezuelaNationalCenter.lat,
          ),
          zoom: MapViewModel.venezuelaNationalZoom,
        ),
        minZoom: minZoom,
        maxZoom: maxZoom,
      ),
      onMapCreated: (controller) {
        if (_disposed) return;
        _controller = controller;
      },
      onLoadingStarted: (_) {
        if (_disposed || _showingFallbackStyle) return;
        callbacks.onBasemapLoadStarted();
      },
      onStyleLoaded: (styleController) {
        if (_disposed) return;
        _styleController = styleController;
        _styleReady = true;
        if (!_showingFallbackStyle) {
          callbacks.onBasemapStyleLoaded();
        }
        final currentLayers = _latestLayers;
        if (currentLayers != null) {
          unawaited(applyLayers(currentLayers));
        }
      },
      onError: (event) {
        if (_disposed || _showingFallbackStyle) return;
        final isBasemapError =
            event.kind == MapErrorKind.style ||
            event.kind == MapErrorKind.glyphs ||
            event.kind == MapErrorKind.sprite ||
            (event.kind == MapErrorKind.source &&
                event.sourceId == MapCanvasLayerIds.basemapSource);
        if (isBasemapError) {
          callbacks.onBasemapStyleFailed(null);
        }
      },
      onCameraMoveStart: (event) {
        if (_disposed) return;
        if (event.reason == CameraChangeReason.gesture) {
          callbacks.onUserGestureStarted();
        }
      },
      onDragStart: (_) {
        if (_disposed) return;
        callbacks.onUserGestureStarted();
      },
      onIdle: (_) {
        if (_disposed) return;
        final snapshot = _buildViewportSnapshot();
        if (snapshot != null) {
          callbacks.onCameraIdle(snapshot);
        }
      },
      onClick: (event) {
        if (_disposed) return;
        callbacks.onUserGestureStarted();
        final controller = _controller;
        final tapGeo = GeoPoint(lat: event.point.lat, lng: event.point.lon);
        final metersPerLogicalPixel = controller?.getMetersPerPixelAtLatitude(
          event.point.lat,
        );
        GeoToScreenProjector? projector;
        if (controller != null) {
          projector = (GeoPoint point) {
            final offset = controller.toScreenLocation(
              Geographic(lon: point.lng, lat: point.lat),
            );
            return ScreenPoint(x: offset.dx, y: offset.dy);
          };
        }
        callbacks.onTap(
          MapCanvasTapEvent(
            tapGeo: tapGeo,
            screenPoint: ScreenPoint(
              x: event.screenPoint.dx,
              y: event.screenPoint.dy,
            ),
            metersPerLogicalPixel: metersPerLogicalPixel,
            project: projector,
          ),
        );
      },
    );
  }

  CameraViewportSnapshot? _buildViewportSnapshot() {
    final controller = _controller;
    if (controller == null) return null;

    final camera = controller.getCamera();
    final visibleBox = controller.getVisibleBounds();
    final rawBounds = GeoBounds(
      minLng: visibleBox.west,
      minLat: visibleBox.south,
      maxLng: visibleBox.east,
      maxLat: visibleBox.north,
    );

    List<GeoPoint>? visibleCorners;
    final renderObject = _mapKey.currentContext?.findRenderObject();
    if (renderObject is RenderBox &&
        renderObject.hasSize &&
        renderObject.size.width > 0 &&
        renderObject.size.height > 0) {
      final w = renderObject.size.width;
      final h = renderObject.size.height;
      final coords = controller.toLngLats([
        Offset.zero,
        Offset(w, 0),
        Offset(w, h),
        Offset(0, h),
      ]);
      if (coords.length == 4) {
        visibleCorners = [
          for (final c in coords) GeoPoint(lat: c.lat, lng: c.lon),
        ];
      }
    }

    return CameraViewportSnapshot(
      zoom: camera.zoom,
      center: GeoPoint(lat: camera.center.lat, lng: camera.center.lon),
      rawBounds: rawBounds,
      visibleCorners: visibleCorners,
      bearing: camera.bearing,
      tilt: camera.pitch,
    );
  }

  @override
  Future<void> configureTileCacheQuota(int maxBytes) async {
    if (_disposed || maxBytes <= 0) return;
    if (!OfflineManager.isSupported) return;
    try {
      final manager = _offlineManager ?? await OfflineManager.createInstance();
      if (_disposed) {
        manager.dispose();
        return;
      }
      _offlineManager = manager;
      await manager.setMaximumAmbientCacheSize(bytes: maxBytes);
    } on Object {
      // Si el runtime nativo no expone caché offline en este entorno, continúa
      // operando sin bloquear el mapa.
    }
  }

  @override
  Future<void> applyLayers(MapCanvasLayerData layers) async {
    _latestLayers = layers;
    final style = _styleController;
    if (_disposed || !_styleReady || style == null) return;

    await _upsertGeoJsonSource(
      style,
      MapCanvasLayerIds.adminSource,
      layers.adminGeoJson,
    );
    await _upsertGeoJsonSource(
      style,
      MapCanvasLayerIds.h3Source,
      layers.h3GeoJson,
    );
    await _upsertGeoJsonSource(
      style,
      MapCanvasLayerIds.infrastructureLinesSource,
      layers.infrastructureLinesGeoJson,
    );
    await _upsertGeoJsonSource(
      style,
      MapCanvasLayerIds.infrastructurePointsSource,
      layers.infrastructurePointsGeoJson,
    );
    await _upsertGeoJsonSource(
      style,
      MapCanvasLayerIds.selectionSource,
      layers.selectionGeoJson,
    );
    await _upsertGeoJsonSource(
      style,
      MapCanvasLayerIds.userLocationSource,
      layers.userLocationGeoJson,
    );

    await _ensureAdminLayers(style, layers.palette);
    await _ensureH3Layers(style, layers.palette);
    await _ensureInfrastructureLayers(style, layers.brightness);
    await _ensureSelectionLayers(style);
    await _ensureUserLocationLayer(style, layers.brightness);
  }

  Future<void> _upsertGeoJsonSource(
    StyleController style,
    String sourceId,
    Map<String, Object?> geoJson,
  ) async {
    final data = GeoJsonData.json(geoJson);
    if (style.sources[sourceId] == null) {
      await style.sources.add(GeoJsonSource.data(id: sourceId, data: data));
    } else {
      await style.sources.updateGeoJsonData(sourceId, data);
    }
  }

  Future<void> _ensureAdminLayers(
    StyleController style,
    BumpoelecStatusPalette palette,
  ) async {
    if (style.layers[MapCanvasLayerIds.adminFillLayer] == null) {
      await style.layers.add(
        FillStyleLayer(
          id: MapCanvasLayerIds.adminFillLayer,
          sourceId: MapCanvasLayerIds.adminSource,
          color: Expression.get('fillColor').convertToColor(),
          opacity: Expression.get('fillOpacity').asNumber(),
        ),
      );
    }

    for (final status in CellStatus.values) {
      final layerId = MapCanvasLayerIds.adminOutlineLayerFor(status);
      final visual = palette.byKey(status.apiValue);
      await _upsertStatusOutlineLayer(
        style: style,
        layerId: layerId,
        sourceId: MapCanvasLayerIds.adminSource,
        status: status,
        visual: visual,
      );
    }
  }

  Future<void> _ensureH3Layers(
    StyleController style,
    BumpoelecStatusPalette palette,
  ) async {
    if (style.layers[MapCanvasLayerIds.h3FillLayer] == null) {
      await style.layers.add(
        FillStyleLayer(
          id: MapCanvasLayerIds.h3FillLayer,
          sourceId: MapCanvasLayerIds.h3Source,
          color: Expression.get('fillColor').convertToColor(),
          opacity: Expression.get('fillOpacity').asNumber(),
        ),
      );
    }

    for (final status in const [
      CellStatus.conLuz,
      CellStatus.sinLuzProbable,
      CellStatus.sinLuzConfirmado,
    ]) {
      final layerId = MapCanvasLayerIds.h3OutlineLayerFor(status);
      final visual = palette.byKey(status.apiValue);
      await _upsertStatusOutlineLayer(
        style: style,
        layerId: layerId,
        sourceId: MapCanvasLayerIds.h3Source,
        status: status,
        visual: visual,
      );
    }
  }

  Future<void> _upsertStatusOutlineLayer({
    required StyleController style,
    required String layerId,
    required String sourceId,
    required CellStatus status,
    required ElectricalStatusVisual visual,
  }) async {
    final existing = style.layers[layerId];
    final dashExpr = visual.dashPattern.isEmpty
        ? null
        : Expression<List<num>>.literal(List<num>.from(visual.dashPattern));

    if (existing == null) {
      await style.layers.add(
        LineStyleLayer(
          id: layerId,
          sourceId: sourceId,
          filter: Expression.raw([
            '==',
            ['get', 'estado'],
            status.apiValue,
          ]),
          color: Expression.literal(visual.borderColor),
          width: Expression.literal(visual.borderWidth),
          dasharray: dashExpr,
        ),
      );
      return;
    }

    if (existing is LineStyleLayer) {
      existing
        ..color = Expression.literal(visual.borderColor)
        ..width = Expression.literal(visual.borderWidth)
        ..dasharray = dashExpr;
    }
  }

  Future<void> _ensureInfrastructureLayers(
    StyleController style,
    Brightness brightness,
  ) async {
    final lineColor = brightness == Brightness.dark
        ? const Color(0xFFFBBF24)
        : const Color(0xFFB45309);
    final pointFill = brightness == Brightness.dark
        ? const Color(0xFF38BDF8)
        : const Color(0xFF0369A1);
    final pointStroke = brightness == Brightness.dark
        ? const Color(0xFFE0F2FE)
        : const Color(0xFF0C4A6E);

    final existingLines = style.layers[MapCanvasLayerIds.infrastructureLinesLayer];
    if (existingLines == null) {
      await style.layers.add(
        LineStyleLayer(
          id: MapCanvasLayerIds.infrastructureLinesLayer,
          sourceId: MapCanvasLayerIds.infrastructureLinesSource,
          color: Expression.literal(lineColor),
          width: const Expression.literal(2.5),
          dasharray: const Expression<List<num>>.literal(<num>[4.0, 2.0]),
        ),
      );
    } else if (existingLines is LineStyleLayer) {
      existingLines.color = Expression.literal(lineColor);
    }

    final existingPolyFill =
        style.layers[MapCanvasLayerIds.infrastructurePolygonFillLayer];
    if (existingPolyFill == null) {
      await style.layers.add(
        FillStyleLayer(
          id: MapCanvasLayerIds.infrastructurePolygonFillLayer,
          sourceId: MapCanvasLayerIds.infrastructurePointsSource,
          filter: const Expression.raw([
            'any',
            [
              '==',
              ['geometry-type'],
              'Polygon',
            ],
            [
              '==',
              ['geometry-type'],
              'MultiPolygon',
            ],
          ]),
          color: Expression.literal(pointFill),
          opacity: const Expression.literal(0.35),
        ),
      );
    } else if (existingPolyFill is FillStyleLayer) {
      existingPolyFill.color = Expression.literal(pointFill);
    }

    final existingPolyOutline =
        style.layers[MapCanvasLayerIds.infrastructurePolygonOutlineLayer];
    if (existingPolyOutline == null) {
      await style.layers.add(
        LineStyleLayer(
          id: MapCanvasLayerIds.infrastructurePolygonOutlineLayer,
          sourceId: MapCanvasLayerIds.infrastructurePointsSource,
          filter: const Expression.raw([
            'any',
            [
              '==',
              ['geometry-type'],
              'Polygon',
            ],
            [
              '==',
              ['geometry-type'],
              'MultiPolygon',
            ],
          ]),
          color: Expression.literal(pointStroke),
          width: const Expression.literal(2.0),
        ),
      );
    } else if (existingPolyOutline is LineStyleLayer) {
      existingPolyOutline.color = Expression.literal(pointStroke);
    }

    final existingPoints =
        style.layers[MapCanvasLayerIds.infrastructurePointsLayer];
    if (existingPoints == null) {
      await style.layers.add(
        CircleStyleLayer(
          id: MapCanvasLayerIds.infrastructurePointsLayer,
          sourceId: MapCanvasLayerIds.infrastructurePointsSource,
          filter: const Expression.raw([
            'any',
            [
              '==',
              ['geometry-type'],
              'Point',
            ],
            [
              '==',
              ['geometry-type'],
              'MultiPoint',
            ],
          ]),
          radius: const Expression.literal(6.0),
          color: Expression.literal(pointFill),
          strokeColor: Expression.literal(pointStroke),
          strokeWidth: const Expression.literal(2.0),
        ),
      );
    } else if (existingPoints is CircleStyleLayer) {
      existingPoints
        ..color = Expression.literal(pointFill)
        ..strokeColor = Expression.literal(pointStroke);
    }
  }

  Future<void> _ensureSelectionLayers(StyleController style) async {
    if (style.layers[MapCanvasLayerIds.selectionFillLayer] == null) {
      await style.layers.add(
        FillStyleLayer(
          id: MapCanvasLayerIds.selectionFillLayer,
          sourceId: MapCanvasLayerIds.selectionSource,
          filter: const Expression.raw([
            'any',
            [
              '==',
              ['geometry-type'],
              'Polygon',
            ],
            [
              '==',
              ['geometry-type'],
              'MultiPolygon',
            ],
          ]),
          color: Expression.get('fillColor').convertToColor(),
          opacity: const Expression.literal(0.28),
        ),
      );
    }

    if (style.layers[MapCanvasLayerIds.selectionOutlineLayer] == null) {
      await style.layers.add(
        LineStyleLayer(
          id: MapCanvasLayerIds.selectionOutlineLayer,
          sourceId: MapCanvasLayerIds.selectionSource,
          color: Expression.get('borderColor').convertToColor(),
          width: const Expression.literal(4.0),
        ),
      );
    }

    if (style.layers[MapCanvasLayerIds.selectionPointLayer] == null) {
      await style.layers.add(
        CircleStyleLayer(
          id: MapCanvasLayerIds.selectionPointLayer,
          sourceId: MapCanvasLayerIds.selectionSource,
          filter: const Expression.raw([
            '==',
            ['geometry-type'],
            'Point',
          ]),
          radius: const Expression.literal(9.0),
          color: Expression.get('fillColor').convertToColor(),
          strokeColor: Expression.get('borderColor').convertToColor(),
          strokeWidth: const Expression.literal(3.0),
        ),
      );
    }
  }

  Future<void> _ensureUserLocationLayer(
    StyleController style,
    Brightness brightness,
  ) async {
    final fillColor = brightness == Brightness.dark
        ? const Color(0xFF60A5FA)
        : const Color(0xFF0D47A1);
    final strokeColor = brightness == Brightness.dark
        ? const Color(0xFF0F172A)
        : const Color(0xFFFFFFFF);

    final existing = style.layers[MapCanvasLayerIds.userLocationLayer];
    if (existing == null) {
      await style.layers.add(
        CircleStyleLayer(
          id: MapCanvasLayerIds.userLocationLayer,
          sourceId: MapCanvasLayerIds.userLocationSource,
          radius: const Expression.literal(7.0),
          color: Expression.literal(fillColor),
          strokeColor: Expression.literal(strokeColor),
          strokeWidth: const Expression.literal(2.5),
        ),
      );
    } else if (existing is CircleStyleLayer) {
      existing
        ..color = Expression.literal(fillColor)
        ..strokeColor = Expression.literal(strokeColor);
    }
  }

  @override
  Future<void> executeCameraCommand(CameraCommand command) async {
    final controller = _controller;
    if (_disposed || controller == null) return;

    final update = CameraUpdate.position(
      center: Geographic(lon: command.target.lng, lat: command.target.lat),
      zoom: command.zoom,
    );
    if (command.animate) {
      await controller.animateCamera(update);
    } else {
      await controller.moveCamera(update);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _styleReady = false;
    _styleController = null;
    _controller = null;
    _latestLayers = null;
    _offlineManager?.dispose();
    _offlineManager = null;
  }
}

/// Adaptador de widget que conecta [MapViewModel] con [MapLibreMap] (o un
/// lienzo/delegado fake en pruebas de widgets en Windows).
class MapCanvasAdapter extends StatefulWidget {
  const MapCanvasAdapter({
    super.key,
    required this.viewModel,
    this.delegateFactory,
    this.canvasBuilder,
    this.minZoom = 4.0,
    this.maxZoom = 18.0,
  });

  final MapViewModel viewModel;
  final MapCanvasDelegateFactory? delegateFactory;
  final MapCanvasBuilder? canvasBuilder;
  final double minZoom;
  final double maxZoom;

  @override
  State<MapCanvasAdapter> createState() => _MapCanvasAdapterState();
}

class _MapCanvasAdapterState extends State<MapCanvasAdapter> {
  late MapCanvasDelegate _delegate;
  late MapCanvasLayerData _layerData;
  late MapCanvasCallbacks _callbacks;
  int? _lastExecutedCameraCommandId;

  @override
  void initState() {
    super.initState();
    _delegate =
        widget.delegateFactory?.call() ??
        MapLibreCanvasDelegate(
          minZoom: widget.minZoom,
          maxZoom: widget.maxZoom,
        );
    _callbacks = _createCallbacks();
    _layerData = MapCanvasLayerData.fromState(
      state: widget.viewModel.state,
      config: widget.viewModel.config,
    );

    widget.viewModel.addListener(_onViewModelChanged);
    unawaited(
      _delegate.configureTileCacheQuota(
        widget.viewModel.config.tileCacheMaxBytes,
      ),
    );
    unawaited(_delegate.applyLayers(_layerData));
    _executePendingCameraCommand(widget.viewModel.state.cameraCommand);
  }

  @override
  void didUpdateWidget(covariant MapCanvasAdapter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewModel != widget.viewModel) {
      oldWidget.viewModel.removeListener(_onViewModelChanged);
      widget.viewModel.addListener(_onViewModelChanged);
      _syncFromViewModel();
    }
  }

  @override
  void dispose() {
    widget.viewModel.removeListener(_onViewModelChanged);
    _delegate.dispose();
    super.dispose();
  }

  MapCanvasCallbacks _createCallbacks() {
    return MapCanvasCallbacks(
      onUserGestureStarted: widget.viewModel.onUserGestureStarted,
      onCameraIdle: widget.viewModel.onCameraIdle,
      onTap: (event) {
        widget.viewModel.onMapTap(
          tapGeo: event.tapGeo,
          project: event.project,
          metersPerLogicalPixel: event.metersPerLogicalPixel,
        );
      },
      onBasemapLoadStarted: widget.viewModel.onBasemapLoadStarted,
      onBasemapStyleLoaded: () {
        widget.viewModel.onBasemapStyleLoaded();
        unawaited(_delegate.applyLayers(_layerData));
      },
      onBasemapStyleFailed: (message) {
        widget.viewModel.onBasemapStyleFailed(message);
      },
    );
  }

  void _onViewModelChanged() {
    if (!mounted) return;
    _syncFromViewModel();
  }

  void _syncFromViewModel() {
    final state = widget.viewModel.state;
    final nextLayers = MapCanvasLayerData.fromState(
      state: state,
      config: widget.viewModel.config,
    );

    setState(() {
      _layerData = nextLayers;
    });

    unawaited(_delegate.applyLayers(nextLayers));
    _executePendingCameraCommand(state.cameraCommand);
  }

  void _executePendingCameraCommand(CameraCommand? command) {
    if (command == null || command.id == _lastExecutedCameraCommandId) {
      return;
    }
    _lastExecutedCameraCommandId = command.id;
    unawaited(_delegate.executeCameraCommand(command));
  }

  @override
  Widget build(BuildContext context) {
    final builder = widget.canvasBuilder;
    Widget canvas;
    if (builder != null) {
      canvas = builder(context, _layerData, _callbacks, _delegate);
    } else if (_delegate is MapLibreCanvasDelegate) {
      canvas = (_delegate as MapLibreCanvasDelegate).buildMapWidget(
        layers: _layerData,
        callbacks: _callbacks,
      );
      // Workaround para maplibre_native 0.4.1 en Android: crea el
      // SurfaceProducer con physicalSize (width * dpr) pero adjunta
      // AndroidSurfaceDescriptor con logicalSize (width, height), lo que
      // recorta el viewport OpenGL a 1/dpr en la esquina inferior izquierda.
      // Fijar devicePixelRatio: 1.0 solo sobre el lienzo alinea ambos
      // tamaños sin degradar los overlays Flutter circundantes.
      final mediaQuery = MediaQuery.maybeOf(context);
      if (defaultTargetPlatform == TargetPlatform.android &&
          mediaQuery != null) {
        canvas = MediaQuery(
          data: mediaQuery.copyWith(devicePixelRatio: 1.0),
          child: canvas,
        );
      }
    } else {
      canvas = const SizedBox.expand();
    }

    return ColoredBox(
      key: _layerData.basemapTimedOut
          ? const Key('map-canvas-fallback-background')
          : const Key('map-canvas-background'),
      color: _layerData.fallbackBackgroundColor,
      child: canvas,
    );
  }
}
