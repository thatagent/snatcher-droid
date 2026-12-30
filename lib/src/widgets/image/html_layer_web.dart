import 'dart:js_interop';
import 'dart:math';

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'package:web/web.dart' as web;

/// Shows an element of the page.
///
/// Flutter's `HtmlElementView` needs another canvas for everything above it and
/// several clipped elements around each one. Every canvas has the size of the
/// screen, and Safari and Firefox use a WebGL context for each of them, which is
/// slow and uses enough memory for iOS to close the page.
///
/// Here all elements are behind the only canvas, which has a hole for each of
/// them. The app can draw over them and clip them like anything else, but they
/// aren't visible while a parent uses `saveLayer`, i.e. with an opacity between 0
/// and 1, `ImageFiltered` or `ShaderMask`.
class HtmlLayerView extends StatefulWidget {
  const HtmlLayerView({
    required this.element,
    this.isVisible = true,
    this.isVisibleBelow = false,
    this.contentSize,
    this.fit = BoxFit.fill,
    this.elevation = 0,
    this.backgroundColor,
    super.key,
  });

  /// Has to stay the same.
  final web.HTMLElement element;

  /// Whether there is a hole.
  final bool isVisible;

  /// Shows the element in the holes of elements below while there is none for it.
  final bool isVisibleBelow;

  /// Used with [fit] to find the part of the element which isn't empty.
  final Size? contentSize;

  final BoxFit fit;

  /// Order of the elements in a route.
  final int elevation;

  /// Behind transparent parts of the element.
  final Color? backgroundColor;

  @override
  State<HtmlLayerView> createState() => _HtmlLayerViewState();
}

class _HtmlLayerViewState extends State<HtmlLayerView> {
  late final _LayerItem _item = _LayerItem(widget.element);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _update();
  }

  @override
  void didUpdateWidget(HtmlLayerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  void _update() {
    final color = widget.isVisible ? widget.backgroundColor : null;
    _item
      ..setOrder(_HtmlLayer.orderOf(ModalRoute.of(context)) + widget.elevation)
      ..setBackground(color == null ? '' : '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}');
  }

  @override
  void dispose() {
    _item.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _Hole(
      item: _item,
      isOpen: widget.isVisible,
      isShown: widget.isVisible || widget.isVisibleBelow,
      contentSize: widget.contentSize,
      fit: widget.fit,
    );
  }
}

class _Hole extends LeafRenderObjectWidget {
  const _Hole({
    required this.item,
    required this.isOpen,
    required this.isShown,
    required this.contentSize,
    required this.fit,
  });

  final _LayerItem item;
  final bool isOpen, isShown;
  final Size? contentSize;
  final BoxFit fit;

  @override
  _RenderHole createRenderObject(BuildContext context) => _RenderHole(item, isOpen, isShown, contentSize, fit);

  @override
  void updateRenderObject(BuildContext context, _RenderHole renderObject) {
    renderObject.update(isOpen, isShown, contentSize, fit);
  }
}

class _RenderHole extends RenderBox {
  _RenderHole(this._item, this._isOpen, this._isShown, this._contentSize, this._fit);

  final _LayerItem _item;
  bool _isOpen, _isShown;
  Size? _contentSize;
  BoxFit _fit;

  void update(bool isOpen, bool isShown, Size? contentSize, BoxFit fit) {
    if (_isOpen == isOpen && _isShown == isShown && _contentSize == contentSize && _fit == fit) return;

    _isOpen = isOpen;
    _isShown = isShown;
    _contentSize = contentSize;
    _fit = fit;
    markNeedsPaint();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTestSelf(Offset position) => _isOpen;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _HtmlLayer.instance.holes.add(this);
  }

  @override
  void detach() {
    _HtmlLayer.instance.holes.remove(this);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_isOpen || size.isEmpty) return;

    Rect rect = Offset.zero & size;
    final contentSize = _contentSize;
    if (contentSize != null && !contentSize.isEmpty) {
      rect = Alignment.center.inscribe(applyBoxFit(_fit, contentSize, size).destination, rect);
    }
    context.canvas.drawRect(rect.shift(offset), Paint()..blendMode = BlendMode.clear);
  }

  /// Puts the element where this was painted. Parents which moved didn't necessarily paint this again.
  void moveElement(Rect screen) {
    if (!_isShown || !hasSize || size.isEmpty) return _item.hide();

    final path = <RenderObject>[this];
    for (RenderObject? parent = this.parent; parent != null; parent = parent.parent) {
      final child = path.last;
      // Skipped by a parent, i.e. because its opacity is 0
      if (!parent.paintsChild(child)) return _item.hide();
      // Has no hole, but would be visible in the ones of a page below
      final double opacity = switch (parent) {
        RenderOpacity(:final opacity) => opacity,
        RenderAnimatedOpacityMixin(:final opacity) => opacity.value,
        _ => 1,
      };
      if (opacity < 1) return _item.hide();
      // Overlays don't paint what's behind an opaque route
      if (parent is ContainerRenderObjectMixin<RenderBox, StackParentData>) {
        bool isIncluded = false;
        parent.visitChildrenForSemantics((c) => isIncluded = isIncluded || identical(c, child));
        if (!isIncluded) return _item.hide();
      }
      path.add(parent);
    }

    // The root would convert it to physical pixels
    final matrix = Matrix4.identity();
    Rect clip = screen;
    for (int i = path.length - 2; i > 0; i--) {
      final parentClip = path[i].describeApproximatePaintClip(path[i - 1]);
      if (parentClip != null) clip = clip.intersect(MatrixUtils.transformRect(matrix, parentClip));
      path[i].applyPaintTransform(path[i - 1], matrix);
    }

    // The canvas has no hole where this is clipped, but there can be the one of another element
    final rect = MatrixUtils.transformRect(matrix, Offset.zero & size);
    final onScreen = rect.intersect(screen);
    Rect? localClip;
    if (!onScreen.isEmpty && onScreen.intersect(clip) != onScreen) {
      final inverse = Matrix4.tryInvert(matrix);
      if (inverse == null) return _item.hide();
      // Not hidden if nothing is left, so that the next page of the viewer is decoded before it's opened
      localClip = clip.isEmpty ? Rect.zero : MatrixUtils.transformRect(inverse, clip);
    }
    _item.show(size, matrix, localClip);
  }
}

/// The parent of an element, so it keeps its place if an extension wraps or
/// replaces the element.
class _LayerItem {
  _LayerItem(this._element) {
    // Touch screens would show a menu on a long tap, which the app uses
    _element.style
      ..setProperty('-webkit-touch-callout', 'none')
      ..setProperty('-webkit-user-drag', 'none')
      ..setProperty('-webkit-user-select', 'none')
      ..setProperty('user-select', 'none')
      ..touchAction = 'none'
      ..display = 'block'
      ..width = '100%'
      ..height = '100%';
    _parent.style
      ..position = 'absolute'
      ..left = '0'
      ..top = '0'
      ..transformOrigin = '0 0'
      // Otherwise browsers draw all elements again when one of them moves
      ..willChange = 'transform'
      // Big images are decoded after they are loaded, keep showing what's below until then
      ..transition = 'background-color 0s 0.4s'
      ..pointerEvents = 'auto'
      ..display = 'none';
    _parent.append(_element);
    _HtmlLayer.instance
      ..root.append(_parent)
      ..items.add(this);
  }

  final web.HTMLElement _element;
  final _parent = web.HTMLDivElement();
  bool _isHidden = true;
  int? _order;
  String _background = '', _transform = '', _clip = '';
  Size? _size;

  void setOrder(int order) {
    if (_order == order) return;

    _order = order;
    _parent.style.zIndex = '$order';
  }

  void setBackground(String color) {
    if (_background == color) return;

    _background = color;
    _parent.style.backgroundColor = color;
  }

  void show(Size size, Matrix4 matrix, Rect? clip) {
    if (_isHidden) {
      _isHidden = false;
      _parent.style.display = 'block';
    }
    if (_size != size) {
      _size = size;
      _parent.style
        ..width = '${size.width}px'
        ..height = '${size.height}px';
    }

    final m = matrix.storage;
    final transform = 'matrix(${[m[0], m[1], m[4], m[5], m[12], m[13]].map((v) => v.toStringAsFixed(4)).join(',')})';
    if (_transform != transform) {
      _transform = transform;
      _parent.style.transform = transform;
    }

    final insets = clip == null
        ? null
        : [
            clip.top,
            size.width - clip.right,
            size.height - clip.bottom,
            clip.left,
          ].map((v) => max(0, v).toStringAsFixed(2));
    final clipPath = insets == null ? '' : 'inset(${insets.map((v) => '${v}px').join(' ')})';
    if (_clip != clipPath) {
      _clip = clipPath;
      _parent.style.clipPath = clipPath;
    }
  }

  void hide() {
    if (_isHidden) return;

    _isHidden = true;
    _parent.style.display = 'none';
  }

  void dispose() {
    hide();
    final items = _HtmlLayer.instance.items..remove(this);
    // Fullscreen videos use the element of the page below
    final previous = items.where((item) => item._element == _element).lastOrNull;
    if (previous != null && previous._parent != _element.parentElement) previous._parent.append(_element);
    _HtmlLayer.instance.removeLater(_parent);
  }
}

class _HtmlLayer {
  _HtmlLayer._() {
    root.style
      ..position = 'absolute'
      ..inset = '0'
      ..overflow = 'hidden'
      ..zIndex = '0'
      ..pointerEvents = 'none';
    // The canvas is a later sibling, so it's above
    (web.document.querySelector('flutter-view') ?? web.document.body!).prepend(root);

    for (final type in const ['pointerdown', 'pointerup', 'pointercancel']) {
      web.window.addEventListener(type, _onPointer.toJS, web.AddEventListenerOptions(capture: true, passive: true));
    }
    root.addEventListener('contextmenu', _onContextMenu.toJS);

    // Runs after all widgets were laid out, and before the browser shows the frame
    SchedulerBinding.instance.addPersistentFrameCallback((_) {
      final view = WidgetsBinding.instance.platformDispatcher.views.first;
      final screen = Offset.zero & (view.physicalSize / view.devicePixelRatio);
      for (final hole in holes) {
        hole.moveElement(screen);
      }
    });
  }

  static final _HtmlLayer instance = _HtmlLayer._();

  final root = web.HTMLDivElement();
  final Set<_RenderHole> holes = {};
  final Set<_LayerItem> items = {};

  final Set<int> _touches = {};
  final List<web.HTMLElement> _removed = [];
  bool _isTouch = false;

  static final _routeOrders = Expando<int>();
  static int _routeCount = 0;

  /// Routes with images are always opened above the previous ones. Hero animations
  /// aren't part of a route and are above all of them.
  static int orderOf(ModalRoute<Object?>? route) {
    if (route == null) return 1 << 30;
    return (_routeOrders[route] ??= ++_routeCount) * 10;
  }

  void _onPointer(web.PointerEvent event) {
    _isTouch = event.pointerType == 'touch';
    if (!_isTouch) return;

    if (event.type == 'pointerdown') {
      _touches.add(event.pointerId);
      return;
    }
    _touches.remove(event.pointerId);
    if (_touches.isEmpty && _removed.isNotEmpty) {
      final removed = [..._removed];
      _removed.clear();
      // The app still has to receive this event
      Future.delayed(Duration.zero, () {
        for (final element in removed) {
          element.remove();
        }
      });
    }
  }

  void _onContextMenu(web.Event event) {
    if (_isTouch) event.preventDefault();
  }

  /// The app wouldn't receive the rest of a touch if its element was gone.
  void removeLater(web.HTMLElement element) {
    if (_touches.isEmpty) {
      element.remove();
    } else {
      _removed.add(element);
    }
  }
}
