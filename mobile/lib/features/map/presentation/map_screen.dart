import 'dart:async';
import 'dart:math' as math;

import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_view_model.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_attribution_bar.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_canvas_adapter.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_controls_overlay.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_detail_bottom_sheet.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_legend_widget.dart';
import 'package:material_ui/material_ui.dart';

/// Callback desacoplado de extensión para iniciar el flujo de reporte (Spec 003).
typedef OnReportRequested = void Function(MapSelection selection);

/// Pantalla principal del mapa vectorial eléctrico de Bumpoelec.
///
/// Coordina [MapViewModel], [MapCanvasAdapter], controles flotantes, leyenda
/// accesible, *bottom sheet* único de inspección, barra de atribución siempre
/// visible y eventos del ciclo de vida / brillo del sistema operativo.
class MapScreen extends StatefulWidget {
  const MapScreen({
    super.key,
    required this.viewModel,
    this.mapCanvasBuilder,
    this.mapCanvasDelegateFactory,
    this.onReportRequested,
    this.initializeOnMount = true,
    this.ownsViewModel = false,
    this.clock,
  });

  final MapViewModel viewModel;
  final MapCanvasBuilder? mapCanvasBuilder;
  final MapCanvasDelegateFactory? mapCanvasDelegateFactory;
  final OnReportRequested? onReportRequested;
  final bool initializeOnMount;
  final bool ownsViewModel;
  final DateTime Function()? clock;

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.initializeOnMount) {
      unawaited(widget.viewModel.initialize());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        widget.viewModel.onLifecyclePaused();
      case AppLifecycleState.resumed:
        unawaited(widget.viewModel.onLifecycleResumed());
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  @override
  void didChangePlatformBrightness() {
    final brightness =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;
    widget.viewModel.setBrightness(brightness);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (widget.ownsViewModel) {
      widget.viewModel.dispose();
    }
    super.dispose();
  }

  void _handleReportRequested(MapSelection selection) {
    final callback = widget.onReportRequested;
    if (callback != null) {
      callback(selection);
      return;
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text(
            'El formulario de reportes estará disponible en la siguiente versión.',
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.viewModel,
      builder: (context, _) {
        final state = widget.viewModel.state;
        final selection = state.selection;

        return Scaffold(
          body: Column(
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final isWide = constraints.maxWidth >= 660;
                    final isCompactHeight = constraints.maxHeight < 520;
                    final sheetMaxHeight = isCompactHeight
                        ? math.min(constraints.maxHeight * 0.52, 240.0)
                        : math.min(constraints.maxHeight * 0.46, 360.0);
                    final legendMaxWidth = isWide
                        ? math.min(constraints.maxWidth * 0.42, 320.0)
                        : math.max(180.0, constraints.maxWidth - 24.0);

                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        MapCanvasAdapter(
                          viewModel: widget.viewModel,
                          canvasBuilder: widget.mapCanvasBuilder,
                          delegateFactory: widget.mapCanvasDelegateFactory,
                        ),
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: SafeArea(
                            bottom: false,
                            minimum: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                            child: MapControlsOverlay(
                              state: state,
                              config: widget.viewModel.config,
                              isCompactLayout: isCompactHeight,
                              clock: widget.clock,
                              onToggleInfrastructure: () {
                                unawaited(
                                  widget.viewModel.toggleInfrastructure(),
                                );
                              },
                              onRequestMyLocation: () {
                                unawaited(widget.viewModel.requestMyLocation());
                              },
                              onManualRefresh: () {
                                unawaited(widget.viewModel.manualRefresh());
                              },
                              onRetryBasemap: widget.viewModel.retryBasemap,
                              onOpenLocationSettings: () {
                                unawaited(
                                  widget.viewModel.openLocationSettings(),
                                );
                              },
                              onOpenAppSettings: () {
                                unawaited(widget.viewModel.openAppSettings());
                              },
                              onDismissLocationNotice:
                                  widget.viewModel.clearLocationNotice,
                            ),
                          ),
                        ),
                        if (isWide || selection == null)
                          Positioned(
                            left: 12,
                            bottom: 8,
                            child: SafeArea(
                              top: false,
                              bottom: false,
                              child: MapLegendWidget(
                                compact: isCompactHeight,
                                initiallyExpanded: true,
                                maxWidth: legendMaxWidth,
                              ),
                            ),
                          ),
                        if (selection != null)
                          Align(
                            alignment: isWide
                                ? Alignment.bottomRight
                                : Alignment.bottomCenter,
                            child: Padding(
                              padding: isWide
                                  ? const EdgeInsets.only(right: 12)
                                  : EdgeInsets.zero,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: isWide
                                    ? CrossAxisAlignment.end
                                    : CrossAxisAlignment.stretch,
                                children: [
                                  if (!isWide && !isCompactHeight)
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          12,
                                          0,
                                          12,
                                          8,
                                        ),
                                        child: MapLegendWidget(
                                          compact: true,
                                          initiallyExpanded: false,
                                          maxWidth: legendMaxWidth,
                                        ),
                                      ),
                                    ),
                                  MapDetailBottomSheet(
                                    selection: selection,
                                    canReportDirectly: state.canReportDirectly,
                                    reportActionHint: state.reportActionHint,
                                    onClose: widget.viewModel.clearSelection,
                                    onReport: () =>
                                        _handleReportRequested(selection),
                                    onZoomToReport:
                                        widget.viewModel.zoomToReportSelection,
                                    maxHeight: sheetMaxHeight,
                                    maxWidth: isWide
                                        ? math.min(
                                            constraints.maxWidth * 0.52,
                                            440.0,
                                          )
                                        : constraints.maxWidth,
                                    clock: widget.clock,
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
              MapAttributionBar(
                usesPmtiles: widget.viewModel.config.usesPmtiles,
                infrastructureEnabled: state.infrastructureEnabled,
              ),
            ],
          ),
        );
      },
    );
  }
}
