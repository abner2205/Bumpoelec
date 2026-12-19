import 'package:bumpoelec_mobile/core/config/app_config.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/domain/zoom_level_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const resolver = ZoomLevelResolver();

  group('ZoomLevelResolver - rangos nominales (RF-05.1)', () {
    test('asigna cada nivel nominal sin nivel previo', () {
      expect(resolver.resolveLevel(4.5), MapLevel.estado);
      expect(resolver.resolveLevel(6.99), MapLevel.estado);

      expect(resolver.resolveLevel(7.0), MapLevel.municipio);
      expect(resolver.resolveLevel(8.2), MapLevel.municipio);
      expect(resolver.resolveLevel(9.49), MapLevel.municipio);

      expect(resolver.resolveLevel(9.5), MapLevel.parroquia);
      expect(resolver.resolveLevel(10.5), MapLevel.parroquia);
      expect(resolver.resolveLevel(11.49), MapLevel.parroquia);

      expect(resolver.resolveLevel(11.5), MapLevel.h3Res7);
      expect(resolver.resolveLevel(12.4), MapLevel.h3Res7);
      expect(resolver.resolveLevel(13.49), MapLevel.h3Res7);

      expect(resolver.resolveLevel(13.5), MapLevel.h3Res8);
      expect(resolver.resolveLevel(16.0), MapLevel.h3Res8);
    });

    test('maneja zoom no finito de forma segura', () {
      expect(resolver.resolveLevel(double.nan), MapLevel.estado);
      expect(
        resolver.resolveLevel(
          double.infinity,
          previousLevel: MapLevel.parroquia,
        ),
        MapLevel.parroquia,
      );
    });
  });

  group('ZoomLevelResolver - histéresis ±0.3 (RF-05.2)', () {
    test('frontera 7.0 entre estado y municipio', () {
      expect(
        resolver.resolveLevel(7.29, previousLevel: MapLevel.estado),
        MapLevel.estado,
      );
      expect(
        resolver.resolveLevel(7.3, previousLevel: MapLevel.estado),
        MapLevel.municipio,
      );

      expect(
        resolver.resolveLevel(6.7, previousLevel: MapLevel.municipio),
        MapLevel.municipio,
      );
      expect(
        resolver.resolveLevel(6.69, previousLevel: MapLevel.municipio),
        MapLevel.estado,
      );
    });

    test('frontera 9.5 entre municipio y parroquia', () {
      expect(
        resolver.resolveLevel(9.79, previousLevel: MapLevel.municipio),
        MapLevel.municipio,
      );
      expect(
        resolver.resolveLevel(9.8, previousLevel: MapLevel.municipio),
        MapLevel.parroquia,
      );

      expect(
        resolver.resolveLevel(9.2, previousLevel: MapLevel.parroquia),
        MapLevel.parroquia,
      );
      expect(
        resolver.resolveLevel(9.19, previousLevel: MapLevel.parroquia),
        MapLevel.municipio,
      );
    });

    test('frontera 11.5 entre parroquia y h3_res7', () {
      expect(
        resolver.resolveLevel(11.79, previousLevel: MapLevel.parroquia),
        MapLevel.parroquia,
      );
      expect(
        resolver.resolveLevel(11.8, previousLevel: MapLevel.parroquia),
        MapLevel.h3Res7,
      );

      expect(
        resolver.resolveLevel(11.2, previousLevel: MapLevel.h3Res7),
        MapLevel.h3Res7,
      );
      expect(
        resolver.resolveLevel(11.19, previousLevel: MapLevel.h3Res7),
        MapLevel.parroquia,
      );
    });

    test('frontera 13.5 entre h3_res7 y h3_res8', () {
      expect(
        resolver.resolveLevel(13.79, previousLevel: MapLevel.h3Res7),
        MapLevel.h3Res7,
      );
      expect(
        resolver.resolveLevel(13.8, previousLevel: MapLevel.h3Res7),
        MapLevel.h3Res8,
      );

      expect(
        resolver.resolveLevel(13.2, previousLevel: MapLevel.h3Res8),
        MapLevel.h3Res8,
      );
      expect(
        resolver.resolveLevel(13.19, previousLevel: MapLevel.h3Res8),
        MapLevel.h3Res7,
      );
    });

    test('permite saltos amplios de zoom cruzando varias fronteras', () {
      expect(
        resolver.resolveLevel(14.5, previousLevel: MapLevel.estado),
        MapLevel.h3Res8,
      );
      expect(
        resolver.resolveLevel(5.0, previousLevel: MapLevel.h3Res8),
        MapLevel.estado,
      );
    });
  });

  group('ZoomLevelResolver - envolvente WGS84, clamp y cuantización (RF-05.3, RF-05.6, RF-05.7, RF-14.2)', () {
    test('calcula envolvente alineada a ejes desde vértices con bearing/tilt', () {
      // Vértices de un rectángulo rotado 45 grados e inclinado
      final bounds = resolver.computeAxisAlignedBounds(const [
        GeoPoint(lat: 10.50, lng: -66.95),
        GeoPoint(lat: 10.58, lng: -66.85),
        GeoPoint(lat: 10.46, lng: -66.79),
        GeoPoint(lat: 10.40, lng: -66.90),
      ]);

      expect(bounds, isNotNull);
      expect(bounds!.minLng, closeTo(-66.95, 1e-9));
      expect(bounds.maxLng, closeTo(-66.79, 1e-9));
      expect(bounds.minLat, closeTo(10.40, 1e-9));
      expect(bounds.maxLat, closeTo(10.58, 1e-9));
      expect(bounds.areaDegSq, closeTo(0.16 * 0.18, 1e-9));
    });

    test('computeAxisAlignedBounds retorna null si está vacío o tiene no finitos', () {
      expect(resolver.computeAxisAlignedBounds(const []), isNull);
      expect(
        resolver.computeAxisAlignedBounds(const [
          GeoPoint(lat: 10.0, lng: -66.0),
          GeoPoint(lat: double.nan, lng: -65.0),
        ]),
        isNull,
      );
    });

    test('aplica clamp a [-180,180] x [-90,90] y rechaza inválidos/degenerados', () {
      final clamped = resolver.clampAndQuantize(
        const GeoBounds(
          minLng: -195.4,
          minLat: -95.2,
          maxLng: -179.1234,
          maxLat: -88.4321,
        ),
      );
      expect(clamped, isNotNull);
      expect(clamped!.minLng, -180.0);
      expect(clamped.minLat, -90.0);
      expect(clamped.maxLng, -179.123);
      expect(clamped.maxLat, -88.432);

      // Todo fuera a la izquierda -> tras clamp minLng == maxLng == -180.0 -> null
      expect(
        resolver.clampAndQuantize(
          const GeoBounds(
            minLng: -210.0,
            minLat: 10.0,
            maxLng: -185.0,
            maxLat: 11.0,
          ),
        ),
        isNull,
      );

      // Invertido o degenerado
      expect(
        resolver.clampAndQuantize(
          const GeoBounds(
            minLng: -66.8,
            minLat: 10.4,
            maxLng: -66.9,
            maxLat: 10.5,
          ),
        ),
        isNull,
      );
      expect(
        resolver.clampAndQuantize(
          const GeoBounds(
            minLng: -66.9,
            minLat: 10.5,
            maxLng: -66.9,
            maxLat: 10.6,
          ),
        ),
        isNull,
      );
      expect(
        resolver.clampAndQuantize(
          const GeoBounds(
            minLng: double.nan,
            minLat: 10.4,
            maxLng: -66.8,
            maxLat: 10.5,
          ),
        ),
        isNull,
      );
    });

    test('cuantiza a 3 decimales hacia afuera sin -0.0 ni artefactos IEEE-754', () {
      final quantized = resolver.clampAndQuantize(
        const GeoBounds(
          minLng: -66.9801,
          minLat: 10.4200,
          maxLng: -0.0001,
          maxLat: 10.5501,
        ),
      );

      expect(quantized, isNotNull);
      expect(quantized!.minLng, -66.981);
      expect(quantized.minLat, 10.42);
      expect(quantized.maxLng, 0.0);
      expect(quantized.maxLng.isNegative, isFalse);
      expect(quantized.maxLat, 10.551);

      // Exacto en milésimas no debe expandirse por errores binarios
      final exact = resolver.clampAndQuantize(
        const GeoBounds(
          minLng: -66.980,
          minLat: 10.420,
          maxLng: -66.800,
          maxLat: 10.550,
        ),
      );
      expect(exact, isNotNull);
      expect(exact!.minLng, -66.98);
      expect(exact.minLat, 10.42);
      expect(exact.maxLng, -66.8);
      expect(exact.maxLat, 10.55);
    });

    test('formatBbox serializa con punto decimal invariante', () {
      const bounds = GeoBounds(
        minLng: -66.981,
        minLat: 10.42,
        maxLng: 0.0,
        maxLat: 10.551,
      );
      final csv = resolver.formatBbox(bounds);
      expect(csv, '-66.981,10.420,0.000,10.551');
      expect(csv.contains(','), isTrue); // separador CSV
      expect('.'.allMatches(csv).length, 4);
    });
  });

  group('ZoomLevelResolver - degradación preventiva y omisión de bbox (RF-05.4, RF-05.5, RF-14.2)', () {
    test('mantiene h3_res8 cuando el área cuantizada está dentro de 0.5°²', () {
      final query = resolver.resolveViewport(
        zoom: 14.0,
        rawBounds: const GeoBounds(
          minLng: -66.95,
          minLat: 10.45,
          maxLng: -66.85,
          maxLat: 10.55,
        ),
      );

      expect(query.requestedLevel, MapLevel.h3Res8);
      expect(query.effectiveLevel, MapLevel.h3Res8);
      expect(query.wasDegraded, isFalse);
      expect(query.omitBboxInRequest, isFalse);
      expect(query.shouldOmitQuery, isFalse);
      expect(query.formattedBbox, '-66.950,10.450,-66.850,10.550');
    });

    test('degrada h3_res8 a h3_res7 si la expansión por cuantización supera 0.5°²', () {
      // Área original 0.706 * 0.706 = 0.498436 <= 0.5, pero cuantizada hacia afuera:
      // 0.708 * 0.708 = 0.501264 > 0.5 -> debe degradar a h3_res7!
      final query = resolver.resolveViewport(
        zoom: 14.2,
        rawBounds: const GeoBounds(
          minLng: -66.7071,
          minLat: 10.0001,
          maxLng: -66.0001,
          maxLat: 10.7071,
        ),
      );

      expect(query.quantizedBbox, isNotNull);
      expect(query.quantizedBbox!.areaDegSq, greaterThan(0.5));
      expect(query.requestedLevel, MapLevel.h3Res8);
      expect(query.effectiveLevel, MapLevel.h3Res7);
      expect(query.wasDegraded, isTrue);
      expect(query.omitBboxInRequest, isFalse);
      expect(query.formattedBbox, isNotNull);
    });

    test('degrada h3_res8 hasta parroquia si supera 12.0°² y omite bbox', () {
      final query = resolver.resolveViewport(
        zoom: 14.0,
        rawBounds: const GeoBounds(
          minLng: -68.0,
          minLat: 8.0,
          maxLng: -63.0,
          maxLat: 11.0,
        ),
      );

      expect(query.requestedLevel, MapLevel.h3Res8);
      expect(query.effectiveLevel, MapLevel.parroquia);
      expect(query.wasDegraded, isTrue);
      expect(query.omitBboxInRequest, isTrue);
      expect(query.formattedBbox, isNull);
      expect(query.shouldOmitQuery, isFalse);
    });

    test('omite bbox en niveles administrativos estado, municipio y parroquia', () {
      for (final zoom in [5.5, 8.0, 10.5]) {
        final query = resolver.resolveViewport(
          zoom: zoom,
          rawBounds: const GeoBounds(
            minLng: -67.0,
            minLat: 10.0,
            maxLng: -66.0,
            maxLat: 11.0,
          ),
        );
        expect(query.effectiveLevel.isAdministrative, isTrue);
        expect(query.omitBboxInRequest, isTrue);
        expect(query.formattedBbox, isNull);
        expect(query.shouldOmitQuery, isFalse);
      }
    });

    test('marca shouldOmitQuery en H3 cuando el bbox es degenerado o inválido', () {
      final query = resolver.resolveViewport(
        zoom: 14.0,
        rawBounds: const GeoBounds(
          minLng: -66.9,
          minLat: 10.5,
          maxLng: -66.9,
          maxLat: 10.6,
        ),
      );

      expect(query.requestedLevel, MapLevel.h3Res8);
      expect(query.omitBboxInRequest, isFalse);
      expect(query.quantizedBbox, isNull);
      expect(query.formattedBbox, isNull);
      expect(query.shouldOmitQuery, isTrue);
    });
  });

  group('ZoomLevelResolver - elegibilidad OpenInfraMap (RF-08.2)', () {
    const validBounds = GeoBounds(
      minLng: -67.0,
      minLat: 10.0,
      maxLng: -65.0,
      maxLat: 11.5,
    ); // área = 3.0 <= 4.0

    const oversizedBounds = GeoBounds(
      minLng: -68.0,
      minLat: 9.0,
      maxLng: -65.0,
      maxLat: 11.0,
    ); // área = 6.0 > 4.0

    test('solo es elegible cuando toggleEnabled && zoom >= 10.0 && area <= 4.0', () {
      expect(
        resolver.isInfrastructureEligible(
          toggleEnabled: true,
          zoom: 10.0,
          quantizedBounds: validBounds,
          maxAreaInfrastructure: AppConfig.defaultMaxAreaInfrastructure,
        ),
        isTrue,
      );

      expect(
        resolver.isInfrastructureEligible(
          toggleEnabled: false,
          zoom: 12.0,
          quantizedBounds: validBounds,
          maxAreaInfrastructure: AppConfig.defaultMaxAreaInfrastructure,
        ),
        isFalse,
      );

      expect(
        resolver.isInfrastructureEligible(
          toggleEnabled: true,
          zoom: 9.99,
          quantizedBounds: validBounds,
          maxAreaInfrastructure: AppConfig.defaultMaxAreaInfrastructure,
        ),
        isFalse,
      );

      expect(
        resolver.isInfrastructureEligible(
          toggleEnabled: true,
          zoom: 12.0,
          quantizedBounds: oversizedBounds,
          maxAreaInfrastructure: AppConfig.defaultMaxAreaInfrastructure,
        ),
        isFalse,
      );

      expect(
        resolver.isInfrastructureEligible(
          toggleEnabled: true,
          zoom: 12.0,
          quantizedBounds: null,
          maxAreaInfrastructure: AppConfig.defaultMaxAreaInfrastructure,
        ),
        isFalse,
      );
    });
  });
}
