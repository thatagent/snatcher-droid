import 'package:flutter/widgets.dart';

/// Native stub, see `html_image_web.dart` for documentation.
class HtmlImage extends StatelessWidget {
  const HtmlImage(
    this.src, {
    this.fit = BoxFit.contain,
    this.blur = 0,
    this.elevation = 0,
    this.backgroundColor = const Color(0xFF000000),
    this.waitForDecoding = false,
    this.showWhileLoading = false,
    this.isThumbnail = false,
    this.isInGrid = false,
    this.isStill = false,
    this.onLoad,
    this.onError,
    super.key,
  });

  final String src;
  final BoxFit fit;
  final double blur;
  final int elevation;
  final Color backgroundColor;
  final bool waitForDecoding;
  final bool showWhileLoading;
  final bool isThumbnail;
  final bool isInGrid;
  final bool isStill;
  final void Function(Size size)? onLoad;
  final void Function()? onError;

  @override
  Widget build(BuildContext context) => throw UnsupportedError('HtmlImage is only available in browser builds');
}
