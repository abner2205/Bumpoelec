import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:material_ui/material_ui.dart';

/// Superposición visual para seleccionar un punto manualmente moviendo el mapa
/// subyacente sin mostrar coordenadas numéricas exactas.
///
/// Cumple RF-03.2, RF-03.6, RF-10.1, RF-10.2 y RF-10.4.
class ManualPinPickerOverlay extends StatelessWidget {
  const ManualPinPickerOverlay({
    super.key,
    required this.isInsideVenezuela,
    required this.onCancel,
    required this.onConfirm,
    this.errorMessage,
    this.maxWidth = 560,
  });

  final bool isInsideVenezuela;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;
  final String? errorMessage;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final palette =
        theme.extension<BumpoelecStatusPalette>() ??
        BumpoelecTheme.statusPalette(theme.brightness);

    final statusVisual =
        isInsideVenezuela ? palette.conLuz : palette.sinLuzConfirmado;
    final statusText =
        isInsideVenezuela
            ? 'Ubicación válida dentro de Venezuela'
            : 'Fuera de Venezuela';

    return Stack(
      key: const Key('manual-pin-picker-overlay'),
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: Center(
              child: Semantics(
                label: 'Marcador fijo en el centro del mapa',
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      key: const Key('manual-pin-center-marker'),
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: colorScheme.surface.withValues(alpha: 0.92),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color:
                              isInsideVenezuela
                                  ? colorScheme.primary
                                  : colorScheme.error,
                          width: 2.5,
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x33000000),
                            blurRadius: 6,
                            offset: Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Icon(
                        Icons.location_on,
                        size: 32,
                        color:
                            isInsideVenezuela
                                ? colorScheme.primary
                                : colorScheme.error,
                      ),
                    ),
                    const SizedBox(height: 24),
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          top: 12,
          left: 16,
          right: 16,
          child: IgnorePointer(
            child: SafeArea(
              bottom: false,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.surface.withValues(alpha: 0.95),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: colorScheme.outline.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Text(
                    'Mueve el mapa para ubicar el punto',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colorScheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 12,
          right: 12,
          bottom: 12,
          child: SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: Material(
                  key: const Key('manual-pin-bottom-panel'),
                  color: colorScheme.surface,
                  elevation: 8,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(
                      color: colorScheme.outline.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          key: const Key('manual-pin-status-banner'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: statusVisual.badgeBgColor,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: statusVisual.borderColor.withValues(
                                alpha: 0.65,
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                isInsideVenezuela
                                    ? Icons.check_circle_outline
                                    : Icons.location_off,
                                size: 18,
                                color: statusVisual.badgeFgColor,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  statusText,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: statusVisual.badgeFgColor,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: Semantics(
                                label: 'Cancelar selección de ubicación',
                                button: true,
                                child: OutlinedButton(
                                  key: const Key('manual-pin-cancel-button'),
                                  onPressed: onCancel,
                                  child: const Text('Cancelar'),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Semantics(
                                label: 'Usar esta ubicación',
                                button: true,
                                enabled: isInsideVenezuela,
                                child: FilledButton(
                                  key: const Key('manual-pin-confirm-button'),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: colorScheme.primary,
                                    foregroundColor: colorScheme.onPrimary,
                                  ),
                                  onPressed:
                                      isInsideVenezuela ? onConfirm : null,
                                  child: const Text('Usar esta ubicación'),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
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
