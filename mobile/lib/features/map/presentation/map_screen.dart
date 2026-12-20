import 'dart:async';
import 'dart:math' as math;

import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_view_model.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_attribution_bar.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_canvas_adapter.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_controls_overlay.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_detail_bottom_sheet.dart';
import 'package:bumpoelec_mobile/features/map/presentation/widgets/map_legend_widget.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/offline_queue_view_model.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/report_form_view_model.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/widgets/manual_pin_picker_overlay.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/widgets/pending_reports_badge.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/widgets/pending_reports_sheet.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/widgets/report_modal_sheet.dart';
import 'package:material_ui/material_ui.dart';

/// Callback desacoplado de extensión para iniciar el flujo de reporte (Spec 003).
typedef OnReportRequested = void Function(MapSelection selection);

/// Pantalla principal del mapa vectorial eléctrico de Bumpoelec.
///
/// Coordina [MapViewModel], [MapCanvasAdapter], controles flotantes, leyenda
/// accesible, *bottom sheet* único de inspección, barra de atribución siempre
/// visible, flujo de reportes ciudadanos, cola offline y ciclo de vida.
class MapScreen extends StatefulWidget {
  const MapScreen({
    super.key,
    required this.viewModel,
    this.mapCanvasBuilder,
    this.mapCanvasDelegateFactory,
    this.onReportRequested,
    this.reportFormViewModel,
    this.offlineQueueViewModel,
    this.initializeOnMount = true,
    this.ownsViewModel = false,
    this.ownsReportViewModels = false,
    this.clock,
    this.onPickTime,
  });

  final MapViewModel viewModel;
  final MapCanvasBuilder? mapCanvasBuilder;
  final MapCanvasDelegateFactory? mapCanvasDelegateFactory;
  final OnReportRequested? onReportRequested;
  final ReportFormViewModel? reportFormViewModel;
  final OfflineQueueViewModel? offlineQueueViewModel;
  final bool initializeOnMount;
  final bool ownsViewModel;
  final bool ownsReportViewModels;
  final DateTime Function()? clock;
  final Future<TimeOfDay?> Function(
    BuildContext context,
    TimeOfDay initialTime,
  )?
  onPickTime;

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> with WidgetsBindingObserver {
  bool _isReportModalOpen = false;
  bool _openingReportModal = false;
  bool _suppressCloseOnRoutePop = false;
  ModalRoute<void>? _reportModalRoute;

  bool _isPendingSheetOpen = false;
  bool _openingPendingSheet = false;
  ModalRoute<void>? _pendingSheetRoute;

  late Listenable _mergedListenable;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _mergedListenable = _buildMergedListenable();
    _attachListeners(
      mapViewModel: widget.viewModel,
      formViewModel: widget.reportFormViewModel,
      queueViewModel: widget.offlineQueueViewModel,
    );

    if (widget.initializeOnMount) {
      unawaited(widget.viewModel.initialize());
      final queueVm = widget.offlineQueueViewModel;
      if (queueVm != null) {
        unawaited(queueVm.initialize());
      }
    }

    final formVm = widget.reportFormViewModel;
    if (formVm != null &&
        formVm.state.isOpen &&
        !formVm.state.isPickingManualPin) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final current = widget.reportFormViewModel;
        if (current != null &&
            current.state.isOpen &&
            !current.state.isPickingManualPin) {
          _showReportModal(current);
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant MapScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed =
        oldWidget.viewModel != widget.viewModel ||
        oldWidget.reportFormViewModel != widget.reportFormViewModel ||
        oldWidget.offlineQueueViewModel != widget.offlineQueueViewModel;
    if (!changed) return;

    _detachListeners(
      mapViewModel: oldWidget.viewModel,
      formViewModel: oldWidget.reportFormViewModel,
      queueViewModel: oldWidget.offlineQueueViewModel,
    );
    _attachListeners(
      mapViewModel: widget.viewModel,
      formViewModel: widget.reportFormViewModel,
      queueViewModel: widget.offlineQueueViewModel,
    );
    _mergedListenable = _buildMergedListenable();
  }

  Listenable _buildMergedListenable() {
    final listenables = <Listenable>[
      widget.viewModel,
      if (widget.reportFormViewModel != null) widget.reportFormViewModel!,
      if (widget.offlineQueueViewModel != null) widget.offlineQueueViewModel!,
    ];
    return listenables.length == 1
        ? listenables.first
        : Listenable.merge(listenables);
  }

  void _attachListeners({
    required MapViewModel mapViewModel,
    required ReportFormViewModel? formViewModel,
    required OfflineQueueViewModel? queueViewModel,
  }) {
    mapViewModel.viewportListenable.addListener(_onViewportChanged);
    formViewModel?.addListener(_onReportFormChanged);
    queueViewModel?.addListener(_onOfflineQueueChanged);
  }

  void _detachListeners({
    required MapViewModel mapViewModel,
    required ReportFormViewModel? formViewModel,
    required OfflineQueueViewModel? queueViewModel,
  }) {
    mapViewModel.viewportListenable.removeListener(_onViewportChanged);
    formViewModel?.removeListener(_onReportFormChanged);
    queueViewModel?.removeListener(_onOfflineQueueChanged);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        widget.viewModel.onLifecyclePaused();
        widget.reportFormViewModel?.onLifecyclePaused();
        widget.offlineQueueViewModel?.onLifecyclePaused();
      case AppLifecycleState.resumed:
        unawaited(widget.viewModel.onLifecycleResumed());
        final formVm = widget.reportFormViewModel;
        if (formVm != null) {
          unawaited(formVm.onLifecycleResumed());
        }
        final queueVm = widget.offlineQueueViewModel;
        if (queueVm != null) {
          unawaited(queueVm.onLifecycleResumed());
        }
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
    _detachListeners(
      mapViewModel: widget.viewModel,
      formViewModel: widget.reportFormViewModel,
      queueViewModel: widget.offlineQueueViewModel,
    );
    if (widget.ownsReportViewModels) {
      widget.reportFormViewModel?.dispose();
      widget.offlineQueueViewModel?.dispose();
    }
    if (widget.ownsViewModel) {
      widget.viewModel.dispose();
    }
    super.dispose();
  }

  void _onViewportChanged() {
    final formVm = widget.reportFormViewModel;
    if (formVm == null || !formVm.state.isPickingManualPin) return;
    formVm.updateManualPinCenter(widget.viewModel.lastViewport.center);
  }

  void _onReportFormChanged() {
    if (!mounted) return;
    final formVm = widget.reportFormViewModel;
    if (formVm == null) return;
    final state = formVm.state;

    if (state.shouldCloseModal) {
      final feedbackMessage = state.submitFeedback?.message;
      formVm.consumeShouldCloseModal();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _popReportModalIfOpen(suppressClose: true);
        if (feedbackMessage != null && feedbackMessage.isNotEmpty) {
          _showSnackBarImmediate(feedbackMessage);
        }
      });
      return;
    }

    if (state.pendingNotice != null && state.pendingNotice!.isNotEmpty) {
      final notice = state.pendingNotice!;
      formVm.consumePendingNotice();
      _scheduleSnackBar(notice);
    }

    if (state.isOpen &&
        !state.isPickingManualPin &&
        !_isReportModalOpen &&
        !_openingReportModal &&
        !_isPendingSheetOpen &&
        !_openingPendingSheet) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final current = widget.reportFormViewModel?.state;
        if (current != null &&
            current.isOpen &&
            !current.isPickingManualPin &&
            !_isReportModalOpen &&
            !_openingReportModal &&
            !_isPendingSheetOpen &&
            !_openingPendingSheet) {
          _showReportModal(formVm);
        }
      });
    }
  }

  void _onOfflineQueueChanged() {
    if (!mounted) return;
    final queueVm = widget.offlineQueueViewModel;
    if (queueVm == null) return;
    final notice = queueVm.state.lastNotice;
    if (notice != null && notice.isNotEmpty) {
      queueVm.consumeNotice();
      _scheduleSnackBar(notice);
    }
  }

  void _showSnackBarImmediate(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _scheduleSnackBar(String message) {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _showSnackBarImmediate(message);
    });
  }

  bool get _hasAnyModalOpenOrOpening =>
      _isReportModalOpen ||
      _openingReportModal ||
      _isPendingSheetOpen ||
      _openingPendingSheet;

  void _openReportFromFab(ReportFormViewModel formVm) {
    if (_hasAnyModalOpenOrOpening || formVm.state.isPickingManualPin) {
      return;
    }

    formVm.openFromFloatingButton(
      estadosBoundaries: widget.viewModel.estadosBoundaries,
      initialCenter: widget.viewModel.lastViewport.center,
    );
    _showReportModal(formVm);
  }

  void _openReportForSelection(
    MapSelection selection,
    ReportFormViewModel formVm,
  ) {
    if (_hasAnyModalOpenOrOpening || formVm.state.isPickingManualPin) {
      return;
    }

    final ReportLocationSpec? locationSpec = switch (selection) {
      H3Res8Selection(:final item) when item.id.trim().isNotEmpty =>
        ReportLocationSpec.h3Res8(item.id.trim().toLowerCase()),
      AdminTerritorySelection(
        :final level,
        :final parroquiaId,
        :final nombre,
      )
          when level == MapLevel.parroquia &&
              parroquiaId != null &&
              parroquiaId > 0 =>
        ReportLocationSpec.parroquia(
          parroquiaId: parroquiaId,
          parroquiaNombre: nombre,
        ),
      _ => null,
    };

    if (locationSpec == null) {
      return;
    }

    // RF-02.2: cerrar panel de inspección para no dejar datos obsoletos.
    widget.viewModel.clearSelection();

    formVm.openForZone(
      preselectedLocation: locationSpec,
      estadosBoundaries: widget.viewModel.estadosBoundaries,
    );
    _showReportModal(formVm);
  }

  void _showReportModal(ReportFormViewModel formVm) {
    if (!mounted ||
        _hasAnyModalOpenOrOpening ||
        formVm.state.isPickingManualPin) {
      return;
    }

    _openingReportModal = true;
    _isReportModalOpen = true;
    _suppressCloseOnRoutePop = false;

    final routeFuture = showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        _reportModalRoute = ModalRoute.of(sheetContext);
        final mediaSize = MediaQuery.sizeOf(sheetContext);
        return Align(
          alignment: Alignment.bottomCenter,
          child: ReportModalSheet(
            viewModel: formVm,
            clock: widget.clock,
            onPickTime: widget.onPickTime,
            maxHeight: mediaSize.height * 0.9,
            maxWidth: math.min(mediaSize.width, 560.0),
            onStartManualPinPicker: () {
              final existingLocation = formVm.state.draft.location;
              final initialCenter =
                  (existingLocation?.mode == LocationSelectionMode.manualPin &&
                          existingLocation?.point != null)
                      ? existingLocation!.point!
                      : widget.viewModel.lastViewport.center;
              formVm.startManualPinPicker(initialCenter);
              _popReportModalIfOpen(suppressClose: true);
            },
            onClose: () => _popReportModalIfOpen(suppressClose: false),
          ),
        );
      },
    );
    _openingReportModal = false;

    unawaited(
      routeFuture.whenComplete(() {
        final suppressClose = _suppressCloseOnRoutePop;
        _suppressCloseOnRoutePop = false;
        _isReportModalOpen = false;
        _reportModalRoute = null;
        if (!suppressClose && !formVm.state.isPickingManualPin) {
          formVm.closeModal();
        }
      }),
    );
  }

  void _popReportModalIfOpen({required bool suppressClose}) {
    if (!_isReportModalOpen) return;
    _suppressCloseOnRoutePop = suppressClose;
    if (!mounted) return;
    final navigator = Navigator.of(context);
    final route = _reportModalRoute;
    if (route != null && route.isActive) {
      if (route.isCurrent) {
        navigator.pop();
      } else {
        navigator.removeRoute(route);
      }
    } else if (navigator.canPop()) {
      navigator.pop();
    }
  }

  Future<void> _openPendingReportsSheet(OfflineQueueViewModel queueVm) async {
    if (_hasAnyModalOpenOrOpening ||
        (widget.reportFormViewModel?.state.isPickingManualPin ?? false)) {
      return;
    }

    _openingPendingSheet = true;
    try {
      await queueVm.purgeExpiredOnOpen();
    } finally {
      _openingPendingSheet = false;
    }

    if (!mounted || _hasAnyModalOpenOrOpening) {
      return;
    }
    if (widget.reportFormViewModel?.state.isPickingManualPin ?? false) {
      return;
    }

    _isPendingSheetOpen = true;
    final routeFuture = showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        _pendingSheetRoute = ModalRoute.of(sheetContext);
        final mediaSize = MediaQuery.sizeOf(sheetContext);
        return Align(
          alignment: Alignment.bottomCenter,
          child: PendingReportsSheet(
            viewModel: queueVm,
            clock: widget.clock,
            maxHeight: mediaSize.height * 0.78,
            maxWidth: math.min(mediaSize.width, 560.0),
            onClose: _popPendingSheetIfOpen,
          ),
        );
      },
    );

    unawaited(
      routeFuture.whenComplete(() {
        _isPendingSheetOpen = false;
        _pendingSheetRoute = null;
      }),
    );
  }

  void _popPendingSheetIfOpen() {
    if (!_isPendingSheetOpen || !mounted) return;
    final navigator = Navigator.of(context);
    final route = _pendingSheetRoute;
    if (route != null && route.isActive) {
      if (route.isCurrent) {
        navigator.pop();
      } else {
        navigator.removeRoute(route);
      }
    } else if (navigator.canPop()) {
      navigator.pop();
    }
  }

  void _handleReportRequested(MapSelection selection) {
    final callback = widget.onReportRequested;
    if (callback != null) {
      callback(selection);
      return;
    }

    final formVm = widget.reportFormViewModel;
    if (formVm != null) {
      _openReportForSelection(selection, formVm);
      return;
    }

    if (!mounted) return;
    _showSnackBarImmediate(
      'El formulario de reportes estará disponible en la siguiente versión.',
    );
  }

  Widget? _buildReportControlsCluster({
    required BuildContext context,
    required bool isCompactHeight,
    required ReportFormViewModel? formVm,
    required OfflineQueueViewModel? queueVm,
  }) {
    final pendingCount = queueVm?.state.pendingCount ?? 0;
    final showBadge = queueVm != null && pendingCount >= 1;
    final showFab = formVm != null;
    if (!showBadge && !showFab) return null;

    final colorScheme = Theme.of(context).colorScheme;

    final badge =
        showBadge
            ? PendingReportsBadge(
              pendingCount: pendingCount,
              onPressed: () {
                unawaited(_openPendingReportsSheet(queueVm));
              },
            )
            : null;

    final fab =
        showFab
            ? Semantics(
              label: 'Reportar falla o restablecimiento eléctrico',
              button: true,
              child: SizedBox(
                height: isCompactHeight ? 40 : 48,
                child: FloatingActionButton.extended(
                  key: const Key('report-fab'),
                  heroTag: null,
                  elevation: 3,
                  backgroundColor: colorScheme.primary,
                  foregroundColor: colorScheme.onPrimary,
                  icon: Icon(Icons.bolt, size: isCompactHeight ? 18 : 20),
                  label: const Text('Reportar'),
                  onPressed: () => _openReportFromFab(formVm),
                ),
              ),
            )
            : null;

    if (isCompactHeight) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?badge,
          if (badge != null && fab != null) const SizedBox(width: 8),
          ?fab,
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        ?badge,
        if (badge != null && fab != null) const SizedBox(height: 8),
        ?fab,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _mergedListenable,
      builder: (context, _) {
        final state = widget.viewModel.state;
        final selection = state.selection;
        final formVm = widget.reportFormViewModel;
        final queueVm = widget.offlineQueueViewModel;
        final isPickingManualPin = formVm?.state.isPickingManualPin ?? false;

        return Scaffold(
          body: Column(
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final isWide = constraints.maxWidth >= 660;
                    final isCompactHeight = constraints.maxHeight < 520;
                    final sheetMaxHeight =
                        isCompactHeight
                            ? math.min(constraints.maxHeight * 0.52, 240.0)
                            : math.min(constraints.maxHeight * 0.46, 360.0);
                    final legendMaxWidth =
                        isWide
                            ? math.min(constraints.maxWidth * 0.42, 320.0)
                            : math.max(180.0, constraints.maxWidth - 24.0);

                    final controlsCluster =
                        isPickingManualPin
                            ? null
                            : _buildReportControlsCluster(
                              context: context,
                              isCompactHeight: isCompactHeight,
                              formVm: formVm,
                              queueVm: queueVm,
                            );

                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        MapCanvasAdapter(
                          viewModel: widget.viewModel,
                          canvasBuilder: widget.mapCanvasBuilder,
                          delegateFactory: widget.mapCanvasDelegateFactory,
                        ),
                        if (isPickingManualPin && formVm != null)
                          ManualPinPickerOverlay(
                            isInsideVenezuela:
                                formVm.state.manualPinInsideVenezuela,
                            errorMessage: formVm.state.locationError,
                            maxWidth: math.min(constraints.maxWidth, 560.0),
                            onCancel: formVm.cancelManualPinPicker,
                            onConfirm: () {
                              formVm.confirmManualPin();
                            },
                          )
                        else ...[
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
                                  unawaited(
                                    widget.viewModel.requestMyLocation(),
                                  );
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
                          if (selection == null)
                            Positioned(
                              left: 12,
                              right: 12,
                              bottom: 8,
                              child: SafeArea(
                                top: false,
                                bottom: false,
                                child:
                                    controlsCluster == null
                                        ? Align(
                                          alignment: Alignment.bottomLeft,
                                          child: MapLegendWidget(
                                            compact: isCompactHeight,
                                            initiallyExpanded: true,
                                            maxWidth: legendMaxWidth,
                                          ),
                                        )
                                        : (isWide
                                            ? Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.end,
                                              children: [
                                                Expanded(
                                                  child: Align(
                                                    alignment:
                                                        Alignment.bottomLeft,
                                                    child: MapLegendWidget(
                                                      compact: isCompactHeight,
                                                      initiallyExpanded: true,
                                                      maxWidth: legendMaxWidth,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                controlsCluster,
                                              ],
                                            )
                                            : Column(
                                              mainAxisSize: MainAxisSize.min,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                Align(
                                                  alignment:
                                                      Alignment.centerRight,
                                                  child: controlsCluster,
                                                ),
                                                const SizedBox(height: 8),
                                                Align(
                                                  alignment:
                                                      Alignment.centerLeft,
                                                  child: MapLegendWidget(
                                                    compact: isCompactHeight,
                                                    initiallyExpanded:
                                                        !isCompactHeight,
                                                    maxWidth: legendMaxWidth,
                                                  ),
                                                ),
                                              ],
                                            )),
                              ),
                            ),
                          if (selection != null && isWide)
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
                              alignment:
                                  isWide
                                      ? Alignment.bottomRight
                                      : Alignment.bottomCenter,
                              child: Padding(
                                padding:
                                    isWide
                                        ? const EdgeInsets.only(right: 12)
                                        : EdgeInsets.zero,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment:
                                      isWide
                                          ? CrossAxisAlignment.end
                                          : CrossAxisAlignment.stretch,
                                  children: [
                                    if (!isWide && !isCompactHeight)
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          12,
                                          0,
                                          12,
                                          8,
                                        ),
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            if (controlsCluster != null) ...[
                                              Align(
                                                alignment:
                                                    Alignment.centerRight,
                                                child: controlsCluster,
                                              ),
                                              const SizedBox(height: 8),
                                            ],
                                            Align(
                                              alignment: Alignment.centerLeft,
                                              child: MapLegendWidget(
                                                compact: true,
                                                initiallyExpanded: false,
                                                maxWidth: legendMaxWidth,
                                              ),
                                            ),
                                          ],
                                        ),
                                      )
                                    else if (controlsCluster != null)
                                      Align(
                                        alignment: Alignment.centerRight,
                                        child: Padding(
                                          padding: EdgeInsets.fromLTRB(
                                            isWide ? 0 : 12,
                                            0,
                                            isWide ? 0 : 12,
                                            8,
                                          ),
                                          child: controlsCluster,
                                        ),
                                      ),
                                    MapDetailBottomSheet(
                                      selection: selection,
                                      canReportDirectly:
                                          state.canReportDirectly,
                                      reportActionHint: state.reportActionHint,
                                      onClose: widget.viewModel.clearSelection,
                                      onReport:
                                          () =>
                                              _handleReportRequested(selection),
                                      onZoomToReport:
                                          widget
                                              .viewModel
                                              .zoomToReportSelection,
                                      maxHeight: sheetMaxHeight,
                                      maxWidth:
                                          isWide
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
