import 'package:flutter_test/flutter_test.dart';
import 'package:roj_flutter/ui/sw_map.dart';

void main() {
  tearDown(() => devTilesForTest = false);

  test('simulation renders OSM tiles only where dev tiles are allowed', () {
    devTilesForTest = true; // debug build under test, opted in
    expect(mapRendererFor('simulation'), MapRenderer.osm);
  });

  test('without dev tiles, simulation falls back to the plan view (never OSM)', () {
    devTilesForTest = false;
    expect(mapRendererFor('simulation'), MapRenderer.plan);
  });

  test('google provider never uses OSM tiles', () {
    devTilesForTest = true;
    expect(mapRendererFor('google'), isNot(MapRenderer.osm));
    expect(mapRendererFor(null), isNot(MapRenderer.osm));
  });
}
