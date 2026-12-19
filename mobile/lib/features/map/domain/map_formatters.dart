import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:flutter/foundation.dart' show immutable;

/// Resultado del formateo de frescura en modo sin conexión (RF-15.3).
@immutable
class OfflineFreshnessStatus {
  const OfflineFreshnessStatus({
    required this.label,
    required this.isStale,
    this.warningText,
  });

  final String label;
  final bool isStale;
  final String? warningText;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OfflineFreshnessStatus &&
          label == other.label &&
          isStale == other.isStale &&
          warningText == other.warningText;

  @override
  int get hashCode => Object.hash(label, isStale, warningText);
}

/// Formateadores puros de dominio para textos del *bottom sheet* y banners.
///
/// La conversión a hora legal de Venezuela (`UTC-4` / VET) se realiza de
/// forma aritmética independiente de la zona horaria o *locale* del dispositivo.
abstract final class MapFormatters {
  static const Duration _vetOffset = Duration(hours: 4);
  static const String noReportsLabel = 'Sin reportes registrados';

  /// Formatea [expiracionUtc] en hora local de Venezuela (`UTC-4`/VET) junto
  /// con el tiempo restante aproximado respecto a [nowUtc], sin negativos.
  static String formatTtlVet(DateTime expiracionUtc, DateTime nowUtc) {
    final utcExp = expiracionUtc.toUtc();
    final utcNow = nowUtc.toUtc();

    final vetExp = _toVetComponents(utcExp);
    final vetNow = _toVetComponents(utcNow);

    final dayLabel = _formatVetDayPrefix(vetExp, vetNow);
    final hhmm = _formatHm(vetExp);
    final remaining = utcExp.difference(utcNow);

    final String remainingText;
    if (remaining <= Duration.zero) {
      remainingText = 'Próximo a vencer';
    } else if (remaining < const Duration(minutes: 1)) {
      remainingText = 'En menos de 1 min';
    } else {
      final totalMinutes = remaining.inMinutes;
      final hours = totalMinutes ~/ 60;
      final minutes = totalMinutes % 60;
      if (hours > 0 && minutes > 0) {
        remainingText = 'En $hours h $minutes min';
      } else if (hours > 0) {
        remainingText = 'En $hours h';
      } else {
        remainingText = 'En $minutes min';
      }
    }

    return 'Vence $dayLabel $hhmm VET · $remainingText';
  }

  /// Formatea la mediana estimada de restablecimiento en horas a 1 decimal.
  ///
  /// Retorna `null` defensivamente si [mediana] es nula, no finita, `<= 0`
  /// o si [muestras] es `<= 0`.
  static String? formatEstimatedHours(double? mediana, int muestras) {
    if (mediana == null || !mediana.isFinite || mediana <= 0 || muestras <= 0) {
      return null;
    }
    final roundedTenths = (mediana * 10.0).round() / 10.0;
    final normalized = roundedTenths == 0.0 ? 0.0 : roundedTenths;
    final sampleWord = muestras == 1 ? 'muestra' : 'muestras';
    return '${normalized.toStringAsFixed(1)} h ($muestras $sampleWord)';
  }

  /// Traduce [FranjaHabitual] al español legible.
  static String? formatFranjaHabitual(FranjaHabitual? franja) {
    return switch (franja) {
      FranjaHabitual.manana => 'Mañana',
      FranjaHabitual.tarde => 'Tarde',
      FranjaHabitual.noche => 'Noche',
      FranjaHabitual.irregular => 'Irregular',
      null => null,
    };
  }

  /// Traduce [ResolutionOrigin] al español legible para `con_luz`.
  static String? formatResolutionOrigin(ResolutionOrigin? origin) {
    return switch (origin) {
      ResolutionOrigin.comunitario => 'Confirmado por la comunidad',
      ResolutionOrigin.ttlAutomatico => 'Restablecido automáticamente tras 12 h',
      null => null,
    };
  }

  /// Formatea `ultima_actualizacion` en hora VET (`UTC-4`) o retorna
  /// `"Sin reportes registrados"` si es nula.
  static String formatLastUpdated(
    DateTime? ultimaActualizacionUtc, {
    DateTime? nowUtc,
  }) {
    if (ultimaActualizacionUtc == null) {
      return noReportsLabel;
    }
    final vet = _toVetComponents(ultimaActualizacionUtc.toUtc());
    final hhmm = _formatHm(vet);

    if (nowUtc != null) {
      final vetNow = _toVetComponents(nowUtc.toUtc());
      if (_isSameCalendarDay(vet, vetNow)) {
        return 'Hoy $hhmm VET';
      }
      final yesterday = vetNow.subtract(const Duration(days: 1));
      if (_isSameCalendarDay(vet, yesterday)) {
        return 'Ayer $hhmm VET';
      }
    }

    return '${_twoDigits(vet.day)}/${_twoDigits(vet.month)}/${vet.year} $hhmm VET';
  }

  /// Formatea la antigüedad de la caché en modo sin conexión y advierte si
  /// supera [staleWarningThreshold] (por defecto 12 horas).
  static OfflineFreshnessStatus formatOfflineFreshness(
    Duration age, {
    required Duration staleWarningThreshold,
  }) {
    final safeAge = age.isNegative ? Duration.zero : age;
    final String ageText;
    if (safeAge < const Duration(minutes: 1)) {
      ageText = 'Hace menos de 1 min';
    } else if (safeAge < const Duration(hours: 1)) {
      ageText = 'Hace ${safeAge.inMinutes} min';
    } else {
      ageText = 'Hace ${safeAge.inHours} h';
    }

    final isStale = safeAge > staleWarningThreshold;
    return OfflineFreshnessStatus(
      label: 'Sin conexión · $ageText',
      isStale: isStale,
      warningText: isStale
          ? 'Datos potencialmente desactualizados (más de ${staleWarningThreshold.inHours} h)'
          : null,
    );
  }

  /// Construye el título legible de un territorio o celda H3.
  static String formatTerritoryTitle({
    required MapLevel level,
    required String id,
    String? nombre,
    String? pcode,
  }) {
    final cleanNombre = nombre?.trim();
    final cleanPcode = pcode?.trim();

    if (level == MapLevel.h3Res7) {
      if (cleanNombre != null && cleanNombre.isNotEmpty) return cleanNombre;
      if (cleanPcode != null && cleanPcode.isNotEmpty) return cleanPcode;
      return 'Zona H3 · $id';
    }

    if (level == MapLevel.h3Res8) {
      return 'Sector H3 · $id';
    }

    if (cleanNombre != null && cleanNombre.isNotEmpty) return cleanNombre;
    if (cleanPcode != null && cleanPcode.isNotEmpty) return cleanPcode;
    return id;
  }

  /// Etiqueta accesible en español para cada [CellStatus].
  static String formatStatusLabel(CellStatus status) {
    return switch (status) {
      CellStatus.conLuz => 'Con luz',
      CellStatus.sinLuzProbable => 'Sin luz probable',
      CellStatus.sinLuzConfirmado => 'Sin luz confirmado',
      CellStatus.sinDatos => 'Sin datos',
    };
  }

  /// Formatea un porcentaje de afectación en `[0, 100]`.
  static String formatAffectedPercentage(double percentage) {
    if (!percentage.isFinite) return '0%';
    final clamped = percentage.clamp(0.0, 100.0);
    if ((clamped - clamped.roundToDouble()).abs() < 0.05) {
      return '${clamped.round()}%';
    }
    return '${clamped.toStringAsFixed(1)}%';
  }

  static DateTime _toVetComponents(DateTime utcDateTime) {
    return utcDateTime.toUtc().subtract(_vetOffset);
  }

  static String _formatVetDayPrefix(DateTime vetExp, DateTime vetNow) {
    if (_isSameCalendarDay(vetExp, vetNow)) {
      return 'hoy';
    }
    final tomorrow = vetNow.add(const Duration(days: 1));
    if (_isSameCalendarDay(vetExp, tomorrow)) {
      return 'mañana';
    }
    return '${_twoDigits(vetExp.day)}/${_twoDigits(vetExp.month)}';
  }

  static bool _isSameCalendarDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  static String _formatHm(DateTime dateTime) {
    return '${_twoDigits(dateTime.hour)}:${_twoDigits(dateTime.minute)}';
  }

  static String _twoDigits(int value) => value.toString().padLeft(2, '0');
}
