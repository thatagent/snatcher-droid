import 'package:flutter/widgets.dart';

/// Native stub, see `html_image_web.dart` for documentation.
class HtmlImage extends StatelessWidget {
  const HtmlImage(
    this.src, {
    this.fit = BoxFit.contain,
    this.blur = 0,
    this.onLoad,
    this.onError,
    super.key,
  });

  final String src;
  final BoxFit fit;
  final double blur;
  final void Function(Size size)? onLoad;
  final void Function()? onError;

  @override
  Widget build(BuildContext context) => throw UnsupportedError('HtmlImage is only available in browser builds');
}
