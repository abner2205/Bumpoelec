import 'dart:isolate';

import 'package:h3_flutter_plus/h3_flutter_plus.dart';

import 'map_models.dart';

final RegExp _h3HexRegex = RegExp(r'^[0-9a-fA-F]{15,16}$');

/// Valida que [value] tenga formato hexadecimal canónico de índice Uber H3
/// (15 o 16 dígitos hexadecimales, sin prefijo `0x` y distinto de cero).
bool isValidH3HexFormat(String value) {
  final normalized = value.trim();
  if (!_h3HexRegex.hasMatch(normalized)) return false;
  for (var i = 0; i < normalized.length; i++) {
    if (normalized.codeUnitAt(i) != 0x30) {
      return true;
    }
  }
  return false;
}

/// Parsea de forma segura un índice hexadecimal Uber H3 a [BigInt].
///
/// Retorna `null` si está vacío, tiene formato inválido o equivale a cero.
BigInt? tryParseH3Index(String value) {
  final normalized = value.trim();
  if (!isValidH3HexFormat(normalized)) return null;
  final parsed = BigInt.tryParse(normalized, radix: 16);
  if (parsed == null || parsed <= BigInt.zero) return null;
  return parsed;
}

/// Normaliza un anillo poligonal asegurando vértices WGS84 válidos y cierre
/// explícito (`first == last`).
List<GeoPoint>? normalizeClosedH3Ring(List<GeoPoint> vertices) {
  if (vertices.length < 3) return null;
  final normalized = <GeoPoint>[];
  for (final vertex in vertices) {
    if (!vertex.isValidWgs84) return null;
    normalized.add(vertex);
  }
  if (normalized.first != normalized.last) {
    normalized.add(normalized.first);
  }
  if (normalized.length < 4) return null;
  return List<GeoPoint>.unmodifiable(normalized);
}

/// Contrato de generación local de límites poligonales para índices Uber H3.
///
/// Abstrae el binding nativo FFI de `h3_flutter_plus` para permitir pruebas
/// unitarias puras en Dart (Windows/CI) sin requerir `.dll` nativa.
abstract interface class H3BoundaryService {
  /// Convierte un lote de índices H3 en polígonos WGS84 cerrados
  /// (`first == last`), descartando individualmente índices inválidos o
  /// corruptos sin abortar el resto del lote.
  Future<Map<String, List<GeoPoint>>> buildBoundaries(
    Iterable<String> h3Indexes,
  );
}

/// Implementación productiva sobre `h3_flutter_plus` con ejecución en
/// [Isolate.run] para lotes grandes.
///
/// En el camino nativo (`h3Loader == null`), cuando el lote alcanza o supera
/// [isolateThreshold], el worker isolate instancia `const H3Factory().load()`
/// internamente para resolver `h3.so`/`h3.dll` sin transferir punteros FFI no
/// enviables entre isolates.
class H3FlutterBoundaryService implements H3BoundaryService {
  H3FlutterBoundaryService({
    this.isolateThreshold = defaultIsolateThreshold,
    this._h3Loader,
  }) : assert(isolateThreshold >= 1, 'isolateThreshold debe ser >= 1');

  /// Umbral por defecto a partir del cual se delega el cálculo a [Isolate.run].
  static const int defaultIsolateThreshold = 40;

  final int isolateThreshold;
  final H3 Function()? _h3Loader;
  H3? _cachedH3;

  @override
  Future<Map<String, List<GeoPoint>>> buildBoundaries(
    Iterable<String> h3Indexes,
  ) async {
    final seen = <String>{};
    final candidates = <_ParsedH3Entry>[];

    for (final rawIndex in h3Indexes) {
      final key = rawIndex.trim();
      if (key.isEmpty || !seen.add(key)) continue;
      final parsed = tryParseH3Index(key);
      if (parsed == null) continue;
      candidates.add(_ParsedH3Entry(key: key, index: parsed));
    }

    if (candidates.isEmpty) {
      return const {};
    }

    final customLoader = _h3Loader;
    if (customLoader != null) {
      final h3 = _cachedH3 ??= customLoader();
      return _convertCandidates(h3, candidates);
    }

    if (candidates.length >= isolateThreshold) {
      return Isolate.run(() => _convertCandidatesInIsolate(candidates));
    }

    final h3 = _cachedH3 ??= const H3Factory().load();
    return _convertCandidates(h3, candidates);
  }
}

final class _ParsedH3Entry {
  const _ParsedH3Entry({required this.key, required this.index});

  final String key;
  final BigInt index;
}

Map<String, List<GeoPoint>> _convertCandidatesInIsolate(
  List<_ParsedH3Entry> candidates,
) {
  final h3 = const H3Factory().load();
  return _convertCandidates(h3, candidates);
}

Map<String, List<GeoPoint>> _convertCandidates(
  H3 h3,
  List<_ParsedH3Entry> candidates,
) {
  final result = <String, List<GeoPoint>>{};

  for (final entry in candidates) {
    try {
      if (!h3.isValidCell(entry.index)) continue;
      final rawBoundary = h3.cellToBoundary(entry.index);
      final vertices = <GeoPoint>[
        for (final vertex in rawBoundary)
          GeoPoint(lat: vertex.lat, lng: vertex.lng),
      ];
      final closedRing = normalizeClosedH3Ring(vertices);
      if (closedRing != null) {
        result[entry.key] = closedRing;
      }
    } on Object {
      // Descarte individual defensivo ante índices corruptos o fallos puntuales (RF-07.3).
      continue;
    }
  }

  return Map<String, List<GeoPoint>>.unmodifiable(result);
}
