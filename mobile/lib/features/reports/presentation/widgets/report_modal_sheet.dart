import 'package:bumpoelec_mobile/core/theme/bumpoelec_theme.dart';
import 'package:bumpoelec_mobile/features/map/domain/map_models.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_models.dart';
import 'package:bumpoelec_mobile/features/reports/domain/report_validation.dart';
import 'package:bumpoelec_mobile/features/reports/presentation/report_form_view_model.dart';
import 'package:material_ui/material_ui.dart';

/// Modal único deslizable y scrolleable para reportar una caída eléctrica
/// (`"Sin luz"`) o un restablecimiento (`"Ya volvió la luz"`).
///
/// Cumple RF-03.5, RF-03.7, RF-04.1–RF-04.4, RF-05.4, RF-10.1 y RF-10.2.
class ReportModalSheet extends StatefulWidget {
  const ReportModalSheet({
    super.key,
    required this.viewModel,
    required this.onStartManualPinPicker,
    this.onClose,
    this.maxHeight,
    this.maxWidth = 560,
    this.clock,
    this.onPickTime,
  });

  final ReportFormViewModel viewModel;
  final VoidCallback onStartManualPinPicker;
  final VoidCallback? onClose;
  final double? maxHeight;
  final double maxWidth;
  final DateTime Function()? clock;

  /// Callback opcional para seleccionar hora en pruebas o personalización;
  /// por defecto usa [showTimePicker].
  final Future<TimeOfDay?> Function(
    BuildContext context,
    TimeOfDay initialTime,
  )?
  onPickTime;

  @override
  State<ReportModalSheet> createState() => _ReportModalSheetState();
}

class _ReportModalSheetState extends State<ReportModalSheet> {
  late final TextEditingController _estimatedController;
  late final FocusNode _estimatedFocusNode;

  @override
  void initState() {
    super.initState();
    _estimatedController = TextEditingController(
      text: widget.viewModel.state.draft.estimatedHoursText,
    );
    _estimatedFocusNode = FocusNode();
  }

  @override
  void didUpdateWidget(covariant ReportModalSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewModel != widget.viewModel) {
      _syncEstimatedController(widget.viewModel.state.draft.estimatedHoursText);
    }
  }

  @override
  void dispose() {
    _estimatedController.dispose();
    _estimatedFocusNode.dispose();
    super.dispose();
  }

  void _syncEstimatedController(String targetText) {
    if (_estimatedController.text == targetText) return;
    _estimatedController.value = TextEditingValue(
      text: targetText,
      selection: TextSelection.collapsed(offset: targetText.length),
    );
  }

  Future<void> _handlePickVetTime(
    BuildContext context,
    ReportFormState state,
  ) async {
    if (state.isSubmitting) return;
    final nowUtc = (widget.clock ?? () => widget.viewModel.currentUtcTime)();
    final vetNow = utcToVetWallClock(nowUtc);
    final selected = state.draft.selectedHourVet;
    final initialTime = TimeOfDay(
      hour: selected?.hour ?? vetNow.hour,
      minute: selected?.minute ?? vetNow.minute,
    );

    final picked =
        widget.onPickTime != null
            ? await widget.onPickTime!(context, initialTime)
            : await showTimePicker(
              context: context,
              initialTime: initialTime,
              helpText: 'Hora del corte (VET)',
              cancelText: 'Cancelar',
              confirmText: 'Aceptar',
            );

    if (picked == null || !mounted) return;
    widget.viewModel.setSelectedHourVet(
      VetTimeOfDay(hour: picked.hour, minute: picked.minute),
    );
  }

  void _handleClose() {
    if (widget.onClose != null) {
      widget.onClose!();
    } else {
      widget.viewModel.closeModal();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.viewModel,
      builder: (context, _) {
        final state = widget.viewModel.state;
        _syncEstimatedController(state.draft.estimatedHoursText);

        final theme = Theme.of(context);
        final colorScheme = theme.colorScheme;
        final palette =
            theme.extension<BumpoelecStatusPalette>() ??
            BumpoelecTheme.statusPalette(theme.brightness);
        final mediaQuery = MediaQuery.of(context);
        final effectiveMaxHeight =
            widget.maxHeight ?? (mediaQuery.size.height * 0.9);
        final bottomInset = mediaQuery.viewInsets.bottom;

        return Padding(
          padding: EdgeInsets.only(bottom: bottomInset),
          child: GestureDetector(
            onVerticalDragEnd: (details) {
              final velocity = details.primaryVelocity;
              if (velocity != null && velocity > 250) {
                _handleClose();
              }
            },
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: effectiveMaxHeight,
                maxWidth: widget.maxWidth,
              ),
              child: Material(
                key: const Key('report-modal-sheet'),
                color: colorScheme.surface,
                elevation: 10,
                shape: RoundedRectangleBorder(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(20),
                  ),
                  side: BorderSide(
                    color: colorScheme.outline.withValues(alpha: 0.35),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: SafeArea(
                  top: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildDragHandleAndHeader(theme, colorScheme),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: _ReportKindSelector(
                          selectedKind: state.draft.kind,
                          disabled: state.isSubmitting,
                          onSelect: widget.viewModel.setKind,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Flexible(
                        child: SingleChildScrollView(
                          key: const Key('report-modal-scroll-view'),
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildLocationSection(
                                context,
                                theme,
                                colorScheme,
                                state,
                              ),
                              const SizedBox(height: 14),
                              if (state.draft.kind == ReportKind.caida) ...[
                                _buildOutageTimeSection(
                                  context,
                                  theme,
                                  colorScheme,
                                  state,
                                ),
                                const SizedBox(height: 14),
                                _buildFranjaSection(theme, colorScheme, state),
                                const SizedBox(height: 14),
                                _buildEstimatedHoursSection(
                                  theme,
                                  colorScheme,
                                  state,
                                ),
                              ] else
                                _buildRestorationInfoBox(
                                  theme,
                                  colorScheme,
                                  palette,
                                ),
                              if (_shouldShowGeneralFeedback(state)) ...[
                                const SizedBox(height: 12),
                                _buildSubmitFeedbackBanner(
                                  theme,
                                  colorScheme,
                                  state.submitFeedback!,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      _buildFooter(theme, colorScheme, state),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildDragHandleAndHeader(ThemeData theme, ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.only(bottom: 6),
              decoration: BoxDecoration(
                color: colorScheme.outline.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Reportar estado eléctrico',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Semantics(
                label: 'Cerrar formulario de reporte',
                button: true,
                child: IconButton(
                  key: const Key('report-modal-close-button'),
                  tooltip: 'Cerrar',
                  onPressed: _handleClose,
                  icon: Icon(Icons.close, color: colorScheme.onSurface),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLocationSection(
    BuildContext context,
    ThemeData theme,
    ColorScheme colorScheme,
    ReportFormState state,
  ) {
    final locationLabel = _formatSafeLocationLabel(state);
    final locationError = state.fieldErrors[ReportField.location];

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color:
              locationError != null
                  ? colorScheme.error
                  : colorScheme.outline.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.place_outlined, size: 18, color: colorScheme.primary),
              const SizedBox(width: 6),
              Text(
                'Ubicación del reporte',
                style: theme.textTheme.labelLarge?.copyWith(
                  color: colorScheme.onSurface,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Semantics(
            label: 'Ubicación seleccionada: $locationLabel',
            child: Text(
              key: const Key('report-location-label'),
              locationLabel,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (state.isLocating) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Obteniendo ubicación GPS...',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Semantics(
                label: 'Usar mi GPS',
                button: true,
                enabled: !state.isSubmitting && !state.isLocating,
                child: OutlinedButton.icon(
                  key: const Key('report-use-gps-button'),
                  onPressed:
                      state.isSubmitting || state.isLocating
                          ? null
                          : widget.viewModel.requestGpsLocation,
                  icon: const Icon(Icons.my_location, size: 18),
                  label: const Text('Usar mi GPS'),
                ),
              ),
              Semantics(
                label: 'Mover pin en el mapa',
                button: true,
                enabled: !state.isSubmitting,
                child: OutlinedButton.icon(
                  key: const Key('report-move-pin-button'),
                  onPressed:
                      state.isSubmitting ? null : widget.onStartManualPinPicker,
                  icon: const Icon(Icons.pin_drop_outlined, size: 18),
                  label: const Text('Mover pin en el mapa'),
                ),
              ),
            ],
          ),
          if (state.locationError != null) ...[
            const SizedBox(height: 10),
            _InlineAlertBox(
              key: const Key('report-gps-error-box'),
              icon: Icons.location_off,
              message: state.locationError!,
              isError: true,
              actionLabel:
                  state.canOpenLocationSettings
                      ? 'Abrir Ajustes de Ubicación'
                      : (state.canOpenAppSettings
                          ? 'Abrir Ajustes de la app'
                          : null),
              actionKey:
                  state.canOpenLocationSettings
                      ? const Key('report-open-location-settings-button')
                      : (state.canOpenAppSettings
                          ? const Key('report-open-app-settings-button')
                          : null),
              onAction:
                  state.isSubmitting
                      ? null
                      : (state.canOpenLocationSettings
                          ? widget.viewModel.openLocationSettings
                          : (state.canOpenAppSettings
                              ? widget.viewModel.openAppSettings
                              : null)),
            ),
          ],
          if (locationError != null) ...[
            const SizedBox(height: 8),
            _FieldErrorRow(
              key: const Key('report-location-field-error'),
              message: locationError,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildOutageTimeSection(
    BuildContext context,
    ThemeData theme,
    ColorScheme colorScheme,
    ReportFormState state,
  ) {
    final draft = state.draft;
    final horaError = state.fieldErrors[ReportField.horaDeclarada];
    final nowUtc = (widget.clock ?? () => widget.viewModel.currentUtcTime)();
    final showsMidnightCrossing = _isMidnightCrossingVet(
      draft.selectedHourVet,
      nowUtc,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Hora del corte',
          style: theme.textTheme.labelLarge?.copyWith(
            color: colorScheme.onSurface,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            Semantics(
              label: 'Hora actual',
              button: true,
              selected: draft.useCurrentTime,
              child: ChoiceChip(
                key: const Key('report-time-current-chip'),
                label: const Text('Hora actual'),
                avatar: const Icon(Icons.schedule, size: 16),
                selected: draft.useCurrentTime,
                onSelected:
                    state.isSubmitting
                        ? null
                        : (_) => widget.viewModel.setUseCurrentTime(true),
              ),
            ),
            Semantics(
              label: 'Hora específica (VET)',
              button: true,
              selected: !draft.useCurrentTime,
              child: ChoiceChip(
                key: const Key('report-time-specific-chip'),
                label: const Text('Hora específica (VET)'),
                avatar: const Icon(Icons.access_time, size: 16),
                selected: !draft.useCurrentTime,
                onSelected:
                    state.isSubmitting
                        ? null
                        : (_) => widget.viewModel.setUseCurrentTime(false),
              ),
            ),
          ],
        ),
        if (!draft.useCurrentTime) ...[
          const SizedBox(height: 8),
          Semantics(
            label:
                draft.selectedHourVet != null
                    ? 'Hora específica seleccionada: ${draft.selectedHourVet!.formatHm()} VET. Toca para cambiar'
                    : 'Seleccionar hora específica en formato VET',
            button: true,
            enabled: !state.isSubmitting,
            child: OutlinedButton.icon(
              key: const Key('report-pick-vet-time-button'),
              onPressed:
                  state.isSubmitting
                      ? null
                      : () => _handlePickVetTime(context, state),
              icon: const Icon(Icons.edit_calendar_outlined, size: 18),
              label: Text(
                draft.selectedHourVet != null
                    ? '${draft.selectedHourVet!.formatHm()} VET'
                    : 'Elegir hora (VET)',
              ),
            ),
          ),
          if (showsMidnightCrossing) ...[
            const SizedBox(height: 6),
            _InlineAlertBox(
              key: const Key('report-midnight-crossing-note'),
              icon: Icons.nightlight_round,
              message:
                  'Corresponde a la noche anterior '
                  '(${draft.selectedHourVet!.formatHm()} VET).',
              isError: false,
            ),
          ],
        ],
        if (horaError != null) ...[
          const SizedBox(height: 6),
          _FieldErrorRow(
            key: const Key('report-hora-field-error'),
            message: horaError,
          ),
        ],
      ],
    );
  }

  Widget _buildFranjaSection(
    ThemeData theme,
    ColorScheme colorScheme,
    ReportFormState state,
  ) {
    final selected = state.draft.franjaHabitual;
    final franjaError = state.fieldErrors[ReportField.franjaHabitual];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Franja habitual de cortes (opcional)',
          style: theme.textTheme.labelLarge?.copyWith(
            color: colorScheme.onSurface,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in _franjaOptions)
              Semantics(
                label: 'Franja habitual ${option.label}',
                button: true,
                selected: selected == option.value,
                child: ChoiceChip(
                  key: Key('report-franja-${option.value.apiValue}'),
                  label: Text(option.label),
                  selected: selected == option.value,
                  onSelected:
                      state.isSubmitting
                          ? null
                          : (isSelected) {
                            widget.viewModel.setFranjaHabitual(
                              isSelected ? option.value : null,
                            );
                          },
                ),
              ),
          ],
        ),
        if (franjaError != null) ...[
          const SizedBox(height: 6),
          _FieldErrorRow(
            key: const Key('report-franja-field-error'),
            message: franjaError,
          ),
        ],
      ],
    );
  }

  Widget _buildEstimatedHoursSection(
    ThemeData theme,
    ColorScheme colorScheme,
    ReportFormState state,
  ) {
    final estimatedValue = state.draft.estimatedHoursValue;
    final sliderValue = (estimatedValue ?? minEstimatedHours).clamp(
      minEstimatedHours,
      maxEstimatedHours,
    );
    final hoursError = state.fieldErrors[ReportField.tiempoEstimadoHoras];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Tiempo estimado sin luz (opcional, 1 a 24 h)',
          style: theme.textTheme.labelLarge?.copyWith(
            color: colorScheme.onSurface,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        LayoutBuilder(
          builder: (context, constraints) {
            final slider = Semantics(
              label: 'Deslizador de tiempo estimado entre 1 y 24 horas',
              slider: true,
              value:
                  estimatedValue != null
                      ? '${state.draft.estimatedHoursText} horas'
                      : 'Sin especificar',
              child: Slider(
                key: const Key('report-estimated-hours-slider'),
                value: sliderValue,
                min: minEstimatedHours,
                max: maxEstimatedHours,
                divisions: 46,
                label:
                    estimatedValue != null
                        ? '${state.draft.estimatedHoursText} h'
                        : null,
                onChanged:
                    state.isSubmitting
                        ? null
                        : (v) => widget.viewModel.setEstimatedHoursSlider(v),
              ),
            );

            final textField = Semantics(
              label: 'Campo numérico de tiempo estimado en horas',
              textField: true,
              child: TextField(
                key: const Key('report-estimated-hours-input'),
                controller: _estimatedController,
                focusNode: _estimatedFocusNode,
                enabled: !state.isSubmitting,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  hintText: 'Ej. 2,5',
                  suffixText: 'h',
                  isDense: true,
                  border: const OutlineInputBorder(),
                  suffixIcon:
                      _estimatedController.text.isNotEmpty &&
                              !state.isSubmitting
                          ? IconButton(
                            key: const Key('report-estimated-hours-clear'),
                            tooltip: 'Limpiar tiempo estimado',
                            onPressed:
                                () => widget.viewModel.setEstimatedHoursSlider(
                                  null,
                                ),
                            icon: const Icon(Icons.clear, size: 18),
                          )
                          : null,
                ),
                onChanged: widget.viewModel.setEstimatedHoursText,
              ),
            );

            if (constraints.maxWidth < 280) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [slider, const SizedBox(height: 6), textField],
              );
            }

            return Row(
              children: [
                Expanded(child: slider),
                const SizedBox(width: 8),
                SizedBox(width: 112, child: textField),
              ],
            );
          },
        ),
        if (hoursError != null) ...[
          const SizedBox(height: 6),
          _FieldErrorRow(
            key: const Key('report-estimated-hours-field-error'),
            message: hoursError,
          ),
        ],
      ],
    );
  }

  Widget _buildRestorationInfoBox(
    ThemeData theme,
    ColorScheme colorScheme,
    BumpoelecStatusPalette palette,
  ) {
    return Container(
      key: const Key('report-restoration-info-box'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.conLuz.badgeBgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: palette.conLuz.borderColor.withValues(alpha: 0.55),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.bolt, size: 20, color: palette.conLuz.badgeFgColor),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Confirmación rápida en 1 toque',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: palette.conLuz.badgeFgColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Se registrará con la hora actual del servidor.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: palette.conLuz.badgeFgColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSubmitFeedbackBanner(
    ThemeData theme,
    ColorScheme colorScheme,
    ReportSubmissionResult feedback,
  ) {
    return _InlineAlertBox(
      key: const Key('report-submit-feedback-banner'),
      icon: Icons.error_outline,
      message: feedback.message,
      isError: true,
    );
  }

  Widget _buildFooter(
    ThemeData theme,
    ColorScheme colorScheme,
    ReportFormState state,
  ) {
    final isOutage = state.draft.kind == ReportKind.caida;
    final buttonLabel =
        isOutage ? 'Reportar corte' : 'Confirmar que volvió la luz';

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(
          top: BorderSide(color: colorScheme.outline.withValues(alpha: 0.25)),
        ),
      ),
      child: Semantics(
        label: state.isSubmitting ? 'Enviando reporte' : buttonLabel,
        button: true,
        enabled: !state.isSubmitting,
        child: FilledButton(
          key: const Key('report-submit-button'),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(48),
            backgroundColor: colorScheme.primary,
            foregroundColor: colorScheme.onPrimary,
            disabledBackgroundColor: colorScheme.primaryContainer,
            disabledForegroundColor: colorScheme.onPrimaryContainer,
          ),
          onPressed: state.isSubmitting ? null : widget.viewModel.submit,
          child:
              state.isSubmitting
                  ? Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: colorScheme.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(width: 10),
                      const Text('Enviando reporte...'),
                    ],
                  )
                  : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(isOutage ? Icons.power_off : Icons.bolt, size: 18),
                      const SizedBox(width: 8),
                      Text(buttonLabel),
                    ],
                  ),
        ),
      ),
    );
  }

  static String _formatSafeLocationLabel(ReportFormState state) {
    final location = state.draft.location;
    if (location == null) {
      return 'Sin ubicación seleccionada';
    }
    return switch (location.mode) {
      LocationSelectionMode.gps =>
        state.isApproximateLocation
            ? 'Ubicación aproximada (GPS)'
            : 'Tu ubicación GPS actual',
      LocationSelectionMode.manualPin => 'Pin seleccionado en el mapa',
      LocationSelectionMode.h3Res8 =>
        location.h3Index != null && location.h3Index!.trim().isNotEmpty
            ? 'Sector H3 · ${location.h3Index!.trim().toLowerCase()}'
            : 'Sector H3',
      LocationSelectionMode.parroquia =>
        location.parroquiaNombre != null &&
                location.parroquiaNombre!.trim().isNotEmpty
            ? location.parroquiaNombre!.trim()
            : (location.parroquiaId != null
                ? 'Parroquia #${location.parroquiaId}'
                : 'Parroquia'),
      LocationSelectionMode.sector =>
        location.sectorNombre != null &&
                location.sectorNombre!.trim().isNotEmpty
            ? location.sectorNombre!.trim()
            : (location.sectorId != null
                ? 'Sector #${location.sectorId}'
                : 'Sector'),
    };
  }

  static bool _isMidnightCrossingVet(
    VetTimeOfDay? selectedHour,
    DateTime nowUtc,
  ) {
    if (selectedHour == null || !selectedHour.isValid) return false;
    final resolvedUtc = resolveSpecificVetHourToUtc(selectedHour, nowUtc);
    if (validateDeclaredTimestamp(resolvedUtc, nowUtc) != null) {
      return false;
    }
    final vetNow = utcToVetWallClock(nowUtc);
    final vetResolved = utcToVetWallClock(resolvedUtc);
    return vetNow.year != vetResolved.year ||
        vetNow.month != vetResolved.month ||
        vetNow.day != vetResolved.day;
  }

  static bool _shouldShowGeneralFeedback(ReportFormState state) {
    final feedback = state.submitFeedback;
    if (feedback == null) return false;
    if (feedback is ReportSubmissionRejected &&
        feedback.fieldErrors.isNotEmpty &&
        feedback.errorCode == null) {
      // Los errores locales de campos ya se muestran junto a cada campo.
      return false;
    }
    return feedback is! ReportSubmissionSuccess &&
        feedback is! ReportSubmissionHistoricOutage &&
        feedback is! ReportSubmissionQueued;
  }
}

class _ReportKindSelector extends StatelessWidget {
  const _ReportKindSelector({
    required this.selectedKind,
    required this.disabled,
    required this.onSelect,
  });

  final ReportKind selectedKind;
  final bool disabled;
  final ValueChanged<ReportKind> onSelect;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _KindSegmentButton(
            buttonKey: const Key('report-kind-caida-tab'),
            label: ReportKind.caida.label,
            icon: Icons.power_off,
            selected: selectedKind == ReportKind.caida,
            disabled: disabled,
            onTap: () => onSelect(ReportKind.caida),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _KindSegmentButton(
            buttonKey: const Key('report-kind-restablecimiento-tab'),
            label: ReportKind.restablecimiento.label,
            icon: Icons.bolt,
            selected: selectedKind == ReportKind.restablecimiento,
            disabled: disabled,
            onTap: () => onSelect(ReportKind.restablecimiento),
          ),
        ),
      ],
    );
  }
}

class _KindSegmentButton extends StatelessWidget {
  const _KindSegmentButton({
    required this.buttonKey,
    required this.label,
    required this.icon,
    required this.selected,
    required this.disabled,
    required this.onTap,
  });

  final Key buttonKey;
  final String label;
  final IconData icon;
  final bool selected;
  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final bgColor =
        selected
            ? colorScheme.primaryContainer
            : colorScheme.surfaceContainerHighest;
    final fgColor =
        selected ? colorScheme.onPrimaryContainer : colorScheme.onSurface;
    final borderColor =
        selected
            ? colorScheme.primary
            : colorScheme.outline.withValues(alpha: 0.45);

    return Semantics(
      label: label,
      button: true,
      selected: selected,
      enabled: !disabled,
      child: Material(
        color: bgColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: borderColor, width: selected ? 1.8 : 1.0),
        ),
        child: InkWell(
          key: buttonKey,
          borderRadius: BorderRadius.circular(12),
          onTap: disabled ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 18, color: fgColor),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: fgColor,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InlineAlertBox extends StatelessWidget {
  const _InlineAlertBox({
    super.key,
    required this.icon,
    required this.message,
    required this.isError,
    this.actionLabel,
    this.actionKey,
    this.onAction,
  });

  final IconData icon;
  final String message;
  final bool isError;
  final String? actionLabel;
  final Key? actionKey;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final borderColor = isError ? colorScheme.error : colorScheme.primary;
    final iconColor = isError ? colorScheme.error : colorScheme.primary;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 18, color: iconColor),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  message,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (actionLabel != null) ...[
                  const SizedBox(height: 6),
                  TextButton(
                    key: actionKey,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: onAction,
                    child: Text(actionLabel!),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FieldErrorRow extends StatelessWidget {
  const _FieldErrorRow({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(Icons.error_outline, size: 16, color: colorScheme.error),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            message,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.error,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _FranjaOption {
  const _FranjaOption(this.value, this.label);

  final FranjaHabitual value;
  final String label;
}

const List<_FranjaOption> _franjaOptions = [
  _FranjaOption(FranjaHabitual.manana, 'Mañana'),
  _FranjaOption(FranjaHabitual.tarde, 'Tarde'),
  _FranjaOption(FranjaHabitual.noche, 'Noche'),
  _FranjaOption(FranjaHabitual.irregular, 'Irregular'),
];
