import 'dart:async';
import 'dart:ui' show Brightness;

import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/location/location_service.dart';
import 'package:bumpoelec_mobile/features/map/data/admin_boundaries_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/infrastructure_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/map_state_repository.dart';
import 'package:bumpoelec_mobile/features/map/domain/h3_boundary_service.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/domain/touch_hit_resolver.dart';
import 'package:bumpoelec_mobile/features/map/domain/venezuela_geo_validator.dart';
import 'package:bumpoelec_mobile/features/map/domain/zoom_level_resolver.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart'
    show SearchResultLevel;
import 'package:flutter/foundation.dart'
    show ChangeNotifier, ValueListenable, ValueNotifier, immutable;

/// Fábrica inyectable de temporizadores para pruebas deterministas sin `fake_async`.
typedef TimerFactory = Timer Function(Duration duration, void Function() callback);

/// Instantánea inmutable de la cámara reportada por el lienzo del mapa.
@immutable
class CameraViewportSnapshot {
  const CameraViewportSnapshot({
    required this.zoom,
    required this.center,
    this.rawBounds,
    this.visibleCorners,
    this.bearing = 0.0,
    this.tilt = 0.0,
  });

  final double zoom;
  final GeoPoint center;
  final GeoBounds? rawBounds;
  final List<GeoPoint>? visibleCorners;
  final double bearing;
  final double tilt;
}

/// Comando unidireccional de cámara emitido por [MapViewModel] hacia el lienzo.
@immutable
class CameraCommand {
  const CameraCommand({
    required this.id,
    required this.target,
    required this.zoom,
    this.animate = true,
    this.reason,
  });

  final int id;
  final GeoPoint target;
  final double zoom;
  final bool animate;
  final String? reason;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CameraCommand &&
          id == other.id &&
          target == other.target &&
          zoom == other.zoom &&
          animate == other.animate &&
          reason == other.reason;

  @override
  int get hashCode => Object.hash(id, target, zoom, animate, reason);
}

/// Categoría de aviso derivado de ubicación GPS o validación territorial local.
enum LocationNoticeKind {
  serviceDisabled,
  permissionDenied,
  permissionDeniedForever,
  outsideVenezuela,
  timeout,
  sensorError,
  boundariesUnavailable,
}

/// Aviso no bloqueante relacionado con permisos, GPS o cobertura de Venezuela.
@immutable
class LocationNotice {
  const LocationNotice({
    required this.kind,
    required this.message,
    this.actionLabel,
    this.canOpenLocationSettings = false,
    this.canOpenAppSettings = false,
  });

  final LocationNoticeKind kind;
  final String message;
  final String? actionLabel;
  final bool canOpenLocationSettings;
  final bool canOpenAppSettings;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocationNotice &&
          kind == other.kind &&
          message == other.message &&
          actionLabel == other.actionLabel &&
          canOpenLocationSettings == other.canOpenLocationSettings &&
          canOpenAppSettings == other.canOpenAppSettings;

  @override
  int get hashCode => Object.hash(
    kind,
    message,
    actionLabel,
    canOpenLocationSettings,
    canOpenAppSettings,
  );
}

/// Snapshot inmutable de estado de presentación para la pantalla del mapa.
@immutable
class MapUiState {
  MapUiState({
    this.level = MapLevel.estado,
    this.requestedLevel = MapLevel.estado,
    this.wasDegraded = false,
    this.brightness = Brightness.light,
    required this.basemapStyleUrl,
    this.basemapTimedOut = false,
    this.basemapError,
    this.adminBoundaries,
    List<JoinedAdminFeature> joinedAdminFeatures = const [],
    List<MapAggregatedItem> h3Res7Items = const [],
    List<MapH3Res8Item> h3Res8Items = const [],
    Map<String, List<GeoPoint>> h3Polygons = const {},
    this.infrastructureEnabled = false,
    this.infrastructureOutOfRange = false,
    List<InfrastructureItem> infrastructureItems = const [],
    this.infrastructureError,
    this.freshness = const MapFreshnessInfo(isOffline: false),
    this.isLoadingMap = false,
    this.isLoadingInfrastructure = false,
    this.isRefreshingManually = false,
    this.isEmptyInitialOffline = false,
    this.isFallbackLayer = false,
    this.isStaleOver12h = false,
    this.mapError,
    this.adminAssetsError,
    this.userLocation,
    this.userLocationIsApproximate = false,
    this.locationNotice,
    this.selection,
    this.styleGeneration = 0,
    this.basemapRetryGeneration = 0,
    this.cameraCommand,
    this.canReportDirectly = false,
    this.reportActionHint,
  }) : joinedAdminFeatures = List.unmodifiable(joinedAdminFeatures),
       h3Res7Items = List.unmodifiable(h3Res7Items),
       h3Res8Items = List.unmodifiable(h3Res8Items),
       h3Polygons = Map.unmodifiable(h3Polygons),
       infrastructureItems = List.unmodifiable(infrastructureItems);

  final MapLevel level;
  final MapLevel requestedLevel;
  final bool wasDegraded;
  final Brightness brightness;
  final String basemapStyleUrl;
  final bool basemapTimedOut;
  final String? basemapError;
  final AdminGeometryCollection? adminBoundaries;
  final List<JoinedAdminFeature> joinedAdminFeatures;
  final List<MapAggregatedItem> h3Res7Items;
  final List<MapH3Res8Item> h3Res8Items;
  final Map<String, List<GeoPoint>> h3Polygons;
  final bool infrastructureEnabled;
  final bool infrastructureOutOfRange;
  final List<InfrastructureItem> infrastructureItems;
  final String? infrastructureError;
  final MapFreshnessInfo freshness;
  final bool isLoadingMap;
  final bool isLoadingInfrastructure;
  final bool isRefreshingManually;
  final bool isEmptyInitialOffline;
  final bool isFallbackLayer;
  final bool isStaleOver12h;
  final String? mapError;
  final String? adminAssetsError;

  /// Posición GPS efímera solo en memoria para el indicador visual (RF-13.1).
  final GeoPoint? userLocation;
  final bool userLocationIsApproximate;

  final LocationNotice? locationNotice;
  final MapSelection? selection;

  /// Contador incrementado al cambiar tema en vivo para re-inyectar capas
  /// desde memoria sin refetch HTTP (RF-03.2).
  final int styleGeneration;

  /// Contador incrementado al solicitar reintento del estilo base.
  final int basemapRetryGeneration;

  final CameraCommand? cameraCommand;
  final bool canReportDirectly;
  final String? reportActionHint;

  /// Indica si la selección actual admite la acción `"Acercar para reportar"`.
  bool get canZoomToReport {
    final current = selection;
    if (current is H3Res7Selection) return true;
    if (current is AdminTerritorySelection) {
      return current.level == MapLevel.estado ||
          current.level == MapLevel.municipio;
    }
    if (current is SearchTerritorySelection) {
      return current.nivel == SearchResultLevel.estado ||
          current.nivel == SearchResultLevel.municipio;
    }
    return false;
  }

  /// Etiqueta de acción principal para el *bottom sheet*, o `null` si no aplica.
  String? get reportActionLabel {
    if (canReportDirectly) return 'Reportar en esta zona';
    if (canZoomToReport) return 'Acercar para reportar';
    return null;
  }

  bool get hasRenderedData =>
      joinedAdminFeatures.isNotEmpty ||
      h3Res7Items.isNotEmpty ||
      h3Res8Items.isNotEmpty;

  MapUiState copyWith({
    MapLevel? level,
    MapLevel? requestedLevel,
    bool? wasDegraded,
    Brightness? brightness,
    String? basemapStyleUrl,
    bool? basemapTimedOut,
    String? basemapError,
    bool clearBasemapError = false,
    AdminGeometryCollection? adminBoundaries,
    bool clearAdminBoundaries = false,
    List<JoinedAdminFeature>? joinedAdminFeatures,
    List<MapAggregatedItem>? h3Res7Items,
    List<MapH3Res8Item>? h3Res8Items,
    Map<String, List<GeoPoint>>? h3Polygons,
    bool? infrastructureEnabled,
    bool? infrastructureOutOfRange,
    List<InfrastructureItem>? infrastructureItems,
    String? infrastructureError,
    bool clearInfrastructureError = false,
    MapFreshnessInfo? freshness,
    bool? isLoadingMap,
    bool? isLoadingInfrastructure,
    bool? isRefreshingManually,
    bool? isEmptyInitialOffline,
    bool? isFallbackLayer,
    bool? isStaleOver12h,
    String? mapError,
    bool clearMapError = false,
    String? adminAssetsError,
    bool clearAdminAssetsError = false,
    GeoPoint? userLocation,
    bool clearUserLocation = false,
    bool? userLocationIsApproximate,
    LocationNotice? locationNotice,
    bool clearLocationNotice = false,
    MapSelection? selection,
    bool clearSelection = false,
    int? styleGeneration,
    int? basemapRetryGeneration,
    CameraCommand? cameraCommand,
    bool clearCameraCommand = false,
    bool? canReportDirectly,
    String? reportActionHint,
    bool clearReportActionHint = false,
  }) {
    final nextSelection = clearSelection ? null : (selection ?? this.selection);
    final nextCanReport =
        canReportDirectly ??
        MapViewModel.evaluateCanReportDirectly(nextSelection);
    final nextHint = clearReportActionHint
        ? null
        : (reportActionHint ??
              (selection != null || clearSelection
                  ? MapViewModel.evaluateReportActionHint(nextSelection)
                  : this.reportActionHint));

    return MapUiState(
      level: level ?? this.level,
      requestedLevel: requestedLevel ?? this.requestedLevel,
      wasDegraded: wasDegraded ?? this.wasDegraded,
      brightness: brightness ?? this.brightness,
      basemapStyleUrl: basemapStyleUrl ?? this.basemapStyleUrl,
      basemapTimedOut: basemapTimedOut ?? this.basemapTimedOut,
      basemapError: clearBasemapError
          ? null
          : (basemapError ?? this.basemapError),
      adminBoundaries: clearAdminBoundaries
          ? null
          : (adminBoundaries ?? this.adminBoundaries),
      joinedAdminFeatures: joinedAdminFeatures ?? this.joinedAdminFeatures,
      h3Res7Items: h3Res7Items ?? this.h3Res7Items,
      h3Res8Items: h3Res8Items ?? this.h3Res8Items,
      h3Polygons: h3Polygons ?? this.h3Polygons,
      infrastructureEnabled:
          infrastructureEnabled ?? this.infrastructureEnabled,
      infrastructureOutOfRange:
          infrastructureOutOfRange ?? this.infrastructureOutOfRange,
      infrastructureItems: infrastructureItems ?? this.infrastructureItems,
      infrastructureError: clearInfrastructureError
          ? null
          : (infrastructureError ?? this.infrastructureError),
      freshness: freshness ?? this.freshness,
      isLoadingMap: isLoadingMap ?? this.isLoadingMap,
      isLoadingInfrastructure:
          isLoadingInfrastructure ?? this.isLoadingInfrastructure,
      isRefreshingManually: isRefreshingManually ?? this.isRefreshingManually,
      isEmptyInitialOffline:
          isEmptyInitialOffline ?? this.isEmptyInitialOffline,
      isFallbackLayer: isFallbackLayer ?? this.isFallbackLayer,
      isStaleOver12h: isStaleOver12h ?? this.isStaleOver12h,
      mapError: clearMapError ? null : (mapError ?? this.mapError),
      adminAssetsError: clearAdminAssetsError
          ? null
          : (adminAssetsError ?? this.adminAssetsError),
      userLocation: clearUserLocation
          ? null
          : (userLocation ?? this.userLocation),
      userLocationIsApproximate:
          userLocationIsApproximate ?? this.userLocationIsApproximate,
      locationNotice: clearLocationNotice
          ? null
          : (locationNotice ?? this.locationNotice),
      selection: nextSelection,
      styleGeneration: styleGeneration ?? this.styleGeneration,
      basemapRetryGeneration:
          basemapRetryGeneration ?? this.basemapRetryGeneration,
      cameraCommand: clearCameraCommand
          ? null
          : (cameraCommand ?? this.cameraCommand),
      canReportDirectly: nextCanReport,
      reportActionHint: nextHint,
    );
  }
}

/// ViewModel MVVM que orquesta el mapa eléctrico, sus capas, caché, tema,
/// geolocalización puntual opcional y ciclo de vida.
class MapViewModel extends ChangeNotifier {
  MapViewModel({
    required this.config,
    required this.adminBoundariesRepository,
    required this.mapStateRepository,
    required this.infrastructureRepository,
    required this.h3BoundaryService,
    required this.locationService,
    ZoomLevelResolver? zoomLevelResolver,
    TouchHitResolver? touchHitResolver,
    Brightness initialBrightness = Brightness.light,
    DateTime Function()? clock,
    TimerFactory? timerFactory,
  }) : _zoomResolver =
           zoomLevelResolver ?? ZoomLevelResolver.fromConfig(config),
       _touchHitResolver = touchHitResolver ?? const TouchHitResolver(),
       _clock = clock ?? DateTime.now,
       _timerFactory = timerFactory ?? Timer.new,
       _venezuelaValidator = VenezuelaGeoValidator(
         stateBoundaries: const [],
         coastMarginKm: config.venezuelaCoastMarginKm,
       ),
       _state = MapUiState(
         brightness: initialBrightness,
         basemapStyleUrl: config.activeBasemapStyleUrl(initialBrightness),
       );

  /// Centro geográfico de la vista nacional de Venezuela.
  static const GeoPoint venezuelaNationalCenter = GeoPoint(
    lat: 6.42,
    lng: -66.59,
  );

  /// Zoom inicial de la vista nacional completa de Venezuela.
  static const double venezuelaNationalZoom = 5.2;

  /// Envolvente referencial nacional de Venezuela.
  static const GeoBounds venezuelaNationalBounds = GeoBounds(
    minLng: -73.38,
    minLat: 0.65,
    maxLng: -59.80,
    maxLat: 12.20,
  );

  /// Zoom objetivo al centrar en la ubicación precisa del usuario (`h3_res8`).
  static const double userLocationFocusZoom = 13.8;

  /// Zoom objetivo al centrar en la ubicación aproximada del usuario (`h3_res7`).
  static const double userLocationZoneZoom = 12.5;

  /// Zoom objetivo al encuadrar un `estado` desde el buscador (`< 7.0 - 0.3`).
  static const double zoomForEstadoFocus = 6.2;

  /// Zoom objetivo al encuadrar un `municipio` desde el buscador (`7.3..9.2`).
  static const double zoomForMunicipioFocus = 8.5;

  /// Zoom objetivo al acercar desde `estado`/`municipio` hacia `parroquia`.
  static const double zoomForReportParroquia = 10.2;

  /// Zoom objetivo al acercar desde `h3_res7` hacia `h3_res8`.
  static const double zoomForReportH3Res8 = 14.0;

  /// Aviso discreto cuando un resultado del buscador carece de `centroide` válido.
  static const String invalidSearchCentroidNotice =
      'No fue posible centrar el mapa en esta ubicación. Se muestra su estado eléctrico.';

  /// Resuelve el zoom exacto alineado con [ZoomLevelResolver] para cada nivel
  /// proveniente del buscador o navegador jerárquico (`RF-06.2`).
  static double zoomForSearchLevel(SearchResultLevel level) {
    return switch (level) {
      SearchResultLevel.estado => zoomForEstadoFocus,
      SearchResultLevel.municipio => zoomForMunicipioFocus,
      SearchResultLevel.parroquia => zoomForReportParroquia,
      SearchResultLevel.sector => zoomForReportH3Res8,
    };
  }

  /// Guía mostrada cuando una parroquia local en `sin_datos` carece de ID numérico.
  static const String missingParroquiaIdHint =
      'Acerca al sector para reportar o espera datos de red';

  static const String outOfRangeInfrastructureMessage =
      'Acércate para ver subestaciones y líneas';

  final AppConfig config;
  final AdminBoundariesRepository adminBoundariesRepository;
  final MapStateRepository mapStateRepository;
  final InfrastructureRepository infrastructureRepository;
  final H3BoundaryService h3BoundaryService;
  final LocationService locationService;

  final ZoomLevelResolver _zoomResolver;
  final TouchHitResolver _touchHitResolver;
  final DateTime Function() _clock;
  final TimerFactory _timerFactory;

  VenezuelaGeoValidator _venezuelaValidator;
  List<AdminBoundaryFeature> _estadosBoundaries = const [];
  Future<AdminBoundariesLoadResult>? _estadosLoadFuture;

  MapUiState _state;
  MapUiState get state => _state;

  /// Límites administrativos de Estados ya cargados en memoria, sin releer assets.
  List<AdminBoundaryFeature> get estadosBoundaries => _estadosBoundaries;

  CameraViewportSnapshot _lastViewport = const CameraViewportSnapshot(
    zoom: venezuelaNationalZoom,
    center: venezuelaNationalCenter,
    rawBounds: venezuelaNationalBounds,
  );

  /// Última instantánea de cámara reportada por el mapa (p. ej., para centrar
  /// inicialmente el pin manual).
  CameraViewportSnapshot get lastViewport => _lastViewport;

  final ValueNotifier<CameraViewportSnapshot> _viewportNotifier =
      ValueNotifier<CameraViewportSnapshot>(
        const CameraViewportSnapshot(
          zoom: venezuelaNationalZoom,
          center: venezuelaNationalCenter,
          rawBounds: venezuelaNationalBounds,
        ),
      );

  /// Notificador de cambios del *viewport* al detenerse la cámara sin provocar
  /// reconstrucciones completas de [MapViewModel].
  ValueListenable<CameraViewportSnapshot> get viewportListenable =>
      _viewportNotifier;

  MapLevel _activeEffectiveLevel = MapLevel.estado;
  String? _lastRenderedCacheKey;

  Timer? _debounceTimer;
  Timer? _basemapTimeoutTimer;
  DateTime? _lastManualRefreshAt;

  bool _isPostReportRefreshing = false;
  bool _pendingPostReportRefresh = false;
  Future<void>? _activePostReportRefreshFuture;

  int _cameraCommandCounter = 0;
  int _mapRequestToken = 0;
  int _infraRequestToken = 0;

  bool _initialized = false;
  bool _userInteracted = false;
  bool _isPaused = false;
  bool _disposed = false;

  /// Evalúa si [selection] permite habilitar `"Reportar en esta zona"` (RF-09.2, RF-07.2).
  ///
  /// Jamás consulta `h3_index` proveniente de resúmenes o sectores del buscador.
  static bool evaluateCanReportDirectly(MapSelection? selection) {
    return switch (selection) {
      H3Res8Selection(:final item) => item.id.trim().isNotEmpty,
      AdminTerritorySelection(:final level, :final parroquiaId) =>
        level == MapLevel.parroquia && parroquiaId != null && parroquiaId > 0,
      SearchTerritorySelection(:final nivel, :final id) =>
        (nivel == SearchResultLevel.sector ||
                nivel == SearchResultLevel.parroquia) &&
            id > 0,
      _ => false,
    };
  }

  /// Retorna la guía textual cuando una parroquia local no tiene `parroquia_id`
  /// numérico válido (observación QA #1).
  static String? evaluateReportActionHint(MapSelection? selection) {
    if (selection is AdminTerritorySelection &&
        selection.level == MapLevel.parroquia &&
        (selection.parroquiaId == null || selection.parroquiaId! <= 0)) {
      return missingParroquiaIdHint;
    }
    return null;
  }

  /// Versión de instancia de [evaluateCanReportDirectly].
  bool canReportDirectly(MapSelection? selection) =>
      evaluateCanReportDirectly(selection);

  /// Inicializa límites de Estados, estado inicial nacional y ubicación GPS
  /// puntual opcional (respetando interacción manual previa).
  Future<void> initialize() async {
    if (_disposed || _initialized) return;
    _initialized = true;

    final estadosFuture = _ensureEstadosLoaded();
    const initialResolved = ResolvedViewportQuery(
      requestedLevel: MapLevel.estado,
      effectiveLevel: MapLevel.estado,
      wasDegraded: false,
      quantizedBbox: null,
      formattedBbox: null,
      omitBboxInRequest: true,
    );

    final mapFuture = _fetchMapState(initialResolved);
    final locationFuture = _requestInitialLocationIfAllowed(estadosFuture);

    await Future.wait<void>([
      estadosFuture.then<void>((_) {}),
      mapFuture,
      locationFuture,
    ]);
  }

  /// Registra que el usuario comenzó a mover, rotar o hacer zoom manualmente.
  ///
  /// Descarta cualquier lectura GPS inicial en vuelo para no mover la cámara
  /// inesperadamente (RF-11.5).
  void onUserGestureStarted() {
    _userInteracted = true;
  }

  /// Recibe el *viewport* al detenerse la cámara y aplica *debounce* (`450 ms`).
  void onCameraIdle(CameraViewportSnapshot viewport) {
    if (_disposed) return;
    _lastViewport = viewport;
    _viewportNotifier.value = viewport;

    _debounceTimer?.cancel();
    _debounceTimer = _timerFactory(config.mapDebounceDuration, () {
      _debounceTimer = null;
      unawaited(_handleDebouncedCameraIdle(viewport));
    });
  }

  /// Activa o desactiva la capa referencial de infraestructura OpenInfraMap.
  Future<void> toggleInfrastructure() async {
    if (_disposed) return;

    if (_state.infrastructureEnabled) {
      infrastructureRepository.cancelPending();
      _infraRequestToken++;
      final nextSelection = _stripInfrastructureFromSelection(_state.selection);
      _updateState(
        _state.copyWith(
          infrastructureEnabled: false,
          infrastructureOutOfRange: false,
          infrastructureItems: const [],
          isLoadingInfrastructure: false,
          clearInfrastructureError: true,
          selection: nextSelection,
          clearSelection: nextSelection == null && _state.selection != null,
        ),
      );
      return;
    }

    _updateState(
      _state.copyWith(
        infrastructureEnabled: true,
        clearInfrastructureError: true,
      ),
    );

    final resolved = _zoomResolver.resolveViewport(
      zoom: _lastViewport.zoom,
      previousLevel: _state.level,
      visibleCorners: _lastViewport.visibleCorners,
      rawBounds: _lastViewport.rawBounds,
    );
    await _syncInfrastructureForViewport(_lastViewport, resolved);
  }

  /// Ejecuta un refresco manual sin *debounce* aplicando *throttling* (`2 s` +
  /// bloqueo mientras existe un refresco o carga en vuelo).
  Future<void> manualRefresh() async {
    if (_disposed || _isPaused) return;
    if (_state.isRefreshingManually || _state.isLoadingMap) return;

    final now = _clock().toUtc();
    final last = _lastManualRefreshAt;
    if (last != null && now.difference(last) < config.manualRefreshCooldown) {
      return;
    }

    _lastManualRefreshAt = now;
    _debounceTimer?.cancel();
    _debounceTimer = null;

    if (_state.basemapTimedOut || _state.basemapError != null) {
      retryBasemap();
    }

    _updateState(
      _state.copyWith(isRefreshingManually: true, clearMapError: true),
    );

    try {
      final resolved = _zoomResolver.resolveViewport(
        zoom: _lastViewport.zoom,
        previousLevel: _state.level,
        visibleCorners: _lastViewport.visibleCorners,
        rawBounds: _lastViewport.rawBounds,
      );
      _activeEffectiveLevel = resolved.effectiveLevel;
      _updateState(
        _state.copyWith(
          level: resolved.effectiveLevel,
          requestedLevel: resolved.requestedLevel,
          wasDegraded: resolved.wasDegraded,
        ),
      );

      final futures = <Future<void>>[];
      if (!resolved.shouldOmitQuery) {
        futures.add(_fetchMapState(resolved));
      }
      if (_state.infrastructureEnabled) {
        futures.add(_syncInfrastructureForViewport(_lastViewport, resolved));
      }

      await Future.wait<void>(futures);
    } finally {
      if (!_disposed) {
        _updateState(_state.copyWith(isRefreshingManually: false));
      }
    }
  }

  /// Refresco inmediato posterior a un reporte exitoso (`RF-08.9`).
  ///
  /// Omite el *throttling* de `2 s` de [manualRefresh] y aplica *coalescing*:
  /// si llegan múltiples llamadas mientras un refresco ya está en curso, se
  /// ejecuta exactamente 1 refresco adicional al finalizar en lugar de emitir
  /// ráfagas concurrentes.
  Future<void> refreshAfterReport() {
    if (_disposed) {
      return Future<void>.value();
    }

    if (_isPaused) {
      _pendingPostReportRefresh = true;
      return Future<void>.value();
    }

    if (_isPostReportRefreshing) {
      _pendingPostReportRefresh = true;
      return _activePostReportRefreshFuture ?? Future<void>.value();
    }

    _isPostReportRefreshing = true;
    _pendingPostReportRefresh = false;

    final future = _runPostReportRefreshLoop();
    _activePostReportRefreshFuture = future;
    return future;
  }

  Future<void> _runPostReportRefreshLoop() async {
    try {
      do {
        _pendingPostReportRefresh = false;
        _debounceTimer?.cancel();
        _debounceTimer = null;

        final resolved = _zoomResolver.resolveViewport(
          zoom: _lastViewport.zoom,
          previousLevel: _state.level,
          visibleCorners: _lastViewport.visibleCorners,
          rawBounds: _lastViewport.rawBounds,
        );
        _activeEffectiveLevel = resolved.effectiveLevel;
        if (!_disposed) {
          _updateState(
            _state.copyWith(
              level: resolved.effectiveLevel,
              requestedLevel: resolved.requestedLevel,
              wasDegraded: resolved.wasDegraded,
              clearMapError: true,
            ),
          );
        }

        final futures = <Future<void>>[];
        if (!resolved.shouldOmitQuery) {
          futures.add(_fetchMapState(resolved));
        }
        if (_state.infrastructureEnabled) {
          futures.add(_syncInfrastructureForViewport(_lastViewport, resolved));
        }

        await Future.wait<void>(futures);
      } while (_pendingPostReportRefresh && !_disposed && !_isPaused);
    } finally {
      _isPostReportRefreshing = false;
      _activePostReportRefreshFuture = null;
    }
  }

  /// Cambia el tema claro/oscuro en vivo sin disparar peticiones HTTP (RF-03.2).
  void setBrightness(Brightness brightness) {
    if (_disposed || brightness == _state.brightness) return;

    _basemapTimeoutTimer?.cancel();
    final newStyleUrl = config.activeBasemapStyleUrl(brightness);
    _updateState(
      _state.copyWith(
        brightness: brightness,
        basemapStyleUrl: newStyleUrl,
        basemapTimedOut: false,
        clearBasemapError: true,
        styleGeneration: _state.styleGeneration + 1,
      ),
    );
    _startBasemapTimeoutTimer();
  }

  /// Inicia el temporizador de `12 s` para carga del estilo base (RF-02.1).
  void onBasemapLoadStarted() {
    if (_disposed || _isPaused) return;
    _startBasemapTimeoutTimer();
  }

  /// Cancela el temporizador de estilo base y limpia errores previos.
  void onBasemapStyleLoaded() {
    _basemapTimeoutTimer?.cancel();
    _basemapTimeoutTimer = null;
    if (_disposed) return;

    if (_state.basemapTimedOut || _state.basemapError != null) {
      _updateState(
        _state.copyWith(basemapTimedOut: false, clearBasemapError: true),
      );
    }
  }

  /// Marca el fallo del estilo base manteniendo activas las capas eléctricas.
  void onBasemapStyleFailed([String? message]) {
    _basemapTimeoutTimer?.cancel();
    _basemapTimeoutTimer = null;
    if (_disposed) return;

    _updateState(
      _state.copyWith(
        basemapError:
            message ??
            'No se pudo cargar el mapa base. Las capas eléctricas siguen operativas.',
      ),
    );
  }

  /// Solicita reintentar la carga del estilo base vectorial.
  void retryBasemap() {
    if (_disposed) return;
    _basemapTimeoutTimer?.cancel();
    _updateState(
      _state.copyWith(
        basemapTimedOut: false,
        clearBasemapError: true,
        basemapRetryGeneration: _state.basemapRetryGeneration + 1,
      ),
    );
    if (!_isPaused) {
      _startBasemapTimeoutTimer();
    }
  }

  /// Resuelve un toque en el mapa con precedencia determinista (RF-10.1–10.6).
  void onMapTap({
    required GeoPoint tapGeo,
    GeoToScreenProjector? project,
    double? metersPerLogicalPixel,
  }) {
    if (_disposed) return;

    final h3Res8Candidates = <H3Res8HitCandidate>[];
    final h3Res7Candidates = <H3Res7HitCandidate>[];
    final adminCandidates = <AdminHitCandidate>[];

    if (_state.isFallbackLayer || _state.level.isAdministrative) {
      for (final joined in _state.joinedAdminFeatures) {
        final stateItem = joined.estado.hasData
            ? MapAggregatedItem(
                id: joined.apiId ?? joined.pcode,
                pcode: joined.pcode,
                nombre: joined.displayName,
                estado: joined.estado,
                conteos: joined.conteos,
                porcentajeAfectacion: joined.porcentajeAfectacion,
                ultimaActualizacion: joined.ultimaActualizacion,
              )
            : null;
        adminCandidates.add(
          AdminHitCandidate(
            level: joined.level,
            feature: joined.feature,
            stateItem: stateItem,
          ),
        );
      }
    } else if (_state.level == MapLevel.h3Res8) {
      for (final item in _state.h3Res8Items) {
        final boundary = _state.h3Polygons[item.id];
        if (boundary != null && boundary.isNotEmpty) {
          h3Res8Candidates.add(
            H3Res8HitCandidate(item: item, boundary: boundary),
          );
        }
      }
    } else if (_state.level == MapLevel.h3Res7) {
      for (final item in _state.h3Res7Items) {
        final boundary = _state.h3Polygons[item.id];
        if (boundary != null && boundary.isNotEmpty) {
          h3Res7Candidates.add(
            H3Res7HitCandidate(item: item, boundary: boundary),
          );
        }
      }
    }

    final resolvedSelection = _touchHitResolver.resolve(
      tapGeo: tapGeo,
      project: project,
      metersPerLogicalPixel: metersPerLogicalPixel,
      h3Res8Candidates: h3Res8Candidates,
      h3Res7Candidates: h3Res7Candidates,
      adminCandidates: adminCandidates,
      infrastructureItems: _state.infrastructureEnabled
          ? _state.infrastructureItems
          : const [],
    );

    if (resolvedSelection == null) {
      if (_state.selection != null) {
        _updateState(_state.copyWith(clearSelection: true));
      }
      return;
    }

    _updateState(_state.copyWith(selection: resolvedSelection));
  }

  /// Selecciona un territorio o sector proveniente del buscador/navegador.
  ///
  /// Reemplaza cualquier selección previa en el panel único. Si [focusPoint]
  /// es finito y válido en WGS84 y [moveCameraIfValid] es `true`, emite un
  /// [CameraCommand] con el zoom exacto del nivel y retorna `true`.
  /// Si el `centroide` es inválido o falta, conserva la ficha abierta sin mover
  /// la cámara y retorna `false` (`RF-06.2`, `RF-06.3`).
  bool selectSearchResult(
    SearchTerritorySelection selection, {
    bool moveCameraIfValid = true,
  }) {
    if (_disposed) return false;
    final focusPoint = selection.focusPoint;
    final hasValidFocus = focusPoint != null && focusPoint.isValidWgs84;
    if (moveCameraIfValid && hasValidFocus) {
      final command = _nextCameraCommand(
        target: focusPoint,
        zoom: zoomForSearchLevel(selection.nivel),
        reason: 'search_selection',
      );
      _updateState(
        _state.copyWith(selection: selection, cameraCommand: command),
      );
      return true;
    }

    _updateState(_state.copyWith(selection: selection));
    return hasValidFocus;
  }

  /// Cierra el *bottom sheet* limpiando la selección activa.
  void clearSelection() {
    if (_disposed || _state.selection == null) return;
    _updateState(_state.copyWith(clearSelection: true));
  }

  /// Emite un comando de cámara para acercar la selección actual hacia un nivel
  /// reportable (`parroquia` o `h3_res8`).
  void zoomToReportSelection() {
    if (_disposed) return;
    final selection = _state.selection;
    if (selection == null) return;

    GeoPoint? target;
    double? zoom;

    if (selection is H3Res7Selection) {
      target =
          selection.focusPoint ??
          _polygonCenter(_state.h3Polygons[selection.item.id]) ??
          _lastViewport.center;
      zoom = zoomForReportH3Res8;
    } else if (selection is AdminTerritorySelection &&
        (selection.level == MapLevel.estado ||
            selection.level == MapLevel.municipio)) {
      target =
          selection.focusPoint ??
          _state.adminBoundaries?.byPcode[selection.pcode]?.centroid ??
          _lastViewport.center;
      zoom = zoomForReportParroquia;
    } else if (selection is SearchTerritorySelection &&
        (selection.nivel == SearchResultLevel.estado ||
            selection.nivel == SearchResultLevel.municipio)) {
      final focus = selection.focusPoint;
      target =
          (focus != null && focus.isValidWgs84) ? focus : _lastViewport.center;
      zoom = zoomForReportParroquia;
    }

    if (target != null && zoom != null) {
      _emitCameraCommand(target: target, zoom: zoom, reason: 'zoom_to_report');
    }
  }

  /// Ejecuta una lectura GPS puntual desde el botón `"Mi ubicación"` (RF-12).
  Future<void> requestMyLocation() async {
    if (_disposed || _isPaused) return;
    _userInteracted = true;

    final estadosFuture = _ensureEstadosLoaded();
    final outcome = await locationService.requestCurrentLocation();
    await estadosFuture;

    if (_disposed || _isPaused) return;
    _applyLocationOutcome(outcome, emitNationalFallback: false);
  }

  void clearLocationNotice() {
    if (_disposed || _state.locationNotice == null) return;
    _updateState(_state.copyWith(clearLocationNotice: true));
  }

  Future<bool> openLocationSettings() => locationService.openLocationSettings();

  Future<bool> openAppSettings() => locationService.openAppSettings();

  /// Cancela timers y peticiones en vuelo al pasar a segundo plano (RF-16.2).
  void onLifecyclePaused() {
    if (_disposed) return;
    _isPaused = true;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _basemapTimeoutTimer?.cancel();
    _basemapTimeoutTimer = null;

    mapStateRepository.cancelPending();
    infrastructureRepository.cancelPending();
    _mapRequestToken++;
    _infraRequestToken++;

    if (_state.isLoadingMap ||
        _state.isLoadingInfrastructure ||
        _state.isRefreshingManually) {
      _updateState(
        _state.copyWith(
          isLoadingMap: false,
          isLoadingInfrastructure: false,
          isRefreshingManually: false,
        ),
      );
    }
  }

  /// Reanuda la pantalla preservando estado y refrescando solo si los datos
  /// visibles superan `60 s` (o `max-age` vigente si es mayor) (RF-16.3).
  Future<void> onLifecycleResumed() async {
    if (_disposed) return;
    _isPaused = false;

    final reference = _state.freshness.effectiveTimestamp;
    final baseThreshold = config.resumeStaleThreshold;
    final maxAgeSeconds = _state.freshness.maxAgeSeconds;
    final threshold =
        (maxAgeSeconds != null && maxAgeSeconds > baseThreshold.inSeconds)
        ? Duration(seconds: maxAgeSeconds)
        : baseThreshold;

    final shouldForcePostReport = _pendingPostReportRefresh;
    if (shouldForcePostReport) {
      _pendingPostReportRefresh = false;
      await refreshAfterReport();
      return;
    }

    final shouldRefresh =
        reference == null ||
        _clock().toUtc().difference(reference.toUtc()) > threshold;

    if (!shouldRefresh) return;

    final resolved = _zoomResolver.resolveViewport(
      zoom: _lastViewport.zoom,
      previousLevel: _state.level,
      visibleCorners: _lastViewport.visibleCorners,
      rawBounds: _lastViewport.rawBounds,
    );

    final futures = <Future<void>>[];
    if (!resolved.shouldOmitQuery) {
      futures.add(_fetchMapState(resolved));
    }
    if (_state.infrastructureEnabled) {
      futures.add(_syncInfrastructureForViewport(_lastViewport, resolved));
    }
    await Future.wait<void>(futures);
  }

  @override
  void notifyListeners() {
    if (!_disposed) {
      super.notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _basemapTimeoutTimer?.cancel();
    _basemapTimeoutTimer = null;
    _viewportNotifier.dispose();
    mapStateRepository.cancelPending();
    infrastructureRepository.cancelPending();
    super.dispose();
  }

  Future<AdminBoundariesLoadResult> _ensureEstadosLoaded() {
    final existing = _estadosLoadFuture;
    if (existing != null) return existing;

    final future = adminBoundariesRepository.loadEstados().then((result) {
      if (result.hasError || !result.isUsable) {
        _venezuelaValidator = VenezuelaGeoValidator(
          stateBoundaries: const [],
          coastMarginKm: config.venezuelaCoastMarginKm,
        );
        if (!_disposed) {
          _updateState(
            _state.copyWith(
              adminAssetsError:
                  result.errorMessage ??
                  'No se pudieron cargar los límites administrativos locales.',
            ),
          );
        }
      } else {
        _estadosBoundaries = List<AdminBoundaryFeature>.unmodifiable(
          result.collection.features,
        );
        _venezuelaValidator = VenezuelaGeoValidator(
          stateBoundaries: _estadosBoundaries,
          coastMarginKm: config.venezuelaCoastMarginKm,
        );
        if (!_disposed &&
            _state.level == MapLevel.estado &&
            _state.adminBoundaries == null) {
          _updateState(_state.copyWith(adminBoundaries: result.collection));
        }
      }
      return result;
    });

    _estadosLoadFuture = future;
    return future;
  }

  Future<void> _requestInitialLocationIfAllowed(
    Future<AdminBoundariesLoadResult> estadosFuture,
  ) async {
    if (_disposed || _isPaused || _userInteracted) return;

    final outcome = await locationService.requestInitialLocation();
    await estadosFuture;

    if (_disposed || _isPaused || _userInteracted) return;
    _applyLocationOutcome(outcome, emitNationalFallback: true);
  }

  void _applyLocationOutcome(
    LocationOutcome outcome, {
    required bool emitNationalFallback,
  }) {
    if (outcome.isSuccess && outcome.point != null) {
      final point = outcome.point!;
      final check = _venezuelaValidator.check(point);

      switch (check) {
        case VenezuelaCheckResult.inside:
          final targetZoom = outcome.isApproximate
              ? userLocationZoneZoom
              : userLocationFocusZoom;
          final command = _nextCameraCommand(
            target: point,
            zoom: targetZoom,
            reason: 'user_location',
          );
          _updateState(
            _state.copyWith(
              userLocation: point,
              userLocationIsApproximate: outcome.isApproximate,
              clearLocationNotice: true,
              cameraCommand: command,
            ),
          );
          return;

        case VenezuelaCheckResult.outside:
          final command = emitNationalFallback
              ? _nextCameraCommand(
                  target: venezuelaNationalCenter,
                  zoom: venezuelaNationalZoom,
                  reason: 'national_fallback',
                )
              : null;
          _updateState(
            _state.copyWith(
              clearUserLocation: true,
              userLocationIsApproximate: false,
              locationNotice: const LocationNotice(
                kind: LocationNoticeKind.outsideVenezuela,
                message:
                    'Tu ubicación está fuera de Venezuela. Mostrando vista nacional.',
              ),
              cameraCommand: command,
            ),
          );
          return;

        case VenezuelaCheckResult.unavailable:
          final command = emitNationalFallback
              ? _nextCameraCommand(
                  target: venezuelaNationalCenter,
                  zoom: venezuelaNationalZoom,
                  reason: 'national_fallback',
                )
              : null;
          _updateState(
            _state.copyWith(
              clearUserLocation: true,
              userLocationIsApproximate: false,
              locationNotice: const LocationNotice(
                kind: LocationNoticeKind.boundariesUnavailable,
                message:
                    'No fue posible validar tu ubicación localmente. Mostrando vista nacional.',
              ),
              cameraCommand: command,
            ),
          );
          return;
      }
    }

    final notice = switch (outcome.status) {
      LocationOutcomeStatus.serviceDisabled => const LocationNotice(
        kind: LocationNoticeKind.serviceDisabled,
        message: 'El servicio de ubicación (GPS) está desactivado.',
        actionLabel: 'Ajustes de ubicación',
        canOpenLocationSettings: true,
      ),
      LocationOutcomeStatus.permissionDeniedForever => const LocationNotice(
        kind: LocationNoticeKind.permissionDeniedForever,
        message:
            'El permiso de ubicación está denegado permanentemente. Habilítalo en Ajustes de la aplicación.',
        actionLabel: 'Ajustes de la app',
        canOpenAppSettings: true,
      ),
      LocationOutcomeStatus.permissionDenied => const LocationNotice(
        kind: LocationNoticeKind.permissionDenied,
        message:
            'Permiso de ubicación no concedido. Puedes explorar el mapa manualmente.',
      ),
      LocationOutcomeStatus.timeout => const LocationNotice(
        kind: LocationNoticeKind.timeout,
        message:
            'La lectura GPS tardó demasiado. Intenta nuevamente o navega el mapa.',
      ),
      LocationOutcomeStatus.sensorError ||
      LocationOutcomeStatus.success => const LocationNotice(
        kind: LocationNoticeKind.sensorError,
        message: 'No se pudo obtener tu ubicación actual.',
      ),
    };

    final command = emitNationalFallback
        ? _nextCameraCommand(
            target: venezuelaNationalCenter,
            zoom: venezuelaNationalZoom,
            reason: 'national_fallback',
          )
        : null;

    _updateState(
      _state.copyWith(
        clearUserLocation: true,
        userLocationIsApproximate: false,
        locationNotice: notice,
        cameraCommand: command,
      ),
    );
  }

  Future<void> _handleDebouncedCameraIdle(
    CameraViewportSnapshot viewport,
  ) async {
    if (_disposed || _isPaused) return;

    final resolved = _zoomResolver.resolveViewport(
      zoom: viewport.zoom,
      previousLevel: _state.level,
      visibleCorners: viewport.visibleCorners,
      rawBounds: viewport.rawBounds,
    );

    _activeEffectiveLevel = resolved.effectiveLevel;
    _updateState(
      _state.copyWith(
        level: resolved.effectiveLevel,
        requestedLevel: resolved.requestedLevel,
        wasDegraded: resolved.wasDegraded,
      ),
    );

    final futures = <Future<void>>[];
    if (!resolved.shouldOmitQuery) {
      futures.add(_fetchMapState(resolved));
    }
    if (_state.infrastructureEnabled) {
      futures.add(_syncInfrastructureForViewport(viewport, resolved));
    }

    await Future.wait<void>(futures);
  }

  Future<void> _fetchMapState(ResolvedViewportQuery resolved) async {
    if (_disposed || _isPaused) return;

    final token = ++_mapRequestToken;
    _activeEffectiveLevel = resolved.effectiveLevel;
    _updateState(_state.copyWith(isLoadingMap: true));

    final result = await mapStateRepository.fetchState(
      level: resolved.effectiveLevel,
      formattedBbox: resolved.omitBboxInRequest ? null : resolved.formattedBbox,
    );

    if (_disposed || _isPaused || token != _mapRequestToken) return;

    switch (result) {
      case MapStateStaleResult():
        return;

      case MapStateFetchResult():
        await _applyMapStateFetchResult(result, token: token);
    }
  }

  Future<void> _applyMapStateFetchResult(
    MapStateFetchResult result, {
    required int token,
  }) async {
    if (result.requestedLevel != _activeEffectiveLevel) return;

    final payload = result.payload;
    if (result.hasData && payload != null) {
      // RF-14.4: 304 Not Modified con el mismo nivel/clave ya renderizado
      // conserva geometrías en memoria sin reprocesar.
      if (result.notModified &&
          _lastRenderedCacheKey == result.cacheKey &&
          _state.hasRenderedData) {
        _updateState(
          _state.copyWith(
            freshness: result.freshness,
            isLoadingMap: false,
            isEmptyInitialOffline: false,
            isFallbackLayer: result.isFallbackLayer,
            isStaleOver12h: result.isStaleOver12h,
            clearMapError: true,
          ),
        );
        return;
      }

      if (payload.level.isAdministrative) {
        final boundariesResult = await adminBoundariesRepository.loadLevel(
          payload.level,
        );
        if (_disposed || _isPaused || token != _mapRequestToken) return;

        if (boundariesResult.hasError || !boundariesResult.isUsable) {
          _lastRenderedCacheKey = null;
          _updateState(
            _state.copyWith(
              adminAssetsError:
                  boundariesResult.errorMessage ??
                  'No se pudieron cargar los límites administrativos locales.',
              clearAdminBoundaries: true,
              joinedAdminFeatures: const [],
              h3Res7Items: const [],
              h3Res8Items: const [],
              h3Polygons: const {},
              freshness: result.freshness,
              isLoadingMap: false,
              isEmptyInitialOffline: false,
              isFallbackLayer: result.isFallbackLayer,
              isStaleOver12h: result.isStaleOver12h,
              mapError: result.isOffline ? result.errorMessage : null,
              clearMapError: !result.isOffline,
            ),
          );
          return;
        }

        final joined = adminBoundariesRepository.joinWithMapState(
          boundariesResult.collection,
          payload,
        );
        _lastRenderedCacheKey = result.cacheKey;
        _updateState(
          _state.copyWith(
            adminBoundaries: boundariesResult.collection,
            joinedAdminFeatures: joined.features,
            h3Res7Items: const [],
            h3Res8Items: const [],
            h3Polygons: const {},
            clearAdminAssetsError: true,
            freshness: result.freshness,
            isLoadingMap: false,
            isEmptyInitialOffline: false,
            isFallbackLayer: result.isFallbackLayer,
            isStaleOver12h: result.isStaleOver12h,
            mapError: result.isOffline ? result.errorMessage : null,
            clearMapError: !result.isOffline,
          ),
        );
        return;
      }

      if (payload.level == MapLevel.h3Res7) {
        final filteredItems = payload.aggregatedItems
            .where((item) => item.estado != CellStatus.sinDatos)
            .toList(growable: false);
        final boundaries = await h3BoundaryService.buildBoundaries(
          filteredItems.map((item) => item.id),
        );
        if (_disposed || _isPaused || token != _mapRequestToken) return;

        final validItems = filteredItems
            .where((item) => boundaries.containsKey(item.id))
            .toList(growable: false);
        _lastRenderedCacheKey = result.cacheKey;
        _updateState(
          _state.copyWith(
            joinedAdminFeatures: const [],
            h3Res7Items: validItems,
            h3Res8Items: const [],
            h3Polygons: boundaries,
            freshness: result.freshness,
            isLoadingMap: false,
            isEmptyInitialOffline: false,
            isFallbackLayer: false,
            isStaleOver12h: result.isStaleOver12h,
            mapError: result.isOffline ? result.errorMessage : null,
            clearMapError: !result.isOffline,
          ),
        );
        return;
      }

      if (payload.level == MapLevel.h3Res8) {
        final filteredItems = payload.h3Res8Items
            .where((item) => item.estado != CellStatus.sinDatos)
            .toList(growable: false);
        final boundaries = await h3BoundaryService.buildBoundaries(
          filteredItems.map((item) => item.id),
        );
        if (_disposed || _isPaused || token != _mapRequestToken) return;

        final validItems = filteredItems
            .where((item) => boundaries.containsKey(item.id))
            .toList(growable: false);
        _lastRenderedCacheKey = result.cacheKey;
        _updateState(
          _state.copyWith(
            joinedAdminFeatures: const [],
            h3Res7Items: const [],
            h3Res8Items: validItems,
            h3Polygons: boundaries,
            freshness: result.freshness,
            isLoadingMap: false,
            isEmptyInitialOffline: false,
            isFallbackLayer: false,
            isStaleOver12h: result.isStaleOver12h,
            mapError: result.isOffline ? result.errorMessage : null,
            clearMapError: !result.isOffline,
          ),
        );
        return;
      }
    }

    // Sin payload nuevo (error/offline sin entrada LRU para este nivel):
    // preservar datos visibles previos y activar indicador offline (obs. QA #4).
    final preservedFreshness = _state.hasRenderedData
        ? MapFreshnessInfo(
            isOffline: result.isOffline,
            savedAt: _state.freshness.savedAt,
            lastVerifiedAt: _state.freshness.lastVerifiedAt,
            maxAgeSeconds: _state.freshness.maxAgeSeconds,
            serverGeneratedAt: _state.freshness.serverGeneratedAt,
          )
        : result.freshness;

    final isStaleOver12h = preservedFreshness.isStaleOver(
      _clock().toUtc(),
      config.offlineStaleWarningThreshold,
    );

    _updateState(
      _state.copyWith(
        freshness: preservedFreshness,
        isLoadingMap: false,
        isEmptyInitialOffline: !_state.hasRenderedData && result.isOffline,
        isStaleOver12h: isStaleOver12h,
        mapError: result.errorMessage,
      ),
    );
  }

  Future<void> _syncInfrastructureForViewport(
    CameraViewportSnapshot viewport,
    ResolvedViewportQuery resolved,
  ) async {
    if (_disposed || _isPaused || !_state.infrastructureEnabled) return;

    final eligible = _zoomResolver.isInfrastructureEligible(
      toggleEnabled: _state.infrastructureEnabled,
      zoom: viewport.zoom,
      quantizedBounds: resolved.quantizedBbox,
      maxAreaInfrastructure: config.maxAreaInfrastructure,
    );

    if (!eligible || resolved.quantizedBbox == null) {
      infrastructureRepository.cancelPending();
      _infraRequestToken++;
      final nextSelection = _stripInfrastructureFromSelection(_state.selection);
      _updateState(
        _state.copyWith(
          infrastructureOutOfRange: true,
          infrastructureItems: const [],
          isLoadingInfrastructure: false,
          clearInfrastructureError: true,
          selection: nextSelection,
          clearSelection: nextSelection == null && _state.selection != null,
        ),
      );
      return;
    }

    final formattedBbox = _zoomResolver.formatBbox(resolved.quantizedBbox!);
    final token = ++_infraRequestToken;
    _updateState(
      _state.copyWith(
        infrastructureOutOfRange: false,
        isLoadingInfrastructure: true,
        clearInfrastructureError: true,
      ),
    );

    final result = await infrastructureRepository.fetchInfrastructure(
      formattedBbox: formattedBbox,
    );

    if (_disposed ||
        _isPaused ||
        !_state.infrastructureEnabled ||
        token != _infraRequestToken) {
      return;
    }

    switch (result) {
      case InfrastructureStaleResult():
        return;

      case InfrastructureFetchResult():
        if (result.hasData && result.payload != null) {
          _updateState(
            _state.copyWith(
              infrastructureItems: result.payload!.items,
              isLoadingInfrastructure: false,
              infrastructureOutOfRange: false,
              infrastructureError: result.isError
                  ? (result.errorMessage ??
                        'Mostrando infraestructura guardada.')
                  : null,
              clearInfrastructureError: !result.isError,
            ),
          );
        } else {
          _updateState(
            _state.copyWith(
              infrastructureItems: const [],
              isLoadingInfrastructure: false,
              infrastructureOutOfRange: false,
              infrastructureError:
                  result.errorMessage ??
                  'No se pudo cargar la capa de infraestructura eléctrica.',
            ),
          );
        }
    }
  }

  void _startBasemapTimeoutTimer() {
    _basemapTimeoutTimer?.cancel();
    _basemapTimeoutTimer = _timerFactory(config.basemapStyleTimeout, () {
      _basemapTimeoutTimer = null;
      if (_disposed || _isPaused) return;
      _updateState(
        _state.copyWith(
          basemapTimedOut: true,
          basemapError:
              'El mapa base tardó demasiado en cargar. Las capas eléctricas siguen operativas.',
        ),
      );
    });
  }

  CameraCommand _nextCameraCommand({
    required GeoPoint target,
    required double zoom,
    bool animate = true,
    String? reason,
  }) {
    _cameraCommandCounter++;
    return CameraCommand(
      id: _cameraCommandCounter,
      target: target,
      zoom: zoom,
      animate: animate,
      reason: reason,
    );
  }

  void _emitCameraCommand({
    required GeoPoint target,
    required double zoom,
    bool animate = true,
    String? reason,
  }) {
    final command = _nextCameraCommand(
      target: target,
      zoom: zoom,
      animate: animate,
      reason: reason,
    );
    _updateState(_state.copyWith(cameraCommand: command));
  }

  MapSelection? _stripInfrastructureFromSelection(MapSelection? current) {
    if (current == null) return null;
    if (current is InfrastructureSelection) return null;
    if (current.secondaryInfrastructure != null) {
      return current.copyWithSecondaryInfrastructure(null);
    }
    return current;
  }

  GeoPoint? _polygonCenter(List<GeoPoint>? ring) {
    if (ring == null || ring.isEmpty) return null;
    var sumLat = 0.0;
    var sumLng = 0.0;
    var count = 0;
    final limit = ring.length > 1 && ring.first == ring.last
        ? ring.length - 1
        : ring.length;
    for (var i = 0; i < limit; i++) {
      sumLat += ring[i].lat;
      sumLng += ring[i].lng;
      count++;
    }
    if (count == 0) return null;
    return GeoPoint(lat: sumLat / count, lng: sumLng / count);
  }

  void _updateState(MapUiState next) {
    _state = next;
    notifyListeners();
  }
}
