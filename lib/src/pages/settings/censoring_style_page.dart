import 'package:flutter/material.dart';

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/widgets/censor/censor_preview.dart';
import 'package:lolisnatcher/src/widgets/censor/censor_tiles.dart';
import 'package:lolisnatcher/src/widgets/common/flash_elements.dart';
import 'package:lolisnatcher/src/widgets/common/settings_widgets.dart';

/// Changes the style of a [part], or the one of everything else with [CensorConfig.reverse].
class CensoringStylePage extends StatefulWidget {
  const CensoringStylePage({
    required this.config,
    required this.onChanged,
    this.part,
    super.key,
  });

  final CensorConfig config;
  final CensorPart? part;
  final ValueChanged<CensorConfig> onChanged;

  @override
  State<CensoringStylePage> createState() => _CensoringStylePageState();
}

class _CensoringStylePageState extends State<CensoringStylePage> {
  static const _emojis = ['❤️', '💖', '🍑', '🍒', '🌸', '⭐', '🐱', '😈', '🙈', '🚫', '🔞', '💋'];

  late CensorConfig _config = widget.config;
  late final CensorPart? _part = widget.part;
  late final TextEditingController _texts = TextEditingController(text: _style.texts.join('\n'));
  late final TextEditingController _emoji = TextEditingController(text: _style.emoji);

  CensorStyle get _style => _part == null ? _config.background : _config.part(_part).style;

  @override
  void dispose() {
    _texts.dispose();
    _emoji.dispose();
    super.dispose();
  }

  void _onStyle(CensorStyle style) => _onConfig(
    _part == null
        ? _config.copyWith(background: style)
        // It would have no effect if it wasn't selected
        : _config.withPart(_part, CensorPartConfig(enabled: true, style: style)),
  );

  void _onConfig(CensorConfig config) {
    setState(() => _config = config);
    widget.onChanged(config);
  }

  /// Also replaces the texts in the inputs.
  void _replaceStyle(CensorStyle style) {
    _texts.text = style.texts.join('\n');
    _emoji.text = style.emoji;
    _onStyle(style);
  }

  void _useForAll() {
    _onConfig(
      _config.withParts({
        for (final part in CensorPart.values)
          if (_config.part(part).enabled) part: _config.part(part).copyWith(style: _style),
      }),
    );
    FlashElements.showSnackbar(
      context: context,
      title: Text(context.loc.settings.censoring.usedForAll),
      leadingIcon: Icons.check,
      sideColor: Colors.green,
    );
  }

  List<Widget> _effectOptions(CensorStyle style) {
    final loc = context.loc.settings.censoring;
    final effect = style.effect;
    return [
      if (effect == CensorEffect.none && _part != null)
        ListTile(
          leading: const Icon(Icons.info_outline),
          title: Text(loc.noneHelp),
        ),
      if (effect.hasStrength)
        CensorSlider(
          title: switch (effect) {
            CensorEffect.mosaic || CensorEffect.noise => loc.blockSize,
            CensorEffect.stripes => loc.stripeWidth,
            CensorEffect.emoji => loc.emojiSize,
            CensorEffect.words => loc.wordSize,
            _ => loc.strength,
          },
          value: style.strength,
          min: CensorStyle.minStrength,
          max: CensorStyle.maxStrength,
          divisions: 18,
          labelOf: CensorSlider.number,
          onChanged: (value) => _onStyle(style.copyWith(strength: value)),
        ),
      if (effect == CensorEffect.emoji)
        SettingsTextInput(
          controller: _emoji,
          title: loc.emoji,
          enableSuggestions: false,
          autocorrect: false,
          onChanged: (value) {
            // Some consist of several characters
            final emoji = value.trim().characters.take(3).toString();
            if (emoji.isNotEmpty) _onStyle(_style.copyWith(emoji: emoji));
          },
          subtitle: Wrap(
            children: [
              for (final emoji in _emojis)
                IconButton(
                  icon: Text(emoji, style: const TextStyle(fontSize: 22)),
                  onPressed: () => _replaceStyle(style.copyWith(emoji: emoji)),
                ),
            ],
          ),
        ),
      if (effect != CensorEffect.none && (effect.isOpaque || style.tint > 0))
        CensorColor(
          title: loc.color,
          value: style.color,
          onChanged: (value) => _onStyle(style.copyWith(color: value)),
        ),
      if (effect == CensorEffect.stripes || effect == CensorEffect.words)
        CensorColor(
          title: effect == CensorEffect.stripes ? loc.secondColor : loc.wordColor,
          value: style.accentColor,
          onChanged: (value) => _onStyle(style.copyWith(accentColor: value)),
        ),
      if (effect == CensorEffect.solid || effect == CensorEffect.noise || effect == CensorEffect.emoji)
        CensorSlider(
          title: loc.opacity,
          value: style.opacity,
          min: 0,
          max: 1,
          divisions: 20,
          labelOf: CensorSlider.percent,
          onChanged: (value) => _onStyle(style.copyWith(opacity: value)),
        ),
      if (effect == CensorEffect.mosaic || effect == CensorEffect.blur || effect == CensorEffect.noise)
        CensorSlider(
          title: loc.tint,
          value: style.tint,
          min: 0,
          max: 1,
          divisions: 20,
          labelOf: CensorSlider.percent,
          onChanged: (value) => _onStyle(style.copyWith(tint: value)),
        ),
    ];
  }

  List<Widget> _partOptions(CensorStyle style) {
    final loc = context.loc.settings.censoring;
    return [
      CensorHeader(loc.shape),
      CensorChoice(
        value: style.shape,
        values: CensorShape.values,
        titleOf: (shape) => context.censorText('shapes.${shape.name}'),
        onChanged: (value) => _onStyle(style.copyWith(shape: value)),
      ),
      CensorSlider(
        title: loc.width,
        value: style.width,
        min: CensorStyle.minSize,
        max: CensorStyle.maxSize,
        divisions: 52,
        labelOf: CensorSlider.percent,
        onChanged: (value) => _onStyle(style.copyWith(width: value)),
      ),
      CensorSlider(
        title: loc.height,
        value: style.height,
        min: CensorStyle.minSize,
        max: CensorStyle.maxSize,
        divisions: 52,
        labelOf: CensorSlider.percent,
        onChanged: (value) => _onStyle(style.copyWith(height: value)),
      ),
      CensorHeader(loc.border),
      CensorChoice(
        value: style.border,
        values: CensorBorder.values,
        titleOf: (border) => context.censorText('borders.${border.name}'),
        onChanged: (value) => _onStyle(style.copyWith(border: value)),
      ),
      if (style.border != CensorBorder.none) ...[
        CensorColor(
          title: loc.borderColor,
          value: style.borderColor,
          onChanged: (value) => _onStyle(style.copyWith(borderColor: value)),
        ),
        CensorSlider(
          title: loc.borderWidth,
          value: style.borderWidth,
          min: 1,
          max: CensorStyle.maxBorderWidth,
          divisions: 15,
          labelOf: CensorSlider.number,
          onChanged: (value) => _onStyle(style.copyWith(borderWidth: value)),
        ),
      ],
    ];
  }

  List<Widget> _textOptions(CensorStyle style) {
    final loc = context.loc.settings.censoring;
    return [
      CensorHeader(loc.text, help: loc.textsHelp),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: TextField(
          controller: _texts,
          minLines: 1,
          maxLines: 6,
          keyboardType: TextInputType.multiline,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            hintText: loc.textsHint,
          ),
          onChanged: (value) => _onStyle(
            _style.copyWith(
              texts: [
                for (final text in value.split('\n'))
                  if (text.trim().isNotEmpty) text.trim(),
              ],
            ),
          ),
        ),
      ),
      // These words already have a color and size
      if (style.texts.isNotEmpty && style.effect != CensorEffect.words) ...[
        if (_part != null)
          CensorChoice(
            title: loc.textPlace,
            value: style.textPlace,
            values: CensorTextPlace.values,
            titleOf: (place) => context.censorText('textPlaces.${place.name}'),
            onChanged: (value) => _onStyle(style.copyWith(textPlace: value)),
          ),
        CensorSlider(
          title: loc.textSize,
          value: style.textScale,
          min: CensorStyle.minTextScale,
          max: CensorStyle.maxTextScale,
          divisions: 42,
          labelOf: CensorSlider.percent,
          onChanged: (value) => _onStyle(style.copyWith(textScale: value)),
        ),
        CensorColor(
          title: loc.textColor,
          value: style.textColor,
          onChanged: (value) => _onStyle(style.copyWith(textColor: value)),
        ),
        CensorColor(
          title: loc.textOutlineColor,
          value: style.textOutlineColor,
          onChanged: (value) => _onStyle(style.copyWith(textOutlineColor: value)),
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final loc = context.loc.settings.censoring;
    final style = _style, part = _part;
    return Scaffold(
      appBar: SettingsAppBar(title: part == null ? loc.background : context.censorText('parts.${part.name}')),
      body: Column(
        children: [
          SizedBox(
            height: (MediaQuery.sizeOf(context).height * 0.28).clamp(120, 280),
            child: part == null
                ? Center(
                    child: AspectRatio(
                      aspectRatio: CensorPreview.aspectRatio,
                      child: CensorPreview(config: _config),
                    ),
                  )
                : CensorPreview(config: _config, part: part, isWhole: false, padding: 0.7),
          ),
          Expanded(
            child: ListView(
              children: [
                if (part != null) ...[
                  CensorHeader(loc.presets),
                  CensorPresets(onSelected: _replaceStyle),
                ],
                CensorHeader(loc.effect),
                CensorChoice(
                  value: style.effect,
                  values: [
                    for (final effect in CensorEffect.values)
                      if (part != null || effect != CensorEffect.none) effect,
                  ],
                  titleOf: (effect) => context.censorText('effects.${effect.name}'),
                  onChanged: (value) => _onStyle(style.copyWith(effect: value)),
                ),
                ..._effectOptions(style),
                if (part != null) ..._partOptions(style),
                // There is nothing to put it on otherwise
                if (part != null || style.effect == CensorEffect.words) ..._textOptions(style),
                const SizedBox(height: 16),
                if (part != null)
                  SettingsButton(
                    name: loc.useForAll,
                    icon: const Icon(Icons.done_all),
                    drawTopBorder: true,
                    action: _useForAll,
                  ),
                SettingsButton(
                  name: loc.resetStyle,
                  icon: const Icon(Icons.restore),
                  drawTopBorder: part == null,
                  action: () => _replaceStyle(
                    part == null
                        ? CensorConfig.defaultBackground
                        : CensorConfig.defaultPart(part, reverse: _config.reverse).style,
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Examples of [CensorPreset].
class CensorPresets extends StatelessWidget {
  const CensorPresets({required this.onSelected, super.key});

  final ValueChanged<CensorStyle> onSelected;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 116,
    child: ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      children: [
        for (final preset in CensorPreset.values)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => onSelected(preset.style),
                child: Column(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox.square(
                        dimension: 84,
                        child: CensorPreview(
                          config: CensorConfig(
                            parts: {CensorPart.face: CensorPartConfig(enabled: true, style: preset.style)},
                          ),
                          part: CensorPart.face,
                          isWhole: false,
                          padding: 0.35,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    SizedBox(
                      width: 84,
                      child: Text(
                        context.censorText('preset.${preset.name}'),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );
}
