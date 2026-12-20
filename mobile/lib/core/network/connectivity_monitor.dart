import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';

/// Devuelve `true` cuando [results] incluye al menos una interfaz distinta de [ConnectivityResult.none].
bool hasActiveConnection(List<ConnectivityResult> results) {
  return results.any((result) => result != ConnectivityResult.none);
}

/// Abstracción del monitor de conectividad para desacoplar la lógica de plataforma.
abstract class ConnectivityMonitor {
  /// Flujo de cambios de estado de conectividad (`true` si hay red activa).
  Stream<bool> get onConnectivityChanged;

  /// Consulta puntual del estado actual de conectividad.
  Future<bool> isOnline();

  /// Libera suscripciones y recursos internos.
  void dispose();
}

/// Implementación productiva de [ConnectivityMonitor] respaldada por `connectivity_plus`.
class PlusConnectivityMonitor implements ConnectivityMonitor {
  /// Crea el monitor usando [Connectivity] por defecto o una instancia inyectada.
  PlusConnectivityMonitor({Connectivity? connectivity, this._deduplicate = true})
    : _connectivity = connectivity ?? Connectivity() {
    _controller = StreamController<bool>.broadcast(
      onListen: _handleListen,
      onCancel: _handleCancel,
    );
  }

  final Connectivity _connectivity;
  final bool _deduplicate;

  late final StreamController<bool> _controller;
  StreamSubscription<List<ConnectivityResult>>? _subscription;
  bool? _lastOnline;
  bool _disposed = false;

  @override
  Stream<bool> get onConnectivityChanged => _controller.stream;

  @override
  Future<bool> isOnline() async {
    final results = await _connectivity.checkConnectivity();
    return hasActiveConnection(results);
  }

  void _handleListen() {
    if (_disposed || _subscription != null) {
      return;
    }
    _subscription = _connectivity.onConnectivityChanged.listen((results) {
      if (_disposed || _controller.isClosed) {
        return;
      }
      final online = hasActiveConnection(results);
      if (_deduplicate && _lastOnline == online) {
        return;
      }
      _lastOnline = online;
      _controller.add(online);
    }, onError: (Object error, StackTrace stackTrace) {
      if (!_disposed && !_controller.isClosed) {
        _controller.addError(error, stackTrace);
      }
    });
  }

  Future<void> _handleCancel() async {
    _lastOnline = null;
    final sub = _subscription;
    _subscription = null;
    await sub?.cancel();
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _lastOnline = null;
    final sub = _subscription;
    _subscription = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }
}
