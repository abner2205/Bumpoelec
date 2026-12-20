import 'dart:convert';

import 'package:bumpoelec_mobile/core/device/device_id_service.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/map/domain/venezuela_geo_validator.dart';
import 'package:bumpoelec_mobile/features/reports/domain/h3_cell_indexer.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_validation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:h3_flutter_plus/h3_flutter_plus.dart';

class _FakeH3 implements H3 {
  _FakeH3({this.nextResult});

  BigInt? nextResult;
  bool throwError = false;
  int callCount = 0;
  LatLng? lastLatLng;
  int? lastRes;

  @override
  BigInt latLngToCell(LatLng latLng, int res) {
    callCount++;
    lastLatLng = latLng;
    lastRes = res;
    if (throwError) {
      throw StateError('Fallo simulado de H3');
    }
    return nextResult ?? BigInt.zero;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CountingVenezuelaValidator extends VenezuelaGeoValidator {
  _CountingVenezuelaValidator({
    required super.stateBoundaries,
    super.coastMarginKm = 15.0,
  });

  int checkCalls = 0;

  @override
  VenezuelaCheckResult check(GeoPoint point) {
    checkCalls++;
    return super.check(point);
  }
}

AdminBoundaryFeature _caracasBoxBoundary() {
  final ring = <GeoPoint>[
    const GeoPoint(lat: 10.30, lng: -67.10),
    const GeoPoint(lat: 10.30, lng: -66.70),
    const GeoPoint(lat: 10.60, lng: -66.70),
    const GeoPoint(lat: 10.60, lng: -67.10),
    const GeoPoint(lat: 10.30, lng: -67.10),
  ];
  return AdminBoundaryFeature(
    pcode: 'VE01',
    nombre: 'Distrito Capital',
    polygons: [
      [ring],
    ],
    bounds: const GeoBounds(
      minLng: -67.10,
      minLat: 10.30,
      maxLng: -66.70,
      maxLat: 10.60,
    ),
  );
}

void main() {
  const validDeviceId = 'AbCdEfGhIjKlMnOpQrStUvWxYz012345';
  const validH3Res8 = '885c488b5bfffff';
  const validH3Res7 = '875c488b5ffffff';
  const insideCaracas = GeoPoint(lat: 10.491, lng: -66.879);
  final fixedNowUtc = DateTime.utc(2026, 12, 19, 14, 30, 0); // 10:30 VET

  late _CountingVenezuelaValidator validator;

  setUp(() {
    validator = _CountingVenezuelaValidator(
      stateBoundaries: [_caracasBoxBoundary()],
      coastMarginKm: 15.0,
    );
  });

  group('Modelos de dominio y privacidad', () {
    test('QueuedReportStatus define los 5 estados exactos en español', () {
      expect(QueuedReportStatus.values.length, 5);
      expect(QueuedReportStatus.waiting.label, 'en espera');
      expect(QueuedReportStatus.sending.label, 'enviando');
      expect(
        QueuedReportStatus.waitingRetry.label,
        'esperando reintento (error temporal)',
      );
      expect(QueuedReportStatus.pausedByAttempts.label, 'pausado por intentos');
      expect(
        QueuedReportStatus.pausedByRateLimit.label,
        'pausado por límite de solicitudes',
      );
    });

    test('ReportLocationSpec.toString() nunca imprime lat ni lng', () {
      const gpsSpec = ReportLocationSpec.gps(
        GeoPoint(lat: 10.491234, lng: -66.879567),
      );
      const pinSpec = ReportLocationSpec.manualPin(
        GeoPoint(lat: 10.481111, lng: -66.892222),
      );

      expect(gpsSpec.origin, ReportOrigin.gps);
      expect(pinSpec.origin, ReportOrigin.manual);

      final gpsText = gpsSpec.toString();
      final pinText = pinSpec.toString();
      expect(gpsText, isNot(contains('10.491234')));
      expect(gpsText, isNot(contains('-66.879567')));
      expect(gpsText, contains('[REDACTED]'));
      expect(pinText, isNot(contains('10.481111')));
      expect(pinText, isNot(contains('-66.892222')));
      expect(pinText, contains('[REDACTED]'));

      const draft = OutageFormDraft(
        kind: ReportKind.caida,
        location: gpsSpec,
        estimatedHoursText: '2,5',
      );
      expect(draft.toString(), isNot(contains('10.491234')));
      expect(draft.toString(), isNot(contains('-66.879567')));
    });

    test('QueuedReportItem no expone campos de coordenadas ni device_id', () {
      final item = QueuedReportItem(
        id: 'q-1',
        kind: ReportKind.caida,
        parroquiaId: 42,
        parroquiaNombre: 'El Recreo',
        horaDeclaradaIso: '2026-12-19T10:00:00-04:00',
        franjaHabitual: FranjaHabitual.noche,
        tiempoEstimadoHoras: 2.5,
        savedAt: fixedNowUtc,
        cooldownKey: 'parroquia:42',
      );

      expect(item.readableLocationLabel, 'El Recreo');
      expect(item.isOutage, isTrue);
      expect(item.status, QueuedReportStatus.waiting);
      expect(item.toString(), isNot(contains('device_id')));

      final h3Item = QueuedReportItem(
        id: 'q-2',
        kind: ReportKind.restablecimiento,
        h3Index: validH3Res8,
        savedAt: fixedNowUtc,
        cooldownKey: 'h3:$validH3Res8',
      );
      expect(h3Item.readableLocationLabel, 'Celda $validH3Res8');
      expect(h3Item.isOutage, isFalse);

      final parroquiaIdOnly = QueuedReportItem(
        id: 'q-3',
        kind: ReportKind.caida,
        parroquiaId: 77,
        savedAt: fixedNowUtc,
        cooldownKey: 'parroquia:77',
      );
      expect(parroquiaIdOnly.readableLocationLabel, 'Parroquia #77');
    });

    test('CooldownEntry conserva procedencia pending o server', () {
      final pending = CooldownEntry(
        key: 'h3:$validH3Res8',
        kind: ReportKind.caida,
        cooldownUntil: fixedNowUtc.add(const Duration(minutes: 30)),
        source: CooldownSource.pending,
      );
      final server = pending.copyWith(source: CooldownSource.server);
      expect(pending.source, CooldownSource.pending);
      expect(server.source, CooldownSource.server);
      expect(CooldownSource.tryParse('server'), CooldownSource.server);
      expect(CooldownSource.tryParse('pending'), CooldownSource.pending);
      expect(CooldownSource.tryParse('otro'), isNull);
    });

    test('ReportErrorMessages incluye texto exacto solo_historico y oculta detalles crudos', () {
      expect(
        ReportErrorMessages.soloHistoricoMessage,
        'Registrado como antecedente histórico; la zona continúa con luz.',
      );
      final historic = ReportSubmissionHistoricOutage(
        h3Index: validH3Res8,
        h3Res7: validH3Res7,
        estado: CellStatus.conLuz,
        ultimaActualizacion: fixedNowUtc,
      );
      expect(
        historic.message,
        'Registrado como antecedente histórico; la zona continúa con luz.',
      );
    });

    test('ReportSubmissionResult subtypes y mensajes por error.code', () {
      final historic = ReportSubmissionHistoricOutage(
        h3Index: validH3Res8,
        h3Res7: validH3Res7,
        estado: CellStatus.conLuz,
        ultimaActualizacion: fixedNowUtc,
      );
      expect(
        historic.message,
        'Registrado como antecedente histórico; la zona continúa con luz.',
      );

      const memoryWarning = ReportSubmissionPersistenceWarning();
      expect(memoryWarning.persistenceWarning, isTrue);

      const h3Error = ReportSubmissionH3ConversionFailed();
      expect(h3Error.message, contains('Reportar en esta zona'));

      const uncertain = ReportSubmissionUncertainSuccess();
      expect(uncertain.message, contains('No pudimos confirmar'));

      expect(
        ReportErrorMessages.forApiErrorCode('OUTSIDE_VENEZUELA'),
        ReportErrorMessages.outsideVenezuelaMessage,
      );
      expect(
        ReportErrorMessages.forApiErrorCode('INVALID_LOCATION_COMBINATION'),
        ReportErrorMessages.invalidLocationCombinationMessage,
      );
      expect(
        ReportErrorMessages.forApiErrorCode('NOT_FOUND'),
        ReportErrorMessages.notFoundMessage,
      );
      expect(
        ReportErrorMessages.forApiErrorCode('UNKNOWN_INTERNAL_CODE'),
        ReportErrorMessages.genericClientErrorMessage,
      );
      expect(
        ReportErrorMessages.formatCooldownActive(-12),
        isNot(contains('-12')),
      );
      expect(
        ReportErrorMessages.formatRateLimited(90),
        contains('2 min'),
      );
      expect(
        ReportErrorMessages.forHttpStatus(408),
        ReportErrorMessages.requestTimeoutMessage,
      );
      expect(
        ReportErrorMessages.forHttpStatus(413),
        ReportErrorMessages.payloadTooLargeMessage,
      );
      expect(
        ReportErrorMessages.forHttpStatus(415),
        ReportErrorMessages.unsupportedRequestMessage,
      );
      expect(
        ReportErrorMessages.forHttpStatus(403),
        ReportErrorMessages.forbiddenMessage,
      );
    });
  });

  group('Exclusividad estricta gps vs manual (RF-05.1)', () {
    test('gps envía únicamente lat y lng y omite referencias manuales', () {
      final result = validateAndBuildReportPayload(
        draft: const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.gps(insideCaracas),
          useCurrentTime: true,
        ),
        deviceId: validDeviceId,
        nowUtc: fixedNowUtc,
        geoValidator: validator,
      );

      expect(result.isValid, isTrue);
      final payload = result.payload!;
      expect(payload['origen'], 'gps');
      expect(payload['lat'], insideCaracas.lat);
      expect(payload['lng'], insideCaracas.lng);
      expect(payload.containsKey('h3_index'), isFalse);
      expect(payload.containsKey('sector_id'), isFalse);
      expect(payload.containsKey('parroquia_id'), isFalse);
      expect(payload.containsKey('hora_declarada'), isFalse);
    });

    test('manualPin envía origen manual y únicamente lat/lng', () {
      final result = validateAndBuildReportPayload(
        draft: const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.manualPin(insideCaracas),
        ),
        deviceId: validDeviceId,
        nowUtc: fixedNowUtc,
        geoValidator: validator,
      );

      expect(result.isValid, isTrue);
      final payload = result.payload!;
      expect(payload['origen'], 'manual');
      expect(payload['lat'], insideCaracas.lat);
      expect(payload['lng'], insideCaracas.lng);
      expect(payload.containsKey('h3_index'), isFalse);
      expect(payload.containsKey('sector_id'), isFalse);
      expect(payload.containsKey('parroquia_id'), isFalse);
    });

    test('h3Res8 envía únicamente h3_index en minúsculas y rechaza res7', () {
      final upperH3 = validH3Res8.toUpperCase();
      final ok = validateAndBuildReportPayload(
        draft: OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(upperH3),
        ),
        deviceId: validDeviceId,
        nowUtc: fixedNowUtc,
        geoValidator: validator,
      );
      expect(ok.isValid, isTrue);
      expect(ok.payload!['origen'], 'manual');
      expect(ok.payload!['h3_index'], validH3Res8);
      expect(ok.payload!.containsKey('lat'), isFalse);
      expect(ok.payload!.containsKey('lng'), isFalse);
      expect(ok.payload!.containsKey('parroquia_id'), isFalse);
      expect(ok.payload!.containsKey('sector_id'), isFalse);

      final res7 = validateAndBuildReportPayload(
        draft: const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(validH3Res7),
        ),
        deviceId: validDeviceId,
        nowUtc: fixedNowUtc,
        geoValidator: validator,
      );
      expect(res7.isValid, isFalse);
      expect(res7.fieldErrors.containsKey(ReportField.location), isTrue);
    });

    test('parroquia envía únicamente parroquia_id > 0 y rechaza <= 0', () {
      final ok = validateAndBuildReportPayload(
        draft: const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.parroquia(
            parroquiaId: 15,
            parroquiaNombre: 'Chacao',
          ),
        ),
        deviceId: validDeviceId,
        nowUtc: fixedNowUtc,
        geoValidator: validator,
      );
      expect(ok.isValid, isTrue);
      expect(ok.payload!['origen'], 'manual');
      expect(ok.payload!['parroquia_id'], 15);
      expect(ok.payload!.containsKey('lat'), isFalse);
      expect(ok.payload!.containsKey('lng'), isFalse);
      expect(ok.payload!.containsKey('h3_index'), isFalse);
      expect(ok.payload!.containsKey('sector_id'), isFalse);

      final bad = validateAndBuildReportPayload(
        draft: const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.parroquia(parroquiaId: 0),
        ),
        deviceId: validDeviceId,
        nowUtc: fixedNowUtc,
        geoValidator: validator,
      );
      expect(bad.isValid, isFalse);
      expect(bad.fieldErrors.containsKey(ReportField.location), isTrue);
    });

    test('restablecimiento omite hora_declarada, franja y tiempo estimado', () {
      final result = validateAndBuildReportPayload(
        draft: const OutageFormDraft(
          kind: ReportKind.restablecimiento,
          location: ReportLocationSpec.h3Res8(validH3Res8),
          useCurrentTime: false,
          selectedHourVet: VetTimeOfDay(hour: 8, minute: 0),
          franjaHabitual: FranjaHabitual.noche,
          estimatedHoursText: '2,5',
        ),
        deviceId: validDeviceId,
        nowUtc: fixedNowUtc,
        geoValidator: validator,
        forceDeclareCurrentTime: true,
      );

      expect(result.isValid, isTrue);
      expect(result.payload!.containsKey('hora_declarada'), isFalse);
      expect(result.payload!.containsKey('franja_habitual'), isFalse);
      expect(result.payload!.containsKey('tiempo_estimado_horas'), isFalse);
    });

    test('buildPayloadFromQueuedItem exige exactamente una referencia agregada', () {
      final both = QueuedReportItem(
        id: 'bad',
        kind: ReportKind.caida,
        h3Index: validH3Res8,
        parroquiaId: 10,
        savedAt: fixedNowUtc,
        cooldownKey: 'h3:$validH3Res8',
      );
      expect(
        buildPayloadFromQueuedItem(item: both, deviceId: validDeviceId).isValid,
        isFalse,
      );

      final ok = QueuedReportItem(
        id: 'ok',
        kind: ReportKind.caida,
        parroquiaId: 10,
        parroquiaNombre: 'San José',
        horaDeclaradaIso: '2026-12-19T10:00:00-04:00',
        franjaHabitual: FranjaHabitual.tarde,
        tiempoEstimadoHoras: 1.5,
        savedAt: fixedNowUtc,
        cooldownKey: 'parroquia:10',
      );
      final built = buildPayloadFromQueuedItem(
        item: ok,
        deviceId: validDeviceId,
      );
      expect(built.isValid, isTrue);
      expect(built.payload!['origen'], 'manual');
      expect(built.payload!['parroquia_id'], 10);
      expect(built.payload!['hora_declarada'], '2026-12-19T10:00:00-04:00');
      expect(built.payload!['franja_habitual'], 'tarde');
      expect(built.payload!['tiempo_estimado_horas'], 1.5);
    });
  });

  group('Finitud y rango WGS84 previo a Venezuela 15 km (RF-03.4, RF-05.3)', () {
    test('NaN, infinito y fuera de WGS84 se rechazan sin invocar VenezuelaGeoValidator', () {
      final badPoints = <GeoPoint>[
        const GeoPoint(lat: double.nan, lng: -66.9),
        const GeoPoint(lat: 10.5, lng: double.infinity),
        const GeoPoint(lat: 90.1, lng: -66.9),
        const GeoPoint(lat: 10.5, lng: -180.1),
      ];

      for (final point in badPoints) {
        final result = validateAndBuildReportPayload(
          draft: OutageFormDraft(
            kind: ReportKind.caida,
            location: ReportLocationSpec.gps(point),
          ),
          deviceId: validDeviceId,
          nowUtc: fixedNowUtc,
          geoValidator: validator,
        );
        expect(result.isValid, isFalse);
        expect(
          result.fieldErrors[ReportField.location],
          ReportErrorMessages.invalidCoordinatesMessage,
        );
      }

      expect(validator.checkCalls, 0);
    });

    test('margen costero de 15 km acepta punto cercano y rechaza punto lejano', () {
      // ~11.1 km al norte del borde lat 10.60
      const within15Km = GeoPoint(lat: 10.70, lng: -66.90);
      // ~22.2 km al norte del borde lat 10.60
      const beyond15Km = GeoPoint(lat: 10.80, lng: -66.90);

      expect(validateVenezuelaPoint(within15Km, validator), isNull);
      expect(
        validateVenezuelaPoint(beyond15Km, validator),
        ReportErrorMessages.outsideVenezuelaMessage,
      );
      expect(validator.checkCalls, 2);
    });

    test('límites locales ausentes retornan mensaje de no disponibilidad', () {
      final emptyValidator = VenezuelaGeoValidator(stateBoundaries: const []);
      expect(
        validateVenezuelaPoint(insideCaracas, emptyValidator),
        ReportErrorMessages.unavailableBoundariesMessage,
      );
    });
  });

  group('Hora específica VET, cruce de medianoche y bordes temporales (RF-04.2, RF-05.2)', () {
    test('a las 01:30 VET, elegir 23:00 resuelve al día anterior en -04:00', () {
      // 2026-12-19 01:30 VET == 2026-12-19 05:30 UTC
      final nowUtc = DateTime.utc(2026, 12, 19, 5, 30, 0);
      final result = validateAndBuildReportPayload(
        draft: const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(validH3Res8),
          useCurrentTime: false,
          selectedHourVet: VetTimeOfDay(hour: 23, minute: 0),
        ),
        deviceId: validDeviceId,
        nowUtc: nowUtc,
        geoValidator: validator,
      );

      expect(result.isValid, isTrue);
      expect(
        result.payload!['hora_declarada'],
        '2026-12-18T23:00:00-04:00',
      );
      expect(hasExplicitIso8601Timezone(result.resolvedHoraDeclaradaIso!), isTrue);
    });

    test('a las 00:00 VET, elegir 23:59 resuelve al día anterior', () {
      final nowUtc = DateTime.utc(2026, 12, 19, 4, 0, 0); // 00:00 VET
      final resolved = resolveSpecificVetHourToUtc(
        const VetTimeOfDay(hour: 23, minute: 59),
        nowUtc,
      );
      expect(formatIso8601Vet(resolved), '2026-12-18T23:59:00-04:00');
      expect(validateDeclaredTimestamp(resolved, nowUtc), isNull);
    });

    test('bordes exactos de antigüedad < 12 h y adelanto <= 5 min', () {
      final nowUtc = DateTime.utc(2026, 12, 19, 14, 0, 0); // 10:00 VET

      expect(
        validateDeclaredTimestamp(
          nowUtc.subtract(const Duration(hours: 11, minutes: 59, seconds: 59)),
          nowUtc,
        ),
        isNull,
      );
      expect(
        validateDeclaredTimestamp(
          nowUtc.subtract(const Duration(hours: 12)),
          nowUtc,
        ),
        ReportErrorMessages.hourTooOldMessage,
      );
      expect(
        validateDeclaredTimestamp(
          nowUtc.add(const Duration(minutes: 5)),
          nowUtc,
        ),
        isNull,
      );
      expect(
        validateDeclaredTimestamp(
          nowUtc.add(const Duration(minutes: 5, seconds: 1)),
          nowUtc,
        ),
        ReportErrorMessages.hourTooFarInFutureMessage,
      );

      // Selector HH:MM con adelanto de 6 minutos a las 10:00 VET -> error adelanto
      final sixMinAhead = validateAndBuildReportPayload(
        draft: const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(validH3Res8),
          useCurrentTime: false,
          selectedHourVet: VetTimeOfDay(hour: 10, minute: 6),
        ),
        deviceId: validDeviceId,
        nowUtc: nowUtc,
        geoValidator: validator,
      );
      expect(sixMinAhead.isValid, isFalse);
      expect(
        sixMinAhead.fieldErrors[ReportField.horaDeclarada],
        ReportErrorMessages.hourTooFarInFutureMessage,
      );
    });

    test('forceDeclareCurrentTime fija hora_declarada en VET ISO-8601', () {
      final result = validateAndBuildReportPayload(
        draft: const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(validH3Res8),
          useCurrentTime: true,
        ),
        deviceId: validDeviceId,
        nowUtc: fixedNowUtc,
        geoValidator: validator,
        forceDeclareCurrentTime: true,
      );

      expect(result.isValid, isTrue);
      expect(result.payload!['hora_declarada'], '2026-12-19T10:30:00-04:00');
      expect(formatIso8601Utc(fixedNowUtc), '2026-12-19T14:30:00Z');
    });
  });

  group('tiempo_estimado_horas, franja_habitual y device_id (RF-04.2, RF-05.3)', () {
    test('parseEstimatedHoursText acepta coma/punto en [1, 24] pasos 0,5 h', () {
      expect(parseEstimatedHoursText('').isValid, isTrue);
      expect(parseEstimatedHoursText('').value, isNull);
      expect(parseEstimatedHoursText('   ').value, isNull);
      expect(parseEstimatedHoursText('1').value, 1.0);
      expect(parseEstimatedHoursText('1,5').value, 1.5);
      expect(parseEstimatedHoursText('2.5').value, 2.5);
      expect(parseEstimatedHoursText('2,50').value, 2.5);
      expect(parseEstimatedHoursText('24').value, 24.0);

      for (final invalid in [
        '0.5',
        '2.3',
        '1,25',
        '24.5',
        'NaN',
        'Infinity',
        '-1',
        '1,2.3',
        'abc',
        '2.50000000001',
      ]) {
        final parsed = parseEstimatedHoursText(invalid);
        expect(parsed.isValid, isFalse, reason: 'Debió rechazar "$invalid"');
      }

      // Serialización JSON siempre con punto decimal invariante.
      final built = validateAndBuildReportPayload(
        draft: const OutageFormDraft(
          kind: ReportKind.caida,
          location: ReportLocationSpec.h3Res8(validH3Res8),
          estimatedHoursText: '2,5',
          franjaHabitual: FranjaHabitual.manana,
        ),
        deviceId: validDeviceId,
        nowUtc: fixedNowUtc,
        geoValidator: validator,
      );
      expect(built.isValid, isTrue);
      final encoded = jsonEncode(built.payload);
      expect(encoded, contains('"tiempo_estimado_horas":2.5'));
      expect(encoded, contains('"franja_habitual":"manana"'));
    });

    test('parseCanonicalFranja acepta solo tokens canónicos ASCII', () {
      expect(parseCanonicalFranja('manana'), FranjaHabitual.manana);
      expect(parseCanonicalFranja('tarde'), FranjaHabitual.tarde);
      expect(parseCanonicalFranja('noche'), FranjaHabitual.noche);
      expect(parseCanonicalFranja('irregular'), FranjaHabitual.irregular);
      expect(parseCanonicalFranja('mañana'), isNull);
      expect(parseCanonicalFranja('madrugada'), isNull);
    });

    test('device_id reutiliza DeviceIdService.isValidDeviceId', () {
      expect(DeviceIdService.isValidDeviceId(validDeviceId), isTrue);

      for (final invalid in ['short', 'has space 12345678', 'áéíóú12345678901']) {
        final result = validateAndBuildReportPayload(
          draft: const OutageFormDraft(
            kind: ReportKind.caida,
            location: ReportLocationSpec.h3Res8(validH3Res8),
          ),
          deviceId: invalid,
          nowUtc: fixedNowUtc,
          geoValidator: validator,
        );
        expect(result.isValid, isFalse);
        expect(result.fieldErrors.containsKey(ReportField.deviceId), isTrue);
      }
    });
  });

  group('H3FlutterCellIndexer con fake (RF-07.3)', () {
    test('convierte BigInt res 8 a hex lowercase y cachea loader', () async {
      var loaderCalls = 0;
      final fake = _FakeH3(nextResult: BigInt.parse(validH3Res8, radix: 16));
      final indexer = H3FlutterCellIndexer(
        h3Loader: () {
          loaderCalls++;
          return fake;
        },
      );

      final first = await indexer.latLngToRes8Index(insideCaracas);
      final second = await indexer.latLngToRes8Index(insideCaracas);

      expect(first, validH3Res8);
      expect(second, validH3Res8);
      expect(loaderCalls, 1);
      expect(fake.lastRes, 8);
      expect(fake.lastLatLng?.lat, insideCaracas.lat);
      expect(fake.lastLatLng?.lng, insideCaracas.lng);
    });

    test('retorna null ante coordenadas inválidas, cero, res != 8 o excepción', () async {
      final fake = _FakeH3(nextResult: BigInt.parse(validH3Res8, radix: 16));
      final indexer = H3FlutterCellIndexer(h3Loader: () => fake);

      // Inválida WGS84: ni siquiera llama a H3
      expect(
        await indexer.latLngToRes8Index(
          const GeoPoint(lat: double.nan, lng: -66.9),
        ),
        isNull,
      );
      expect(
        await indexer.latLngToRes8Index(
          const GeoPoint(lat: 95, lng: -66.9),
        ),
        isNull,
      );
      expect(fake.callCount, 0);

      // Índice cero
      fake.nextResult = BigInt.zero;
      expect(await indexer.latLngToRes8Index(insideCaracas), isNull);

      // Resolución incorrecta (Res 7)
      fake.nextResult = BigInt.parse(validH3Res7, radix: 16);
      expect(await indexer.latLngToRes8Index(insideCaracas), isNull);

      // Excepción nativa
      fake.throwError = true;
      expect(await indexer.latLngToRes8Index(insideCaracas), isNull);
    });
  });
}
