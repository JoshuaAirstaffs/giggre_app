import 'package:cloud_firestore/cloud_firestore.dart';

// ── Hire Me posts ───────────────────────────────────────────────────────────
//
// A worker's "I'm looking for work…" post — plain text, like a status
// update. A worker keeps up to kHirePostSlots posts ("My posts"), at most
// kHireMaxLive of them live at once. Doc ids are slots, `{uid}_{1..10}`, so
// the rules can cap the total without a counter:
//
//   hire_posts/{uid}_{n} {
//     workerId, name, photoUrl   who (copied from users/{uid})
//     message    String kHireMessageMin–kHireMessageMax, no contact details
//     location   GeoPoint ~1 km (2 decimals) — so hosts nearby see it
//     skills     [String] 0–kHireMaxSkills, optional — picked from the
//                worker's own profile skills, shown to hosts as chips
//     status     'active' | 'paused'
//     createdAt, updatedAt, expiresAt (posted/edited + kHirePostDays)
//
//     views/{hostUid} { viewedAt }   one per host who saw it (on screen
//                                    ~1 s) — the worker sees the count
//   }
//
// Live = status 'active' and not expired. Rules: firestore.rules →
// hire_posts.

const kHirePostsCollection = 'hire_posts';
const kHireMessageMax = 500;
const kHireMessageMin = 20;
const kHirePostDays = 14;
const kHireMaxSkills = 3;
/// Live posts a worker may have at once (checked in the app).
const kHireMaxLive = 3;
/// Posts a worker may keep in total, live or not (enforced by the rules).
const kHirePostSlots = 10;

/// Phone numbers, emails, links and social handles — kept off the post so
/// hiring stays in the app (chat is one tap away).
final _contactPattern = RegExp(
  r'(\+?\d[\d\s\-().]{6,}\d)'
  r'|([\w.+-]+@[\w-]+\.[\w.]+)'
  r'|(https?://|www\.)'
  r'|\b[\w-]+\.(com|ph|net|org|me|io|co)\b'
  r'|\b(facebook|fb|messenger|viber|whatsapp|telegram|instagram|ig|gcash)\b',
  caseSensitive: false,
);

bool hireMessageHasContact(String text) => _contactPattern.hasMatch(text);

CollectionReference<Map<String, dynamic>> get hirePostsCol =>
    FirebaseFirestore.instance.collection(kHirePostsCollection);

DocumentReference<Map<String, dynamic>> hirePostRef(String postId) =>
    hirePostsCol.doc(postId);

CollectionReference<Map<String, dynamic>> hirePostViewsRef(String postId) =>
    hirePostRef(postId).collection('views');

/// The worker's own posts, live or not.
Query<Map<String, dynamic>> myHirePostsQuery(String uid) =>
    hirePostsCol.where('workerId', isEqualTo: uid);

/// Whether a post's data counts as live (shown to hosts).
bool hirePostIsLive(Map<String, dynamic> data, [DateTime? now]) {
  if ((data['status'] as String? ?? 'active') != 'active') return false;
  final expires = (data['expiresAt'] as Timestamp?)?.toDate();
  return expires == null || expires.isAfter(now ?? DateTime.now());
}

/// The worker's live posts, not counting [exceptPostId].
Future<int> liveHirePostCount(String uid, {String? exceptPostId}) async {
  final snap = await myHirePostsQuery(uid).get();
  final now = DateTime.now();
  return snap.docs
      .where((d) => d.id != exceptPostId && hirePostIsLive(d.data(), now))
      .length;
}

/// The first free slot id for a new post, or null when all are used.
Future<String?> nextHirePostId(String uid) async {
  final used = {for (final d in (await myHirePostsQuery(uid).get()).docs) d.id};
  for (var n = 1; n <= kHirePostSlots; n++) {
    final id = '${uid}_$n';
    if (!used.contains(id)) return id;
  }
  return null;
}

// Posts this app session already recorded (or tried to), so scrolling back
// doesn't write again. The rule only allows each host's first view anyway.
final Set<String> _viewedThisSession = {};

/// Counts the signed-in host's view of a post, once. [ownerUid] is the
/// worker who wrote it (their own views don't count).
void recordHirePostView(String postId, String ownerUid, String viewerUid) {
  if (viewerUid.isEmpty || viewerUid == ownerUid) return;
  if (!_viewedThisSession.add(postId)) return;
  // Fails harmlessly when this host already viewed it (rule: create only).
  hirePostViewsRef(postId)
      .doc(viewerUid)
      .set({'viewedAt': FieldValue.serverTimestamp()})
      .catchError((_) {});
}

/// How many hosts have seen a post; null if it can't be read.
Future<int?> hirePostViewCount(String postId) async {
  try {
    return (await hirePostViewsRef(postId).count().get()).count;
  } catch (_) {
    return null;
  }
}

/// Deletes the post and its views (best effort for the views).
Future<void> deleteHirePost(String postId) async {
  await hirePostRef(postId).delete();
  try {
    final views = await hirePostViewsRef(postId).get();
    final batch = FirebaseFirestore.instance.batch();
    for (final d in views.docs.take(450)) {
      batch.delete(d.reference);
    }
    await batch.commit();
  } catch (_) {}
}

/// ~1 km precision, so a post never pins down where a worker lives.
GeoPoint approxGeoPoint(double lat, double lng) => GeoPoint(
  double.parse(lat.toStringAsFixed(2)),
  double.parse(lng.toStringAsFixed(2)),
);
