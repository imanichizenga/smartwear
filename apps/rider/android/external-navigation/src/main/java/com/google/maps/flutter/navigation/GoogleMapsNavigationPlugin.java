package com.google.maps.flutter.navigation;

import io.flutter.embedding.engine.plugins.FlutterPlugin;

/** Registration target for MAPS_ONLY builds. Dart opens directions via url_launcher. */
public final class GoogleMapsNavigationPlugin implements FlutterPlugin {
    @Override public void onAttachedToEngine(FlutterPluginBinding binding) {}
    @Override public void onDetachedFromEngine(FlutterPluginBinding binding) {}
}
