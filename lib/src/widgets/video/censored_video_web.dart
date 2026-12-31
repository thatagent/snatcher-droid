import 'package:flutter/widgets.dart';

import 'package:video_player/video_player.dart';

/// Browsers show elements instead, see `HtmlVideoPlayer`.
class CensoredVideo extends StatelessWidget {
  const CensoredVideo({
    required this.controller,
    required this.url,
    required this.child,
    super.key,
  });

  final VideoPlayerController controller;
  final String url;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
