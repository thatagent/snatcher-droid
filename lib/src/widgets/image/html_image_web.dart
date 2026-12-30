import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/widgets.dart';

import 'package:web/web.dart' as web;

import 'package:lolisnatcher/src/widgets/image/html_layer_web.dart';

/// Shows an image with an `<img>` element.
///
/// Flutter draws images on a canvas, where browser extensions can't find them.
/// The element belongs to the page like on any other site, so they can read it,
/// style it and replace its image.
class HtmlImage extends StatefulWidget {
  const HtmlImage(
    this.src, {
    this.fit = BoxFit.contain,
    this.blur = 0,
    this.elevation = 0,
    this.backgroundColor = const Color(0xFF000000),
    this.waitForDecoding = false,
    this.showWhileLoading = false,
    this.onLoad,
    this.onError,
    super.key,
  });

  /// Has to be a URL which the browser can request by itself, see `WebSupport.mediaUrl`.
  /// Give the widget another key to request the same URL again.
  final String src;

  final BoxFit fit;

  /// Replaces `ImageFiltered`, which has no effect on elements.
  final double blur;

  /// Images with a higher value are above others in the same place.
  final int elevation;

  /// Behind transparent images.
  final Color backgroundColor;

  /// Avoids a short gap, but needs memory for the image in its full size.
  final bool waitForDecoding;

  /// Shows the part which is already loaded, but only above other elements like the thumbnail.
  final bool showWhileLoading;

  /// Called once. Extensions can load something else into the element later.
  final void Function(Size size)? onLoad;

  final void Function()? onError;

  @override
  State<HtmlImage> createState() => _HtmlImageState();
}

class _HtmlImageState extends State<HtmlImage> {
  final web.HTMLImageElement _element = web.HTMLImageElement();

  /// Null until the image is loaded. Nothing is drawn over what's below until then.
  Size? _size;
  bool _isDone = false;

  late final JSFunction _loadListener = ((web.Event _) => unawaited(_onLoad())).toJS;
  late final JSFunction _errorListener = _onError.toJS;

  @override
  void initState() {
    super.initState();
    _element
      ..alt = ''
      ..draggable = false
      ..decoding = 'async'
      // Many sites refuse images embedded by others. The server needs it to
      // recognize the page.
      ..referrerPolicy = 'same-origin'
      ..addEventListener('load', _loadListener)
      ..addEventListener('error', _errorListener);
    _updateStyle();
    _element.src = widget.src;
  }

  void _updateStyle() {
    _element.style
      ..objectFit = widget.fit == BoxFit.cover ? 'cover' : 'contain'
      ..filter = widget.blur > 0 ? 'blur(${widget.blur}px)' : '';
  }

  /// Also called when an extension replaces the image.
  Future<void> _onLoad() async {
    if (widget.waitForDecoding) {
      try {
        await _element.decode().toDart;
      } catch (_) {
        // Replaced or removed in the meantime
      }
    }
    if (!mounted) return;

    final size = Size(_element.naturalWidth.toDouble(), _element.naturalHeight.toDouble());
    if (_size != size) setState(() => _size = size);
    if (_isDone) return;

    _isDone = true;
    widget.onLoad?.call(size);
  }

  void _onError(web.Event _) {
    if (_isDone || !mounted) return;

    _isDone = true;
    widget.onError?.call();
  }

  @override
  void didUpdateWidget(HtmlImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fit != widget.fit || oldWidget.blur != widget.blur) _updateStyle();
    if (oldWidget.src != widget.src) {
      _isDone = false;
      _element.src = widget.src;
    }
  }

  @override
  void dispose() {
    _element
      ..removeEventListener('load', _loadListener)
      ..removeEventListener('error', _errorListener);
    // Removed elements would continue to load.
    if (!_isDone) _element.removeAttribute('src');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return HtmlLayerView(
      element: _element,
      isVisible: _size != null,
      isVisibleBelow: widget.showWhileLoading,
      contentSize: _size,
      fit: widget.fit,
      elevation: widget.elevation,
      backgroundColor: widget.backgroundColor,
    );
  }
}
