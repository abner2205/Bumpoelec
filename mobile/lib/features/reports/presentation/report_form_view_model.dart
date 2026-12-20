import 'dart:async';

import 'package:bumpoelec_mobile/core/location/location_service.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/domain/venezuela_geo_validator.dart';
import 'package:bumpoelec_mobile/features/reports/data/report_repository.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_validation.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier, immutable, mapEquals;

/// Snapshot inmutable del estado de presentación del formulario único de reporte.
///
/// Por privacidad estricta (RF-10.4), [toString] nunca imprime coordenadas GPS
/// ni [manualPinCenter].
@immutable
class ReportFormState {
  ReportFormState({
    this.isOpen = false,
    this.draft = const OutageFormDraft(),
    this.isSubmitting = false,
    this.isLocating = false,
    this.isPickingManualPin = false,
    this.manualPinCenter,
    this.manualPinInsideVenezuela = false,
    Map<ReportField, String> fieldErrors = const {},
    this.locationError,
    this.locationOutcomeStatus,
    this.submitFeedback,
    this.shouldCloseModal = false,
    this.isApproximateLocation = false,
    this.pendingNotice,
  }) : fieldErrors = Map<ReportField, String>.unmodifiable(fieldErrors);

  final bool isOpen;
  final OutageFormDraft draft;
  final bool isSubmitting;
  final bool isLocating;
  final bool isPickingManualPin;
  final GeoPoint? manualPinCenter;
  final bool manualPinInsideVenezuela;
  final Map<ReportField, String> fieldErrors;
  final String? locationError;
  final LocationOutcomeStatus? locationOutcomeStatus;
  final ReportSubmissionResult? submitFeedback;
  final bool shouldCloseModal;
  final bool isApproximateLocation;
  final String? pendingNotice;

  /// Indica si se debe mostrar acceso directo a Ajustes de Ubicación.
  bool get canOpenLocationSettings =>
      locationOutcomeStatus == LocationOutcomeStatus.serviceDisabled;

  /// Indica si se debe mostrar acceso directo a Ajustes de la aplicación.
  bool get canOpenAppSettings =>
      locationOutcomeStatus == LocationOutcomeStatus.permissionDeniedForever;

  ReportFormState copyWith({
    bool? isOpen,
    OutageFormDraft? draft,
    bool? isSubmitting,
    bool? isLocating,
    bool? isPickingManualPin,
    GeoPoint? manualPinCenter,
    bool clearManualPinCenter = false,
    bool? manualPinInsideVenezuela,
    Map<ReportField, String>? fieldErrors,
    String? locationError,
    bool clearLocationError = false,
    LocationOutcomeStatus? locationOutcomeStatus,
    bool clearLocationOutcomeStatus = false,
    ReportSubmissionResult? submitFeedback,
    bool clearSubmitFeedback = false,
    bool? shouldCloseModal,
    bool? isApproximateLocation,
    String? pendingNotice,
    bool clearPendingNotice = false,
  }) {
    return ReportFormState(
      isOpen: isOpen ?? this.isOpen,
      draft: draft ?? this.draft,
      isSubmitting: isSubmitting ?? this.isSubmitting,
      isLocating: isLocating ?? this.isLocating,
      isPickingManualPin: isPickingManualPin ?? this.isPickingManualPin,
      manualPinCenter:
          clearManualPinCenter
              ? null
              : (manualPinCenter ?? this.manualPinCenter),
      manualPinInsideVenezuela:
          manualPinInsideVenezuela ?? this.manualPinInsideVenezuela,
      fieldErrors: fieldErrors ?? this.fieldErrors,
      locationError:
          clearLocationError ? null : (locationError ?? this.locationError),
      locationOutcomeStatus:
          clearLocationOutcomeStatus
              ? null
              : (locationOutcomeStatus ?? this.locationOutcomeStatus),
      submitFeedback:
          clearSubmitFeedback ? null : (submitFeedback ?? this.submitFeedback),
      shouldCloseModal: shouldCloseModal ?? this.shouldCloseModal,
      isApproximateLocation:
          isApproximateLocation ?? this.isApproximateLocation,
      pendingNotice:
          clearPendingNotice ? null : (pendingNotice ?? this.pendingNotice),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReportFormState &&
          isOpen == other.isOpen &&
          draft == other.draft &&
          isSubmitting == other.isSubmitting &&
          isLocating == other.isLocating &&
          isPickingManualPin == other.isPickingManualPin &&
          manualPinCenter == other.manualPinCenter &&
          manualPinInsideVenezuela == other.manualPinInsideVenezuela &&
          mapEquals(fieldErrors, other.fieldErrors) &&
          locationError == other.locationError &&
          locationOutcomeStatus == other.locationOutcomeStatus &&
          submitFeedback == other.submitFeedback &&
          shouldCloseModal == other.shouldCloseModal &&
          isApproximateLocation == other.isApproximateLocation &&
          pendingNotice == other.pendingNotice;

  @override
  int get hashCode => Object.hash(
    isOpen,
    draft,
    isSubmitting,
    isLocating,
    isPickingManualPin,
    manualPinCenter,
    manualPinInsideVenezuela,
    Object.hashAllUnordered(fieldErrors.entries),
    locationError,
    locationOutcomeStatus,
    submitFeedback,
    shouldCloseModal,
    isApproximateLocation,
    pendingNotice,
  );

  @override
  String toString() =>
      'ReportFormState(isOpen: $isOpen, isSubmitting: $isSubmitting, '
      'isLocating: $isLocating, isPickingManualPin: $isPickingManualPin, '
      'hasManualPinCenter: ${manualPinCenter != null}, '
      'manualPinInsideVenezuela: $manualPinInsideVenezuela, '
      'locationOutcomeStatus: ${locationOutcomeStatus?.name}, '
      'isApproximateLocation: $isApproximateLocation, '
      'shouldCloseModal: $shouldCloseModal, '
      'fieldErrorsCount: ${fieldErrors.length}, '
      'hasLocationError: ${locationError != null}, '
      'hasPendingNotice: ${pendingNotice != null}, draft: $draft)';
}

/// ViewModel MVVM para el formulario único de reporte de caída/restablecimiento.
///
/// Implementa:
/// - Guardia síncrona *single-flight* total durante el envío (`RF-04.4`, obs. QA #6).
/// - Lectura GPS puntual (`8 s`) con errores diferenciados y validación local
///   Venezuela (`15 km`) (`RF-03.3`, `RF-03.4`, `RF-03.5`).
/// - Selector interactivo de pin manual (`RF-03.2`, `RF-03.6`).
/// - Preservación completa del borrador al volver de Ajustes / rotación /
///   pantalla dividida (`RF-03.8`).
/// - Política consistente ante cierre de modal o `paused` en vuelo (`RF-06.10`,
///   obs. QA #2): nunca aborta el `POST` ya enviado y reporta el resultado al
///   completar.
class ReportFormViewModel extends ChangeNotifier {
  ReportFormViewModel({
    required this._reportRepository,
    required this._locationService,
    DateTime Function()? clock,
    this._onResultNotice,
    this._onQueueChanged,
  }) : _clock = clock ?? _defaultUtcClock;

  final ReportRepository _reportRepository;
  final LocationService _locationService;
  final DateTime Function() _clock;
  final void Function(String message)? _onResultNotice;
  final void Function()? _onQueueChanged;

  ReportFormState _state = ReportFormState();
  VenezuelaGeoValidator _geoValidator = VenezuelaGeoValidator(
    stateBoundaries: const [],
  );

  bool _isSubmitting = false;
  bool _isLocating = false;
  bool _isPaused = false;
  bool _returnedFromSettingsCheckPending = false;
  bool _disposed = false;
  int _locationRequestGeneration = 0;

  static DateTime _defaultUtcClock() => DateTime.now().toUtc();

  /// Snapshot inmutable actual del formulario.
  ReportFormState get state => _state;

  /// Abre un formulario limpio desde el botón flotante `"Reportar"`.
  ///
  /// Por defecto inicia listo para elegir GPS o pin manual; si [autoRequestGps]
  /// es `true`, dispara inmediatamente una lectura GPS puntual de `8 s`.
  void openFromFloatingButton({
    ReportKind initialKind = ReportKind.caida,
    required List<AdminBoundaryFeature> estadosBoundaries,
    GeoPoint? initialCenter,
    bool autoRequestGps = false,
  }) {
    if (_disposed || _isSubmitting) return;

    _locationRequestGeneration++;
    _isLocating = false;
    _returnedFromSettingsCheckPending = false;
    _geoValidator = VenezuelaGeoValidator(stateBoundaries: estadosBoundaries);

    final initialInside =
        initialCenter != null && _checkCenterInside(initialCenter) == null;

    _setState(
      ReportFormState(
        isOpen: true,
        draft: OutageFormDraft(kind: initialKind),
        manualPinCenter: initialCenter,
        manualPinInsideVenezuela: initialInside,
      ),
    );

    if (autoRequestGps) {
      unawaited(requestGpsLocation());
    }
  }

  /// Abre el formulario con una zona (`h3Res8` o `parroquia`) preseleccionada
  /// desde `"Reportar en esta zona"` (RF-02.2).
  void openForZone({
    required ReportLocationSpec preselectedLocation,
    ReportKind initialKind = ReportKind.caida,
    required List<AdminBoundaryFeature> estadosBoundaries,
  }) {
    if (_disposed || _isSubmitting) return;

    _locationRequestGeneration++;
    _isLocating = false;
    _returnedFromSettingsCheckPending = false;
    _geoValidator = VenezuelaGeoValidator(stateBoundaries: estadosBoundaries);

    _setState(
      ReportFormState(
        isOpen: true,
        draft: OutageFormDraft(
          kind: initialKind,
          location: preselectedLocation,
        ),
      ),
    );
  }

  /// Cambia entre `"Sin luz"` y `"Ya volvió la luz"` sin auto-enviar (RF-04.3).
  void setKind(ReportKind kind) {
    if (_disposed || _isSubmitting) return;
    if (_state.draft.kind == kind) return;

    final nextErrors = Map<ReportField, String>.from(_state.fieldErrors);
    if (kind == ReportKind.restablecimiento) {
      nextErrors.remove(ReportField.horaDeclarada);
      nextErrors.remove(ReportField.franjaHabitual);
      nextErrors.remove(ReportField.tiempoEstimadoHoras);
    }

    _setState(
      _state.copyWith(
        draft: _state.draft.copyWith(kind: kind),
        fieldErrors: nextErrors,
        clearSubmitFeedback: true,
      ),
    );
  }

  /// Establece manualmente la ubicación del borrador (p. ej., cambio desde
  /// preselección — RF-03.7).
  void setLocation(ReportLocationSpec location) {
    if (_disposed || _isSubmitting) return;

    _locationRequestGeneration++;
    _isLocating = false;

    final nextErrors = Map<ReportField, String>.from(_state.fieldErrors)
      ..remove(ReportField.location);

    _setState(
      _state.copyWith(
        draft: _state.draft.copyWith(location: location),
        isLocating: false,
        fieldErrors: nextErrors,
        clearLocationError: true,
        clearLocationOutcomeStatus: true,
        isApproximateLocation:
            location.mode == LocationSelectionMode.gps &&
            _state.isApproximateLocation,
        clearSubmitFeedback: true,
      ),
    );
  }

  /// Alterna entre "hora actual" y hora específica pasada en `VET`.
  void setUseCurrentTime(bool useCurrentTime) {
    if (_disposed || _isSubmitting) return;

    final nextErrors = Map<ReportField, String>.from(_state.fieldErrors);
    if (useCurrentTime) {
      nextErrors.remove(ReportField.horaDeclarada);
    }

    _setState(
      _state.copyWith(
        draft: _state.draft.copyWith(useCurrentTime: useCurrentTime),
        fieldErrors: nextErrors,
        clearSubmitFeedback: true,
      ),
    );
  }

  /// Define una hora específica en `VET` (`UTC-4`).
  void setSelectedHourVet(VetTimeOfDay? hour) {
    if (_disposed || _isSubmitting) return;

    final nextErrors = Map<ReportField, String>.from(_state.fieldErrors)
      ..remove(ReportField.horaDeclarada);

    _setState(
      _state.copyWith(
        draft:
            hour == null
                ? _state.draft.copyWith(clearSelectedHourVet: true)
                : _state.draft.copyWith(
                  useCurrentTime: false,
                  selectedHourVet: hour,
                ),
        fieldErrors: nextErrors,
        clearSubmitFeedback: true,
      ),
    );
  }

  /// Selecciona o deselecciona (`null`) un chip de `franja_habitual`.
  void setFranjaHabitual(FranjaHabitual? franja) {
    if (_disposed || _isSubmitting) return;

    final nextErrors = Map<ReportField, String>.from(_state.fieldErrors)
      ..remove(ReportField.franjaHabitual);

    _setState(
      _state.copyWith(
        draft:
            franja == null
                ? _state.draft.copyWith(clearFranjaHabitual: true)
                : _state.draft.copyWith(franjaHabitual: franja),
        fieldErrors: nextErrors,
        clearSubmitFeedback: true,
      ),
    );
  }

  /// Actualiza el texto libre de `tiempo_estimado_horas` aceptando `,` o `.`.
  void setEstimatedHoursText(String text) {
    if (_disposed || _isSubmitting) return;

    final parsed = parseEstimatedHoursText(text);
    final nextErrors = Map<ReportField, String>.from(_state.fieldErrors);
    final OutageFormDraft nextDraft;

    if (parsed.isValid) {
      nextErrors.remove(ReportField.tiempoEstimadoHoras);
      nextDraft =
          parsed.value == null
              ? _state.draft.copyWith(
                estimatedHoursText: text,
                clearEstimatedHoursValue: true,
              )
              : _state.draft.copyWith(
                estimatedHoursText: text,
                estimatedHoursValue: parsed.value,
              );
    } else {
      nextErrors[ReportField.tiempoEstimadoHoras] =
          parsed.errorMessage ??
          ReportErrorMessages.invalidEstimatedHoursMessage;
      nextDraft = _state.draft.copyWith(
        estimatedHoursText: text,
        clearEstimatedHoursValue: true,
      );
    }

    _setState(
      _state.copyWith(
        draft: nextDraft,
        fieldErrors: nextErrors,
        clearSubmitFeedback: true,
      ),
    );
  }

  /// Actualiza el tiempo estimado desde el deslizador (`1.0..24.0`, paso `0.5`).
  void setEstimatedHoursSlider(double? value) {
    if (_disposed || _isSubmitting) return;

    final nextErrors = Map<ReportField, String>.from(_state.fieldErrors);
    if (value == null) {
      nextErrors.remove(ReportField.tiempoEstimadoHoras);
      _setState(
        _state.copyWith(
          draft: _state.draft.copyWith(
            estimatedHoursText: '',
            clearEstimatedHoursValue: true,
          ),
          fieldErrors: nextErrors,
          clearSubmitFeedback: true,
        ),
      );
      return;
    }

    final parsed = validateEstimatedHoursValue(value);
    if (!parsed.isValid || parsed.value == null) {
      nextErrors[ReportField.tiempoEstimadoHoras] =
          parsed.errorMessage ??
          ReportErrorMessages.invalidEstimatedHoursMessage;
      _setState(
        _state.copyWith(fieldErrors: nextErrors, clearSubmitFeedback: true),
      );
      return;
    }

    nextErrors.remove(ReportField.tiempoEstimadoHoras);
    final normalized = parsed.value!;
    _setState(
      _state.copyWith(
        draft: _state.draft.copyWith(
          estimatedHoursText: _formatEstimatedHoursSpanish(normalized),
          estimatedHoursValue: normalized,
        ),
        fieldErrors: nextErrors,
        clearSubmitFeedback: true,
      ),
    );
  }

  /// Ejecuta una lectura GPS puntual (`8 s`) diferenciando todos los fallos y
  /// validando localmente los límites de Venezuela (`15 km`).
  Future<void> requestGpsLocation() async {
    if (_disposed || _isSubmitting || _isLocating) return;

    final requestGen = ++_locationRequestGeneration;
    _isLocating = true;

    final nextErrors = Map<ReportField, String>.from(_state.fieldErrors)
      ..remove(ReportField.location);
    _setState(
      _state.copyWith(
        isLocating: true,
        fieldErrors: nextErrors,
        clearLocationError: true,
        clearLocationOutcomeStatus: true,
        clearSubmitFeedback: true,
      ),
    );

    final LocationOutcome outcome;
    try {
      outcome = await _locationService.requestCurrentLocation();
    } on Object {
      if (_disposed || requestGen != _locationRequestGeneration || _isSubmitting) {
        return;
      }
      _isLocating = false;
      _setState(
        _state.copyWith(
          isLocating: false,
          locationOutcomeStatus: LocationOutcomeStatus.sensorError,
          locationError:
              'Ocurrió un error al leer el sensor de ubicación. '
              'Intenta nuevamente o usa el pin manual en el mapa.',
          isApproximateLocation: false,
        ),
      );
      return;
    }

    if (_disposed || requestGen != _locationRequestGeneration || _isSubmitting) {
      return;
    }
    _isLocating = false;

    switch (outcome.status) {
      case LocationOutcomeStatus.serviceDisabled:
        _setState(
          _state.copyWith(
            isLocating: false,
            locationOutcomeStatus: LocationOutcomeStatus.serviceDisabled,
            locationError:
                'El servicio de ubicación (GPS) está desactivado. '
                'Actívalo en Ajustes o usa el pin manual en el mapa.',
            isApproximateLocation: false,
          ),
        );
      case LocationOutcomeStatus.permissionDeniedForever:
        _setState(
          _state.copyWith(
            isLocating: false,
            locationOutcomeStatus:
                LocationOutcomeStatus.permissionDeniedForever,
            locationError:
                'El permiso de ubicación fue denegado permanentemente. '
                'Habilítalo en Ajustes de la aplicación o usa el pin manual.',
            isApproximateLocation: false,
          ),
        );
      case LocationOutcomeStatus.permissionDenied:
        _setState(
          _state.copyWith(
            isLocating: false,
            locationOutcomeStatus: LocationOutcomeStatus.permissionDenied,
            locationError:
                'No se otorgó permiso de ubicación. '
                'Intenta nuevamente o usa el pin manual en el mapa.',
            isApproximateLocation: false,
          ),
        );
      case LocationOutcomeStatus.timeout:
        _setState(
          _state.copyWith(
            isLocating: false,
            locationOutcomeStatus: LocationOutcomeStatus.timeout,
            locationError:
                'No se pudo obtener tu ubicación en 8 segundos. '
                'Intenta nuevamente o usa el pin manual en el mapa.',
            isApproximateLocation: false,
          ),
        );
      case LocationOutcomeStatus.sensorError:
        _setState(
          _state.copyWith(
            isLocating: false,
            locationOutcomeStatus: LocationOutcomeStatus.sensorError,
            locationError:
                'Ocurrió un error al leer el sensor de ubicación. '
                'Intenta nuevamente o usa el pin manual en el mapa.',
            isApproximateLocation: false,
          ),
        );
      case LocationOutcomeStatus.success:
        final point = outcome.point;
        final validationError = _checkCenterInside(point);
        if (validationError != null) {
          final isInvalidCoords =
              point == null || !point.isFinite || !point.isValidWgs84;
          _setState(
            _state.copyWith(
              isLocating: false,
              locationOutcomeStatus:
                  isInvalidCoords ? LocationOutcomeStatus.sensorError : null,
              clearLocationOutcomeStatus: !isInvalidCoords,
              locationError: validationError,
              isApproximateLocation: false,
            ),
          );
          return;
        }

        final clearedErrors = Map<ReportField, String>.from(_state.fieldErrors)
          ..remove(ReportField.location);
        _setState(
          _state.copyWith(
            isLocating: false,
            draft: _state.draft.copyWith(
              location: ReportLocationSpec.gps(point!),
            ),
            fieldErrors: clearedErrors,
            locationOutcomeStatus: LocationOutcomeStatus.success,
            clearLocationError: true,
            isApproximateLocation: outcome.isApproximate,
          ),
        );
    }
  }

  /// Abre los Ajustes de Ubicación del sistema y marca reevaluación al volver.
  Future<bool> openLocationSettings() async {
    if (_disposed || _isSubmitting) return false;
    _returnedFromSettingsCheckPending = true;
    return _locationService.openLocationSettings();
  }

  /// Abre los Ajustes de la aplicación y marca reevaluación al volver.
  Future<bool> openAppSettings() async {
    if (_disposed || _isSubmitting) return false;
    _returnedFromSettingsCheckPending = true;
    return _locationService.openAppSettings();
  }

  /// Activa el modo de selector de pin manual centrado en [initialCenter].
  void startManualPinPicker(GeoPoint initialCenter) {
    if (_disposed || _isSubmitting) return;

    _locationRequestGeneration++;
    _isLocating = false;

    final error = _checkCenterInside(initialCenter);
    _setState(
      _state.copyWith(
        isLocating: false,
        isPickingManualPin: true,
        manualPinCenter: initialCenter,
        manualPinInsideVenezuela: error == null,
        locationError: error,
        clearLocationError: error == null,
        clearLocationOutcomeStatus: true,
        clearSubmitFeedback: true,
      ),
    );
  }

  /// Actualiza en vivo el centro del mapa durante el ajuste del pin manual.
  void updateManualPinCenter(GeoPoint center) {
    if (_disposed || _isSubmitting || !_state.isPickingManualPin) return;

    final error = _checkCenterInside(center);
    _setState(
      _state.copyWith(
        manualPinCenter: center,
        manualPinInsideVenezuela: error == null,
        locationError: error,
        clearLocationError: error == null,
      ),
    );
  }

  /// Confirma la posición del pin manual solo si es válida dentro de Venezuela.
  bool confirmManualPin() {
    if (_disposed || _isSubmitting || !_state.isPickingManualPin) return false;

    final center = _state.manualPinCenter;
    final error = _checkCenterInside(center);
    if (error != null || center == null) {
      _setState(
        _state.copyWith(
          manualPinInsideVenezuela: false,
          locationError: error ?? ReportErrorMessages.invalidCoordinatesMessage,
        ),
      );
      return false;
    }

    final nextErrors = Map<ReportField, String>.from(_state.fieldErrors)
      ..remove(ReportField.location);
    _setState(
      _state.copyWith(
        draft: _state.draft.copyWith(
          location: ReportLocationSpec.manualPin(center),
        ),
        isPickingManualPin: false,
        manualPinInsideVenezuela: true,
        fieldErrors: nextErrors,
        clearLocationError: true,
        clearLocationOutcomeStatus: true,
        isApproximateLocation: false,
        clearSubmitFeedback: true,
      ),
    );
    return true;
  }

  /// Cancela el modo selector de pin manual preservando la ubicación previa.
  void cancelManualPinPicker() {
    if (_disposed || _isSubmitting || !_state.isPickingManualPin) return;

    _setState(
      _state.copyWith(
        isPickingManualPin: false,
        clearLocationError: true,
      ),
    );
  }

  /// Envía el reporte actual aplicando guardia síncrona *single-flight*.
  ///
  /// Retorna `null` si ya hay un envío en curso o el ViewModel fue liberado.
  Future<ReportSubmissionResult?> submit() async {
    if (_disposed || _isSubmitting) return null;

    // Bloqueo síncrono inmediato en el mismo frame antes de cualquier await.
    _isSubmitting = true;
    _locationRequestGeneration++;
    _isLocating = false;

    final draftToSubmit = _state.draft;
    _setState(
      _state.copyWith(
        isSubmitting: true,
        isLocating: false,
        fieldErrors: const {},
        clearSubmitFeedback: true,
        shouldCloseModal: false,
      ),
    );

    ReportSubmissionResult result;
    try {
      result = await _reportRepository.submitReport(
        draftToSubmit,
        geoValidator: _geoValidator,
      );
    } on Object {
      result = ReportSubmissionRejected(
        message: ReportErrorMessages.genericClientErrorMessage,
      );
    }

    _isSubmitting = false;

    if (result is ReportSubmissionQueued) {
      _onQueueChanged?.call();
    }

    final completedWhileClosedOrPaused = !_state.isOpen || _isPaused;
    if (completedWhileClosedOrPaused) {
      _onResultNotice?.call(result.message);
    }

    if (_disposed) {
      return result;
    }

    switch (result) {
      case ReportSubmissionSuccess():
      case ReportSubmissionHistoricOutage():
      case ReportSubmissionUncertainSuccess():
      case ReportSubmissionQueued():
        _setState(
          _state.copyWith(
            isSubmitting: false,
            isOpen: false,
            isPickingManualPin: false,
            shouldCloseModal: !completedWhileClosedOrPaused,
            submitFeedback: result,
            pendingNotice:
                completedWhileClosedOrPaused ? result.message : null,
            clearPendingNotice: !completedWhileClosedOrPaused,
            fieldErrors: const {},
          ),
        );

      case ReportSubmissionRejected():
        _setState(
          _state.copyWith(
            isSubmitting: false,
            submitFeedback: result,
            fieldErrors: result.fieldErrors,
            shouldCloseModal: false,
            pendingNotice:
                completedWhileClosedOrPaused ? result.message : null,
            clearPendingNotice: !completedWhileClosedOrPaused,
          ),
        );

      case ReportSubmissionCooldownBlocked():
      case ReportSubmissionH3ConversionFailed():
      case ReportSubmissionPersistenceWarning():
        _setState(
          _state.copyWith(
            isSubmitting: false,
            submitFeedback: result,
            shouldCloseModal: false,
            pendingNotice:
                completedWhileClosedOrPaused ? result.message : null,
            clearPendingNotice: !completedWhileClosedOrPaused,
          ),
        );
    }

    return result;
  }

  /// Cierra la vista modal sin abortar un `POST` ya enviado en vuelo (RF-06.10).
  void closeModal() {
    if (_disposed) return;

    _locationRequestGeneration++;
    _isLocating = false;
    _returnedFromSettingsCheckPending = false;

    _setState(
      _state.copyWith(
        isOpen: false,
        isLocating: false,
        isPickingManualPin: false,
        shouldCloseModal: false,
      ),
    );
  }

  /// Maneja el evento `paused` cancelando solo lecturas UI no enviadas.
  ///
  /// No aborta el `POST` en vuelo (RF-06.10, obs. QA #2).
  void onLifecyclePaused() {
    if (_disposed) return;
    _isPaused = true;
    _locationRequestGeneration++;
    if (_isLocating) {
      _isLocating = false;
      _setState(_state.copyWith(isLocating: false));
    }
  }

  /// Maneja el evento `resumed` reevaluando permiso/GPS real si el usuario
  /// regresó de Ajustes, preservando intacto todo el borrador (RF-03.8).
  Future<void> onLifecycleResumed() async {
    if (_disposed) return;
    _isPaused = false;

    if (_state.isOpen &&
        _returnedFromSettingsCheckPending &&
        !_isSubmitting &&
        !_isLocating) {
      _returnedFromSettingsCheckPending = false;
      await requestGpsLocation();
    }
  }

  /// Limpia la bandera de cierre automático una vez procesada por la UI.
  void consumeShouldCloseModal() {
    if (_disposed || !_state.shouldCloseModal) return;
    _setState(_state.copyWith(shouldCloseModal: false));
  }

  /// Limpia el aviso pendiente una vez mostrado por la UI.
  void consumePendingNotice() {
    if (_disposed || _state.pendingNotice == null) return;
    _setState(_state.copyWith(clearPendingNotice: true));
  }

  /// Limpia el error/resultado de envío visible.
  void clearSubmitFeedback() {
    if (_disposed || _state.submitFeedback == null) return;
    _setState(_state.copyWith(clearSubmitFeedback: true));
  }

  /// Marca internamente la hora actual del reloj (útil para validaciones futuras).
  DateTime get currentUtcTime => _clock().toUtc();

  String? _checkCenterInside(GeoPoint? point) {
    if (point == null || !point.isFinite || !point.isValidWgs84) {
      return ReportErrorMessages.invalidCoordinatesMessage;
    }
    return switch (_geoValidator.check(point)) {
      VenezuelaCheckResult.inside => null,
      VenezuelaCheckResult.outside =>
        ReportErrorMessages.outsideVenezuelaMessage,
      VenezuelaCheckResult.unavailable =>
        ReportErrorMessages.unavailableBoundariesMessage,
    };
  }

  static String _formatEstimatedHoursSpanish(double value) {
    final rounded = (value * 2).round() / 2.0;
    if (rounded == rounded.roundToDouble()) {
      return rounded.toInt().toString();
    }
    return rounded.toStringAsFixed(1).replaceAll('.', ',');
  }

  void _setState(ReportFormState next) {
    if (_disposed || next == _state) return;
    _state = next;
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _locationRequestGeneration++;
    _isLocating = false;
    super.dispose();
  }
}
