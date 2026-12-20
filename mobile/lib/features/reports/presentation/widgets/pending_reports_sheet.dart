import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_formatters.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/offline_queue_view_model.dart';
import 'package:material_ui/material_ui.dart';

/// Hoja modal accesible para inspeccionar, reintentar y cancelar reportes
/// pendientes en la cola offline (`RF-09.2`, `RF-09.3`, `RF-10.1`, `RF-10.2`).
class PendingReportsSheet extends StatelessWidget {
  const PendingReportsSheet({
    super.key,
    required this.viewModel,
    this.onClose,
    this.maxHeight,
    this.maxWidth = 560,
    this.clock,
  });

  final OfflineQueueViewModel viewModel;
  final VoidCallback? onClose;
  final double? maxHeight;
  final double maxWidth;
  final DateTime Function()? clock;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: viewModel,
      builder: (context, _) {
        final state = viewModel.state;
        final theme = Theme.of(context);
        final colorScheme = theme.colorScheme;
        final palette =
            theme.extension<BumpoelecStatusPalette>() ??
            BumpoelecTheme.statusPalette(theme.brightness);
        final nowUtc = (clock ?? DateTime.now)().toUtc();
        final mediaHeight = MediaQuery.sizeOf(context).height;
        final effectiveMaxHeight = maxHeight ?? (mediaHeight * 0.78);
        final globalRateLimitActive =
            state.retryUntil != null &&
            state.retryUntil!.toUtc().isAfter(nowUtc);

        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: effectiveMaxHeight,
            maxWidth: maxWidth,
          ),
          child: Material(
            key: const Key('pending-reports-sheet'),
            color: colorScheme.surface,
            elevation: 10,
            shape: RoundedRectangleBorder(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(20),
              ),
              side: BorderSide(
                color: colorScheme.outline.withValues(alpha: 0.35),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                          color: colorScheme.outline.withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Reportes pendientes',
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: colorScheme.onSurface,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (onClose != null)
                          Semantics(
                            label: 'Cerrar lista de pendientes',
                            button: true,
                            child: IconButton(
                              key: const Key('pending-sheet-close-button'),
                              tooltip: 'Cerrar',
                              onPressed: onClose,
                              icon: Icon(
                                Icons.close,
                                color: colorScheme.onSurface,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (state.persistenceDegraded) ...[
                      const SizedBox(height: 8),
                      Container(
                        key: const Key('pending-persistence-degraded-banner'),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: palette.sinLuzProbable.badgeBgColor,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: palette.sinLuzProbable.borderColor
                                .withValues(alpha: 0.65),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              size: 18,
                              color: palette.sinLuzProbable.badgeFgColor,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                ReportErrorMessages.persistenceFallbackMessage,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: palette.sinLuzProbable.badgeFgColor,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    if (state.items.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 20),
                        child: Text(
                          'No hay reportes pendientes en la cola.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    else
                      Flexible(
                        child: ListView.separated(
                          key: const Key('pending-reports-list'),
                          shrinkWrap: true,
                          itemCount: state.items.length,
                          separatorBuilder:
                              (_, _) => const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final item = state.items[index];
                            return _PendingReportCard(
                              item: item,
                              nowUtc: nowUtc,
                              globalRetryUntil: state.retryUntil,
                              globalRateLimitActive: globalRateLimitActive,
                              isDraining: state.isDraining,
                              palette: palette,
                              onRetry: () => viewModel.retryItem(item.id),
                              onCancel: () => viewModel.cancelItem(item.id),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PendingReportCard extends StatelessWidget {
  const _PendingReportCard({
    required this.item,
    required this.nowUtc,
    required this.globalRetryUntil,
    required this.globalRateLimitActive,
    required this.isDraining,
    required this.palette,
    required this.onRetry,
    required this.onCancel,
  });

  final QueuedReportItem item;
  final DateTime nowUtc;
  final DateTime? globalRetryUntil;
  final bool globalRateLimitActive;
  final bool isDraining;
  final BumpoelecStatusPalette palette;
  final VoidCallback onRetry;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final isOutage = item.kind == ReportKind.caida;
    final kindLabel = isOutage ? 'Corte de luz' : 'Restablecimiento';
    final kindIcon = isOutage ? Icons.power_off : Icons.bolt;
    final locationLabel = _formatSafeReadableLocation(item);
    final vetTimeLabel = _formatVetTime(item, nowUtc);
    final statusInfo = _resolveStatusVisual(
      item: item,
      nowUtc: nowUtc,
      globalRetryUntil: globalRetryUntil,
      colorScheme: colorScheme,
      palette: palette,
    );

    final retryDisabled =
        item.status == QueuedReportStatus.sending ||
        isDraining ||
        globalRateLimitActive;

    return Container(
      key: Key('pending-item-${item.id}'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colorScheme.outline.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(kindIcon, size: 18, color: colorScheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  kindLabel,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                vetTimeLabel,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(
                Icons.place_outlined,
                size: 16,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  locationLabel,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: statusInfo.backgroundColor,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: statusInfo.borderColor.withValues(alpha: 0.55),
              ),
            ),
            child: Row(
              children: [
                Icon(statusInfo.icon, size: 16, color: statusInfo.foregroundColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    statusInfo.fullText,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: statusInfo.foregroundColor,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            children: [
              Semantics(
                label: 'Reintentar $kindLabel en $locationLabel',
                button: true,
                enabled: !retryDisabled,
                child: OutlinedButton.icon(
                  key: Key('pending-retry-${item.id}'),
                  onPressed: retryDisabled ? null : onRetry,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Reintentar'),
                ),
              ),
              Semantics(
                label: 'Cancelar $kindLabel en $locationLabel',
                button: true,
                enabled: true,
                child: TextButton.icon(
                  key: Key('pending-cancel-${item.id}'),
                  style: TextButton.styleFrom(
                    foregroundColor: colorScheme.error,
                  ),
                  onPressed: onCancel,
                  icon: const Icon(Icons.delete_outline, size: 16),
                  label: const Text('Cancelar'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _formatSafeReadableLocation(QueuedReportItem item) {
    final sectorNombre = item.sectorNombre?.trim();
    if (sectorNombre != null && sectorNombre.isNotEmpty) {
      return sectorNombre;
    }
    if (item.sectorId != null && item.sectorId! > 0) {
      return 'Sector #${item.sectorId}';
    }
    final nombre = item.parroquiaNombre?.trim();
    if (nombre != null && nombre.isNotEmpty) {
      return nombre;
    }
    if (item.parroquiaId != null && item.parroquiaId! > 0) {
      return 'Parroquia #${item.parroquiaId}';
    }
    final h3 = item.h3Index?.trim().toLowerCase();
    if (h3 != null && h3.isNotEmpty) {
      return 'Sector H3 · $h3';
    }
    return 'Zona sin especificar';
  }

  static String _formatVetTime(QueuedReportItem item, DateTime nowUtc) {
    final DateTime? targetUtc;
    if (item.kind == ReportKind.caida && item.horaDeclaradaIso != null) {
      targetUtc = DateTime.tryParse(item.horaDeclaradaIso!) ?? item.savedAt;
    } else {
      targetUtc = item.savedAt;
    }
    return MapFormatters.formatLastUpdated(targetUtc, nowUtc: nowUtc);
  }

  static _StatusVisualInfo _resolveStatusVisual({
    required QueuedReportItem item,
    required DateTime nowUtc,
    required DateTime? globalRetryUntil,
    required ColorScheme colorScheme,
    required BumpoelecStatusPalette palette,
  }) {
    final baseLabel = item.status.label;

    switch (item.status) {
      case QueuedReportStatus.waiting:
        return _StatusVisualInfo(
          icon: Icons.hourglass_empty,
          fullText: baseLabel,
          backgroundColor: colorScheme.surface,
          foregroundColor: colorScheme.onSurface,
          borderColor: colorScheme.outline,
        );
      case QueuedReportStatus.sending:
        return _StatusVisualInfo(
          icon: Icons.sync,
          fullText: baseLabel,
          backgroundColor: colorScheme.primaryContainer,
          foregroundColor: colorScheme.onPrimaryContainer,
          borderColor: colorScheme.primary,
        );
      case QueuedReportStatus.waitingRetry:
        final remaining = _formatRemainingTime(item.nextAttemptAt, nowUtc);
        final text =
            remaining != null ? '$baseLabel · $remaining' : baseLabel;
        return _StatusVisualInfo(
          icon: Icons.schedule,
          fullText: text,
          backgroundColor: palette.sinLuzProbable.badgeBgColor,
          foregroundColor: palette.sinLuzProbable.badgeFgColor,
          borderColor: palette.sinLuzProbable.borderColor,
        );
      case QueuedReportStatus.pausedByAttempts:
        return _StatusVisualInfo(
          icon: Icons.pause_circle_outline,
          fullText: baseLabel,
          backgroundColor: palette.sinLuzConfirmado.badgeBgColor,
          foregroundColor: palette.sinLuzConfirmado.badgeFgColor,
          borderColor: palette.sinLuzConfirmado.borderColor,
        );
      case QueuedReportStatus.pausedByRateLimit:
        final target = globalRetryUntil ?? item.nextAttemptAt;
        final remaining = _formatRemainingTime(target, nowUtc);
        final text =
            remaining != null ? '$baseLabel · $remaining' : baseLabel;
        return _StatusVisualInfo(
          icon: Icons.speed,
          fullText: text,
          backgroundColor: palette.sinLuzProbable.badgeBgColor,
          foregroundColor: palette.sinLuzProbable.badgeFgColor,
          borderColor: palette.sinLuzProbable.borderColor,
        );
    }
  }

  static String? _formatRemainingTime(DateTime? targetUtc, DateTime nowUtc) {
    if (targetUtc == null) return null;
    final diff = targetUtc.toUtc().difference(nowUtc.toUtc());
    if (diff <= Duration.zero) {
      return 'en 0 s';
    }
    if (diff.inSeconds < 60) {
      return 'en ${diff.inSeconds} s';
    }
    final minutes = (diff.inSeconds + 59) ~/ 60;
    return 'en $minutes min';
  }
}

class _StatusVisualInfo {
  const _StatusVisualInfo({
    required this.icon,
    required this.fullText,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.borderColor,
  });

  final IconData icon;
  final String fullText;
  final Color backgroundColor;
  final Color foregroundColor;
  final Color borderColor;
}
