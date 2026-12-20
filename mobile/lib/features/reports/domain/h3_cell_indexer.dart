import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_validation.dart';
import 'package:h3_flutter_plus/h3_flutter_plus.dart';

/// Contrato de indexación local `(lat, lng) -> h3_index` resolución 8.
///
/// Abstrae el binding nativo FFI de `h3_flutter_plus` para ejecutar la
/// conversión exclusivamente en memoria al encolar reportes GPS o de pin manual
/// sin persistir jamás coordenadas exactas en disco (RF-07.3).
abstract interface class H3CellIndexer {
  /// Convierte [point] al índice hexagonal H3 de resolución 8 en minúsculas.
  ///
  /// Retorna `null` si [point] no es WGS84 válido/finito o si ocurre un fallo
  /// al indexar.
  Future<String?> latLngToRes8Index(GeoPoint point);
}

/// Implementación productiva sobre `h3_flutter_plus` (`latLngToCell` res 8).
///
/// Acepta un [h3Loader] inyectable para pruebas unitarias puras en Windows sin
/// requerir librería nativa `.dll`.
class H3FlutterCellIndexer implements H3CellIndexer {
  H3FlutterCellIndexer({this._h3Loader});

  /// Resolución H3 oficial para indexación local de reportes (sector).
  static const int reportResolution = 8;

  final H3 Function()? _h3Loader;
  H3? _cachedH3;

  @override
  Future<String?> latLngToRes8Index(GeoPoint point) async {
    if (!point.isValidWgs84) {
      return null;
    }

    try {
      final h3 =
          _cachedH3 ??=
              (_h3Loader != null
                  ? _h3Loader()
                  : const H3Factory().load());
      final cellIndex = h3.latLngToCell(
        LatLng(lat: point.lat, lng: point.lng),
        reportResolution,
      );
      if (cellIndex <= BigInt.zero) {
        return null;
      }
      final hex = cellIndex.toRadixString(16).toLowerCase();
      if (!isValidH3Res8Index(hex)) {
        return null;
      }
      return hex;
    } on Object {
      return null;
    }
  }
}
