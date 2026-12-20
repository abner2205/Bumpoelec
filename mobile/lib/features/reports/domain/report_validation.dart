import 'package:bumpoelec_mobile/core/device/device_id_service.dart';
import 'package:bumpoelec_mobile/features/map/domain/h3_boundary_service.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/domain/venezuela_geo_validator.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:flutter/foundation.dart' show immutable;

/// Desplazamiento fijo de hora legal de Venezuela (`VET = UTC-4`).
const Duration vetUtcOffset = Duration(hours: 4);

/// Antigüedad máxima estrictamente excluida para caídas (`< 12 h`).
const Duration maxOutageDeclaredAge = Duration(hours: 12);

/// Adelanto máximo tolerado para el reloj local al declarar una hora (`<= 5 min`).
const Duration maxDeclaredFutureSkew = Duration(minutes: 5);

/// Rango y paso permitidos para `tiempo_estimado_horas`.
const double minEstimatedHours = 1.0;
const double maxEstimatedHours = 24.0;
const double estimatedHoursStep = 0.5;

final RegExp _decimalInputRegex = RegExp(r'^[+-]?\d+(?:[.,]\d+)?$');
final BigInt _h3ResolutionMask = BigInt.from(0xF);

/// Resultado de validar y parsear `tiempo_estimado_horas` desde texto libre.
@immutable
class EstimatedHoursParseResult {
  const EstimatedHoursParseResult.valid(this.value) : errorMessage = null;
  const EstimatedHoursParseResult.invalid(this.errorMessage) : value = null;

  final double? value;
  final String? errorMessage;

  bool get isValid => errorMessage == null;
}

/// Resultado de validar y construir un payload JSON listo para enviar al backend.
@immutable
class ReportValidationResult {
  ReportValidationResult({
    this.payload,
    Map<ReportField, String> fieldErrors = const {},
    this.resolvedHoraDeclaradaIso,
  }) : fieldErrors = Map<ReportField, String>.unmodifiable(fieldErrors);

  final Map<String, Object?>? payload;
  final Map<ReportField, String> fieldErrors;
  final String? resolvedHoraDeclaradaIso;

  bool get isValid => fieldErrors.isEmpty && payload != null;
}

/// Extrae el número de resolución (`0..15`) de un índice hexagonal H3 válido.
///
/// Retorna `null` si el formato hexadecimal no es canónico.
int? extractH3Resolution(String h3Index) {
  final parsed = tryParseH3Index(h3Index);
  if (parsed == null) return null;
  return ((parsed >> 52) & _h3ResolutionMask).toInt();
}

/// Verifica que [h3Index] sea un índice hexadecimal H3 válido de resolución 8.
bool isValidH3Res8Index(String? h3Index) {
  if (h3Index == null) return false;
  final normalized = h3Index.trim();
  if (!isValidH3HexFormat(normalized)) return false;
  return extractH3Resolution(normalized) == 8;
}

/// Valida que [raw] sea exactamente uno de los 4 tokens canónicos de
/// `franja_habitual`: `manana`, `tarde`, `noche`, `irregular`.
FranjaHabitual? parseCanonicalFranja(Object? raw) {
  if (raw is! String) return null;
  final normalized = raw.trim();
  for (final value in FranjaHabitual.values) {
    if (value.apiValue == normalized) {
      return value;
    }
  }
  return null;
}

/// Convierte un instante UTC a sus componentes de hora legal venezolana (`UTC-4`).
///
/// El [DateTime] retornado conserva marca UTC únicamente para leer sus campos
/// de calendario (`year`, `month`, `day`, `hour`, `minute`, `second`) de forma
/// totalmente independiente de la zona horaria del dispositivo.
DateTime utcToVetWallClock(DateTime instantUtc) {
  return instantUtc.toUtc().subtract(vetUtcOffset);
}

/// Formatea un instante UTC como ISO-8601 invariante en zona explícita `-04:00`.
String formatIso8601Vet(DateTime instantUtc) {
  final vet = utcToVetWallClock(instantUtc);
  final yyyy = vet.year.toString().padLeft(4, '0');
  final mm = vet.month.toString().padLeft(2, '0');
  final dd = vet.day.toString().padLeft(2, '0');
  final hh = vet.hour.toString().padLeft(2, '0');
  final min = vet.minute.toString().padLeft(2, '0');
  final ss = vet.second.toString().padLeft(2, '0');
  return '$yyyy-$mm-${dd}T$hh:$min:$ss-04:00';
}

/// Formatea un instante UTC como ISO-8601 invariante con sufijo explícito `Z`.
String formatIso8601Utc(DateTime instantUtc) {
  final utc = instantUtc.toUtc();
  final yyyy = utc.year.toString().padLeft(4, '0');
  final mm = utc.month.toString().padLeft(2, '0');
  final dd = utc.day.toString().padLeft(2, '0');
  final hh = utc.hour.toString().padLeft(2, '0');
  final min = utc.minute.toString().padLeft(2, '0');
  final ss = utc.second.toString().padLeft(2, '0');
  return '$yyyy-$mm-${dd}T$hh:$min:${ss}Z';
}

/// Verifica si una cadena ISO-8601 posee zona horaria explícita (`Z` o `±HH:MM`).
bool hasExplicitIso8601Timezone(String iso) {
  final trimmed = iso.trim();
  return trimmed.endsWith('Z') ||
      RegExp(r'[+-]\d{2}:\d{2}$').hasMatch(trimmed);
}

/// Resuelve una hora específica `VET` (`UTC-4`) al instante UTC más cercano
/// en el pasado reciente, manejando correctamente el cruce de medianoche.
///
/// Ejemplo: a las `01:30 VET`, elegir `23:00` resuelve a `23:00 VET` del día
/// anterior en lugar de una hora futura.
/// Si la hora queda ligeramente adelantada (`> 5 min`) respecto a `nowVet`
/// pero el día anterior ya tendría `>= 12 h`, se conserva el día actual para
/// reportar explícitamente el error de adelanto futuro.
DateTime resolveSpecificVetHourToUtc(
  VetTimeOfDay selectedTime,
  DateTime nowUtc,
) {
  final vetNow = utcToVetWallClock(nowUtc);
  var candidateVet = DateTime.utc(
    vetNow.year,
    vetNow.month,
    vetNow.day,
    selectedTime.hour,
    selectedTime.minute,
  );

  final lead = candidateVet.difference(vetNow);
  if (lead > maxDeclaredFutureSkew) {
    final previousDayCandidate = candidateVet.subtract(const Duration(days: 1));
    final previousDayAge = vetNow.difference(previousDayCandidate);
    if (lead >= maxOutageDeclaredAge || previousDayAge < maxOutageDeclaredAge) {
      candidateVet = previousDayCandidate;
    }
  }

  return candidateVet.add(vetUtcOffset);
}

/// Valida que un instante declarado cumpla `< 12 h` de antigüedad y `<= 5 min`
/// de adelanto respecto a [nowUtc]. Retorna mensaje en español o `null` si es válido.
String? validateDeclaredTimestamp(DateTime declaredUtc, DateTime nowUtc) {
  final utcNow = nowUtc.toUtc();
  final utcDeclared = declaredUtc.toUtc();

  if (utcDeclared.difference(utcNow) > maxDeclaredFutureSkew) {
    return ReportErrorMessages.hourTooFarInFutureMessage;
  }
  if (utcNow.difference(utcDeclared) >= maxOutageDeclaredAge) {
    return ReportErrorMessages.hourTooOldMessage;
  }
  return null;
}

/// Parsea y valida `tiempo_estimado_horas` desde texto aceptando `,` o `.`.
///
/// Vacío o nulo es válido y produce `value: null`.
/// Cualquier número debe ser finito, dentro de `[1.0, 24.0]` y en pasos exactos
/// de `0,5 h`, devolviendo un [double] invariante para serialización JSON.
EstimatedHoursParseResult parseEstimatedHoursText(String? rawText) {
  if (rawText == null) {
    return const EstimatedHoursParseResult.valid(null);
  }
  final trimmed = rawText.trim();
  if (trimmed.isEmpty) {
    return const EstimatedHoursParseResult.valid(null);
  }

  if (!_decimalInputRegex.hasMatch(trimmed)) {
    return const EstimatedHoursParseResult.invalid(
      ReportErrorMessages.invalidEstimatedHoursMessage,
    );
  }

  final normalized = trimmed.replaceAll(',', '.');
  if (normalized.startsWith('-')) {
    return const EstimatedHoursParseResult.invalid(
      ReportErrorMessages.invalidEstimatedHoursMessage,
    );
  }

  final unsigned = normalized.startsWith('+')
      ? normalized.substring(1)
      : normalized;
  final parts = unsigned.split('.');
  final intPartStr = parts[0];
  final fracPartStr =
      parts.length > 1 ? parts[1].replaceFirst(RegExp(r'0+$'), '') : '';

  // Verificación exacta decimal de pasos de 0,5 h sin ruido IEEE-754.
  if (fracPartStr.isNotEmpty && fracPartStr != '5') {
    return const EstimatedHoursParseResult.invalid(
      ReportErrorMessages.invalidEstimatedHoursMessage,
    );
  }

  final intPart = int.tryParse(intPartStr);
  if (intPart == null) {
    return const EstimatedHoursParseResult.invalid(
      ReportErrorMessages.invalidEstimatedHoursMessage,
    );
  }

  final parsed = fracPartStr == '5' ? intPart + 0.5 : intPart.toDouble();
  return _checkEstimatedHoursDouble(parsed);
}

/// Valida un valor numérico directo de `tiempo_estimado_horas`.
EstimatedHoursParseResult validateEstimatedHoursValue(double? value) {
  if (value == null) {
    return const EstimatedHoursParseResult.valid(null);
  }
  return _checkEstimatedHoursDouble(value);
}

EstimatedHoursParseResult _checkEstimatedHoursDouble(double value) {
  if (!value.isFinite ||
      value < minEstimatedHours ||
      value > maxEstimatedHours) {
    return const EstimatedHoursParseResult.invalid(
      ReportErrorMessages.invalidEstimatedHoursMessage,
    );
  }
  final doubled = value * 2.0;
  if ((doubled - doubled.round()).abs() > 1e-9) {
    return const EstimatedHoursParseResult.invalid(
      ReportErrorMessages.invalidEstimatedHoursMessage,
    );
  }
  return EstimatedHoursParseResult.valid(doubled.round() / 2.0);
}

/// Valida finitud, rango WGS84 (`[-90, 90]`, `[-180, 180]`) y pertenencia
/// local a Venezuela (`15 km`) en ese orden estricto.
///
/// Retorna un mensaje legible en español o `null` si el punto es válido.
String? validateVenezuelaPoint(
  GeoPoint? point,
  VenezuelaGeoValidator geoValidator,
) {
  if (point == null || !point.isFinite || !point.isValidWgs84) {
    return ReportErrorMessages.invalidCoordinatesMessage;
  }
  return switch (geoValidator.check(point)) {
    VenezuelaCheckResult.inside => null,
    VenezuelaCheckResult.outside => ReportErrorMessages.outsideVenezuelaMessage,
    VenezuelaCheckResult.unavailable =>
      ReportErrorMessages.unavailableBoundariesMessage,
  };
}

/// Valida el borrador completo y construye el payload JSON fiel a `openapi.yaml`.
///
/// Garantiza:
/// - Exclusividad estricta de ubicación (`gps`: solo `lat`/`lng`; `manual`:
///   exactamente una entre `(lat, lng)`, `h3_index` Res 8, `parroquia_id > 0`
///   o `sector_id > 0`).
/// - Finitud y WGS84 validados antes de `VenezuelaGeoValidator` (`15 km`).
/// - Hora específica `VET` con cruce de medianoche, `< 12 h` y `<= 5 min` de adelanto.
/// - `tiempo_estimado_horas` en `[1.0, 24.0]` pasos de `0,5 h` (coma o punto),
///   serializado como `double` JSON invariante.
/// - `device_id` válido (`16–128` ASCII imprimible sin espacios).
ReportValidationResult validateAndBuildReportPayload({
  required OutageFormDraft draft,
  required String deviceId,
  required DateTime nowUtc,
  required VenezuelaGeoValidator geoValidator,
  bool forceDeclareCurrentTime = false,
}) {
  final fieldErrors = <ReportField, String>{};
  final payload = <String, Object?>{};

  if (!DeviceIdService.isValidDeviceId(deviceId)) {
    fieldErrors[ReportField.deviceId] =
        ReportErrorMessages.invalidDeviceIdMessage;
  } else {
    payload['device_id'] = deviceId;
  }

  final location = draft.location;
  if (location == null) {
    fieldErrors[ReportField.location] =
        ReportErrorMessages.invalidLocationCombinationMessage;
  } else {
    switch (location.mode) {
      case LocationSelectionMode.gps:
        final error = validateVenezuelaPoint(location.point, geoValidator);
        if (error != null) {
          fieldErrors[ReportField.location] = error;
        } else {
          final point = location.point!;
          payload['origen'] = ReportOrigin.gps.apiValue;
          payload['lat'] = point.lat;
          payload['lng'] = point.lng;
        }
      case LocationSelectionMode.manualPin:
        final error = validateVenezuelaPoint(location.point, geoValidator);
        if (error != null) {
          fieldErrors[ReportField.location] = error;
        } else {
          final point = location.point!;
          payload['origen'] = ReportOrigin.manual.apiValue;
          payload['lat'] = point.lat;
          payload['lng'] = point.lng;
        }
      case LocationSelectionMode.h3Res8:
        final rawH3 = location.h3Index?.trim().toLowerCase();
        if (!isValidH3Res8Index(rawH3)) {
          fieldErrors[ReportField.location] =
              ReportErrorMessages.invalidLocationCombinationMessage;
        } else {
          payload['origen'] = ReportOrigin.manual.apiValue;
          payload['h3_index'] = rawH3;
        }
      case LocationSelectionMode.parroquia:
        final parroquiaId = location.parroquiaId;
        if (parroquiaId == null || parroquiaId <= 0) {
          fieldErrors[ReportField.location] =
              ReportErrorMessages.invalidLocationCombinationMessage;
        } else {
          payload['origen'] = ReportOrigin.manual.apiValue;
          payload['parroquia_id'] = parroquiaId;
        }
      case LocationSelectionMode.sector:
        final sectorId = location.sectorId;
        if (sectorId == null || sectorId <= 0) {
          fieldErrors[ReportField.location] =
              ReportErrorMessages.invalidLocationCombinationMessage;
        } else {
          payload['origen'] = ReportOrigin.manual.apiValue;
          payload['sector_id'] = sectorId;
        }
    }
  }

  String? resolvedHoraIso;
  if (draft.kind == ReportKind.caida) {
    if (draft.useCurrentTime) {
      if (forceDeclareCurrentTime) {
        resolvedHoraIso = formatIso8601Vet(nowUtc);
        payload['hora_declarada'] = resolvedHoraIso;
      }
    } else {
      final selectedTime = draft.selectedHourVet;
      if (selectedTime == null || !selectedTime.isValid) {
        fieldErrors[ReportField.horaDeclarada] =
            ReportErrorMessages.invalidHourMessage;
      } else {
        final resolvedUtc = resolveSpecificVetHourToUtc(selectedTime, nowUtc);
        final timeError = validateDeclaredTimestamp(resolvedUtc, nowUtc);
        if (timeError != null) {
          fieldErrors[ReportField.horaDeclarada] = timeError;
        } else {
          resolvedHoraIso = formatIso8601Vet(resolvedUtc);
          payload['hora_declarada'] = resolvedHoraIso;
        }
      }
    }

    final franja = draft.franjaHabitual;
    if (franja != null) {
      final canonical = parseCanonicalFranja(franja.apiValue);
      if (canonical == null) {
        fieldErrors[ReportField.franjaHabitual] =
            ReportErrorMessages.invalidFranjaMessage;
      } else {
        payload['franja_habitual'] = canonical.apiValue;
      }
    }

    final EstimatedHoursParseResult hoursResult;
    if (draft.estimatedHoursText.trim().isNotEmpty) {
      hoursResult = parseEstimatedHoursText(draft.estimatedHoursText);
    } else {
      hoursResult = validateEstimatedHoursValue(draft.estimatedHoursValue);
    }

    if (!hoursResult.isValid) {
      fieldErrors[ReportField.tiempoEstimadoHoras] =
          hoursResult.errorMessage ??
          ReportErrorMessages.invalidEstimatedHoursMessage;
    } else if (hoursResult.value != null) {
      payload['tiempo_estimado_horas'] = hoursResult.value;
    }
  }

  if (fieldErrors.isNotEmpty) {
    return ReportValidationResult(fieldErrors: fieldErrors);
  }

  return ReportValidationResult(
    payload: Map<String, Object?>.unmodifiable(payload),
    resolvedHoraDeclaradaIso: resolvedHoraIso,
  );
}

/// Construye y valida el payload JSON para reenviar un [QueuedReportItem]
/// usando siempre el [deviceId] vigente al momento de transmitir (RF-08.4).
ReportValidationResult buildPayloadFromQueuedItem({
  required QueuedReportItem item,
  required String deviceId,
}) {
  final fieldErrors = <ReportField, String>{};
  final payload = <String, Object?>{};

  if (!DeviceIdService.isValidDeviceId(deviceId)) {
    fieldErrors[ReportField.deviceId] =
        ReportErrorMessages.invalidDeviceIdMessage;
  } else {
    payload['device_id'] = deviceId;
  }

  final hasH3 = item.h3Index != null && item.h3Index!.trim().isNotEmpty;
  final hasParroquia = item.parroquiaId != null;
  final hasSector = item.sectorId != null;
  final presentCount =
      (hasH3 ? 1 : 0) + (hasParroquia ? 1 : 0) + (hasSector ? 1 : 0);

  if (presentCount != 1) {
    // Exclusividad estricta 1-de-3: exactamente una referencia agregada válida.
    fieldErrors[ReportField.location] =
        ReportErrorMessages.invalidLocationCombinationMessage;
  } else if (hasH3) {
    final normalizedH3 = item.h3Index!.trim().toLowerCase();
    if (!isValidH3Res8Index(normalizedH3)) {
      fieldErrors[ReportField.location] =
          ReportErrorMessages.invalidLocationCombinationMessage;
    } else {
      payload['origen'] = ReportOrigin.manual.apiValue;
      payload['h3_index'] = normalizedH3;
    }
  } else if (hasParroquia) {
    final parroquiaId = item.parroquiaId!;
    if (parroquiaId <= 0) {
      fieldErrors[ReportField.location] =
          ReportErrorMessages.invalidLocationCombinationMessage;
    } else {
      payload['origen'] = ReportOrigin.manual.apiValue;
      payload['parroquia_id'] = parroquiaId;
    }
  } else {
    final sectorId = item.sectorId!;
    if (sectorId <= 0) {
      fieldErrors[ReportField.location] =
          ReportErrorMessages.invalidLocationCombinationMessage;
    } else {
      payload['origen'] = ReportOrigin.manual.apiValue;
      payload['sector_id'] = sectorId;
    }
  }

  if (item.kind == ReportKind.caida) {
    final horaIso = item.horaDeclaradaIso?.trim();
    if (horaIso != null && horaIso.isNotEmpty) {
      if (!hasExplicitIso8601Timezone(horaIso) ||
          DateTime.tryParse(horaIso) == null) {
        fieldErrors[ReportField.horaDeclarada] =
            ReportErrorMessages.invalidHourMessage;
      } else {
        payload['hora_declarada'] = horaIso;
      }
    }

    final franja = item.franjaHabitual;
    if (franja != null) {
      payload['franja_habitual'] = franja.apiValue;
    }

    if (item.tiempoEstimadoHoras != null) {
      final hoursResult = validateEstimatedHoursValue(item.tiempoEstimadoHoras);
      if (!hoursResult.isValid) {
        fieldErrors[ReportField.tiempoEstimadoHoras] =
            hoursResult.errorMessage ??
            ReportErrorMessages.invalidEstimatedHoursMessage;
      } else if (hoursResult.value != null) {
        payload['tiempo_estimado_horas'] = hoursResult.value;
      }
    }
  }

  if (fieldErrors.isNotEmpty) {
    return ReportValidationResult(fieldErrors: fieldErrors);
  }

  return ReportValidationResult(
    payload: Map<String, Object?>.unmodifiable(payload),
    resolvedHoraDeclaradaIso: item.horaDeclaradaIso,
  );
}
