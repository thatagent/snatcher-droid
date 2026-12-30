import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// `transitionsBuilder` of the routes with a viewer.
Widget buildViewerTransition(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  Widget child,
) {
  if (kIsWeb) {
    // Looks similar, but the elements of images can't follow what the one below paints.
    // They aren't visible while fading, so it's short.
    return FadeTransition(
      opacity: animation.drive(CurveTween(curve: const Interval(0, 0.2))),
      child: ScaleTransition(
        scale: animation.drive(Tween<double>(begin: 0.85, end: 1).chain(CurveTween(curve: Curves.fastOutSlowIn))),
        child: child,
      ),
    );
  }

  return const ZoomPageTransitionsBuilder().buildTransitions(
    MaterialPageRoute(
      builder: (_) => const SizedBox.shrink(),
    ), // is not used anywhere, but function requires it to get allowSnapshotting from it
    context,
    animation,
    secondaryAnimation,
    child,
  );
}
