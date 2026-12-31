import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:flex_color_picker/flex_color_picker.dart';

import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/widgets/common/settings_widgets.dart';

BorderSide _divider(BuildContext context) => BorderSide(color: Theme.of(context).dividerColor, width: borderWidth);

class CensorHeader extends StatelessWidget {
  const CensorHeader(this.title, {this.help, super.key});

  final String title;
  final String? help;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.secondary)),
          if (help != null) Text(help!, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// One of several values, for more of them than `SettingsSegmentedButton` has space for.
class CensorChoice<T> extends StatelessWidget {
  const CensorChoice({
    required this.values,
    required this.titleOf,
    required this.onChanged,
    this.value,
    this.title,
    this.help,
    this.iconOf,
    super.key,
  });

  final T? value;
  final List<T> values;
  final String Function(T) titleOf;
  final Widget Function(T)? iconOf;
  final ValueChanged<T> onChanged;
  final String? title;
  final String? help;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: ListTile(
      title: title == null ? null : Text(title!),
      subtitle: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final item in values)
                  ChoiceChip(
                    avatar: iconOf?.call(item),
                    label: Text(titleOf(item)),
                    selected: item == value,
                    showCheckmark: false,
                    onSelected: (_) => onChanged(item),
                  ),
              ],
            ),
            if (help != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(help!),
              ),
          ],
        ),
      ),
      shape: Border(bottom: _divider(context)),
    ),
  );
}

class CensorSlider extends StatelessWidget {
  const CensorSlider({
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.labelOf,
    required this.onChanged,
    this.divisions,
    this.help,
    super.key,
  });

  /// For values where 1 is 100 %.
  static String percent(double value) => '${(value * 100).round()} %';

  static String number(double value) => value.toStringAsFixed(value == value.roundToDouble() ? 0 : 1);

  final String title;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String Function(double) labelOf;
  final ValueChanged<double> onChanged;
  final String? help;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: ListTile(
      title: Row(
        children: [
          Expanded(child: Text(title)),
          Text(labelOf(value)),
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            label: labelOf(value),
            padding: const EdgeInsets.symmetric(vertical: 12),
            onChanged: onChanged,
          ),
          if (help != null) Text(help!),
        ],
      ),
      shape: Border(bottom: _divider(context)),
    ),
  );
}

class CensorColor extends StatelessWidget {
  const CensorColor({
    required this.title,
    required this.value,
    required this.onChanged,
    super.key,
  });

  final String title;
  final int value;
  final ValueChanged<int> onChanged;

  Future<void> _pick(BuildContext context) async {
    final theme = Theme.of(context);
    int picked = value;
    final isPicked =
        await ColorPicker(
          color: Color(value),
          onColorChanged: (color) => picked = color.withValues(alpha: 1).toARGB32(),
          borderRadius: 4,
          spacing: 5,
          runSpacing: 5,
          wheelDiameter: 260,
          heading: Text(title, style: theme.textTheme.titleMedium),
          showColorCode: true,
          colorCodeHasColor: true,
          pickersEnabled: const {
            ColorPickerType.both: true,
            ColorPickerType.primary: false,
            ColorPickerType.accent: false,
            ColorPickerType.bw: true,
            ColorPickerType.wheel: true,
          },
          actionButtons: const ColorPickerActionButtons(
            okIcon: Icons.save,
            dialogOkButtonType: ColorPickerActionButtonType.elevated,
            closeIcon: Icons.keyboard_return_rounded,
            dialogCancelButtonType: ColorPickerActionButtonType.elevated,
            dialogActionIcons: true,
          ),
        ).showPickerDialog(
          context,
          constraints: BoxConstraints(
            minHeight: 460,
            minWidth: 300,
            maxWidth: math.min(MediaQuery.sizeOf(context).width * 0.9, 400),
          ),
        );
    if (isPicked && context.mounted) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) => SettingsButton(
    name: title,
    action: () => _pick(context),
    trailingIcon: Container(
      width: 40,
      height: 28,
      decoration: BoxDecoration(
        color: Color(value),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
    ),
  );
}

/// The texts of `settings.censoring`.
extension CensorTexts on BuildContext {
  String censorText(String key) => loc['settings.censoring.$key'] as String? ?? key;
}
