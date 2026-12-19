import 'dart:async';

import 'package:bumpoelec_mobile/core/network/connectivity_monitor.dart';
import 'package:bumpoelec_mobile/features/map/presentation/map_view_model.dart'
    show TimerFactory;
import 'package:bumpoelec_mobile/features/reports/data/report_repository.dart';
import 'package:bumpoelec_mobile/features/reports/domain/queue_policies.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier, immutable, listEquals;

/// Snapshot inmutable de presentación para la cola offline y el indicador de pendientes.
@immutable
class OfflineQueueUiState {
  OfflineQueueUiState({
    List<QueuedReportItem> items = const [],
    this.retryUntil,
    this.isDraining = false,
    this.persistenceDegraded = false,
    this.lastNotice,
    this.isOnline = false,
  }) : items = List<QueuedReportItem>.unmodifiable(items);

  final List<QueuedReportItem> items;
  final DateTime? retryUntil;
  final bool isDraining;
  final bool persistenceDegraded;
  final String? lastNotice;
  final bool isOnline;

  /// Cantidad exacta de reportes pendientes en cola (RF-09.1).
  int get pendingCount => items.length;

  OfflineQueueUiState copyWith({
    List<QueuedReportItem>? items,
    DateTime? retryUntil,
    bool clearRetryUntil = false,
    bool? isDraining,
    bool? persistenceDegraded,
    String? lastNotice,
    bool clearLastNotice = false,
    bool? isOnline,
  }) {
    return OfflineQueueUiState(
      items: items ?? this.items,
      retryUntil: clearRetryUntil ? null : (retryUntil ?? this.retryUntil),
      isDraining: isDraining ?? this.isDraining,
      persistenceDegraded: persistenceDegraded ?? this.persistenceDegraded,
      lastNotice: clearLastNotice ? null : (lastNotice ?? this.lastNotice),
      isOnline: isOnline ?? this.isOnline,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OfflineQueueUiState &&
          listEquals(items, other.items) &&
          retryUntil == other.retryUntil &&
          isDraining == other.isDraining &&
          persistenceDegraded == other.persistenceDegraded &&
          lastNotice == other.lastNotice &&
          isOnline == other.isOnline;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(items),
    retryUntil,
    isDraining,
    persistenceDegraded,
    lastNotice,
    isOnline,
  );

  @override
  String toString() =>
      'OfflineQueueUiState(pendingCount: $pendingCount, '
      'isDraining: $isDraining, isOnline: $isOnline, '
      'hasRetryUntil: ${retryUntil != null}, '
      'persistenceDegraded: $persistenceDegraded, '
      'hasLastNotice: ${lastNotice != null})';
}

/// ViewModel MVVM para la cola offline persistida, drenado automático en
/// reconexión/`resume` y gestión manual individual de pendientes.
class OfflineQueueViewModel extends ChangeNotifier {
  OfflineQueueViewModel({
    required this._reportRepository,
    required this._connectivityMonitor,
    DateTime Function()? clock,
    TimerFactory? timerFactory,
  }) : _clock = clock ?? _defaultUtcClock,
       _timerFactory = timerFactory ?? Timer.new {
    _connectivitySubscription = _connectivityMonitor.onConnectivityChanged
        .listen(_handleConnectivityChanged);
  }

  final ReportRepository _reportRepository;
  final ConnectivityMonitor _connectivityMonitor;
  final DateTime Function() _clock;
  final TimerFactory _timerFactory;

  StreamSubscription<bool>? _connectivitySubscription;
  Timer? _rateLimitTimer;

  OfflineQueueUiState _state = OfflineQueueUiState();
  bool _wasOnline = false;
  bool _isDrainingLocal = false;
  bool _disposed = false;

  static DateTime _defaultUtcClock() => DateTime.now().toUtc();

  /// Snapshot inmutable actual de la cola.
  OfflineQueueUiState get state => _state;

  /// Carga la cola persistida, evalúa conectividad y drena si corresponde.
  Future<void> initialize() async {
    if (_disposed) return;

    await _reportRepository.ensureLoaded();
    if (_disposed) return;

    bool online = false;
    try {
      online = await _connectivityMonitor.isOnline();
    } on Object {
      online = false;
    }
    if (_disposed) return;

    _wasOnline = online;
    _syncSnapshot(isOnline: online);

    if (online && _reportRepository.getItemsSnapshot().isNotEmpty) {
      await drainQueue();
    }
  }

  /// Dispara el vaciado secuencial de la cola respetando `retry_until` y
  /// `next_attempt_at`.
  Future<void> drainQueue() async {
    if (_disposed || _isDrainingLocal || _reportRepository.isDraining) return;

    _isDrainingLocal = true;
    _setState(_state.copyWith(isDraining: true));

    try {
      await _reportRepository.drainQueue(
        isOnline: () => !_disposed && _state.isOnline,
      );
    } finally {
      _isDrainingLocal = false;
      if (!_disposed) {
        _syncSnapshot(isDraining: _reportRepository.isDraining);
      }
    }
  }

  /// Maneja el evento `paused` cancelando temporizadores locales de UI sin
  /// abortar solicitudes HTTP en curso.
  void onLifecyclePaused() {
    if (_disposed) return;
    _cancelRateLimitTimer();
  }

  /// Maneja el evento `resumed` refrescando conectividad, depurando expirados
  /// y drenando la cola automáticamente si hay red.
  Future<void> onLifecycleResumed() async {
    if (_disposed) return;

    bool online = false;
    try {
      online = await _connectivityMonitor.isOnline();
    } on Object {
      online = false;
    }
    if (_disposed) return;

    _wasOnline = online;
    _syncSnapshot(isOnline: online);

    if (online) {
      await drainQueue();
    } else {
      await _reportRepository.purgeExpiredNow();
      if (!_disposed) {
        _syncSnapshot();
      }
    }
  }

  /// Reintento manual individual: omite backoff pero respeta `retry_until`,
  /// manteniendo `pausedByAttempts` si vuelve a fallar temporalmente.
  Future<ReportSubmissionResult?> retryItem(String id) async {
    if (_disposed || _isDrainingLocal || _reportRepository.isDraining) {
      return null;
    }

    _isDrainingLocal = true;
    final hasRateLimit = _reportRepository.retryUntil != null;
    final optimisticItems =
        hasRateLimit
            ? _reportRepository.getItemsSnapshot()
            : _state.items
                .map(
                  (item) =>
                      item.id == id
                          ? item.copyWith(status: QueuedReportStatus.sending)
                          : item,
                )
                .toList(growable: false);

    _setState(
      _state.copyWith(
        items: optimisticItems,
        isDraining: true,
      ),
    );

    try {
      return await _reportRepository.retryItem(id);
    } finally {
      _isDrainingLocal = false;
      if (!_disposed) {
        _syncSnapshot(isDraining: _reportRepository.isDraining);
      }
    }
  }

  /// Cancela/elimina un ítem individual (incluido en estado `sending`).
  Future<bool> cancelItem(String id) async {
    if (_disposed) return false;
    final cancelled = await _reportRepository.cancelItem(id);
    if (!_disposed) {
      _syncSnapshot();
    }
    return cancelled;
  }

  /// Depura ítems expirados o desfasados al abrir la hoja de pendientes.
  Future<List<DiscardedQueueItem>> purgeExpiredOnOpen() async {
    if (_disposed) return const [];
    final discarded = await _reportRepository.purgeExpiredNow();
    if (!_disposed) {
      _syncSnapshot();
    }
    return discarded;
  }

  /// Limpia el último aviso discreto una vez mostrado.
  void consumeNotice() {
    if (_disposed || _state.lastNotice == null) return;
    _setState(_state.copyWith(clearLastNotice: true));
  }

  /// Publica un aviso discreto proveniente del repositorio (expiración, FIFO,
  /// degradación de persistencia, resultado desde cola).
  void pushNotice(String message) {
    if (_disposed) return;
    _setState(_state.copyWith(lastNotice: message));
  }

  /// Sincroniza el snapshot tras un encolado externo (p. ej., `ReportFormViewModel`).
  void notifyQueueChanged() {
    if (_disposed) return;
    _syncSnapshot();
  }

  void _handleConnectivityChanged(bool online) {
    if (_disposed) return;

    final reconnected = !_wasOnline && online;
    _wasOnline = online;
    _syncSnapshot(isOnline: online);

    if (reconnected) {
      unawaited(drainQueue());
    }
  }

  void _syncSnapshot({bool? isOnline, bool? isDraining}) {
    if (_disposed) return;

    final nextRetryUntil = _reportRepository.retryUntil;
    _scheduleRateLimitWakeUp(nextRetryUntil);

    _setState(
      _state.copyWith(
        items: _reportRepository.getItemsSnapshot(),
        retryUntil: nextRetryUntil,
        clearRetryUntil: nextRetryUntil == null,
        isDraining: isDraining ?? (_isDrainingLocal || _reportRepository.isDraining),
        persistenceDegraded:
            _reportRepository.persistenceDegraded ||
            _reportRepository.deviceIdPersistenceWarning,
        isOnline: isOnline ?? _state.isOnline,
      ),
    );
  }

  void _scheduleRateLimitWakeUp(DateTime? retryUntil) {
    _cancelRateLimitTimer();
    if (_disposed || retryUntil == null) return;

    final remaining = retryUntil.toUtc().difference(_clock().toUtc());
    if (remaining <= Duration.zero) return;

    _rateLimitTimer = _timerFactory(remaining, () {
      if (_disposed) return;
      _syncSnapshot();
      if (_state.isOnline && _state.pendingCount > 0) {
        unawaited(drainQueue());
      }
    });
  }

  void _cancelRateLimitTimer() {
    final timer = _rateLimitTimer;
    _rateLimitTimer = null;
    timer?.cancel();
  }

  void _setState(OfflineQueueUiState next) {
    if (_disposed || next == _state) return;
    _state = next;
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelRateLimitTimer();
    final sub = _connectivitySubscription;
    _connectivitySubscription = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    super.dispose();
  }
}
