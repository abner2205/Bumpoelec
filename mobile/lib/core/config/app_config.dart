import 'dart:ui';

/// Configuración inmutable del cliente móvil Bumpoelec.
///
/// Centraliza parámetros de compilación (`--dart-define`) y umbrales
/// operacionales para consultas de mapa, caché LRU, GPS y capa vectorial.
class AppConfig {
  /// Crea una configuración con valores por defecto validados.
  const AppConfig({
    this.apiBaseUrl = defaultApiBaseUrl,
    this.basemapPmtilesUrl = defaultBasemapPmtilesUrl,
    this.basemapStyleLightUrl = defaultBasemapStyleLightUrl,
    this.basemapStyleDarkUrl = defaultBasemapStyleDarkUrl,
    this.maxAreaH3Res8 = defaultMaxAreaH3Res8,
    this.maxAreaH3Res7 = defaultMaxAreaH3Res7,
    this.maxAreaInfrastructure = defaultMaxAreaInfrastructure,
    int mapDebounceMs = defaultMapDebounceMs,
    this.httpTimeout = defaultHttpTimeout,
    this.basemapStyleTimeout = defaultBasemapStyleTimeout,
    this.gpsTimeout = defaultGpsTimeout,
    this.manualRefreshCooldown = defaultManualRefreshCooldown,
    this.resumeStaleThreshold = defaultResumeStaleThreshold,
    this.offlineStaleWarningThreshold = defaultOfflineStaleWarningThreshold,
    this.tileCacheMaxBytes = defaultTileCacheMaxBytes,
    this.localCacheMaxEntries = defaultLocalCacheMaxEntries,
    this.localCacheMaxBytes = defaultLocalCacheMaxBytes,
    this.adminAssetsMaxBytes = defaultAdminAssetsMaxBytes,
    this.venezuelaCoastMarginKm = defaultVenezuelaCoastMarginKm,
  }) : mapDebounceMs = mapDebounceMs < minMapDebounceMs
           ? minMapDebounceMs
           : (mapDebounceMs > maxMapDebounceMs
                 ? maxMapDebounceMs
                 : mapDebounceMs);

  /// Construye la configuración desde variables `--dart-define`.
  factory AppConfig.fromEnvironment() {
    const apiBaseUrl = String.fromEnvironment(
      'API_BASE_URL',
      defaultValue: defaultApiBaseUrl,
    );
    const basemapPmtilesUrl = String.fromEnvironment(
      'BASEMAP_PMTILES_URL',
      defaultValue: defaultBasemapPmtilesUrl,
    );
    const basemapStyleLightUrl = String.fromEnvironment(
      'BASEMAP_STYLE_LIGHT_URL',
      defaultValue: defaultBasemapStyleLightUrl,
    );
    const basemapStyleDarkUrl = String.fromEnvironment(
      'BASEMAP_STYLE_DARK_URL',
      defaultValue: defaultBasemapStyleDarkUrl,
    );
    const debounceMs = int.fromEnvironment(
      'MAP_DEBOUNCE_MS',
      defaultValue: defaultMapDebounceMs,
    );

    return AppConfig(
      apiBaseUrl: apiBaseUrl.trim().isEmpty ? defaultApiBaseUrl : apiBaseUrl,
      basemapPmtilesUrl: basemapPmtilesUrl,
      basemapStyleLightUrl: basemapStyleLightUrl.trim().isEmpty
          ? defaultBasemapStyleLightUrl
          : basemapStyleLightUrl,
      basemapStyleDarkUrl: basemapStyleDarkUrl.trim().isEmpty
          ? defaultBasemapStyleDarkUrl
          : basemapStyleDarkUrl,
      mapDebounceMs: debounceMs,
    );
  }

  static const String defaultApiBaseUrl = 'http://localhost:8080';
  static const String defaultBasemapPmtilesUrl = '';
  static const String defaultBasemapStyleLightUrl =
      'https://tiles.openfreemap.org/styles/positron';
  static const String defaultBasemapStyleDarkUrl =
      'https://tiles.openfreemap.org/styles/dark';

  static const double defaultMaxAreaH3Res8 = 0.5;
  static const double defaultMaxAreaH3Res7 = 12.0;
  static const double defaultMaxAreaInfrastructure = 4.0;

  static const int minMapDebounceMs = 300;
  static const int maxMapDebounceMs = 600;
  static const int defaultMapDebounceMs = 450;

  static const Duration defaultHttpTimeout = Duration(seconds: 10);
  static const Duration defaultBasemapStyleTimeout = Duration(seconds: 12);
  static const Duration defaultGpsTimeout = Duration(seconds: 8);
  static const Duration defaultManualRefreshCooldown = Duration(seconds: 2);
  static const Duration defaultResumeStaleThreshold = Duration(seconds: 60);
  static const Duration defaultOfflineStaleWarningThreshold = Duration(
    hours: 12,
  );

  static const int defaultTileCacheMaxBytes = 50 * 1024 * 1024;
  static const int defaultLocalCacheMaxEntries = 20;
  static const int defaultLocalCacheMaxBytes = 5 * 1024 * 1024;
  static const int defaultAdminAssetsMaxBytes = 2621440;
  static const double defaultVenezuelaCoastMarginKm = 15.0;

  final String apiBaseUrl;
  final String basemapPmtilesUrl;
  final String basemapStyleLightUrl;
  final String basemapStyleDarkUrl;

  final double maxAreaH3Res8;
  final double maxAreaH3Res7;
  final double maxAreaInfrastructure;

  final int mapDebounceMs;

  final Duration httpTimeout;
  final Duration basemapStyleTimeout;
  final Duration gpsTimeout;
  final Duration manualRefreshCooldown;
  final Duration resumeStaleThreshold;
  final Duration offlineStaleWarningThreshold;

  final int tileCacheMaxBytes;
  final int localCacheMaxEntries;
  final int localCacheMaxBytes;
  final int adminAssetsMaxBytes;
  final double venezuelaCoastMarginKm;

  Duration get mapDebounceDuration => Duration(milliseconds: mapDebounceMs);

  /// Indica si se configuró una fuente vectorial `.pmtiles` alternativa.
  bool get usesPmtiles => basemapPmtilesUrl.trim().isNotEmpty;

  /// Retorna la URL de fuente vectorial normalizada con esquema `pmtiles://`,
  /// o cadena vacía si se usa OpenFreeMap por defecto.
  String get pmtilesSourceUrl {
    final trimmed = basemapPmtilesUrl.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    return trimmed.startsWith('pmtiles://') ? trimmed : 'pmtiles://$trimmed';
  }

  /// Devuelve la URL de estilo base correspondiente al [brightness] activo.
  String activeBasemapStyleUrl(Brightness brightness) {
    return brightness == Brightness.dark
        ? basemapStyleDarkUrl
        : basemapStyleLightUrl;
  }
}
