import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/sectors/domain/sector_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SearchResultLevel', () {
    test('parsea valores de openapi.yaml y expone etiquetas/descenso', () {
      expect(SearchResultLevel.tryParse('estado'), SearchResultLevel.estado);
      expect(
        SearchResultLevel.tryParse('  MUNICIPIO '),
        SearchResultLevel.municipio,
      );
      expect(
        SearchResultLevel.tryParse('parroquia'),
        SearchResultLevel.parroquia,
      );
      expect(SearchResultLevel.tryParse('sector'), SearchResultLevel.sector);
      expect(SearchResultLevel.tryParse('h3_res8'), isNull);
      expect(SearchResultLevel.tryParse(123), isNull);

      expect(SearchResultLevel.estado.labelEs, 'Estado');
      expect(SearchResultLevel.municipio.labelEs, 'Municipio');
      expect(SearchResultLevel.parroquia.labelEs, 'Parroquia');
      expect(SearchResultLevel.sector.labelEs, 'Sector');

      expect(SearchResultLevel.estado.canDescend, isTrue);
      expect(SearchResultLevel.municipio.canDescend, isTrue);
      expect(SearchResultLevel.parroquia.canDescend, isTrue);
      expect(SearchResultLevel.sector.canDescend, isFalse);
    });
  });

  group('normalizeSectorQuery (RF-02.1)', () {
    test('aplica trim y colapsa secuencias de espacios en blanco', () {
      final empty = normalizeSectorQuery('   \t\n  ');
      expect(empty.query, '');
      expect(empty.isEmpty, isTrue);
      expect(empty.canTriggerSearch, isFalse);
      expect(empty.wasTruncated, isFalse);

      final singleChar = normalizeSectorQuery('  a  ');
      expect(singleChar.query, 'a');
      expect(singleChar.canTriggerSearch, isFalse);
      expect(singleChar.wasTruncated, isFalse);

      final valid = normalizeSectorQuery('  23   de\t\nEnero  ');
      expect(valid.query, '23 de Enero');
      expect(valid.canTriggerSearch, isTrue);
      expect(valid.wasTruncated, isFalse);
      expect(valid.cacheKeyPart, '23 de enero');
    });

    test('impone tope de 100 caracteres tras normalizar con bandera wasTruncated', () {
      final exact100WithOuterSpaces = '  ${'a' * 50}   ${'b' * 49}  ';
      final exact = normalizeSectorQuery(exact100WithOuterSpaces);
      expect(exact.query.length, 100);
      expect(exact.wasTruncated, isFalse);

      final over100 = normalizeSectorQuery('${'x' * 100}y');
      expect(over100.query, 'x' * 100);
      expect(over100.query.length, 100);
      expect(over100.wasTruncated, isTrue);

      final trailingSpaceAtBoundary = normalizeSectorQuery(
        '${'a' * 99}   ${'b' * 10}',
      );
      expect(trailingSpaceAtBoundary.query, 'a' * 99);
      expect(trailingSpaceAtBoundary.wasTruncated, isTrue);
    });

    test('no corta pares sustitutos UTF-16 al truncar a 100 caracteres', () {
      final input = '${'a' * 99}\u{1F600}extra';
      final normalized = normalizeSectorQuery(input);
      expect(normalized.wasTruncated, isTrue);
      expect(normalized.query, 'a' * 99);
    });
  });

  group('formatHierarchySubtitle (RF-02.5)', () {
    test('no repite estado_nombre en nivel estado y formatea jerarquía padre', () {
      expect(
        formatHierarchySubtitle(
          nivel: SearchResultLevel.estado,
          nombre: 'Miranda',
          estadoNombre: 'Miranda',
        ),
        isNull,
      );

      expect(
        formatHierarchySubtitle(
          nivel: SearchResultLevel.municipio,
          nombre: 'Trujillo',
          estadoNombre: 'Trujillo',
        ),
        'Trujillo',
      );

      expect(
        formatHierarchySubtitle(
          nivel: SearchResultLevel.parroquia,
          nombre: 'El Recreo',
          municipioNombre: 'Libertador',
          estadoNombre: 'Distrito Capital',
        ),
        'Libertador · Distrito Capital',
      );

      expect(
        formatHierarchySubtitle(
          nivel: SearchResultLevel.sector,
          nombre: 'Los Palos Grandes',
          parroquiaNombre: 'Chacao',
          municipioNombre: 'Chacao',
          estadoNombre: 'Miranda',
        ),
        'Chacao · Chacao · Miranda',
      );

      expect(
        formatHierarchySubtitle(
          nivel: SearchResultLevel.parroquia,
          nombre: 'El Recreo',
          municipioNombre: '  ',
          estadoNombre: 'Distrito Capital',
        ),
        'Distrito Capital',
      );
    });
  });

  group('Catálogos territoriales y parseo defensivo (RF-08.1, RF-08.2)', () {
    test('parsea EstadoListResponse preservando orden y descartando corruptos', () {
      final parsed = tryParseCatalogItemsEnvelope(
        {
          'items': [
            {
              'id': 2,
              'pcode': 'VE02',
              'nombre': 'Zulia',
              'centroide': {'lat': 10.64, 'lng': -71.61},
              'h3_index': '8861892801fffff',
              'estado': 'sin_luz_confirmado',
              'conteos': {
                'sin_luz_confirmado': 5,
                'sin_luz_probable': 2,
                'con_luz': 3,
                'celdas_con_datos': 10,
              },
              'porcentaje_afectacion': 70.0,
              'ultima_actualizacion': '2026-12-20T01:00:00Z',
            },
            // Ítem malformado: id <= 0
            {
              'id': 0,
              'pcode': 'VE00',
              'nombre': 'Inválido',
              'centroide': {'lat': 10.0, 'lng': -66.0},
              'h3_index': '8861892801fffff',
              'estado': 'sin_datos',
              'conteos': {
                'sin_luz_confirmado': 0,
                'sin_luz_probable': 0,
                'con_luz': 0,
                'celdas_con_datos': 0,
              },
              'porcentaje_afectacion': 0.0,
            },
            // Ítem malformado: falta pcode
            {
              'id': 3,
              'nombre': 'Sin Pcode',
              'centroide': {'lat': 10.0, 'lng': -66.0},
              'h3_index': '8861892801fffff',
              'estado': 'sin_datos',
              'conteos': {
                'sin_luz_confirmado': 0,
                'sin_luz_probable': 0,
                'con_luz': 0,
                'celdas_con_datos': 0,
              },
              'porcentaje_afectacion': 0.0,
            },
            {
              'id': 1,
              'pcode': 'VE01',
              'nombre': 'Amazonas',
              'centroide': {'lat': 3.5, 'lng': -66.0},
              'h3_index': '8861892803fffff',
              'estado': 'sin_datos',
              'conteos': {
                'sin_luz_confirmado': 0,
                'sin_luz_probable': 0,
                'con_luz': 0,
                'celdas_con_datos': 0,
              },
              'porcentaje_afectacion': 0.0,
            },
          ],
        },
        TerritorialEstadoSummary.tryFromJson,
      );

      expect(parsed, isNotNull);
      expect(parsed!.length, 2);
      // Mantiene exactamente el orden del servidor (id 2 antes que id 1)
      expect(parsed[0].id, 2);
      expect(parsed[0].nombre, 'Zulia');
      expect(parsed[0].estado, CellStatus.sinLuzConfirmado);
      expect(parsed[0].ultimaActualizacion, DateTime.utc(2026, 12, 20, 1));
      expect(parsed[1].id, 1);
      expect(parsed[1].ultimaActualizacion, isNull);
    });

    test('parsea MunicipioSummary, ParroquiaSummary y SectorItem', () {
      final municipios = tryParseCatalogItemsEnvelope(
        {
          'items': [
            {
              'id': 15,
              'pcode': 'VE1501',
              'estado_id': 15,
              'nombre': 'Chacao',
              'centroide': {'lat': 10.496, 'lng': -66.853},
              'h3_index': '8861892801fffff',
              'estado': 'con_luz',
              'conteos': {
                'sin_luz_confirmado': 0,
                'sin_luz_probable': 0,
                'con_luz': 4,
                'celdas_con_datos': 4,
              },
              'porcentaje_afectacion': 0.0,
            },
          ],
        },
        TerritorialMunicipioSummary.tryFromJson,
      );
      expect(municipios, hasLength(1));
      expect(municipios!.first.estadoId, 15);

      final parroquias = tryParseCatalogItemsEnvelope(
        {
          'items': [
            {
              'id': 1501,
              'pcode': 'VE150101',
              'municipio_id': 15,
              'estado_id': 15,
              'nombre': 'Chacao',
              'centroide': {'lat': 10.496, 'lng': -66.853},
              'h3_index': '8861892801fffff',
              'estado': 'sin_luz_probable',
              'conteos': {
                'sin_luz_confirmado': 0,
                'sin_luz_probable': 1,
                'con_luz': 1,
                'celdas_con_datos': 2,
              },
              'porcentaje_afectacion': 50.0,
            },
          ],
        },
        TerritorialParroquiaSummary.tryFromJson,
      );
      expect(parroquias, hasLength(1));
      expect(parroquias!.first.municipioId, 15);

      final sectores = tryParseCatalogItemsEnvelope(
        {
          'items': [
            {
              'id': 9001,
              'osm_key': 'way/123456',
              'nombre': 'Los Palos Grandes',
              'tipo_lugar': 'neighbourhood',
              'es_poligono': true,
              'centroide': {'lat': 10.501, 'lng': -66.844},
              'h3_index': '8861892801fffff',
              'parroquia_id': 1501,
              'parroquia_nombre': 'Chacao',
              'municipio_id': 15,
              'municipio_nombre': 'Chacao',
              'estado_id': 15,
              'estado_nombre': 'Miranda',
              'estado': 'con_luz',
              'conteos': {
                'sin_luz_confirmado': 0,
                'sin_luz_probable': 0,
                'con_luz': 3,
                'celdas_con_datos': 3,
              },
              'porcentaje_afectacion': 0.0,
            },
            // Sector corrupto (es_poligono no booleano)
            {
              'id': 9002,
              'osm_key': 'node/999',
              'nombre': 'Corrupto',
              'tipo_lugar': 'suburb',
              'es_poligono': 'true',
              'centroide': {'lat': 10.5, 'lng': -66.8},
              'h3_index': '8861892801fffff',
              'parroquia_id': 1501,
              'parroquia_nombre': 'Chacao',
              'municipio_id': 15,
              'municipio_nombre': 'Chacao',
              'estado_id': 15,
              'estado_nombre': 'Miranda',
              'estado': 'con_luz',
              'conteos': {
                'sin_luz_confirmado': 0,
                'sin_luz_probable': 0,
                'con_luz': 1,
                'celdas_con_datos': 1,
              },
              'porcentaje_afectacion': 0.0,
            },
          ],
        },
        SectorItem.tryFromJson,
      );
      expect(sectores, hasLength(1));
      expect(sectores!.first.osmKey, 'way/123456');
      expect(sectores.first.esPoligono, isTrue);
    });

    test('rechaza envoltorios raíz inválidos y acepta items vacío', () {
      expect(
        tryParseCatalogItemsEnvelope(null, TerritorialEstadoSummary.tryFromJson),
        isNull,
      );
      expect(
        tryParseCatalogItemsEnvelope(
          <String, Object?>{},
          TerritorialEstadoSummary.tryFromJson,
        ),
        isNull,
      );
      expect(
        tryParseCatalogItemsEnvelope(
          <String, Object?>{'items': 'not-a-list'},
          TerritorialEstadoSummary.tryFromJson,
        ),
        isNull,
      );
      expect(
        tryParseCatalogItemsEnvelope(
          <String, Object?>{'items': <Object?>[]},
          TerritorialEstadoSummary.tryFromJson,
        ),
        isEmpty,
      );
    });
  });

  group('SectorSearchItem y SectorSearchPage', () {
    test('parsea búsqueda válida sin requerir pcode y descarta ítems corruptos', () {
      final page = SectorSearchPage.tryFromJson({
        'items': [
          {
            'id': 42,
            'nivel': 'sector',
            'nombre': 'Altamira',
            'tipo_lugar': 'suburb',
            'es_poligono': true,
            'centroide': {'lat': 10.498, 'lng': -66.851},
            'h3_index': '8861892801fffff',
            'parroquia_id': 1501,
            'parroquia_nombre': 'Chacao',
            'municipio_id': 15,
            'municipio_nombre': 'Chacao',
            'estado_id': 15,
            'estado_nombre': 'Miranda',
            'estado': 'sin_luz_confirmado',
            'conteos': {
              'sin_luz_confirmado': 3,
              'sin_luz_probable': 0,
              'con_luz': 1,
              'celdas_con_datos': 4,
            },
            'porcentaje_afectacion': 75.0,
          },
          {
            'id': 15,
            'nivel': 'estado',
            'nombre': 'Miranda',
            // Incluso si centroide viene fuera de WGS84, se preserva para RF-06.3
            'centroide': {'lat': 95.0, 'lng': -66.85},
            'h3_index': '8861892803fffff',
            'estado': 'con_luz',
            'conteos': {
              'sin_luz_confirmado': 0,
              'sin_luz_probable': 0,
              'con_luz': 10,
              'celdas_con_datos': 10,
            },
            'porcentaje_afectacion': 0.0,
          },
          // Malformado: nivel desconocido
          {
            'id': 99,
            'nivel': 'pais',
            'nombre': 'Venezuela',
            'centroide': {'lat': 8.0, 'lng': -66.0},
            'h3_index': '8861892803fffff',
            'estado': 'sin_datos',
            'conteos': {
              'sin_luz_confirmado': 0,
              'sin_luz_probable': 0,
              'con_luz': 0,
              'celdas_con_datos': 0,
            },
            'porcentaje_afectacion': 0.0,
          },
        ],
        'page': 1,
        'limit': 20,
        'total': 3,
      });

      expect(page, isNotNull);
      expect(page!.page, 1);
      expect(page.limit, 20);
      expect(page.total, 3);
      expect(page.items, hasLength(2));

      final sector = page.items[0];
      expect(sector.nivel, SearchResultLevel.sector);
      expect(sector.tipoLugar, 'suburb');
      expect(sector.esPoligono, isTrue);
      expect(sector.deduplicationKey, 'sector:42');
      expect(
        formatSearchItemSubtitle(sector),
        'Chacao · Chacao · Miranda',
      );

      final estado = page.items[1];
      expect(estado.nivel, SearchResultLevel.estado);
      expect(estado.centroide.isValidWgs84, isFalse);
      expect(formatSearchItemSubtitle(estado), isNull);
    });

    test('rechaza envoltorios raíz de búsqueda inválidos', () {
      final baseItems = <Object?>[];
      expect(SectorSearchPage.tryFromJson('invalid'), isNull);
      expect(
        SectorSearchPage.tryFromJson({'page': 1, 'limit': 20, 'total': 0}),
        isNull,
      );
      expect(
        SectorSearchPage.tryFromJson({
          'items': baseItems,
          'page': 0,
          'limit': 20,
          'total': 0,
        }),
        isNull,
      );
      expect(
        SectorSearchPage.tryFromJson({
          'items': baseItems,
          'page': 1,
          'limit': 51,
          'total': 0,
        }),
        isNull,
      );
      expect(
        SectorSearchPage.tryFromJson({
          'items': baseItems,
          'page': 1,
          'limit': 20,
          'total': -1,
        }),
        isNull,
      );
      expect(
        SectorSearchPage.tryFromJson({
          'items': baseItems,
          'page': '1',
          'limit': 20,
          'total': 0,
        }),
        isNull,
      );

      final validEmpty = SectorSearchPage.tryFromJson({
        'items': baseItems,
        'page': 1,
        'limit': 20,
        'total': 0,
      });
      expect(validEmpty, isNotNull);
      expect(validEmpty!.isEmpty, isTrue);
    });
  });

  group('RecentSearchEntry (RF-05.3, RF-05.4)', () {
    test('serializa y deserializa recent_query sin GPS ni device_id', () {
      final entry = RecentQueryEntry(
        query: 'Chacaíto',
        usedAt: DateTime.utc(2026, 12, 20, 3, 0),
      );
      final json = entry.toJson();

      expect(json['type'], 'recent_query');
      expect(json.containsKey('device_id'), isFalse);
      expect(json.containsKey('lat'), isFalse);
      expect(json.containsKey('lng'), isFalse);
      expect(entry.deduplicationKey, 'query:chacaíto');

      final restored = RecentSearchEntry.tryFromJson(json);
      expect(restored, entry);
    });

    test('serializa y deserializa recent_territory con centroide público agregado', () {
      final entry = RecentTerritoryEntry(
        nivel: SearchResultLevel.sector,
        id: 42,
        nombre: 'Altamira',
        tipoLugar: 'suburb',
        parroquiaId: 1501,
        parroquiaNombre: 'Chacao',
        municipioId: 15,
        municipioNombre: 'Chacao',
        estadoId: 15,
        estadoNombre: 'Miranda',
        centroide: const GeoPoint(lat: 10.498, lng: -66.851),
        usedAt: DateTime.utc(2026, 12, 20, 3, 5),
      );
      final json = entry.toJson();

      expect(json['type'], 'recent_territory');
      expect(json.containsKey('device_id'), isFalse);
      expect(entry.deduplicationKey, 'territory:sector:42');

      final restored = RecentSearchEntry.tryFromJson(json);
      expect(restored, entry);
    });

    test('rechaza entradas recientes corruptas o con claves privadas prohibidas', () {
      expect(
        RecentSearchEntry.tryFromJson({
          'type': 'recent_query',
          'query': 'a',
          'used_at': '2026-12-20T03:00:00Z',
        }),
        isNull,
      );
      expect(
        RecentSearchEntry.tryFromJson({
          'type': 'recent_query',
          'query': 'Altamira',
          'used_at': '2026-12-20T03:00:00Z',
          'device_id': 'secret-device-123456',
        }),
        isNull,
      );
      expect(
        RecentSearchEntry.tryFromJson({
          'type': 'recent_territory',
          'nivel': 'sector',
          'id': 42,
          'nombre': 'Altamira',
          'used_at': '2026-12-20T03:00:00Z',
          'device_id': 'secret-device-123456',
        }),
        isNull,
      );
      expect(
        RecentSearchEntry.tryFromJson({
          'type': 'recent_territory',
          'nivel': 'sector',
          'id': 42,
          'nombre': 'Altamira',
          'centroide': 'bad-centroide',
          'used_at': '2026-12-20T03:00:00Z',
        }),
        isNull,
      );
      expect(
        RecentSearchEntry.tryFromJson({
          'type': 'unknown_type',
          'used_at': '2026-12-20T03:00:00Z',
        }),
        isNull,
      );
    });
  });

  group('SectorErrorMessages (RF-08.1)', () {
    test('provee mensajes cerrados y seguros en español para todos los códigos', () {
      final messages = <String>[
        SectorErrorMessages.forStatusCode(400),
        SectorErrorMessages.forStatusCode(404),
        SectorErrorMessages.forStatusCode(408),
        SectorErrorMessages.forStatusCode(429),
        SectorErrorMessages.forStatusCode(403),
        SectorErrorMessages.forStatusCode(503),
        SectorErrorMessages.timeout,
        SectorErrorMessages.network,
        SectorErrorMessages.invalidPayload,
        SectorErrorMessages.emptySearchResults,
        SectorErrorMessages.emptyParroquiaSectors,
        SectorErrorMessages.invalidCentroid,
        SectorErrorMessages.queryTruncatedNotice,
      ];

      expect(SectorErrorMessages.forStatusCode(400), SectorErrorMessages.badRequest);
      expect(SectorErrorMessages.forStatusCode(404), SectorErrorMessages.notFound);
      expect(
        SectorErrorMessages.forStatusCode(408),
        SectorErrorMessages.requestTimeout,
      );
      expect(SectorErrorMessages.forStatusCode(429), SectorErrorMessages.rateLimited);
      expect(SectorErrorMessages.forStatusCode(401), SectorErrorMessages.clientError);
      expect(SectorErrorMessages.forStatusCode(500), SectorErrorMessages.serverError);

      for (final msg in messages) {
        expect(msg.trim(), isNotEmpty);
        expect(msg.toLowerCase(), isNot(contains('exception')));
        expect(msg.toLowerCase(), isNot(contains('stacktrace')));
      }
    });
  });
}
