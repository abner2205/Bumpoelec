import 'package:material_ui/material_ui.dart';

/// Barra compacta de atribución siempre visible (RF-01.3).
///
/// Muestra OpenStreetMap y el proveedor vectorial activo (OpenFreeMap o
/// Protomaps), agregando OpenInfraMap cuando la capa referencial está activa.
class MapAttributionBar extends StatelessWidget {
  const MapAttributionBar({
    super.key,
    required this.usesPmtiles,
    required this.infrastructureEnabled,
  });

  final bool usesPmtiles;
  final bool infrastructureEnabled;

  /// Texto canónico de atribución mostrado al usuario.
  String get attributionText {
    final provider = usesPmtiles ? 'Protomaps' : 'OpenFreeMap';
    final base = '© OpenStreetMap · $provider';
    return infrastructureEnabled ? '$base · OpenInfraMap' : base;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final text = attributionText;

    return Material(
      key: const Key('map-attribution-bar'),
      color: colorScheme.surface.withValues(alpha: 0.96),
      child: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: colorScheme.outline.withValues(alpha: 0.35)),
          ),
        ),
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Semantics(
            container: true,
            label: 'Atribución del mapa: $text',
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurface,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
