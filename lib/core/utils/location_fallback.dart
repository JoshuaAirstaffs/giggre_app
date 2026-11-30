import 'package:geolocator/geolocator.dart';

/// The phone's current position, or — when a fresh fix doesn't come in time
/// (weak GPS indoors, a stuck simulator) — the last position it knew.
/// Throws only when there's neither, so callers keep their own error message
/// for that case.
///
/// Last-known positions older than [maxAge] are ignored (default 30 min), so
/// a stale spot from another town is never used.
Future<Position> currentPositionOrLastKnown({
  LocationAccuracy accuracy = LocationAccuracy.high,
  Duration timeLimit = const Duration(seconds: 15),
  Duration maxAge = const Duration(minutes: 30),
}) async {
  Object? error;
  try {
    return await Geolocator.getCurrentPosition(
      locationSettings: LocationSettings(accuracy: accuracy, timeLimit: timeLimit),
    );
  } catch (e) {
    error = e;
  }
  try {
    final last = await Geolocator.getLastKnownPosition();
    if (last != null && DateTime.now().difference(last.timestamp) <= maxAge) {
      return last;
    }
  } catch (_) {}
  throw error;
}
