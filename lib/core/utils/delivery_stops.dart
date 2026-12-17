import 'package:cloud_firestore/cloud_firestore.dart';

import 'gig_route.dart';

// ── Multi-stop delivery gigs ────────────────────────────────────────────────
//
// Posted from giggre-website's Delivery Services flow (post-gig.ts's
// commonGigFields). The gig's existing `location` / `address` stay the
// PICK-UP point, same convention as the single-dropoff fields in
// gig_route.dart — these are the parallel, delivery-specific additions:
//
//   drops            List<{location, address, place?, note?}>
//   routeDistanceKm  double   total road distance, pickup → stop 1 → stop 2 → …
//                              (same field/key as gig_route.dart's single-dropoff
//                              kRouteDistanceField, reused here since a gig is
//                              never both kinds at once)
//
// A gig is a multi-stop delivery gig when `drops` is a non-empty list — the
// only marker the website uses too (isDeliveryGig in src/lib/host-gigs.ts).

const kDropsField = 'drops';

/// One drop-off stop on a multi-stop delivery gig.
class DeliveryDrop {
  final GeoPoint location;
  final String address;
  final Map<String, String> place;
  final String note;
  const DeliveryDrop(
    this.location,
    this.address, {
    this.place = const {},
    this.note = '',
  });

  static DeliveryDrop? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final loc = raw['location'];
    if (loc is! GeoPoint) return null;
    return DeliveryDrop(
      loc,
      (raw['address'] as String?) ?? '',
      place: {
        for (final MapEntry(:key, :value)
            in ((raw['place'] as Map?) ?? const {}).entries)
          if (key is String && value is String) key: value,
      },
      note: (raw['note'] as String?) ?? '',
    );
  }
}

/// The ordered list of drop-offs on a gig doc, or an empty list for a normal
/// (non-delivery, or single-dropoff) gig.
List<DeliveryDrop> parseDrops(Map<String, dynamic>? data) {
  final raw = data?[kDropsField];
  if (raw is! List) return const [];
  return [for (final d in raw) DeliveryDrop.fromMap(d)].whereType<DeliveryDrop>().toList();
}

/// Whether this gig doc is one of the new multi-stop delivery gigs — the
/// single source of truth, mirroring isDeliveryGig on the website.
bool isMultiStopDelivery(Map<String, dynamic>? data) => parseDrops(data).isNotEmpty;

/// Total road distance for the whole route (pickup → every stop), set by the
/// website from the Routes API. Reuses gig_route.dart's field key since a gig
/// is never both a single-dropoff and a multi-stop delivery gig at once.
double? routeDistanceKmFor(Map<String, dynamic>? data) =>
    (data?[kRouteDistanceField] as num?)?.toDouble();
