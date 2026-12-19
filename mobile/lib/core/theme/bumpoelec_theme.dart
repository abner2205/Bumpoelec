import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Tokens visuales cromáticos y no cromáticos para representar un estado
/// eléctrico tanto en las capas del mapa como en la leyenda y badges.
@immutable
class ElectricalStatusVisual {
  const ElectricalStatusVisual({
    required this.fillColor,
    required this.borderColor,
    required this.borderWidth,
    required this.dashPattern,
    required this.fillOpacity,
    required this.icon,
    required this.label,
    required this.badgeBgColor,
    required this.badgeFgColor,
  });

  final Color fillColor;
  final Color borderColor;
  final double borderWidth;

  /// Patrón de guiones para bordes en MapLibre; vacío indica línea continua.
  final List<double> dashPattern;

  final double fillOpacity;
  final IconData icon;
  final String label;
  final Color badgeBgColor;
  final Color badgeFgColor;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ElectricalStatusVisual) return false;
    if (dashPattern.length != other.dashPattern.length) return false;
    for (var i = 0; i < dashPattern.length; i++) {
      if (dashPattern[i] != other.dashPattern[i]) return false;
    }
    return fillColor == other.fillColor &&
        borderColor == other.borderColor &&
        borderWidth == other.borderWidth &&
        fillOpacity == other.fillOpacity &&
        icon == other.icon &&
        label == other.label &&
        badgeBgColor == other.badgeBgColor &&
        badgeFgColor == other.badgeFgColor;
  }

  @override
  int get hashCode => Object.hash(
    fillColor,
    borderColor,
    borderWidth,
    Object.hashAll(dashPattern),
    fillOpacity,
    icon,
    label,
    badgeBgColor,
    badgeFgColor,
  );
}

/// Extensión de tema con los tokens de los 4 estados eléctricos y fondo neutro.
@immutable
class BumpoelecStatusPalette extends ThemeExtension<BumpoelecStatusPalette> {
  const BumpoelecStatusPalette({
    required this.conLuz,
    required this.sinLuzProbable,
    required this.sinLuzConfirmado,
    required this.sinDatos,
    required this.mapFallbackBackground,
  });

  final ElectricalStatusVisual conLuz;
  final ElectricalStatusVisual sinLuzProbable;
  final ElectricalStatusVisual sinLuzConfirmado;
  final ElectricalStatusVisual sinDatos;
  final Color mapFallbackBackground;

  /// Lista ordenada de los cuatro estados para renderizar la leyenda.
  List<ElectricalStatusVisual> get all => [
    conLuz,
    sinLuzProbable,
    sinLuzConfirmado,
    sinDatos,
  ];

  /// Obtiene la representación visual por clave canónica del backend.
  ElectricalStatusVisual byKey(String statusKey) {
    return switch (statusKey) {
      'con_luz' => conLuz,
      'sin_luz_probable' => sinLuzProbable,
      'sin_luz_confirmado' => sinLuzConfirmado,
      _ => sinDatos,
    };
  }

  @override
  BumpoelecStatusPalette copyWith({
    ElectricalStatusVisual? conLuz,
    ElectricalStatusVisual? sinLuzProbable,
    ElectricalStatusVisual? sinLuzConfirmado,
    ElectricalStatusVisual? sinDatos,
    Color? mapFallbackBackground,
  }) {
    return BumpoelecStatusPalette(
      conLuz: conLuz ?? this.conLuz,
      sinLuzProbable: sinLuzProbable ?? this.sinLuzProbable,
      sinLuzConfirmado: sinLuzConfirmado ?? this.sinLuzConfirmado,
      sinDatos: sinDatos ?? this.sinDatos,
      mapFallbackBackground:
          mapFallbackBackground ?? this.mapFallbackBackground,
    );
  }

  @override
  BumpoelecStatusPalette lerp(
    covariant ThemeExtension<BumpoelecStatusPalette>? other,
    double t,
  ) {
    if (other is! BumpoelecStatusPalette) return this;
    return t < 0.5 ? this : other;
  }
}

/// Tema claro/oscuro de Bumpoelec con verificación de contraste WCAG AA.
abstract final class BumpoelecTheme {
  static const BumpoelecStatusPalette _lightPalette = BumpoelecStatusPalette(
    conLuz: ElectricalStatusVisual(
      fillColor: Color(0xFF16A34A),
      borderColor: Color(0xFF14532D),
      borderWidth: 1.5,
      dashPattern: <double>[],
      fillOpacity: 0.35,
      icon: Icons.bolt,
      label: 'Con luz',
      badgeBgColor: Color(0xFFDCFCE7),
      badgeFgColor: Color(0xFF14532D),
    ),
    sinLuzProbable: ElectricalStatusVisual(
      fillColor: Color(0xFFD97706),
      borderColor: Color(0xFF92400E),
      borderWidth: 2.0,
      dashPattern: <double>[6.0, 3.0],
      fillOpacity: 0.50,
      icon: Icons.warning_amber_rounded,
      label: 'Sin luz probable',
      badgeBgColor: Color(0xFFFEF3C7),
      badgeFgColor: Color(0xFF78350F),
    ),
    sinLuzConfirmado: ElectricalStatusVisual(
      fillColor: Color(0xFFDC2626),
      borderColor: Color(0xFF7F1D1D),
      borderWidth: 3.0,
      dashPattern: <double>[],
      fillOpacity: 0.65,
      icon: Icons.power_off,
      label: 'Sin luz confirmado',
      badgeBgColor: Color(0xFFFEE2E2),
      badgeFgColor: Color(0xFF7F1D1D),
    ),
    sinDatos: ElectricalStatusVisual(
      fillColor: Color(0xFF64748B),
      borderColor: Color(0xFF334155),
      borderWidth: 1.0,
      dashPattern: <double>[2.0, 3.0],
      fillOpacity: 0.18,
      icon: Icons.help_outline,
      label: 'Sin datos',
      badgeBgColor: Color(0xFFF1F5F9),
      badgeFgColor: Color(0xFF334155),
    ),
    mapFallbackBackground: Color(0xFFEEF2F6),
  );

  static const BumpoelecStatusPalette _darkPalette = BumpoelecStatusPalette(
    conLuz: ElectricalStatusVisual(
      fillColor: Color(0xFF22C55E),
      borderColor: Color(0xFF86EFAC),
      borderWidth: 1.5,
      dashPattern: <double>[],
      fillOpacity: 0.35,
      icon: Icons.bolt,
      label: 'Con luz',
      badgeBgColor: Color(0xFF14532D),
      badgeFgColor: Color(0xFFDCFCE7),
    ),
    sinLuzProbable: ElectricalStatusVisual(
      fillColor: Color(0xFFF59E0B),
      borderColor: Color(0xFFFDE68A),
      borderWidth: 2.0,
      dashPattern: <double>[6.0, 3.0],
      fillOpacity: 0.50,
      icon: Icons.warning_amber_rounded,
      label: 'Sin luz probable',
      badgeBgColor: Color(0xFF78350F),
      badgeFgColor: Color(0xFFFEF3C7),
    ),
    sinLuzConfirmado: ElectricalStatusVisual(
      fillColor: Color(0xFFEF4444),
      borderColor: Color(0xFFFCA5A5),
      borderWidth: 3.0,
      dashPattern: <double>[],
      fillOpacity: 0.65,
      icon: Icons.power_off,
      label: 'Sin luz confirmado',
      badgeBgColor: Color(0xFF7F1D1D),
      badgeFgColor: Color(0xFFFEE2E2),
    ),
    sinDatos: ElectricalStatusVisual(
      fillColor: Color(0xFF64748B),
      borderColor: Color(0xFFCBD5E1),
      borderWidth: 1.0,
      dashPattern: <double>[2.0, 3.0],
      fillOpacity: 0.18,
      icon: Icons.help_outline,
      label: 'Sin datos',
      badgeBgColor: Color(0xFF334155),
      badgeFgColor: Color(0xFFF1F5F9),
    ),
    mapFallbackBackground: Color(0xFF111827),
  );

  /// Devuelve la paleta de estados eléctricos para el [brightness] dado.
  static BumpoelecStatusPalette statusPalette(Brightness brightness) {
    return brightness == Brightness.dark ? _darkPalette : _lightPalette;
  }

  /// Tema claro de Bumpoelec con alto contraste WCAG AA.
  static ThemeData light() {
    const colorScheme = ColorScheme(
      brightness: Brightness.light,
      primary: Color(0xFF0D47A1),
      onPrimary: Color(0xFFFFFFFF),
      primaryContainer: Color(0xFFDBEAFE),
      onPrimaryContainer: Color(0xFF1E3A8A),
      secondary: Color(0xFF0F766E),
      onSecondary: Color(0xFFFFFFFF),
      secondaryContainer: Color(0xFFE2E8F0),
      onSecondaryContainer: Color(0xFF0F172A),
      error: Color(0xFFB91C1C),
      onError: Color(0xFFFFFFFF),
      surface: Color(0xFFFFFFFF),
      onSurface: Color(0xFF0F172A),
      onSurfaceVariant: Color(0xFF334155),
      outline: Color(0xFF64748B),
      surfaceContainerHighest: Color(0xFFF1F5F9),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: colorScheme.surface,
      extensions: const <ThemeExtension<dynamic>>[_lightPalette],
    );
  }

  /// Tema oscuro de Bumpoelec con alto contraste WCAG AA.
  static ThemeData dark() {
    const colorScheme = ColorScheme(
      brightness: Brightness.dark,
      primary: Color(0xFF60A5FA),
      onPrimary: Color(0xFF0F172A),
      primaryContainer: Color(0xFF1E3A8A),
      onPrimaryContainer: Color(0xFFDBEAFE),
      secondary: Color(0xFF2DD4BF),
      onSecondary: Color(0xFF0F172A),
      secondaryContainer: Color(0xFF1E293B),
      onSecondaryContainer: Color(0xFFF8FAFC),
      error: Color(0xFFF87171),
      onError: Color(0xFF450A0A),
      surface: Color(0xFF0F172A),
      onSurface: Color(0xFFF8FAFC),
      onSurfaceVariant: Color(0xFFCBD5E1),
      outline: Color(0xFF94A3B8),
      surfaceContainerHighest: Color(0xFF1E293B),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: colorScheme.surface,
      extensions: const <ThemeExtension<dynamic>>[_darkPalette],
    );
  }

  /// Calcula la relación de contraste WCAG 2.x entre [a] y [b] en `[1.0, 21.0]`.
  static double contrastRatio(Color a, Color b) {
    final lumA = _relativeLuminance(a);
    final lumB = _relativeLuminance(b);
    final lighter = math.max(lumA, lumB);
    final darker = math.min(lumA, lumB);
    return (lighter + 0.05) / (darker + 0.05);
  }

  static double _relativeLuminance(Color color) {
    final r = _linearize(color.r);
    final g = _linearize(color.g);
    final b = _linearize(color.b);
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
  }

  static double _linearize(double channel) {
    if (channel <= 0.04045) {
      return channel / 12.92;
    }
    return math.pow((channel + 0.055) / 1.055, 2.4).toDouble();
  }
}
