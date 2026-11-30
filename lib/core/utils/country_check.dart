import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:geocoding/geocoding.dart' as geo;
import 'package:http/http.dart' as http;

import 'google_geocode.dart';

// A coordinate's 2-letter country code. Google first (cheap country-only
// lookup, google_geocode.dart), then Nominatim — which rate-limits and blocks
// busy networks — then the phone's own geocoder (not on web).
// Returns null if every lookup fails.
Future<String?> countryCodeFromCoordinates(double lat, double lng) async {
  final google = await googleCountryCode(lat, lng);
  if (google != null) return google;
  final osm = await _countryFromNominatim(lat, lng);
  if (osm != null) return osm;
  return (await _placeFromDevice(lat, lng))?.parts['countryCode'];
}

Future<String?> _countryFromNominatim(double lat, double lng) async {
  try {
    final uri = Uri.parse('https://nominatim.openstreetmap.org/reverse').replace(
      queryParameters: {
        'lat': '$lat',
        'lon': '$lng',
        'format': 'json',
        'zoom': '3',
      },
    );
    final res = await http
        .get(uri, headers: {'User-Agent': 'GiggreApp/1.0'})
        .timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final addr = data['address'] as Map<String, dynamic>?;
    final code = addr?['country_code'] as String?;
    return code?.toUpperCase();
  } catch (_) {
    return null;
  }
}

// Reverse-geocodes both points and reports whether they fall in different
// countries. Fails open (returns false) if either point can't be resolved,
// so a geocoding hiccup never blocks a legitimate post.
Future<bool> isDifferentCountry({
  required double lat,
  required double lng,
  required double otherLat,
  required double otherLng,
}) async {
  final results = await Future.wait([
    countryCodeFromCoordinates(lat, lng),
    countryCodeFromCoordinates(otherLat, otherLng),
  ]);
  final countryA = results[0];
  final countryB = results[1];
  if (countryA == null || countryB == null) return false;
  return countryA != countryB;
}

// Where a gig is, broken into parts a worker can search by: country,
// state/province/region, city and ZIP/postal code. Saved on each new gig
// as `place`. Only the parts the lookup returned are kept.
class GigPlace {
  const GigPlace(this.parts);

  // e.g. {country: Philippines, countryCode: PH, region: Metro Manila,
  // city: Makati, postcode: 1226}
  final Map<String, String> parts;

  String? get countryCode => parts['countryCode'];

  // Address keys Nominatim may use for each level, in order of preference.
  static const _keys = {
    'country': ['country'],
    'region': ['region'],
    'state': ['state'],
    'province': ['province'],
    'county': ['county', 'state_district'],
    'city': ['city', 'town', 'municipality', 'village'],
    'postcode': ['postcode'],
  };

  static GigPlace fromNominatim(Map<String, dynamic> addr) {
    final parts = <String, String>{};
    for (final MapEntry(:key, value: sources) in _keys.entries) {
      for (final s in sources) {
        final v = (addr[s] as String?)?.trim();
        if (v != null && v.isNotEmpty) {
          parts[key] = v;
          break;
        }
      }
    }
    final code = (addr['country_code'] as String?)?.toUpperCase();
    if (code != null && code.isNotEmpty) parts['countryCode'] = code;
    return GigPlace(parts);
  }
}

// One reverse-geocode for both the gig's currency (country code) and its
// searchable place parts. Google's Geocoding API first, then Nominatim
// (works on web too); if both fail —
// it rate-limits and times out, notably after the map picker's many
// lookups — the phone's own geocoder (Apple / Google, via the `geocoding`
// plugin; not on web). Null only if both fail.
Future<GigPlace?> placeFromCoordinates(double lat, double lng) async {
  final g = await googleReverseGeocode(lat, lng);
  if (g != null && g.parts.isNotEmpty) return GigPlace(g.parts);
  return await _placeFromNominatim(lat, lng) ?? await _placeFromDevice(lat, lng);
}

Future<GigPlace?> _placeFromDevice(double lat, double lng) async {
  if (kIsWeb) return null;
  try {
    final marks = await geo
        .placemarkFromCoordinates(lat, lng)
        .timeout(const Duration(seconds: 8));
    if (marks.isEmpty) return null;
    final m = marks.first;
    final parts = <String, String>{};
    void put(String key, String? v) {
      final t = v?.trim();
      if (t != null && t.isNotEmpty) parts[key] = t;
    }
    put('country', m.country);
    put('countryCode', m.isoCountryCode?.toUpperCase());
    put('region', m.administrativeArea);
    put('province', m.subAdministrativeArea);
    put('city', m.locality);
    put('postcode', m.postalCode);
    return parts.isEmpty ? null : GigPlace(parts);
  } catch (_) {
    return null;
  }
}

Future<GigPlace?> _placeFromNominatim(double lat, double lng) async {
  try {
    final uri = Uri.parse('https://nominatim.openstreetmap.org/reverse')
        .replace(
          queryParameters: {
            'lat': '$lat',
            'lon': '$lng',
            'format': 'json',
            'addressdetails': '1',
            'accept-language': 'en',
          },
        );
    final res = await http
        .get(uri, headers: {'User-Agent': 'GiggreApp/1.0'})
        .timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final addr = data['address'] as Map<String, dynamic>?;
    if (addr == null) return null;
    return GigPlace.fromNominatim(addr);
  } catch (_) {
    return null;
  }
}
