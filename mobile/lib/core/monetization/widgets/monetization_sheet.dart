import 'package:bumpoelec_mobile/core/monetization/monetization_controller.dart';
import 'package:bumpoelec_mobile/core/monetization/monetization_models.dart';
import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:material_ui/material_ui.dart';

/// Hoja modal discreta y accesible (WCAG AA) para consultar el estado,
/// comprar o restaurar la opción única `remove_ads`.
///
/// Permanece completamente oculta cuando `MONETIZATION_ENABLED == false`.
class MonetizationSheet extends StatelessWidget {
  /// Crea la hoja modal vinculada a [controller].
  const MonetizationSheet({
    super.key,
    required this.controller,
    this.onClose,
    this.maxHeight,
    this.maxWidth = 560,
  });

  final MonetizationController controller;
  final VoidCallback? onClose;
  final double? maxHeight;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final state = controller.state;
        if (!controller.isEnabled || !state.enabled) {
          return const SizedBox.shrink();
        }

        final theme = Theme.of(context);
        final colorScheme = theme.colorScheme;
        final palette =
            theme.extension<BumpoelecStatusPalette>() ??
            BumpoelecTheme.statusPalette(theme.brightness);
        final mediaHeight = MediaQuery.sizeOf(context).height;
        final effectiveMaxHeight = maxHeight ?? (mediaHeight * 0.72);
        final productInfo = state.productInfo;
        final canPurchase =
            !state.removeAds &&
            !state.isPurchaseInFlight &&
            !state.isRestoring &&
            !state.isLoadingProduct &&
            state.isStoreAvailable &&
            (productInfo == null || productInfo.isAvailable);
        final canRestore = !state.isRestoring && !state.isPurchaseInFlight;

        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: effectiveMaxHeight,
            maxWidth: maxWidth,
          ),
          child: Material(
            key: const Key('monetization-sheet'),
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
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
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
                            state.removeAds
                                ? 'Estado de anuncios'
                                : 'Quitar anuncios',
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: colorScheme.onSurface,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (onClose != null)
                          Semantics(
                            label: 'Cerrar opciones de anuncios',
                            button: true,
                            child: IconButton(
                              key: const Key('monetization-sheet-close-button'),
                              constraints: const BoxConstraints(
                                minWidth: 48,
                                minHeight: 48,
                              ),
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
                    const SizedBox(height: 8),
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _EntitlementCard(
                              state: state,
                              palette: palette,
                              colorScheme: colorScheme,
                              textTheme: theme.textTheme,
                            ),
                            if (state.statusMessage != null &&
                                state.statusMessage!.trim().isNotEmpty) ...[
                              const SizedBox(height: 12),
                              _StatusBanner(
                                status: state.lastPurchaseStatus,
                                message: state.statusMessage!,
                                palette: palette,
                                colorScheme: colorScheme,
                                textTheme: theme.textTheme,
                              ),
                            ],
                            const SizedBox(height: 14),
                            if (!state.removeAds) ...[
                              Semantics(
                                label: 'Comprar opción Quitar anuncios',
                                button: true,
                                enabled: canPurchase,
                                child: FilledButton.icon(
                                  key: const Key('monetization-buy-button'),
                                  style: FilledButton.styleFrom(
                                    minimumSize: const Size(48, 48),
                                  ),
                                  onPressed: canPurchase
                                      ? controller.purchaseRemoveAds
                                      : null,
                                  icon: state.isPurchaseInFlight
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.workspace_premium_outlined,
                                        ),
                                  label: Text(
                                    state.isPurchaseInFlight
                                        ? 'Procesando compra...'
                                        : 'Quitar anuncios',
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                            ],
                            Semantics(
                              label: 'Restaurar compras previas',
                              button: true,
                              enabled: canRestore,
                              child: OutlinedButton.icon(
                                key: const Key('monetization-restore-button'),
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(48, 48),
                                ),
                                onPressed: canRestore
                                    ? controller.restorePurchases
                                    : null,
                                icon: state.isRestoring
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(Icons.restore),
                                label: Text(
                                  state.isRestoring
                                      ? 'Restaurando...'
                                      : 'Restaurar compras',
                                ),
                              ),
                            ),
                            if (onClose != null) ...[
                              const SizedBox(height: 8),
                              Semantics(
                                label: 'Cerrar hoja de monetización',
                                button: true,
                                child: TextButton(
                                  key: const Key('monetization-dismiss-button'),
                                  style: TextButton.styleFrom(
                                    minimumSize: const Size(48, 48),
                                  ),
                                  onPressed: onClose,
                                  child: const Text('Cerrar'),
                                ),
                              ),
                            ],
                          ],
                        ),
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

class _EntitlementCard extends StatelessWidget {
  const _EntitlementCard({
    required this.state,
    required this.palette,
    required this.colorScheme,
    required this.textTheme,
  });

  final MonetizationUiState state;
  final BumpoelecStatusPalette palette;
  final ColorScheme colorScheme;
  final TextTheme textTheme;

  @override
  Widget build(BuildContext context) {
    if (state.removeAds) {
      return Container(
        key: const Key('monetization-active-card'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: palette.conLuz.badgeBgColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: palette.conLuz.borderColor.withValues(alpha: 0.6),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.verified_outlined,
              size: 22,
              color: palette.conLuz.badgeFgColor,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Anuncios desactivados',
                    style: textTheme.titleSmall?.copyWith(
                      color: palette.conLuz.badgeFgColor,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'No se cargarán ni mostrarán anuncios en este dispositivo.',
                    style: textTheme.bodySmall?.copyWith(
                      color: palette.conLuz.badgeFgColor,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final product = state.productInfo;
    final String availabilityText;
    if (state.isLoadingProduct) {
      availabilityText = 'Consultando disponibilidad en Google Play...';
    } else if (!state.isStoreAvailable) {
      availabilityText = MonetizationErrorMessages.storeUnavailable;
    } else if (product != null && product.isAvailable) {
      availabilityText = 'Pago único: ${product.formattedPrice}';
    } else if (product != null && !product.isAvailable) {
      availabilityText = 'Producto no disponible temporalmente.';
    } else {
      availabilityText = 'Compra única para eliminar el anuncio de inicio.';
    }

    return Container(
      key: const Key('monetization-offer-card'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colorScheme.outline.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Elimina de forma permanente el único anuncio de inicio con una compra única.',
            style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurface),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              if (state.isLoadingProduct) ...[
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
              ] else ...[
                Icon(
                  state.isStoreAvailable && (product?.isAvailable ?? true)
                      ? Icons.local_offer_outlined
                      : Icons.store_mall_directory_outlined,
                  size: 18,
                  color: colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  availabilityText,
                  style: textTheme.labelLarge?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.status,
    required this.message,
    required this.palette,
    required this.colorScheme,
    required this.textTheme,
  });

  final BillingPurchaseStatus? status;
  final String message;
  final BumpoelecStatusPalette palette;
  final ColorScheme colorScheme;
  final TextTheme textTheme;

  @override
  Widget build(BuildContext context) {
    final visual = _resolveVisual(status, palette, colorScheme);
    return Semantics(
      liveRegion: true,
      label: message,
      child: Container(
        key: const Key('monetization-status-banner'),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: visual.background,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: visual.border.withValues(alpha: 0.65)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(visual.icon, size: 18, color: visual.foreground),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: textTheme.bodySmall?.copyWith(
                  color: visual.foreground,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static _BannerVisual _resolveVisual(
    BillingPurchaseStatus? status,
    BumpoelecStatusPalette palette,
    ColorScheme colorScheme,
  ) {
    return switch (status) {
      BillingPurchaseStatus.purchased || BillingPurchaseStatus.restored =>
        _BannerVisual(
          icon: Icons.check_circle_outline,
          background: palette.conLuz.badgeBgColor,
          foreground: palette.conLuz.badgeFgColor,
          border: palette.conLuz.borderColor,
        ),
      BillingPurchaseStatus.pending => _BannerVisual(
        icon: Icons.schedule,
        background: palette.sinLuzProbable.badgeBgColor,
        foreground: palette.sinLuzProbable.badgeFgColor,
        border: palette.sinLuzProbable.borderColor,
      ),
      BillingPurchaseStatus.canceled || BillingPurchaseStatus.alreadyOwned =>
        _BannerVisual(
          icon: Icons.info_outline,
          background: colorScheme.primaryContainer,
          foreground: colorScheme.onPrimaryContainer,
          border: colorScheme.primary,
        ),
      BillingPurchaseStatus.storeUnavailable ||
      BillingPurchaseStatus.offline ||
      BillingPurchaseStatus.error ||
      null => _BannerVisual(
        icon: Icons.error_outline,
        background: palette.sinLuzConfirmado.badgeBgColor,
        foreground: palette.sinLuzConfirmado.badgeFgColor,
        border: palette.sinLuzConfirmado.borderColor,
      ),
    };
  }
}

class _BannerVisual {
  const _BannerVisual({
    required this.icon,
    required this.background,
    required this.foreground,
    required this.border,
  });

  final IconData icon;
  final Color background;
  final Color foreground;
  final Color border;
}
