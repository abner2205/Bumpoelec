import 'dart:async';

import 'package:bumpoelec_mobile/core/network/sectors_http_client.dart';
import 'package:bumpoelec_mobile/features/sectors/data/sectors_repository.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart';
import 'package:flutter/foundation.dart'
    show ChangeNotifier, immutable, listEquals;

/// Fábrica inyectable de temporizadores para pruebas deterministas de debounce.
typedef SectorsTimerFactory =
    Timer Function(Duration duration, void Function() callback);

/// Modo activo dentro de la hoja modal de búsqueda/navegación (`RF-01.3`).
enum SectorsSheetMode { search, browse }

/// Nivel activo dentro del navegador jerárquico (`RF-04.1`).
enum SectorsBrowseLevel { estados, municipios, parroquias, sectores }

/// Elemento inmutable de la ruta de migas de pan (*breadcrumbs*) (`RF-04.2`).
@immutable
class SectorsBreadcrumbItem {
  const SectorsBreadcrumbItem({
    required this.level,
    required this.label,
    this.territoryId,
  });

  final SectorsBrowseLevel level;
  final String label;
  final int? territoryId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SectorsBreadcrumbItem &&
          level == other.level &&
          label == other.label &&
          territoryId == other.territoryId;

  @override
  int get hashCode => Object.hash(level, label, territoryId);
}

/// Snapshot inmutable de presentación para el buscador y navegador territorial.
///
/// No almacena coordenadas GPS del usuario ni `device_id`.
@immutable
class SectorsUiState {
  SectorsUiState({
    this.mode = SectorsSheetMode.search,
    List<RecentSearchEntry> recents = const <RecentSearchEntry>[],
    this.isLoadingRecents = false,
    this.rawQuery = '',
    this.normalizedQuery = const NormalizedSectorQuery(
      query: '',
      wasTruncated: false,
    ),
    this.isSearching = false,
    this.hasSearched = false,
    AccumulatedSearchResults? searchResults,
    this.searchError,
    this.searchErrorKind,
    this.searchCanRetry = false,
    this.searchIsFromCache = false,
    this.searchIsOffline = false,
    this.searchCachedAt,
    this.searchNotice,
    this.isLoadingMore = false,
    this.loadMoreError,
    this.loadMoreCanRetry = false,
    this.browseLevel = SectorsBrowseLevel.estados,
    this.selectedEstado,
    this.selectedMunicipio,
    this.selectedParroquia,
    List<TerritorialEstadoSummary> estados =
        const <TerritorialEstadoSummary>[],
    List<TerritorialMunicipioSummary> municipios =
        const <TerritorialMunicipioSummary>[],
    List<TerritorialParroquiaSummary> parroquias =
        const <TerritorialParroquiaSummary>[],
    List<SectorItem> sectores = const <SectorItem>[],
    this.isLoadingBrowse = false,
    this.hasLoadedCurrentBrowseLevel = false,
    this.browseError,
    this.browseErrorKind,
    this.browseCanRetry = false,
    this.browseIsFromCache = false,
    this.browseIsOffline = false,
    this.browseCachedAt,
    this.browseNotice,
  }) : recents = List<RecentSearchEntry>.unmodifiable(recents),
       searchResults = searchResults ?? AccumulatedSearchResults.empty(),
       estados = List<TerritorialEstadoSummary>.unmodifiable(estados),
       municipios = List<TerritorialMunicipioSummary>.unmodifiable(municipios),
       parroquias = List<TerritorialParroquiaSummary>.unmodifiable(parroquias),
       sectores = List<SectorItem>.unmodifiable(sectores);

  final SectorsSheetMode mode;
  final List<RecentSearchEntry> recents;
  final bool isLoadingRecents;

  final String rawQuery;
  final NormalizedSectorQuery normalizedQuery;
  final bool isSearching;
  final bool hasSearched;
  final AccumulatedSearchResults searchResults;
  final String? searchError;
  final SectorsHttpErrorKind? searchErrorKind;
  final bool searchCanRetry;
  final bool searchIsFromCache;
  final bool searchIsOffline;
  final DateTime? searchCachedAt;
  final String? searchNotice;
  final bool isLoadingMore;
  final String? loadMoreError;
  final bool loadMoreCanRetry;

  final SectorsBrowseLevel browseLevel;
  final TerritorialEstadoSummary? selectedEstado;
  final TerritorialMunicipioSummary? selectedMunicipio;
  final TerritorialParroquiaSummary? selectedParroquia;
  final List<TerritorialEstadoSummary> estados;
  final List<TerritorialMunicipioSummary> municipios;
  final List<TerritorialParroquiaSummary> parroquias;
  final List<SectorItem> sectores;
  final bool isLoadingBrowse;
  final bool hasLoadedCurrentBrowseLevel;
  final String? browseError;
  final SectorsHttpErrorKind? browseErrorKind;
  final bool browseCanRetry;
  final bool browseIsFromCache;
  final bool browseIsOffline;
  final DateTime? browseCachedAt;
  final String? browseNotice;

  /// Indica si la consulta fue truncada al máximo de `100` caracteres (`RF-02.1`).
  bool get queryWasTruncated => normalizedQuery.wasTruncated;

  /// Aviso discreto en español cuando la consulta superó `100` caracteres.
  String? get queryTruncationNotice => normalizedQuery.wasTruncated
      ? SectorErrorMessages.queryTruncatedNotice
      : null;

  /// Indica si corresponde mostrar recientes locales (`< 2` chars en modo búsqueda).
  bool get shouldShowRecents =>
      mode == SectorsSheetMode.search && !normalizedQuery.canTriggerSearch;

  /// Indica si la búsqueda vigente terminó sin coincidencias ni error.
  bool get isSearchEmpty =>
      mode == SectorsSheetMode.search &&
      normalizedQuery.canTriggerSearch &&
      hasSearched &&
      !isSearching &&
      searchError == null &&
      searchResults.items.isEmpty;

  /// Indica si la parroquia seleccionada ya cargó y no posee sectores (`RF-04.4`).
  bool get isParroquiaWithoutSectors =>
      browseLevel == SectorsBrowseLevel.sectores &&
      selectedParroquia != null &&
      hasLoadedCurrentBrowseLevel &&
      !isLoadingBrowse &&
      browseError == null &&
      sectores.isEmpty;

  /// Indica si se puede retroceder al menos un nivel dentro del explorador.
  bool get canNavigateBackInBrowse => browseLevel != SectorsBrowseLevel.estados;

  /// Ruta actual de migas de pan (*breadcrumbs*) desde `Estados` (`RF-04.2`).
  List<SectorsBreadcrumbItem> get breadcrumbs {
    final items = <SectorsBreadcrumbItem>[
      const SectorsBreadcrumbItem(
        level: SectorsBrowseLevel.estados,
        label: 'Estados',
      ),
    ];
    final estado = selectedEstado;
    if (estado != null) {
      items.add(
        SectorsBreadcrumbItem(
          level: SectorsBrowseLevel.municipios,
          label: estado.nombre,
          territoryId: estado.id,
        ),
      );
    }
    final municipio = selectedMunicipio;
    if (municipio != null) {
      items.add(
        SectorsBreadcrumbItem(
          level: SectorsBrowseLevel.parroquias,
          label: municipio.nombre,
          territoryId: municipio.id,
        ),
      );
    }
    final parroquia = selectedParroquia;
    if (parroquia != null) {
      items.add(
        SectorsBreadcrumbItem(
          level: SectorsBrowseLevel.sectores,
          label: parroquia.nombre,
          territoryId: parroquia.id,
        ),
      );
    }
    return List<SectorsBreadcrumbItem>.unmodifiable(items);
  }

  SectorsUiState copyWith({
    SectorsSheetMode? mode,
    List<RecentSearchEntry>? recents,
    bool? isLoadingRecents,
    String? rawQuery,
    NormalizedSectorQuery? normalizedQuery,
    bool? isSearching,
    bool? hasSearched,
    AccumulatedSearchResults? searchResults,
    String? searchError,
    bool clearSearchError = false,
    SectorsHttpErrorKind? searchErrorKind,
    bool clearSearchErrorKind = false,
    bool? searchCanRetry,
    bool? searchIsFromCache,
    bool? searchIsOffline,
    DateTime? searchCachedAt,
    bool clearSearchCachedAt = false,
    String? searchNotice,
    bool clearSearchNotice = false,
    bool? isLoadingMore,
    String? loadMoreError,
    bool clearLoadMoreError = false,
    bool? loadMoreCanRetry,
    SectorsBrowseLevel? browseLevel,
    TerritorialEstadoSummary? selectedEstado,
    bool clearSelectedEstado = false,
    TerritorialMunicipioSummary? selectedMunicipio,
    bool clearSelectedMunicipio = false,
    TerritorialParroquiaSummary? selectedParroquia,
    bool clearSelectedParroquia = false,
    List<TerritorialEstadoSummary>? estados,
    List<TerritorialMunicipioSummary>? municipios,
    List<TerritorialParroquiaSummary>? parroquias,
    List<SectorItem>? sectores,
    bool? isLoadingBrowse,
    bool? hasLoadedCurrentBrowseLevel,
    String? browseError,
    bool clearBrowseError = false,
    SectorsHttpErrorKind? browseErrorKind,
    bool clearBrowseErrorKind = false,
    bool? browseCanRetry,
    bool? browseIsFromCache,
    bool? browseIsOffline,
    DateTime? browseCachedAt,
    bool clearBrowseCachedAt = false,
    String? browseNotice,
    bool clearBrowseNotice = false,
  }) {
    return SectorsUiState(
      mode: mode ?? this.mode,
      recents: recents ?? this.recents,
      isLoadingRecents: isLoadingRecents ?? this.isLoadingRecents,
      rawQuery: rawQuery ?? this.rawQuery,
      normalizedQuery: normalizedQuery ?? this.normalizedQuery,
      isSearching: isSearching ?? this.isSearching,
      hasSearched: hasSearched ?? this.hasSearched,
      searchResults: searchResults ?? this.searchResults,
      searchError: clearSearchError ? null : (searchError ?? this.searchError),
      searchErrorKind: clearSearchErrorKind
          ? null
          : (searchErrorKind ?? this.searchErrorKind),
      searchCanRetry: searchCanRetry ?? this.searchCanRetry,
      searchIsFromCache: searchIsFromCache ?? this.searchIsFromCache,
      searchIsOffline: searchIsOffline ?? this.searchIsOffline,
      searchCachedAt: clearSearchCachedAt
          ? null
          : (searchCachedAt ?? this.searchCachedAt),
      searchNotice: clearSearchNotice
          ? null
          : (searchNotice ?? this.searchNotice),
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      loadMoreError: clearLoadMoreError
          ? null
          : (loadMoreError ?? this.loadMoreError),
      loadMoreCanRetry: loadMoreCanRetry ?? this.loadMoreCanRetry,
      browseLevel: browseLevel ?? this.browseLevel,
      selectedEstado: clearSelectedEstado
          ? null
          : (selectedEstado ?? this.selectedEstado),
      selectedMunicipio: clearSelectedMunicipio
          ? null
          : (selectedMunicipio ?? this.selectedMunicipio),
      selectedParroquia: clearSelectedParroquia
          ? null
          : (selectedParroquia ?? this.selectedParroquia),
      estados: estados ?? this.estados,
      municipios: municipios ?? this.municipios,
      parroquias: parroquias ?? this.parroquias,
      sectores: sectores ?? this.sectores,
      isLoadingBrowse: isLoadingBrowse ?? this.isLoadingBrowse,
      hasLoadedCurrentBrowseLevel:
          hasLoadedCurrentBrowseLevel ?? this.hasLoadedCurrentBrowseLevel,
      browseError: clearBrowseError ? null : (browseError ?? this.browseError),
      browseErrorKind: clearBrowseErrorKind
          ? null
          : (browseErrorKind ?? this.browseErrorKind),
      browseCanRetry: browseCanRetry ?? this.browseCanRetry,
      browseIsFromCache: browseIsFromCache ?? this.browseIsFromCache,
      browseIsOffline: browseIsOffline ?? this.browseIsOffline,
      browseCachedAt: clearBrowseCachedAt
          ? null
          : (browseCachedAt ?? this.browseCachedAt),
      browseNotice: clearBrowseNotice
          ? null
          : (browseNotice ?? this.browseNotice),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SectorsUiState &&
          mode == other.mode &&
          listEquals(recents, other.recents) &&
          isLoadingRecents == other.isLoadingRecents &&
          rawQuery == other.rawQuery &&
          normalizedQuery == other.normalizedQuery &&
          isSearching == other.isSearching &&
          hasSearched == other.hasSearched &&
          searchResults.accumulatedRawCount ==
              other.searchResults.accumulatedRawCount &&
          searchResults.total == other.searchResults.total &&
          searchResults.lastPage == other.searchResults.lastPage &&
          searchResults.hasMore == other.searchResults.hasMore &&
          listEquals(searchResults.items, other.searchResults.items) &&
          searchError == other.searchError &&
          searchErrorKind == other.searchErrorKind &&
          searchCanRetry == other.searchCanRetry &&
          searchIsFromCache == other.searchIsFromCache &&
          searchIsOffline == other.searchIsOffline &&
          searchCachedAt == other.searchCachedAt &&
          searchNotice == other.searchNotice &&
          isLoadingMore == other.isLoadingMore &&
          loadMoreError == other.loadMoreError &&
          loadMoreCanRetry == other.loadMoreCanRetry &&
          browseLevel == other.browseLevel &&
          selectedEstado == other.selectedEstado &&
          selectedMunicipio == other.selectedMunicipio &&
          selectedParroquia == other.selectedParroquia &&
          listEquals(estados, other.estados) &&
          listEquals(municipios, other.municipios) &&
          listEquals(parroquias, other.parroquias) &&
          listEquals(sectores, other.sectores) &&
          isLoadingBrowse == other.isLoadingBrowse &&
          hasLoadedCurrentBrowseLevel == other.hasLoadedCurrentBrowseLevel &&
          browseError == other.browseError &&
          browseErrorKind == other.browseErrorKind &&
          browseCanRetry == other.browseCanRetry &&
          browseIsFromCache == other.browseIsFromCache &&
          browseIsOffline == other.browseIsOffline &&
          browseCachedAt == other.browseCachedAt &&
          browseNotice == other.browseNotice;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    mode,
    Object.hashAll(recents),
    isLoadingRecents,
    rawQuery,
    normalizedQuery,
    isSearching,
    hasSearched,
    searchResults.accumulatedRawCount,
    searchResults.total,
    searchResults.lastPage,
    searchResults.hasMore,
    Object.hashAll(searchResults.items),
    searchError,
    searchErrorKind,
    searchCanRetry,
    searchIsFromCache,
    searchIsOffline,
    searchCachedAt,
    searchNotice,
    isLoadingMore,
    loadMoreError,
    loadMoreCanRetry,
    browseLevel,
    selectedEstado,
    selectedMunicipio,
    selectedParroquia,
    Object.hashAll(estados),
    Object.hashAll(municipios),
    Object.hashAll(parroquias),
    Object.hashAll(sectores),
    isLoadingBrowse,
    hasLoadedCurrentBrowseLevel,
    browseError,
    browseErrorKind,
    browseCanRetry,
    browseIsFromCache,
    browseIsOffline,
    browseCachedAt,
    browseNotice,
  ]);
}

/// ViewModel de búsqueda difusa y navegador jerárquico territorial (`RF-01.3`,
/// `RF-02.1`–`02.4`, `RF-03.1`–`03.4`, `RF-04.2`, `RF-04.4`, `RF-05.2`–`05.3`).
class SectorsViewModel extends ChangeNotifier {
  SectorsViewModel({
    required this._repository,
    SectorsTimerFactory? timerFactory,
    DateTime Function()? clock,
  }) : _timerFactory = timerFactory ?? Timer.new,
       _clock = clock ?? DateTime.now;

  /// Ventana de *debounce* exigida por `RF-02.3`.
  static const Duration searchDebounceDuration = Duration(milliseconds: 300);

  /// Tamaño de página fijo exigido por `RF-03.1`.
  static const int searchPageSize = SectorsHttpClient.defaultSearchLimit;

  final SectorsRepository _repository;
  final SectorsTimerFactory _timerFactory;
  final DateTime Function() _clock;

  SectorsUiState _state = SectorsUiState();
  Timer? _debounceTimer;
  int _searchGeneration = 0;
  int _browseGeneration = 0;
  int? _failedNextPage;
  bool _disposed = false;

  /// Instantánea inmutable actual del estado de presentación.
  SectorsUiState get state => _state;

  /// Indica si el ViewModel ya fue liberado con [dispose].
  bool get isDisposed => _disposed;

  /// Sincroniza recientes al abrir la hoja y carga estados si el modo activo es
  /// exploración sin datos previos.
  Future<void> onSheetOpened() async {
    if (_disposed) return;
    await loadRecents();
    if (_disposed) return;
    if (_state.mode == SectorsSheetMode.browse &&
        !_state.hasLoadedCurrentBrowseLevel &&
        !_state.isLoadingBrowse &&
        _state.browseError == null) {
      await _loadCurrentBrowseLevel(forceRefresh: false);
    }
  }

  /// Cancela temporizadores e invalida respuestas en vuelo al cerrar la hoja.
  void onSheetClosed() {
    if (_disposed) return;
    _cancelDebounce();
    _searchGeneration += 1;
    _browseGeneration += 1;
    if (_state.isSearching || _state.isLoadingMore || _state.isLoadingBrowse) {
      _state = _state.copyWith(
        isSearching: false,
        isLoadingMore: false,
        isLoadingBrowse: false,
      );
      _notifyIfActive();
    }
  }

  /// Alterna entre `"Buscar"` y `"Explorar"` dentro de la misma hoja (`RF-01.3`).
  Future<void> setMode(SectorsSheetMode mode) async {
    if (_disposed) return;
    final modeChanged = _state.mode != mode;
    if (modeChanged) {
      _state = _state.copyWith(mode: mode);
      _notifyIfActive();
    }
    if (mode == SectorsSheetMode.browse &&
        !_state.hasLoadedCurrentBrowseLevel &&
        !_state.isLoadingBrowse &&
        _state.browseError == null) {
      await _loadCurrentBrowseLevel(forceRefresh: false);
    }
  }

  /// Procesa cambios en el campo de búsqueda aplicando normalización, umbral
  /// mínimo `< 2` chars sin HTTP y *debounce* de `300 ms` (`RF-02.1`–`02.4`).
  void onQueryChanged(String rawQuery) {
    if (_disposed) return;
    final normalized = normalizeSectorQuery(rawQuery);
    final previousNormalized = _state.normalizedQuery;
    final sameNormalized = normalized.query == previousNormalized.query;

    if (sameNormalized &&
        normalized.canTriggerSearch &&
        (_debounceTimer != null ||
            _state.isSearching ||
            (_state.hasSearched && _state.searchError == null))) {
      final modeChanged = _state.mode != SectorsSheetMode.search;
      final metadataChanged =
          _state.rawQuery != rawQuery ||
          previousNormalized.wasTruncated != normalized.wasTruncated;
      if (modeChanged || metadataChanged) {
        _state = _state.copyWith(
          mode: SectorsSheetMode.search,
          rawQuery: rawQuery,
          normalizedQuery: normalized,
        );
        _notifyIfActive();
      }
      return;
    }

    _cancelDebounce();
    _searchGeneration += 1;
    _failedNextPage = null;

    if (!normalized.canTriggerSearch) {
      _state = _state.copyWith(
        mode: SectorsSheetMode.search,
        rawQuery: rawQuery,
        normalizedQuery: normalized,
        isSearching: false,
        hasSearched: false,
        searchResults: AccumulatedSearchResults.empty(),
        clearSearchError: true,
        clearSearchErrorKind: true,
        searchCanRetry: false,
        searchIsFromCache: false,
        searchIsOffline: false,
        clearSearchCachedAt: true,
        clearSearchNotice: true,
        isLoadingMore: false,
        clearLoadMoreError: true,
        loadMoreCanRetry: false,
      );
      _notifyIfActive();
      return;
    }

    final scheduledGeneration = _searchGeneration;
    _state = _state.copyWith(
      mode: SectorsSheetMode.search,
      rawQuery: rawQuery,
      normalizedQuery: normalized,
      isSearching: false,
      isLoadingMore: false,
      clearSearchError: true,
      clearSearchErrorKind: true,
      searchCanRetry: false,
      clearLoadMoreError: true,
      loadMoreCanRetry: false,
    );
    _notifyIfActive();

    _debounceTimer = _timerFactory(searchDebounceDuration, () {
      _debounceTimer = null;
      if (_disposed || scheduledGeneration != _searchGeneration) return;
      unawaited(
        _executeSearchPageOne(
          query: normalized,
          generation: scheduledGeneration,
          forceRefresh: false,
        ),
      );
    });
  }

  /// Limpia la consulta de búsqueda y restaura la vista de recientes.
  void clearQuery() => onQueryChanged('');

  /// Ejecuta inmediatamente la búsqueda vigente y la guarda en `recent_query`.
  Future<void> submitSearch() async {
    if (_disposed) return;
    _cancelDebounce();
    final normalized = _state.normalizedQuery;
    if (!normalized.canTriggerSearch) {
      _searchGeneration += 1;
      _failedNextPage = null;
      _state = _state.copyWith(
        mode: SectorsSheetMode.search,
        isSearching: false,
        isLoadingMore: false,
        hasSearched: false,
        searchResults: AccumulatedSearchResults.empty(),
        clearSearchError: true,
        clearSearchErrorKind: true,
        searchCanRetry: false,
        searchIsFromCache: false,
        searchIsOffline: false,
        clearSearchCachedAt: true,
        clearSearchNotice: true,
        clearLoadMoreError: true,
        loadMoreCanRetry: false,
      );
      _notifyIfActive();
      return;
    }

    final generation = ++_searchGeneration;
    _failedNextPage = null;
    _beginPageOneSearchState(normalized);

    await _repository.addRecentQuery(normalized.query, usedAt: _clock().toUtc());
    if (_disposed || generation != _searchGeneration) return;
    final recents = await _repository.getRecents();
    if (_disposed || generation != _searchGeneration) return;
    _state = _state.copyWith(recents: recents);
    _notifyIfActive();

    await _executeSearchPageOne(
      query: normalized,
      generation: generation,
      forceRefresh: false,
      stateAlreadyPrepared: true,
    );
  }

  /// Reintenta la búsqueda vigente en `page=1, limit=20` (`RF-05.2`, `RF-08.1`).
  Future<void> retrySearch({bool forceRefresh = true}) async {
    if (_disposed) return;
    final normalized = _state.normalizedQuery;
    if (!normalized.canTriggerSearch) return;
    _cancelDebounce();
    final generation = ++_searchGeneration;
    _failedNextPage = null;
    await _executeSearchPageOne(
      query: normalized,
      generation: generation,
      forceRefresh: forceRefresh,
    );
  }

  /// Carga la siguiente página (`limit=20`) bajo demanda sin duplicar cargas
  /// en vuelo (`RF-03.1`–`03.3`).
  Future<void> loadNextPage() {
    if (_disposed ||
        !_state.normalizedQuery.canTriggerSearch ||
        _state.isSearching ||
        _state.isLoadingMore ||
        !_state.searchResults.hasMore) {
      return Future<void>.value();
    }
    final targetPage = _failedNextPage ?? (_state.searchResults.lastPage + 1);
    return _fetchNextPage(targetPage: targetPage, forceRefresh: false);
  }

  /// Reintenta la página `> 1` que falló conservando los resultados previos
  /// (`RF-03.4`).
  Future<void> retryNextPage() {
    final targetPage = _failedNextPage;
    if (_disposed ||
        targetPage == null ||
        !_state.normalizedQuery.canTriggerSearch ||
        _state.isSearching ||
        _state.isLoadingMore) {
      return Future<void>.value();
    }
    return _fetchNextPage(targetPage: targetPage, forceRefresh: true);
  }

  /// Carga el catálogo raíz de Estados respetando el orden del servidor.
  Future<void> loadEstados({bool forceRefresh = false}) {
    if (_disposed) return Future<void>.value();
    final generation = ++_browseGeneration;
    _state = _state.copyWith(
      mode: SectorsSheetMode.browse,
      browseLevel: SectorsBrowseLevel.estados,
      clearSelectedEstado: true,
      clearSelectedMunicipio: true,
      clearSelectedParroquia: true,
      municipios: const <TerritorialMunicipioSummary>[],
      parroquias: const <TerritorialParroquiaSummary>[],
      sectores: const <SectorItem>[],
      isLoadingBrowse: true,
      hasLoadedCurrentBrowseLevel: false,
      clearBrowseError: true,
      clearBrowseErrorKind: true,
      browseCanRetry: false,
      browseIsFromCache: false,
      browseIsOffline: false,
      clearBrowseCachedAt: true,
      clearBrowseNotice: true,
    );
    _notifyIfActive();
    return _finishBrowseLoad<List<TerritorialEstadoSummary>>(
      generation: generation,
      loader: () => _repository.listEstados(forceRefresh: forceRefresh),
      applyData: (data) => _state.copyWith(estados: data),
    );
  }

  /// Desciende a los municipios de [estado] respetando el orden del servidor.
  Future<void> selectEstado(
    TerritorialEstadoSummary estado, {
    bool forceRefresh = false,
  }) {
    if (_disposed) return Future<void>.value();
    final generation = ++_browseGeneration;
    _state = _state.copyWith(
      mode: SectorsSheetMode.browse,
      browseLevel: SectorsBrowseLevel.municipios,
      selectedEstado: estado,
      clearSelectedMunicipio: true,
      clearSelectedParroquia: true,
      municipios: const <TerritorialMunicipioSummary>[],
      parroquias: const <TerritorialParroquiaSummary>[],
      sectores: const <SectorItem>[],
      isLoadingBrowse: true,
      hasLoadedCurrentBrowseLevel: false,
      clearBrowseError: true,
      clearBrowseErrorKind: true,
      browseCanRetry: false,
      browseIsFromCache: false,
      browseIsOffline: false,
      clearBrowseCachedAt: true,
      clearBrowseNotice: true,
    );
    _notifyIfActive();
    return _finishBrowseLoad<List<TerritorialMunicipioSummary>>(
      generation: generation,
      loader: () =>
          _repository.listMunicipios(estado.id, forceRefresh: forceRefresh),
      applyData: (data) => _state.copyWith(municipios: data),
    );
  }

  /// Desciende a las parroquias de [municipio] respetando el orden del servidor.
  Future<void> selectMunicipio(
    TerritorialMunicipioSummary municipio, {
    bool forceRefresh = false,
  }) {
    if (_disposed) return Future<void>.value();
    final generation = ++_browseGeneration;
    _state = _state.copyWith(
      mode: SectorsSheetMode.browse,
      browseLevel: SectorsBrowseLevel.parroquias,
      selectedMunicipio: municipio,
      clearSelectedParroquia: true,
      parroquias: const <TerritorialParroquiaSummary>[],
      sectores: const <SectorItem>[],
      isLoadingBrowse: true,
      hasLoadedCurrentBrowseLevel: false,
      clearBrowseError: true,
      clearBrowseErrorKind: true,
      browseCanRetry: false,
      browseIsFromCache: false,
      browseIsOffline: false,
      clearBrowseCachedAt: true,
      clearBrowseNotice: true,
    );
    _notifyIfActive();
    return _finishBrowseLoad<List<TerritorialParroquiaSummary>>(
      generation: generation,
      loader: () =>
          _repository.listParroquias(municipio.id, forceRefresh: forceRefresh),
      applyData: (data) => _state.copyWith(parroquias: data),
    );
  }

  /// Desciende a los sectores de [parroquia] respetando el orden del servidor.
  Future<void> selectParroquia(
    TerritorialParroquiaSummary parroquia, {
    bool forceRefresh = false,
  }) {
    if (_disposed) return Future<void>.value();
    final generation = ++_browseGeneration;
    _state = _state.copyWith(
      mode: SectorsSheetMode.browse,
      browseLevel: SectorsBrowseLevel.sectores,
      selectedParroquia: parroquia,
      sectores: const <SectorItem>[],
      isLoadingBrowse: true,
      hasLoadedCurrentBrowseLevel: false,
      clearBrowseError: true,
      clearBrowseErrorKind: true,
      browseCanRetry: false,
      browseIsFromCache: false,
      browseIsOffline: false,
      clearBrowseCachedAt: true,
      clearBrowseNotice: true,
    );
    _notifyIfActive();
    return _finishBrowseLoad<List<SectorItem>>(
      generation: generation,
      loader: () =>
          _repository.listSectores(parroquia.id, forceRefresh: forceRefresh),
      applyData: (data) => _state.copyWith(sectores: data),
    );
  }

  /// Retrocede un nivel en el navegador jerárquico reutilizando el caché local.
  ///
  /// Retorna `false` si ya se encontraba en el nivel raíz (`Estados`).
  Future<bool> navigateBackOneLevel() async {
    if (_disposed) return false;
    switch (_state.browseLevel) {
      case SectorsBrowseLevel.estados:
        return false;
      case SectorsBrowseLevel.municipios:
        await navigateToBreadcrumb(SectorsBrowseLevel.estados);
        return true;
      case SectorsBrowseLevel.parroquias:
        await navigateToBreadcrumb(
          _state.selectedEstado != null
              ? SectorsBrowseLevel.municipios
              : SectorsBrowseLevel.estados,
        );
        return true;
      case SectorsBrowseLevel.sectores:
        await navigateToBreadcrumb(
          _state.selectedMunicipio != null
              ? SectorsBrowseLevel.parroquias
              : SectorsBrowseLevel.estados,
        );
        return true;
    }
  }

  /// Navega directamente al nivel seleccionado en las migas de pan sin
  /// invalidar las entradas vigentes en [SectorsLocalCache] (`RF-04.2`).
  Future<void> navigateToBreadcrumb(SectorsBrowseLevel level) async {
    if (_disposed) return;
    switch (level) {
      case SectorsBrowseLevel.estados:
        await loadEstados(forceRefresh: false);
      case SectorsBrowseLevel.municipios:
        final estado = _state.selectedEstado;
        if (estado == null) return;
        await selectEstado(estado, forceRefresh: false);
      case SectorsBrowseLevel.parroquias:
        final municipio = _state.selectedMunicipio;
        if (municipio == null) return;
        await selectMunicipio(municipio, forceRefresh: false);
      case SectorsBrowseLevel.sectores:
        final parroquia = _state.selectedParroquia;
        if (parroquia == null) return;
        await selectParroquia(parroquia, forceRefresh: false);
    }
  }

  /// Reintenta cargar el nivel jerárquico actualmente visible (`RF-05.2`).
  Future<void> retryBrowse({bool forceRefresh = true}) =>
      _loadCurrentBrowseLevel(forceRefresh: forceRefresh);

  /// Recarga la lista de hasta `10` recientes tipados desde caché local.
  Future<void> loadRecents() async {
    if (_disposed) return;
    _state = _state.copyWith(isLoadingRecents: true);
    _notifyIfActive();
    final recents = await _repository.getRecents();
    if (_disposed) return;
    _state = _state.copyWith(recents: recents, isLoadingRecents: false);
    _notifyIfActive();
  }

  /// Promueve una consulta reciente y la ejecuta de inmediato contra caché o
  /// red (`page=1, limit=20`), soportando modo offline (`RF-05.3`).
  Future<void> selectRecentQuery(RecentQueryEntry entry) async {
    if (_disposed) return;
    final normalized = normalizeSectorQuery(entry.query);
    if (!normalized.canTriggerSearch) return;

    _cancelDebounce();
    final generation = ++_searchGeneration;
    _failedNextPage = null;

    _state = _state.copyWith(
      mode: SectorsSheetMode.search,
      rawQuery: normalized.query,
      normalizedQuery: normalized,
    );
    _beginPageOneSearchState(normalized);

    await _repository.addRecentQuery(normalized.query, usedAt: _clock().toUtc());
    if (_disposed || generation != _searchGeneration) return;
    final recents = await _repository.getRecents();
    if (_disposed || generation != _searchGeneration) return;
    _state = _state.copyWith(recents: recents);
    _notifyIfActive();

    await _executeSearchPageOne(
      query: normalized,
      generation: generation,
      forceRefresh: false,
      stateAlreadyPrepared: true,
    );
  }

  /// Registra o promueve una consulta reciente normalizada.
  Future<bool> recordRecentQuery(String rawQuery) async {
    if (_disposed) return false;
    final saved = await _repository.addRecentQuery(
      rawQuery,
      usedAt: _clock().toUtc(),
    );
    if (_disposed || !saved) return saved;
    final recents = await _repository.getRecents();
    if (_disposed) return saved;
    _state = _state.copyWith(recents: recents);
    _notifyIfActive();
    return saved;
  }

  /// Registra o promueve una referencia territorial pública en recientes.
  Future<bool> recordRecentTerritory(RecentTerritoryEntry entry) async {
    if (_disposed) return false;
    final saved = await _repository.addRecentTerritory(entry);
    if (_disposed || !saved) return saved;
    final recents = await _repository.getRecents();
    if (_disposed) return saved;
    _state = _state.copyWith(recents: recents);
    _notifyIfActive();
    return saved;
  }

  /// Registra un resultado de búsqueda difusa como `recent_territory` sin GPS
  /// ni `device_id` (`RF-05.3`, `RF-05.4`).
  Future<bool> recordRecentFromSearchItem(SectorSearchItem item) {
    return recordRecentTerritory(
      RecentTerritoryEntry(
        nivel: item.nivel,
        id: item.id,
        nombre: item.nombre,
        tipoLugar: item.tipoLugar,
        parroquiaId: item.parroquiaId,
        parroquiaNombre: item.parroquiaNombre,
        municipioId: item.municipioId,
        municipioNombre: item.municipioNombre,
        estadoId: item.estadoId,
        estadoNombre: item.estadoNombre,
        centroide: item.centroide,
        usedAt: _clock().toUtc(),
      ),
    );
  }

  /// Registra un estado oficial como `recent_territory`.
  Future<bool> recordRecentFromEstado(TerritorialEstadoSummary estado) {
    return recordRecentTerritory(
      RecentTerritoryEntry(
        nivel: SearchResultLevel.estado,
        id: estado.id,
        nombre: estado.nombre,
        estadoId: estado.id,
        estadoNombre: estado.nombre,
        centroide: estado.centroide,
        usedAt: _clock().toUtc(),
      ),
    );
  }

  /// Registra un municipio oficial como `recent_territory`.
  Future<bool> recordRecentFromMunicipio(
    TerritorialMunicipioSummary municipio,
  ) {
    final estadoNombre = _state.selectedEstado?.id == municipio.estadoId
        ? _state.selectedEstado?.nombre
        : null;
    return recordRecentTerritory(
      RecentTerritoryEntry(
        nivel: SearchResultLevel.municipio,
        id: municipio.id,
        nombre: municipio.nombre,
        estadoId: municipio.estadoId,
        estadoNombre: estadoNombre,
        centroide: municipio.centroide,
        usedAt: _clock().toUtc(),
      ),
    );
  }

  /// Registra una parroquia oficial como `recent_territory`.
  Future<bool> recordRecentFromParroquia(
    TerritorialParroquiaSummary parroquia,
  ) {
    final municipioNombre =
        _state.selectedMunicipio?.id == parroquia.municipioId
        ? _state.selectedMunicipio?.nombre
        : null;
    final estadoNombre = _state.selectedEstado?.id == parroquia.estadoId
        ? _state.selectedEstado?.nombre
        : null;
    return recordRecentTerritory(
      RecentTerritoryEntry(
        nivel: SearchResultLevel.parroquia,
        id: parroquia.id,
        nombre: parroquia.nombre,
        municipioId: parroquia.municipioId,
        municipioNombre: municipioNombre,
        estadoId: parroquia.estadoId,
        estadoNombre: estadoNombre,
        centroide: parroquia.centroide,
        usedAt: _clock().toUtc(),
      ),
    );
  }

  /// Registra un sector OSM como `recent_territory`.
  Future<bool> recordRecentFromSector(SectorItem sector) {
    return recordRecentTerritory(
      RecentTerritoryEntry(
        nivel: SearchResultLevel.sector,
        id: sector.id,
        nombre: sector.nombre,
        tipoLugar: sector.tipoLugar,
        parroquiaId: sector.parroquiaId,
        parroquiaNombre: sector.parroquiaNombre,
        municipioId: sector.municipioId,
        municipioNombre: sector.municipioNombre,
        estadoId: sector.estadoId,
        estadoNombre: sector.estadoNombre,
        centroide: sector.centroide,
        usedAt: _clock().toUtc(),
      ),
    );
  }

  /// Elimina una entrada reciente por índice y refresca la vista (`RF-05.3`).
  Future<bool> removeRecentAt(int index) async {
    if (_disposed) return false;
    final removed = await _repository.removeRecentAt(index);
    if (_disposed || !removed) return removed;
    final recents = await _repository.getRecents();
    if (_disposed) return removed;
    _state = _state.copyWith(recents: recents);
    _notifyIfActive();
    return removed;
  }

  /// Elimina una entrada reciente por clave de deduplicación (`RF-05.3`).
  Future<bool> removeRecent(RecentSearchEntry entry) async {
    if (_disposed) return false;
    final removed = await _repository.removeRecent(entry);
    if (_disposed || !removed) return removed;
    final recents = await _repository.getRecents();
    if (_disposed) return removed;
    _state = _state.copyWith(recents: recents);
    _notifyIfActive();
    return removed;
  }

  /// Limpia por completo el historial de recientes (`RF-05.3`).
  Future<void> clearRecents() async {
    if (_disposed) return;
    await _repository.clearRecents();
    if (_disposed) return;
    _state = _state.copyWith(recents: const <RecentSearchEntry>[]);
    _notifyIfActive();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelDebounce();
    _searchGeneration += 1;
    _browseGeneration += 1;
    super.dispose();
  }

  void _beginPageOneSearchState(NormalizedSectorQuery query) {
    _state = _state.copyWith(
      mode: SectorsSheetMode.search,
      normalizedQuery: query,
      isSearching: true,
      isLoadingMore: false,
      clearSearchError: true,
      clearSearchErrorKind: true,
      searchCanRetry: false,
      clearSearchNotice: true,
      clearLoadMoreError: true,
      loadMoreCanRetry: false,
    );
    _notifyIfActive();
  }

  Future<void> _executeSearchPageOne({
    required NormalizedSectorQuery query,
    required int generation,
    required bool forceRefresh,
    bool stateAlreadyPrepared = false,
  }) async {
    if (_disposed || generation != _searchGeneration) return;
    if (!stateAlreadyPrepared) {
      _beginPageOneSearchState(query);
    }

    final result = await _repository.searchSectors(
      query: query.query,
      page: 1,
      limit: searchPageSize,
      forceRefresh: forceRefresh,
    );
    if (_disposed || generation != _searchGeneration) return;

    switch (result) {
      case SectorsRepoSuccess<SectorSearchPageResult>(
        :final data,
        :final isFromCache,
        :final isStale,
        :final cachedAt,
        :final noticeMessage,
      ):
        final merged = mergeSearchPage(
          previous: AccumulatedSearchResults.empty(),
          nextPage: data.page,
          rawPageItemCount: data.rawItemCount,
        );
        _state = _state.copyWith(
          isSearching: false,
          hasSearched: true,
          searchResults: merged,
          clearSearchError: true,
          clearSearchErrorKind: true,
          searchCanRetry: isStale,
          searchIsFromCache: isFromCache,
          searchIsOffline: isStale,
          searchCachedAt: cachedAt,
          clearSearchCachedAt: cachedAt == null,
          searchNotice: noticeMessage,
          clearSearchNotice: noticeMessage == null,
          isLoadingMore: false,
          clearLoadMoreError: true,
          loadMoreCanRetry: false,
        );
      case SectorsRepoFailure<SectorSearchPageResult>(
        :final message,
        :final errorKind,
        :final canRetry,
      ):
        _state = _state.copyWith(
          isSearching: false,
          hasSearched: true,
          searchResults: AccumulatedSearchResults.empty(),
          searchError: message,
          searchErrorKind: errorKind,
          clearSearchErrorKind: errorKind == null,
          searchCanRetry: canRetry,
          searchIsFromCache: false,
          searchIsOffline: false,
          clearSearchCachedAt: true,
          clearSearchNotice: true,
          isLoadingMore: false,
          clearLoadMoreError: true,
          loadMoreCanRetry: false,
        );
    }
    _notifyIfActive();
  }

  Future<void> _fetchNextPage({
    required int targetPage,
    required bool forceRefresh,
  }) async {
    final activeQuery = _state.normalizedQuery.query;
    final generation = _searchGeneration;

    _state = _state.copyWith(
      isLoadingMore: true,
      clearLoadMoreError: true,
      loadMoreCanRetry: false,
    );
    _notifyIfActive();

    final result = await _repository.searchSectors(
      query: activeQuery,
      page: targetPage,
      limit: searchPageSize,
      forceRefresh: forceRefresh,
    );
    if (_disposed || generation != _searchGeneration) return;

    switch (result) {
      case SectorsRepoSuccess<SectorSearchPageResult>(
        :final data,
        :final isStale,
        :final cachedAt,
        :final noticeMessage,
      ):
        _failedNextPage = null;
        final merged = mergeSearchPage(
          previous: _state.searchResults,
          nextPage: data.page,
          rawPageItemCount: data.rawItemCount,
        );
        final nextOffline = _state.searchIsOffline || isStale;
        final nextCachedAt = isStale ? cachedAt : _state.searchCachedAt;
        final nextNotice = isStale ? noticeMessage : _state.searchNotice;
        _state = _state.copyWith(
          searchResults: merged,
          isLoadingMore: false,
          clearLoadMoreError: true,
          loadMoreCanRetry: false,
          searchIsOffline: nextOffline,
          searchCanRetry: nextOffline,
          searchCachedAt: nextCachedAt,
          clearSearchCachedAt: nextCachedAt == null,
          searchNotice: nextNotice,
          clearSearchNotice: nextNotice == null,
        );
      case SectorsRepoFailure<SectorSearchPageResult>(
        :final message,
        :final canRetry,
      ):
        _failedNextPage = targetPage;
        _state = _state.copyWith(
          isLoadingMore: false,
          loadMoreError: message,
          loadMoreCanRetry: canRetry,
        );
    }
    _notifyIfActive();
  }

  Future<void> _loadCurrentBrowseLevel({required bool forceRefresh}) {
    switch (_state.browseLevel) {
      case SectorsBrowseLevel.estados:
        return loadEstados(forceRefresh: forceRefresh);
      case SectorsBrowseLevel.municipios:
        final estado = _state.selectedEstado;
        if (estado == null) return loadEstados(forceRefresh: forceRefresh);
        return selectEstado(estado, forceRefresh: forceRefresh);
      case SectorsBrowseLevel.parroquias:
        final municipio = _state.selectedMunicipio;
        if (municipio == null) return loadEstados(forceRefresh: forceRefresh);
        return selectMunicipio(municipio, forceRefresh: forceRefresh);
      case SectorsBrowseLevel.sectores:
        final parroquia = _state.selectedParroquia;
        if (parroquia == null) return loadEstados(forceRefresh: forceRefresh);
        return selectParroquia(parroquia, forceRefresh: forceRefresh);
    }
  }

  Future<void> _finishBrowseLoad<T>({
    required int generation,
    required Future<SectorsRepoResult<T>> Function() loader,
    required SectorsUiState Function(T data) applyData,
  }) async {
    final result = await loader();
    if (_disposed || generation != _browseGeneration) return;

    switch (result) {
      case SectorsRepoSuccess<T>(
        :final data,
        :final isFromCache,
        :final isStale,
        :final cachedAt,
        :final noticeMessage,
      ):
        _state = applyData(data).copyWith(
          isLoadingBrowse: false,
          hasLoadedCurrentBrowseLevel: true,
          clearBrowseError: true,
          clearBrowseErrorKind: true,
          browseCanRetry: isStale,
          browseIsFromCache: isFromCache,
          browseIsOffline: isStale,
          browseCachedAt: cachedAt,
          clearBrowseCachedAt: cachedAt == null,
          browseNotice: noticeMessage,
          clearBrowseNotice: noticeMessage == null,
        );
      case SectorsRepoFailure<T>(
        :final message,
        :final errorKind,
        :final canRetry,
      ):
        _state = _state.copyWith(
          isLoadingBrowse: false,
          hasLoadedCurrentBrowseLevel: false,
          browseError: message,
          browseErrorKind: errorKind,
          clearBrowseErrorKind: errorKind == null,
          browseCanRetry: canRetry,
          browseIsFromCache: false,
          browseIsOffline: false,
          clearBrowseCachedAt: true,
          clearBrowseNotice: true,
        );
    }
    _notifyIfActive();
  }

  void _cancelDebounce() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
  }

  void _notifyIfActive() {
    if (!_disposed) {
      notifyListeners();
    }
  }
}
