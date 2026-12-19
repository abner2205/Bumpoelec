import 'package:bumpoelec_mobile/features/map/domain/h3_boundary_service.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/domain/touch_hit_resolver.dart';
import 'package:bumpoelec_mobile/features/map/domain/venezuela_geo_validator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:h3_flutter_plus/h3_flutter_plus.dart';

void main() {
  group('H3BoundaryService y validacion de indices (RF-07.1, RF-07.3)', () {
    test('isValidH3HexFormat acepta hex valido de 15-16 caracteres y rechaza invalidos', () {
      expect(isValidH3HexFormat('8866468b59fffff'), isTrue);
      expect(isValidH3HexFormat('8866468B59FFFFF'), isTrue);
      expect(isValidH3HexFormat('08866468b59fffff'), isTrue);
      expect(isValidH3HexFormat('  8866468b59fffff  '), isTrue);

      expect(isValidH3HexFormat(''), isFalse);
      expect(isValidH3HexFormat('   '), isFalse);
      expect(isValidH3HexFormat('0x8866468b59fffff'), isFalse);
      expect(isValidH3HexFormat('8866468b59ffffz'), isFalse);
      expect(isValidH3HexFormat('8866468b59'), isFalse);
      expect(isValidH3HexFormat('8866468b59fffffff'), isFalse);
      expect(isValidH3HexFormat('000000000000000'), isFalse);
    });

    test('normalizeClosedH3Ring cierra el poligono y rechaza vertices invalidos', () {
      final openHex = <GeoPoint>[
        const GeoPoint(lat: 10.48, lng: -66.90),
        const GeoPoint(lat: 10.49, lng: -66.90),
        const GeoPoint(lat: 10.495, lng: -66.89),
        const GeoPoint(lat: 10.49, lng: -66.88),
        const GeoPoint(lat: 10.48, lng: -66.88),
        const GeoPoint(lat: 10.475, lng: -66.89),
      ];

      final closed = normalizeClosedH3Ring(openHex);
      expect(closed, isNotNull);
      expect(closed!.length, openHex.length + 1);
      expect(closed.first, closed.last);

      expect(normalizeClosedH3Ring(openHex.take(2).toList()), isNull);
      expect(
        normalizeClosedH3Ring(const [
          GeoPoint(lat: double.nan, lng: -66.9),
          GeoPoint(lat: 10.4, lng: -66.9),
          GeoPoint(lat: 10.5, lng: -66.8),
        ]),
        isNull,
      );
    });

    test('H3FlutterBoundaryService descarta individualmente indices invalidos, falsos o corruptos', () async {
      const validHexA = '8866468b59fffff';
      const validHexB = '8866468b5bfffff';
      const invalidCellHex = '8866468b5cfffff';
      const throwingHex = '8866468b5dfffff';

      final fakeH3 = _FakeH3(
        validCells: {
          BigInt.parse(validHexA, radix: 16),
          BigInt.parse(validHexB, radix: 16),
          BigInt.parse(throwingHex, radix: 16),
        },
        throwingCells: {BigInt.parse(throwingHex, radix: 16)},
      );

      final service = H3FlutterBoundaryService(h3Loader: () => fakeH3);
      final boundaries = await service.buildBoundaries([
        '',
        'not-hex',
        '000000000000000',
        validHexA,
        '  $validHexA  ',
        invalidCellHex,
        throwingHex,
        validHexB,
      ]);

      expect(boundaries.keys, containsAll([validHexA, validHexB]));
      expect(boundaries.length, 2);
      expect(boundaries[validHexA]!.first, boundaries[validHexA]!.last);
      expect(boundaries[validHexB]!.first, boundaries[validHexB]!.last);
    });

    test('fake H3BoundaryService devuelve mapa vacio para lote totalmente invalido', () async {
      const service = _FakeH3BoundaryService({
        '8866468b59fffff': [
          GeoPoint(lat: 10.48, lng: -66.90),
          GeoPoint(lat: 10.49, lng: -66.90),
          GeoPoint(lat: 10.49, lng: -66.89),
          GeoPoint(lat: 10.48, lng: -66.90),
        ],
      });

      final emptyResult = await service.buildBoundaries(['', 'zzz', '0x123']);
      expect(emptyResult, isEmpty);

      final validResult = await service.buildBoundaries([
        '8866468b59fffff',
        'corrupto',
      ]);
      expect(validResult.keys, ['8866468b59fffff']);
    });
  });

  group('VenezuelaGeoValidator (RF-11.2, RF-11.6, QA #2)', () {
    final mainland = _adminRect(
      pcode: 'VE01',
      nombre: 'Costa Central',
      minLng: -67.5,
      minLat: 10.0,
      maxLng: -66.5,
      maxLat: 10.6,
    );
    final losRoques = _adminRect(
      pcode: 'VE25',
      nombre: 'Dependencias Federales',
      minLng: -66.85,
      minLat: 11.75,
      maxLng: -66.60,
      maxLat: 11.95,
    );

    final validator = VenezuelaGeoValidator(
      stateBoundaries: [mainland, losRoques],
      coastMarginKm: 15.0,
    );

    test('haversineDistanceKm calcula distancias realistas y rechaza no finitos', () {
      const caracas = GeoPoint(lat: 10.4806, lng: -66.9036);
      const maracaibo = GeoPoint(lat: 10.6544, lng: -71.6406);
      final distKm = haversineDistanceKm(caracas, maracaibo);
      expect(distKm, inInclusiveRange(510.0, 525.0));
      expect(haversineDistanceKm(caracas, caracas), 0.0);
      expect(
        haversineDistanceKm(caracas, const GeoPoint(lat: double.nan, lng: 0)),
        double.infinity,
      );
    });

    test('punto continental dentro devuelve inside', () {
      const caracas = GeoPoint(lat: 10.48, lng: -66.90);
      expect(validator.check(caracas), VenezuelaCheckResult.inside);
    });

    test('punto insular (Los Roques) dentro devuelve inside', () {
      const granRoque = GeoPoint(lat: 11.85, lng: -66.68);
      expect(validator.check(granRoque), VenezuelaCheckResult.inside);
    });

    test('punto costero a menos de 15 km del borde devuelve inside', () {
      // ~10 km al norte del borde lat 10.6 (~0.09 grados de latitud)
      const offCoast = GeoPoint(lat: 10.69, lng: -66.90);
      final dist = haversineDistanceKm(
        offCoast,
        const GeoPoint(lat: 10.6, lng: -66.90),
      );
      expect(dist, lessThan(15.0));
      expect(validator.check(offCoast), VenezuelaCheckResult.inside);
    });

    test('punto costero a mas de 15 km del borde o en Colombia devuelve outside', () {
      // ~18 km al norte del borde lat 10.6 (~0.165 grados de latitud)
      const farSea = GeoPoint(lat: 10.765, lng: -66.90);
      final distSea = haversineDistanceKm(
        farSea,
        const GeoPoint(lat: 10.6, lng: -66.90),
      );
      expect(distSea, greaterThan(15.0));
      expect(validator.check(farSea), VenezuelaCheckResult.outside);

      const bogota = GeoPoint(lat: 4.711, lng: -74.0721);
      expect(validator.check(bogota), VenezuelaCheckResult.outside);
    });

    test('soporta anillos interiores (huecos) cuando estan lejos del borde', () {
      final exterior = <GeoPoint>[
        const GeoPoint(lat: 0.0, lng: 0.0),
        const GeoPoint(lat: 0.0, lng: 2.0),
        const GeoPoint(lat: 2.0, lng: 2.0),
        const GeoPoint(lat: 2.0, lng: 0.0),
        const GeoPoint(lat: 0.0, lng: 0.0),
      ];
      final hole = <GeoPoint>[
        const GeoPoint(lat: 0.5, lng: 0.5),
        const GeoPoint(lat: 0.5, lng: 1.5),
        const GeoPoint(lat: 1.5, lng: 1.5),
        const GeoPoint(lat: 1.5, lng: 0.5),
        const GeoPoint(lat: 0.5, lng: 0.5),
      ];
      final ringValidator = VenezuelaGeoValidator(
        stateBoundaries: [
          AdminBoundaryFeature(
            pcode: 'VE99',
            nombre: 'Con hueco',
            polygons: [
              [exterior, hole],
            ],
            bounds: const GeoBounds(
              minLng: 0.0,
              minLat: 0.0,
              maxLng: 2.0,
              maxLat: 2.0,
            ),
          ),
        ],
        coastMarginKm: 15.0,
      );

      // Centro del hueco esta a ~55 km del borde mas cercano
      expect(
        ringValidator.check(const GeoPoint(lat: 1.0, lng: 1.0)),
        VenezuelaCheckResult.outside,
      );
      // Entre el borde exterior y el hueco
      expect(
        ringValidator.check(const GeoPoint(lat: 0.25, lng: 1.0)),
        VenezuelaCheckResult.inside,
      );
    });

    test('assets vacios o invalidos devuelven unavailable sin lanzar excepcion', () {
      final emptyValidator = VenezuelaGeoValidator(stateBoundaries: const []);
      expect(emptyValidator.hasValidBoundaries, isFalse);
      expect(
        emptyValidator.check(const GeoPoint(lat: 10.48, lng: -66.90)),
        VenezuelaCheckResult.unavailable,
      );

      final corruptValidator = VenezuelaGeoValidator(
        stateBoundaries: [
          AdminBoundaryFeature(
            pcode: 'BAD',
            nombre: 'Corrupto',
            polygons: const [
              [
                [GeoPoint(lat: double.nan, lng: -66.9), GeoPoint(lat: 10, lng: -66)],
              ],
            ],
            bounds: const GeoBounds(minLng: -67, minLat: 9, maxLng: -65, maxLat: 11),
          ),
        ],
      );
      expect(corruptValidator.hasValidBoundaries, isFalse);
      expect(
        corruptValidator.check(const GeoPoint(lat: 10.48, lng: -66.90)),
        VenezuelaCheckResult.unavailable,
      );
    });

    test('coordenada no finita devuelve outside cuando hay poligonos validos', () {
      expect(
        validator.check(const GeoPoint(lat: double.infinity, lng: -66.9)),
        VenezuelaCheckResult.outside,
      );
    });
  });

  group('TouchHitResolver (RF-10.1–10.6)', () {
    const resolver = TouchHitResolver();
    const origin = GeoPoint(lat: 10.0, lng: -66.0);

    // Proyector lineal de prueba: 1 grado = 100 dp exactos.
    ScreenPoint linearProject(GeoPoint p) => ScreenPoint(
      x: (p.lng - origin.lng) * 100.0,
      y: -(p.lat - origin.lat) * 100.0,
    );

    const sampleSubstation = InfrastructureItem(
      id: 1,
      osmKey: 'node/1',
      tipo: InfrastructureKind.substation,
      nombre: 'Subestacion Chacao',
      voltaje: '230 kV',
      operador: 'CORPOELEC',
      geometry: GeoJsonPoint(
        point: GeoPoint(lat: 10.0, lng: -65.845), // 15.5 dp al este
        bounds: GeoBounds(
          minLng: -65.845,
          minLat: 10.0,
          maxLng: -65.845,
          maxLat: 10.0,
        ),
      ),
    );

    test('radio tactil de 16 dp: acepta <= 16 dp y rechaza > 16 dp', () {
      const at16Dp = InfrastructureItem(
        id: 2,
        osmKey: 'node/2',
        tipo: InfrastructureKind.substation,
        geometry: GeoJsonPoint(
          point: GeoPoint(lat: 10.0, lng: -65.84), // 16.0 dp
          bounds: GeoBounds(
            minLng: -65.84,
            minLat: 10.0,
            maxLng: -65.84,
            maxLat: 10.0,
          ),
        ),
      );
      const at165Dp = InfrastructureItem(
        id: 3,
        osmKey: 'node/3',
        tipo: InfrastructureKind.substation,
        geometry: GeoJsonPoint(
          point: GeoPoint(lat: 10.0, lng: -65.835), // 16.5 dp
          bounds: GeoBounds(
            minLng: -65.835,
            minLat: 10.0,
            maxLng: -65.835,
            maxLat: 10.0,
          ),
        ),
      );

      final hitInside = resolver.resolve(
        tapGeo: origin,
        project: linearProject,
        infrastructureItems: [sampleSubstation],
      );
      expect(hitInside, isA<InfrastructureSelection>());
      expect((hitInside! as InfrastructureSelection).item.id, 1);

      final hitBoundary = resolver.resolve(
        tapGeo: origin,
        project: linearProject,
        infrastructureItems: [at16Dp],
      );
      expect(hitBoundary, isA<InfrastructureSelection>());

      final hitOutside = resolver.resolve(
        tapGeo: origin,
        project: linearProject,
        infrastructureItems: [at165Dp],
      );
      expect(hitOutside, isNull);

      // Aunque se intente configurar radio < 16, se respeta minimo 16 dp.
      const clampedResolver = TouchHitResolver(minTouchRadiusDp: 4.0);
      expect(clampedResolver.effectiveTouchRadiusDp, 16.0);
      expect(
        clampedResolver.resolve(
          tapGeo: origin,
          project: linearProject,
          infrastructureItems: [sampleSubstation],
        ),
        isA<InfrastructureSelection>(),
      );
    });

    test('precedencia: substation gana a line mas cercana y a igual tipo gana la mas cercana', () {
      final closeLine = InfrastructureItem(
        id: 10,
        osmKey: 'way/10',
        tipo: InfrastructureKind.line,
        nombre: 'Linea Cercana',
        geometry: GeoJsonLineString(
          points: const [
            GeoPoint(lat: 9.8, lng: -65.99), // 1 dp al este
            GeoPoint(lat: 10.2, lng: -65.99),
          ],
          bounds: const GeoBounds(
            minLng: -65.99,
            minLat: 9.8,
            maxLng: -65.99,
            maxLat: 10.2,
          ),
        ),
      );
      final fartherLine = InfrastructureItem(
        id: 11,
        osmKey: 'way/11',
        tipo: InfrastructureKind.line,
        nombre: 'Linea Lejana',
        geometry: GeoJsonLineString(
          points: const [
            GeoPoint(lat: 9.8, lng: -65.92), // 8 dp al este
            GeoPoint(lat: 10.2, lng: -65.92),
          ],
          bounds: const GeoBounds(
            minLng: -65.92,
            minLat: 9.8,
            maxLng: -65.92,
            maxLat: 10.2,
          ),
        ),
      );
      const closerSubstation = InfrastructureItem(
        id: 12,
        osmKey: 'node/12',
        tipo: InfrastructureKind.substation,
        geometry: GeoJsonPoint(
          point: GeoPoint(lat: 10.0, lng: -65.95), // 5 dp al este
          bounds: GeoBounds(
            minLng: -65.95,
            minLat: 10.0,
            maxLng: -65.95,
            maxLat: 10.0,
          ),
        ),
      );

      // substation (15.5 dp) gana a line (1 dp)
      final subVsLine = resolver.resolve(
        tapGeo: origin,
        project: linearProject,
        infrastructureItems: [closeLine, sampleSubstation],
      );
      expect((subVsLine! as InfrastructureSelection).item.id, 1);

      // entre dos lineas gana la mas cercana (id 10)
      final lineVsLine = resolver.resolve(
        tapGeo: origin,
        project: linearProject,
        infrastructureItems: [fartherLine, closeLine],
      );
      expect((lineVsLine! as InfrastructureSelection).item.id, 10);

      // entre dos subestaciones gana la mas cercana (id 12)
      final subVsSub = resolver.resolve(
        tapGeo: origin,
        project: linearProject,
        infrastructureItems: [sampleSubstation, closerSubstation],
      );
      expect((subVsSub! as InfrastructureSelection).item.id, 12);
    });

    test('precedencia: H3/territorio con datos > infraestructura > admin sin_datos y adjunta secondaryInfrastructure', () {
      final cellBounds = <GeoPoint>[
        const GeoPoint(lat: 9.95, lng: -66.05),
        const GeoPoint(lat: 9.95, lng: -65.95),
        const GeoPoint(lat: 10.05, lng: -65.95),
        const GeoPoint(lat: 10.05, lng: -66.05),
        const GeoPoint(lat: 9.95, lng: -66.05),
      ];
      final h3Item = MapH3Res8Item(
        id: '8866468b59fffff',
        h3Res7: '8766468b5ffffff',
        parroquiaId: 101,
        municipioId: 10,
        estadoId: 1,
        estado: CellStatus.sinLuzConfirmado,
        ultimaActualizacion: DateTime.utc(2026, 12, 19, 2),
        reportesEpisodioCount: 5,
        tiempoEstimadoMuestras: 0,
      );
      final adminFeature = _adminRect(
        pcode: 'VE010101',
        nombre: 'Parroquia Centro',
        minLng: -66.5,
        minLat: 9.5,
        maxLng: -65.5,
        maxLat: 10.5,
      );

      // 1. H3 con datos gana y adjunta subestacion secundaria
      final h3Selection = resolver.resolve(
        tapGeo: origin,
        project: linearProject,
        h3Res8Candidates: [H3Res8HitCandidate(item: h3Item, boundary: cellBounds)],
        adminCandidates: [
          AdminHitCandidate(level: MapLevel.parroquia, feature: adminFeature),
        ],
        infrastructureItems: [sampleSubstation],
      );
      expect(h3Selection, isA<H3Res8Selection>());
      expect(h3Selection!.secondaryInfrastructure?.id, sampleSubstation.id);

      // 2. Sin H3, territorio administrativo con datos gana y adjunta secundaria
      final adminWithData = MapAggregatedItem(
        id: '101',
        pcode: 'VE010101',
        nombre: 'Parroquia Centro',
        estado: CellStatus.conLuz,
        conteos: const AggregatedCounts(
          sinLuzConfirmado: 0,
          sinLuzProbable: 0,
          conLuz: 3,
          celdasConDatos: 3,
        ),
        porcentajeAfectacion: 0.0,
        ultimaActualizacion: DateTime.utc(2026, 12, 19, 2),
      );
      final adminSelection = resolver.resolve(
        tapGeo: origin,
        project: linearProject,
        adminCandidates: [
          AdminHitCandidate(
            level: MapLevel.parroquia,
            feature: adminFeature,
            stateItem: adminWithData,
          ),
        ],
        infrastructureItems: [sampleSubstation],
      );
      expect(adminSelection, isA<AdminTerritorySelection>());
      expect((adminSelection! as AdminTerritorySelection).parroquiaId, 101);
      expect(adminSelection.secondaryInfrastructure?.id, sampleSubstation.id);

      // 3. Infraestructura sobre territorio sin_datos gana al territorio sin_datos
      final infraOverNoData = resolver.resolve(
        tapGeo: origin,
        project: linearProject,
        adminCandidates: [
          AdminHitCandidate(level: MapLevel.parroquia, feature: adminFeature),
        ],
        infrastructureItems: [sampleSubstation],
      );
      expect(infraOverNoData, isA<InfrastructureSelection>());

      // 4. Sin infraestructura cerca, territorio sin_datos si es inspeccionable
      final noDataSelection = resolver.resolve(
        tapGeo: origin,
        project: linearProject,
        adminCandidates: [
          AdminHitCandidate(level: MapLevel.parroquia, feature: adminFeature),
        ],
      );
      expect(noDataSelection, isA<AdminTerritorySelection>());
      expect(
        (noDataSelection! as AdminTerritorySelection).estado,
        CellStatus.sinDatos,
      );

      // 5. Toque vacio devuelve null
      final emptyTap = resolver.resolve(
        tapGeo: const GeoPoint(lat: 12.0, lng: -68.0),
        project: linearProject,
        h3Res8Candidates: [H3Res8HitCandidate(item: h3Item, boundary: cellBounds)],
        adminCandidates: [
          AdminHitCandidate(level: MapLevel.parroquia, feature: adminFeature),
        ],
        infrastructureItems: [sampleSubstation],
      );
      expect(emptyTap, isNull);
    });

    test('soporta todas las geometrias GeoJSON y proyeccion por metersPerLogicalPixel', () {
      final geometries = <GeoJsonGeometry>[
        GeoJsonMultiPoint(
          points: const [
            GeoPoint(lat: 10.5, lng: -66.5),
            GeoPoint(lat: 10.0, lng: -65.9), // 10 dp
          ],
          bounds: const GeoBounds(minLng: -66.5, minLat: 10.0, maxLng: -65.9, maxLat: 10.5),
        ),
        GeoJsonMultiLineString(
          lines: const [
            [GeoPoint(lat: 11.0, lng: -66.0), GeoPoint(lat: 11.2, lng: -66.0)],
            [GeoPoint(lat: 9.9, lng: -65.9), GeoPoint(lat: 10.1, lng: -65.9)],
          ],
          bounds: const GeoBounds(minLng: -66.0, minLat: 9.9, maxLng: -65.9, maxLat: 11.2),
        ),
        GeoJsonPolygon(
          rings: const [
            [
              GeoPoint(lat: 9.98, lng: -66.02),
              GeoPoint(lat: 9.98, lng: -65.98),
              GeoPoint(lat: 10.02, lng: -65.98),
              GeoPoint(lat: 10.02, lng: -66.02),
              GeoPoint(lat: 9.98, lng: -66.02),
            ],
          ],
          bounds: const GeoBounds(minLng: -66.02, minLat: 9.98, maxLng: -65.98, maxLat: 10.02),
        ),
        GeoJsonMultiPolygon(
          polygons: const [
            [
              [
                GeoPoint(lat: 9.9, lng: -65.9),
                GeoPoint(lat: 9.9, lng: -65.8),
                GeoPoint(lat: 10.1, lng: -65.8),
                GeoPoint(lat: 10.1, lng: -65.9),
                GeoPoint(lat: 9.9, lng: -65.9),
              ],
            ],
          ],
          bounds: const GeoBounds(minLng: -65.9, minLat: 9.9, maxLng: -65.8, maxLat: 10.1),
        ),
      ];

      for (var i = 0; i < geometries.length; i++) {
        final item = InfrastructureItem(
          id: 50 + i,
          osmKey: 'obj/${50 + i}',
          tipo: InfrastructureKind.substation,
          geometry: geometries[i],
        );
        final hit = resolver.resolve(
          tapGeo: origin,
          project: linearProject,
          infrastructureItems: [item],
        );
        expect(hit, isA<InfrastructureSelection>(), reason: 'geometry #$i');
      }

      // Proyeccion local via metersPerLogicalPixel: 10 m/dp -> 100 m = 10 dp
      const nearbyPoint = InfrastructureItem(
        id: 99,
        osmKey: 'node/99',
        tipo: InfrastructureKind.substation,
        geometry: GeoJsonPoint(
          point: GeoPoint(lat: 10.0009, lng: -66.0), // ~100 m al norte
          bounds: GeoBounds(
            minLng: -66.0,
            minLat: 10.0009,
            maxLng: -66.0,
            maxLat: 10.0009,
          ),
        ),
      );
      final localHit = resolver.resolve(
        tapGeo: origin,
        metersPerLogicalPixel: 10.0,
        infrastructureItems: [nearbyPoint],
      );
      expect(localHit, isA<InfrastructureSelection>());

      final tooFarHit = resolver.resolve(
        tapGeo: origin,
        metersPerLogicalPixel: 5.0, // 100 m = 20 dp > 16 dp
        infrastructureItems: [nearbyPoint],
      );
      expect(tooFarHit, isNull);
    });

    test('ignora defensivamente candidatos H3 en sin_datos y tapGeo no finito', () {
      final h3NoData = MapH3Res8Item(
        id: '8866468b59fffff',
        h3Res7: '8766468b5ffffff',
        parroquiaId: 101,
        municipioId: 10,
        estadoId: 1,
        estado: CellStatus.sinDatos,
        ultimaActualizacion: DateTime.utc(2026, 12, 19, 2),
        reportesEpisodioCount: 0,
        tiempoEstimadoMuestras: 0,
      );
      final bounds = <GeoPoint>[
        const GeoPoint(lat: 9.95, lng: -66.05),
        const GeoPoint(lat: 9.95, lng: -65.95),
        const GeoPoint(lat: 10.05, lng: -65.95),
        const GeoPoint(lat: 10.05, lng: -66.05),
        const GeoPoint(lat: 9.95, lng: -66.05),
      ];

      expect(
        resolver.resolve(
          tapGeo: origin,
          project: linearProject,
          h3Res8Candidates: [H3Res8HitCandidate(item: h3NoData, boundary: bounds)],
        ),
        isNull,
      );

      expect(
        resolver.resolve(
          tapGeo: const GeoPoint(lat: double.nan, lng: -66.0),
          project: linearProject,
          infrastructureItems: [sampleSubstation],
        ),
        isNull,
      );
    });
  });
}

AdminBoundaryFeature _adminRect({
  required String pcode,
  required String nombre,
  required double minLng,
  required double minLat,
  required double maxLng,
  required double maxLat,
}) {
  final ring = <GeoPoint>[
    GeoPoint(lat: minLat, lng: minLng),
    GeoPoint(lat: minLat, lng: maxLng),
    GeoPoint(lat: maxLat, lng: maxLng),
    GeoPoint(lat: maxLat, lng: minLng),
    GeoPoint(lat: minLat, lng: minLng),
  ];
  return AdminBoundaryFeature(
    pcode: pcode,
    nombre: nombre,
    polygons: [
      [ring],
    ],
    bounds: GeoBounds(
      minLng: minLng,
      minLat: minLat,
      maxLng: maxLng,
      maxLat: maxLat,
    ),
  );
}

class _FakeH3BoundaryService implements H3BoundaryService {
  const _FakeH3BoundaryService(this._fixtures);

  final Map<String, List<GeoPoint>> _fixtures;

  @override
  Future<Map<String, List<GeoPoint>>> buildBoundaries(
    Iterable<String> h3Indexes,
  ) async {
    return {
      for (final raw in h3Indexes)
        if (_fixtures.containsKey(raw.trim())) raw.trim(): _fixtures[raw.trim()]!,
    };
  }
}

class _FakeH3 implements H3 {
  _FakeH3({
    required this.validCells,
    this.throwingCells = const {},
  });

  final Set<BigInt> validCells;
  final Set<BigInt> throwingCells;

  @override
  bool isValidCell(BigInt h3Index) => validCells.contains(h3Index);

  @override
  List<LatLng> cellToBoundary(BigInt h3Index) {
    if (throwingCells.contains(h3Index)) {
      throw StateError('Corrupt H3 cell');
    }
    return const [
      LatLng(lat: 10.48, lng: -66.90),
      LatLng(lat: 10.49, lng: -66.90),
      LatLng(lat: 10.495, lng: -66.89),
      LatLng(lat: 10.49, lng: -66.88),
      LatLng(lat: 10.48, lng: -66.88),
      LatLng(lat: 10.475, lng: -66.89),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
