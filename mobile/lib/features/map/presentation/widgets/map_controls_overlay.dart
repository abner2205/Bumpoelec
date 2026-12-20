import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_formatters.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_view_model.dart';
import 'package:material_ui/material_ui.dart';

/// Controles flotantes y avisos no bloqueantes sobre el lienzo del mapa
/// (RF-02.2, RF-05.4, RF-08.1, RF-08.3, RF-08.5, RF-12.1–12.2, RF-15.3–15.5).
class MapControlsOverlay extends StatelessWidget {
  const MapControlsOverlay({
    super.key,
    required this.state,
    required this.config,
    required this.onToggleInfrastructure,
    required this.onRequestMyLocation,
    required this.onManualRefresh,
    required this.onRetryBasemap,
    required this.onOpenLocationSettings,
    required this.onOpenAppSettings,
    required this.onDismissLocationNotice,
    this.onOpenSearch,
    this.onOpenMonetization,
    this.showMonetizationEntry = false,
    this.clock,
    this.isCompactLayout = false,
  });

  final MapUiState state;
  final AppConfig config;
  final VoidCallback onToggleInfrastructure;
  final VoidCallback onRequestMyLocation;
  final VoidCallback onManualRefresh;
  final VoidCallback onRetryBasemap;
  final VoidCallback onOpenLocationSettings;
  final VoidCallback onOpenAppSettings;
  final VoidCallback onDismissLocationNotice;
  final VoidCallback? onOpenSearch;
  final VoidCallback? onOpenMonetization;
  final bool showMonetizationEntry;
  final DateTime Function()? clock;
  final bool isCompactLayout;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final banners = _buildBanners(context);
        final actions = _ActionButtonsBar(
          state: state,
          onToggleInfrastructure: onToggleInfrastructure,
          onRequestMyLocation: onRequestMyLocation,
          onManualRefresh: onManualRefresh,
          onOpenSearch: onOpenSearch,
          onOpenMonetization: onOpenMonetization,
          showMonetizationEntry: showMonetizationEntry,
        );

        final bannersPanel = banners.isEmpty
            ? const SizedBox.shrink()
            : ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: isCompactLayout ? 132 : 220,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < banners.length; i++) ...[
                        if (i > 0) const SizedBox(height: 6),
                        banners[i],
                      ],
                    ],
                  ),
                ),
              );

        if (constraints.maxWidth >= 560) {
          if (banners.isEmpty) {
            return Align(alignment: Alignment.topRight, child: actions);
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: bannersPanel),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: (constraints.maxWidth - 8) * 0.58,
                ),
                child: actions,
              ),
            ],
          );
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(alignment: Alignment.centerRight, child: actions),
            if (banners.isNotEmpty) ...[
              const SizedBox(height: 6),
              bannersPanel,
            ],
          ],
        );
      },
    );
  }

  List<Widget> _buildBanners(BuildContext context) {
    final banners = <Widget>[];
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final nowUtc = (clock ?? DateTime.now)().toUtc();

    if (state.isEmptyInitialOffline) {
      banners.add(
        _NoticeBannerCard(
          key: const Key('empty-initial-offline-card'),
          icon: Icons.cloud_off,
          backgroundColor: colorScheme.surface,
          foregroundColor: colorScheme.onSurface,
          borderColor: colorScheme.error,
          message: 'Sin conexión y sin datos locales guardados para esta zona.',
          actionLabel: 'Reintentar',
          actionKey: const Key('retry-initial-offline-button'),
          onAction: onManualRefresh,
        ),
      );
    } else if (state.freshness.isOffline) {
      final offlineStatus = MapFormatters.formatOfflineFreshness(
        state.freshness.ageAt(nowUtc),
        staleWarningThreshold: config.offlineStaleWarningThreshold,
      );
      final showStaleWarning = state.isStaleOver12h || offlineStatus.isStale;
      final warningText =
          offlineStatus.warningText ??
          'Datos potencialmente desactualizados (más de ${config.offlineStaleWarningThreshold.inHours} h)';

      banners.add(
        _NoticeBannerCard(
          key: const Key('offline-freshness-banner'),
          icon: Icons.cloud_off,
          backgroundColor: colorScheme.surface,
          foregroundColor: colorScheme.onSurface,
          borderColor: showStaleWarning
              ? colorScheme.error
              : colorScheme.outline,
          message: offlineStatus.label,
          subtitle: showStaleWarning ? warningText : null,
        ),
      );
    }

    if (state.basemapTimedOut || state.basemapError != null) {
      banners.add(
        _NoticeBannerCard(
          key: const Key('basemap-error-banner'),
          icon: Icons.layers_clear,
          backgroundColor: colorScheme.surface,
          foregroundColor: colorScheme.onSurface,
          borderColor: colorScheme.outline,
          message:
              state.basemapError ??
              'El mapa base tardó demasiado en cargar. Las capas eléctricas siguen operativas.',
          actionLabel: 'Reintentar',
          actionKey: const Key('retry-basemap-button'),
          onAction: onRetryBasemap,
        ),
      );
    }

    if (state.wasDegraded) {
      banners.add(
        _NoticeBannerCard(
          key: const Key('degraded-level-banner'),
          icon: Icons.zoom_out_map,
          backgroundColor: colorScheme.surface,
          foregroundColor: colorScheme.onSurface,
          borderColor: colorScheme.outline,
          message:
              'Nivel ajustado a ${state.level.apiValue} por amplitud de vista',
        ),
      );
    }

    if (state.infrastructureEnabled && state.infrastructureOutOfRange) {
      banners.add(
        _NoticeBannerCard(
          key: const Key('infra-out-of-range-banner'),
          icon: Icons.electrical_services,
          backgroundColor: colorScheme.surface,
          foregroundColor: colorScheme.onSurface,
          borderColor: colorScheme.outline,
          message: MapViewModel.outOfRangeInfrastructureMessage,
        ),
      );
    }

    if (state.adminAssetsError != null) {
      banners.add(
        _NoticeBannerCard(
          key: const Key('admin-assets-error-banner'),
          icon: Icons.warning_amber_rounded,
          backgroundColor: colorScheme.surface,
          foregroundColor: colorScheme.onSurface,
          borderColor: colorScheme.error,
          message: state.adminAssetsError!,
        ),
      );
    }

    if (state.infrastructureEnabled && state.infrastructureError != null) {
      banners.add(
        _NoticeBannerCard(
          key: const Key('infra-error-banner'),
          icon: Icons.warning_amber_rounded,
          backgroundColor: colorScheme.surface,
          foregroundColor: colorScheme.onSurface,
          borderColor: colorScheme.outline,
          message: state.infrastructureError!,
        ),
      );
    }

    final locationNotice = state.locationNotice;
    if (locationNotice != null) {
      final String? actionLabel;
      final VoidCallback? onAction;
      final Key? actionKey;

      if (locationNotice.kind == LocationNoticeKind.serviceDisabled ||
          locationNotice.canOpenLocationSettings) {
        actionLabel = 'Abrir Ajustes de Ubicación';
        onAction = onOpenLocationSettings;
        actionKey = const Key('open-location-settings-button');
      } else if (locationNotice.kind ==
              LocationNoticeKind.permissionDeniedForever ||
          locationNotice.canOpenAppSettings) {
        actionLabel = 'Abrir Ajustes de la app';
        onAction = onOpenAppSettings;
        actionKey = const Key('open-app-settings-button');
      } else {
        actionLabel = null;
        onAction = null;
        actionKey = null;
      }

      banners.add(
        _NoticeBannerCard(
          key: const Key('location-notice-banner'),
          icon: Icons.location_off,
          backgroundColor: colorScheme.surface,
          foregroundColor: colorScheme.onSurface,
          borderColor: colorScheme.outline,
          message: locationNotice.message,
          actionLabel: actionLabel,
          actionKey: actionKey,
          onAction: onAction,
          onDismiss: onDismissLocationNotice,
        ),
      );
    }

    return banners;
  }
}

class _ActionButtonsBar extends StatelessWidget {
  const _ActionButtonsBar({
    required this.state,
    required this.onToggleInfrastructure,
    required this.onRequestMyLocation,
    required this.onManualRefresh,
    this.onOpenSearch,
    this.onOpenMonetization,
    this.showMonetizationEntry = false,
  });

  final MapUiState state;
  final VoidCallback onToggleInfrastructure;
  final VoidCallback onRequestMyLocation;
  final VoidCallback onManualRefresh;
  final VoidCallback? onOpenSearch;
  final VoidCallback? onOpenMonetization;
  final bool showMonetizationEntry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isRefreshing = state.isRefreshingManually || state.isLoadingMap;

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (onOpenSearch != null)
          Semantics(
            label: 'Buscar sectores',
            button: true,
            child: Material(
              color: colorScheme.surface.withValues(alpha: 0.95),
              elevation: 2,
              shape: CircleBorder(
                side: BorderSide(
                  color: colorScheme.outline.withValues(alpha: 0.5),
                ),
              ),
              child: IconButton(
                key: const Key('open-search-button'),
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                tooltip: 'Buscar sectores',
                onPressed: onOpenSearch,
                icon: Icon(Icons.search, color: colorScheme.onSurface),
              ),
            ),
          ),
        if (showMonetizationEntry && onOpenMonetization != null)
          Semantics(
            label: 'Quitar anuncios',
            button: true,
            child: Tooltip(
              message: 'Quitar anuncios',
              child: Material(
                color: colorScheme.surface.withValues(alpha: 0.95),
                elevation: 2,
                shape: StadiumBorder(
                  side: BorderSide(
                    color: colorScheme.outline.withValues(alpha: 0.5),
                  ),
                ),
                child: InkWell(
                  key: const Key('open-monetization-button'),
                  borderRadius: BorderRadius.circular(24),
                  onTap: onOpenMonetization,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.workspace_premium_outlined,
                            size: 18,
                            color: colorScheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'Quitar anuncios',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colorScheme.onSurface,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        Semantics(
          label: 'Subestaciones y líneas',
          toggled: state.infrastructureEnabled,
          button: true,
          child: Tooltip(
            message: 'Subestaciones y líneas',
            child: FilterChip(
              key: const Key('toggle-infrastructure-button'),
              selected: state.infrastructureEnabled,
              showCheckmark: false,
              backgroundColor: colorScheme.surface.withValues(alpha: 0.95),
              selectedColor: colorScheme.primaryContainer,
              side: BorderSide(
                color: state.infrastructureEnabled
                    ? colorScheme.primary
                    : colorScheme.outline.withValues(alpha: 0.6),
              ),
              avatar: state.isLoadingInfrastructure
                  ? SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: state.infrastructureEnabled
                            ? colorScheme.onPrimaryContainer
                            : colorScheme.primary,
                      ),
                    )
                  : Icon(
                      Icons.electrical_services,
                      size: 16,
                      color: state.infrastructureEnabled
                          ? colorScheme.onPrimaryContainer
                          : colorScheme.onSurface,
                    ),
              label: Text(
                'Infraestructura',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: state.infrastructureEnabled
                      ? colorScheme.onPrimaryContainer
                      : colorScheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
              onSelected: (_) => onToggleInfrastructure(),
            ),
          ),
        ),
        Semantics(
          label: 'Refrescar mapa',
          button: true,
          child: Material(
            color: colorScheme.surface.withValues(alpha: 0.95),
            elevation: 2,
            shape: CircleBorder(
              side: BorderSide(
                color: colorScheme.outline.withValues(alpha: 0.5),
              ),
            ),
            child: IconButton(
              key: const Key('manual-refresh-button'),
              tooltip: 'Refrescar mapa',
              onPressed: state.isRefreshingManually ? null : onManualRefresh,
              icon: isRefreshing
                  ? SizedBox(
                      key: const Key('manual-refresh-loading'),
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colorScheme.primary,
                      ),
                    )
                  : Icon(Icons.refresh, color: colorScheme.onSurface),
            ),
          ),
        ),
        Semantics(
          label: 'Mi ubicación',
          button: true,
          child: Tooltip(
            message: 'Mi ubicación',
            child: Material(
              color: colorScheme.surface.withValues(alpha: 0.95),
              elevation: 2,
              shape: StadiumBorder(
                side: BorderSide(
                  color: colorScheme.outline.withValues(alpha: 0.5),
                ),
              ),
              child: InkWell(
                key: const Key('my-location-button'),
                borderRadius: BorderRadius.circular(24),
                onTap: onRequestMyLocation,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.my_location,
                        size: 18,
                        color: colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Mi ubicación',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colorScheme.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _NoticeBannerCard extends StatelessWidget {
  const _NoticeBannerCard({
    super.key,
    required this.icon,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.borderColor,
    required this.message,
    this.subtitle,
    this.actionLabel,
    this.actionKey,
    this.onAction,
    this.onDismiss,
  });

  final IconData icon;
  final Color backgroundColor;
  final Color foregroundColor;
  final Color borderColor;
  final String message;
  final String? subtitle;
  final String? actionLabel;
  final Key? actionKey;
  final VoidCallback? onAction;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Material(
      color: backgroundColor.withValues(alpha: 0.96),
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: borderColor.withValues(alpha: 0.75)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(icon, size: 18, color: foregroundColor),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    message,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: foregroundColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.error,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  if (actionLabel != null && onAction != null) ...[
                    const SizedBox(height: 4),
                    TextButton(
                      key: actionKey,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        minimumSize: const Size(0, 28),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: onAction,
                      child: Text(actionLabel!),
                    ),
                  ],
                ],
              ),
            ),
            if (onDismiss != null)
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                iconSize: 16,
                tooltip: 'Cerrar aviso',
                onPressed: onDismiss,
                icon: Icon(Icons.close, color: foregroundColor),
              ),
          ],
        ),
      ),
    );
  }
}
