import 'dart:async';
import 'dart:math' as math;

import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart';
import 'package:bumpoelec_mobile/features/sectors/presentation/sectors_view_model.dart';
import 'package:bumpoelec_mobile/features/sectors/presentation/widgets/recent_searches_section.dart';
import 'package:bumpoelec_mobile/features/sectors/presentation/widgets/sector_result_tile.dart';
import 'package:material_ui/material_ui.dart';

/// Selección emitida por [SectorsSearchSheet] sin exigir `pcode` obligatorio
/// ni exponer coordenadas GPS o `device_id` (`RF-06.1`).
@immutable
class SectorSheetSelection {
  const SectorSheetSelection({
    required this.nivel,
    required this.id,
    required this.nombre,
    this.tipoLugar,
    this.esPoligono,
    this.estadoId,
    this.estadoNombre,
    this.municipioId,
    this.municipioNombre,
    this.parroquiaId,
    this.parroquiaNombre,
    required this.estado,
    required this.conteos,
    required this.porcentajeAfectacion,
    this.ultimaActualizacion,
    this.centroide,
    this.isOffline = false,
    this.cachedAt,
  });

  factory SectorSheetSelection.fromSearchItem(
    SectorSearchItem item, {
    bool isOffline = false,
    DateTime? cachedAt,
  }) {
    return SectorSheetSelection(
      nivel: item.nivel,
      id: item.id,
      nombre: item.nombre,
      tipoLugar: item.tipoLugar,
      esPoligono: item.esPoligono,
      estadoId: item.estadoId,
      estadoNombre: item.estadoNombre,
      municipioId: item.municipioId,
      municipioNombre: item.municipioNombre,
      parroquiaId: item.parroquiaId,
      parroquiaNombre: item.parroquiaNombre,
      estado: item.estado,
      conteos: item.conteos,
      porcentajeAfectacion: item.porcentajeAfectacion,
      ultimaActualizacion: item.ultimaActualizacion,
      centroide: item.centroide,
      isOffline: isOffline,
      cachedAt: cachedAt,
    );
  }

  factory SectorSheetSelection.fromEstado(
    TerritorialEstadoSummary item, {
    bool isOffline = false,
    DateTime? cachedAt,
  }) {
    return SectorSheetSelection(
      nivel: SearchResultLevel.estado,
      id: item.id,
      nombre: item.nombre,
      estadoId: item.id,
      estadoNombre: item.nombre,
      estado: item.estado,
      conteos: item.conteos,
      porcentajeAfectacion: item.porcentajeAfectacion,
      ultimaActualizacion: item.ultimaActualizacion,
      centroide: item.centroide,
      isOffline: isOffline,
      cachedAt: cachedAt,
    );
  }

  factory SectorSheetSelection.fromMunicipio(
    TerritorialMunicipioSummary item, {
    String? estadoNombre,
    bool isOffline = false,
    DateTime? cachedAt,
  }) {
    return SectorSheetSelection(
      nivel: SearchResultLevel.municipio,
      id: item.id,
      nombre: item.nombre,
      estadoId: item.estadoId,
      estadoNombre: estadoNombre,
      municipioId: item.id,
      municipioNombre: item.nombre,
      estado: item.estado,
      conteos: item.conteos,
      porcentajeAfectacion: item.porcentajeAfectacion,
      ultimaActualizacion: item.ultimaActualizacion,
      centroide: item.centroide,
      isOffline: isOffline,
      cachedAt: cachedAt,
    );
  }

  factory SectorSheetSelection.fromParroquia(
    TerritorialParroquiaSummary item, {
    String? municipioNombre,
    String? estadoNombre,
    bool isOffline = false,
    DateTime? cachedAt,
  }) {
    return SectorSheetSelection(
      nivel: SearchResultLevel.parroquia,
      id: item.id,
      nombre: item.nombre,
      estadoId: item.estadoId,
      estadoNombre: estadoNombre,
      municipioId: item.municipioId,
      municipioNombre: municipioNombre,
      parroquiaId: item.id,
      parroquiaNombre: item.nombre,
      estado: item.estado,
      conteos: item.conteos,
      porcentajeAfectacion: item.porcentajeAfectacion,
      ultimaActualizacion: item.ultimaActualizacion,
      centroide: item.centroide,
      isOffline: isOffline,
      cachedAt: cachedAt,
    );
  }

  factory SectorSheetSelection.fromSector(
    SectorItem item, {
    bool isOffline = false,
    DateTime? cachedAt,
  }) {
    return SectorSheetSelection(
      nivel: SearchResultLevel.sector,
      id: item.id,
      nombre: item.nombre,
      tipoLugar: item.tipoLugar,
      esPoligono: item.esPoligono,
      estadoId: item.estadoId,
      estadoNombre: item.estadoNombre,
      municipioId: item.municipioId,
      municipioNombre: item.municipioNombre,
      parroquiaId: item.parroquiaId,
      parroquiaNombre: item.parroquiaNombre,
      estado: item.estado,
      conteos: item.conteos,
      porcentajeAfectacion: item.porcentajeAfectacion,
      ultimaActualizacion: item.ultimaActualizacion,
      centroide: item.centroide,
      isOffline: isOffline,
      cachedAt: cachedAt,
    );
  }

  factory SectorSheetSelection.fromRecentTerritory(
    RecentTerritoryEntry entry, {
    bool isOffline = false,
    DateTime? cachedAt,
  }) {
    return SectorSheetSelection(
      nivel: entry.nivel,
      id: entry.id,
      nombre: entry.nombre,
      tipoLugar: entry.tipoLugar,
      estadoId: entry.estadoId,
      estadoNombre: entry.estadoNombre,
      municipioId: entry.municipioId,
      municipioNombre: entry.municipioNombre,
      parroquiaId: entry.parroquiaId,
      parroquiaNombre: entry.parroquiaNombre,
      estado: CellStatus.sinDatos,
      conteos: const AggregatedCounts(
        sinLuzConfirmado: 0,
        sinLuzProbable: 0,
        conLuz: 0,
        celdasConDatos: 0,
      ),
      porcentajeAfectacion: 0,
      centroide: entry.centroide,
      isOffline: isOffline,
      cachedAt: cachedAt ?? entry.usedAt,
    );
  }

  final SearchResultLevel nivel;
  final int id;
  final String nombre;
  final String? tipoLugar;
  final bool? esPoligono;
  final int? estadoId;
  final String? estadoNombre;
  final int? municipioId;
  final String? municipioNombre;
  final int? parroquiaId;
  final String? parroquiaNombre;
  final CellStatus estado;
  final AggregatedCounts conteos;
  final double porcentajeAfectacion;
  final DateTime? ultimaActualizacion;
  final GeoPoint? centroide;
  final bool isOffline;
  final DateTime? cachedAt;
}

/// Hoja modal accesible (WCAG AA) para búsqueda difusa de sectores y
/// navegación jerárquica territorial (`RF-01.3`, `RF-02.1`–`02.5`,
/// `RF-03.3`–`03.4`, `RF-04.2`–`04.4`, `RF-05.2`–`05.3`, `RF-09.1`–`09.3`).
class SectorsSearchSheet extends StatefulWidget {
  const SectorsSearchSheet({
    super.key,
    required this.viewModel,
    this.onSelectTerritory,
    this.onReportInParroquia,
    this.onClose,
    this.maxHeight,
    this.maxWidth = 560,
    this.clock,
  });

  final SectorsViewModel viewModel;
  final ValueChanged<SectorSheetSelection>? onSelectTerritory;
  final ValueChanged<TerritorialParroquiaSummary>? onReportInParroquia;
  final VoidCallback? onClose;
  final double? maxHeight;
  final double maxWidth;
  final DateTime Function()? clock;

  @override
  State<SectorsSearchSheet> createState() => _SectorsSearchSheetState();
}

class _SectorsSearchSheetState extends State<SectorsSearchSheet> {
  // Instanciados fuera de LayoutBuilder para preservar texto y foco en rotación
  // o cambios de tamaño / split-screen (RF-01.3).
  late final TextEditingController _searchController;
  late final FocusNode _searchFocusNode;
  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(
      text: widget.viewModel.state.rawQuery,
    );
    _searchFocusNode = FocusNode();
    _scrollController = ScrollController();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(widget.viewModel.onSheetOpened());
      }
    });
  }

  @override
  void didUpdateWidget(covariant SectorsSearchSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewModel != widget.viewModel) {
      _syncSearchController(widget.viewModel.state.rawQuery);
    }
  }

  @override
  void dispose() {
    widget.viewModel.onSheetClosed();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _syncSearchController(String targetText) {
    if (_searchController.text == targetText) return;
    _searchController.value = TextEditingValue(
      text: targetText,
      selection: TextSelection.collapsed(offset: targetText.length),
    );
  }

  void _selectSearchResult(SectorSearchItem item, SectorsUiState state) {
    unawaited(widget.viewModel.recordRecentFromSearchItem(item));
    widget.onSelectTerritory?.call(
      SectorSheetSelection.fromSearchItem(
        item,
        isOffline: state.searchIsOffline,
        cachedAt: state.searchCachedAt,
      ),
    );
  }

  void _selectRecentTerritory(RecentTerritoryEntry entry, SectorsUiState state) {
    unawaited(
      widget.viewModel.recordRecentTerritory(
        RecentTerritoryEntry(
          nivel: entry.nivel,
          id: entry.id,
          nombre: entry.nombre,
          tipoLugar: entry.tipoLugar,
          parroquiaId: entry.parroquiaId,
          parroquiaNombre: entry.parroquiaNombre,
          municipioId: entry.municipioId,
          municipioNombre: entry.municipioNombre,
          estadoId: entry.estadoId,
          estadoNombre: entry.estadoNombre,
          centroide: entry.centroide,
          usedAt: (widget.clock ?? DateTime.now)().toUtc(),
        ),
      ),
    );
    widget.onSelectTerritory?.call(
      SectorSheetSelection.fromRecentTerritory(
        entry,
        isOffline: state.searchIsOffline || state.browseIsOffline,
      ),
    );
  }

  void _selectEstadoForMap(
    TerritorialEstadoSummary estado,
    SectorsUiState state,
  ) {
    unawaited(widget.viewModel.recordRecentFromEstado(estado));
    widget.onSelectTerritory?.call(
      SectorSheetSelection.fromEstado(
        estado,
        isOffline: state.browseIsOffline,
        cachedAt: state.browseCachedAt,
      ),
    );
  }

  void _selectMunicipioForMap(
    TerritorialMunicipioSummary municipio,
    SectorsUiState state,
  ) {
    unawaited(widget.viewModel.recordRecentFromMunicipio(municipio));
    widget.onSelectTerritory?.call(
      SectorSheetSelection.fromMunicipio(
        municipio,
        estadoNombre: state.selectedEstado?.nombre,
        isOffline: state.browseIsOffline,
        cachedAt: state.browseCachedAt,
      ),
    );
  }

  void _selectParroquiaForMap(
    TerritorialParroquiaSummary parroquia,
    SectorsUiState state,
  ) {
    unawaited(widget.viewModel.recordRecentFromParroquia(parroquia));
    widget.onSelectTerritory?.call(
      SectorSheetSelection.fromParroquia(
        parroquia,
        municipioNombre: state.selectedMunicipio?.nombre,
        estadoNombre: state.selectedEstado?.nombre,
        isOffline: state.browseIsOffline,
        cachedAt: state.browseCachedAt,
      ),
    );
  }

  void _selectSectorForMap(SectorItem sector, SectorsUiState state) {
    unawaited(widget.viewModel.recordRecentFromSector(sector));
    widget.onSelectTerritory?.call(
      SectorSheetSelection.fromSector(
        sector,
        isOffline: state.browseIsOffline,
        cachedAt: state.browseCachedAt,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.viewModel,
      builder: (context, _) {
        final state = widget.viewModel.state;
        _syncSearchController(state.rawQuery);

        final theme = Theme.of(context);
        final colorScheme = theme.colorScheme;
        final palette =
            theme.extension<BumpoelecStatusPalette>() ??
            BumpoelecTheme.statusPalette(theme.brightness);
        final mediaQuery = MediaQuery.of(context);
        final bottomInset = mediaQuery.viewInsets.bottom;
        final availableViewportHeight = math.max(
          160.0,
          mediaQuery.size.height - bottomInset,
        );
        final desiredMaxHeight =
            widget.maxHeight ?? (mediaQuery.size.height * 0.88);
        final effectiveMaxHeight = math.min(
          desiredMaxHeight,
          availableViewportHeight,
        );

        return Padding(
          padding: EdgeInsets.only(bottom: bottomInset),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: effectiveMaxHeight,
              maxWidth: widget.maxWidth,
            ),
            child: Material(
              key: const Key('sectors-search-sheet'),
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
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final horizontalPadding = constraints.maxWidth < 360
                        ? 12.0
                        : 16.0;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildSheetHeader(
                          theme: theme,
                          colorScheme: colorScheme,
                          horizontalPadding: horizontalPadding,
                        ),
                        Flexible(
                          child: NotificationListener<ScrollNotification>(
                            onNotification: (notification) {
                              if (notification is OverscrollNotification &&
                                  notification.overscroll > 0 &&
                                  notification.metrics.axis == Axis.vertical &&
                                  state.mode == SectorsSheetMode.search &&
                                  state.searchResults.hasMore &&
                                  !state.isLoadingMore &&
                                  state.loadMoreError == null) {
                                unawaited(widget.viewModel.loadNextPage());
                              }
                              return false;
                            },
                            child: CustomScrollView(
                              key: const Key('sectors-sheet-scroll-view'),
                              controller: _scrollController,
                              shrinkWrap: true,
                              slivers: [
                                SliverPadding(
                                  padding: EdgeInsets.fromLTRB(
                                    horizontalPadding,
                                    4,
                                    horizontalPadding,
                                    16,
                                  ),
                                  sliver: SliverMainAxisGroup(
                                    slivers: [
                                      SliverToBoxAdapter(
                                        child: _ModeSwitcher(
                                          activeMode: state.mode,
                                          onSelectMode: (mode) => unawaited(
                                            widget.viewModel.setMode(mode),
                                          ),
                                        ),
                                      ),
                                      const SliverToBoxAdapter(
                                        child: SizedBox(height: 12),
                                      ),
                                      if (state.mode == SectorsSheetMode.search)
                                        ..._buildSearchSlivers(
                                          context: context,
                                          theme: theme,
                                          colorScheme: colorScheme,
                                          palette: palette,
                                          state: state,
                                        )
                                      else
                                        ..._buildBrowseSlivers(
                                          context: context,
                                          theme: theme,
                                          colorScheme: colorScheme,
                                          palette: palette,
                                          state: state,
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSheetHeader({
    required ThemeData theme,
    required ColorScheme colorScheme,
    required double horizontalPadding,
  }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(horizontalPadding, 8, horizontalPadding, 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.only(bottom: 6),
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
                  'Buscar sectores',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (widget.onClose != null)
                Semantics(
                  label: 'Cerrar buscador de sectores',
                  button: true,
                  child: IconButton(
                    key: const Key('sectors-sheet-close-button'),
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    tooltip: 'Cerrar',
                    onPressed: widget.onClose,
                    icon: Icon(Icons.close, color: colorScheme.onSurface),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _buildSearchSlivers({
    required BuildContext context,
    required ThemeData theme,
    required ColorScheme colorScheme,
    required BumpoelecStatusPalette palette,
    required SectorsUiState state,
  }) {
    final slivers = <Widget>[
      SliverToBoxAdapter(
        child: _buildSearchField(theme: theme, colorScheme: colorScheme, state: state, palette: palette),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: 12)),
    ];

    if (state.shouldShowRecents) {
      slivers.add(
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Escribe al menos 2 caracteres para buscar por nombre.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              RecentSearchesSection(
                recents: state.recents,
                onSelectQuery: (entry) =>
                    unawaited(widget.viewModel.selectRecentQuery(entry)),
                onSelectTerritory: (entry) =>
                    _selectRecentTerritory(entry, state),
                onRemoveAt: (index) =>
                    unawaited(widget.viewModel.removeRecentAt(index)),
                onClearAll: () => unawaited(widget.viewModel.clearRecents()),
              ),
            ],
          ),
        ),
      );
      return slivers;
    }

    if (state.searchIsOffline) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _NoticeBanner(
              bannerKey: const Key('sectors-search-offline-banner'),
              retryButtonKey: const Key('sectors-search-offline-retry-button'),
              icon: Icons.cloud_off_outlined,
              message: state.searchNotice ?? SectorErrorMessages.network,
              backgroundColor: palette.sinLuzProbable.badgeBgColor,
              foregroundColor: palette.sinLuzProbable.badgeFgColor,
              borderColor: palette.sinLuzProbable.borderColor,
              onRetry: () =>
                  unawaited(widget.viewModel.retrySearch(forceRefresh: true)),
            ),
          ),
        ),
      );
    }

    if (state.isSearching) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 10),
                Text(
                  'Buscando sectores...',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      return slivers;
    }

    if (state.searchError != null) {
      slivers.add(
        SliverToBoxAdapter(
          child: _NoticeBanner(
            bannerKey: const Key('sectors-search-error-banner'),
            retryButtonKey: const Key('sectors-search-retry-button'),
            icon: Icons.error_outline,
            message: state.searchError!,
            backgroundColor: palette.sinLuzConfirmado.badgeBgColor,
            foregroundColor: palette.sinLuzConfirmado.badgeFgColor,
            borderColor: palette.sinLuzConfirmado.borderColor,
            onRetry: state.searchCanRetry
                ? () =>
                      unawaited(widget.viewModel.retrySearch(forceRefresh: true))
                : null,
          ),
        ),
      );
      return slivers;
    }

    if (state.isSearchEmpty) {
      slivers.add(
        SliverToBoxAdapter(
          child: Container(
            key: const Key('sectors-search-empty-state'),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: colorScheme.outline.withValues(alpha: 0.4),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.search_off_outlined,
                  size: 28,
                  color: colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 8),
                Text(
                  SectorErrorMessages.emptySearchResults,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 12),
                Semantics(
                  label: 'Explorar por estado',
                  button: true,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: () =>
                        unawaited(widget.viewModel.setMode(SectorsSheetMode.browse)),
                    icon: const Icon(Icons.account_tree_outlined),
                    label: const Text('Explorar por estado'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      return slivers;
    }

    final items = state.searchResults.items;
    if (items.isNotEmpty) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Mostrando ${items.length} de ${state.searchResults.total} resultados',
              style: theme.textTheme.labelMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      );

      slivers.add(
        SliverList.separated(
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final item = items[index];
            return SectorResultTile.searchItem(
              item: item,
              onSelectForMap: () => _selectSearchResult(item, state),
              clock: widget.clock,
            );
          },
        ),
      );

      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: _buildPaginationFooter(
              theme: theme,
              colorScheme: colorScheme,
              palette: palette,
              state: state,
            ),
          ),
        ),
      );
    }

    return slivers;
  }

  Widget _buildSearchField({
    required ThemeData theme,
    required ColorScheme colorScheme,
    required SectorsUiState state,
    required BumpoelecStatusPalette palette,
  }) {
    final normalizedLength = state.normalizedQuery.query.length;
    final hasText = _searchController.text.isNotEmpty || state.rawQuery.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          label: 'Buscar sector, urbanización o parroquia',
          textField: true,
          child: TextField(
            key: const Key('sectors-search-input'),
            controller: _searchController,
            focusNode: _searchFocusNode,
            textInputAction: TextInputAction.search,
            onChanged: widget.viewModel.onQueryChanged,
            onSubmitted: (_) => unawaited(widget.viewModel.submitSearch()),
            decoration: InputDecoration(
              labelText: 'Sector, urbanización o parroquia',
              hintText: 'Ej. Chacaíto, 23 de Enero...',
              prefixIcon: Icon(Icons.search, color: colorScheme.onSurfaceVariant),
              suffixIcon: hasText
                  ? Semantics(
                      label: 'Limpiar búsqueda',
                      button: true,
                      child: IconButton(
                        key: const Key('sectors-clear-query-button'),
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        tooltip: 'Limpiar búsqueda',
                        onPressed: () {
                          _searchController.clear();
                          widget.viewModel.clearQuery();
                        },
                        icon: Icon(
                          Icons.clear,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : null,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: state.queryWasTruncated
                  ? Text(
                      SectorErrorMessages.queryTruncatedNotice,
                      key: const Key('sectors-query-truncated-notice'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: palette.sinLuzProbable.badgeFgColor,
                        fontWeight: FontWeight.w700,
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            Text(
              '$normalizedLength/${NormalizedSectorQuery.maxLength}',
              key: const Key('sectors-query-counter'),
              style: theme.textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPaginationFooter({
    required ThemeData theme,
    required ColorScheme colorScheme,
    required BumpoelecStatusPalette palette,
    required SectorsUiState state,
  }) {
    if (state.isLoadingMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 10),
            Text(
              'Cargando más resultados...',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    if (state.loadMoreError != null) {
      return _NoticeBanner(
        bannerKey: const Key('sectors-load-more-error'),
        retryButtonKey: const Key('sectors-load-more-retry-button'),
        icon: Icons.error_outline,
        message: state.loadMoreError!,
        backgroundColor: palette.sinLuzConfirmado.badgeBgColor,
        foregroundColor: palette.sinLuzConfirmado.badgeFgColor,
        borderColor: palette.sinLuzConfirmado.borderColor,
        onRetry: state.loadMoreCanRetry
            ? () => unawaited(widget.viewModel.retryNextPage())
            : null,
      );
    }

    if (state.searchResults.hasMore) {
      return Semantics(
        label: 'Cargar más resultados',
        button: true,
        child: OutlinedButton.icon(
          key: const Key('sectors-load-more-button'),
          style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: () => unawaited(widget.viewModel.loadNextPage()),
          icon: const Icon(Icons.expand_more),
          label: const Text('Cargar más'),
        ),
      );
    }

    return const SizedBox.shrink();
  }

  List<Widget> _buildBrowseSlivers({
    required BuildContext context,
    required ThemeData theme,
    required ColorScheme colorScheme,
    required BumpoelecStatusPalette palette,
    required SectorsUiState state,
  }) {
    final slivers = <Widget>[
      SliverToBoxAdapter(
        child: _BrowseNavigationHeader(
          state: state,
          onBack: () => unawaited(widget.viewModel.navigateBackOneLevel()),
          onSelectBreadcrumb: (level) =>
              unawaited(widget.viewModel.navigateToBreadcrumb(level)),
        ),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: 10)),
    ];

    if (state.browseIsOffline) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _NoticeBanner(
              bannerKey: const Key('sectors-browse-offline-banner'),
              retryButtonKey: const Key('sectors-browse-offline-retry-button'),
              icon: Icons.cloud_off_outlined,
              message: state.browseNotice ?? SectorErrorMessages.network,
              backgroundColor: palette.sinLuzProbable.badgeBgColor,
              foregroundColor: palette.sinLuzProbable.badgeFgColor,
              borderColor: palette.sinLuzProbable.borderColor,
              onRetry: () =>
                  unawaited(widget.viewModel.retryBrowse(forceRefresh: true)),
            ),
          ),
        ),
      );
    }

    if (state.isLoadingBrowse) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 10),
                Text(
                  'Cargando territorios...',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      return slivers;
    }

    if (state.browseError != null) {
      slivers.add(
        SliverToBoxAdapter(
          child: _NoticeBanner(
            bannerKey: const Key('sectors-browse-error-banner'),
            retryButtonKey: const Key('sectors-browse-retry-button'),
            icon: Icons.error_outline,
            message: state.browseError!,
            backgroundColor: palette.sinLuzConfirmado.badgeBgColor,
            foregroundColor: palette.sinLuzConfirmado.badgeFgColor,
            borderColor: palette.sinLuzConfirmado.borderColor,
            onRetry: state.browseCanRetry
                ? () =>
                      unawaited(widget.viewModel.retryBrowse(forceRefresh: true))
                : null,
          ),
        ),
      );
      return slivers;
    }

    if (state.isParroquiaWithoutSectors) {
      final parroquia = state.selectedParroquia!;
      slivers.add(
        SliverToBoxAdapter(
          child: Container(
            key: const Key('sectors-empty-parroquia-state'),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: colorScheme.outline.withValues(alpha: 0.4),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.location_city_outlined,
                  size: 28,
                  color: colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 8),
                Text(
                  SectorErrorMessages.emptyParroquiaSectors,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 14),
                Semantics(
                  label: 'Reportar en esta parroquia',
                  button: true,
                  child: FilledButton.icon(
                    key: const Key('sectors-empty-parroquia-report-button'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: widget.onReportInParroquia != null
                        ? () => widget.onReportInParroquia!(parroquia)
                        : null,
                    icon: const Icon(Icons.bolt),
                    label: const Text('Reportar en esta parroquia'),
                  ),
                ),
                const SizedBox(height: 8),
                Semantics(
                  label: 'Ver parroquia en el mapa',
                  button: true,
                  child: OutlinedButton.icon(
                    key: const Key('sectors-empty-parroquia-view-map-button'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: () => _selectParroquiaForMap(parroquia, state),
                    icon: const Icon(Icons.map_outlined),
                    label: const Text('Ver en el mapa'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      return slivers;
    }

    switch (state.browseLevel) {
      case SectorsBrowseLevel.estados:
        slivers.add(
          SliverList.separated(
            itemCount: state.estados.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final item = state.estados[index];
              return SectorResultTile.estado(
                item: item,
                onDescend: () => unawaited(widget.viewModel.selectEstado(item)),
                onSelectForMap: () => _selectEstadoForMap(item, state),
                clock: widget.clock,
              );
            },
          ),
        );
      case SectorsBrowseLevel.municipios:
        slivers.add(
          SliverList.separated(
            itemCount: state.municipios.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final item = state.municipios[index];
              return SectorResultTile.municipio(
                item: item,
                estadoNombre: state.selectedEstado?.nombre,
                onDescend: () =>
                    unawaited(widget.viewModel.selectMunicipio(item)),
                onSelectForMap: () => _selectMunicipioForMap(item, state),
                clock: widget.clock,
              );
            },
          ),
        );
      case SectorsBrowseLevel.parroquias:
        slivers.add(
          SliverList.separated(
            itemCount: state.parroquias.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final item = state.parroquias[index];
              return SectorResultTile.parroquia(
                item: item,
                municipioNombre: state.selectedMunicipio?.nombre,
                estadoNombre: state.selectedEstado?.nombre,
                onDescend: () =>
                    unawaited(widget.viewModel.selectParroquia(item)),
                onSelectForMap: () => _selectParroquiaForMap(item, state),
                clock: widget.clock,
              );
            },
          ),
        );
      case SectorsBrowseLevel.sectores:
        slivers.add(
          SliverList.separated(
            itemCount: state.sectores.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final item = state.sectores[index];
              return SectorResultTile.sector(
                item: item,
                onSelectForMap: () => _selectSectorForMap(item, state),
                clock: widget.clock,
              );
            },
          ),
        );
    }

    return slivers;
  }
}

class _ModeSwitcher extends StatelessWidget {
  const _ModeSwitcher({
    required this.activeMode,
    required this.onSelectMode,
  });

  final SectorsSheetMode activeMode;
  final ValueChanged<SectorsSheetMode> onSelectMode;

  @override
  Widget build(BuildContext context) {
    final searchSelected = activeMode == SectorsSheetMode.search;
    final browseSelected = activeMode == SectorsSheetMode.browse;

    return Row(
      children: [
        Expanded(
          child: Semantics(
            label: 'Modo Buscar por texto',
            button: true,
            selected: searchSelected,
            child: searchSelected
                ? FilledButton.icon(
                    key: const Key('sectors-mode-search-button'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: () => onSelectMode(SectorsSheetMode.search),
                    icon: const Icon(Icons.search),
                    label: const Text('Buscar'),
                  )
                : OutlinedButton.icon(
                    key: const Key('sectors-mode-search-button'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: () => onSelectMode(SectorsSheetMode.search),
                    icon: const Icon(Icons.search),
                    label: const Text('Buscar'),
                  ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Semantics(
            label: 'Modo Explorar por estado',
            button: true,
            selected: browseSelected,
            child: browseSelected
                ? FilledButton.icon(
                    key: const Key('sectors-mode-browse-button'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: () => onSelectMode(SectorsSheetMode.browse),
                    icon: const Icon(Icons.account_tree_outlined),
                    label: const Text('Explorar'),
                  )
                : OutlinedButton.icon(
                    key: const Key('sectors-mode-browse-button'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: () => onSelectMode(SectorsSheetMode.browse),
                    icon: const Icon(Icons.account_tree_outlined),
                    label: const Text('Explorar'),
                  ),
          ),
        ),
      ],
    );
  }
}

class _BrowseNavigationHeader extends StatelessWidget {
  const _BrowseNavigationHeader({
    required this.state,
    required this.onBack,
    required this.onSelectBreadcrumb,
  });

  final SectorsUiState state;
  final VoidCallback onBack;
  final ValueChanged<SectorsBrowseLevel> onSelectBreadcrumb;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final breadcrumbs = state.breadcrumbs;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            if (state.canNavigateBackInBrowse) ...[
              Semantics(
                label: 'Regresar al nivel anterior',
                button: true,
                child: IconButton(
                  key: const Key('sectors-browse-back-button'),
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  tooltip: 'Regresar',
                  onPressed: onBack,
                  icon: Icon(Icons.arrow_back, color: colorScheme.onSurface),
                ),
              ),
              const SizedBox(width: 4),
            ],
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < breadcrumbs.length; i++) ...[
                      if (i > 0)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: Icon(
                            Icons.chevron_right,
                            size: 16,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      _BreadcrumbChip(
                        item: breadcrumbs[i],
                        isCurrent: i == breadcrumbs.length - 1,
                        onTap: () => onSelectBreadcrumb(breadcrumbs[i].level),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _BreadcrumbChip extends StatelessWidget {
  const _BreadcrumbChip({
    required this.item,
    required this.isCurrent,
    required this.onTap,
  });

  final SectorsBreadcrumbItem item;
  final bool isCurrent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Semantics(
      label: 'Ir a ${item.label}',
      button: true,
      selected: isCurrent,
      child: TextButton(
        key: Key('sectors-breadcrumb-${item.level.name}'),
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          backgroundColor: isCurrent
              ? colorScheme.primaryContainer
              : colorScheme.surfaceContainerHighest,
          foregroundColor: isCurrent
              ? colorScheme.onPrimaryContainer
              : colorScheme.onSurface,
        ),
        onPressed: onTap,
        child: Text(
          item.label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: isCurrent
                ? colorScheme.onPrimaryContainer
                : colorScheme.onSurface,
            fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({
    this.bannerKey,
    this.retryButtonKey,
    required this.icon,
    required this.message,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.borderColor,
    this.onRetry,
  });

  final Key? bannerKey;
  final Key? retryButtonKey;
  final IconData icon;
  final String message;
  final Color backgroundColor;
  final Color foregroundColor;
  final Color borderColor;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Semantics(
      liveRegion: true,
      label: message,
      child: Container(
        key: bannerKey,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: borderColor.withValues(alpha: 0.65)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 18, color: foregroundColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    message,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: foregroundColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: Semantics(
                  label: 'Reintentar',
                  button: true,
                  child: OutlinedButton.icon(
                    key: retryButtonKey,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      backgroundColor: colorScheme.surface,
                      foregroundColor: colorScheme.onSurface,
                      side: BorderSide(color: borderColor),
                    ),
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Reintentar'),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
