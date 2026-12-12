import 'package:flutter_test/flutter_test.dart';
import 'package:roj_flutter/core/maps_urls.dart';

void main() {
  test('search and directions follow the Maps URLs format', () {
    expect(mapsSearchUrl(-6.7712, 39.2399).toString(), 'https://www.google.com/maps/search/?api=1&query=-6.7712,39.2399');
    expect(mapsSearchUrl(-6.7712, 39.2399, placeId: 'ChIJx').queryParameters['query_place_id'], 'ChIJx');
    final d = mapsDirectionsUrl(-6.7712, 39.2399);
    expect(d.path, '/maps/dir/');
    expect(d.queryParameters, {'api': '1', 'destination': '-6.7712,39.2399', 'travelmode': 'driving', 'dir_action': 'navigate'});
    expect(mapsDirectionsUrl(1, 2, navigate: false).queryParameters.containsKey('dir_action'), isFalse);
  });
}
