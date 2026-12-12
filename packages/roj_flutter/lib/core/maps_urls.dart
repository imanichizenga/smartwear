/// Maps §6 — Maps URLs (developers.google.com/maps/documentation/urls): the universal, cross-platform links for
/// sharing a place and opening external navigation. No API key; they open the Google Maps app when installed.
library;

const _base = 'https://www.google.com/maps';

String _ll(double lat, double lng) => '${_trim(lat)},${_trim(lng)}';
String _trim(double v) => v.toStringAsFixed(6).replaceFirst(RegExp(r'\.?0+$'), '');
String _q(Map<String, String> p) => p.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value).replaceAll('%2C', ',')}').join('&');

/// A place on the map ("query" is the coordinates; a place ID, when known, picks the exact listing).
Uri mapsSearchUrl(double lat, double lng, {String? placeId}) => Uri.parse('$_base/search/?${_q({
      'api': '1',
      'query': _ll(lat, lng),
      if (placeId != null && placeId.isNotEmpty) 'query_place_id': placeId,
    })}');

/// Directions to a point, starting navigation straight away. Driving: Google offers no two-wheeler mode in Tanzania.
Uri mapsDirectionsUrl(double lat, double lng, {String? placeId, String travelMode = 'driving', bool navigate = true}) => Uri.parse('$_base/dir/?${_q({
      'api': '1',
      'destination': _ll(lat, lng),
      if (placeId != null && placeId.isNotEmpty) 'destination_place_id': placeId,
      'travelmode': travelMode,
      if (navigate) 'dir_action': 'navigate',
    })}');
