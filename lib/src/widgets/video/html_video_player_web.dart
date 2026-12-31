import 'dart:ui_web' as ui_web;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:video_player_web/video_player_web.dart';
import 'package:web/web.dart' as web;

import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/widgets/image/html_layer_web.dart';
import 'package:lolisnatcher/src/widgets/video/html_video_censor_web.dart';

/// Shows the `<video>` elements of the plugin without another canvas, see [HtmlLayerView].
class HtmlVideoPlayer extends VideoPlayerPlugin {
  static void registerWith() => VideoPlayerPlatform.instance = HtmlVideoPlayer();

  final Map<int, HtmlVideoCensor> _videos = {};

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
    _videos[playerId] = HtmlVideoCensor(element);
    return playerId;
  }

  @override
  Future<void> dispose(int playerId) {
    _videos.remove(playerId)?.dispose();
    return super.dispose(playerId);
  }

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {
    // The plugin does the same
    assert(speed > 0, 'The speed has to be positive');
    _videos[playerId]?.speed = speed;
  }

  @override
  Widget buildView(int playerId) {
    final video = _videos[playerId];
    if (video == null) return const SizedBox.shrink();

    // Replaces `ImageFiltered`, which can't be used around elements
    video.isBlurred = SettingsHandler.instance.blurImages;
    return HtmlLayerView(
      key: ObjectKey(video),
      element: video.root,
      // above the thumbnail
      elevation: 2,
      backgroundColor: const Color(0xFF000000),
    );
  }
}
