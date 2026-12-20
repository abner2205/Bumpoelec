import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:flutter/foundation.dart' show immutable, mapEquals;

/// Tipo de reporte ciudadano soportado por el flujo de reportes.
enum ReportKind {
  caida('caida', 'Sin luz'),
  restablecimiento('restablecimiento', 'Ya volvió la luz');

  const ReportKind(this.apiValue, this.label);

  /// Token canónico interno/persistido del tipo de reporte.
  final String apiValue;

  /// Etiqueta visible en español en la interfaz.
  final String label;

  /// Parsea de forma segura [raw] hacia [ReportKind].
  static ReportKind? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.apiValue == normalized) return value;
    }
    return null;
  }
}

/// Origen de ubicación definido en `openapi.yaml`.
enum ReportOrigin {
  gps('gps'),
  manual('manual');

  const ReportOrigin(this.apiValue);

  final String apiValue;

  static ReportOrigin? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.apiValue == normalized) return value;
    }
    return null;
  }
}

/// Modo de selección de ubicación en el formulario de reporte.
enum LocationSelectionMode {
  gps,
  manualPin,
  h3Res8,
  parroquia,
  sector,
}

/// Hora local de Venezuela (`VET`, `UTC-4`) sin dependencia de la zona del SO.
@immutable
class VetTimeOfDay {
  const VetTimeOfDay({required this.hour, required this.minute});

  final int hour;
  final int minute;

  /// Indica si la hora y minuto están dentro de `[0..23]` y `[0..59]`.
  bool get isValid => hour >= 0 && hour <= 23 && minute >= 0 && minute <= 59;

  /// Formatea como `HH:MM`.
  String formatHm() {
    final hh = hour.toString().padLeft(2, '0');
    final mm = minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VetTimeOfDay && hour == other.hour && minute == other.minute;

  @override
  int get hashCode => Object.hash(hour, minute);

  @override
  String toString() => 'VetTimeOfDay(${formatHm()} VET)';
}

/// Campos validables del formulario de reporte para errores estructurados.
enum ReportField {
  location,
  horaDeclarada,
  franjaHabitual,
  tiempoEstimadoHoras,
  deviceId,
}

/// Especificación inmutable de la ubicación seleccionada en el borrador.
///
/// Las coordenadas [point] viven únicamente en memoria efímera del formulario;
/// [toString] nunca imprime `lat` ni `lng` para proteger la privacidad.
@immutable
class ReportLocationSpec {
  const ReportLocationSpec._({
    required this.mode,
    this.point,
    this.h3Index,
    this.parroquiaId,
    this.parroquiaNombre,
    this.sectorId,
    this.sectorNombre,
  });

  /// Ubicación obtenida mediante lectura GPS puntual (`origen = "gps"`).
  const ReportLocationSpec.gps(GeoPoint point)
    : this._(mode: LocationSelectionMode.gps, point: point);

  /// Ubicación elegida moviendo el pin manual (`origen = "manual"` con coords).
  const ReportLocationSpec.manualPin(GeoPoint point)
    : this._(mode: LocationSelectionMode.manualPin, point: point);

  /// Celda H3 de resolución 8 preseleccionada (`origen = "manual"`).
  const ReportLocationSpec.h3Res8(String h3Index)
    : this._(mode: LocationSelectionMode.h3Res8, h3Index: h3Index);

  /// Parroquia oficial preseleccionada (`origen = "manual"`).
  const ReportLocationSpec.parroquia({
    required int parroquiaId,
    String? parroquiaNombre,
  }) : this._(
         mode: LocationSelectionMode.parroquia,
         parroquiaId: parroquiaId,
         parroquiaNombre: parroquiaNombre,
       );

  /// Sector/urbanización OSM preseleccionado (`origen = "manual"`).
  const ReportLocationSpec.sector({
    required int sectorId,
    String? sectorNombre,
  }) : this._(
         mode: LocationSelectionMode.sector,
         sectorId: sectorId,
         sectorNombre: sectorNombre,
       );

  final LocationSelectionMode mode;
  final GeoPoint? point;
  final String? h3Index;
  final int? parroquiaId;
  final String? parroquiaNombre;
  final int? sectorId;
  final String? sectorNombre;

  /// Origen correspondiente según el contrato `openapi.yaml`.
  ReportOrigin get origin =>
      mode == LocationSelectionMode.gps
          ? ReportOrigin.gps
          : ReportOrigin.manual;

  /// Etiqueta legible en español sin exponer jamás coordenadas exactas.
  String get readableLabel {
    return switch (mode) {
      LocationSelectionMode.gps => 'Ubicación GPS actual',
      LocationSelectionMode.manualPin => 'Pin manual en el mapa',
      LocationSelectionMode.h3Res8 =>
        h3Index != null && h3Index!.trim().isNotEmpty
            ? 'Celda ${h3Index!.trim().toLowerCase()}'
            : 'Celda H3',
      LocationSelectionMode.parroquia =>
        parroquiaNombre != null && parroquiaNombre!.trim().isNotEmpty
            ? parroquiaNombre!.trim()
            : (parroquiaId != null ? 'Parroquia #$parroquiaId' : 'Parroquia'),
      LocationSelectionMode.sector =>
        sectorNombre != null && sectorNombre!.trim().isNotEmpty
            ? sectorNombre!.trim()
            : (sectorId != null ? 'Sector #$sectorId' : 'Sector'),
    };
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReportLocationSpec &&
          mode == other.mode &&
          point == other.point &&
          h3Index == other.h3Index &&
          parroquiaId == other.parroquiaId &&
          parroquiaNombre == other.parroquiaNombre &&
          sectorId == other.sectorId &&
          sectorNombre == other.sectorNombre;

  @override
  int get hashCode => Object.hash(
    mode,
    point,
    h3Index,
    parroquiaId,
    parroquiaNombre,
    sectorId,
    sectorNombre,
  );

  @override
  String toString() =>
      'ReportLocationSpec(mode: ${mode.name}, origin: ${origin.apiValue}, '
      'hasPoint: ${point != null}, h3Index: $h3Index, '
      'parroquiaId: $parroquiaId, parroquiaNombre: $parroquiaNombre, '
      'sectorId: $sectorId, sectorNombre: $sectorNombre, '
      'coords: [REDACTED])';
}

/// Estado inmutable del borrador del formulario único de reporte.
@immutable
class OutageFormDraft {
  const OutageFormDraft({
    this.kind = ReportKind.caida,
    this.location,
    this.useCurrentTime = true,
    this.selectedHourVet,
    this.franjaHabitual,
    this.estimatedHoursText = '',
    this.estimatedHoursValue,
  });

  final ReportKind kind;
  final ReportLocationSpec? location;
  final bool useCurrentTime;
  final VetTimeOfDay? selectedHourVet;
  final FranjaHabitual? franjaHabitual;
  final String estimatedHoursText;
  final double? estimatedHoursValue;

  OutageFormDraft copyWith({
    ReportKind? kind,
    ReportLocationSpec? location,
    bool clearLocation = false,
    bool? useCurrentTime,
    VetTimeOfDay? selectedHourVet,
    bool clearSelectedHourVet = false,
    FranjaHabitual? franjaHabitual,
    bool clearFranjaHabitual = false,
    String? estimatedHoursText,
    double? estimatedHoursValue,
    bool clearEstimatedHoursValue = false,
  }) {
    return OutageFormDraft(
      kind: kind ?? this.kind,
      location: clearLocation ? null : (location ?? this.location),
      useCurrentTime: useCurrentTime ?? this.useCurrentTime,
      selectedHourVet:
          clearSelectedHourVet
              ? null
              : (selectedHourVet ?? this.selectedHourVet),
      franjaHabitual:
          clearFranjaHabitual ? null : (franjaHabitual ?? this.franjaHabitual),
      estimatedHoursText: estimatedHoursText ?? this.estimatedHoursText,
      estimatedHoursValue:
          clearEstimatedHoursValue
              ? null
              : (estimatedHoursValue ?? this.estimatedHoursValue),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OutageFormDraft &&
          kind == other.kind &&
          location == other.location &&
          useCurrentTime == other.useCurrentTime &&
          selectedHourVet == other.selectedHourVet &&
          franjaHabitual == other.franjaHabitual &&
          estimatedHoursText == other.estimatedHoursText &&
          estimatedHoursValue == other.estimatedHoursValue;

  @override
  int get hashCode => Object.hash(
    kind,
    location,
    useCurrentTime,
    selectedHourVet,
    franjaHabitual,
    estimatedHoursText,
    estimatedHoursValue,
  );

  @override
  String toString() =>
      'OutageFormDraft(kind: ${kind.apiValue}, location: $location, '
      'useCurrentTime: $useCurrentTime, selectedHourVet: $selectedHourVet, '
      'franjaHabitual: ${franjaHabitual?.apiValue}, '
      'hasEstimatedHours: ${estimatedHoursValue != null || estimatedHoursText.trim().isNotEmpty})';
}

/// Los 5 estados exactos de un ítem en la cola offline según RF-09.2.
enum QueuedReportStatus {
  waiting('waiting', 'en espera'),
  sending('sending', 'enviando'),
  waitingRetry('waiting_retry', 'esperando reintento (error temporal)'),
  pausedByAttempts('paused_by_attempts', 'pausado por intentos'),
  pausedByRateLimit('paused_by_rate_limit', 'pausado por límite de solicitudes');

  const QueuedReportStatus(this.storageValue, this.label);

  /// Valor compacto persistido en disco.
  final String storageValue;

  /// Etiqueta exacta en español mostrada en la lista de pendientes.
  final String label;

  static QueuedReportStatus? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.storageValue == normalized || value.label == normalized) {
        return value;
      }
    }
    return null;
  }
}

/// Reporte pendiente en la cola offline.
///
/// Por privacidad estricta (RF-07.3), esta entidad jamás almacena `lat`, `lng`
/// ni `deviceId`; solo referencias territoriales agregadas (`h3Index` Res 8,
/// `parroquiaId` + `parroquiaNombre`, o `sectorId` + `sectorNombre`).
@immutable
class QueuedReportItem {
  const QueuedReportItem({
    required this.id,
    required this.kind,
    this.h3Index,
    this.parroquiaId,
    this.parroquiaNombre,
    this.sectorId,
    this.sectorNombre,
    this.horaDeclaradaIso,
    this.franjaHabitual,
    this.tiempoEstimadoHoras,
    required this.savedAt,
    this.retryCount = 0,
    this.nextAttemptAt,
    this.status = QueuedReportStatus.waiting,
    required this.cooldownKey,
  });

  final String id;
  final ReportKind kind;
  final String? h3Index;
  final int? parroquiaId;
  final String? parroquiaNombre;
  final int? sectorId;
  final String? sectorNombre;
  final String? horaDeclaradaIso;
  final FranjaHabitual? franjaHabitual;
  final double? tiempoEstimadoHoras;
  final DateTime savedAt;
  final int retryCount;
  final DateTime? nextAttemptAt;
  final QueuedReportStatus status;
  final String cooldownKey;

  bool get isOutage => kind == ReportKind.caida;

  /// Referencia legible para la interfaz (nunca incluye GPS exacto).
  String get readableLocationLabel {
    final sNombre = sectorNombre?.trim();
    if (sNombre != null && sNombre.isNotEmpty) {
      return sNombre;
    }
    if (sectorId != null && sectorId! > 0) {
      return 'Sector #$sectorId';
    }
    final nombre = parroquiaNombre?.trim();
    if (nombre != null && nombre.isNotEmpty) {
      return nombre;
    }
    if (parroquiaId != null && parroquiaId! > 0) {
      return 'Parroquia #$parroquiaId';
    }
    final h3 = h3Index?.trim().toLowerCase();
    if (h3 != null && h3.isNotEmpty) {
      return 'Celda $h3';
    }
    return 'Zona sin especificar';
  }

  QueuedReportItem copyWith({
    String? id,
    ReportKind? kind,
    String? h3Index,
    bool clearH3Index = false,
    int? parroquiaId,
    bool clearParroquiaId = false,
    String? parroquiaNombre,
    bool clearParroquiaNombre = false,
    int? sectorId,
    bool clearSectorId = false,
    String? sectorNombre,
    bool clearSectorNombre = false,
    String? horaDeclaradaIso,
    bool clearHoraDeclaradaIso = false,
    FranjaHabitual? franjaHabitual,
    bool clearFranjaHabitual = false,
    double? tiempoEstimadoHoras,
    bool clearTiempoEstimadoHoras = false,
    DateTime? savedAt,
    int? retryCount,
    DateTime? nextAttemptAt,
    bool clearNextAttemptAt = false,
    QueuedReportStatus? status,
    String? cooldownKey,
  }) {
    return QueuedReportItem(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      h3Index: clearH3Index ? null : (h3Index ?? this.h3Index),
      parroquiaId: clearParroquiaId ? null : (parroquiaId ?? this.parroquiaId),
      parroquiaNombre:
          clearParroquiaNombre
              ? null
              : (parroquiaNombre ?? this.parroquiaNombre),
      sectorId: clearSectorId ? null : (sectorId ?? this.sectorId),
      sectorNombre:
          clearSectorNombre ? null : (sectorNombre ?? this.sectorNombre),
      horaDeclaradaIso:
          clearHoraDeclaradaIso
              ? null
              : (horaDeclaradaIso ?? this.horaDeclaradaIso),
      franjaHabitual:
          clearFranjaHabitual ? null : (franjaHabitual ?? this.franjaHabitual),
      tiempoEstimadoHoras:
          clearTiempoEstimadoHoras
              ? null
              : (tiempoEstimadoHoras ?? this.tiempoEstimadoHoras),
      savedAt: savedAt ?? this.savedAt,
      retryCount: retryCount ?? this.retryCount,
      nextAttemptAt:
          clearNextAttemptAt ? null : (nextAttemptAt ?? this.nextAttemptAt),
      status: status ?? this.status,
      cooldownKey: cooldownKey ?? this.cooldownKey,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is QueuedReportItem &&
          id == other.id &&
          kind == other.kind &&
          h3Index == other.h3Index &&
          parroquiaId == other.parroquiaId &&
          parroquiaNombre == other.parroquiaNombre &&
          sectorId == other.sectorId &&
          sectorNombre == other.sectorNombre &&
          horaDeclaradaIso == other.horaDeclaradaIso &&
          franjaHabitual == other.franjaHabitual &&
          tiempoEstimadoHoras == other.tiempoEstimadoHoras &&
          savedAt == other.savedAt &&
          retryCount == other.retryCount &&
          nextAttemptAt == other.nextAttemptAt &&
          status == other.status &&
          cooldownKey == other.cooldownKey;

  @override
  int get hashCode => Object.hash(
    id,
    kind,
    h3Index,
    parroquiaId,
    parroquiaNombre,
    sectorId,
    sectorNombre,
    horaDeclaradaIso,
    franjaHabitual,
    tiempoEstimadoHoras,
    savedAt,
    retryCount,
    nextAttemptAt,
    status,
    cooldownKey,
  );

  @override
  String toString() =>
      'QueuedReportItem(id: $id, kind: ${kind.apiValue}, '
      'location: $readableLocationLabel, status: ${status.storageValue}, '
      'retryCount: $retryCount, cooldownKey: $cooldownKey)';
}

/// Procedencia de una marca de cooldown local (RF-07.5).
enum CooldownSource {
  /// Registrada localmente por un ítem pendiente aún no enviado.
  pending('pending'),

  /// Confirmada por el servidor mediante `200 OK` o `409 REPORT_COOLDOWN_ACTIVE`.
  server('server');

  const CooldownSource(this.apiValue);

  final String apiValue;

  static CooldownSource? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.apiValue == normalized) return value;
    }
    return null;
  }
}

/// Entrada persistida de cooldown territorial de 30 minutos sin GPS ni `device_id`.
@immutable
class CooldownEntry {
  const CooldownEntry({
    required this.key,
    required this.kind,
    required this.cooldownUntil,
    required this.source,
  });

  final String key;
  final ReportKind kind;
  final DateTime cooldownUntil;
  final CooldownSource source;

  CooldownEntry copyWith({
    String? key,
    ReportKind? kind,
    DateTime? cooldownUntil,
    CooldownSource? source,
  }) {
    return CooldownEntry(
      key: key ?? this.key,
      kind: kind ?? this.kind,
      cooldownUntil: cooldownUntil ?? this.cooldownUntil,
      source: source ?? this.source,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CooldownEntry &&
          key == other.key &&
          kind == other.kind &&
          cooldownUntil == other.cooldownUntil &&
          source == other.source;

  @override
  int get hashCode => Object.hash(key, kind, cooldownUntil, source);

  @override
  String toString() =>
      'CooldownEntry(key: $key, kind: ${kind.apiValue}, '
      'cooldownUntil: ${cooldownUntil.toUtc().toIso8601String()}, '
      'source: ${source.apiValue})';
}

/// Resultado tipado de un intento de envío de reporte.
sealed class ReportSubmissionResult {
  const ReportSubmissionResult({
    required this.message,
    this.persistenceWarning = false,
  });

  /// Mensaje seguro y legible en español para mostrar al usuario.
  final String message;

  /// Indica si hubo degradación a memoria por fallo de escritura en disco.
  final bool persistenceWarning;
}

/// `200 OK` válido para un reporte normal (no `solo_historico`).
final class ReportSubmissionSuccess extends ReportSubmissionResult {
  const ReportSubmissionSuccess({
    required this.h3Index,
    required this.h3Res7,
    required this.estado,
    required this.ultimaActualizacion,
    required super.message,
    super.persistenceWarning,
  });

  final String h3Index;
  final String h3Res7;
  final CellStatus estado;
  final DateTime ultimaActualizacion;
}

/// `200 OK` válido para caída con `solo_historico == true` (RF-06.3).
final class ReportSubmissionHistoricOutage extends ReportSubmissionResult {
  const ReportSubmissionHistoricOutage({
    required this.h3Index,
    required this.h3Res7,
    required this.estado,
    required this.ultimaActualizacion,
    super.message = ReportErrorMessages.soloHistoricoMessage,
    super.persistenceWarning,
  });

  final String h3Index;
  final String h3Res7;
  final CellStatus estado;
  final DateTime ultimaActualizacion;
}

/// `200 OK` con JSON truncado o malformado: estado incierto sin re-encolar (RF-06.4).
final class ReportSubmissionUncertainSuccess extends ReportSubmissionResult {
  const ReportSubmissionUncertainSuccess({
    super.message = ReportErrorMessages.uncertainSuccessMessage,
  });
}

/// Reporte guardado en la cola offline (error temporal o `429 RATE_LIMIT_EXCEEDED`).
final class ReportSubmissionQueued extends ReportSubmissionResult {
  const ReportSubmissionQueued({
    required this.queuedItemId,
    required this.isRateLimited,
    this.retryAfterSeconds,
    required super.message,
    super.persistenceWarning,
  });

  final String queuedItemId;
  final bool isRateLimited;
  final int? retryAfterSeconds;
}

/// Bloqueo por cooldown activo (local o `409 REPORT_COOLDOWN_ACTIVE`).
final class ReportSubmissionCooldownBlocked extends ReportSubmissionResult {
  const ReportSubmissionCooldownBlocked({
    required this.remainingSeconds,
    required this.fromServer,
    required super.message,
    super.persistenceWarning,
  });

  final int remainingSeconds;
  final bool fromServer;
}

/// Error de validación local o rechazo no reintentable (`400`/`404`/otro `4xx`).
final class ReportSubmissionRejected extends ReportSubmissionResult {
  ReportSubmissionRejected({
    this.errorCode,
    Map<ReportField, String> fieldErrors = const {},
    required super.message,
  }) : fieldErrors = Map<ReportField, String>.unmodifiable(fieldErrors);

  final String? errorCode;
  final Map<ReportField, String> fieldErrors;

  bool hasFieldError(ReportField field) => fieldErrors.containsKey(field);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReportSubmissionRejected &&
          errorCode == other.errorCode &&
          message == other.message &&
          mapEquals(fieldErrors, other.fieldErrors);

  @override
  int get hashCode =>
      Object.hash(errorCode, message, Object.hashAllUnordered(fieldErrors.entries));
}

/// Error inesperado al convertir `(lat, lng)` en `h3_index` Res 8 al encolar.
/// Conserva los datos del formulario sin persistir coordenadas exactas (RF-07.3).
final class ReportSubmissionH3ConversionFailed extends ReportSubmissionResult {
  const ReportSubmissionH3ConversionFailed({
    super.message = ReportErrorMessages.h3ConversionFailedMessage,
  });
}

/// Aviso discreto cuando el almacenamiento local falló y se trabaja en memoria.
final class ReportSubmissionPersistenceWarning extends ReportSubmissionResult {
  const ReportSubmissionPersistenceWarning({
    super.message = ReportErrorMessages.persistenceFallbackMessage,
  }) : super(persistenceWarning: true);
}

/// Textos propios y cerrados en español por `error.code` y tipo de respuesta.
///
/// Nunca expone `error.message` crudo del servidor, `device_id` ni GPS exacto.
abstract final class ReportErrorMessages {
  /// Texto exacto exigido por RF-06.3 cuando `solo_historico == true`.
  static const String soloHistoricoMessage =
      'Registrado como antecedente histórico; la zona continúa con luz.';

  static const String uncertainSuccessMessage =
      'No pudimos confirmar la respuesta del servidor. '
      'Refrescamos el mapa para que verifiques el estado de la zona.';

  static const String h3ConversionFailedMessage =
      'No pudimos procesar la ubicación para guardarla sin conexión. '
      'Conservamos tu reporte: puedes intentar de nuevo o cambiar a '
      '"Reportar en esta zona".';

  static const String persistenceFallbackMessage =
      'No se pudo guardar en el almacenamiento del dispositivo. '
      'Los datos se conservarán solo mientras la aplicación esté abierta.';

  static const String genericClientErrorMessage =
      'No pudimos procesar el reporte. Verifica los datos e intenta nuevamente.';

  static const String genericRetryableErrorMessage =
      'No hay conexión estable en este momento. Intentaremos enviar el reporte más tarde.';

  static const String outsideVenezuelaMessage =
      'La ubicación debe estar dentro de Venezuela (margen costero de 15 km).';

  static const String invalidCoordinatesMessage =
      'Las coordenadas ingresadas no son válidas.';

  static const String unavailableBoundariesMessage =
      'No pudimos verificar localmente los límites de Venezuela. '
      'Selecciona una zona o parroquia para reportar.';

  static const String invalidLocationCombinationMessage =
      'Selecciona una sola referencia de ubicación válida para enviar el reporte.';

  static const String notFoundMessage =
      'La zona o parroquia seleccionada ya no está disponible.';

  static const String sectorNotFoundDiscardedMessage =
      'El sector seleccionado ya no está disponible en el catálogo y se descartó el reporte pendiente.';

  static const String parroquiaNotFoundDiscardedMessage =
      'La parroquia seleccionada ya no está disponible en el catálogo y se descartó el reporte pendiente.';

  static const String invalidDeviceIdMessage =
      'No pudimos inicializar el identificador local del dispositivo.';

  static const String invalidEstimatedHoursMessage =
      'Ingresa un tiempo estimado entre 1 y 24 horas en pasos de 0,5 h.';

  static const String invalidFranjaMessage =
      'La franja horaria habitual seleccionada no es válida.';

  static const String invalidHourMessage =
      'Selecciona una hora válida en formato VET (UTC-4).';

  static const String hourTooOldMessage =
      'La hora del corte debe tener menos de 12 horas de antigüedad.';

  static const String hourTooFarInFutureMessage =
      'La hora del corte no puede adelantarse más de 5 minutos.';

  static const String requestTimeoutMessage =
      'La solicitud tardó demasiado. Guardamos el reporte para reintentarlo.';

  static const String payloadTooLargeMessage =
      'El reporte supera el tamaño permitido y no puede enviarse.';

  static const String unsupportedRequestMessage =
      'El formato del reporte no fue aceptado por el servicio.';

  static const String forbiddenMessage =
      'No tienes permiso para realizar esta acción en este momento.';

  /// Devuelve el texto propio en español asociado al [code] de `openapi.yaml`.
  static String forApiErrorCode(String? code) {
    final normalized = code?.trim().toUpperCase();
    return switch (normalized) {
      'VALIDATION_ERROR' => genericClientErrorMessage,
      'OUTSIDE_VENEZUELA' => outsideVenezuelaMessage,
      'INVALID_LOCATION_COMBINATION' => invalidLocationCombinationMessage,
      'NOT_FOUND' => notFoundMessage,
      'REPORT_COOLDOWN_ACTIVE' =>
        'Ya enviaste un reporte reciente del mismo tipo en esta zona.',
      'RATE_LIMIT_EXCEEDED' =>
        'Se alcanzó temporalmente el límite de solicitudes. Espera un momento antes de reintentar.',
      'SERVICE_UNAVAILABLE' => genericRetryableErrorMessage,
      'INTERNAL_ERROR' => genericRetryableErrorMessage,
      _ => genericClientErrorMessage,
    };
  }

  /// Mapea un código HTTP y `error.code` opcional a un mensaje propio seguro.
  static String forHttpStatus(int statusCode, {String? errorCode}) {
    if (errorCode != null && errorCode.trim().isNotEmpty) {
      final mapped = forApiErrorCode(errorCode);
      if (mapped != genericClientErrorMessage ||
          errorCode.trim().toUpperCase() == 'VALIDATION_ERROR') {
        return mapped;
      }
    }

    if (statusCode == 408) return requestTimeoutMessage;
    if (statusCode == 403) return forbiddenMessage;
    if (statusCode == 404) return notFoundMessage;
    if (statusCode == 413) return payloadTooLargeMessage;
    if (statusCode == 415) return unsupportedRequestMessage;
    if (statusCode == 429) return forApiErrorCode('RATE_LIMIT_EXCEEDED');
    if (statusCode >= 500) return genericRetryableErrorMessage;
    return genericClientErrorMessage;
  }

  /// Mensaje de cooldown activo sin valores negativos.
  static String formatCooldownActive(int remainingSeconds) {
    final safeSeconds = remainingSeconds < 0 ? 0 : remainingSeconds;
    if (safeSeconds == 0) {
      return 'Ya existe un reporte reciente del mismo tipo en esta zona. '
          'Intenta de nuevo en unos instantes.';
    }
    final waitText = _formatDurationSeconds(safeSeconds);
    return 'Ya existe un reporte reciente del mismo tipo en esta zona. '
        'Podrás reportar de nuevo en $waitText.';
  }

  /// Mensaje de límite temporal `429` sin valores negativos.
  static String formatRateLimited(int retryAfterSeconds) {
    final safeSeconds = retryAfterSeconds < 0 ? 0 : retryAfterSeconds;
    final waitText = _formatDurationSeconds(safeSeconds);
    return 'Límite de solicitudes alcanzado. Guardamos tu reporte para '
        'reintentarlo en $waitText.';
  }

  /// Mensaje discreto tras `200 OK` normal con el estado resultante.
  static String formatSuccessStatus(CellStatus status) {
    return switch (status) {
      CellStatus.sinLuzConfirmado =>
        'Reporte enviado. Estado de la zona: sin luz confirmado.',
      CellStatus.sinLuzProbable =>
        'Reporte enviado. Estado de la zona: sin luz probable.',
      CellStatus.conLuz =>
        'Reporte enviado. Estado de la zona: con luz.',
      CellStatus.sinDatos =>
        'Reporte enviado correctamente.',
    };
  }

  static String _formatDurationSeconds(int seconds) {
    if (seconds < 60) {
      return '$seconds s';
    }
    final minutes = (seconds + 59) ~/ 60;
    return '$minutes min';
  }
}
