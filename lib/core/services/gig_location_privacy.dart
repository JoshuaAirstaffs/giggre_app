import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../utils/gig_area.dart';
import '../utils/gig_route.dart';

/// Gig location privacy.
///
/// The public gig doc (readable by every signed-in user) only holds a
/// location rounded to about 1 km and the area name ("Makati, Metro
/// Manila"). The exact pin, full address and drop-off live in
/// `{collection}/{gigId}/private/location`, readable by the host, admins and
/// workers whose request the host approved (see firestore.rules, "Gig
/// location privacy").
///
/// A worker on the gig asks with [request]; the host answers with [decide].
class GigLocationPrivacy {
  GigLocationPrivacy._();

  /// Set on public gig docs whose location is the rounded one.
  static const precisionField = 'locationPrecision';

  // ── On / off switch ────────────────────────────────────────────────────
  // general_config/location_privacy { enabled: bool }, toggled from the
  // admin App Update page. Off (or missing) = new gigs keep their exact
  // public location, as before this feature — so app versions without it
  // (3.0.11 and older) keep working until most users have updated.
  // Edits keep the mode the gig was posted with (see edit_gig.dart).
  static bool? _enabled;
  static DateTime? _enabledReadAt;

  /// Whether new gigs get the ~1 km public location. Re-read at most every
  /// 5 minutes; on a read error the last value (or off) is used.
  static Future<bool> isEnabled() async {
    final at = _enabledReadAt;
    if (_enabled != null && at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 5)) {
      return _enabled!;
    }
    try {
      final snap = await _db
          .collection('general_config')
          .doc('location_privacy')
          .get()
          .timeout(const Duration(seconds: 8));
      _enabled = snap.data()?['enabled'] == true;
      _enabledReadAt = DateTime.now();
    } catch (_) {
      _enabled ??= false;
    }
    return _enabled!;
  }

  // Parts of a saved place that name the area, never the street.
  static const _areaPlaceKeys = {
    'city',
    'province',
    'state',
    'region',
    'county',
    'country',
    'countryCode',
  };

  // Fields that move to the private doc.
  static const _exactFields = [
    'location',
    'address',
    'place',
    kDropoffLocationField,
    kDropoffAddressField,
    kDropoffPlaceField,
  ];

  static FirebaseFirestore get _db => FirebaseFirestore.instance;

  static DocumentReference<Map<String, dynamic>> privateRef(
    String collection,
    String gigId,
  ) => _db
      .collection(collection)
      .doc(gigId)
      .collection('private')
      .doc('location');

  static DocumentReference<Map<String, dynamic>> requestRef(
    String collection,
    String gigId,
    String workerId,
  ) => _db
      .collection(collection)
      .doc(gigId)
      .collection('location_requests')
      .doc(workerId);

  /// [p] rounded to a ~1 km grid cell, then nudged inside the cell by an
  /// amount fixed per [seed] (the gig id), so two gigs in the same cell
  /// don't stack on one pin and repeated reads can't be averaged out.
  static GeoPoint approxPoint(GeoPoint p, String seed) {
    final (lat, lng) = approximateCoords(p.latitude, p.longitude);
    var h = 17;
    for (final c in seed.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    final dLat = ((h % 1000) / 1000 - 0.5) * 0.006;
    final dLng = (((h ~/ 1000) % 1000) / 1000 - 0.5) * 0.006;
    return GeoPoint(lat + dLat, lng + dLng);
  }

  static Map<String, String> _stringMap(Object? v) => v is Map
      ? {
          for (final e in v.entries)
            if (e.key is String && e.value is String)
              e.key as String: e.value as String,
        }
      : const {};

  static Map<String, String> areaPlace(Object? place) => {
    for (final e in _stringMap(place).entries)
      if (_areaPlaceKeys.contains(e.key)) e.key: e.value,
  };

  /// Splits a gig write (new gig or edit) into the public fields and the
  /// exact ones for [privateRef]. Fields the write doesn't touch stay out of
  /// both; FieldValue.delete() goes to both.
  ///
  /// With [approx] false (switch off) the public doc keeps the exact values
  /// and gets no [precisionField]; the private copy is still written so the
  /// gig works the same either way.
  static ({Map<String, dynamic> public, Map<String, dynamic> private}) split(
    Map<String, dynamic> fields, {
    required String gigId,
    bool approx = true,
  }) {
    final pub = Map<String, dynamic>.from(fields);
    final priv = <String, dynamic>{};
    if (!approx) {
      for (final key in _exactFields) {
        if (fields.containsKey(key)) priv[key] = fields[key];
      }
      return (public: pub, private: priv);
    }
    dynamic publicValue(String key, dynamic v) {
      if (v is FieldValue) return v;
      switch (key) {
        case 'location':
          return v is GeoPoint ? approxPoint(v, gigId) : v;
        case kDropoffLocationField:
          return v is GeoPoint ? approxPoint(v, '$gigId-dropoff') : v;
        case 'address':
          return v is String ? gigAreaLabel(v, _stringMap(fields['place'])) : v;
        case kDropoffAddressField:
          return v is String
              ? gigAreaLabel(v, _stringMap(fields[kDropoffPlaceField]))
              : v;
        default: // place, dropoffPlace
          return areaPlace(v);
      }
    }

    for (final key in _exactFields) {
      if (!fields.containsKey(key)) continue;
      priv[key] = fields[key];
      pub[key] = publicValue(key, fields[key]);
    }
    if (fields['location'] is GeoPoint) pub[precisionField] = 'approx';
    return (public: pub, private: priv);
  }

  /// Creates a gig with its public doc and private location in one batch.
  /// Returns the new gig's reference.
  static Future<DocumentReference<Map<String, dynamic>>> createGig(
    String collection,
    Map<String, dynamic> fields,
  ) async {
    final ref = _db.collection(collection).doc();
    final parts = split(fields, gigId: ref.id, approx: await isEnabled());
    final batch = _db.batch()
      ..set(ref, parts.public)
      ..set(privateRef(collection, ref.id), {
        ...parts.private,
        'hostId': fields['hostId'],
      });
    await batch.commit();
    return ref;
  }

  /// Public [data] with the exact fields laid over it when [exact] is known.
  static Map<String, dynamic> overlay(
    Map<String, dynamic> data,
    Map<String, dynamic>? exact,
  ) {
    if (exact == null || exact.isEmpty) return data;
    return {
      ...data,
      for (final key in _exactFields)
        if (exact.containsKey(key)) key: exact[key],
    };
  }

  /// One-time read of the exact location, or null when this user may not
  /// see it (not the host, not approved) or it doesn't exist (older gig).
  static Future<Map<String, dynamic>?> fetchExact(
    String collection,
    String gigId,
  ) async {
    try {
      final snap = await privateRef(collection, gigId).get();
      return snap.data();
    } catch (_) {
      return null;
    }
  }

  /// Live exact location; emits null while it can't be read.
  ///
  /// A worker can't read it until the host approves, and Firestore ends a
  /// listener on its first permission error, so after a denial this watches
  /// the worker's own request and listens again once it's approved.
  static Stream<Map<String, dynamic>?> exactStream(
    String collection,
    String gigId,
  ) {
    late StreamController<Map<String, dynamic>?> ctrl;
    StreamSubscription? sub;
    StreamSubscription? requestSub;
    var retries = 0; // guards against looping if a read keeps failing

    void listenPrivate() {
      sub?.cancel();
      sub = privateRef(collection, gigId).snapshots().listen(
        (s) => ctrl.add(s.data()),
        onError: (_) {
          ctrl.add(null);
          final uid = FirebaseAuth.instance.currentUser?.uid;
          if (uid == null || requestSub != null || retries >= 3) return;
          requestSub = requestRef(collection, gigId, uid).snapshots().listen(
            (r) {
              if (r.data()?['status'] != 'approved') return;
              requestSub?.cancel();
              requestSub = null;
              retries++;
              listenPrivate();
            },
            onError: (_) {},
          );
        },
      );
    }

    ctrl = StreamController<Map<String, dynamic>?>(
      onListen: listenPrivate,
      onCancel: () {
        sub?.cancel();
        requestSub?.cancel();
      },
    );
    return ctrl.stream;
  }

  // ── Requests ──────────────────────────────────────────────────────────

  /// Worker on the gig asks the host for the exact location.
  static Future<void> request({
    required String collection,
    required String gigId,
    required String workerName,
    required String hostId,
    required String gigTitle,
  }) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final ref = requestRef(collection, gigId, uid);
    final snap = await ref.get();
    if (snap.exists) {
      // Asking again after a denial.
      if (snap.data()?['status'] == 'denied') {
        await ref.update({
          'status': 'pending',
          'requestedAt': FieldValue.serverTimestamp(),
        });
      }
      return;
    }
    await ref.set({
      'workerId': uid,
      'workerName': workerName,
      'hostId': hostId,
      'gigId': gigId,
      'gigCollection': collection,
      'gigTitle': gigTitle,
      'status': 'pending',
      'requestedAt': FieldValue.serverTimestamp(),
    });
  }

  /// Host approves or denies a worker's request.
  static Future<void> decide({
    required String collection,
    required String gigId,
    required String workerId,
    required bool approve,
  }) => requestRef(collection, gigId, workerId).update({
    'status': approve ? 'approved' : 'denied',
    'decidedAt': FieldValue.serverTimestamp(),
  });

  /// This worker's request status: null (none yet), 'pending', 'approved'
  /// or 'denied'.
  static Stream<String?> requestStatus(
    String collection,
    String gigId,
    String workerId,
  ) {
    late StreamController<String?> ctrl;
    StreamSubscription? sub;
    ctrl = StreamController<String?>(
      onListen: () {
        sub = requestRef(collection, gigId, workerId).snapshots().listen(
          (s) => ctrl.add(s.data()?['status'] as String?),
          onError: (_) => ctrl.add(null),
        );
      },
      onCancel: () => sub?.cancel(),
    );
    return ctrl.stream;
  }

  /// Pending requests on one of the host's gigs.
  static Stream<List<Map<String, dynamic>>> pendingRequests(
    String collection,
    String gigId,
  ) => _db
      .collection(collection)
      .doc(gigId)
      .collection('location_requests')
      .where('status', isEqualTo: 'pending')
      .snapshots()
      .map((q) => [for (final d in q.docs) d.data()]);

  /// Collection name for a gig type ('quick' | 'open' | 'offered').
  static String collectionFor(String gigType) => switch (gigType) {
    'open' => 'open_gigs',
    'offered' => 'offered_gigs',
    _ => 'quick_gigs',
  };
}
