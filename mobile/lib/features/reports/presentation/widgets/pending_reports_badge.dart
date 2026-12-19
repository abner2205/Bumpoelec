import 'package:material_ui/material_ui.dart';

/// Indicador discreto de reportes pendientes en cola offline.
///
/// Solo se muestra cuando `pendingCount >= 1` (`RF-09.1`, `RF-10.1`, `RF-10.2`).
class PendingReportsBadge extends StatelessWidget {
  const PendingReportsBadge({
    super.key,
    required this.pendingCount,
    required this.onPressed,
  });

  final int pendingCount;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    if (pendingCount < 1) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final label =
        pendingCount == 1 ? '1 pendiente' : '$pendingCount pendientes';

    return Semantics(
      label: '$label en cola sin conexión. Toca para ver la lista',
      button: true,
      child: Material(
        color: colorScheme.secondaryContainer,
        elevation: 2,
        shape: StadiumBorder(
          side: BorderSide(color: colorScheme.outline.withValues(alpha: 0.7)),
        ),
        child: InkWell(
          key: const Key('pending-reports-badge'),
          borderRadius: BorderRadius.circular(24),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.cloud_upload_outlined,
                  size: 16,
                  color: colorScheme.onSecondaryContainer,
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colorScheme.onSecondaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
