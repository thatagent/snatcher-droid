{{flutter_js}}
{{flutter_build_config}}

_flutter.loader.load({
  config: {
    // Draw on the visible canvas in all browsers, like Flutter does it in Safari and Firefox.
    // Otherwise it's drawn after elements behind the canvas moved, see html_layer_web.dart.
    canvasKitForceMultiSurfaceRasterizer: true,
  },
  serviceWorkerSettings: {
    serviceWorkerVersion: {{flutter_service_worker_version}},
  },
});
