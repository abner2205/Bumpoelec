import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart';
import 'package:material_ui/material_ui.dart';

/// Sección accesible para listar, reutilizar y depurar hasta `10` búsquedas y
/// territorios recientes guardados localmente (`RF-02.2`, `RF-05.3`, `RF-09.1`,
/// `RF-09.2`).
class RecentSearchesSection extends StatelessWidget {
  const RecentSearchesSection({
    super.key,
    required this.recents,
    required this.onSelectQuery,
    required this.onSelectTerritory,
    required this.onRemoveAt,
    required this.onClearAll,
  });

  final List<RecentSearchEntry> recents;
  final ValueChanged<RecentQueryEntry> onSelectQuery;
  final ValueChanged<RecentTerritoryEntry> onSelectTerritory;
  final ValueChanged<int> onRemoveAt;
  final VoidCallback onClearAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Búsquedas recientes',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: colorScheme.onSurface,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (recents.isNotEmpty)
              Semantics(
                label: 'Limpiar historial de búsquedas recientes',
                button: true,
                child: TextButton(
                  key: const Key('clear-recents-button'),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    foregroundColor: colorScheme.primary,
                  ),
                  onPressed: onClearAll,
                  child: const Text('Limpiar historial'),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (recents.isEmpty)
          Container(
            key: const Key('empty-recents-notice'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: colorScheme.outline.withValues(alpha: 0.35),
              ),
            ),
            child: Text(
              'No tienes búsquedas recientes. Escribe al menos 2 caracteres para buscar o explora por estado.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < recents.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                _RecentEntryTile(
                  index: i,
                  entry: recents[i],
                  onTap: () {
                    switch (recents[i]) {
                      case final RecentQueryEntry queryEntry:
                        onSelectQuery(queryEntry);
                      case final RecentTerritoryEntry territoryEntry:
                        onSelectTerritory(territoryEntry);
                    }
                  },
                  onRemove: () => onRemoveAt(i),
                ),
              ],
            ],
          ),
      ],
    );
  }
}

class _RecentEntryTile extends StatelessWidget {
  const _RecentEntryTile({
    required this.index,
    required this.entry,
    required this.onTap,
    required this.onRemove,
  });

  final int index;
  final RecentSearchEntry entry;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final String title;
    final String subtitle;
    final IconData icon;
    final String semanticDescription;

    switch (entry) {
      case final RecentQueryEntry queryEntry:
        title = queryEntry.query;
        subtitle = 'Consulta reciente';
        icon = Icons.history;
        semanticDescription = 'Buscar nuevamente $title';
      case final RecentTerritoryEntry territoryEntry:
        title = territoryEntry.nombre;
        final hierarchy = formatHierarchySubtitle(
          nivel: territoryEntry.nivel,
          nombre: territoryEntry.nombre,
          parroquiaNombre: territoryEntry.parroquiaNombre,
          municipioNombre: territoryEntry.municipioNombre,
          estadoNombre: territoryEntry.estadoNombre,
        );
        final tipo = territoryEntry.tipoLugar?.trim();
        final levelPart =
            territoryEntry.nivel == SearchResultLevel.sector &&
                tipo != null &&
                tipo.isNotEmpty
            ? '${territoryEntry.nivel.labelEs} · $tipo'
            : territoryEntry.nivel.labelEs;
        subtitle = hierarchy == null ? levelPart : '$levelPart · $hierarchy';
        icon = Icons.place_outlined;
        semanticDescription = 'Ver $title ($subtitle) en el mapa';
    }

    return Material(
      color: colorScheme.surfaceContainerHighest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: colorScheme.outline.withValues(alpha: 0.35)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              label: semanticDescription,
              button: true,
              child: InkWell(
                key: Key('recent-item-$index'),
                onTap: onTap,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          icon,
                          size: 20,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                title,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: colorScheme.onSurface,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                subtitle,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          Semantics(
            label: 'Eliminar $title de recientes',
            button: true,
            child: IconButton(
              key: Key('remove-recent-$index'),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              tooltip: 'Eliminar reciente',
              onPressed: onRemove,
              icon: Icon(Icons.close, color: colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}
