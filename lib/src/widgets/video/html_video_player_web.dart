import 'dart:ui_web' as ui_web;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:video_player_web/video_player_web.dart';
import 'package:web/web.dart' as web;

import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/widgets/image/html_layer_web.dart';

/// Shows the `<video>` elements of the plugin without another canvas, see [HtmlLayerView].
class HtmlVideoPlayer extends VideoPlayerPlugin {
  static void registerWith() => VideoPlayerPlatform.instance = HtmlVideoPlayer();

  final Map<int, web.HTMLElement> _elements = {};

  @override
  Future<int> createWithOptions(VideoCreationOptions options) async {
    final int playerId = await super.createWithOptions(options);
    // The plugin only gives its element to platform views
    final int viewId = platformViewsRegistry.getNextPlatformViewId();
    await SystemChannels.platform_views.invokeMethod<void>('create', {
      'id': viewId,
      'viewType': 'videoPlayer-$playerId',
    });
    final element = ui_web.platformViewRegistry.getViewById(viewId) as web.HTMLElement..remove();
    await SystemChannels.platform_views.invokeMethod<void>('dispose', viewId);
    _elements[playerId] = element;
    return playerId;
  }

  @override
  Future<void> dispose(int playerId) {
    _elements.remove(playerId);
    return super.dispose(playerId);
  }

  @override
  Widget buildView(int playerId) {
    final element = _elements[playerId];
    if (element == null) return const SizedBox.shrink();

    // Replaces `ImageFiltered`, which can't be used around elements
    element.style.filter = SettingsHandler.instance.blurImages ? 'blur(40px)' : '';
    return HtmlLayerView(
      key: ObjectKey(element),
      element: element,
      // above the thumbnail
      elevation: 2,
      backgroundColor: const Color(0xFF000000),
    );
  }
}
