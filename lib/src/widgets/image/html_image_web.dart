import 'dart:js_interop';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'package:web/web.dart' as web;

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

  /// Called once. Extensions can load something else into the element later.
  final void Function(Size size)? onLoad;

  final void Function()? onError;

  @override
  State<HtmlImage> createState() => _HtmlImageState();
}

class _HtmlImageState extends State<HtmlImage> {
  /// Touch screens show the browser's menu on a long tap, which the app uses.
  static final bool _hasMouse = web.window.matchMedia('(hover: hover) and (pointer: fine)').matches;

  web.HTMLImageElement? _element;
  bool _isDone = false;

  late final JSFunction _loadListener = _onLoad.toJS;
  late final JSFunction _errorListener = _onError.toJS;

  void _onCreated(Object element) {
    if (!mounted) return;

    _element = (element as web.HTMLImageElement)
      ..alt = ''
      ..draggable = false
      ..decoding = 'async'
      // Many sites refuse images embedded by others. The server needs it to
      // recognize the page.
      ..referrerPolicy = 'same-origin'
      ..addEventListener('load', _loadListener)
      ..addEventListener('error', _errorListener);
    _element!.style
      ..width = '100%'
      ..height = '100%'
      ..pointerEvents = _hasMouse ? 'auto' : 'none';
    _updateStyle();
    _element!.src = widget.src;
  }

  void _updateStyle() {
    _element?.style
      ?..objectFit = widget.fit == BoxFit.cover ? 'cover' : 'contain'
      ..filter = widget.blur > 0 ? 'blur(${widget.blur}px)' : '';
  }

  void _onLoad(web.Event _) {
    final element = _element;
    if (_isDone || element == null) return;

    _isDone = true;
    widget.onLoad?.call(Size(element.naturalWidth.toDouble(), element.naturalHeight.toDouble()));
  }

  void _onError(web.Event _) {
    if (_isDone) return;

    _isDone = true;
    widget.onError?.call();
  }

  @override
  void didUpdateWidget(HtmlImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fit != widget.fit || oldWidget.blur != widget.blur) _updateStyle();
    if (oldWidget.src != widget.src) {
      _isDone = false;
      _element?.src = widget.src;
    }
  }

  @override
  void dispose() {
    _element
      ?..removeEventListener('load', _loadListener)
      ..removeEventListener('error', _errorListener);
    // Removed elements would continue to load.
    if (!_isDone) _element?.removeAttribute('src');
    _element = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView.fromTagName(
      tagName: 'img',
      onElementCreated: _onCreated,
      hitTestBehavior: PlatformViewHitTestBehavior.transparent,
    );
  }
}
