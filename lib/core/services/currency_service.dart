import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:geolocator/geolocator.dart';
import '../utils/country_check.dart';
import '../utils/currency_formatter.dart';
import '../utils/location_fallback.dart';

class CurrencyService {
  // Detect the device's current currency code via GPS → reverse-geocode.
  // Returns 'PHP' for the Philippines, 'USD' for everything else.
  // Returns null if detection is unavailable (permission denied, GPS error),
  // so callers can distinguish "couldn't detect" from a real 'PHP' result.
  // [onPosition] reports the raw GPS fix back to the caller (e.g. so it can
  // be cached for other screens, like the gig map, to reuse as an instant
  // initial center instead of each doing their own separate GPS wait).
  // [onCountry] reports the detected 2-letter ISO country code.
  static Future<String?> detectCurrency({
    void Function(double lat, double lng)? onPosition,
    void Function(String countryCode)? onCountry,
  }) async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return null;
      LocationPermission permission = await Geolocator.checkPermission();
      // Unlike other Geolocator call sites, this one can run before the user
      // has ever been prompted (e.g. right after signup) — checkPermission()
      // alone returns `denied` for "never asked" and would otherwise make
      // detection silently no-op forever instead of prompting.
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return null;
      }
      // Only the country matters here, so a last-known fix from today is
      // fine when a fresh one doesn't come within 10 s (indoors, emulators,
      // GPS just switched on).
      final pos = await currentPositionOrLastKnown(
        accuracy: LocationAccuracy.low,
        timeLimit: const Duration(seconds: 10),
        maxAge: const Duration(days: 1),
      );
      onPosition?.call(pos.latitude, pos.longitude);
      // Reverse geocoding can fail offline or when the lookup services are
      // down; the two markets are easy to tell apart by coordinates.
      final countryCode =
          await countryCodeFromCoordinates(pos.latitude, pos.longitude) ??
          _countryByCoords(pos.latitude, pos.longitude);
      if (countryCode == null) return null;
      onCountry?.call(countryCode);
      return CurrencyFormatter.countryToCurrency(countryCode);
    } catch (_) {
      return null;
    }
  }

  // Philippines (Sabah carved out) or the United States (lower 48, Alaska,
  // Hawaii) by rough bounding boxes; null elsewhere.
  static String? _countryByCoords(double lat, double lng) {
    if (lat == 0 && lng == 0) return null;
    final ph = lat >= 4.2 && lat <= 21.5 && lng >= 116.0 && lng <= 127.0 &&
        !(lat < 7.4 && lng < 119.3);
    if (ph) return 'PH';
    final lower48 = lat >= 24.4 && lat <= 49.4 && lng >= -125.0 && lng <= -66.9;
    final alaska = lat >= 51.0 && lat <= 71.5 && lng >= -170.0 && lng <= -129.9;
    final hawaii = lat >= 18.8 && lat <= 22.3 && lng >= -160.3 && lng <= -154.7;
    return lower48 || alaska || hawaii ? 'US' : null;
  }

  // Called once per session on login. Detects the device's current country and
  // updates Firestore if the currency has changed (e.g. user moved countries).
  // Falls back to the stored value when detection is unavailable, or 'USD' on
  // first use with no stored value. [onDetectionFailed] fires only when
  // there's no stored value to fall back on either — i.e. a brand new
  // account silently stuck on the 'USD' default with no way to know why —
  // so the caller can surface that and offer a manual retry.
  static Future<String> initForUser(
    String uid,
    Map<String, dynamic> userDoc, {
    void Function(double lat, double lng)? onPosition,
    void Function(String countryCode)? onCountry,
    void Function()? onDetectionFailed,
  }) async {
    final existing = userDoc['currencyCode'] as String?;
    final existingCountry = userDoc['countryCode'] as String?;
    String? detectedCountry;
    final detected = await detectCurrency(
      onPosition: onPosition,
      onCountry: (code) {
        detectedCountry = code;
        onCountry?.call(code);
      },
    );

    if (detected == null) {
      if (existing == null) onDetectionFailed?.call();
      return existing ?? 'USD';
    }

    if (detected != existing || detectedCountry != existingCountry) {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .update({
        'currencyCode': detected,
        if (detectedCountry != null) 'countryCode': detectedCountry,
      });
    }
    return detected;
  }
}
