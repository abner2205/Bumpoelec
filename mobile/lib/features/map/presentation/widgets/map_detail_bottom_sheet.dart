import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_formatters.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart'
    show SearchResultLevel, formatHierarchySubtitle;
import 'package:material_ui/material_ui.dart';

/// Panel inferior único (no apilable) y deslizable/cerrable para inspeccionar
/// territorios administrativos, celdas H3 e infraestructura OpenInfraMap
/// (RF-09.1, RF-09.2, RF-10.4, RF-10.5).
class MapDetailBottomSheet extends StatelessWidget {
  const MapDetailBottomSheet({
    super.key,
    required this.selection,
    required this.canReportDirectly,
    this.reportActionHint,
    required this.onClose,
    required this.onReport,
    required this.onZoomToReport,
    required this.maxHeight,
    this.maxWidth = 560,
    this.clock,
  });

  final MapSelection selection;
  final bool canReportDirectly;
  final String? reportActionHint;
  final VoidCallback onClose;
  final VoidCallback onReport;
  final VoidCallback onZoomToReport;
  final double maxHeight;
  final double maxWidth;
  final DateTime Function()? clock;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final palette =
        theme.extension<BumpoelecStatusPalette>() ??
        BumpoelecTheme.statusPalette(theme.brightness);
    final nowUtc = (clock ?? DateTime.now)().toUtc();

    return GestureDetector(
      onVerticalDragEnd: (details) {
        final velocity = details.primaryVelocity;
        if (velocity != null && velocity > 250) {
          onClose();
        }
      },
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight, maxWidth: maxWidth),
        child: Material(
          key: const Key('map-detail-bottom-sheet'),
          color: colorScheme.surface,
          elevation: 8,
          shape: RoundedRectangleBorder(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
            side: BorderSide(color: colorScheme.outline.withValues(alpha: 0.35)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 6),
                    decoration: BoxDecoration(
                      color: colorScheme.outline.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildBody(
                          context,
                          theme,
                          colorScheme,
                          palette,
                          nowUtc,
                        ),
                        if (selection.secondaryInfrastructure != null) ...[
                          const SizedBox(height: 10),
                          _SecondaryInfrastructureCard(
                            item: selection.secondaryInfrastructure!,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                ..._buildActionSection(context, theme, colorScheme),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    ThemeData theme,
    ColorScheme colorScheme,
    BumpoelecStatusPalette palette,
    DateTime nowUtc,
  ) {
    return switch (selection) {
      final AdminTerritorySelection s => _buildAdminBody(
        theme: theme,
        colorScheme: colorScheme,
        palette: palette,
        selection: s,
        nowUtc: nowUtc,
      ),
      final H3Res7Selection s => _buildH3Res7Body(
        theme: theme,
        colorScheme: colorScheme,
        palette: palette,
        selection: s,
        nowUtc: nowUtc,
      ),
      final H3Res8Selection s => _buildH3Res8Body(
        theme: theme,
        colorScheme: colorScheme,
        palette: palette,
        selection: s,
        nowUtc: nowUtc,
      ),
      final InfrastructureSelection s => _buildInfrastructureBody(
        theme: theme,
        colorScheme: colorScheme,
        selection: s,
      ),
      final SearchTerritorySelection s => _buildSearchTerritoryBody(
        theme: theme,
        colorScheme: colorScheme,
        palette: palette,
        selection: s,
        nowUtc: nowUtc,
      ),
    };
  }

  Widget _buildHeader(
    ThemeData theme,
    ColorScheme colorScheme, {
    required String title,
    String? subtitle,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colorScheme.onSurface,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        IconButton(
          key: const Key('bottom-sheet-close-button'),
          tooltip: 'Cerrar panel',
          visualDensity: VisualDensity.compact,
          onPressed: onClose,
          icon: Icon(Icons.close, color: colorScheme.onSurface),
        ),
      ],
    );
  }

  Widget _buildAdminBody({
    required ThemeData theme,
    required ColorScheme colorScheme,
    required BumpoelecStatusPalette palette,
    required AdminTerritorySelection selection,
    required DateTime nowUtc,
  }) {
    final title = MapFormatters.formatTerritoryTitle(
      level: selection.level,
      id: selection.pcode,
      nombre: selection.nombre,
      pcode: selection.pcode,
    );
    final subtitle = '${_adminLevelLabel(selection.level)} · ${selection.pcode}';
    final updatedText = MapFormatters.formatLastUpdated(
      selection.ultimaActualizacion,
      nowUtc: nowUtc,
    );
    final affectedText = MapFormatters.formatAffectedPercentage(
      selection.porcentajeAfectacion,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHeader(theme, colorScheme, title: title, subtitle: subtitle),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _StatusBadge(visual: palette.byKey(selection.estado.apiValue)),
            Text(
              'Afectación: $affectedText',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _MetricLine(
          icon: Icons.schedule,
          label: 'Última actualización',
          value: updatedText,
        ),
        const SizedBox(height: 8),
        _CountsWrap(conteos: selection.conteos),
      ],
    );
  }

  Widget _buildH3Res7Body({
    required ThemeData theme,
    required ColorScheme colorScheme,
    required BumpoelecStatusPalette palette,
    required H3Res7Selection selection,
    required DateTime nowUtc,
  }) {
    final item = selection.item;
    final title = 'Zona H3 · ${item.id}';
    final updatedText = MapFormatters.formatLastUpdated(
      item.ultimaActualizacion,
      nowUtc: nowUtc,
    );
    final affectedText = MapFormatters.formatAffectedPercentage(
      item.porcentajeAfectacion,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHeader(theme, colorScheme, title: title),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _StatusBadge(visual: palette.byKey(item.estado.apiValue)),
            Text(
              'Afectación: $affectedText',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _MetricLine(
          icon: Icons.schedule,
          label: 'Última actualización',
          value: updatedText,
        ),
        const SizedBox(height: 8),
        _CountsWrap(conteos: item.conteos),
      ],
    );
  }

  Widget _buildH3Res8Body({
    required ThemeData theme,
    required ColorScheme colorScheme,
    required BumpoelecStatusPalette palette,
    required H3Res8Selection selection,
    required DateTime nowUtc,
  }) {
    final item = selection.item;
    final title = MapFormatters.formatTerritoryTitle(
      level: MapLevel.h3Res8,
      id: item.id,
    );
    final updatedText = MapFormatters.formatLastUpdated(
      item.ultimaActualizacion,
      nowUtc: nowUtc,
    );
    final resolutionText = MapFormatters.formatResolutionOrigin(
      item.origenResolucion,
    );
    final franjaText = MapFormatters.formatFranjaHabitual(
      item.franjaHabitualPredominante,
    );
    final estimatedText = MapFormatters.formatEstimatedHours(
      item.tiempoEstimadoMediana,
      item.tiempoEstimadoMuestras,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHeader(theme, colorScheme, title: title),
        const SizedBox(height: 8),
        _StatusBadge(visual: palette.byKey(item.estado.apiValue)),
        const SizedBox(height: 8),
        _MetricLine(
          icon: Icons.schedule,
          label: 'Última actualización',
          value: updatedText,
        ),
        if (item.estado == CellStatus.conLuz && resolutionText != null) ...[
          const SizedBox(height: 6),
          _MetricLine(
            icon: Icons.verified_outlined,
            label: 'Resolución',
            value: resolutionText,
          ),
        ],
        if (item.estado.isOutage) ...[
          const SizedBox(height: 6),
          _MetricLine(
            icon: Icons.people_outline,
            label: 'Reportes en el episodio',
            value: '${item.reportesEpisodioCount}',
          ),
          if (franjaText != null) ...[
            const SizedBox(height: 6),
            _MetricLine(
              icon: Icons.wb_twilight,
              label: 'Franja habitual',
              value: franjaText,
            ),
          ],
          if (estimatedText != null) ...[
            const SizedBox(height: 6),
            _MetricLine(
              icon: Icons.timelapse,
              label: 'Tiempo estimado',
              value: estimatedText,
            ),
          ],
          if (item.expiracionTtl != null) ...[
            const SizedBox(height: 6),
            _MetricLine(
              icon: Icons.timer_outlined,
              label: 'Auto-restablecimiento',
              value: MapFormatters.formatTtlVet(item.expiracionTtl!, nowUtc),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildInfrastructureBody({
    required ThemeData theme,
    required ColorScheme colorScheme,
    required InfrastructureSelection selection,
  }) {
    final item = selection.item;
    final kindLabel = _infraKindLabel(item.tipo);
    final title = item.nombre ?? kindLabel;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHeader(
          theme,
          colorScheme,
          title: title,
          subtitle: item.nombre != null ? kindLabel : null,
        ),
        const SizedBox(height: 8),
        if (item.voltaje != null) ...[
          _MetricLine(
            icon: Icons.flash_on,
            label: 'Voltaje',
            value: item.voltaje!,
          ),
          const SizedBox(height: 6),
        ],
        if (item.operador != null) ...[
          _MetricLine(
            icon: Icons.business,
            label: 'Operador',
            value: item.operador!,
          ),
          const SizedBox(height: 6),
        ],
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            'Capa referencial OpenInfraMap / OpenStreetMap. No indica por sí sola el estado del servicio eléctrico.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSearchTerritoryBody({
    required ThemeData theme,
    required ColorScheme colorScheme,
    required BumpoelecStatusPalette palette,
    required SearchTerritorySelection selection,
    required DateTime nowUtc,
  }) {
    final cleanTipoLugar = selection.tipoLugar?.trim();
    final levelLabel =
        selection.nivel == SearchResultLevel.sector &&
            cleanTipoLugar != null &&
            cleanTipoLugar.isNotEmpty
        ? '${selection.nivel.labelEs} · $cleanTipoLugar'
        : selection.nivel.labelEs;
    final hierarchySubtitle = formatHierarchySubtitle(
      nivel: selection.nivel,
      nombre: selection.nombre,
      parroquiaNombre: selection.parroquiaNombre,
      municipioNombre: selection.municipioNombre,
      estadoNombre: selection.estadoNombre,
    );
    final subtitle = hierarchySubtitle != null
        ? '$levelLabel · $hierarchySubtitle'
        : levelLabel;
    final updatedText =
        (selection.conteos.celdasConDatos == 0 ||
            selection.ultimaActualizacion == null)
        ? 'Sin datos'
        : MapFormatters.formatLastUpdated(
            selection.ultimaActualizacion,
            nowUtc: nowUtc,
          );
    final affectedText = MapFormatters.formatAffectedPercentage(
      selection.porcentajeAfectacion,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHeader(
          theme,
          colorScheme,
          title: selection.nombre,
          subtitle: subtitle,
        ),
        if (selection.isOffline) ...[
          const SizedBox(height: 6),
          Container(
            key: const Key('search-selection-offline-notice'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: palette.sinLuzProbable.badgeBgColor,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: palette.sinLuzProbable.borderColor.withValues(
                  alpha: 0.65,
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.cloud_off_outlined,
                  size: 16,
                  color: palette.sinLuzProbable.badgeFgColor,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    selection.cachedSavedAt != null
                        ? MapFormatters.formatOfflineFreshness(
                            nowUtc.difference(
                              selection.cachedSavedAt!.toUtc(),
                            ),
                            staleWarningThreshold: const Duration(hours: 12),
                          ).label
                        : 'Sin conexión · Datos guardados',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: palette.sinLuzProbable.badgeFgColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _StatusBadge(visual: palette.byKey(selection.estado.apiValue)),
            Text(
              'Afectación: $affectedText',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _MetricLine(
          icon: Icons.schedule,
          label: 'Última actualización',
          value: updatedText,
        ),
        const SizedBox(height: 8),
        _CountsWrap(conteos: selection.conteos),
      ],
    );
  }

  List<Widget> _buildActionSection(
    BuildContext context,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final current = selection;
    final isReportableDirectly =
        current is H3Res8Selection ||
        (current is AdminTerritorySelection &&
            current.level == MapLevel.parroquia) ||
        (current is SearchTerritorySelection &&
            (current.nivel == SearchResultLevel.sector ||
                current.nivel == SearchResultLevel.parroquia));

    if (isReportableDirectly) {
      return [
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const Key('report-zone-button'),
          onPressed: canReportDirectly ? onReport : null,
          icon: const Icon(Icons.bolt),
          label: const Text('Reportar en esta zona'),
        ),
        if (!canReportDirectly && reportActionHint != null) ...[
          const SizedBox(height: 6),
          Text(
            reportActionHint!,
            key: const Key('report-action-hint'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ];
    }

    final isZoomableToReport =
        current is H3Res7Selection ||
        (current is AdminTerritorySelection &&
            (current.level == MapLevel.estado ||
                current.level == MapLevel.municipio)) ||
        (current is SearchTerritorySelection &&
            (current.nivel == SearchResultLevel.estado ||
                current.nivel == SearchResultLevel.municipio));

    if (isZoomableToReport) {
      return [
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const Key('zoom-to-report-button'),
          onPressed: onZoomToReport,
          icon: const Icon(Icons.zoom_in),
          label: const Text('Acercar para reportar'),
        ),
      ];
    }

    return const [];
  }

  static String _adminLevelLabel(MapLevel level) {
    return switch (level) {
      MapLevel.estado => 'Estado',
      MapLevel.municipio => 'Municipio',
      MapLevel.parroquia => 'Parroquia',
      MapLevel.h3Res7 => 'Zona H3',
      MapLevel.h3Res8 => 'Sector H3',
    };
  }

  static String _infraKindLabel(InfrastructureKind tipo) {
    return switch (tipo) {
      InfrastructureKind.substation => 'Subestación',
      InfrastructureKind.line => 'Línea de transmisión',
    };
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.visual});

  final ElectricalStatusVisual visual;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: visual.badgeBgColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: visual.borderColor.withValues(alpha: 0.7)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(visual.icon, size: 15, color: visual.badgeFgColor),
          const SizedBox(width: 6),
          Text(
            visual.label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: visual.badgeFgColor,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricLine extends StatelessWidget {
  const _MetricLine({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 16, color: colorScheme.onSurfaceVariant),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '$label: ',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                TextSpan(
                  text: value,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _CountsWrap extends StatelessWidget {
  const _CountsWrap({required this.conteos});

  final AggregatedCounts conteos;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        _CountPill(label: 'Confirmados', count: conteos.sinLuzConfirmado),
        _CountPill(label: 'Probables', count: conteos.sinLuzProbable),
        _CountPill(label: 'Con luz', count: conteos.conLuz),
        _CountPill(label: 'Celdas con datos', count: conteos.celdasConDatos),
      ],
    );
  }
}

class _CountPill extends StatelessWidget {
  const _CountPill({required this.label, required this.count});

  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '$label: $count',
        style: theme.textTheme.labelSmall?.copyWith(
          color: colorScheme.onSurface,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _SecondaryInfrastructureCard extends StatelessWidget {
  const _SecondaryInfrastructureCard({required this.item});

  final InfrastructureItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final kindLabel = MapDetailBottomSheet._infraKindLabel(item.tipo);
    final title = item.nombre != null ? '$kindLabel · ${item.nombre}' : kindLabel;

    final details = <String>[
      if (item.voltaje != null) 'Voltaje: ${item.voltaje}',
      if (item.operador != null) 'Operador: ${item.operador}',
    ];

    return Container(
      key: const Key('secondary-infrastructure-card'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colorScheme.outline.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.electrical_services, size: 18, color: colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Referencia OpenInfraMap',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  title,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (details.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    details.join(' · '),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
