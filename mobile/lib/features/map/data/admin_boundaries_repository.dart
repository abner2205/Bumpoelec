import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:flutter/foundation.dart' show Uint8List, immutable;
import 'package:flutter/services.dart' show AssetBundle, rootBundle;

/// Resultado de cargar los polígonos administrativos locales de un nivel.
@immutable
class AdminBoundariesLoadResult {
  /// Crea un resultado de carga válido o degradado ([hasError] = `true`).
  const AdminBoundariesLoadResult({
    required this.level,
    required this.collection,
    required this.hasError,
    this.errorMessage,
  });

  final MapLevel level;
  final AdminGeometryCollection collection;
  final bool hasError;
  final String? errorMessage;

  bool get isUsable => !hasError && !collection.isEmpty;
}

/// Polígono administrativo local unido por `pcode` con su estado eléctrico.
@immutable
class JoinedAdminFeature {
  /// Crea un elemento listo para renderizar en la coropleta administrativa.
  const JoinedAdminFeature({
    required this.level,
    required this.feature,
    required this.estado,
    required this.conteos,
    required this.porcentajeAfectacion,
    this.ultimaActualizacion,
    this.parroquiaId,
    this.apiId,
    this.apiNombre,
  });

  final MapLevel level;
  final AdminBoundaryFeature feature;
  final CellStatus estado;
  final AggregatedCounts conteos;
  final double porcentajeAfectacion;
  final DateTime? ultimaActualizacion;

  /// ID numérico de parroquia cuando `level == MapLevel.parroquia` y la API
  /// reporta un entero positivo (requerido para habilitar reporte directo).
  final int? parroquiaId;

  final String? apiId;
  final String? apiNombre;

  String get pcode => feature.pcode;
  String get displayName => apiNombre ?? feature.nombre;

  /// Convierte esta geometría unida en una selección para el *bottom sheet*.
  AdminTerritorySelection toSelection({GeoPoint? focusPoint}) {
    return AdminTerritorySelection(
      level: level,
      pcode: pcode,
      nombre: displayName,
      parroquiaId: parroquiaId,
      estado: estado,
      conteos: conteos,
      porcentajeAfectacion: porcentajeAfectacion,
      ultimaActualizacion: ultimaActualizacion,
      focusPoint: focusPoint ?? feature.centroid,
    );
  }
}

/// Colección de polígonos unidos con el payload de estado del backend.
@immutable
class JoinedAdminLayer {
  /// Crea una capa administrativa inmutable resultante de la unión por `pcode`.
  JoinedAdminLayer({
    required this.level,
    required List<JoinedAdminFeature> features,
    required this.discardedUnknownPcodes,
  }) : features = List.unmodifiable(features);

  final MapLevel level;
  final List<JoinedAdminFeature> features;
  final int discardedUnknownPcodes;
}

/// Repositorio de polígonos administrativos locales comprimidos (`gzip`).
///
/// Lee `assets/boundaries/{estados,municipios,parroquias}.geojson.gz`,
/// descomprime y parsea en [Isolate.run] para no bloquear el hilo UI, cachea
/// en memoria y degrada de forma segura sin lanzar excepciones ante fallos.
class AdminBoundariesRepository {
  /// Crea un repositorio usando [bundle] (`rootBundle` por defecto).
  AdminBoundariesRepository({AssetBundle? bundle})
    : _bundle = bundle ?? rootBundle;

  static const String estadosAssetPath =
      'assets/boundaries/estados.geojson.gz';
  static const String municipiosAssetPath =
      'assets/boundaries/municipios.geojson.gz';
  static const String parroquiasAssetPath =
      'assets/boundaries/parroquias.geojson.gz';

  final AssetBundle _bundle;
  final Map<MapLevel, AdminBoundariesLoadResult> _cache =
      <MapLevel, AdminBoundariesLoadResult>{};
  final Map<MapLevel, Future<AdminBoundariesLoadResult>> _inFlight =
      <MapLevel, Future<AdminBoundariesLoadResult>>{};

  /// Devuelve la ruta del asset `gzip` correspondiente a un nivel administrativo.
  static String? assetPathForLevel(MapLevel level) {
    return switch (level) {
      MapLevel.estado => estadosAssetPath,
      MapLevel.municipio => municipiosAssetPath,
      MapLevel.parroquia => parroquiasAssetPath,
      MapLevel.h3Res7 || MapLevel.h3Res8 => null,
    };
  }

  /// Carga y cachea los límites de Estados (usados por `VenezuelaGeoValidator`).
  Future<AdminBoundariesLoadResult> loadEstados() => loadLevel(MapLevel.estado);

  /// Carga, descomprime en isolate y cachea en memoria los polígonos de [level].
  ///
  /// Nunca lanza excepción: si el asset falta, está vacío o corrupto retorna
  /// una colección vacía marcada con `hasError = true` (RF-06.4).
  Future<AdminBoundariesLoadResult> loadLevel(MapLevel level) {
    final cached = _cache[level];
    if (cached != null) {
      return Future<AdminBoundariesLoadResult>.value(cached);
    }

    final existingLoad = _inFlight[level];
    if (existingLoad != null) {
      return existingLoad;
    }

    final future = _loadAndDecodeLevel(level).whenComplete(() {
      _inFlight.remove(level);
    });
    _inFlight[level] = future;
    return future;
  }

  /// Une los polígonos locales de [geometries] con el estado de [payload] por
  /// coincidencia exacta de `pcode`.
  ///
  /// - Polígonos locales ausentes en [payload] se marcan como `sin_datos` con
  ///   `ultimaActualizacion = null` (RF-06.2).
  /// - Registros de [payload] cuyo `pcode` no exista en [geometries] se
  ///   descartan individualmente sin interrumpir el resto (RF-06.3).
  /// - Preserva `parroquiaId` numérico cuando `item.id` en nivel `parroquia`
  ///   parsea a entero positivo.
  JoinedAdminLayer joinWithMapState(
    AdminGeometryCollection geometries,
    MapStatePayload payload,
  ) {
    final apiByPcode = <String, MapAggregatedItem>{};
    var discardedUnknown = 0;

    if (payload.level == geometries.level) {
      for (final item in payload.aggregatedItems) {
        final pcode = item.pcode?.trim();
        if (pcode == null ||
            pcode.isEmpty ||
            !geometries.byPcode.containsKey(pcode)) {
          discardedUnknown++;
          continue;
        }
        apiByPcode[pcode] = item;
      }
    }

    final joined = <JoinedAdminFeature>[];
    for (final feature in geometries.features) {
      final apiItem = apiByPcode[feature.pcode];
      if (apiItem == null) {
        joined.add(
          JoinedAdminFeature(
            level: geometries.level,
            feature: feature,
            estado: CellStatus.sinDatos,
            conteos: AggregatedCounts.zero,
            porcentajeAfectacion: 0.0,
            ultimaActualizacion: null,
          ),
        );
        continue;
      }

      final parsedId = apiItem.numericId;
      final parroquiaId =
          geometries.level == MapLevel.parroquia &&
                  parsedId != null &&
                  parsedId > 0
              ? parsedId
              : null;

      joined.add(
        JoinedAdminFeature(
          level: geometries.level,
          feature: feature,
          estado: apiItem.estado,
          conteos: apiItem.conteos,
          porcentajeAfectacion: apiItem.porcentajeAfectacion,
          ultimaActualizacion: apiItem.ultimaActualizacion,
          parroquiaId: parroquiaId,
          apiId: apiItem.id,
          apiNombre: apiItem.nombre,
        ),
      );
    }

    return JoinedAdminLayer(
      level: geometries.level,
      features: joined,
      discardedUnknownPcodes: discardedUnknown,
    );
  }

  /// Limpia la caché en memoria de colecciones administrativas.
  void clearCache() {
    _cache.clear();
  }

  Future<AdminBoundariesLoadResult> _loadAndDecodeLevel(MapLevel level) async {
    final assetPath = assetPathForLevel(level);
    if (assetPath == null) {
      final result = AdminBoundariesLoadResult(
        level: level,
        collection: AdminGeometryCollection(level: level, features: const []),
        hasError: true,
        errorMessage: 'El nivel solicitado no es administrativo.',
      );
      _cache[level] = result;
      return result;
    }

    try {
      final data = await _bundle.load(assetPath);
      final bytes = Uint8List.fromList(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      if (bytes.isEmpty) {
        return _storeDegradedResult(
          level,
          'El archivo local de límites está vacío.',
        );
      }

      final collection = await Isolate.run(
        () => _decodeGzipGeoJsonInIsolate(level, bytes),
      );
      if (collection == null || collection.isEmpty) {
        return _storeDegradedResult(
          level,
          'El archivo local de límites no contiene polígonos válidos.',
        );
      }

      final result = AdminBoundariesLoadResult(
        level: level,
        collection: collection,
        hasError: false,
      );
      _cache[level] = result;
      return result;
    } on Object {
      return _storeDegradedResult(
        level,
        'No se pudieron cargar los límites administrativos locales.',
      );
    }
  }

  AdminBoundariesLoadResult _storeDegradedResult(
    MapLevel level,
    String message,
  ) {
    final result = AdminBoundariesLoadResult(
      level: level,
      collection: AdminGeometryCollection(level: level, features: const []),
      hasError: true,
      errorMessage: message,
    );
    _cache[level] = result;
    return result;
  }
}

AdminGeometryCollection? _decodeGzipGeoJsonInIsolate(
  MapLevel level,
  Uint8List compressedBytes,
) {
  try {
    final decompressed = gzip.decode(compressedBytes);
    final jsonText = utf8.decode(decompressed);
    final decoded = jsonDecode(jsonText);
    return AdminGeometryCollection.tryFromGeoJson(level, decoded);
  } on FormatException {
    return null;
  }
}
