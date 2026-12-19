import 'dart:math' as math;

import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:material_ui/material_ui.dart';

/// Leyenda semántica accesible de los 4 estados eléctricos del mapa (RF-04.1–04.3).
///
/// Combina muestra visual no cromática (color, grosor y patrón de borde),
/// icono Material y etiqueta en español con contraste WCAG AA (`>= 4,5:1`).
class MapLegendWidget extends StatefulWidget {
  const MapLegendWidget({
    super.key,
    this.compact = false,
    this.initiallyExpanded = true,
    this.maxWidth = 340,
  });

  final bool compact;
  final bool initiallyExpanded;
  final double maxWidth;

  @override
  State<MapLegendWidget> createState() => _MapLegendWidgetState();
}

class _MapLegendWidgetState extends State<MapLegendWidget> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final palette =
        theme.extension<BumpoelecStatusPalette>() ??
        BumpoelecTheme.statusPalette(theme.brightness);

    final items = <(CellStatus, ElectricalStatusVisual)>[
      (CellStatus.conLuz, palette.conLuz),
      (CellStatus.sinLuzProbable, palette.sinLuzProbable),
      (CellStatus.sinLuzConfirmado, palette.sinLuzConfirmado),
      (CellStatus.sinDatos, palette.sinDatos),
    ];

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: widget.maxWidth,
        maxHeight: widget.compact ? 170 : 240,
      ),
      child: Material(
        key: const Key('map-legend'),
        color: colorScheme.surface.withValues(alpha: 0.95),
        elevation: 3,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colorScheme.outline.withValues(alpha: 0.45)),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: widget.compact ? 8 : 10,
            vertical: widget.compact ? 6 : 8,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  key: const Key('map-legend-toggle'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    setState(() {
                      _expanded = !_expanded;
                    });
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.legend_toggle,
                          size: 16,
                          color: colorScheme.onSurface,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Leyenda eléctrica',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: colorScheme.onSurface,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          _expanded ? Icons.expand_less : Icons.expand_more,
                          size: 18,
                          color: colorScheme.onSurface,
                        ),
                      ],
                    ),
                  ),
                ),
                if (_expanded) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: widget.compact ? 8 : 10,
                    runSpacing: widget.compact ? 4 : 6,
                    children: [
                      for (final entry in items)
                        _LegendItemRow(
                          status: entry.$1,
                          visual: entry.$2,
                          compact: widget.compact,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LegendItemRow extends StatelessWidget {
  const _LegendItemRow({
    required this.status,
    required this.visual,
    required this.compact,
  });

  final CellStatus status;
  final ElectricalStatusVisual visual;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Semantics(
      label: visual.label,
      child: Row(
        key: Key('legend-item-${status.apiValue}'),
        mainAxisSize: MainAxisSize.min,
        children: [
          _StatusPatternSwatch(visual: visual),
          const SizedBox(width: 5),
          Icon(
            visual.icon,
            size: compact ? 14 : 16,
            color: colorScheme.onSurface,
          ),
          const SizedBox(width: 4),
          Text(
            visual.label,
            style:
                (compact
                        ? theme.textTheme.labelSmall
                        : theme.textTheme.bodySmall)
                    ?.copyWith(
                      color: colorScheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
          ),
        ],
      ),
    );
  }
}

class _StatusPatternSwatch extends StatelessWidget {
  const _StatusPatternSwatch({required this.visual});

  final ElectricalStatusVisual visual;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 20,
      height: 14,
      child: CustomPaint(painter: _SwatchPainter(visual: visual)),
    );
  }
}

class _SwatchPainter extends CustomPainter {
  const _SwatchPainter({required this.visual});

  final ElectricalStatusVisual visual;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(3),
    );

    final fillPaint = Paint()
      ..color = visual.fillColor.withValues(alpha: visual.fillOpacity)
      ..style = PaintingStyle.fill;
    canvas.drawRRect(rrect, fillPaint);

    final strokePaint = Paint()
      ..color = visual.borderColor
      ..strokeWidth = visual.borderWidth.clamp(1.0, 2.5)
      ..style = PaintingStyle.stroke;

    if (visual.dashPattern.isEmpty) {
      canvas.drawRRect(rrect, strokePaint);
      return;
    }

    final path = Path()..addRRect(rrect);
    final dashLen = visual.dashPattern.isNotEmpty
        ? math.max(1.5, visual.dashPattern.first * 0.7)
        : 3.0;
    final gapLen = visual.dashPattern.length > 1
        ? math.max(1.5, visual.dashPattern[1] * 0.7)
        : 2.0;

    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = math.min(distance + dashLen, metric.length);
        canvas.drawPath(metric.extractPath(distance, end), strokePaint);
        distance += dashLen + gapLen;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SwatchPainter oldDelegate) {
    return oldDelegate.visual != visual;
  }
}
