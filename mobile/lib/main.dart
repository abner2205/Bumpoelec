import 'package:bumpoelec_mobile/core/cache/local_map_cache.dart';
import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/device/device_id_service.dart';
import 'package:bumpoelec_mobile/core/location/location_service.dart';
import 'package:bumpoelec_mobile/core/network/connectivity_monitor.dart';
import 'package:bumpoelec_mobile/core/network/map_http_client.dart';
import 'package:bumpoelec_mobile/core/network/report_http_client.dart';
import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/data/admin_boundaries_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/infrastructure_repository.dart';
import 'package:bumpoelec_mobile/features/map/data/map_state_repository.dart';
import 'package:bumpoelec_mobile/features/map/domain/h3_boundary_service.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_screen.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_view_model.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_canvas_adapter.dart';
import 'package:bumpoelec_mobile/features/reports/data/offline_report_queue_store.dart';
import 'package:bumpoelec_mobile/features/reports/data/report_repository.dart';
import 'package:bumpoelec_mobile/features/reports/domain/h3_cell_indexer.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/offline_queue_view_model.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/report_form_view_model.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BumpoelecApp());
}

/// Raíz de la aplicación móvil Bumpoelec.
///
/// Ensambla configuración, caché LRU, clientes HTTP, servicio GPS puntual,
/// repositorios geoespaciales, subsistema de reportes y cola offline,
/// ViewModels y temas claro/oscuro WCAG AA.
class BumpoelecApp extends StatefulWidget {
  const BumpoelecApp({
    super.key,
    this.config,
    this.viewModel,
    this.reportFormViewModel,
    this.offlineQueueViewModel,
    this.mapCanvasBuilder,
    this.mapCanvasDelegateFactory,
    this.onReportRequested,
    this.initializeOnMount = true,
    this.clock,
  });

  final AppConfig? config;
  final MapViewModel? viewModel;
  final ReportFormViewModel? reportFormViewModel;
  final OfflineQueueViewModel? offlineQueueViewModel;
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

  ReportFormViewModel? _reportFormViewModel;
  OfflineQueueViewModel? _offlineQueueViewModel;
  bool _ownsReportFormViewModel = false;
  bool _ownsOfflineQueueViewModel = false;

  MapHttpClient? _ownedHttpClient;
  ReportHttpClient? _ownedReportHttpClient;
  ConnectivityMonitor? _ownedConnectivityMonitor;

  @override
  void initState() {
    super.initState();
    _config = widget.config ?? AppConfig.fromEnvironment();
    final externalViewModel = widget.viewModel;
    final externalFormViewModel = widget.reportFormViewModel;
    final externalQueueViewModel = widget.offlineQueueViewModel;

    if (externalViewModel != null) {
      _viewModel = externalViewModel;
      _ownsViewModel = false;
      _reportFormViewModel = externalFormViewModel;
      _offlineQueueViewModel = externalQueueViewModel;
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
      final locationService = DefaultLocationService(
        timeout: _config.gpsTimeout,
      );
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

      if (externalFormViewModel != null && externalQueueViewModel != null) {
        _reportFormViewModel = externalFormViewModel;
        _offlineQueueViewModel = externalQueueViewModel;
      } else {
        final deviceIdService = DeviceIdService();
        final connectivityMonitor = PlusConnectivityMonitor();
        _ownedConnectivityMonitor = connectivityMonitor;
        final reportHttpClient = ReportHttpClient(
          baseUrl: _config.apiBaseUrl,
          timeout: _config.httpTimeout,
        );
        _ownedReportHttpClient = reportHttpClient;
        final h3CellIndexer = H3FlutterCellIndexer();
        final queueStore = OfflineReportQueueStore(
          store: PathProviderFileStore(
            fileName: OfflineReportQueueStore.defaultFileName,
          ),
        );

        final reportRepository = ReportRepository(
          deviceIdService: deviceIdService,
          httpClient: reportHttpClient,
          queueStore: queueStore,
          h3CellIndexer: h3CellIndexer,
          clock: widget.clock,
          onMapRefreshNeeded: () => _viewModel.refreshAfterReport(),
          onNotice: (message) {
            _offlineQueueViewModel?.pushNotice(message);
          },
        );

        if (externalQueueViewModel != null) {
          _offlineQueueViewModel = externalQueueViewModel;
        } else {
          _offlineQueueViewModel = OfflineQueueViewModel(
            reportRepository: reportRepository,
            connectivityMonitor: connectivityMonitor,
            clock: widget.clock,
          );
          _ownsOfflineQueueViewModel = true;
        }

        if (externalFormViewModel != null) {
          _reportFormViewModel = externalFormViewModel;
        } else {
          _reportFormViewModel = ReportFormViewModel(
            reportRepository: reportRepository,
            locationService: locationService,
            clock: widget.clock,
            onQueueChanged: () {
              _offlineQueueViewModel?.notifyQueueChanged();
            },
          );
          _ownsReportFormViewModel = true;
        }
      }
    }
  }

  @override
  void dispose() {
    if (_ownsReportFormViewModel) {
      _reportFormViewModel?.dispose();
    }
    if (_ownsOfflineQueueViewModel) {
      _offlineQueueViewModel?.dispose();
    }
    if (_ownsViewModel) {
      _viewModel.dispose();
    }
    _ownedReportHttpClient?.dispose();
    _ownedConnectivityMonitor?.dispose();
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
        reportFormViewModel: _reportFormViewModel,
        offlineQueueViewModel: _offlineQueueViewModel,
        mapCanvasBuilder: widget.mapCanvasBuilder,
        mapCanvasDelegateFactory: widget.mapCanvasDelegateFactory,
        onReportRequested: widget.onReportRequested,
        initializeOnMount: widget.initializeOnMount,
        clock: widget.clock,
      ),
    );
  }
}
