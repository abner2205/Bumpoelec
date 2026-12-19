import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/location/location_service.dart';
import 'package:bumpoelec_mobile/core/network/map_http_client.dart';
import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/data/admin_boundaries_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/infrastructure_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/map_state_repository.dart';
import 'package:bumpoelec_mobile/features/map/domain/h3_boundary_service.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_screen.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_view_model.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_canvas_adapter.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BumpoelecApp());
}

/// Raíz de la aplicación móvil Bumpoelec.
///
/// Ensambla configuración, caché LRU, cliente HTTP, servicio GPS puntual,
/// repositorios geoespaciales, [MapViewModel] y temas claro/oscuro WCAG AA.
class BumpoelecApp extends StatefulWidget {
  const BumpoelecApp({
    super.key,
    this.config,
    this.viewModel,
    this.mapCanvasBuilder,
    this.mapCanvasDelegateFactory,
    this.onReportRequested,
    this.initializeOnMount = true,
    this.clock,
  });

  final AppConfig? config;
  final MapViewModel? viewModel;
  final MapCanvasBuilder? mapCanvasBuilder;
  final MapCanvasDelegateFactory? mapCanvasDelegateFactory;
  final OnReportRequested? onReportRequested;
  final bool initializeOnMount;
  final DateTime Function()? clock;

  @override
  State<BumpoelecApp> createState() => _BumpoelecAppState();
}

class _BumpoelecAppState extends State<BumpoelecApp> {
  late final AppConfig _config;
  late final MapViewModel _viewModel;
  late final bool _ownsViewModel;
  MapHttpClient? _ownedHttpClient;

  @override
  void initState() {
    super.initState();
    _config = widget.config ?? AppConfig.fromEnvironment();
    final externalViewModel = widget.viewModel;
    if (externalViewModel != null) {
      _viewModel = externalViewModel;
      _ownsViewModel = false;
    } else {
      final httpClient = MapHttpClient(timeout: _config.httpTimeout);
      _ownedHttpClient = httpClient;

      final cache = LocalMapCache(
        store: PathProviderFileStore(),
        maxEntries: _config.localCacheMaxEntries,
        maxTotalBytes: _config.localCacheMaxBytes,
      );

      final adminBoundariesRepo = AdminBoundariesRepository();
      final mapStateRepo = MapStateRepository(
        config: _config,
        httpClient: httpClient,
        cache: cache,
      );
      final infrastructureRepo = InfrastructureRepository(
        config: _config,
        httpClient: httpClient,
        cache: cache,
      );
      final h3Service = H3FlutterBoundaryService();
      final locationService = DefaultLocationService(timeout: _config.gpsTimeout);
      final initialBrightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;

      _viewModel = MapViewModel(
        config: _config,
        adminBoundariesRepository: adminBoundariesRepo,
        mapStateRepository: mapStateRepo,
        infrastructureRepository: infrastructureRepo,
        h3BoundaryService: h3Service,
        locationService: locationService,
        initialBrightness: initialBrightness,
      );
      _ownsViewModel = true;
    }
  }

  @override
  void dispose() {
    if (_ownsViewModel) {
      _viewModel.dispose();
    }
    _ownedHttpClient?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Bumpoelec',
      debugShowCheckedModeBanner: false,
      theme: BumpoelecTheme.light(),
      darkTheme: BumpoelecTheme.dark(),
      themeMode: ThemeMode.system,
      home: MapScreen(
        viewModel: _viewModel,
        mapCanvasBuilder: widget.mapCanvasBuilder,
        mapCanvasDelegateFactory: widget.mapCanvasDelegateFactory,
        onReportRequested: widget.onReportRequested,
        initializeOnMount: widget.initializeOnMount,
        clock: widget.clock,
      ),
    );
  }
}
