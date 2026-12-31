import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/pages/settings/censoring_style_page.dart';
import 'package:lolisnatcher/src/widgets/censor/censor_preview.dart';
import 'package:lolisnatcher/src/widgets/censor/censor_tiles.dart';
import 'package:lolisnatcher/src/widgets/common/cancel_button.dart';
import 'package:lolisnatcher/src/widgets/common/confirm_button.dart';
import 'package:lolisnatcher/src/widgets/common/settings_widgets.dart';

class CensoringPage extends StatefulWidget {
  const CensoringPage({super.key});

  @override
  State<CensoringPage> createState() => _CensoringPageState();
}

class _CensoringPageState extends State<CensoringPage> {
  static const Map<String, Set<CensorPart>> _selections = {
    'explicit': CensorPart.explicit,
    'clothed': {...CensorPart.explicit, ...CensorPart.clothed},
    'faces': {CensorPart.face},
    'eyes': {CensorPart.eyes},
    'everything': {
      CensorPart.face,
      CensorPart.breastsExposed,
      CensorPart.breastsCovered,
      CensorPart.maleChest,
      CensorPart.bellyExposed,
      CensorPart.bellyCovered,
      CensorPart.armpitsExposed,
      CensorPart.armpitsCovered,
      CensorPart.femaleGenitals,
      CensorPart.maleGenitals,
      CensorPart.crotchCovered,
      CensorPart.buttocksExposed,
      CensorPart.buttocksCovered,
      CensorPart.anusExposed,
      CensorPart.anusCovered,
      CensorPart.feetExposed,
      CensorPart.feetCovered,
    },
    'nothing': {},
  };

  final SettingsHandler settingsHandler = SettingsHandler.instance;

  /// Applied when the page is closed, because all visible images have to be censored again.
  late CensorConfig _config = settingsHandler.censoring.value;

  Future<void> _onPopInvoked(bool didPop, _) async {
    if (!didPop) return;

    if (!identical(settingsHandler.censoring.value, _config)) settingsHandler.censoring.value = _config;
    await settingsHandler.saveSettings(restate: false);
  }

  void _set(CensorConfig config) => setState(() => _config = config);

  void _select(Set<CensorPart> parts) => _set(
    _config.withParts({
      for (final part in CensorPart.values) part: _config.part(part).copyWith(enabled: parts.contains(part)),
    }),
  );

  void _setStyle(CensorStyle style) => _set(
    _config.withParts({
      for (final part in CensorPart.values)
        if (_config.part(part).enabled) part: _config.part(part).copyWith(style: style),
    }),
  );

  Future<void> _openStyle([CensorPart? part]) => SettingsPageOpen(
    context: context,
    page: (_) => CensoringStylePage(config: _config, part: part, onChanged: _set),
  ).open();

  Future<void> _reset() async {
    final isConfirmed = await showDialog<bool>(
      context: context,
      builder: (context) => SettingsDialog(
        title: Text(context.loc.settings.censoring.resetAll),
        contentItems: [Text(context.loc.settings.censoring.resetAllQuestion)],
        actionButtons: const [
          CancelButton(returnData: false),
          ConfirmButton(returnData: true),
        ],
      ),
    );
    if (isConfirmed == true && mounted) _set(CensorConfig(enabled: _config.enabled));
  }

  Widget _buildPart(CensorPart part) {
    final config = _config.part(part);
    return Material(
      color: Colors.transparent,
      child: ListTile(
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Opacity(
            opacity: config.enabled ? 1 : 0.35,
            child: SizedBox.square(
              dimension: 48,
              child: CensorPreview(config: _config, part: part, isWhole: false, padding: 0.25),
            ),
          ),
        ),
        title: Text(context.censorText('parts.${part.name}')),
        subtitle: Text(
          [
            _describe(config.style),
            if (part.support != CensorSupport.everywhere) context.censorText('support.${part.support.name}'),
          ].join('\n'),
        ),
        trailing: Switch(
          value: config.enabled,
          onChanged: (value) => _set(_config.withPart(part, config.copyWith(enabled: value))),
        ),
        onTap: () => _openStyle(part),
        shape: Border(
          bottom: BorderSide(color: Theme.of(context).dividerColor, width: borderWidth),
        ),
      ),
    );
  }

  String _describe(CensorStyle style) => [
    if (style.effect != CensorEffect.none || !style.isVisible) context.censorText('effects.${style.effect.name}'),
    if (style.border != CensorBorder.none) context.loc.settings.censoring.border,
    if (style.texts.isNotEmpty) '„${style.texts.first}”',
  ].join(' · ');

  List<Widget> _buildParts() {
    final loc = context.loc.settings.censoring;
    final enabled = {
      for (final part in CensorPart.values)
        if (_config.part(part).enabled) part,
    };
    String? selection;
    for (final MapEntry(:key, :value) in _selections.entries) {
      if (setEquals(enabled, value)) selection = key;
    }
    return [
      SettingsSegmentedButton<bool>(
        title: loc.mode,
        value: _config.reverse,
        values: const [false, true],
        itemTitleBuilder: (value) => value ? loc.modes.reverse : loc.modes.parts,
        onChanged: (value) => _set(_config.copyWith(reverse: value)),
        subtitle: Text(_config.reverse ? loc.modeHelp.reverse : loc.modeHelp.parts),
      ),
      if (_config.reverse) ...[
        SettingsButton(
          name: loc.background,
          subtitle: Text(_describe(_config.background)),
          trailingIcon: const Icon(Icons.chevron_right),
          action: _openStyle,
        ),
        SettingsToggle(
          title: loc.hideWithoutAllowed,
          value: _config.hideWithoutAllowed,
          onChanged: (value) => _set(_config.copyWith(hideWithoutAllowed: value)),
        ),
      ],
      CensorHeader(loc.styleForAll, help: loc.styleForAllHelp),
      CensorPresets(onSelected: _setStyle),
      CensorChoice<String>(
        title: loc.selection,
        value: selection,
        values: _selections.keys.toList(),
        titleOf: (key) => context.censorText('selections.$key'),
        onChanged: (key) => _select(_selections[key]!),
      ),
      for (final group in CensorGroup.values) ...[
        CensorHeader(context.censorText('groups.${group.name}')),
        for (final part in CensorPart.values)
          if (part.group == group) _buildPart(part),
      ],
      if (!_config.reverse) ...[
        CensorHeader(loc.overlapping),
        SettingsToggle(
          title: loc.mergeStyles,
          subtitle: Text(loc.mergeStylesHelp),
          value: _config.mergeStyles,
          onChanged: (value) => _set(_config.copyWith(mergeStyles: value)),
        ),
      ],
    ];
  }

  List<Widget> _buildRecognition() {
    final loc = context.loc.settings.censoring;
    return [
      CensorHeader(loc.recognition),
      CensorChoice(
        title: loc.content,
        help: loc.contentHelp,
        value: _config.content,
        values: CensorContent.values,
        titleOf: (value) => context.censorText('contents.${value.name}'),
        onChanged: (value) => _set(_config.copyWith(content: value)),
      ),
      CensorChoice(
        title: loc.detail,
        help: loc.detailHelp,
        value: _config.detail,
        values: CensorDetail.values,
        titleOf: (value) => context.censorText('details.${value.name}'),
        onChanged: (value) => _set(_config.copyWith(detail: value)),
      ),
      CensorSlider(
        title: loc.sensitivity,
        help: loc.sensitivityHelp,
        value: _config.sensitivity,
        min: 0,
        max: 1,
        divisions: 20,
        labelOf: CensorSlider.percent,
        onChanged: (value) => _set(_config.copyWith(sensitivity: value)),
      ),
      CensorChoice(
        title: loc.faces,
        help: loc.facesHelp,
        value: _config.faces,
        values: CensorFaces.values,
        titleOf: (value) => context.censorText('facesValues.${value.name}'),
        onChanged: (value) => _set(_config.copyWith(faces: value)),
      ),
    ];
  }

  List<Widget> _buildPlaces() {
    final loc = context.loc.settings.censoring;
    return [
      CensorHeader(loc.whereTitle),
      SettingsToggle(
        title: loc.thumbnails,
        subtitle: Text(loc.thumbnailsHelp),
        value: _config.thumbnails,
        onChanged: (value) => _set(_config.copyWith(thumbnails: value)),
      ),
      CensorChoice(
        title: loc.videos,
        help: switch (_config.videos) {
          CensorVideos.live || CensorVideos.strict => context.censorText('videosHelp.${_config.videos.name}'),
          _ => null,
        },
        value: _config.videos,
        values: CensorVideos.values,
        titleOf: (value) => context.censorText('videosValues.${value.name}'),
        onChanged: (value) => _set(_config.copyWith(videos: value)),
      ),
      CensorChoice(
        title: loc.fallback,
        value: _config.fallback,
        values: CensorFallback.values,
        titleOf: (value) => context.censorText('fallbacks.${value.name}'),
        onChanged: (value) => _set(_config.copyWith(fallback: value)),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final loc = context.loc.settings.censoring;
    return PopScope(
      onPopInvokedWithResult: _onPopInvoked,
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        appBar: SettingsAppBar(title: loc.title),
        body: Column(
          children: [
            // Stays visible while something is changed
            if (_config.enabled)
              SizedBox(
                height: (MediaQuery.sizeOf(context).height * 0.28).clamp(120, 280),
                child: Center(
                  child: AspectRatio(
                    aspectRatio: CensorPreview.aspectRatio,
                    child: CensorPreview(config: _config),
                  ),
                ),
              ),
            Expanded(
              child: ListView(
                children: [
                  SettingsToggle(
                    title: loc.enable,
                    subtitle: Text(kIsWeb ? '${loc.enableHelp} ${loc.loadsModels}' : loc.enableHelp),
                    value: _config.enabled,
                    onChanged: (value) => _set(_config.copyWith(enabled: value)),
                  ),
                  if (_config.enabled) ...[
                    ..._buildParts(),
                    ..._buildRecognition(),
                    ..._buildPlaces(),
                    ListTile(
                      leading: const Icon(Icons.info_outline),
                      title: Text(loc.limits),
                    ),
                    SettingsButton(
                      name: loc.resetAll,
                      icon: const Icon(Icons.restore),
                      drawTopBorder: true,
                      action: _reset,
                    ),
                    const SizedBox(height: 24),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
