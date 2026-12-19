import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('AppConfig', () {
    test('expone valores por defecto y constantes de plan.md §1.A', () {
      const config = AppConfig();

      expect(config.apiBaseUrl, 'http://localhost:8080');
      expect(config.basemapPmtilesUrl, isEmpty);
      expect(
        config.basemapStyleLightUrl,
        'https://tiles.openfreemap.org/styles/positron',
      );
      expect(
        config.basemapStyleDarkUrl,
        'https://tiles.openfreemap.org/styles/dark',
      );
      expect(config.usesPmtiles, isFalse);
      expect(config.pmtilesSourceUrl, isEmpty);

      expect(config.maxAreaH3Res8, 0.5);
      expect(config.maxAreaH3Res7, 12.0);
      expect(config.maxAreaInfrastructure, 4.0);
      expect(config.mapDebounceMs, 450);
      expect(config.mapDebounceDuration, const Duration(milliseconds: 450));
      expect(config.httpTimeout, const Duration(seconds: 10));
      expect(config.basemapStyleTimeout, const Duration(seconds: 12));
      expect(config.gpsTimeout, const Duration(seconds: 8));
      expect(config.manualRefreshCooldown, const Duration(seconds: 2));
      expect(config.resumeStaleThreshold, const Duration(seconds: 60));
      expect(config.offlineStaleWarningThreshold, const Duration(hours: 12));
      expect(config.tileCacheMaxBytes, 50 * 1024 * 1024);
      expect(config.localCacheMaxEntries, 20);
      expect(config.localCacheMaxBytes, 5 * 1024 * 1024);
      expect(config.adminAssetsMaxBytes, 2621440);
      expect(config.venezuelaCoastMarginKm, 15.0);
    });

    test('AppConfig.fromEnvironment() resuelve defaults cuando no hay defines', () {
      final config = AppConfig.fromEnvironment();

      expect(config.apiBaseUrl, isNotEmpty);
      expect(config.usesPmtiles, isFalse);
      expect(config.mapDebounceMs, inInclusiveRange(300, 600));
    });

    test('acota mapDebounceMs al rango permitido 300..600 ms', () {
      const tooLow = AppConfig(mapDebounceMs: 100);
      const lowBoundary = AppConfig(mapDebounceMs: 300);
      const nominal = AppConfig(mapDebounceMs: 450);
      const highBoundary = AppConfig(mapDebounceMs: 600);
      const tooHigh = AppConfig(mapDebounceMs: 1200);

      expect(tooLow.mapDebounceMs, 300);
      expect(lowBoundary.mapDebounceMs, 300);
      expect(nominal.mapDebounceMs, 450);
      expect(highBoundary.mapDebounceMs, 600);
      expect(tooHigh.mapDebounceMs, 600);
    });

    test('activeBasemapStyleUrl selecciona estilo claro u oscuro OpenFreeMap', () {
      const config = AppConfig();

      expect(
        config.activeBasemapStyleUrl(Brightness.light),
        'https://tiles.openfreemap.org/styles/positron',
      );
      expect(
        config.activeBasemapStyleUrl(Brightness.dark),
        'https://tiles.openfreemap.org/styles/dark',
      );
    });

    test('usesPmtiles y pmtilesSourceUrl normalizan el esquema pmtiles://', () {
      const httpsPmtiles = AppConfig(
        basemapPmtilesUrl: 'https://cdn.example.com/venezuela.pmtiles',
      );
      const localFilePmtiles = AppConfig(
        basemapPmtilesUrl: 'file:///data/local/tmp/venezuela.pmtiles',
      );
      const alreadyPrefixed = AppConfig(
        basemapPmtilesUrl: 'pmtiles://https://cdn.example.com/venezuela.pmtiles',
      );
      const whitespaceOnly = AppConfig(basemapPmtilesUrl: '   ');

      expect(httpsPmtiles.usesPmtiles, isTrue);
      expect(
        httpsPmtiles.pmtilesSourceUrl,
        'pmtiles://https://cdn.example.com/venezuela.pmtiles',
      );

      expect(localFilePmtiles.usesPmtiles, isTrue);
      expect(
        localFilePmtiles.pmtilesSourceUrl,
        'pmtiles://file:///data/local/tmp/venezuela.pmtiles',
      );

      expect(alreadyPrefixed.usesPmtiles, isTrue);
      expect(
        alreadyPrefixed.pmtilesSourceUrl,
        'pmtiles://https://cdn.example.com/venezuela.pmtiles',
      );

      expect(whitespaceOnly.usesPmtiles, isFalse);
      expect(whitespaceOnly.pmtilesSourceUrl, isEmpty);
    });
  });

  group('BumpoelecTheme y contraste WCAG AA', () {
    test('contrastRatio calcula correctamente extremos y pares idénticos', () {
      expect(
        BumpoelecTheme.contrastRatio(Colors.black, Colors.white),
        closeTo(21.0, 0.01),
      );
      expect(
        BumpoelecTheme.contrastRatio(Colors.white, Colors.black),
        closeTo(21.0, 0.01),
      );
      expect(
        BumpoelecTheme.contrastRatio(Colors.blue, Colors.blue),
        closeTo(1.0, 0.001),
      );
    });

    test('temas claro y oscuro tienen Brightness correcto y extensión de estados', () {
      final light = BumpoelecTheme.light();
      final dark = BumpoelecTheme.dark();

      expect(light.brightness, Brightness.light);
      expect(dark.brightness, Brightness.dark);

      expect(light.extension<BumpoelecStatusPalette>(), isNotNull);
      expect(dark.extension<BumpoelecStatusPalette>(), isNotNull);
    });

    test('los 4 estados eléctricos existen con diferenciación no cromática', () {
      for (final brightness in Brightness.values) {
        final palette = BumpoelecTheme.statusPalette(brightness);
        final statuses = [
          palette.conLuz,
          palette.sinLuzProbable,
          palette.sinLuzConfirmado,
          palette.sinDatos,
        ];

        expect(palette.byKey('con_luz'), palette.conLuz);
        expect(palette.byKey('sin_luz_probable'), palette.sinLuzProbable);
        expect(palette.byKey('sin_luz_confirmado'), palette.sinLuzConfirmado);
        expect(palette.byKey('sin_datos'), palette.sinDatos);
        expect(palette.byKey('desconocido'), palette.sinDatos);

        // Todos los iconos y etiquetas deben ser distintos
        expect(statuses.map((s) => s.icon).toSet().length, 4);
        expect(statuses.map((s) => s.label).toSet().length, 4);
        expect(statuses.every((s) => s.label.trim().isNotEmpty), isTrue);

        // Diferenciación no solo cromática en el mapa (borde/patrón/opacidad)
        final nonChromaticSignatures = statuses
            .map(
              (s) => '${s.borderWidth}|${s.dashPattern.join(",")}|${s.fillOpacity}',
            )
            .toSet();
        expect(nonChromaticSignatures.length, 4);
      }
    });

    test('cumple WCAG AA (>= 4.5:1) en todos los pares texto/fondo claro y oscuro', () {
      for (final theme in [BumpoelecTheme.light(), BumpoelecTheme.dark()]) {
        final scheme = theme.colorScheme;
        final palette = theme.extension<BumpoelecStatusPalette>()!;

        expect(
          BumpoelecTheme.contrastRatio(scheme.onSurface, scheme.surface),
          greaterThanOrEqualTo(4.5),
          reason: 'onSurface vs surface en ${theme.brightness}',
        );
        expect(
          BumpoelecTheme.contrastRatio(
            scheme.onSurfaceVariant,
            scheme.surface,
          ),
          greaterThanOrEqualTo(4.5),
          reason: 'onSurfaceVariant vs surface en ${theme.brightness}',
        );
        expect(
          BumpoelecTheme.contrastRatio(scheme.onPrimary, scheme.primary),
          greaterThanOrEqualTo(4.5),
          reason: 'onPrimary vs primary en ${theme.brightness}',
        );
        expect(
          BumpoelecTheme.contrastRatio(
            scheme.onSecondaryContainer,
            scheme.secondaryContainer,
          ),
          greaterThanOrEqualTo(4.5),
          reason:
              'onSecondaryContainer vs secondaryContainer en ${theme.brightness}',
        );
        expect(
          BumpoelecTheme.contrastRatio(
            scheme.onSurface,
            palette.mapFallbackBackground,
          ),
          greaterThanOrEqualTo(4.5),
          reason: 'onSurface vs mapFallbackBackground en ${theme.brightness}',
        );

        for (final visual in palette.all) {
          expect(
            BumpoelecTheme.contrastRatio(
              visual.badgeFgColor,
              visual.badgeBgColor,
            ),
            greaterThanOrEqualTo(4.5),
            reason:
                'badge ${visual.label} en ${theme.brightness} debe cumplir WCAG AA',
          );
        }
      }
    });
  });
}
