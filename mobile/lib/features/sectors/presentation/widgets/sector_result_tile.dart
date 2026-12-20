import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_formatters.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart';
import 'package:material_ui/material_ui.dart';

/// Tarjeta accesible y reutilizable para representar un resultado de búsqueda
/// difusa o un elemento de navegación jerárquica (`RF-02.5`, `RF-04.2`,
/// `RF-04.3`, `RF-09.1`, `RF-09.2`).
class SectorResultTile extends StatelessWidget {
  const SectorResultTile({
    super.key,
    required this.nivel,
    required this.id,
    required this.nombre,
    this.tipoLugar,
    this.subtitle,
    required this.estado,
    required this.conteos,
    required this.porcentajeAfectacion,
    this.ultimaActualizacion,
    required this.onSelectForMap,
    this.onDescend,
    this.tileKey,
    this.mapButtonKey,
    this.clock,
  });

  /// Crea una tarjeta a partir de un [SectorSearchItem] de búsqueda difusa.
  factory SectorResultTile.searchItem({
    Key? key,
    required SectorSearchItem item,
    required VoidCallback onSelectForMap,
    DateTime Function()? clock,
  }) {
    return SectorResultTile(
      key: key,
      nivel: item.nivel,
      id: item.id,
      nombre: item.nombre,
      tipoLugar: item.tipoLugar,
      subtitle: formatSearchItemSubtitle(item),
      estado: item.estado,
      conteos: item.conteos,
      porcentajeAfectacion: item.porcentajeAfectacion,
      ultimaActualizacion: item.ultimaActualizacion,
      onSelectForMap: onSelectForMap,
      tileKey: Key('search-result-tile-${item.nivel.apiValue}-${item.id}'),
      clock: clock,
    );
  }

  /// Crea una tarjeta para un [TerritorialEstadoSummary] sin repetir `estado_nombre`.
  factory SectorResultTile.estado({
    Key? key,
    required TerritorialEstadoSummary item,
    required VoidCallback onDescend,
    required VoidCallback onSelectForMap,
    DateTime Function()? clock,
  }) {
    return SectorResultTile(
      key: key,
      nivel: SearchResultLevel.estado,
      id: item.id,
      nombre: item.nombre,
      subtitle: formatHierarchySubtitle(
        nivel: SearchResultLevel.estado,
        nombre: item.nombre,
        estadoNombre: item.nombre,
      ),
      estado: item.estado,
      conteos: item.conteos,
      porcentajeAfectacion: item.porcentajeAfectacion,
      ultimaActualizacion: item.ultimaActualizacion,
      onDescend: onDescend,
      onSelectForMap: onSelectForMap,
      tileKey: Key('browse-tile-estado-${item.id}'),
      mapButtonKey: Key('browse-view-on-map-estado-${item.id}'),
      clock: clock,
    );
  }

  /// Crea una tarjeta para un [TerritorialMunicipioSummary].
  factory SectorResultTile.municipio({
    Key? key,
    required TerritorialMunicipioSummary item,
    String? estadoNombre,
    required VoidCallback onDescend,
    required VoidCallback onSelectForMap,
    DateTime Function()? clock,
  }) {
    return SectorResultTile(
      key: key,
      nivel: SearchResultLevel.municipio,
      id: item.id,
      nombre: item.nombre,
      subtitle: formatHierarchySubtitle(
        nivel: SearchResultLevel.municipio,
        nombre: item.nombre,
        estadoNombre: estadoNombre,
      ),
      estado: item.estado,
      conteos: item.conteos,
      porcentajeAfectacion: item.porcentajeAfectacion,
      ultimaActualizacion: item.ultimaActualizacion,
      onDescend: onDescend,
      onSelectForMap: onSelectForMap,
      tileKey: Key('browse-tile-municipio-${item.id}'),
      mapButtonKey: Key('browse-view-on-map-municipio-${item.id}'),
      clock: clock,
    );
  }

  /// Crea una tarjeta para un [TerritorialParroquiaSummary].
  factory SectorResultTile.parroquia({
    Key? key,
    required TerritorialParroquiaSummary item,
    String? municipioNombre,
    String? estadoNombre,
    required VoidCallback onDescend,
    required VoidCallback onSelectForMap,
    DateTime Function()? clock,
  }) {
    return SectorResultTile(
      key: key,
      nivel: SearchResultLevel.parroquia,
      id: item.id,
      nombre: item.nombre,
      subtitle: formatHierarchySubtitle(
        nivel: SearchResultLevel.parroquia,
        nombre: item.nombre,
        municipioNombre: municipioNombre,
        estadoNombre: estadoNombre,
      ),
      estado: item.estado,
      conteos: item.conteos,
      porcentajeAfectacion: item.porcentajeAfectacion,
      ultimaActualizacion: item.ultimaActualizacion,
      onDescend: onDescend,
      onSelectForMap: onSelectForMap,
      tileKey: Key('browse-tile-parroquia-${item.id}'),
      mapButtonKey: Key('browse-view-on-map-parroquia-${item.id}'),
      clock: clock,
    );
  }

  /// Crea una tarjeta para un [SectorItem] hoja.
  factory SectorResultTile.sector({
    Key? key,
    required SectorItem item,
    required VoidCallback onSelectForMap,
    DateTime Function()? clock,
  }) {
    return SectorResultTile(
      key: key,
      nivel: SearchResultLevel.sector,
      id: item.id,
      nombre: item.nombre,
      tipoLugar: item.tipoLugar,
      subtitle: formatHierarchySubtitle(
        nivel: SearchResultLevel.sector,
        nombre: item.nombre,
        parroquiaNombre: item.parroquiaNombre,
        municipioNombre: item.municipioNombre,
        estadoNombre: item.estadoNombre,
      ),
      estado: item.estado,
      conteos: item.conteos,
      porcentajeAfectacion: item.porcentajeAfectacion,
      ultimaActualizacion: item.ultimaActualizacion,
      onSelectForMap: onSelectForMap,
      tileKey: Key('browse-tile-sector-${item.id}'),
      clock: clock,
    );
  }

  final SearchResultLevel nivel;
  final int id;
  final String nombre;
  final String? tipoLugar;
  final String? subtitle;
  final CellStatus estado;
  final AggregatedCounts conteos;
  final double porcentajeAfectacion;
  final DateTime? ultimaActualizacion;
  final VoidCallback onSelectForMap;
  final VoidCallback? onDescend;
  final Key? tileKey;
  final Key? mapButtonKey;
  final DateTime Function()? clock;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final palette =
        theme.extension<BumpoelecStatusPalette>() ??
        BumpoelecTheme.statusPalette(theme.brightness);
    final visual = palette.byKey(estado.apiValue);
    final nowUtc = (clock ?? DateTime.now)().toUtc();

    final cleanTipoLugar = tipoLugar?.trim();
    final levelText =
        nivel == SearchResultLevel.sector &&
            cleanTipoLugar != null &&
            cleanTipoLugar.isNotEmpty
        ? '${nivel.labelEs} · $cleanTipoLugar'
        : nivel.labelEs;
    final affectedText = MapFormatters.formatAffectedPercentage(
      porcentajeAfectacion,
    );
    final updatedText =
        (conteos.celdasConDatos == 0 || ultimaActualizacion == null)
        ? 'Sin datos'
        : MapFormatters.formatLastUpdated(ultimaActualizacion, nowUtc: nowUtc);

    final primaryAction = onDescend ?? onSelectForMap;
    final semanticLabel = onDescend != null
        ? 'Explorar $nombre, $levelText, estado ${visual.label}, afectación $affectedText'
        : 'Ver $nombre en el mapa, $levelText, estado ${visual.label}, afectación $affectedText';

    return Material(
      color: colorScheme.surfaceContainerHighest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colorScheme.outline.withValues(alpha: 0.45)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Semantics(
              label: semanticLabel,
              button: true,
              child: InkWell(
                key: tileKey,
                onTap: primaryAction,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              nombre,
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: colorScheme.onSurface,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: colorScheme.primaryContainer,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                levelText,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onPrimaryContainer,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (subtitle != null && subtitle!.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            subtitle!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _StatusChip(visual: visual),
                            Text(
                              'Afectación: $affectedText',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colorScheme.onSurface,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Actualización: $updatedText',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            _CountSummaryText(
                              label: 'Confirmados',
                              value: conteos.sinLuzConfirmado,
                            ),
                            _CountSummaryText(
                              label: 'Probables',
                              value: conteos.sinLuzProbable,
                            ),
                            _CountSummaryText(
                              label: 'Con luz',
                              value: conteos.conLuz,
                            ),
                            _CountSummaryText(
                              label: 'Celdas con datos',
                              value: conteos.celdasConDatos,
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
          if (onDescend != null) ...[
            Semantics(
              label: 'Ver $nombre en el mapa',
              button: true,
              child: IconButton(
                key: mapButtonKey,
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                tooltip: 'Ver en el mapa',
                onPressed: onSelectForMap,
                icon: Icon(Icons.map_outlined, color: colorScheme.primary),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Icon(
                Icons.chevron_right,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ] else
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: Icon(Icons.place_outlined, color: colorScheme.primary),
            ),
        ],
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.visual});

  final ElectricalStatusVisual visual;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: visual.badgeBgColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: visual.borderColor.withValues(alpha: 0.7)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(visual.icon, size: 14, color: visual.badgeFgColor),
          const SizedBox(width: 5),
          Text(
            visual.label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: visual.badgeFgColor,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _CountSummaryText extends StatelessWidget {
  const _CountSummaryText({required this.label, required this.value});

  final String label;
  final int value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Text(
      '$label: $value',
      style: theme.textTheme.labelSmall?.copyWith(
        color: colorScheme.onSurfaceVariant,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}
