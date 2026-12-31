import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/widgets.dart';

import 'package:web/web.dart' as web;

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_protocol_web.dart';
import 'package:lolisnatcher/src/censor/censor_service_web.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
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
    this.isThumbnail = false,
    this.isInGrid = false,
    this.isStill = false,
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

  /// Small images are censored faster.
  final bool isThumbnail;

  /// Whether `CensorConfig.thumbnails` decides if the image is censored.
  final bool isInGrid;

  /// Shows only the first picture of animations. Only works for censored images.
  final bool isStill;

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

  CensorJob? _censorJob;
  late final StreamSubscription<CensorConfig> _censorListener;

  /// CSS filter for images which can't be checked.
  String _coverFilter = '';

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
    _censorListener = SettingsHandler.instance.censoring.listen((_) => _onCensoringChanged());
    _updateStyle();
    _load();
  }

  void _updateStyle() {
    _element.style
      ..objectFit = widget.fit == BoxFit.cover ? 'cover' : 'contain'
      ..filter = [if (widget.blur > 0) 'blur(${widget.blur}px)', if (_coverFilter.isNotEmpty) _coverFilter].join(' ');
  }

  void _load() {
    _censorJob?.cancel();
    _censorJob = null;
    _coverFilter = '';
    final config = CensorService.config;
    if (!config.enabled || (widget.isInGrid && !config.thumbnails)) {
      _updateStyle();
      _element.src = widget.src;
      return;
    }

    final job = _censorJob = CensorService.instance.censorImage(
      widget.src,
      isThumbnail: widget.isThumbnail,
      isInGrid: widget.isInGrid,
      isStill: widget.isStill,
    );
    unawaited(job.result.then((result) => _onCensored(job, result)));
  }

  void _onCensored(CensorJob job, CensorResult result) {
    if (!mounted || job != _censorJob) return;

    if (result.status == CensorAnswerStatus.missing) return _onError(null);
    if (result.status == CensorAnswerStatus.failed) {
      _coverFilter = switch (CensorService.config.fallback) {
        CensorFallback.blur => 'blur(40px)',
        CensorFallback.hide => 'brightness(0)',
        CensorFallback.show => '',
      };
    }
    _updateStyle();
    _element.src = result.file?.url ?? widget.src;
  }

  void _onCensoringChanged() {
    if (!mounted) return;

    // Closes the hole, what's visible now could be something that shouldn't
    setState(() => _size = null);
    _element.removeAttribute('src');
    _load();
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
    // Without a source after the settings changed
    if (!mounted || _element.naturalWidth == 0) return;

    final size = Size(_element.naturalWidth.toDouble(), _element.naturalHeight.toDouble());
    if (_size != size) setState(() => _size = size);
    if (_isDone) return;

    _isDone = true;
    widget.onLoad?.call(size);
  }

  void _onError(web.Event? _) {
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
      _load();
    }
  }

  @override
  void dispose() {
    unawaited(_censorListener.cancel());
    _censorJob?.cancel();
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
