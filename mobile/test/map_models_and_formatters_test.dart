import 'package:bumpoelec_mobile/features/map/domain/map_formatters.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Enums y parseo de MapStatePayload (openapi.yaml)', () {
    test('parsea MapStateResponse válido de h3_res8 filtrando sin_datos e ítems corruptos', () {
      final payload = MapStatePayload.tryFromJson({
        'level': 'h3_res8',
        'generado_at': '2026-12-19T12:00:00Z',
        'items': [
          {
            'id': '8861892801fffff',
            'h3_res7': '876189280ffffff',
            'parroquia_id': 101,
            'municipio_id': 20,
            'estado_id': 1,
            'estado': 'sin_luz_confirmado',
            'ultima_actualizacion': '2026-12-19T11:30:00Z',
            'expiracion_ttl': '2026-12-19T23:30:00Z',
            'reportes_episodio_count': 4,
            'franja_habitual_predominante': 'noche',
            'tiempo_estimado_mediana': 3.54,
            'tiempo_estimado_muestras': 2,
          },
          {
            'id': '8861892803fffff',
            'h3_res7': '876189280ffffff',
            'parroquia_id': 101,
            'municipio_id': 20,
            'estado_id': 1,
            'estado': 'con_luz',
            'origen_resolucion': 'ttl_automatico',
            'ultima_actualizacion': '2026-12-19T11:45:00Z',
            'reportes_episodio_count': 0,
            'tiempo_estimado_muestras': 0,
          },
          // Ítem defensivamente filtrado porque H3 no debe mostrar sin_datos
          {
            'id': '8861892805fffff',
            'h3_res7': '876189280ffffff',
            'parroquia_id': 101,
            'municipio_id': 20,
            'estado_id': 1,
            'estado': 'sin_datos',
            'ultima_actualizacion': '2026-12-19T10:00:00Z',
            'reportes_episodio_count': 0,
            'tiempo_estimado_muestras': 0,
          },
          // Ítem corrupto (sin ultima_actualizacion) descartado sin fallar
          {
            'id': '8861892807fffff',
            'h3_res7': '876189280ffffff',
            'parroquia_id': 101,
            'municipio_id': 20,
            'estado_id': 1,
            'estado': 'sin_luz_probable',
            'reportes_episodio_count': 1,
            'tiempo_estimado_muestras': 0,
          },
        ],
      });

      expect(payload, isNotNull);
      expect(payload!.level, MapLevel.h3Res8);
      expect(payload.h3Res8Items.length, 2);

      final outage = payload.h3Res8Items[0];
      expect(outage.estado, CellStatus.sinLuzConfirmado);
      expect(outage.franjaHabitualPredominante, FranjaHabitual.noche);
      expect(outage.tiempoEstimadoMediana, closeTo(3.54, 1e-9));
      expect(outage.tiempoEstimadoMuestras, 2);
      expect(outage.origenResolucion, isNull);

      final restored = payload.h3Res8Items[1];
      expect(restored.estado, CellStatus.conLuz);
      expect(restored.origenResolucion, ResolutionOrigin.ttlAutomatico);
      expect(restored.expiracionTtl, isNull);
      expect(restored.franjaHabitualPredominante, isNull);
      expect(restored.tiempoEstimadoMediana, isNull);
    });

    test('acepta items vacío [] limpiamente', () {
      final payload = MapStatePayload.tryFromJson({
        'level': 'h3_res7',
        'generado_at': '2026-12-19T12:00:00Z',
        'items': <Object?>[],
      });

      expect(payload, isNotNull);
      expect(payload!.level, MapLevel.h3Res7);
      expect(payload.isEmpty, isTrue);
      expect(payload.aggregatedItems, isEmpty);
    });

    test('parsea nivel administrativo preservando campos opcionales nulos y numericId', () {
      final payload = MapStatePayload.tryFromJson({
        'level': 'parroquia',
        'generado_at': '2026-12-19T12:00:00Z',
        'items': [
          {
            'id': '140101',
            'pcode': 'VE010101',
            'nombre': 'El Recreo',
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
      });

      expect(payload, isNotNull);
      expect(payload!.level.isAdministrative, isTrue);
      expect(payload.level.isH3, isFalse);
      expect(payload.aggregatedItems.length, 1);

      final item = payload.aggregatedItems.first;
      expect(item.numericId, 140101);
      expect(item.pcode, 'VE010101');
      expect(item.nombre, 'El Recreo');
      expect(item.estado, CellStatus.sinDatos);
      expect(item.ultimaActualizacion, isNull);
    });
  });

  group('Parseo defensivo de InfrastructurePayload', () {
    test('parsea subestaciones y líneas válidas y descarta geometrías malformadas', () {
      final payload = InfrastructurePayload.tryFromJson({
        'items': [
          {
            'id': 1,
            'osm_key': 'node/100',
            'tipo': 'substation',
            'nombre': 'Subestación Boyacá',
            'voltaje': '115000',
            'operador': null,
            'geometry': {
              'type': 'Point',
              'coordinates': [-66.85, 10.50],
            },
          },
          {
            'id': 2,
            'osm_key': 'way/200',
            'tipo': 'line',
            'nombre': '',
            'geometry': {
              'type': 'LineString',
              'coordinates': [
                [-66.90, 10.48],
                [-66.85, 10.50],
              ],
            },
          },
          // Malformada: LineString con 1 solo punto
          {
            'id': 3,
            'osm_key': 'way/300',
            'tipo': 'line',
            'geometry': {
              'type': 'LineString',
              'coordinates': [
                [-66.90, 10.48],
              ],
            },
          },
          // Malformada: coordenadas fuera de WGS84
          {
            'id': 4,
            'osm_key': 'node/400',
            'tipo': 'substation',
            'geometry': {
              'type': 'Point',
              'coordinates': [-200.0, 10.50],
            },
          },
        ],
      });

      expect(payload, isNotNull);
      expect(payload!.items.length, 2);
      expect(payload.items[0].tipo, InfrastructureKind.substation);
      expect(payload.items[0].nombre, 'Subestación Boyacá');
      expect(payload.items[0].voltaje, '115000');
      expect(payload.items[0].operador, isNull);
      expect(payload.items[1].tipo, InfrastructureKind.line);
      expect(payload.items[1].nombre, isNull);
    });
  });

  group('AdminGeometryCollection y MapSelection', () {
    test('parsea GeoJSON local de límites administrativos descartando features inválidas', () {
      final collection = AdminGeometryCollection.tryFromGeoJson(
        MapLevel.estado,
        {
          'type': 'FeatureCollection',
          'features': [
            {
              'type': 'Feature',
              'properties': {'pcode': 'VE01', 'nombre': 'Distrito Capital'},
              'geometry': {
                'type': 'Polygon',
                'coordinates': [
                  [
                    [-67.0, 10.4],
                    [-66.8, 10.4],
                    [-66.8, 10.6],
                    [-67.0, 10.6],
                    [-67.0, 10.4],
                  ],
                ],
              },
            },
            {
              'type': 'Feature',
              'properties': {'pcode': '', 'nombre': 'Sin Pcode'},
              'geometry': {
                'type': 'Polygon',
                'coordinates': [
                  [
                    [-67.0, 10.4],
                    [-66.8, 10.4],
                    [-66.8, 10.6],
                    [-67.0, 10.4],
                  ],
                ],
              },
            },
          ],
        },
      );

      expect(collection, isNotNull);
      expect(collection!.features.length, 1);
      expect(collection.byPcode['VE01']?.nombre, 'Distrito Capital');
    });

    test('permite construir MapSelection con secondaryInfrastructure opcional', () {
      final infra = InfrastructureItem.tryFromJson({
        'id': 1,
        'osm_key': 'node/10',
        'tipo': 'substation',
        'nombre': 'S/E El Marqués',
        'geometry': {
          'type': 'Point',
          'coordinates': [-66.81, 10.49],
        },
      })!;

      final selection = AdminTerritorySelection(
        level: MapLevel.parroquia,
        pcode: 'VE010101',
        nombre: 'El Marqués',
        parroquiaId: 105,
        estado: CellStatus.conLuz,
        conteos: AggregatedCounts.zero,
        porcentajeAfectacion: 0.0,
        secondaryInfrastructure: infra,
      );

      expect(selection.secondaryInfrastructure?.nombre, 'S/E El Marqués');
      expect(selection.parroquiaId, 105);
    });
  });

  group('MapFormatters (RF-09.1, RF-15.3)', () {
    test('formatea expiracion_ttl en VET (UTC-4) con tiempo restante sin negativos', () {
      final nowUtc = DateTime.utc(2026, 12, 19, 20, 15); // 16:15 VET
      final expUtc = DateTime.utc(2026, 12, 19, 22, 30); // 18:30 VET

      final formatted = MapFormatters.formatTtlVet(expUtc, nowUtc);
      expect(formatted, 'Vence hoy 18:30 VET · En 2 h 15 min');

      // Cuando ya expiró o hay desfase de reloj, no muestra negativos
      final expired = MapFormatters.formatTtlVet(
        nowUtc.subtract(const Duration(minutes: 5)),
        nowUtc,
      );
      expect(expired, contains('VET'));
      expect(expired, contains('Próximo a vencer'));
      expect(expired.contains('-'), isFalse);
    });

    test('formatea mediana en horas a 1 decimal y oculta si es nula o muestras <= 0', () {
      expect(MapFormatters.formatEstimatedHours(3.54, 4), '3.5 h (4 muestras)');
      expect(MapFormatters.formatEstimatedHours(2.0, 1), '2.0 h (1 muestra)');
      expect(MapFormatters.formatEstimatedHours(null, 5), isNull);
      expect(MapFormatters.formatEstimatedHours(double.nan, 3), isNull);
      expect(MapFormatters.formatEstimatedHours(double.infinity, 2), isNull);
      expect(MapFormatters.formatEstimatedHours(3.5, 0), isNull);
      expect(MapFormatters.formatEstimatedHours(-1.0, 2), isNull);
    });

    test('traduce franja habitual, origen de resolución, estado y títulos', () {
      expect(MapFormatters.formatFranjaHabitual(FranjaHabitual.manana), 'Mañana');
      expect(MapFormatters.formatFranjaHabitual(FranjaHabitual.tarde), 'Tarde');
      expect(MapFormatters.formatFranjaHabitual(FranjaHabitual.noche), 'Noche');
      expect(
        MapFormatters.formatFranjaHabitual(FranjaHabitual.irregular),
        'Irregular',
      );
      expect(MapFormatters.formatFranjaHabitual(null), isNull);

      expect(
        MapFormatters.formatResolutionOrigin(ResolutionOrigin.comunitario),
        'Confirmado por la comunidad',
      );
      expect(
        MapFormatters.formatResolutionOrigin(ResolutionOrigin.ttlAutomatico),
        'Restablecido automáticamente tras 12 h',
      );
      expect(MapFormatters.formatResolutionOrigin(null), isNull);

      expect(MapFormatters.formatLastUpdated(null), 'Sin reportes registrados');
      expect(
        MapFormatters.formatLastUpdated(
          DateTime.utc(2026, 12, 19, 18, 45),
          nowUtc: DateTime.utc(2026, 12, 19, 20, 0),
        ),
        'Hoy 14:45 VET',
      );

      expect(
        MapFormatters.formatTerritoryTitle(
          level: MapLevel.h3Res7,
          id: '876189280ffffff',
        ),
        'Zona H3 · 876189280ffffff',
      );
      expect(
        MapFormatters.formatTerritoryTitle(
          level: MapLevel.parroquia,
          id: '101',
          nombre: 'Chacao',
          pcode: 'VE150301',
        ),
        'Chacao',
      );
      expect(
        MapFormatters.formatTerritoryTitle(
          level: MapLevel.parroquia,
          id: '101',
          pcode: 'VE150301',
        ),
        'VE150301',
      );

      expect(MapFormatters.formatStatusLabel(CellStatus.conLuz), 'Con luz');
      expect(
        MapFormatters.formatStatusLabel(CellStatus.sinLuzProbable),
        'Sin luz probable',
      );
      expect(
        MapFormatters.formatStatusLabel(CellStatus.sinLuzConfirmado),
        'Sin luz confirmado',
      );
      expect(MapFormatters.formatStatusLabel(CellStatus.sinDatos), 'Sin datos');
    });

    test('formatea antigüedad offline y activa advertencia > 12 h', () {
      const threshold = Duration(hours: 12);

      final fresh = MapFormatters.formatOfflineFreshness(
        const Duration(minutes: 15),
        staleWarningThreshold: threshold,
      );
      expect(fresh.label, 'Sin conexión · Hace 15 min');
      expect(fresh.isStale, isFalse);
      expect(fresh.warningText, isNull);

      final exact12h = MapFormatters.formatOfflineFreshness(
        const Duration(hours: 12),
        staleWarningThreshold: threshold,
      );
      expect(exact12h.label, 'Sin conexión · Hace 12 h');
      expect(exact12h.isStale, isFalse);

      final stale13h = MapFormatters.formatOfflineFreshness(
        const Duration(hours: 13),
        staleWarningThreshold: threshold,
      );
      expect(stale13h.label, 'Sin conexión · Hace 13 h');
      expect(stale13h.isStale, isTrue);
      expect(stale13h.warningText, isNotNull);

      final negativeAge = MapFormatters.formatOfflineFreshness(
        const Duration(minutes: -10),
        staleWarningThreshold: threshold,
      );
      expect(negativeAge.label, 'Sin conexión · Hace menos de 1 min');
      expect(negativeAge.isStale, isFalse);
    });
  });
}
