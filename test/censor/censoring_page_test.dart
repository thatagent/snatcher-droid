import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/pages/settings/censoring_style_page.dart';
import 'package:lolisnatcher/src/widgets/censor/censor_preview.dart';

void main() {
  testWidgets('every part can have its own style', (tester) async {
    SettingsHandler.register();
    tester.view
      ..physicalSize = const Size(412, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // The app bar has an assertion which isn't true with the font size of this test, see MarqueeText
    final onError = FlutterError.onError;
    FlutterError.onError = (details) {
      if (!details.exceptionAsString().contains('stepGranularity')) onError?.call(details);
    };
    addTearDown(() => FlutterError.onError = onError);

    CensorConfig config = const CensorConfig(enabled: true);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: CensoringStylePage(
            config: config,
            part: CensorPart.femaleGenitals,
            onChanged: (value) => config = value,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CensorPreview), findsWidgets);

    final texts = LocaleSettings.currentLocale.translations.settings.censoring;
    final before = config.part(CensorPart.face).style;
    await tester.tap(find.text(texts.effects.solid).first);
    await tester.pumpAndSettle();
    expect(config.part(CensorPart.femaleGenitals).style.effect, CensorEffect.solid);
    expect(config.part(CensorPart.face).style.effect, before.effect);
    FlutterError.onError = onError;
  });
}
