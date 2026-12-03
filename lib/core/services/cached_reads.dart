import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Reads of content that rarely changes (Giggre Updates, carousel, skills
/// list, GSIN lists), answered from the copy Firestore already keeps on the
/// phone when the last server read for [key] is younger than [maxAge].
/// Older than that, or [force] (pull to refresh), it asks the server and
/// remembers when. Offline or on a server error it falls back to the phone
/// copy. Saves time on open and Firestore reads.
class CachedReads {
  CachedReads._();

  static const _prefix = 'cached_read_at_';
  static const _serverTimeout = Duration(seconds: 10);

  // Durations used across the app, in one place.
  static const updatesMaxAge = Duration(minutes: 15);
  static const carouselMaxAge = Duration(minutes: 30);
  static const referenceMaxAge = Duration(hours: 6); // skills, GSIN

  static Future<bool> _fresh(String key, Duration maxAge) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final at = prefs.getInt('$_prefix$key');
      if (at == null) return false;
      return DateTime.now().millisecondsSinceEpoch - at < maxAge.inMilliseconds;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _markFetched(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('$_prefix$key', DateTime.now().millisecondsSinceEpoch);
    } catch (_) {}
  }

  /// [query].get(), cache-first while fresh.
  static Future<QuerySnapshot<T>> query<T>(
    Query<T> query, {
    required String key,
    required Duration maxAge,
    bool force = false,
  }) async {
    if (!force && await _fresh(key, maxAge)) {
      try {
        final cached = await query.get(const GetOptions(source: Source.cache));
        // An empty cache result can just mean the copy was cleared.
        if (cached.docs.isNotEmpty) return cached;
      } catch (_) {}
    }
    try {
      final snap = await query
          .get(const GetOptions(source: Source.server))
          .timeout(_serverTimeout);
      unawaited(_markFetched(key));
      return snap;
    } catch (_) {
      // Offline / server error: whatever the phone has (may be empty).
      return query.get(const GetOptions(source: Source.cache));
    }
  }

  /// [ref].get(), cache-first while fresh.
  static Future<DocumentSnapshot<T>> doc<T>(
    DocumentReference<T> ref, {
    required String key,
    required Duration maxAge,
    bool force = false,
  }) async {
    if (!force && await _fresh(key, maxAge)) {
      try {
        final cached = await ref.get(const GetOptions(source: Source.cache));
        if (cached.exists) return cached;
      } catch (_) {}
    }
    try {
      final snap = await ref
          .get(const GetOptions(source: Source.server))
          .timeout(_serverTimeout);
      unawaited(_markFetched(key));
      return snap;
    } catch (_) {
      return ref.get(const GetOptions(source: Source.cache));
    }
  }
}
