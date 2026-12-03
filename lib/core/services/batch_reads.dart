import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';

/// Loads many documents by id with as few queries as possible: one `whereIn`
/// query per 30 ids (Firestore's limit), the queries run in parallel.
/// Replaces one `.doc(id).get()` per list item. Reads cost the same; the
/// gain is far fewer round trips.
class BatchReads {
  BatchReads._();

  static const int maxIdsPerQuery = 30;

  static List<List<T>> chunks<T>(List<T> items, [int size = maxIdsPerQuery]) => [
    for (var i = 0; i < items.length; i += size)
      items.sublist(i, math.min(i + size, items.length)),
  ];

  /// Existing docs of [collection] for [ids], keyed by id. Missing ids are
  /// simply absent. Empty / duplicate ids are ignored.
  static Future<Map<String, DocumentSnapshot<Map<String, dynamic>>>> byId(
    CollectionReference<Map<String, dynamic>> collection,
    Iterable<String> ids,
  ) async {
    final unique = ids.where((id) => id.isNotEmpty).toSet().toList();
    if (unique.isEmpty) return {};
    final snaps = await Future.wait(
      chunks(unique).map(
        (c) => collection.where(FieldPath.documentId, whereIn: c).get(),
      ),
    );
    return {
      for (final s in snaps)
        for (final d in s.docs) d.id: d,
    };
  }

  /// Same as [byId], returned in the order of [ids] (missing ones left out).
  static Future<List<DocumentSnapshot<Map<String, dynamic>>>> inOrder(
    CollectionReference<Map<String, dynamic>> collection,
    List<String> ids,
  ) async {
    final map = await byId(collection, ids);
    return [
      for (final id in ids)
        if (map[id] case final doc?) doc,
    ];
  }

  /// Completed gigs per worker across quick/open/offered gigs: 3 queries per
  /// 30 workers instead of 3 per worker.
  static Future<Map<String, int>> completedGigCounts(List<String> workerIds) async {
    final db = FirebaseFirestore.instance;
    final ids = workerIds.where((id) => id.isNotEmpty).toSet().toList();
    final counts = {for (final id in ids) id: 0};
    if (ids.isEmpty) return counts;
    final snaps = await Future.wait([
      for (final col in const ['quick_gigs', 'open_gigs', 'offered_gigs'])
        for (final c in chunks(ids))
          db
              .collection(col)
              .where('workerId', whereIn: c)
              .where('status', isEqualTo: 'completed')
              .get(),
    ]);
    for (final s in snaps) {
      for (final d in s.docs) {
        final w = d.data()['workerId'] as String?;
        if (w != null && counts.containsKey(w)) counts[w] = counts[w]! + 1;
      }
    }
    return counts;
  }
}
