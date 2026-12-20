import 'dart:async';
import 'dart:math';

import 'package:bumpoelec_mobile/core/device/device_id_service.dart';
import 'package:bumpoelec_mobile/core/network/report_http_client.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/domain/venezuela_geo_validator.dart';
import 'package:bumpoelec_mobile/features/reports/data/offline_report_queue_store.dart';
import 'package:bumpoelec_mobile/features/reports/domain/h3_cell_indexer.dart';
import 'package:bumpoelec_mobile/features/reports/domain/queue_policies.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_validation.dart';
import 'package:flutter/foundation.dart' show listEquals;

/// Repositorio coordinador de envíos directos, cooldown territorial unificado,
/// conversión H3 en memoria y vaciado secuencial de la cola offline.
///
/// Cumple con RF-05..RF-09 y RF-10.4:
/// - Nunca persiste coordenadas GPS exactas (`lat`/`lng`) ni `device_id`.
/// - Lee siempre el `device_id` vigente al transmitir cada ítem de la cola.
/// - Reconcilia cooldown (`sector_id`/`parroquia_id` + `h3_index` Res 8) tras `200 OK`.
/// - En `409 REPORT_COOLDOWN_ACTIVE` renueva la clave de la referencia enviada.
/// - En `404 NOT_FOUND` al drenar descarta sin bucle y libera cooldown `pending`.
/// - Nunca libera un cooldown confirmado por el servidor (`source == server`).
/// - Dispara un único refresco de mapa al concluir un ciclo de vaciado.
class ReportRepository {
  ReportRepository({
    required this._deviceIdService,
    required this._httpClient,
    required this._queueStore,
    required this._h3CellIndexer,
    DateTime Function()? clock,
    String Function()? idGenerator,
    this._defaultGeoValidator,
    this._onMapRefreshNeeded,
    this._onNotice,
  }) : _clock = clock ?? _defaultUtcClock,
       _idGenerator = idGenerator ?? _defaultIdGenerator();

  final DeviceIdService _deviceIdService;
  final ReportHttpClient _httpClient;
  final OfflineReportQueueStore _queueStore;
  final H3CellIndexer _h3CellIndexer;
  final DateTime Function() _clock;
  final String Function() _idGenerator;
  final VenezuelaGeoValidator? _defaultGeoValidator;
  final Future<void> Function()? _onMapRefreshNeeded;
  final void Function(String message)? _onNotice;

  OfflineQueueState _state = OfflineQueueState.empty;
  Future<void>? _loadFuture;
  bool _isLoaded = false;
  bool _isDraining = false;
  bool _deviceIdWarningEmitted = false;
  final Set<String> _cancelledInFlightIds = <String>{};

  static DateTime _defaultUtcClock() => DateTime.now().toUtc();

  static String Function() _defaultIdGenerator() {
    final random = Random.secure();
    var counter = 0;
    return () {
      counter++;
      final ts = DateTime.now().toUtc().microsecondsSinceEpoch.toRadixString(36);
      final rand = random.nextInt(0x7fffffff).toRadixString(36);
      return 'rpt_${ts}_${counter}_$rand';
    };
  }

  DateTime _nowUtc() => _clock().toUtc();

  bool get _hasPersistenceWarning =>
      _queueStore.persistenceDegraded || _deviceIdService.hadPersistenceWarning;

  /// Devuelve el snapshot inmutable vigente de cola, `retry_until` y cooldowns.
  OfflineQueueState getState() => _state;

  /// Devuelve una vista inmutable de los reportes pendientes en cola.
  List<QueuedReportItem> getItemsSnapshot() => _state.items;

  /// Plazo global `retry_until` vigente impuesto por `429`, acotado a `<= 15 min`.
  DateTime? get retryUntil =>
      clampRetryUntil(_state.retryUntil, nowUtc: _nowUtc());

  /// Indica si la persistencia en disco de la cola falló y se trabaja en memoria.
  bool get persistenceDegraded => _queueStore.persistenceDegraded;

  /// Indica si la persistencia en disco del `device_id` falló y vive en memoria.
  bool get deviceIdPersistenceWarning => _deviceIdService.hadPersistenceWarning;

  /// Indica si existe un ciclo de vaciado o reintento manual en curso.
  bool get isDraining => _isDraining;

  /// Indica si la carga inicial desde disco ya finalizó.
  bool get isLoaded => _isLoaded;

  /// Garantiza que el estado persistido esté cargado y depurado una sola vez.
  Future<void> ensureLoaded() {
    if (_isLoaded) {
      return Future<void>.value();
    }
    final existing = _loadFuture;
    if (existing != null) {
      return existing;
    }
    final future = _performLoad();
    _loadFuture = future;
    return future.whenComplete(() {
      if (identical(_loadFuture, future)) {
        _loadFuture = null;
      }
    });
  }

  Future<void> _performLoad() async {
    final now = _nowUtc();
    final loaded = await _queueStore.load(nowUtc: now);
    _state = loaded;
    _isLoaded = true;

    final loadDiscarded = _queueStore.lastLoadDiscarded;
    if (loadDiscarded.isNotEmpty) {
      final releasedCooldowns = _releasePendingCooldownsFor(
        _state.cooldowns,
        discardedPairs: [
          for (final d in loadDiscarded) (d.item.kind, d.item.cooldownKey),
        ],
        remainingItems: _state.items,
      );
      if (!listEquals(releasedCooldowns, _state.cooldowns)) {
        _state = _state.copyWith(cooldowns: releasedCooldowns);
        await _persistState(_state);
      }
      _emitDiscardedNotice(loadDiscarded);
    }

    if (_queueStore.persistenceDegraded) {
      _onNotice?.call(ReportErrorMessages.persistenceFallbackMessage);
    }
  }

  /// Depura inmediatamente ítems expirados o con saltos de reloj anómalos.
  Future<List<DiscardedQueueItem>> purgeExpiredNow() async {
    await ensureLoaded();
    return _purgeAndPruneState(emitNotice: true, saveIfChanged: true);
  }

  /// Valida y envía un reporte directamente o lo encola de forma segura ante
  /// fallos temporales / `429 RATE_LIMIT_EXCEEDED`.
  Future<ReportSubmissionResult> submitReport(
    OutageFormDraft draft, {
    VenezuelaGeoValidator? geoValidator,
    bool forceDeclareCurrentTime = false,
  }) async {
    await ensureLoaded();
    await _purgeAndPruneState(emitNotice: true, saveIfChanged: true);

    final attemptNow = _nowUtc();
    final deviceId = await _readCurrentDeviceId();
    final validator =
        geoValidator ??
        _defaultGeoValidator ??
        VenezuelaGeoValidator(stateBoundaries: const []);

    final validation = validateAndBuildReportPayload(
      draft: draft,
      deviceId: deviceId,
      nowUtc: attemptNow,
      geoValidator: validator,
      forceDeclareCurrentTime: forceDeclareCurrentTime,
    );
    if (!validation.isValid) {
      final firstMessage = validation.fieldErrors.values.first;
      return ReportSubmissionRejected(
        fieldErrors: validation.fieldErrors,
        message: firstMessage,
      );
    }

    final location = draft.location!;
    final String? precomputedH3 = switch (location.mode) {
      LocationSelectionMode.gps || LocationSelectionMode.manualPin =>
        await _safeLatLngToRes8(location.point!),
      LocationSelectionMode.h3Res8 => location.h3Index!.trim().toLowerCase(),
      LocationSelectionMode.parroquia || LocationSelectionMode.sector => null,
    };

    final String? cooldownKey = switch (location.mode) {
      LocationSelectionMode.sector =>
        cooldownKeyForSector(location.sectorId!),
      LocationSelectionMode.parroquia =>
        cooldownKeyForParroquia(location.parroquiaId!),
      LocationSelectionMode.h3Res8 ||
      LocationSelectionMode.gps ||
      LocationSelectionMode.manualPin =>
        precomputedH3 != null ? cooldownKeyForH3(precomputedH3) : null,
    };

    if (cooldownKey != null) {
      final blocked = _checkLocalCooldownBlock(
        kind: draft.kind,
        cooldownKey: cooldownKey,
        nowUtc: attemptNow,
      );
      if (blocked != null) {
        return blocked;
      }
    }

    final fixedHoraDeclaradaIso =
        draft.kind == ReportKind.caida
            ? (validation.resolvedHoraDeclaradaIso ??
                formatIso8601Vet(attemptNow))
            : null;

    // Si existe un retry_until global de 429 vigente, encolar pausado sin
    // emitir peticiones condenadas al rechazo 429.
    final activeRetryUntil = clampRetryUntil(
      _state.retryUntil,
      nowUtc: attemptNow,
    );
    if (activeRetryUntil != null) {
      final remainingSeconds = _ceilPositiveSeconds(
        activeRetryUntil.difference(attemptNow),
      );
      return _enqueueFromDraft(
        draft: draft,
        resolvedH3: precomputedH3,
        nowUtc: attemptNow,
        initialStatus: QueuedReportStatus.pausedByRateLimit,
        fixedHoraDeclaradaIso: fixedHoraDeclaradaIso,
        rateLimitRetryAfterSeconds: remainingSeconds,
      );
    }

    final payload = validation.payload!;
    final response =
        draft.kind == ReportKind.caida
            ? await _httpClient.postOutage(payload)
            : await _httpClient.postRestoration(payload);

    final responseNow = _nowUtc();

    switch (response) {
      case ReportHttpSuccess():
        final updatedCooldowns = _recordServerSuccessCooldowns(
          existing: _state.cooldowns,
          kind: draft.kind,
          location: location,
          responseH3Index: response.h3Index,
          nowUtc: responseNow,
        );
        _state = _state.copyWith(cooldowns: updatedCooldowns);
        await _persistState(_state);
        await _triggerMapRefresh();

        if (response.soloHistorico) {
          return ReportSubmissionHistoricOutage(
            h3Index: response.h3Index,
            h3Res7: response.h3Res7,
            estado: response.estado,
            ultimaActualizacion: response.ultimaActualizacion,
            persistenceWarning: _hasPersistenceWarning,
          );
        }
        return ReportSubmissionSuccess(
          h3Index: response.h3Index,
          h3Res7: response.h3Res7,
          estado: response.estado,
          ultimaActualizacion: response.ultimaActualizacion,
          message: ReportErrorMessages.formatSuccessStatus(response.estado),
          persistenceWarning: _hasPersistenceWarning,
        );

      case ReportHttpMalformedSuccess():
        // El servidor pudo persistir el reporte: no mostrar éxito falso ni
        // re-encolar; solo disparar refresco de lectura del mapa.
        await _triggerMapRefresh();
        return const ReportSubmissionUncertainSuccess();

      case ReportHttpCooldown():
        final serverKeys = _collectKnownServerKeys(location, precomputedH3);
        var updatedCooldowns = _state.cooldowns;
        final cooldownUntil =
            clampCooldownUntil(
              responseNow.add(Duration(seconds: response.remainingSeconds)),
              nowUtc: responseNow,
            ) ??
            responseNow.add(cooldownDuration);
        for (final key in serverKeys) {
          updatedCooldowns = _upsertCooldown(
            updatedCooldowns,
            CooldownEntry(
              key: key,
              kind: draft.kind,
              cooldownUntil: cooldownUntil,
              source: CooldownSource.server,
            ),
            nowUtc: responseNow,
          );
        }
        _state = _state.copyWith(cooldowns: updatedCooldowns);
        await _persistState(_state);
        return ReportSubmissionCooldownBlocked(
          remainingSeconds: response.remainingSeconds,
          fromServer: true,
          message: response.message,
          persistenceWarning: _hasPersistenceWarning,
        );

      case ReportHttpRateLimited():
        final newRetryUntil =
            clampRetryUntil(
              responseNow.add(Duration(seconds: response.retryAfterSeconds)),
              nowUtc: responseNow,
            ) ??
            responseNow.add(defaultRetryAfter);
        final effectiveRetryUntil = _maxTimestamp(
          clampRetryUntil(_state.retryUntil, nowUtc: responseNow),
          newRetryUntil,
        );
        final pausedItems = _markItemsPausedForRateLimit(_state.items);
        _state = _state.copyWith(
          items: pausedItems,
          retryUntil: effectiveRetryUntil,
        );

        final enqueueResult = await _enqueueFromDraft(
          draft: draft,
          resolvedH3: precomputedH3,
          nowUtc: responseNow,
          initialStatus: QueuedReportStatus.pausedByRateLimit,
          fixedHoraDeclaradaIso: fixedHoraDeclaradaIso,
          rateLimitRetryAfterSeconds: response.retryAfterSeconds,
          rateLimitMessage: response.message,
        );
        if (enqueueResult is! ReportSubmissionQueued) {
          // Persistimos igualmente retry_until aunque no se haya podido
          // encolar el ítem (fallo H3 o cooldown concurrente).
          await _persistState(_state);
        }
        return enqueueResult;

      case ReportHttpClientError():
        return ReportSubmissionRejected(
          errorCode: response.errorCode,
          message: response.userMessage,
        );

      case ReportHttpRetryableFailure():
        return _enqueueFromDraft(
          draft: draft,
          resolvedH3: precomputedH3,
          nowUtc: responseNow,
          initialStatus: QueuedReportStatus.waiting,
          fixedHoraDeclaradaIso: fixedHoraDeclaradaIso,
          queuedMessage: response.userMessage,
        );
    }
  }

  /// Vacía la cola de forma estrictamente secuencial (uno a la vez) respetando
  /// `retry_until` global y `next_attempt_at` por ítem.
  ///
  /// Dispara **exactamente una** llamada a `onMapRefreshNeeded` al finalizar si
  /// al menos un ítem terminó en `200 OK` válido o malformado.
  Future<void> drainQueue({required bool Function() isOnline}) async {
    if (_isDraining) return;
    _isDraining = true;

    var needsMapRefresh = false;
    try {
      await ensureLoaded();
      await _purgeAndPruneState(emitNotice: true, saveIfChanged: true);

      if (!isOnline()) return;

      final initialNow = _nowUtc();
      final initialRetryUntil = clampRetryUntil(
        _state.retryUntil,
        nowUtc: initialNow,
      );
      if (initialRetryUntil != null) {
        final paused = _markItemsPausedForRateLimit(_state.items);
        if (!listEquals(paused, _state.items)) {
          _state = _state.copyWith(items: paused);
          await _persistState(_state);
        }
        return;
      }

      final attemptedIds = <String>{};
      while (isOnline()) {
        final now = _nowUtc();
        final activeRetryUntil = clampRetryUntil(
          _state.retryUntil,
          nowUtc: now,
        );
        if (activeRetryUntil != null) {
          final paused = _markItemsPausedForRateLimit(_state.items);
          if (!listEquals(paused, _state.items)) {
            _state = _state.copyWith(items: paused);
            await _persistState(_state);
          }
          break;
        }

        await _purgeAndPruneState(emitNotice: true, saveIfChanged: true);
        final nextItem = _findNextEligibleItem(now, attemptedIds);
        if (nextItem == null) break;

        attemptedIds.add(nextItem.id);
        final outcome = await _transmitQueuedItem(
          nextItem,
          wasManualRetry: false,
        );
        if (outcome.needsMapRefresh) {
          needsMapRefresh = true;
        }
        if (outcome.hitRateLimit) {
          break;
        }
      }
    } finally {
      _isDraining = false;
    }

    if (needsMapRefresh) {
      await _triggerMapRefresh();
    }
  }

  /// Reintenta manualmente un ítem individual omitiendo `next_attempt_at` y
  /// permitiendo reintentar ítems en `pausedByAttempts`, pero respetando
  /// estrictamente `retry_until` global de `429`.
  Future<ReportSubmissionResult?> retryItem(String id) async {
    await ensureLoaded();
    if (_isDraining) return null;

    _isDraining = true;
    var needsMapRefresh = false;
    _TransmitOutcome? outcome;
    try {
      await _purgeAndPruneState(emitNotice: true, saveIfChanged: true);
      final now = _nowUtc();

      final target = _findItemById(id);
      if (target == null) return null;

      final activeRetryUntil = clampRetryUntil(_state.retryUntil, nowUtc: now);
      if (activeRetryUntil != null) {
        final remainingSeconds = _ceilPositiveSeconds(
          activeRetryUntil.difference(now),
        );
        final message = ReportErrorMessages.formatRateLimited(remainingSeconds);
        _onNotice?.call(message);
        return ReportSubmissionQueued(
          queuedItemId: id,
          isRateLimited: true,
          retryAfterSeconds: remainingSeconds,
          message: message,
          persistenceWarning: _hasPersistenceWarning,
        );
      }

      outcome = await _transmitQueuedItem(target, wasManualRetry: true);
      needsMapRefresh = outcome.needsMapRefresh;
    } finally {
      _isDraining = false;
    }

    if (needsMapRefresh) {
      await _triggerMapRefresh();
    }
    return outcome.result;
  }

  /// Cancela/elimina un ítem individual incluso si está en estado `sending`.
  ///
  /// Libera su marca de cooldown únicamente si `source == CooldownSource.pending`
  /// y no queda otro pendiente compartiendo la misma `(kind, cooldownKey)`.
  Future<bool> cancelItem(String id) async {
    await ensureLoaded();
    final target = _findItemById(id);
    if (target == null) return false;

    if (target.status == QueuedReportStatus.sending) {
      _cancelledInFlightIds.add(id);
    }

    final remaining = _state.items
        .where((item) => item.id != id)
        .toList(growable: false);
    final updatedCooldowns = _releasePendingCooldownsFor(
      _state.cooldowns,
      discardedPairs: [(target.kind, target.cooldownKey)],
      remainingItems: remaining,
    );

    _state = _state.copyWith(
      items: remaining,
      cooldowns: updatedCooldowns,
    );
    await _persistState(_state);
    return true;
  }

  Future<_TransmitOutcome> _transmitQueuedItem(
    QueuedReportItem preSendItem, {
    required bool wasManualRetry,
  }) async {
    // Marcamos el ítem como `sending` conservando una copia de `preSendItem`
    // (con su estado previo para aplicar correctamente la obs. QA #5).
    final sendingList = _replaceItem(
      _state.items,
      preSendItem.copyWith(status: QueuedReportStatus.sending),
    );
    _state = _state.copyWith(items: sendingList);
    await _persistState(_state);

    final deviceId = await _readCurrentDeviceId();
    final validation = buildPayloadFromQueuedItem(
      item: preSendItem,
      deviceId: deviceId,
    );

    if (!validation.isValid) {
      if (_cancelledInFlightIds.remove(preSendItem.id)) {
        return const _TransmitOutcome();
      }
      final remaining = _state.items
          .where((item) => item.id != preSendItem.id)
          .toList(growable: false);
      final updatedCooldowns = _releasePendingCooldownsFor(
        _state.cooldowns,
        discardedPairs: [(preSendItem.kind, preSendItem.cooldownKey)],
        remainingItems: remaining,
      );
      _state = _state.copyWith(items: remaining, cooldowns: updatedCooldowns);
      await _persistState(_state);
      _onNotice?.call(ReportErrorMessages.genericClientErrorMessage);
      return _TransmitOutcome(
        result: ReportSubmissionRejected(
          fieldErrors: validation.fieldErrors,
          message: ReportErrorMessages.genericClientErrorMessage,
        ),
      );
    }

    final payload = validation.payload!;
    final response =
        preSendItem.kind == ReportKind.caida
            ? await _httpClient.postOutage(payload)
            : await _httpClient.postRestoration(payload);

    // Si el usuario canceló este ítem mientras estaba en vuelo, descartamos
    // completamente la respuesta sin re-encolar ni mutar la lista.
    if (_cancelledInFlightIds.remove(preSendItem.id)) {
      return const _TransmitOutcome();
    }

    if (_findItemById(preSendItem.id) == null) {
      return const _TransmitOutcome();
    }

    final responseNow = _nowUtc();
    switch (response) {
      case ReportHttpSuccess():
        final remaining = _state.items
            .where((item) => item.id != preSendItem.id)
            .toList(growable: false);
        var updatedCooldowns = _upsertCooldown(
          _state.cooldowns,
          CooldownEntry(
            key: cooldownKeyForH3(response.h3Index),
            kind: preSendItem.kind,
            cooldownUntil: responseNow.add(cooldownDuration),
            source: CooldownSource.server,
          ),
          nowUtc: responseNow,
        );
        if (preSendItem.sectorId != null && preSendItem.sectorId! > 0) {
          updatedCooldowns = _upsertCooldown(
            updatedCooldowns,
            CooldownEntry(
              key: cooldownKeyForSector(preSendItem.sectorId!),
              kind: preSendItem.kind,
              cooldownUntil: responseNow.add(cooldownDuration),
              source: CooldownSource.server,
            ),
            nowUtc: responseNow,
          );
        }
        if (preSendItem.parroquiaId != null && preSendItem.parroquiaId! > 0) {
          updatedCooldowns = _upsertCooldown(
            updatedCooldowns,
            CooldownEntry(
              key: cooldownKeyForParroquia(preSendItem.parroquiaId!),
              kind: preSendItem.kind,
              cooldownUntil: responseNow.add(cooldownDuration),
              source: CooldownSource.server,
            ),
            nowUtc: responseNow,
          );
        }
        _state = _state.copyWith(items: remaining, cooldowns: updatedCooldowns);
        await _persistState(_state);

        final result =
            response.soloHistorico
                ? ReportSubmissionHistoricOutage(
                  h3Index: response.h3Index,
                  h3Res7: response.h3Res7,
                  estado: response.estado,
                  ultimaActualizacion: response.ultimaActualizacion,
                  persistenceWarning: _hasPersistenceWarning,
                )
                : ReportSubmissionSuccess(
                  h3Index: response.h3Index,
                  h3Res7: response.h3Res7,
                  estado: response.estado,
                  ultimaActualizacion: response.ultimaActualizacion,
                  message: ReportErrorMessages.formatSuccessStatus(
                    response.estado,
                  ),
                  persistenceWarning: _hasPersistenceWarning,
                );
        _onNotice?.call(result.message);
        return _TransmitOutcome(needsMapRefresh: true, result: result);

      case ReportHttpMalformedSuccess():
        final remaining = _state.items
            .where((item) => item.id != preSendItem.id)
            .toList(growable: false);
        _state = _state.copyWith(items: remaining);
        await _persistState(_state);
        _onNotice?.call(ReportErrorMessages.uncertainSuccessMessage);
        return const _TransmitOutcome(
          needsMapRefresh: true,
          result: ReportSubmissionUncertainSuccess(),
        );

      case ReportHttpCooldown():
        final remaining = _state.items
            .where((item) => item.id != preSendItem.id)
            .toList(growable: false);
        final cooldownUntil =
            clampCooldownUntil(
              responseNow.add(Duration(seconds: response.remainingSeconds)),
              nowUtc: responseNow,
            ) ??
            responseNow.add(cooldownDuration);
        final updatedCooldowns = _upsertCooldown(
          _state.cooldowns,
          CooldownEntry(
            key: _cooldownKeyForQueuedItem(preSendItem),
            kind: preSendItem.kind,
            cooldownUntil: cooldownUntil,
            source: CooldownSource.server,
          ),
          nowUtc: responseNow,
        );
        _state = _state.copyWith(items: remaining, cooldowns: updatedCooldowns);
        await _persistState(_state);
        _onNotice?.call(response.message);
        return _TransmitOutcome(
          result: ReportSubmissionCooldownBlocked(
            remainingSeconds: response.remainingSeconds,
            fromServer: true,
            message: response.message,
            persistenceWarning: _hasPersistenceWarning,
          ),
        );

      case ReportHttpClientError():
        final remaining = _state.items
            .where((item) => item.id != preSendItem.id)
            .toList(growable: false);
        final updatedCooldowns = _releasePendingCooldownsFor(
          _state.cooldowns,
          discardedPairs: [
            (preSendItem.kind, preSendItem.cooldownKey),
            (preSendItem.kind, _cooldownKeyForQueuedItem(preSendItem)),
          ],
          remainingItems: remaining,
        );
        _state = _state.copyWith(items: remaining, cooldowns: updatedCooldowns);
        await _persistState(_state);
        final noticeMessage =
            response.statusCode == 404 &&
                    preSendItem.sectorId != null &&
                    preSendItem.sectorId! > 0
                ? ReportErrorMessages.sectorNotFoundDiscardedMessage
                : (response.statusCode == 404 &&
                        preSendItem.parroquiaId != null &&
                        preSendItem.parroquiaId! > 0
                    ? ReportErrorMessages.parroquiaNotFoundDiscardedMessage
                    : response.userMessage);
        _onNotice?.call(noticeMessage);
        return _TransmitOutcome(
          result: ReportSubmissionRejected(
            errorCode: response.errorCode,
            message: noticeMessage,
          ),
        );

      case ReportHttpRateLimited():
        final newRetryUntil =
            clampRetryUntil(
              responseNow.add(Duration(seconds: response.retryAfterSeconds)),
              nowUtc: responseNow,
            ) ??
            responseNow.add(defaultRetryAfter);
        final effectiveRetryUntil = _maxTimestamp(
          clampRetryUntil(_state.retryUntil, nowUtc: responseNow),
          newRetryUntil,
        );
        // Restauramos el estado previo antes de aplicar pausa por 429 sin
        // consumir intentos de backoff (RF-08.6).
        final restored = _replaceItem(_state.items, preSendItem);
        final paused = _markItemsPausedForRateLimit(restored);
        _state = _state.copyWith(
          items: paused,
          retryUntil: effectiveRetryUntil,
        );
        await _persistState(_state);
        _onNotice?.call(response.message);
        return _TransmitOutcome(
          hitRateLimit: true,
          result: ReportSubmissionQueued(
            queuedItemId: preSendItem.id,
            isRateLimited: true,
            retryAfterSeconds: response.retryAfterSeconds,
            message: response.message,
            persistenceWarning: _hasPersistenceWarning,
          ),
        );

      case ReportHttpRetryableFailure():
        final updatedItem = applyRetryableFailure(
          preSendItem,
          nowUtc: responseNow,
          wasManualRetry: wasManualRetry,
        );
        _state = _state.copyWith(items: _replaceItem(_state.items, updatedItem));
        await _persistState(_state);
        return _TransmitOutcome(
          result: ReportSubmissionQueued(
            queuedItemId: updatedItem.id,
            isRateLimited: false,
            message: response.userMessage,
            persistenceWarning: _hasPersistenceWarning,
          ),
        );
    }
  }

  Future<ReportSubmissionResult> _enqueueFromDraft({
    required OutageFormDraft draft,
    required String? resolvedH3,
    required DateTime nowUtc,
    required QueuedReportStatus initialStatus,
    required String? fixedHoraDeclaradaIso,
    int? rateLimitRetryAfterSeconds,
    String? rateLimitMessage,
    String? queuedMessage,
  }) async {
    final location = draft.location!;
    final String? queuedH3;
    final int? queuedParroquiaId;
    final String? queuedParroquiaNombre;
    final int? queuedSectorId;
    final String? queuedSectorNombre;
    final String cooldownKey;

    if (location.mode == LocationSelectionMode.sector) {
      queuedH3 = null;
      queuedParroquiaId = null;
      queuedParroquiaNombre = null;
      queuedSectorId = location.sectorId;
      final trimmedSectorNombre = location.sectorNombre?.trim();
      queuedSectorNombre =
          (trimmedSectorNombre != null && trimmedSectorNombre.isNotEmpty)
              ? trimmedSectorNombre
              : null;
      cooldownKey = cooldownKeyForSector(location.sectorId!);
    } else if (location.mode == LocationSelectionMode.parroquia) {
      queuedH3 = null;
      queuedParroquiaId = location.parroquiaId;
      queuedParroquiaNombre = location.parroquiaNombre?.trim();
      queuedSectorId = null;
      queuedSectorNombre = null;
      cooldownKey = cooldownKeyForParroquia(location.parroquiaId!);
    } else {
      if (resolvedH3 == null || !isValidH3Res8Index(resolvedH3)) {
        return const ReportSubmissionH3ConversionFailed();
      }
      queuedH3 = resolvedH3.trim().toLowerCase();
      queuedParroquiaId = null;
      queuedParroquiaNombre = null;
      queuedSectorId = null;
      queuedSectorNombre = null;
      cooldownKey = cooldownKeyForH3(queuedH3);
    }

    // Re-verificamos cooldown/duplicado justo antes de persistir por si una
    // operación concurrente completó mientras esta petición estaba en vuelo.
    final blocked = _checkLocalCooldownBlock(
      kind: draft.kind,
      cooldownKey: cooldownKey,
      nowUtc: nowUtc,
    );
    if (blocked != null) {
      return blocked;
    }

    double? estimatedHours;
    if (draft.kind == ReportKind.caida) {
      final parsed =
          draft.estimatedHoursText.trim().isNotEmpty
              ? parseEstimatedHoursText(draft.estimatedHoursText)
              : validateEstimatedHoursValue(draft.estimatedHoursValue);
      estimatedHours = parsed.value;
    }

    final newItem = QueuedReportItem(
      id: _idGenerator(),
      kind: draft.kind,
      h3Index: queuedH3,
      parroquiaId: queuedParroquiaId,
      parroquiaNombre: queuedParroquiaNombre,
      sectorId: queuedSectorId,
      sectorNombre: queuedSectorNombre,
      horaDeclaradaIso:
          draft.kind == ReportKind.caida ? fixedHoraDeclaradaIso : null,
      franjaHabitual: draft.kind == ReportKind.caida ? draft.franjaHabitual : null,
      tiempoEstimadoHoras: estimatedHours,
      savedAt: nowUtc,
      status: initialStatus,
      cooldownKey: cooldownKey,
    );

    final candidateItems = <QueuedReportItem>[..._state.items, newItem];
    final fifoResult = enforceFifoLimit(candidateItems, nowUtc: nowUtc);

    var updatedCooldowns = _releasePendingCooldownsFor(
      _state.cooldowns,
      discardedPairs: [
        for (final d in fifoResult.discardedExpired)
          (d.item.kind, d.item.cooldownKey),
        for (final e in fifoResult.evictedFifo) (e.kind, e.cooldownKey),
      ],
      remainingItems: fifoResult.remaining,
    );

    final survived = fifoResult.remaining.any((item) => item.id == newItem.id);
    if (survived) {
      updatedCooldowns = _upsertCooldown(
        updatedCooldowns,
        CooldownEntry(
          key: cooldownKey,
          kind: draft.kind,
          cooldownUntil: nowUtc.add(cooldownDuration),
          source: CooldownSource.pending,
        ),
        nowUtc: nowUtc,
      );
    }

    _state = _state.copyWith(
      items: fifoResult.remaining,
      cooldowns: pruneCooldowns(updatedCooldowns, nowUtc),
    );
    await _persistState(_state);

    if (fifoResult.discardedExpired.isNotEmpty) {
      _emitDiscardedNotice(fifoResult.discardedExpired);
    }
    if (fifoResult.evictedFifo.isNotEmpty) {
      _emitFifoEvictedNotice(fifoResult.evictedFifo);
    }

    final isRateLimited =
        initialStatus == QueuedReportStatus.pausedByRateLimit;
    final message =
        isRateLimited
            ? (rateLimitMessage ??
                ReportErrorMessages.formatRateLimited(
                  rateLimitRetryAfterSeconds ?? defaultRetryAfter.inSeconds,
                ))
            : (queuedMessage ?? ReportErrorMessages.genericRetryableErrorMessage);

    return ReportSubmissionQueued(
      queuedItemId: newItem.id,
      isRateLimited: isRateLimited,
      retryAfterSeconds: rateLimitRetryAfterSeconds,
      message: message,
      persistenceWarning: _hasPersistenceWarning,
    );
  }

  Future<List<DiscardedQueueItem>> _purgeAndPruneState({
    required bool emitNotice,
    required bool saveIfChanged,
  }) async {
    final now = _nowUtc();
    final inspectable = <QueuedReportItem>[];
    for (final item in _state.items) {
      if (item.status != QueuedReportStatus.sending) {
        inspectable.add(item);
      }
    }

    final purge = purgeExpiredAndSkewedItems(inspectable, nowUtc: now);
    final remainingIds = {for (final item in purge.remaining) item.id};
    final activeRetryUntil = clampRetryUntil(_state.retryUntil, nowUtc: now);
    final rateLimitExpired = activeRetryUntil == null;

    final adjustedItems = <QueuedReportItem>[];
    var itemsChanged = purge.discarded.isNotEmpty;

    for (final item in _state.items) {
      if (item.status == QueuedReportStatus.sending) {
        adjustedItems.add(item);
        continue;
      }
      if (!remainingIds.contains(item.id)) {
        continue;
      }

      var current = item;
      if (current.nextAttemptAt != null) {
        final clampedNext = clampNextAttemptAt(
          current.nextAttemptAt,
          nowUtc: now,
        );
        if (clampedNext != current.nextAttemptAt) {
          current =
              clampedNext == null
                  ? current.copyWith(clearNextAttemptAt: true)
                  : current.copyWith(nextAttemptAt: clampedNext);
          itemsChanged = true;
        }
      }

      if (rateLimitExpired &&
          current.status == QueuedReportStatus.pausedByRateLimit) {
        final restoredStatus =
            current.retryCount >= maxAutoRetryAttempts
                ? QueuedReportStatus.pausedByAttempts
                : (current.retryCount > 0
                    ? QueuedReportStatus.waitingRetry
                    : QueuedReportStatus.waiting);
        current = current.copyWith(
          status: restoredStatus,
          clearNextAttemptAt: restoredStatus == QueuedReportStatus.pausedByAttempts,
        );
        itemsChanged = true;
      }

      adjustedItems.add(current);
    }

    var updatedCooldowns = _releasePendingCooldownsFor(
      _state.cooldowns,
      discardedPairs: [
        for (final d in purge.discarded) (d.item.kind, d.item.cooldownKey),
      ],
      remainingItems: adjustedItems,
    );
    updatedCooldowns = pruneCooldowns(updatedCooldowns, now);

    final retryUntilChanged = activeRetryUntil != _state.retryUntil;
    final cooldownsChanged = !listEquals(updatedCooldowns, _state.cooldowns);

    if (itemsChanged || retryUntilChanged || cooldownsChanged) {
      _state = OfflineQueueState(
        items: adjustedItems,
        retryUntil: activeRetryUntil,
        cooldowns: updatedCooldowns,
      );
      if (saveIfChanged) {
        await _persistState(_state);
      }
    }

    if (emitNotice && purge.discarded.isNotEmpty) {
      _emitDiscardedNotice(purge.discarded);
    }
    return purge.discarded;
  }

  Future<String> _readCurrentDeviceId() async {
    final deviceId = await _deviceIdService.getOrCreateDeviceId();
    if (_deviceIdService.hadPersistenceWarning && !_deviceIdWarningEmitted) {
      _deviceIdWarningEmitted = true;
      _onNotice?.call(ReportErrorMessages.persistenceFallbackMessage);
    }
    return deviceId;
  }

  Future<String?> _safeLatLngToRes8(GeoPoint point) async {
    try {
      final raw = await _h3CellIndexer.latLngToRes8Index(point);
      if (raw == null) return null;
      final normalized = raw.trim().toLowerCase();
      return isValidH3Res8Index(normalized) ? normalized : null;
    } on Object {
      return null;
    }
  }

  ReportSubmissionCooldownBlocked? _checkLocalCooldownBlock({
    required ReportKind kind,
    required String cooldownKey,
    required DateTime nowUtc,
  }) {
    final normalizedKey = cooldownKey.trim().toLowerCase();
    final activeCooldown = findActiveCooldown(
      _state.cooldowns,
      kind: kind,
      key: normalizedKey,
      nowUtc: nowUtc,
    );
    final hasPending = _state.items.any(
      (item) =>
          item.kind == kind &&
          item.cooldownKey.trim().toLowerCase() == normalizedKey,
    );

    if (activeCooldown == null && !hasPending) {
      return null;
    }

    final remainingSeconds =
        activeCooldown != null
            ? _ceilPositiveSeconds(
              activeCooldown.cooldownUntil.difference(nowUtc),
            )
            : 0;
    return ReportSubmissionCooldownBlocked(
      remainingSeconds: remainingSeconds,
      fromServer: activeCooldown?.source == CooldownSource.server,
      message: ReportErrorMessages.formatCooldownActive(remainingSeconds),
      persistenceWarning: _hasPersistenceWarning,
    );
  }

  List<CooldownEntry> _recordServerSuccessCooldowns({
    required List<CooldownEntry> existing,
    required ReportKind kind,
    required ReportLocationSpec location,
    required String responseH3Index,
    required DateTime nowUtc,
  }) {
    final until = nowUtc.add(cooldownDuration);
    var updated = _upsertCooldown(
      existing,
      CooldownEntry(
        key: cooldownKeyForH3(responseH3Index),
        kind: kind,
        cooldownUntil: until,
        source: CooldownSource.server,
      ),
      nowUtc: nowUtc,
    );

    if (location.mode == LocationSelectionMode.sector &&
        location.sectorId != null &&
        location.sectorId! > 0) {
      updated = _upsertCooldown(
        updated,
        CooldownEntry(
          key: cooldownKeyForSector(location.sectorId!),
          kind: kind,
          cooldownUntil: until,
          source: CooldownSource.server,
        ),
        nowUtc: nowUtc,
      );
    }

    if (location.mode == LocationSelectionMode.parroquia &&
        location.parroquiaId != null &&
        location.parroquiaId! > 0) {
      updated = _upsertCooldown(
        updated,
        CooldownEntry(
          key: cooldownKeyForParroquia(location.parroquiaId!),
          kind: kind,
          cooldownUntil: until,
          source: CooldownSource.server,
        ),
        nowUtc: nowUtc,
      );
    }
    return updated;
  }

  List<String> _collectKnownServerKeys(
    ReportLocationSpec location,
    String? precomputedH3,
  ) {
    final keys = <String>{};
    if (location.mode == LocationSelectionMode.sector &&
        location.sectorId != null &&
        location.sectorId! > 0) {
      keys.add(cooldownKeyForSector(location.sectorId!));
    }
    if (location.mode == LocationSelectionMode.parroquia &&
        location.parroquiaId != null &&
        location.parroquiaId! > 0) {
      keys.add(cooldownKeyForParroquia(location.parroquiaId!));
    }
    if (precomputedH3 != null && isValidH3Res8Index(precomputedH3)) {
      keys.add(cooldownKeyForH3(precomputedH3));
    }
    return keys.toList(growable: false);
  }

  static String _cooldownKeyForQueuedItem(QueuedReportItem item) {
    if (item.sectorId != null && item.sectorId! > 0) {
      return cooldownKeyForSector(item.sectorId!);
    }
    if (item.parroquiaId != null && item.parroquiaId! > 0) {
      return cooldownKeyForParroquia(item.parroquiaId!);
    }
    if (item.h3Index != null && item.h3Index!.trim().isNotEmpty) {
      return cooldownKeyForH3(item.h3Index!);
    }
    return item.cooldownKey.trim().toLowerCase();
  }

  List<CooldownEntry> _upsertCooldown(
    List<CooldownEntry> existing,
    CooldownEntry incoming, {
    required DateTime nowUtc,
  }) {
    final clampedIncomingUntil = clampCooldownUntil(
      incoming.cooldownUntil,
      nowUtc: nowUtc,
    );
    if (clampedIncomingUntil == null) {
      return pruneCooldowns(existing, nowUtc);
    }

    final normalizedKey = incoming.key.trim().toLowerCase();
    final sanitizedIncoming = CooldownEntry(
      key: normalizedKey,
      kind: incoming.kind,
      cooldownUntil: clampedIncomingUntil,
      source: incoming.source,
    );

    final pruned = pruneCooldowns(existing, nowUtc);
    final result = <CooldownEntry>[];
    var replaced = false;

    for (final entry in pruned) {
      if (entry.kind != sanitizedIncoming.kind ||
          entry.key.trim().toLowerCase() != normalizedKey) {
        result.add(entry);
        continue;
      }

      if (replaced) continue;
      replaced = true;

      if (entry.source == CooldownSource.server &&
          sanitizedIncoming.source == CooldownSource.pending) {
        result.add(entry);
      } else if (entry.source == CooldownSource.pending &&
          sanitizedIncoming.source == CooldownSource.pending) {
        result.add(
          entry.cooldownUntil.isAfter(sanitizedIncoming.cooldownUntil)
              ? entry
              : sanitizedIncoming,
        );
      } else {
        result.add(sanitizedIncoming);
      }
    }

    if (!replaced) {
      result.add(sanitizedIncoming);
    }
    return List<CooldownEntry>.unmodifiable(result);
  }

  List<CooldownEntry> _releasePendingCooldownsFor(
    List<CooldownEntry> existing, {
    required List<(ReportKind, String)> discardedPairs,
    required List<QueuedReportItem> remainingItems,
  }) {
    if (discardedPairs.isEmpty || existing.isEmpty) {
      return existing;
    }

    final normalizedPairs = {
      for (final pair in discardedPairs)
        (pair.$1, pair.$2.trim().toLowerCase()),
    };

    final kept = <CooldownEntry>[];
    for (final entry in existing) {
      final matchesDropped = normalizedPairs.contains(
        (entry.kind, entry.key.trim().toLowerCase()),
      );
      if (matchesDropped && shouldReleaseCooldownOnDrop(entry, remainingItems)) {
        continue;
      }
      kept.add(entry);
    }
    return List<CooldownEntry>.unmodifiable(kept);
  }

  List<QueuedReportItem> _markItemsPausedForRateLimit(
    List<QueuedReportItem> items,
  ) {
    return items
        .map((item) {
          if (item.status == QueuedReportStatus.sending ||
              item.status == QueuedReportStatus.pausedByAttempts ||
              item.status == QueuedReportStatus.pausedByRateLimit) {
            return item;
          }
          return item.copyWith(status: QueuedReportStatus.pausedByRateLimit);
        })
        .toList(growable: false);
  }

  QueuedReportItem? _findNextEligibleItem(
    DateTime nowUtc,
    Set<String> attemptedIds,
  ) {
    for (final item in _state.items) {
      if (attemptedIds.contains(item.id)) continue;
      if (item.status != QueuedReportStatus.waiting &&
          item.status != QueuedReportStatus.waitingRetry) {
        continue;
      }
      if (item.nextAttemptAt != null &&
          item.nextAttemptAt!.toUtc().isAfter(nowUtc)) {
        continue;
      }
      return item;
    }
    return null;
  }

  QueuedReportItem? _findItemById(String id) {
    for (final item in _state.items) {
      if (item.id == id) return item;
    }
    return null;
  }

  List<QueuedReportItem> _replaceItem(
    List<QueuedReportItem> items,
    QueuedReportItem replacement,
  ) {
    return items
        .map((item) => item.id == replacement.id ? replacement : item)
        .toList(growable: false);
  }

  Future<void> _persistState(OfflineQueueState state) async {
    final saved = await _queueStore.save(state);
    if (!saved) {
      _onNotice?.call(ReportErrorMessages.persistenceFallbackMessage);
    }
  }

  Future<void> _triggerMapRefresh() async {
    await _onMapRefreshNeeded?.call();
  }

  void _emitDiscardedNotice(List<DiscardedQueueItem> discarded) {
    final count = discarded.length;
    if (count == 0) return;
    final message =
        count == 1
            ? 'Se descartó 1 reporte pendiente por expiración o desfase de reloj.'
            : 'Se descartaron $count reportes pendientes por expiración o desfase de reloj.';
    _onNotice?.call(message);
  }

  void _emitFifoEvictedNotice(List<QueuedReportItem> evicted) {
    final count = evicted.length;
    if (count == 0) return;
    final message =
        count == 1
            ? 'Cola llena (máximo $maxQueueItems): se descartó el reporte más antiguo.'
            : 'Cola llena (máximo $maxQueueItems): se descartaron $count reportes antiguos.';
    _onNotice?.call(message);
  }

  static DateTime _maxTimestamp(DateTime? a, DateTime b) {
    if (a == null) return b;
    return a.isAfter(b) ? a : b;
  }

  static int _ceilPositiveSeconds(Duration diff) {
    if (diff <= Duration.zero) return 0;
    return (diff.inMilliseconds + 999) ~/ 1000;
  }
}

final class _TransmitOutcome {
  const _TransmitOutcome({
    this.needsMapRefresh = false,
    this.hitRateLimit = false,
    this.result,
  });

  final bool needsMapRefresh;
  final bool hitRateLimit;
  final ReportSubmissionResult? result;
}
