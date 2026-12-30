import 'dart:async';
import 'package:giggre_app/features/vehicle/vehicle_info.dart';
import 'dart:convert';
import 'package:giggre_app/core/widgets/application_sent_modal.dart';
import 'package:giggre_app/core/widgets/withdraw_application_modal.dart';
import 'package:giggre_app/core/services/unverified_limit.dart';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../../../core/models/rating_summary.dart';
import '../../../../core/services/rating_service.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:latlong2/latlong.dart' as ll;
import 'package:intl/intl.dart' hide TextDirection;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/providers/current_user_provider.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/widgets/entrance_animation.dart';
import '../../../../core/theme/map_style.dart';
import '../../../../core/services/gms_availability.dart';
import '../../../../core/utils/country_check.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/delivery_stops.dart';
import '../../../../core/utils/gig_area.dart';
import '../../../../core/utils/gig_route.dart';
import '../../../../core/utils/location_fallback.dart';
import '../../../../core/services/display_currency.dart';
import '../../../../core/utils/distance_units.dart';
import '../../../gig_host/presentation/widgets/gig_images_picker.dart';
import '../../../../helpers/snackbar_helper.dart';
import '../../../../core/utils/cancellation_request.dart';
import '../../../../core/utils/worker_active_gig.dart';
import '../../../gig_shared/pet_care.dart';
import '../../../gig_shared/user_profile_screen.dart';
import '../../../reports/models/report_content_type.dart';
import '../../../reports/report_service.dart';
import '../../../tutorial/widgets/tutorial_anchor.dart';
import '../../../../core/widgets/skill_icon.dart';
import '../../../../core/services/skill_icon_service.dart';
import '../../../../core/services/viewed_gigs_store.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:visibility_detector/visibility_detector.dart';
import '../../../../core/services/gig_location_privacy.dart';
import '../../../gig_shared/location_request_widgets.dart';
import '../../../../core/widgets/lazy_section.dart';
import 'package:giggre_app/core/services/cached_reads.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  Data models
// ─────────────────────────────────────────────────────────────────────────────
class GigMarkerData {
  final String id;
  final String title;
  final String description;
  final String gigType; // 'quick' | 'open' | 'offered'
  final double budget;
  final String currencyCode;
  // 'flat' (default) or 'hourly'. For 'hourly' gigs, `budget` is an
  // ESTIMATE (hourlyRate * the host's estimated hours), not what the
  // worker actually ends up paid — see quick_gig_model.dart.
  final String payType;
  final double? hourlyRate;
  // Optional, host-entered approximate hours this gig will take. Purely
  // informational — never used in any pay calculation.
  final double? workDurationHours;
  final String status;
  final String hostName;
  final String address;
  final LatLng position;
  final String? assignedWorkerId;
  final String experienceLevel;
  final List<String> requiredSkills;
  // The host typed the skill under "Other" — not in the skills library, so
  // no worker has it; shown to everyone like a gig with no skill.
  final bool customSkill;
  // Photos the host attached when posting (download URLs, up to 5).
  final List<String> images;
  final String hostId;
  final bool hasApplied;
  final DateTime? scheduledDate;
  final DateTime? createdAt;
  final int applicantCount;
  // Multi-worker gigs: how many worker slots this gig needs, and how many
  // are currently filled. 1/0 == a legacy single-worker gig.
  final int workerSlots;
  final int filledSlotCount;
  // Host closed the remaining spots (_closeRemainingSlots): no new workers.
  final bool slotsClosed;

  const GigMarkerData({
    required this.id,
    required this.title,
    this.description = '',
    required this.gigType,
    required this.budget,
    this.currencyCode = 'USD',
    this.payType = 'flat',
    this.hourlyRate,
    this.workDurationHours,
    required this.status,
    required this.hostName,
    required this.address,
    required this.position,
    this.assignedWorkerId,
    this.experienceLevel = '',
    this.requiredSkills = const [],
    this.customSkill = false,
    this.images = const [],
    required this.hostId,
    this.hasApplied = false,
    this.scheduledDate,
    this.createdAt,
    this.applicantCount = 0,
    this.workerSlots = 1,
    this.filledSlotCount = 0,
    this.slotsClosed = false,
    this.place = const {},
    this.dropoffPosition,
    this.dropoffAddress = '',
    this.routeDistanceKm,
    this.dropoffPlace = const {},
    this.petInfo,
    this.drops = const [],
  });

  // Delivery / errand gigs: [position] / [address] are the pick-up point and
  // these the drop-off (core/utils/gig_route.dart). Null for normal gigs.
  final LatLng? dropoffPosition;
  final String dropoffAddress;
  final double? routeDistanceKm;
  final Map<String, String> dropoffPlace;
  bool get hasDropoff => dropoffPosition != null;

  // Multi-stop delivery gigs (core/utils/delivery_stops.dart): [position] /
  // [address] stay the pick-up point, same convention as the single-dropoff
  // fields above; empty for every other gig, including single-dropoff ones.
  final List<DeliveryDrop> drops;
  bool get isMultiStopDelivery => drops.isNotEmpty;

  /// Pet care gigs: what the host said about the pet(s) (gig_shared/pet_care.dart).
  final PetInfo? petInfo;

  /// This gig with a different point as its location — the active-gig map
  /// uses it to switch its destination to the drop-off for the delivery leg.
  GigMarkerData withPosition(LatLng newPosition, {String? newAddress}) =>
      GigMarkerData(
        id: id,
        title: title,
        description: description,
        gigType: gigType,
        budget: budget,
        currencyCode: currencyCode,
        payType: payType,
        hourlyRate: hourlyRate,
        workDurationHours: workDurationHours,
        status: status,
        hostName: hostName,
        address: newAddress ?? address,
        position: newPosition,
        assignedWorkerId: assignedWorkerId,
        experienceLevel: experienceLevel,
        requiredSkills: requiredSkills,
        customSkill: customSkill,
        images: images,
        hostId: hostId,
        hasApplied: hasApplied,
        scheduledDate: scheduledDate,
        createdAt: createdAt,
        applicantCount: applicantCount,
        workerSlots: workerSlots,
        filledSlotCount: filledSlotCount,
      slotsClosed: slotsClosed,
        place: place,
        dropoffPosition: dropoffPosition,
        dropoffAddress: dropoffAddress,
        routeDistanceKm: routeDistanceKm,
        dropoffPlace: dropoffPlace,
        petInfo: petInfo,
        drops: drops,
      );

  /// This gig with the exact pick-up / drop-off from its private location
  /// record (core/services/gig_location_privacy.dart) in place of the
  /// public ~1 km ones.
  GigMarkerData withExact(Map<String, dynamic> exact) {
    Map<String, String> strMap(Object? v) => v is Map
        ? {
            for (final e in v.entries)
              if (e.key is String && e.value is String)
                e.key as String: e.value as String,
          }
        : const {};
    final geo = exact['location'];
    final drop = exact[kDropoffLocationField];
    return GigMarkerData(
      id: id,
      title: title,
      description: description,
      gigType: gigType,
      budget: budget,
      currencyCode: currencyCode,
      payType: payType,
      hourlyRate: hourlyRate,
      workDurationHours: workDurationHours,
      status: status,
      hostName: hostName,
      address: exact['address'] as String? ?? address,
      position: geo is GeoPoint ? LatLng(geo.latitude, geo.longitude) : position,
      assignedWorkerId: assignedWorkerId,
      experienceLevel: experienceLevel,
      requiredSkills: requiredSkills,
      customSkill: customSkill,
      images: images,
      hostId: hostId,
      hasApplied: hasApplied,
      scheduledDate: scheduledDate,
      createdAt: createdAt,
      applicantCount: applicantCount,
      workerSlots: workerSlots,
      filledSlotCount: filledSlotCount,
      slotsClosed: slotsClosed,
      place: exact.containsKey('place') ? strMap(exact['place']) : place,
      dropoffPosition: drop is GeoPoint
          ? LatLng(drop.latitude, drop.longitude)
          : dropoffPosition,
      dropoffAddress: exact[kDropoffAddressField] as String? ?? dropoffAddress,
      routeDistanceKm: routeDistanceKm,
      dropoffPlace: exact.containsKey(kDropoffPlaceField)
          ? strMap(exact[kDropoffPlaceField])
          : dropoffPlace,
      petInfo: petInfo,
      drops: exact.containsKey(kDropsField) ? parseDrops(exact) : drops,
    );
  }

  // Country, region, state/province, city, ZIP saved when the gig was
  // posted (empty on older gigs). Used by the list search.
  final Map<String, String> place;

  bool get isMultiWorker => workerSlots > 1;
  int get openSlots => (workerSlots - filledSlotCount).clamp(0, workerSlots);

  /// An open gig someone is already on that takes no more workers. Still
  /// shown to other workers (list: at the bottom; map: as usual) but it
  /// can't be applied to.
  bool get isTaken {
    if (gigType != 'open') return false;
    if (slotsClosed) return true;
    if (isMultiWorker) {
      return !((status == 'open' || status == 'partially_filled') &&
          openSlots > 0);
    }
    return status != 'open';
  }
}

// Downward-pointing tail below the OSM salary pill, matching the triangle
// drawn onto the Google Maps salary bitmap (_makeSalaryMarkerIcon) — gives
// the pin a precise tip instead of a plain rounded blob.
class _PinTailPainter extends CustomPainter {
  const _PinTailPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _PinTailPainter oldDelegate) =>
      oldDelegate.color != color;
}

// ─────────────────────────────────────────────────────────────────────────────
//  Shared with the Saved tab (saved_screen.dart) so a bookmarked gig's detail
//  sheet is pixel-for-pixel the same one shown from this map/list.
// ─────────────────────────────────────────────────────────────────────────────
Color cardAccentForType(String type) {
  switch (type) {
    case 'open':
      return const Color(0xFF2B6FB5);
    case 'offered':
      return const Color(0xFF8B6FD8);
    default:
      return const Color(0xFFF0A830);
  }
}

// TESTING ONLY: hides street/place/POI labels on the worker map.
// Set back to false (or delete this and _workerMapStyle) before release.
const bool _kHideMapLabels = false;

String? _workerMapStyle(BuildContext context) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  if (!_kHideMapLabels) return isDark ? kDarkMapStyle : null;
  const hideLabels =
      '{"elementType": "labels", "stylers": [{"visibility": "off"}]}';
  if (!isDark) return '[$hideLabels]';
  final base = kDarkMapStyle.trim();
  return '${base.substring(0, base.length - 1)},$hideLabels]';
}

String gigTypeLabel(String type) {
  switch (type) {
    case 'open':
      return 'Open';
    case 'offered':
      return 'Offered';
    default:
      return 'Quick';
  }
}

// Formats an hours estimate compactly, e.g. 4 -> "4 hrs", 1.5 -> "1.5 hrs".
String _fmtHours(double hours) {
  final trimmed = hours == hours.roundToDouble()
      ? hours.toStringAsFixed(0)
      : hours.toStringAsFixed(1);
  return '$trimmed hr${hours == 1 ? '' : 's'}';
}

String formatGigDistance(double meters) => DistanceUnits.format(meters);

// One doc read, shown on the gig sheet's host row (avatar + rating).
// Gracefully returns nulls (hidden/fallback) on any failure.
Future<({double? rating, String? photoUrl})> fetchHostInfo(
  String hostId,
) async {
  if (hostId.isEmpty) return (rating: null, photoUrl: null);
  try {
    final doc = await FirebaseFirestore.instance
        .collection('users')
        .doc(hostId)
        .get();
    final data = doc.data();
    // Null rating when the host has no ratings yet — callers already treat
    // null as "nothing to show" rather than substituting a default.
    return (
      rating: RatingSummary.fromUserData(data, RateeRole.host).average,
      photoUrl: data?['photoUrl'] as String?,
    );
  } catch (_) {
    return (rating: null, photoUrl: null);
  }
}

// Fallback avatar (initial letter) shown while the host's photo loads,
// fails to load, or when they haven't set one.
Widget _hostInitialAvatar(GigMarkerData gig) {
  return Container(
    width: 38,
    height: 38,
    decoration: BoxDecoration(
      color: kBlue.withValues(alpha: 0.12),
      shape: BoxShape.circle,
    ),
    alignment: Alignment.center,
    child: Text(
      gig.hostName.isNotEmpty ? gig.hostName[0].toUpperCase() : '?',
      style: const TextStyle(
        color: kBlue,
        fontSize: 14,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

/// Drop-off point of a gig doc as a map LatLng (null for normal gigs).
LatLng? dropoffLatLngOf(Map<String, dynamic>? data) {
  final d = GigDropoff.fromData(data);
  return d == null ? null : LatLng(d.location.latitude, d.location.longitude);
}

GigMarkerData? gigMarkerFromDoc(
  String id,
  Map<String, dynamic> data,
  String type, {
  String workerUid = '',
}) {
  final geo = data['location'] as GeoPoint?;
  if (geo == null) return null;
  final drop = GigDropoff.fromData(data);
  final applicants = List<dynamic>.from(data['applicants'] ?? []);
  final hasApplied =
      type == 'open' &&
      workerUid.isNotEmpty &&
      applicants.any(
        (a) => (a as Map<String, dynamic>)['workerId'] == workerUid,
      );
  return GigMarkerData(
    id: id,
    title: data['title'] as String? ?? 'Untitled Gig',
    description: data['description'] as String? ?? '',
    gigType: type,
    budget: (data['budget'] as num?)?.toDouble() ?? 0,
    payType: (data['payType'] as String?) ?? 'flat',
    hourlyRate: (data['hourlyRate'] as num?)?.toDouble(),
    workDurationHours: (data['workDurationHours'] as num?)?.toDouble(),
    status: data['status'] as String? ?? '',
    hostName: data['hostName'] as String? ?? '',
    address: data['address'] as String? ?? '',
    position: LatLng(geo.latitude, geo.longitude),
    assignedWorkerId: data['assignedWorkerId'] as String?,
    experienceLevel: data['experienceLevel'] as String? ?? '',
    requiredSkills: List<String>.from(data['requiredSkills'] ?? []),
    customSkill: data['customSkill'] == true,
    images: (data['images'] as List?)?.whereType<String>().toList() ?? const [],
    hostId: data['hostId'] as String? ?? '',
    hasApplied: hasApplied,
    scheduledDate: (data['scheduledDate'] as Timestamp?)?.toDate(),
    currencyCode: (data['currencyCode'] as String?) ?? 'USD',
    createdAt: (data['createdAt'] as Timestamp?)?.toDate(),
    applicantCount: type == 'open' ? applicants.length : 0,
    workerSlots: (data['workerSlots'] as num?)?.toInt() ?? 1,
    filledSlotCount: (data['filledSlotCount'] as num?)?.toInt() ?? 0,
    slotsClosed: data['slotsClosed'] == true,
    place: {
      for (final MapEntry(:key, :value)
          in ((data['place'] as Map?) ?? const {}).entries)
        if (key is String && value is String) key: value,
    },
    dropoffPosition: drop == null
        ? null
        : LatLng(drop.location.latitude, drop.location.longitude),
    dropoffAddress: drop?.address ?? '',
    routeDistanceKm: drop?.distanceKm,
    dropoffPlace: drop?.place ?? const {},
    petInfo: PetInfo.fromData(data),
    drops: parseDrops(data),
  );
}

// Lowercase words of [text]; punctuation (commas, dashes) splits words.
List<String> _searchWords(String text) => text
    .toLowerCase()
    .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))
    .where((w) => w.isNotEmpty)
    .toList();

// True when every word typed starts a word somewhere in the gig's title,
// host name, address or place (country, region, province, city, ZIP), in
// any order: "makati 1226", "1226 makati" and "metro manila ph" all match.
bool gigMatchesSearch(GigMarkerData g, List<String> queryWords) {
  if (queryWords.isEmpty) return true;
  final words = _searchWords(
    [g.title, g.hostName, g.address, ...g.place.values].join(' '),
  );
  return queryWords.every((q) => words.any((w) => w.startsWith(q)));
}

const _kSharedMarkerSheetRouteName = 'gig_marker_sheet';

void openMarkerSheet(
  BuildContext context,
  WidgetBuilder builder, {
  bool isScrollControlled = false,
}) {
  Navigator.of(
    context,
  ).popUntil((route) => route.settings.name != _kSharedMarkerSheetRouteName);
  showModalBottomSheet(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: isScrollControlled,
    routeSettings: const RouteSettings(name: _kSharedMarkerSheetRouteName),
    builder: builder,
  );
}

Future<void> showDifferentCountryDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (dCtx) {
      final isDark = Theme.of(dCtx).brightness == Brightness.dark;
      return AlertDialog(
        backgroundColor: Theme.of(dCtx).cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        contentPadding: const EdgeInsets.fromLTRB(24, 28, 24, 20),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.redAccent.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.public_off_rounded,
                color: Colors.redAccent,
                size: 34,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'This gig is out of reach',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Theme.of(dCtx).colorScheme.onSurface,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              "It's in a different country from your current location, so it isn't reachable.",
              style: TextStyle(
                fontSize: 13,
                color: isDark ? Colors.grey.shade400 : Colors.grey.shade600,
                height: 1.4,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.pop(dCtx),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF2B6FB5),
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 13),
                ),
                child: const Text(
                  'Got it',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

const kFarGigThresholdKm = 50.0;

Future<void> applyToOpenGig(
  BuildContext context,
  String uid,
  String workerName,
  GigMarkerData gig, {
  LatLng? myLocation,
  String? myCountryCode,
  Map<String, String?> countryCodeCache = const {},
}) async {
  if (!await guardUnverifiedLimit(context,
      amount: gig.budget, currencyCode: gig.currencyCode,
        action: LimitAction.apply)) {
    return;
  }
  if (!context.mounted) return;
  if (!await guardVehicleForGig(context,
      gigType: gig.gigType,
      gigId: gig.id,
      fallback: {'requiredSkills': gig.requiredSkills, if (gig.drops.isNotEmpty) 'drops': [1]},
      action: 'apply for this delivery gig')) {
    return;
  }
  if (!context.mounted) return;
  final myLoc = myLocation;
  if (myLoc != null) {
    final myCountry =
        myCountryCode ??
        await countryCodeFromCoordinates(myLoc.latitude, myLoc.longitude);
    final gigCountryKey =
        '${(gig.position.latitude * 100).round()},${(gig.position.longitude * 100).round()}';
    final gigCountry =
        countryCodeCache[gigCountryKey] ??
        await countryCodeFromCoordinates(
          gig.position.latitude,
          gig.position.longitude,
        );
    if (myCountry != null && gigCountry != null && myCountry != gigCountry) {
      if (!context.mounted) return;
      await showDifferentCountryDialog(context);
      return;
    }
  }
  if (myLoc != null) {
    final distKm =
        Geolocator.distanceBetween(
          myLoc.latitude,
          myLoc.longitude,
          gig.position.latitude,
          gig.position.longitude,
        ) /
        1000;
    if (distKm >= kFarGigThresholdKm) {
      if (!context.mounted) return;
      final proceed = await showDialog<bool>(
        context: context,
        builder: (dCtx) {
          final isDark = Theme.of(dCtx).brightness == Brightness.dark;
          return AlertDialog(
            backgroundColor: Theme.of(dCtx).cardColor,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            contentPadding: const EdgeInsets.fromLTRB(24, 28, 24, 20),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: kAmber.withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.social_distance_rounded,
                    color: kAmber,
                    size: 34,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'This gig is quite far from you.',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Theme.of(dCtx).colorScheme.onSurface,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  'It\'s about ${DistanceUnits.formatKmRounded(distKm)} from your current location. Make sure you\'re able to travel there before you take it.',
                  style: TextStyle(
                    fontSize: 13,
                    color: isDark ? Colors.grey.shade400 : Colors.grey.shade600,
                    height: 1.4,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 22),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(dCtx, false),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: kSub,
                          side: BorderSide(color: Theme.of(dCtx).dividerColor),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                        ),
                        child: const Text(
                          'Go back',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: ElevatedButton(
                        onPressed: () => Navigator.pop(dCtx, true),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: kAmber,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                        ),
                        child: const Text(
                          'Take Gig Anyway',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      );
      if (proceed != true || !context.mounted) return;
    }
  }
  try {
    final snap = await FirebaseFirestore.instance
        .collection('open_gigs')
        .doc(gig.id)
        .get();

    if (!snap.exists) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('This gig no longer exists.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      return;
    }
    final currentStatus = snap.data()?['status'] as String? ?? '';
    final workerSlots = (snap.data()?['workerSlots'] as num?)?.toInt() ?? 1;
    final filledSlotCount =
        (snap.data()?['filledSlotCount'] as num?)?.toInt() ?? 0;
    // _closeRemainingSlots (gig_detail_sheet.dart) deliberately leaves
    // status/workerSlots/filledSlotCount untouched when the host closes a
    // multi-worker gig's remaining spots — slotsClosed is the only signal
    // that applications have actually stopped, so it must be checked here
    // too, not just in the browse-list query this apply can be reached
    // from a stale/bookmarked copy of (e.g. the Saved tab).
    final slotsClosed = snap.data()?['slotsClosed'] == true;
    final stillAcceptingApplicants =
        !slotsClosed &&
        (workerSlots > 1
            ? (currentStatus == 'open' ||
                      currentStatus == 'partially_filled') &&
                  filledSlotCount < workerSlots
            : currentStatus == 'open');
    if (!stillAcceptingApplicants) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('This gig is no longer available.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }

    final existing = List<dynamic>.from(snap.data()?['applicants'] ?? []);
    final alreadyApplied = existing.any(
      (a) => (a as Map<String, dynamic>)['workerId'] == uid,
    );
    if (alreadyApplied) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('You\'ve already put in for this gig.'),
            backgroundColor: Colors.orange,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    final pendingBy = await workerPendingCancellationRequestedBy(uid);
    if (pendingBy != null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(pendingCancellationBlockMessage(pendingBy)),
            backgroundColor: Colors.orange,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    if (await workerHasActiveGig(uid)) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'You need to finish your current gig before taking another one.',
            ),
            backgroundColor: Colors.orange,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    await FirebaseFirestore.instance.collection('open_gigs').doc(gig.id).update(
      {
        'applicants': FieldValue.arrayUnion([
          {'workerId': uid, 'workerName': workerName},
        ]),
      },
    );

    unawaited(
      FirebaseFirestore.instance.collection('notifications').add({
        'userId': gig.hostId,
        'category': 'new_applicant',
        'message': '$workerName applied to your gig "${gig.title}"',
        'workerName': workerName,
        'workerId': uid,
        'gigId': gig.id,
        'gigTitle': gig.title,
        'createdAt': FieldValue.serverTimestamp(),
      }),
    );

    if (context.mounted) {
      unawaited(showApplicationSentModal(context, gigTitle: gig.title));
    }
  } catch (e) {
    debugPrint('[GigMap] apply to open gig error: $e');
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("Couldn't submit your application. Please try again."),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }
}

// Withdraws this worker's pending application — only valid while they're
// still in the gig's `applicants` array (i.e. not yet selected; once a host
// picks them, the host side moves them into the `workers` subcollection and
// removes them from `applicants`, so this naturally stops applying then).
Future<void> cancelGigApplication(
  BuildContext context,
  String uid,
  GigMarkerData gig,
) async {
  try {
    final gigRef = FirebaseFirestore.instance
        .collection('open_gigs')
        .doc(gig.id);
    final snap = await gigRef.get();
    final applicants = List<dynamic>.from(snap.data()?['applicants'] ?? []);
    final mine = applicants.firstWhere(
      (a) => (a as Map<String, dynamic>)['workerId'] == uid,
      orElse: () => null,
    );
    if (mine == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'This application is no longer pending — it may have already been accepted.',
            ),
            backgroundColor: Colors.orange,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }
    await gigRef.update({
      'applicants': FieldValue.arrayRemove([mine]),
    });
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Application withdrawn.'),
          backgroundColor: Colors.orange,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  } catch (e) {
    debugPrint('[GigMap] cancel application error: $e');
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Small, purely-illustrative static map for the gig detail sheet — mirrors
//  chat.dart's _LocationBubble (liteMode, every gesture off) since this is
//  never meant to be interacted with beyond the "Open in Maps" pill.
// ─────────────────────────────────────────────────────────────────────────────
// ─────────────────────────────────────────────────────────────────────────────
//  Collapsible text for the description section — some hosts write long
//  descriptions, so this clamps to a few lines with a "Show more"/"Show
//  less" toggle instead of always taking up unbounded sheet space. The
//  toggle only appears when the text actually overflows the collapsed
//  line count.
// ─────────────────────────────────────────────────────────────────────────────
class _ExpandableText extends StatefulWidget {
  const _ExpandableText({required this.text, required this.style});

  final String text;
  final TextStyle style;

  static const _collapsedMaxLines = 3;

  @override
  State<_ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<_ExpandableText> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: widget.style),
          maxLines: _ExpandableText._collapsedMaxLines,
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: constraints.maxWidth);
        final overflows = painter.didExceedMaxLines;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.text,
              style: widget.style,
              maxLines: _expanded ? null : _ExpandableText._collapsedMaxLines,
              overflow: _expanded ? null : TextOverflow.ellipsis,
            ),
            if (overflows) ...[
              const SizedBox(height: 4),
              GestureDetector(
                onTap: () => setState(() => _expanded = !_expanded),
                child: Text(
                  _expanded ? 'Show less' : 'Show more',
                  style: const TextStyle(
                    color: kBlue,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

// Opens the gig's coordinates in the device's native Maps app — used by
// the "View map" link under the LOCATION cell in the gig detail sheet.
Future<void> _openGigLocationInMaps(LatLng position) async {
  final uri = Uri.parse(
    'https://www.google.com/maps/search/?api=1'
    '&query=${position.latitude},${position.longitude}',
  );
  await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
}

void showFullGigDetailSheet(
  BuildContext context, {
  required GigMarkerData gig,
  required String uid,
  required String workerName,
  required String isVerified,
  required List<String> workerSkills,
  required Set<String> bookmarkedGigIds,
  required void Function(String gigId, String gigType)? onToggleBookmark,
  required LatLng? myLocation,
  String? myCountryCode,
  Map<String, String?> countryCodeCache = const {},
  ValueChanged<GigMarkerData>? onOfferedGigAccepted,
}) {
  final accent = cardAccentForType(gig.gigType);
  final statusLabel = gigTypeLabel(gig.gigType);
  // Multi-worker gigs move to 'partially_filled' once at least one slot is
  // taken but keep accepting applicants until every slot is — mirrors
  // applyToOpenGig's own stillAcceptingApplicants check below, so this
  // stays in sync with what actually happens when Apply is tapped.
  final isActive = gig.gigType == 'offered'
      ? gig.status == 'offered'
      : !gig.isTaken;

  List<String> missingSkills() {
    // A skill typed under "Other" isn't in anyone's profile — anyone can apply.
    if (gig.gigType != 'open' || gig.requiredSkills.isEmpty || gig.customSkill) return [];
    return gig.requiredSkills
        .where(
          (s) => !workerSkills.any(
            (ws) => ws.toLowerCase().trim() == s.toLowerCase().trim(),
          ),
        )
        .toList();
  }

  String timeAgo(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return DateFormat('MMM d').format(dt);
  }

  // Collapses immediate consecutive duplicate comma-separated parts (e.g.
  // "Foo St, Foo St, City" -> "Foo St, City") — display only.
  String dedupAddress(String address) {
    final parts = address
        .split(',')
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    final deduped = <String>[];
    for (final p in parts) {
      if (deduped.isEmpty || deduped.last.toLowerCase() != p.toLowerCase()) {
        deduped.add(p);
      }
    }
    return deduped.join(', ');
  }

  final missing = missingSkills();
  final canApply = missing.isEmpty;
  final isAppliedPending = gig.gigType == 'open' && gig.hasApplied;
  final canTapApply = canApply && !isAppliedPending && isActive;

  final distanceM = myLocation != null
      ? Geolocator.distanceBetween(
          myLocation!.latitude,
          myLocation!.longitude,
          gig.position.latitude,
          gig.position.longitude,
        )
      : null;
  final pointWord = gig.hasDropoff ? 'PICK-UP' : 'LOCATION';
  final locationLabel = distanceM != null
      ? '$pointWord · ${formatGigDistance(distanceM).toUpperCase()}'
      : pointWord;
  // On this gig: may ask the host for the exact location.
  final onGig = uid.isNotEmpty && gig.assignedWorkerId == uid;

  openMarkerSheet(context, (ctx) {
    final isDark = Theme.of(ctx).brightness == Brightness.dark;
    final onSurface = Theme.of(ctx).colorScheme.onSurface;
    final neutralSurface = _neutralSurface(isDark);
    // This builder runs outside the calling screen's widget tree (it's a
    // showModalBottomSheet route), so the screen's own setState from
    // onToggleBookmark's Firestore round-trip never reaches back here —
    // track it locally so the icon inside this sheet flips instantly.
    bool isSaved = bookmarkedGigIds.contains(gig.id);
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(ctx).height * 0.9,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: Theme.of(ctx).cardColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.only(
            left: 20,
            right: 20,
            bottom: 16 + MediaQuery.paddingOf(ctx).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Drag handle
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 10),
                child: Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: isDark ? kBorder : const Color(0xFFD5DCE6),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
              // Status pill + actions row (save · report · close), all the
              // same 40 px round buttons on one line.
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          '$statusLabel gig',
                          style: TextStyle(
                            color: accent,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  if (onToggleBookmark != null)
                    StatefulBuilder(
                      builder: (sbCtx, setIconState) => IconButton(
                        tooltip: isSaved ? 'Remove from saved' : 'Save gig',
                        style: _sheetActionStyle,
                        icon: Icon(
                          isSaved
                              ? Icons.bookmark_rounded
                              : Icons.bookmark_outline_rounded,
                          color: kGold,
                          size: 22,
                        ),
                        onPressed: () {
                          setIconState(() => isSaved = !isSaved);
                          onToggleBookmark!(gig.id, gig.gigType);
                        },
                      ),
                    ),
                  if (gig.hostId != uid)
                    IconButton(
                      tooltip: 'Report gig',
                      style: _sheetActionStyle,
                      icon: Icon(
                        Icons.flag_outlined,
                        color: kSub,
                        size: 20,
                      ),
                      // Close this sheet before opening the report sheet
                      // instead of stacking one modal bottom sheet on
                      // top of another — nesting them crashes the
                      // framework on dismiss (InheritedElement
                      // _dependents assertion).
                      onPressed: () {
                        Navigator.pop(ctx);
                        ReportService.show(
                          context,
                          contentType: ReportContentType.gig,
                          contentId: gig.id,
                          contentSnapshot: gig.title,
                          contentAuthorId: gig.hostId,
                          surface: 'gig_detail',
                          gigId: gig.id,
                        );
                      },
                    ),
                  IconButton(
                    tooltip: 'Close',
                    style: _sheetActionStyle,
                    icon: Icon(Icons.close_rounded, color: kSub, size: 22),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                gig.title,
                style: TextStyle(
                  color: onSurface,
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.4,
                ),
              ),
              const SizedBox(height: 4),
              if (gig.createdAt != null)
                Text(
                  gig.applicantCount > 0
                      ? 'Posted ${timeAgo(gig.createdAt!)} · ${gig.applicantCount} ${gig.applicantCount == 1 ? 'applicant' : 'applicants'} so far'
                      : 'Posted ${timeAgo(gig.createdAt!)}',
                  style: TextStyle(color: kSub, fontSize: 11),
                ),
              const SizedBox(height: 16),
              // Pay / Work duration — boxed, since these are the two
              // figures a worker weighs most before taking the gig.
              // IntrinsicHeight + stretch keeps both boxes the same
              // height even though WORK DURATION has an extra caption
              // line that PAY doesn't.
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: _BoxedInfoCell(
                        label: 'PAY',
                        color: kBlue.withValues(alpha: isDark ? 0.16 : 0.1),
                        child: RichText(
                          text: TextSpan(
                            children: [
                              TextSpan(
                                text: CurrencyFormatter.pay(
                                  gig.payType == 'hourly' &&
                                          gig.hourlyRate != null
                                      ? gig.hourlyRate!
                                      : gig.budget,
                                  gig.currencyCode,
                                ),
                                style: const TextStyle(
                                  color: Color(0xFF2B6FB5),
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (gig.payType == 'hourly' ||
                                  gig.isMultiWorker)
                              TextSpan(
                                text: gig.payType == 'hourly'
                                    ? ' / hr'
                                    : ' / worker',
                                style: TextStyle(
                                  color: kSub,
                                  fontSize: 10,
                                ),
                              ),
                              // Converted from another currency: the
                              // host's original amount, small.
                              TextSpan(
                                text: CurrencyFormatter.origSuffix(
                                  gig.payType == 'hourly' &&
                                          gig.hourlyRate != null
                                      ? gig.hourlyRate!
                                      : gig.budget,
                                  gig.currencyCode,
                                ),
                                style: TextStyle(
                                  color: kSub,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (gig.workDurationHours != null) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: _BoxedInfoCell(
                          label: 'WORK DURATION',
                          color: _neutralSurface(isDark),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '~${_fmtHours(gig.workDurationHours!)}',
                                style: TextStyle(
                                  color: onSurface,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  'Estimate, not a commitment',
                                  style: TextStyle(
                                    color: kSub.withValues(alpha: 0.9),
                                    fontSize: 10.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              _InfoGridCell(
                icon: Icons.calendar_today_rounded,
                label: 'SCHEDULE',
                child: Text(
                  gig.scheduledDate != null
                      ? DateFormat(
                          'EEE, MMM d · h:mm a',
                        ).format(gig.scheduledDate!)
                      : 'Flexible',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (gig.isMultiWorker) ...[
                const SizedBox(height: 12),
                _InfoGridCell(
                  icon: Icons.groups_rounded,
                  label: 'WORKERS NEEDED',
                  child: RichText(
                    text: TextSpan(
                      style: const TextStyle(
                        color: Color(0xFF2E9E6B),
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                      children: [
                        TextSpan(
                          text:
                              '${gig.openSlots} of ${gig.workerSlots} spots open',
                        ),
                        TextSpan(
                          text: ' · each worker paid independently',
                          style: TextStyle(
                            color: kSub.withValues(alpha: 0.9),
                            fontSize: 10.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              // Area only (city, province) and a ~1 km map, unless this
              // worker is on the gig AND the host approved their request
              // for the exact location (core/services/gig_location_privacy).
              _GigLocationSection(
                gig: gig,
                onGig: onGig,
                locationLabel: locationLabel,
                workerId: uid,
                dedupAddress: dedupAddress,
              ),
              const SizedBox(height: 12),
              _InfoGridCell(
                icon: Icons.bar_chart_rounded,
                label: 'EXPERIENCE',
                value: gig.experienceLevel.isNotEmpty
                    ? gig.experienceLevel
                    : '—',
              ),
              if (gig.petInfo != null) ...[
                const SizedBox(height: 18),
                PetInfoSummary(
                  info: gig.petInfo!,
                  labelStyle: TextStyle(
                    color: kSub,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                  ),
                  textColor: onSurface,
                  mutedColor: kSub,
                ),
              ],
              if (gig.images.isNotEmpty) ...[
                const SizedBox(height: 18),
                Text(
                  'PHOTOS',
                  style: TextStyle(
                    color: kSub,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(height: 8),
                GigImagesStrip(urls: gig.images, height: 110),
              ],
              if (gig.description.isNotEmpty) ...[
                const SizedBox(height: 18),
                Text(
                  'DESCRIPTION',
                  style: TextStyle(
                    color: kSub,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(height: 8),
                _ExpandableText(
                  text: gig.description,
                  style: TextStyle(color: onSurface, fontSize: 13, height: 1.4),
                ),
              ],
              if (gig.requiredSkills.isNotEmpty) ...[
                const SizedBox(height: 18),
                Text(
                  'SKILLS NEEDED',
                  style: TextStyle(
                    color: kSub,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: gig.requiredSkills.map((s) {
                    final has = workerSkills.any(
                      (ws) => ws.toLowerCase().trim() == s.toLowerCase().trim(),
                    );
                    return Container(
                      height: 28,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: has
                            ? const Color(0xFF2E9E6B).withValues(alpha: 0.12)
                            : neutralSurface,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Center(
                        widthFactor: 1,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SkillIcon(
                              s,
                              size: 13,
                              color: has ? const Color(0xFF2E9E6B) : kSub,
                              fallback: null,
                              gap: 5,
                            ),
                            Text(
                              s,
                              style: TextStyle(
                                color: has ? const Color(0xFF2E9E6B) : kSub,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
              const SizedBox(height: 18),
              Divider(
                height: 0,
                thickness: 1,
                color: Theme.of(ctx).dividerColor,
              ),
              const SizedBox(height: 14),
              // Host card (display only) — unconditional: this must render
              // regardless of whether the gig has any required skills (e.g.
              // every Quick Gig has an empty requiredSkills list), so it's
              // a sibling of the skills block above, not nested inside it.
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: _neutralSurface(isDark),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: FutureBuilder<({double? rating, String? photoUrl})>(
                  future: fetchHostInfo(gig.hostId),
                  builder: (context, snap) {
                    final photoUrl = snap.data?.photoUrl;
                    final rating = snap.data?.rating;
                    return Row(
                      children: [
                        if (photoUrl != null && photoUrl.isNotEmpty)
                          ClipOval(
                            child: CachedNetworkImage(
                              imageUrl: photoUrl,
                              width: 38,
                              height: 38,
                              fit: BoxFit.cover,
                              placeholder: (ctx, u) => _hostInitialAvatar(gig),
                              errorWidget: (ctx, u, e) => _hostInitialAvatar(gig),
                            ),
                          )
                        else
                          _hostInitialAvatar(gig),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                gig.hostName.isNotEmpty ? gig.hostName : '—',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: onSurface,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (rating != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: RichText(
                                    text: TextSpan(
                                      style: TextStyle(
                                        color: kSub,
                                        fontSize: 10.5,
                                      ),
                                      children: [
                                        const TextSpan(
                                          text: '★ ',
                                          style: TextStyle(
                                            color: Color(0xFFF0A830),
                                          ),
                                        ),
                                        TextSpan(
                                          text:
                                              '${rating.toStringAsFixed(1)} host rating',
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        TextButton(
                          // Close this sheet before opening the profile
                          // sheet instead of stacking one modal bottom
                          // sheet on top of another — nesting them here
                          // caused every open sheet to disappear together
                          // once the profile sheet's Block action
                          // triggered a rebuild.
                          onPressed: () {
                            Navigator.pop(ctx);
                            UserProfileScreen.push(
                              context,
                              uid: gig.hostId,
                              fallbackName: gig.hostName,
                              surface: 'gig_detail',
                              // Viewing the host, so this is their
                              // host-side reputation — not the worker
                              // rating they'd have from gigs they've
                              // worked themselves.
                              role: RateeRole.host,
                            );
                          },
                          child: const Text(
                            'Visit',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              if (isActive && missing.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.07),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: Colors.red.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.info_outline_rounded,
                        color: Colors.red,
                        size: 15,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Missing ${missing.length == 1 ? 'skill' : 'skills'}: ${missing.join(', ')}',
                          style: const TextStyle(
                            color: Colors.red,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 16),
              if (isActive) ...[
                // Apply / Withdraw button
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: canTapApply
                          ? const LinearGradient(
                              colors: [Color(0xFF2B6FB5), Color(0xFF1F4D80)],
                            )
                          : null,
                      color: canTapApply
                          ? null
                          : isAppliedPending
                          ? Colors.redAccent.withValues(alpha: 0.08)
                          : neutralSurface,
                      border: isAppliedPending
                          ? Border.all(
                              color: Colors.redAccent.withValues(alpha: 0.4),
                            )
                          : null,
                      borderRadius: BorderRadius.circular(15),
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(15),
                        onTap: canTapApply
                            ? () {
                                Navigator.pop(ctx);
                                if (gig.gigType == 'open') {
                                  applyToOpenGig(
                                    context,
                                    uid,
                                    workerName,
                                    gig,
                                    myLocation: myLocation,
                                    myCountryCode: myCountryCode,
                                    countryCodeCache: countryCodeCache,
                                  );
                                } else if (gig.gigType == 'offered') {
                                  onOfferedGigAccepted?.call(gig);
                                }
                              }
                            : isAppliedPending
                            ? () async {
                                final confirm =
                                    await showWithdrawApplicationModal(
                                      ctx,
                                      gigTitle: gig.title,
                                    );
                                if (confirm && ctx.mounted) {
                                  Navigator.pop(ctx);
                                  cancelGigApplication(context, uid, gig);
                                }
                              }
                            : null,
                        child: Center(
                          child: Text(
                            isAppliedPending
                                ? 'Withdraw'
                                : gig.gigType == 'offered'
                                ? "I'm In"
                                : 'Take Gig',
                            style: TextStyle(
                              color: canTapApply
                                  ? Colors.white
                                  : isAppliedPending
                                  ? Colors.redAccent
                                  : kSub,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (gig.gigType == 'open' && !isAppliedPending) ...[
                  const SizedBox(height: 10),
                  // Full width so the centred text sits in the middle.
                  SizedBox(
                    width: double.infinity,
                    child: Text(
                      "You can withdraw your application anytime before you're selected",
                      textAlign: TextAlign.center,
                      style: TextStyle(color: kSub, fontSize: 10.5),
                    ),
                  ),
                ],
              ] else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(
                    color: neutralSurface,
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: Center(
                    child: Text(
                      gig.isTaken
                          ? 'Someone is already working on this gig'
                          : 'This gig is no longer available',
                      style: TextStyle(
                        color: kSub,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }, isScrollControlled: true);
}

enum _SkillFilter { all, mySkills, specific }

enum _PinDisplayMode { default_, salary, distance }

enum _PayTypeFilter { all, hourly, flat }

// List order (eBay-style "Sort"). Newest is the default.
enum _GigSort {
  newest('Newest'),
  nearest('Nearest'),
  offers('Offers for you'),
  payHigh('Pay: highest'),
  payLow('Pay: lowest'),
  startingSoon('Starting soonest'),
  fewestApplicants('Fewest applicants'),
  oldest('Oldest');

  const _GigSort(this.label);
  final String label;
}

// map = map only, list = list only, both = the map with the list under it.
enum _GigViewMode { map, list, both }

const String _kGigsViewModePrefKey = 'gigs_view_mode';

// Rounds a coordinate to a ~1km grid so nearby gigs share one reverse-geocode
// lookup instead of firing one per gig.
String _countryCacheKey(double lat, double lng) =>
    '${(lat * 100).round()},${(lng * 100).round()}';

// Gigs-near-you list surfaces (search bar, gig cards, empty/skeleton states)
// sit on top of the dashboard's own card-colored container in dark mode, so
// using Theme.cardColor directly makes them blend in — a bit brighter than
// kCard so each card reads as distinct from the section around it.
Color _listSurfaceColor(BuildContext context) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  return isDark ? const Color(0xFF2A3B52) : Theme.of(context).cardColor;
}

// Flat neutral chip/row background (icon containers, skill chips, the "see
// on map" row, the disabled Apply state) — near-white on light, a subtle
// light-on-dark tint in dark mode instead of the hardcoded #F1F5F9-family
// hex values that stayed invisible-bright regardless of theme.
Color _neutralSurface(bool isDark) =>
    isDark ? Colors.white.withValues(alpha: 0.08) : const Color(0xFFF1F5F9);

class _GigCluster {
  final LatLng center;
  final int count;
  final GigMarkerData? singleGig;
  final List<GigMarkerData> gigs;

  const _GigCluster({
    required this.center,
    required this.count,
    required this.gigs,
    this.singleGig,
  });
}

// ─────────────────────────────────────────────────────────────────────────────
//  Gig Map Section
// ─────────────────────────────────────────────────────────────────────────────
class GigMapSection extends StatefulWidget {
  final String uid;
  final String workerName;
  final bool seekingQuickGigs;
  final ValueChanged<GigMarkerData>? onQuickGigStarted;
  final ValueChanged<GigMarkerData>? onOpenGigApplied;
  final ValueChanged<GigMarkerData>? onOfferedGigAccepted;
  final String isVerified;
  final List<String> workerSkills;
  final bool fullScreen;
  final Set<String> bookmarkedGigIds;
  final void Function(String gigId, String gigType)? onToggleBookmark;
  // External request (e.g. from the Saved tab) to jump the map to a gig's
  // location. Non-null value = "go here"; consumed and reset to null once
  // handled.
  final ValueNotifier<LatLng?>? externalFocusRequest;

  const GigMapSection({
    super.key,
    required this.uid,
    required this.workerName,
    required this.seekingQuickGigs,
    this.onQuickGigStarted,
    this.onOpenGigApplied,
    this.onOfferedGigAccepted,
    required this.isVerified,
    this.workerSkills = const [],
    this.fullScreen = false,
    this.bookmarkedGigIds = const {},
    this.onToggleBookmark,
    this.externalFocusRequest,
  });

  @override
  State<GigMapSection> createState() => _GigMapSectionState();
}

class _GigMapSectionState extends State<GigMapSection> {
  // Last resolved worker location, kept for the life of the app so that
  // reopening the map (a new State instance) can seed straight to it instead
  // of flashing the Manila default while a fresh GPS fix is fetched.
  static LatLng? _lastKnownWorkerLocation;

  GoogleMapController? _googleMapController;
  double _zoom = 12.0;
  LatLng? _myLocation;
  // Set by the gig sheet's "see on map" row when opened from list mode, so the
  // map centers on that gig instead of the worker's own location the next
  // time it mounts. Consumed once in onMapCreated, then cleared.
  LatLng? _pendingCameraTarget;
  bool _useGoogleMaps = true;
  final _osmController = fm.MapController();
  bool _osmMapReady = false;

  // Store context for use in marker callbacks
  BuildContext? _context;

  // Marker-triggered sheets (gig / cluster) are tagged with this route name so
  // we can close any that are already open before showing a new one — instead
  // of relying on a plain flag, which races when an "outside tap" dismissal
  // and a new marker tap land at the same time (e.g. two simultaneous touches)
  // and can end up popping the wrong route. popUntil only ever removes routes
  // carrying this name, so it can't reach past our own sheets into the
  // underlying screen, and it's a safe no-op if none are open.
  static const _markerSheetRouteName = 'gig_marker_sheet';

  void _openMarkerSheet(
    BuildContext context,
    WidgetBuilder builder, {
    bool isScrollControlled = false,
  }) {
    Navigator.of(
      context,
    ).popUntil((route) => route.settings.name != _markerSheetRouteName);
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: isScrollControlled,
      routeSettings: const RouteSettings(name: _markerSheetRouteName),
      builder: builder,
    );
  }

  List<GigMarkerData> _openGigs = [];
  List<GigMarkerData> _offeredGigs = [];

  // Whether each gig stream has delivered its first snapshot yet — used to
  // show a loading state in list mode instead of a premature "no gigs" empty
  // state while the initial Firestore reads are still in flight.
  //
  // Quick Gigs are intentionally NOT streamed here — they're dispatched
  // directly to one matched worker (see _startDispatchSub / DispatchOfferCard),
  // never browsed/self-started from this general feed.
  bool _openLoaded = false;
  bool _offeredLoaded = false;
  bool get _gigsStillLoading => !(_openLoaded && _offeredLoaded);

  late StreamSubscription _openSub, _offeredSub;

  // Hosts this worker has blocked — filtered out of _unfilteredGigs below so
  // a blocked host's listings disappear from the feed instantly on block
  // (and reappear instantly on unblock), without waiting for a new gig
  // snapshot to arrive.
  Set<String> _blockedHostIds = {};
  StreamSubscription? _blockedUsersSub;

  void _startBlockedUsersSub() {
    if (widget.uid.isEmpty) return;
    _blockedUsersSub = FirebaseFirestore.instance
        .collection('users')
        .doc(widget.uid)
        .snapshots()
        .listen(
          (doc) {
            final ids = (doc.data()?['blockedUsers'] as List<dynamic>? ?? [])
                .map((e) => e.toString())
                .toSet();
            if (!mounted) return;
            setState(() => _blockedHostIds = ids);
          },
          onError: (e) => debugPrint('[GigMap] blockedUsers stream error: $e'),
        );
  }

  // ── Country matching (only show gigs in the worker's own country) ─────────
  String? _myCountryCode;
  final Map<String, String> _countryCodeCache = {};
  final Set<String> _resolvingCountryKeys = {};
  final List<GigMarkerData> _pendingCountryQueue = [];
  bool _isResolvingCountries = false;

  // ── Filters ──────────────────────────────────────────────────────────────
  // Defaults (see _applyDefaultFilters): a worker with no skills yet sees
  // every gig at any distance; once they have skills, gigs matching them
  // within the smallest distance that reaches the nearest gig needing one
  // of their skills (No limit when there's none). A filter they saved
  // themselves always wins.
  _SkillFilter _skillFilter = _SkillFilter.mySkills;
  String? _specificSkill;
  // null = no radius limit. Always km internally; chips show the region's
  // unit (miles for US — see DistanceUnits). Default is 10 of the shown unit.
  double? _radiusKm = 10;
  bool _radiusTouched = false;
  // Set by _allGigs when nothing is inside the radius and it fell back to
  // the nearest gigs beyond it (null = not falling back).
  double? _nearestFallbackM;
  // Set by _allGigs when "My skills" matched nothing and it fell back to
  // every gig (so a worker with skills never lands on an empty screen).
  bool _noSkillMatches = false;
  // True until saved filters load or the worker changes one; while true the
  // defaults follow their skills (which can arrive after this screen opens).
  bool _usingDefaultFilters = true;
  List<String> _allSkillNames = [];
  // Date-only (time ignored) — null = no schedule filter. A gig with no
  // scheduledDate at all never matches once this is set (treated as stale
  // data, not "any date").
  DateTime? _scheduleDateFilter;
  // Display preference, not a data filter — doesn't affect _hasActiveFilter
  // or which gigs show up, only how each marker pin is drawn. Map-only —
  // hidden from the sheet entirely in list view.
  _PinDisplayMode _pinDisplayMode = _PinDisplayMode.default_;
  // A real data filter, unlike _pinDisplayMode — applies to both map and
  // list view.
  _PayTypeFilter _payTypeFilter = _PayTypeFilter.all;
  // Pay range on the gig's shown rate (hourly rate for hourly gigs, else the
  // budget), in the worker's currency. null = no bound on that side.
  double? _payMin;
  double? _payMax;
  // List order; a preference, not a filter (doesn't light the filter badge).
  _GigSort _sort = _GigSort.newest;

  String get _payCurrency => _userProvider.currencyCode;

  // Pay range slider stops per currency; the last stop means "no maximum".
  List<double> get _payStops => _payCurrency == 'PHP'
      ? const [0, 100, 200, 300, 500, 750, 1000, 1500, 2000, 3000, 5000, 10000]
      : const [0, 10, 15, 20, 25, 30, 40, 50, 75, 100, 200, 500];

  int _payStopIndex(double? amount, {required bool isMax}) {
    final stops = _payStops;
    if (amount == null) return isMax ? stops.length - 1 : 0;
    var best = 0;
    for (var i = 0; i < stops.length; i++) {
      if ((stops[i] - amount).abs() < (stops[best] - amount).abs()) best = i;
    }
    return best;
  }

  bool get _hasPayRange => _payMin != null || _payMax != null;

  // ── Map/List view toggle (compact section only) ────────────────────────
  // Default: map and list together, until the worker picks Map or List.
  _GigViewMode _viewMode = _GigViewMode.both;
  final _searchController = TextEditingController();
  String _searchQuery = '';
  static const int _kListPageSize = 10;
  int _visibleListCount = _kListPageSize;

  // ── Saved filters ───────────────────────────────────────────────────────
  // The worker's filter choices (skills, distance, date, pay type, pin
  // display) are saved on their account (users/{uid}.gigFilters) when the
  // filter sheet closes, so the app and the website share them. A copy on
  // this phone shows them instantly while the account copy loads; the
  // account copy wins. Same keys as the website's Browse page.
  //
  // PAUSED (2026-11-09): filters aren't saved to the account or phone for
  // now, so every app start uses the dynamic defaults (_applyDefaultFilters).
  // A choice still holds for the rest of the session (_savedFiltersCache).
  // Existing users/{uid}.gigFilters data is left in place; flip this back to
  // true to resume saving and loading it.
  static const bool _kPersistFilters = false;
  static final Map<String, Map<String, dynamic>> _savedFiltersCache = {};
  String get _filtersPrefKey => 'gig_filters_${widget.uid}';

  Map<String, dynamic> _filtersToJson() => {
    'skill': _skillFilter.name,
    'specificSkill': _specificSkill,
    'radiusKm': _radiusKm,
    'radiusSet': true, // distinguishes "No limit" (null) from not saved
    'scheduleDate': _scheduleDateFilter == null
        ? null
        : DateFormat('yyyy-MM-dd').format(_scheduleDateFilter!),
    'payType': _payTypeFilter.name,
    'pinDisplay': _pinDisplayMode.name,
    'payMin': _payMin,
    'payMax': _payMax,
    'payCurrency': _payCurrency,
    'sort': _sort.name,
  };

  void _applyDefaultFilters() {
    final hasSkills = widget.workerSkills.isNotEmpty;
    _skillFilter = hasSkills ? _SkillFilter.mySkills : _SkillFilter.all;
    _specificSkill = null;
    _radiusKm = hasSkills ? _nearestSkillGigRadius() : null;
  }

  // Smallest distance option (1, 5, 10, 50, 100 km, or miles for US) that
  // reaches the nearest open gig needing one of the worker's skills — a gig
  // 4km away gives 5km. Null (No limit) when there's no such gig, it's further than
  // 100km, or the worker's location isn't known yet.
  double? _nearestSkillGigRadius() {
    final me = _myLocation;
    if (me == null) return null;
    double? nearestKm;
    for (final g in _unfilteredGigs) {
      final needsMySkill = g.requiredSkills.any(
        (s) => widget.workerSkills.any((ws) => _matchesSkill(ws, s)),
      );
      if (!needsMySkill) continue;
      final km =
          Geolocator.distanceBetween(
            me.latitude,
            me.longitude,
            g.position.latitude,
            g.position.longitude,
          ) /
          1000;
      if (nearestKm == null || km < nearestKm) nearestKm = km;
    }
    if (nearestKm == null) return null;
    // Options are in the shown unit (miles for US); _radiusKm is km.
    for (final r in _radiusOptions) {
      if (r == null) continue;
      final km = DistanceUnits.toKm(r);
      if (nearestKm <= km) return km;
    }
    return null;
  }

  void _applyFilters(Map<String, dynamic> j) {
    _usingDefaultFilters = false;
    // A saved distance is the worker's choice; region changes keep it.
    if (j['radiusSet'] == true) _radiusTouched = true;
    T byName<T extends Enum>(List<T> values, Object? name, T fallback) =>
        values.firstWhere((v) => v.name == name, orElse: () => fallback);
    _skillFilter = byName(_SkillFilter.values, j['skill'], _skillFilter);
    _specificSkill = j['specificSkill'] as String?;
    if (_skillFilter == _SkillFilter.specific && _specificSkill == null) {
      _skillFilter = widget.workerSkills.isNotEmpty
          ? _SkillFilter.mySkills
          : _SkillFilter.all;
    }
    if (j['radiusSet'] == true) {
      _radiusKm = (j['radiusKm'] as num?)?.toDouble();
    }
    // A date that has already passed would hide every gig, so it's dropped.
    final date = DateTime.tryParse(j['scheduleDate'] as String? ?? '');
    final now = DateTime.now();
    _scheduleDateFilter =
        date != null &&
            !DateTime(
              date.year,
              date.month,
              date.day,
            ).isBefore(DateTime(now.year, now.month, now.day))
        ? date
        : null;
    _payTypeFilter = byName(_PayTypeFilter.values, j['payType'], _payTypeFilter);
    _pinDisplayMode = byName(
      _PinDisplayMode.values,
      j['pinDisplay'],
      _pinDisplayMode,
    );
    // A pay range only makes sense in the currency it was set in.
    final sameCurrency = j['payCurrency'] == _payCurrency;
    _payMin = sameCurrency ? (j['payMin'] as num?)?.toDouble() : null;
    _payMax = sameCurrency ? (j['payMax'] as num?)?.toDouble() : null;
    _sort = byName(_GigSort.values, j['sort'], _sort);
  }

  // Uids whose account copy was already read this session.
  static final Set<String> _accountFiltersLoaded = {};

  Future<void> _loadSavedFilters() async {
    final uid = widget.uid;
    if (uid.isEmpty) return;
    final cached = _savedFiltersCache[uid];
    if (cached != null) {
      _applyFilters(cached);
    } else if (_kPersistFilters) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_filtersPrefKey);
        if (raw != null && mounted) {
          final j = jsonDecode(raw) as Map<String, dynamic>;
          _savedFiltersCache[uid] = j;
          setState(() => _applyFilters(j));
        }
      } catch (e) {
        debugPrint('[GigMap] saved filters (phone): $e');
      }
    }
    if (!_kPersistFilters || _accountFiltersLoaded.contains(uid)) return;
    try {
      final snap = await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .get();
      _accountFiltersLoaded.add(uid);
      final remote = snap.data()?['gigFilters'];
      if (remote is! Map || !mounted) return;
      final j = Map<String, dynamic>.from(remote);
      _savedFiltersCache[uid] = j;
      setState(() => _applyFilters(j));
      _storeFiltersOnPhone(j);
    } catch (e) {
      debugPrint('[GigMap] saved filters (account): $e');
    }
  }

  void _storeFiltersOnPhone(Map<String, dynamic> j) {
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setString(_filtersPrefKey, jsonEncode(j)))
        .catchError((_) => false);
  }

  // Filters as they were when the sheet opened; closing it unchanged saves
  // nothing, so untouched defaults keep following the worker's skills.
  String? _filtersAtSheetOpen;

  void _saveFilters() {
    final uid = widget.uid;
    if (uid.isEmpty) return;
    final j = _filtersToJson();
    final opened = _filtersAtSheetOpen;
    _filtersAtSheetOpen = null;
    if (opened != null && opened == jsonEncode(j)) return;
    _usingDefaultFilters = false;
    final before = _savedFiltersCache[uid];
    _savedFiltersCache[uid] = j;
    // Only write when something changed: every write to the user doc also
    // wakes its Cloud Function triggers.
    if (!_kPersistFilters) return;
    if (before != null && jsonEncode(before) == jsonEncode(j)) return;
    _storeFiltersOnPhone(j);
    // Tells the worker their choice sticks for next time.
    if (mounted) SnackbarHelper.showSuccess(context, 'Filters saved');
    FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .update({'gigFilters': j})
        .catchError((Object e) => debugPrint('[GigMap] save filters: $e'));
  }

  Future<void> _loadSavedViewMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_kGigsViewModePrefKey);
      final mode = _GigViewMode.values.where((m) => m.name == saved).firstOrNull;
      if (mode != null && mode != _viewMode && mounted) {
        setState(() => _viewMode = mode);
      }
    } catch (_) {}
  }

  bool get _showsMap => _viewMode != _GigViewMode.list;
  bool get _showsList => _viewMode != _GigViewMode.map;

  // Something wants the map on screen (focus a gig, show the nearest):
  // switch to it only from list-only, so "Both" keeps its list.
  void _ensureMapVisible() {
    if (!_showsMap) _setViewMode(_GigViewMode.map);
  }

  void _setViewMode(_GigViewMode mode) {
    if (mode == _viewMode) return;
    setState(() => _viewMode = mode);
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setString(_kGigsViewModePrefKey, mode.name))
        .catchError((_) => false);
  }

  // ── Fetch full skill list from Firestore /skills (used by Specific Skill filter)
  Future<void> _fetchAllSkills() async {
    try {
      final snap = await CachedReads.query(
        FirebaseFirestore.instance.collection('skills'),
        key: 'skills',
        maxAge: CachedReads.referenceMaxAge,
      );
      final names =
          snap.docs
              .where((d) => d.id != '_counter')
              .map((d) => (d.data()['name'] as String?) ?? d.id)
              .where((s) => s.isNotEmpty)
              .toList()
            ..sort();
      if (mounted) setState(() => _allSkillNames = names);
    } catch (_) {}
  }

  // ── Custom marker icon cache ─────────────────────────────────────────────
  final Map<String, BitmapDescriptor> _icons = {};

  // Marker bitmaps are drawn once (in logical points) then rasterized to a
  // fixed pixel size — without accounting for the device's pixel density,
  // that rasterization is too low-res on any retina/high-DPI phone, so any
  // text on the marker (salary pill, cluster count) comes out an unreadable
  // blur. Drawing at this scale, then telling BitmapDescriptor.bytes the
  // intended on-screen width/height explicitly, keeps the on-map size the
  // same while giving text enough real pixels to render sharp.
  double get _markerPixelRatio =>
      ui.PlatformDispatcher.instance.views.first.devicePixelRatio;

  Future<BitmapDescriptor> _makeMarkerIcon(Color color, {String? label}) async {
    const px = 20.0;
    const r = 8.0;
    const cx = px / 2;
    const cy = px / 2;
    final scale = _markerPixelRatio;

    final rec = ui.PictureRecorder();
    final can = Canvas(rec)..scale(scale);

    // Fill
    can.drawCircle(const Offset(cx, cy), r, Paint()..color = color);
    // White border
    can.drawCircle(
      const Offset(cx, cy),
      r,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    if (label != null) {
      final fs = label.length <= 2 ? 7.0 : 5.5;
      final textPainter = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: fs,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      textPainter.paint(
        can,
        Offset(cx - textPainter.width / 2, cy - textPainter.height / 2),
      );
    }

    final img = await rec.endRecording().toImage(
      (px * scale).ceil(),
      (px * scale).ceil(),
    );
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    // Explicit width/height (logical points) rather than imagePixelRatio —
    // tells the platform view exactly what on-screen size to render at,
    // instead of relying on a ratio it has to back-calculate itself.
    return BitmapDescriptor.bytes(
      data!.buffer.asUint8List(),
      width: px,
      height: px,
    );
  }

  Future<void> _loadBaseIcons() async {
    try {
      final results = await Future.wait([
        _makeMarkerIcon(kAmber),
        _makeMarkerIcon(kBlue),
        _makeMarkerIcon(const Color(0xFF8B5CF6)),
        _makeMarkerIcon(const Color(0xFF22D3EE)),
        _makeMarkerIcon(const Color(0xFFF97316), label: '…'),
      ]);
      _icons['quick'] = results[0];
      _icons['open'] = results[1];
      _icons['offered'] = results[2];
      _icons['location'] = results[3];
      _icons['cluster_default'] = results[4];
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('[GigMap] icon load error: $e');
    }
  }

  BitmapDescriptor _gigIcon(String type) =>
      _icons[type] ?? BitmapDescriptor.defaultMarkerWithHue(_hueForType(type));

  // ── Skill-icon pins (default pin display) ────────────────────────────────
  // A gig whose first required skill has a GSIN sub-category icon (see
  // SkillIconService) gets a slightly larger circle with that icon in white;
  // anything else keeps the plain dot. Bitmaps are cached per type + icon.
  final Set<String> _skillPinRequested = {};

  String? _skillIconUrlFor(GigMarkerData g) => g.requiredSkills.isEmpty
      ? null
      : SkillIconService.instance.urlForSkill(g.requiredSkills.first);

  void _onSkillIconsChanged() {
    if (mounted) setState(() {});
  }

  BitmapDescriptor _resolveGigPin(GigMarkerData g) {
    final url = _skillIconUrlFor(g);
    if (url == null) return _gigIcon(g.gigType);
    final key = 'skill_${g.gigType}_$url';
    final cached = _icons[key];
    if (cached != null) return cached;
    // Plain dot until the icon bitmap is ready (or if it fails to load).
    if (_skillPinRequested.add(key)) {
      _makeSkillPinIcon(_colorForType(g.gigType), url).then((icon) {
        if (icon == null) return;
        _icons[key] = icon;
        if (mounted) setState(() {});
      });
    }
    return _gigIcon(g.gigType);
  }

  Future<BitmapDescriptor?> _makeSkillPinIcon(Color color, String url) async {
    try {
      final info = await vg.loadPicture(SvgNetworkLoader(url), null);
      const px = 28.0;
      const r = 12.5;
      const c = px / 2;
      const iconSize = 15.0;
      final scale = _markerPixelRatio;

      final rec = ui.PictureRecorder();
      final can = Canvas(rec)..scale(scale);
      can.drawCircle(const Offset(c, c), r, Paint()..color = color);
      can.drawCircle(
        const Offset(c, c),
        r,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );

      final size = info.size;
      if (size.width > 0 && size.height > 0) {
        final longest = size.width > size.height ? size.width : size.height;
        final fit = iconSize / longest;
        can.save();
        can.translate(c - size.width * fit / 2, c - size.height * fit / 2);
        can.scale(fit);
        // Tint the whole icon white in one layer.
        can.saveLayer(
          Offset.zero & size,
          Paint()
            ..colorFilter = const ColorFilter.mode(
              Colors.white,
              BlendMode.srcIn,
            ),
        );
        can.drawPicture(info.picture);
        can.restore();
        can.restore();
      }
      info.picture.dispose();

      final img = await rec.endRecording().toImage(
        (px * scale).ceil(),
        (px * scale).ceil(),
      );
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) return null;
      return BitmapDescriptor.bytes(
        data.buffer.asUint8List(),
        width: px,
        height: px,
      );
    } catch (e) {
      debugPrint('[GigMap] skill pin ($url): $e');
      return null;
    }
  }

  BitmapDescriptor _resolveClusterIcon(int count) {
    final key = 'cluster_$count';
    if (_icons.containsKey(key)) return _icons[key]!;
    final label = count > 99 ? '99+' : '$count';
    _makeMarkerIcon(const Color(0xFFF97316), label: label).then((icon) {
      _icons[key] = icon;
      if (mounted) setState(() {});
    });
    return _icons['cluster_default'] ??
        BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueOrange);
  }

  // ── Pill pin (Pin Display: Salary / Distance) ────────────────────────────
  // A pill-shaped bitmap showing a short label (formatted budget or
  // distance) instead of a plain dot. Sized to the text since labels vary
  // a lot ("$50" vs "₱12,500", "850 m" vs "12.4 km"). Uses TextPainter (not
  // the raw dart:ui ParagraphBuilder) to paint the label — TextPainter is
  // the standard Flutter API for painting styled text onto a Canvas and is
  // what every Text widget uses internally.
  Future<BitmapDescriptor> _makePillMarkerIcon(
    Color color,
    String label,
  ) async {
    const fontSize = 11.0;
    const paddingH = 8.0;
    const paddingV = 4.0;

    final textPainter = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.bold,
          fontSize: fontSize,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    const tailWidth = 10.0;
    const tailHeight = 6.0;

    final width = textPainter.width + paddingH * 2;
    final pillHeight = textPainter.height + paddingV * 2;
    final height = pillHeight + tailHeight;
    final scale = _markerPixelRatio;

    final rec = ui.PictureRecorder();
    final can = Canvas(rec)..scale(scale);
    final rrect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, width, pillHeight),
      Radius.circular(pillHeight / 2),
    );
    // Pointer tail, drawn first so the pill's rounded bottom edge sits
    // cleanly on top of it — points at the marker's actual coordinate.
    final tailPath = Path()
      ..moveTo(width / 2 - tailWidth / 2, pillHeight - 1)
      ..lineTo(width / 2 + tailWidth / 2, pillHeight - 1)
      ..lineTo(width / 2, height)
      ..close();
    can.drawPath(tailPath, Paint()..color = color);
    can.drawRRect(rrect, Paint()..color = color);
    can.drawRRect(
      rrect,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    textPainter.paint(can, Offset(paddingH, paddingV));

    final img = await rec.endRecording().toImage(
      (width * scale).ceil(),
      (height * scale).ceil(),
    );
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return BitmapDescriptor.bytes(
      data!.buffer.asUint8List(),
      width: width,
      height: height,
    );
  }

  BitmapDescriptor _resolvePillIcon(String gigType, String label) {
    final key = 'pill_${gigType}_$label';
    final cached = _icons[key];
    if (cached != null) return cached;
    _makePillMarkerIcon(_colorForType(gigType), label).then((icon) {
      _icons[key] = icon;
      if (mounted) setState(() {});
    });
    // Falls back to the plain dot for this gig type while the pill renders.
    return _gigIcon(gigType);
  }

  // null when the worker's own location isn't known yet — callers fall
  // back to the plain dot rather than showing a meaningless distance.
  String? _distanceLabel(GigMarkerData gig) {
    final loc = _myLocation;
    if (loc == null) return null;
    final meters = Geolocator.distanceBetween(
      loc.latitude,
      loc.longitude,
      gig.position.latitude,
      gig.position.longitude,
    );
    return _fmtDistance(meters);
  }

  // "$X/hr" for hourly gigs (the rate), plain "$X" for flat gigs (the total)
  // — same distinction as the PAY cell in the gig detail sheet.
  String _salaryLabel(GigMarkerData gig) {
    if (gig.payType == 'hourly' && gig.hourlyRate != null) {
      return '${CurrencyFormatter.pay(gig.hourlyRate!, gig.currencyCode)}/hr';
    }
    return CurrencyFormatter.pay(gig.budget, gig.currencyCode);
  }

  late final CurrentUserProvider _userProvider;

  @override
  void initState() {
    super.initState();
    _userProvider = context.read<CurrentUserProvider>();
    ViewedGigsStore.instance.load(widget.uid);
    ViewedGigsStore.instance.viewed.addListener(_onViewedChanged);
    _myLocation =
        (_userProvider.lastLat != null && _userProvider.lastLng != null)
        ? LatLng(_userProvider.lastLat!, _userProvider.lastLng!)
        : _lastKnownWorkerLocation;
    // Login/restore kicks off the GPS fetch that feeds the provider's cached
    // location WITHOUT awaiting it, so this screen routinely finishes
    // mounting (the read above) before that fetch lands — the provider only
    // has a value already on a second+ visit within the same app process.
    // Listening picks up the first-visit case too, once it arrives.
    _userProvider.addListener(_onProviderLocationChanged);
    DistanceUnits.region.addListener(_onRegionChanged);
    DistanceUnits.ensure(context);
    if (DistanceUnits.miles) _radiusKm = DistanceUnits.toKm(10);
    _loadBaseIcons();
    SkillIconService.instance.icons.addListener(_onSkillIconsChanged);
    // Converted "≈" prices refresh when rates arrive or the currency changes.
    DisplayCurrency.changes.addListener(_onSkillIconsChanged);
    SkillIconService.instance.ensureLoaded();
    _fetchAllSkills();
    _applyDefaultFilters();
    _loadSavedFilters();
    if (!widget.fullScreen) _loadSavedViewMode();
    final db = FirebaseFirestore.instance;
    _startOpenSub(db);
    _startOfferedSub(db);
    _startBlockedUsersSub();
    _initMap();
    widget.externalFocusRequest?.addListener(_handleExternalFocusRequest);
    // Home may already be mounted (IndexedStack keeps tabs alive) when the
    // Saved tab fires a request, so check for one waiting right away too.
    _handleExternalFocusRequest();
  }

  void _handleExternalFocusRequest() {
    final target = widget.externalFocusRequest?.value;
    if (target == null) return;
    _ensureMapVisible();
    if (_useGoogleMaps) {
      final controller = _googleMapController;
      if (controller != null) {
        controller.animateCamera(CameraUpdate.newLatLngZoom(target, 19.0));
      } else {
        _pendingCameraTarget = target;
      }
    } else if (_osmMapReady) {
      _osmController.move(ll.LatLng(target.latitude, target.longitude), 19.0);
    } else {
      _pendingCameraTarget = target;
    }
    widget.externalFocusRequest!.value = null;
  }

  // Region known → miles or km. Keep the default "10" in the shown unit
  // until the worker picks a distance themselves.
  void _onRegionChanged() {
    if (!mounted) return;
    setState(() {
      if (!_radiusTouched && !_usingDefaultFilters) {
        _radiusKm = DistanceUnits.toKm(10);
      }
    });
  }

  // Nothing inside the worker's distance → nearest gigs instead: pan the
  // map to show the worker and the nearest one.
  void _showNearestOnMap() {
    final me = _myLocation;
    final gigs = _allGigs;
    if (me == null || gigs.isEmpty) return;
    final g = gigs.first.position; // nearest-first while falling back
    final south = me.latitude < g.latitude ? me.latitude : g.latitude;
    final north = me.latitude < g.latitude ? g.latitude : me.latitude;
    final west = me.longitude < g.longitude ? me.longitude : g.longitude;
    final east = me.longitude < g.longitude ? g.longitude : me.longitude;
    _ensureMapVisible();
    if (_useGoogleMaps) {
      _googleMapController?.animateCamera(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(southwest: LatLng(south, west), northeast: LatLng(north, east)),
          60,
        ),
      );
    } else if (_osmMapReady) {
      _osmController.fitCamera(
        fm.CameraFit.bounds(
          bounds: fm.LatLngBounds(ll.LatLng(south, west), ll.LatLng(north, east)),
          padding: const EdgeInsets.all(60),
        ),
      );
    }
  }

  // The fallback notes above the map/list: "no gigs need your skills" and
  // "nothing within your distance". Empty when neither applies.
  // [overMap]: drawn on top of the full-screen map, where plain text would be
  // unreadable, so the skills note keeps its card there.
  Widget _buildFallbackBanners({bool showButton = true, bool overMap = false}) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_noSkillMatches)
          overMap ? _buildNoSkillMatchesBanner() : _buildNoSkillMatchesNote(),
        if (_nearestFallbackM != null)
          _buildNearestFallbackBanner(showButton: showButton),
      ],
    );
  }

  static const _noSkillMatchesText =
      'No gigs for your skills yet. Add more in your Toolchest.';

  Widget _buildNoSkillMatchesNote() {
    return Padding(
      padding: EdgeInsets.only(bottom: 10),
      child: Text(
        _noSkillMatchesText,
        textAlign: TextAlign.center,
        style: TextStyle(color: kSub, fontSize: 12, height: 1.35),
      ),
    );
  }

  Widget _buildNoSkillMatchesBanner() {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kAmber.withValues(alpha: 0.6)),
      ),
      child: Row(
        children: [
          const Icon(Icons.work_outline_rounded, color: kAmber, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _noSkillMatchesText,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontSize: 12,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNearestFallbackBanner({bool showButton = true}) {
    final nearest = _nearestFallbackM;
    final radius = _radiusKm;
    if (nearest == null || radius == null) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kAmber.withValues(alpha: 0.6)),
      ),
      child: Row(
        children: [
          const Icon(Icons.near_me_rounded, color: kAmber, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'No gigs within ${DistanceUnits.formatKmRounded(radius)}. '
              'Showing the nearest — ${DistanceUnits.format(nearest)} away.',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontSize: 12,
                height: 1.3,
              ),
            ),
          ),
          if (showButton)
            TextButton(
              onPressed: _showNearestOnMap,
              child: const Text('Show', style: TextStyle(fontWeight: FontWeight.w700)),
            )
          else
            const SizedBox(width: 6),
        ],
      ),
    );
  }

  void _onProviderLocationChanged() {
    if (!mounted || _myLocation != null) return;
    final lat = _userProvider.lastLat;
    final lng = _userProvider.lastLng;
    if (lat == null || lng == null) return;
    final loc = LatLng(lat, lng);
    setState(() => _myLocation = loc);
    _lastKnownWorkerLocation = loc;
    _resolveMyCountry(loc);
    if (_useGoogleMaps) {
      _googleMapController?.animateCamera(
        CameraUpdate.newLatLngZoom(loc, 14.0),
      );
    } else if (_osmMapReady) {
      _osmController.move(ll.LatLng(loc.latitude, loc.longitude), 14.0);
    }
  }

  Future<void> _initMap() async {
    final hasGms = await GmsAvailability.isAvailable;
    if (mounted) setState(() => _useGoogleMaps = hasGms);
    _fetchAndCenterMap();
  }

  Future<void> _fetchAndCenterMap() async {
    try {
      bool enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text(
                'Location is off. Enable GPS to center the map on you.',
              ),
              action: SnackBarAction(
                label: 'Enable',
                onPressed: () => Geolocator.openLocationSettings(),
              ),
            ),
          );
        }
        return;
      }
      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                perm == LocationPermission.deniedForever
                    ? 'Location permanently denied. Enable it in app settings.'
                    : 'Location permission denied.',
              ),
              action: perm == LocationPermission.deniedForever
                  ? SnackBarAction(
                      label: 'Settings',
                      onPressed: () => Geolocator.openAppSettings(),
                    )
                  : null,
            ),
          );
        }
        return;
      }
      // Cheap, cached fix first so the map can jump straight to roughly the
      // right place instead of sitting on the Manila default while the slow
      // high-accuracy fix below is still resolving.
      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null && mounted && _myLocation == null) {
        final quickLoc = LatLng(lastKnown.latitude, lastKnown.longitude);
        setState(() => _myLocation = quickLoc);
        _lastKnownWorkerLocation = quickLoc;
        if (mounted) {
          context.read<CurrentUserProvider>().setLastLocation(
            quickLoc.latitude,
            quickLoc.longitude,
          );
        }
        _resolveMyCountry(quickLoc);
        // The view mode can switch (e.g. saved preference loads as 'list')
        // while this await was pending, tearing down the GoogleMap widget —
        // animating its controller afterwards throws, which the catch below
        // would otherwise misreport as a location failure.
        if (_showsMap) {
          if (_useGoogleMaps) {
            _googleMapController?.animateCamera(
              CameraUpdate.newLatLngZoom(quickLoc, 14.0),
            );
          } else if (_osmMapReady) {
            _osmController.move(
              ll.LatLng(quickLoc.latitude, quickLoc.longitude),
              14.0,
            );
          }
        }
      }

      // Falls back to the last known position when a fresh fix is slow.
      final pos = await currentPositionOrLastKnown();
      if (!mounted) return;
      final loc = LatLng(pos.latitude, pos.longitude);
      setState(() => _myLocation = loc);
      _lastKnownWorkerLocation = loc;
      context.read<CurrentUserProvider>().setLastLocation(
        loc.latitude,
        loc.longitude,
      );
      _resolveMyCountry(loc);
      // Same view-mode race as the last-known-position branch above.
      if (_showsMap) {
        if (_useGoogleMaps) {
          _googleMapController?.animateCamera(
            CameraUpdate.newLatLngZoom(loc, 14.0),
          );
        } else if (_osmMapReady) {
          _osmController.move(ll.LatLng(loc.latitude, loc.longitude), 14.0);
        }
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not get your location.')),
        );
      }
    }
  }

  // Reverse-geocodes the worker's own position to find which country they're
  // in, so the map can hide gigs posted from elsewhere. Retries a few times
  // with backoff since this single lookup gates the entire filter — if it
  // never resolves, no country filtering happens at all.
  Future<void> _resolveMyCountry(LatLng loc) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) await Future.delayed(Duration(seconds: attempt * 2));
      final code = await countryCodeFromCoordinates(
        loc.latitude,
        loc.longitude,
      );
      if (!mounted) return;
      if (code != null) {
        debugPrint(
          '[GigMap] resolved worker country: $code (from ${loc.latitude}, ${loc.longitude})',
        );
        setState(() => _myCountryCode = code);
        return;
      }
    }
    debugPrint(
      '[GigMap] could not resolve worker\'s own country after retries',
    );
  }

  // Queues gigs whose country isn't cached yet (grouped by a ~1km grid key so
  // nearby gigs share one lookup) onto a single shared queue, drained one at
  // a time to stay within Nominatim's rate limit regardless of how many of
  // the three gig streams triggered this at once.
  void _ensureCountriesResolved(List<GigMarkerData> gigs) {
    for (final g in gigs) {
      final key = _countryCacheKey(g.position.latitude, g.position.longitude);
      if (_countryCodeCache.containsKey(key) ||
          _resolvingCountryKeys.contains(key)) {
        continue;
      }
      _resolvingCountryKeys.add(key);
      _pendingCountryQueue.add(g);
    }
    _drainCountryQueue();
  }

  Future<void> _drainCountryQueue() async {
    if (_isResolvingCountries) return;
    _isResolvingCountries = true;
    try {
      while (_pendingCountryQueue.isNotEmpty) {
        final g = _pendingCountryQueue.removeAt(0);
        final key = _countryCacheKey(g.position.latitude, g.position.longitude);
        String? code;
        // A failed lookup is never cached (so it isn't permanently treated as
        // "unknown country" and left visible forever) — retry a few times
        // with backoff before giving up for this pass.
        for (var attempt = 0; attempt < 3 && code == null; attempt++) {
          if (attempt > 0) await Future.delayed(Duration(seconds: attempt * 2));
          code = await countryCodeFromCoordinates(
            g.position.latitude,
            g.position.longitude,
          );
        }
        _resolvingCountryKeys.remove(key);
        if (!mounted) return;
        final resolvedCode = code;
        if (resolvedCode != null) {
          debugPrint(
            '[GigMap] resolved gig ${g.id} (${g.title}) country: $resolvedCode',
          );
          setState(() => _countryCodeCache[key] = resolvedCode);
        } else {
          debugPrint(
            '[GigMap] country lookup failed for gig ${g.id}, will retry on next update',
          );
        }
        await Future.delayed(const Duration(milliseconds: 1100));
      }
    } finally {
      _isResolvingCountries = false;
    }
  }

  @override
  void didUpdateWidget(GigMapSection old) {
    super.didUpdateWidget(old);
    if (old.uid != widget.uid) ViewedGigsStore.instance.load(widget.uid);
    // Skills load after this screen opens, and a worker can add their
    // first skill later: keep untouched defaults in step with them.
    if (_usingDefaultFilters &&
        _filtersAtSheetOpen == null &&
        old.workerSkills.isEmpty != widget.workerSkills.isEmpty) {
      _applyDefaultFilters();
    }
  }

  // Open gigs still taking workers, plus ones already underway: those stay
  // visible (taken, at the bottom of the list) instead of vanishing.
  static const _kOpenGigListStatuses = [
    'open',
    'partially_filled',
    'filled',
    'in_progress',
    'navigating',
    'arrived',
    'working',
    'task_complete',
    'payment',
    'cancellation_requested',
  ];

  void _startOpenSub(FirebaseFirestore db) {
    _openSub = db
        .collection('open_gigs')
        .where('status', whereIn: _kOpenGigListStatuses)
        .snapshots()
        .listen(
          (s) {
            final all = s.docs
                .where((d) => (d.data()['hostId'] as String?) != widget.uid)
                .map(
                  (d) => gigMarkerFromDoc(
                    d.id,
                    d.data(),
                    'open',
                    workerUid: widget.uid,
                  ),
                )
                .whereType<GigMarkerData>()
                // The worker's own gig in progress isn't someone else's.
                .where((g) => g.assignedWorkerId != widget.uid)
                .toList();
            setState(() {
              _openGigs = all;
              _openLoaded = true;
            });
            _ensureCountriesResolved(all);
          },
          onError: (e) {
            debugPrint('[GigMap] open stream error: $e');
            if (mounted) setState(() => _openLoaded = true);
          },
        );
  }

  void _startOfferedSub(FirebaseFirestore db) {
    _offeredSub = db
        .collection('offered_gigs')
        .where('workerId', isEqualTo: widget.uid)
        .where('status', isEqualTo: 'offered')
        .snapshots()
        .listen(
          (s) {
            final all = s.docs
                .map((d) => gigMarkerFromDoc(d.id, d.data(), 'offered'))
                .whereType<GigMarkerData>()
                .toList();
            setState(() {
              _offeredGigs = all;
              _offeredLoaded = true;
            });
            _ensureCountriesResolved(all);
          },
          onError: (e) {
            debugPrint('[GigMap] offered stream error: $e');
            if (mounted) setState(() => _offeredLoaded = true);
          },
        );
  }

  static const _kFarGigThresholdKm = 50.0;

  Future<void> _showDifferentCountryDialog() {
    return showDialog<void>(
      context: context,
      builder: (dCtx) {
        final isDark = Theme.of(dCtx).brightness == Brightness.dark;
        return AlertDialog(
          backgroundColor: Theme.of(dCtx).cardColor,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          contentPadding: const EdgeInsets.fromLTRB(24, 28, 24, 20),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.redAccent.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.public_off_rounded,
                  color: Colors.redAccent,
                  size: 34,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'This gig is out of reach',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Theme.of(dCtx).colorScheme.onSurface,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                "This gig is based in a different country than yours, so you can't take it from here. Try one closer to home instead.",
                style: TextStyle(
                  fontSize: 13,
                  color: isDark ? Colors.grey.shade400 : Colors.grey.shade600,
                  height: 1.4,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 22),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(dCtx),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: kAmber,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                  child: const Text(
                    'Got it',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _applyToOpenGig(GigMarkerData gig) async {
    final myLoc = _myLocation;
    if (myLoc != null) {
      final myCountry =
          _myCountryCode ??
          await countryCodeFromCoordinates(myLoc.latitude, myLoc.longitude);
      final gigCountryKey = _countryCacheKey(
        gig.position.latitude,
        gig.position.longitude,
      );
      final gigCountry =
          _countryCodeCache[gigCountryKey] ??
          await countryCodeFromCoordinates(
            gig.position.latitude,
            gig.position.longitude,
          );
      if (myCountry != null && gigCountry != null && myCountry != gigCountry) {
        if (!mounted) return;
        await _showDifferentCountryDialog();
        return;
      }
    }
    if (myLoc != null) {
      final distKm =
          Geolocator.distanceBetween(
            myLoc.latitude,
            myLoc.longitude,
            gig.position.latitude,
            gig.position.longitude,
          ) /
          1000;
      if (distKm >= _kFarGigThresholdKm) {
        if (!mounted) return;
        final proceed = await showDialog<bool>(
          context: context,
          builder: (dCtx) {
            final isDark = Theme.of(dCtx).brightness == Brightness.dark;
            return AlertDialog(
              backgroundColor: Theme.of(dCtx).cardColor,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
              ),
              contentPadding: const EdgeInsets.fromLTRB(24, 28, 24, 20),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: kAmber.withValues(alpha: 0.1),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.social_distance_rounded,
                      color: kAmber,
                      size: 34,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'This gig is quite far from you.',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(dCtx).colorScheme.onSurface,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'It\'s about ${DistanceUnits.formatKmRounded(distKm)} from your current location. Make sure you\'re able to travel there before you take it.',
                    style: TextStyle(
                      fontSize: 13,
                      color: isDark
                          ? Colors.grey.shade400
                          : Colors.grey.shade600,
                      height: 1.4,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 22),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(dCtx, false),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: kSub,
                            side: BorderSide(
                              color: Theme.of(dCtx).dividerColor,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 13),
                          ),
                          child: const Text(
                            'Go back',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: ElevatedButton(
                          onPressed: () => Navigator.pop(dCtx, true),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: kAmber,
                            foregroundColor: Colors.white,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 13),
                          ),
                          child: const Text(
                            'Take Gig Anyway',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
        if (proceed != true || !mounted) return;
      }
    }
    try {
      final snap = await FirebaseFirestore.instance
          .collection('open_gigs')
          .doc(gig.id)
          .get();

      if (!snap.exists) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('This gig no longer exists.'),
              backgroundColor: Colors.redAccent,
            ),
          );
        }
        return;
      }
      final currentStatus = snap.data()?['status'] as String? ?? '';
      final workerSlots = (snap.data()?['workerSlots'] as num?)?.toInt() ?? 1;
      final filledSlotCount =
          (snap.data()?['filledSlotCount'] as num?)?.toInt() ?? 0;
      // Multi-slot gigs keep accepting applicants past the initial 'open'
      // status (it moves to 'partially_filled' once the first worker is
      // assigned) as long as capacity remains; single-slot gigs are
      // unchanged — 'open' is the only status that still has room.
      final stillAcceptingApplicants = workerSlots > 1
          ? (currentStatus == 'open' || currentStatus == 'partially_filled') &&
                filledSlotCount < workerSlots
          : currentStatus == 'open';
      if (!stillAcceptingApplicants) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('This gig is no longer available.'),
              backgroundColor: Colors.orange,
            ),
          );
        }
        return;
      }

      // Prevent double-apply
      final existing = List<dynamic>.from(snap.data()?['applicants'] ?? []);
      final alreadyApplied = existing.any(
        (a) => (a as Map<String, dynamic>)['workerId'] == widget.uid,
      );
      if (alreadyApplied) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('You\'ve already put in for this gig.'),
              backgroundColor: Colors.orange,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }

      final pendingBy = await workerPendingCancellationRequestedBy(widget.uid);
      if (pendingBy != null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(pendingCancellationBlockMessage(pendingBy)),
              backgroundColor: Colors.orange,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }

      if (await workerHasActiveGig(widget.uid)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'You need to finish your current gig before taking another one.',
              ),
              backgroundColor: Colors.orange,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }

      await FirebaseFirestore.instance
          .collection('open_gigs')
          .doc(gig.id)
          .update({
            'applicants': FieldValue.arrayUnion([
              {'workerId': widget.uid, 'workerName': widget.workerName},
            ]),
          });

      // Notify the host — fire-and-forget so a failure doesn't block the apply flow
      unawaited(
        FirebaseFirestore.instance.collection('notifications').add({
          'userId': gig.hostId,
          'category': 'new_applicant',
          'message': '${widget.workerName} applied to your gig "${gig.title}"',
          'workerName': widget.workerName,
          'workerId': widget.uid,
          'gigId': gig.id,
          'gigTitle': gig.title,
          'createdAt': FieldValue.serverTimestamp(),
        }),
      );

      if (mounted) {
        unawaited(showApplicationSentModal(context, gigTitle: gig.title));
      }
    } catch (e) {
      debugPrint('[GigMap] apply to open gig error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              "Couldn't submit your application. Please try again.",
            ),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  // Withdraws this worker's pending application — only valid while they're
  // still in the gig's `applicants` array (i.e. not yet selected; once a
  // host picks them, _selectWorker moves them into the `workers`
  // subcollection and removes them from `applicants`, so this naturally
  // stops applying at that point).
  Future<void> _cancelApplication(GigMarkerData gig) async {
    try {
      final gigRef = FirebaseFirestore.instance
          .collection('open_gigs')
          .doc(gig.id);
      final snap = await gigRef.get();
      final applicants = List<dynamic>.from(snap.data()?['applicants'] ?? []);
      final mine = applicants.firstWhere(
        (a) => (a as Map<String, dynamic>)['workerId'] == widget.uid,
        orElse: () => null,
      );
      if (mine == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'This application is no longer pending — it may have already been accepted.',
              ),
              backgroundColor: Colors.orange,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }
      // Exact-value match required for arrayRemove — using the entry read
      // straight off the doc guarantees the map matches what's stored.
      await gigRef.update({
        'applicants': FieldValue.arrayRemove([mine]),
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Application withdrawn.'),
            backgroundColor: Colors.orange,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      debugPrint('[GigMap] cancel application error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              "Couldn't withdraw your application. Please try again.",
            ),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _userProvider.removeListener(_onProviderLocationChanged);
    DistanceUnits.region.removeListener(_onRegionChanged);
    SkillIconService.instance.icons.removeListener(_onSkillIconsChanged);
    DisplayCurrency.changes.removeListener(_onSkillIconsChanged);
    ViewedGigsStore.instance.viewed.removeListener(_onViewedChanged);
    widget.externalFocusRequest?.removeListener(_handleExternalFocusRequest);
    _googleMapController?.dispose();
    _osmController.dispose();
    _openSub.cancel();
    _offeredSub.cancel();
    _blockedUsersSub?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  List<GigMarkerData> get _visibleOfferedGigs =>
      _offeredGigs.where((g) => !_blockedHostIds.contains(g.hostId)).toList();

  // Region: workers in the Philippines only see Philippine gigs, workers in
  // the US (and anywhere else — USD is the default) only see US gigs. The
  // worker's region is their location currency (CurrentUserProvider: PH →
  // PHP, else USD, re-detected on every app resume). A gig's region is the
  // country saved when it was posted (place.countryCode), or its currency
  // for older gigs without one. Gigs a host offered to this worker directly
  // always show.
  bool get _viewerInPh => _userProvider.currencyCode == 'PHP';

  // Some gigs (e.g. bulk-created ones whose address lookup failed) have no
  // saved country and a USD price even though they're in the Philippines,
  // so the map position is checked before the currency.
  static bool _isPhGig(GigMarkerData g) {
    final c = g.place['countryCode'];
    if (c != null && c.isNotEmpty) return c.toUpperCase() == 'PH';
    final country = g.place['country'];
    if (country != null && country.isNotEmpty) {
      return country.toLowerCase().contains('philippines');
    }
    if (g.address.toLowerCase().contains('philippines')) return true;
    final inPhBox = _inPhilippines(g.position.latitude, g.position.longitude);
    if (inPhBox != null) return inPhBox;
    return g.currencyCode == 'PHP';
  }

  /// Rough Philippines bounding box (Sabah, Malaysia carved out of the
  /// south-west corner). null for 0,0 / missing coordinates.
  static bool? _inPhilippines(double lat, double lng) {
    if (lat == 0 && lng == 0) return null;
    final inBox = lat >= 4.2 && lat <= 21.5 && lng >= 116.0 && lng <= 127.0;
    final sabah = lat < 7.4 && lng < 119.3;
    return inBox && !sabah;
  }

  List<GigMarkerData> get _unfilteredGigs {
    final inPh = _viewerInPh;
    return [
      ..._openGigs.where((g) => _isPhGig(g) == inPh),
      ..._offeredGigs,
    ].where((g) => !_blockedHostIds.contains(g.hostId)).toList();
  }

  bool _matchesSkill(String skill, String other) =>
      skill.toLowerCase().trim() == other.toLowerCase().trim();

  List<GigMarkerData> get _allGigs => _filteredGigs();

  // [applyRadius] false: a typed search looks past the distance limit, so
  // searching another city or ZIP finds its gigs.
  List<GigMarkerData> _filteredGigs({bool applyRadius = true}) {
    final unfiltered = _unfilteredGigs;
    var gigs = unfiltered;
    _noSkillMatches = false;

    switch (_skillFilter) {
      case _SkillFilter.all:
        break;
      case _SkillFilter.mySkills:
        gigs = gigs
            .where(
              (g) =>
                  g.requiredSkills.isEmpty ||
                  g.customSkill ||
                  g.requiredSkills.any(
                    (s) =>
                        widget.workerSkills.any((ws) => _matchesSkill(ws, s)),
                  ),
            )
            .toList();
        // No gig needs their skills → show every gig, with a note.
        if (gigs.isEmpty && unfiltered.isNotEmpty) {
          gigs = unfiltered;
          _noSkillMatches = true;
        }
      case _SkillFilter.specific:
        final skill = _specificSkill;
        if (skill != null) {
          gigs = gigs
              .where(
                (g) => g.requiredSkills.any((s) => _matchesSkill(s, skill)),
              )
              .toList();
        }
    }

    final myLoc = _myLocation;

    final scheduleDate = _scheduleDateFilter;
    if (scheduleDate != null) {
      gigs = gigs.where((g) {
        final d = g.scheduledDate;
        // A "Flexible" gig (no scheduledDate — see post_open_gig_screen.dart's
        // Anytime toggle) is available every day, so it always matches a
        // date filter instead of being excluded.
        if (d == null) return true;
        return d.year == scheduleDate.year &&
            d.month == scheduleDate.month &&
            d.day == scheduleDate.day;
      }).toList();
    }

    switch (_payTypeFilter) {
      case _PayTypeFilter.all:
        break;
      case _PayTypeFilter.hourly:
        gigs = gigs.where((g) => g.payType == 'hourly').toList();
      case _PayTypeFilter.flat:
        gigs = gigs.where((g) => g.payType != 'hourly').toList();
    }

    // Pay range is in the worker's currency; gigs in another currency are
    // compared at their converted amount (the "≈" price they see). Only when
    // no rate is known yet are they left out.
    if (_hasPayRange) {
      final min = _payMin, max = _payMax, ccy = _payCurrency;
      gigs = gigs.where((g) {
        final raw = g.payType == 'hourly' && g.hourlyRate != null
            ? g.hourlyRate!
            : g.budget;
        final pay = DisplayCurrency.convert(raw, g.currencyCode, ccy);
        if (pay == null) return false;
        return (min == null || pay >= min) && (max == null || pay <= max);
      }).toList();
    }

    gigs = _sorted(gigs);

    // Distance last, so that when nothing is inside the worker's radius we
    // can fall back to the nearest gigs that match every other filter.
    if (!applyRadius) return gigs;
    _nearestFallbackM = null;
    final radiusKm = _radiusKm;
    if (radiusKm != null && myLoc != null) {
      double dist(GigMarkerData g) => Geolocator.distanceBetween(
        myLoc.latitude,
        myLoc.longitude,
        g.position.latitude,
        g.position.longitude,
      );
      final inside = gigs.where((g) => dist(g) <= radiusKm * 1000).toList();
      if (inside.isNotEmpty || gigs.isEmpty) return inside;
      final byDistance = [...gigs]..sort((a, b) => dist(a).compareTo(dist(b)));
      final nearest = byDistance.take(_kNearestFallbackCount).toList();
      _nearestFallbackM = dist(nearest.first);
      return _sorted(nearest);
    }

    return gigs;
  }

  static const int _kNearestFallbackCount = 10;

  // Orders the list by [_sort]. Ties (and gigs missing the sorted value,
  // which go last) fall back to newest posted first.
  List<GigMarkerData> _sorted(List<GigMarkerData> gigs) {
    int newest(GigMarkerData a, GigMarkerData b) {
      final ca = a.createdAt, cb = b.createdAt;
      if (ca == null && cb == null) return 0;
      if (ca == null) return 1;
      if (cb == null) return -1;
      return cb.compareTo(ca);
    }

    // Missing values (null) last, then [cmp], then newest.
    int nullsLast<T extends Comparable<dynamic>>(T? x, T? y, {bool desc = false}) {
      if (x == null && y == null) return 0;
      if (x == null) return 1;
      if (y == null) return -1;
      return desc ? y.compareTo(x) : x.compareTo(y);
    }

    final me = _myLocation;
    final ccy = _payCurrency;
    double? dist(GigMarkerData g) => me == null
        ? null
        : Geolocator.distanceBetween(
            me.latitude, me.longitude, g.position.latitude, g.position.longitude);
    // Shown pay in the worker's currency.
    // Pay in the worker's currency (converted the same way as the "≈"
    // prices shown); unknown rate → sorted last.
    double? pay(GigMarkerData g) => DisplayCurrency.convert(
          g.payType == 'hourly' && g.hourlyRate != null ? g.hourlyRate! : g.budget,
          g.currencyCode,
          ccy,
        );
    final now = DateTime.now();
    // Upcoming dates first (soonest), then flexible, then past dates.
    DateTime? start(GigMarkerData g) {
      final d = g.scheduledDate;
      return d == null || d.isBefore(now.subtract(const Duration(hours: 1))) ? null : d;
    }

    final cache = <String, double?>{};
    int cmp(GigMarkerData a, GigMarkerData b) {
      switch (_sort) {
        case _GigSort.newest:
          return newest(a, b);
        case _GigSort.oldest:
          return -newest(a, b);
        case _GigSort.nearest:
          return nullsLast(
            cache.putIfAbsent('d${a.id}', () => dist(a)),
            cache.putIfAbsent('d${b.id}', () => dist(b)),
          );
        case _GigSort.offers:
          // Gigs a host offered to this worker first.
          final oa = a.gigType == 'offered' ? 0 : 1;
          final ob = b.gigType == 'offered' ? 0 : 1;
          return oa.compareTo(ob);
        case _GigSort.payHigh:
          return nullsLast(pay(a), pay(b), desc: true);
        case _GigSort.payLow:
          return nullsLast(pay(a), pay(b));
        case _GigSort.startingSoon:
          return nullsLast(start(a), start(b));
        case _GigSort.fewestApplicants:
          // Open gigs with the least competition; others after.
          final fa = a.gigType == 'open' ? a.applicantCount : null;
          final fb = b.gigType == 'open' ? b.applicantCount : null;
          return nullsLast(fa, fb);
      }
    }

    return [...gigs]..sort((a, b) {
      // Taken gigs (someone already working) always go last.
      if (a.isTaken != b.isTaken) return a.isTaken ? 1 : -1;
      final c = cmp(a, b);
      return c != 0 ? c : newest(a, b);
    });
  }

  void _setSort(_GigSort sort) {
    setState(() {
      _sort = sort;
      _visibleListCount = _kListPageSize;
    });
    _saveFilters();
  }

  // "Sort: Newest ▾" above the list.
  Widget _buildSortButton(BuildContext context, {required int count}) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final noLocation = _myLocation == null;
    return Row(
      children: [
        Expanded(
          child: Text(
            count == 1 ? '1 gig' : '$count gigs',
            style: TextStyle(color: kSub, fontSize: 12),
          ),
        ),
        PopupMenuButton<_GigSort>(
          tooltip: 'Sort',
          initialValue: _sort,
          onSelected: _setSort,
          position: PopupMenuPosition.under,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          itemBuilder: (_) => [
            for (final s in _GigSort.values)
              PopupMenuItem(
                value: s,
                enabled: !(s == _GigSort.nearest && noLocation),
                height: 40,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        s == _GigSort.nearest && noLocation
                            ? 'Nearest (turn on location)'
                            : s.label,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: s == _sort ? FontWeight.w700 : FontWeight.w400,
                        ),
                      ),
                    ),
                    if (s == _sort)
                      const Icon(Icons.check_rounded, size: 18, color: kAmber),
                  ],
                ),
              ),
          ],
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: _listSurfaceColor(context),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Theme.of(context).dividerColor),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.swap_vert_rounded, size: 16, color: kSub),
                const SizedBox(width: 4),
                Text(
                  'Sort: ${_sort.label}',
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(Icons.expand_more_rounded, size: 16, color: kSub),
              ],
            ),
          ),
        ),
      ],
    );
  }

  bool get _hasActiveFilter =>
      _skillFilter != _SkillFilter.all ||
      _radiusKm != null ||
      _scheduleDateFilter != null ||
      _payTypeFilter != _PayTypeFilter.all ||
      _hasPayRange;

  static double _gridSize(double zoom) {
    if (zoom < 10) return 0.15;
    if (zoom < 11) return 0.08;
    if (zoom < 12) return 0.04;
    if (zoom < 13) return 0.02;
    if (zoom < 14) return 0.008;
    if (zoom < 16) return 0.0005;
    return 0.0002; // ≈ 22 m — always cluster gigs this close together
  }

  // Map pins (and their area circles) skip taken gigs; the list still shows
  // them, sorted to the bottom.
  List<_GigCluster> _buildClusters() {
    final all = _allGigs.where((g) => !g.isTaken);
    final gridSize = _gridSize(_zoom);

    final Map<String, List<GigMarkerData>> grid = {};
    for (final g in all) {
      final latKey = (g.position.latitude / gridSize).floor();
      final lngKey = (g.position.longitude / gridSize).floor();
      grid.putIfAbsent('$latKey:$lngKey', () => []).add(g);
    }

    return grid.values.map((group) {
      final avgLat =
          group.fold(0.0, (s, g) => s + g.position.latitude) / group.length;
      final avgLng =
          group.fold(0.0, (s, g) => s + g.position.longitude) / group.length;
      return _GigCluster(
        center: LatLng(avgLat, avgLng),
        count: group.length,
        gigs: group,
        singleGig: group.length == 1 ? group.first : null,
      );
    }).toList();
  }

  double _hueForType(String type) {
    switch (type) {
      case 'open':
        return BitmapDescriptor.hueBlue;
      case 'offered':
        return BitmapDescriptor.hueViolet;
      default:
        return BitmapDescriptor.hueYellow;
    }
  }

  // Gig locations are public only to ~1 km (GigLocationPrivacy), so each
  // lone gig pin also gets a soft 1 km circle once zoomed in far enough for
  // it to mean something; zoomed out the pins and clusters stay as they are.
  static const double _kGigAreaRadiusM = 1000;
  static const double _kGigAreaMinZoom = 12.5;

  Iterable<_GigCluster> get _singleGigClustersForAreas => _zoom < _kGigAreaMinZoom
      ? const []
      : _buildClusters().where((c) => c.count == 1 && c.singleGig != null);

  Set<Circle> _buildGigAreas() => {
    for (final c in _singleGigClustersForAreas)
      Circle(
        circleId: CircleId('area_${c.singleGig!.id}'),
        center: c.center,
        radius: _kGigAreaRadiusM,
        fillColor: cardAccentForType(c.singleGig!.gigType).withValues(alpha: 0.08),
        strokeColor: cardAccentForType(c.singleGig!.gigType).withValues(alpha: 0.4),
        strokeWidth: 1,
      ),
  };

  List<Marker> _buildGoogleMarkers() {
    final markers = _buildClusters().map((cluster) {
      if (cluster.count == 1 && cluster.singleGig != null) {
        final singleGig = cluster.singleGig!;
        final pillLabel = switch (_pinDisplayMode) {
          _PinDisplayMode.salary => _salaryLabel(singleGig),
          _PinDisplayMode.distance => _distanceLabel(singleGig),
          _PinDisplayMode.default_ => null,
        };
        return Marker(
          markerId: MarkerId(singleGig.id),
          position: cluster.center,
          icon: pillLabel != null
              ? _resolvePillIcon(singleGig.gigType, pillLabel)
              : _resolveGigPin(singleGig),
          // The pill has a pointer tail below it — anchor to the tail's
          // tip (bottom-center of the bitmap) instead of the default
          // center, so it actually points at the gig's coordinate.
          anchor: pillLabel != null
              ? const Offset(0.5, 1.0)
              : const Offset(0.5, 0.5),
          onTap: () {
            final ctx = _context;
            if (ctx != null) _showGigSheet(ctx, singleGig);
          },
        );
      }

      return Marker(
        markerId: MarkerId(
          'cluster_${cluster.center.latitude}_${cluster.center.longitude}',
        ),
        position: cluster.center,
        icon: _resolveClusterIcon(cluster.count),
        onTap: () {
          final ctx = _context;
          if (ctx != null) _showClusterSheet(ctx, cluster.gigs);
        },
      );
    }).toList();

    if (_myLocation != null) {
      markers.add(
        Marker(
          markerId: const MarkerId('my_location'),
          position: _myLocation!,
          icon:
              _icons['location'] ??
              BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueCyan),
          infoWindow: InfoWindow(
            title: widget.workerName.isNotEmpty
                ? widget.workerName
                : 'Your Location',
          ),
          zIndex: 10,
        ),
      );
    }

    return markers;
  }

  ll.LatLng _toLL(LatLng pos) => ll.LatLng(pos.latitude, pos.longitude);

  Color _colorForType(String type) {
    switch (type) {
      case 'open':
        return kBlue;
      case 'offered':
        return const Color(0xFF8B5CF6);
      default:
        return kAmber;
    }
  }

  IconData _iconForType(String type) {
    switch (type) {
      case 'open':
        return Icons.workspace_premium_outlined;
      case 'offered':
        return Icons.send_rounded;
      default:
        return Icons.flash_on_rounded;
    }
  }

  Widget _buildOsmMap() {
    final clusters = _buildClusters();
    final osmMarkers = <fm.Marker>[];
    for (final cluster in clusters) {
      if (cluster.count == 1 && cluster.singleGig != null) {
        final gig = cluster.singleGig!;
        final color = _colorForType(gig.gigType);
        void onTapGig() {
          final ctx = _context;
          if (ctx != null) _showGigSheet(ctx, gig);
        }

        final pillLabel = switch (_pinDisplayMode) {
          _PinDisplayMode.salary => _salaryLabel(gig),
          _PinDisplayMode.distance => _distanceLabel(gig),
          _PinDisplayMode.default_ => null,
        };
        if (pillLabel != null) {
          final label = pillLabel;
          // fm.Marker needs an explicit size (no intrinsic sizing) — estimate
          // from the label length since it varies a lot ("$50" vs "₱12,500").
          final width = (label.length * 7.0 + 20).clamp(40.0, 90.0);
          const pillHeight = 26.0;
          const tailHeight = 6.0;
          osmMarkers.add(
            fm.Marker(
              point: _toLL(cluster.center),
              width: width,
              height: pillHeight + tailHeight,
              // Anchor to the tail's tip, not the widget's center, so it
              // actually points at the gig's coordinate.
              alignment: Alignment.bottomCenter,
              child: GestureDetector(
                onTap: onTapGig,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(pillHeight / 2),
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: const [
                          BoxShadow(color: Colors.black26, blurRadius: 4),
                        ],
                      ),
                      child: Center(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                    CustomPaint(
                      size: const Size(10, tailHeight),
                      painter: _PinTailPainter(color),
                    ),
                  ],
                ),
              ),
            ),
          );
        } else {
          osmMarkers.add(
            fm.Marker(
              point: _toLL(cluster.center),
              width: 32,
              height: 32,
              child: GestureDetector(
                onTap: onTapGig,
                child: Container(
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                    boxShadow: const [
                      BoxShadow(color: Colors.black26, blurRadius: 4),
                    ],
                  ),
                  // Skill icon when it has one, else the gig type's icon.
                  // (Photos show in the list only, not on the map.)
                  child: Center(
                    child: gig.requiredSkills.isNotEmpty
                        ? SkillIcon(
                            gig.requiredSkills.first,
                            color: Colors.white,
                            size: 16,
                            fallback: _iconForType(gig.gigType),
                          )
                        : Icon(
                            _iconForType(gig.gigType),
                            color: Colors.white,
                            size: 16,
                          ),
                  ),
                ),
              ),
            ),
          );
        }
      } else {
        osmMarkers.add(
          fm.Marker(
            point: _toLL(cluster.center),
            width: 36,
            height: 36,
            child: GestureDetector(
              onTap: () {
                final ctx = _context;
                if (ctx != null) _showClusterSheet(ctx, cluster.gigs);
              },
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.orange,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                  boxShadow: const [
                    BoxShadow(color: Colors.black26, blurRadius: 4),
                  ],
                ),
                child: Center(
                  child: Text(
                    '${cluster.count}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }
    if (_myLocation != null) {
      osmMarkers.add(
        fm.Marker(
          point: _toLL(_myLocation!),
          width: 28,
          height: 28,
          child: Container(
            decoration: BoxDecoration(
              color: Colors.cyan,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
              boxShadow: const [
                BoxShadow(color: Colors.black26, blurRadius: 4),
              ],
            ),
            child: const Icon(
              Icons.person_rounded,
              color: Colors.white,
              size: 14,
            ),
          ),
        ),
      );
    }
    return fm.FlutterMap(
      mapController: _osmController,
      options: fm.MapOptions(
        initialCenter: _pendingCameraTarget != null
            ? _toLL(_pendingCameraTarget!)
            : _myLocation != null
            ? _toLL(_myLocation!)
            : const ll.LatLng(14.5995, 120.9842),
        initialZoom: _pendingCameraTarget != null ? 19.0 : _zoom,
        // On the dashboard the map is a preview: a finger on it scrolls the
        // page; tapping opens the full-screen map (see _buildMapBlock).
        interactionOptions: widget.fullScreen
            ? const fm.InteractionOptions()
            : const fm.InteractionOptions(flags: fm.InteractiveFlag.none),
        onMapReady: () {
          if (!mounted) return;
          setState(() => _osmMapReady = true);
          final pending = _pendingCameraTarget;
          if (pending != null) {
            _osmController.move(_toLL(pending), 19.0);
            _pendingCameraTarget = null;
          }
        },
        onPositionChanged: (camera, _) {
          final newZoom = camera.zoom;
          if ((newZoom - _zoom).abs() >= 0.3) setState(() => _zoom = newZoom);
        },
      ),
      children: [
        fm.TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.giggre.mobile',
        ),
        fm.CircleLayer(
          circles: [
            for (final c in _singleGigClustersForAreas)
              fm.CircleMarker(
                point: ll.LatLng(c.center.latitude, c.center.longitude),
                radius: _kGigAreaRadiusM,
                useRadiusInMeter: true,
                color: cardAccentForType(c.singleGig!.gigType).withValues(alpha: 0.08),
                borderColor: cardAccentForType(c.singleGig!.gigType).withValues(alpha: 0.4),
                borderStrokeWidth: 1,
              ),
          ],
        ),
        fm.MarkerLayer(markers: osmMarkers),
      ],
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  //  Bottom sheet: single gig
  // ─────────────────────────────────────────────────────────────────────────
  void _onViewedChanged() {
    if (mounted) setState(() {});
  }

  void _showGigSheet(BuildContext context, GigMarkerData gig) {
    // Opening a gig (list card or map pin) marks it viewed: its list title
    // turns from bold to regular.
    ViewedGigsStore.instance.markViewed(widget.uid, gig.id);
    showFullGigDetailSheet(
      context,
      gig: gig,
      uid: widget.uid,
      workerName: widget.workerName,
      isVerified: widget.isVerified,
      workerSkills: widget.workerSkills,
      bookmarkedGigIds: widget.bookmarkedGigIds,
      onToggleBookmark: widget.onToggleBookmark,
      myLocation: _myLocation,
      myCountryCode: _myCountryCode,
      countryCodeCache: _countryCodeCache,
      onOfferedGigAccepted: widget.onOfferedGigAccepted,
    );
  }

  // Same fullscreen map the "expand" button opens.
  void _openFullScreenMap(BuildContext context) {
    // Filters changed on the full-screen map carry back here.
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => Scaffold(
          body: GigMapSection(
            fullScreen: true,
            uid: widget.uid,
            workerName: widget.workerName,
            seekingQuickGigs: widget.seekingQuickGigs,
            onQuickGigStarted: widget.onQuickGigStarted,
            onOpenGigApplied: widget.onOpenGigApplied,
            onOfferedGigAccepted: widget.onOfferedGigAccepted,
            isVerified: widget.isVerified,
            workerSkills: widget.workerSkills,
            bookmarkedGigIds: widget.bookmarkedGigIds,
            onToggleBookmark: widget.onToggleBookmark,
          ),
        ),
      ),
    ).then((_) {
      if (!mounted) return;
      final saved = _savedFiltersCache[widget.uid];
      if (saved != null) setState(() => _applyFilters(saved));
    });
  }

  // ─────────────────────────────────────────────────────────────────────────
  //  Bottom sheet: cluster list
  // ─────────────────────────────────────────────────────────────────────────
  void _showClusterSheet(BuildContext context, List<GigMarkerData> gigs) {
    _openMarkerSheet(context, (ctx) {
      final cardColor = Theme.of(ctx).cardColor;
      final onSurface = Theme.of(ctx).colorScheme.onSurface;
      final isDark = Theme.of(ctx).brightness == Brightness.dark;
      return Container(
        margin: const EdgeInsets.all(16),
        padding: const EdgeInsets.fromLTRB(0, 20, 0, 16),
        decoration: BoxDecoration(
          color: cardColor,
          borderRadius: BorderRadius.circular(24),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: kBorder,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: kAmber.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.work_outline_rounded,
                      color: kAmber,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${gigs.length} Gigs in this area',
                        style: TextStyle(
                          color: onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        'Tap a gig to see details',
                        style: TextStyle(color: kSub, fontSize: 11),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Divider(
              color: isDark
                  ? kBorder.withValues(alpha: 0.5)
                  : Colors.grey.withValues(alpha: 0.15),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.45,
              ),
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                itemCount: gigs.length,
                separatorBuilder: (_, i) => Divider(
                  height: 1,
                  color: isDark
                      ? kBorder.withValues(alpha: 0.4)
                      : Colors.grey.withValues(alpha: 0.1),
                ),
                itemBuilder: (_, i) {
                  final g = gigs[i];
                  final typeColor = g.gigType == 'open'
                      ? kBlue
                      : g.gigType == 'offered'
                      ? const Color(0xFF8B5CF6)
                      : kAmber;
                  final typeLabel = g.gigType == 'open'
                      ? 'Open'
                      : g.gigType == 'offered'
                      ? 'Offered'
                      : 'Quick';
                  final missing =
                      g.gigType == 'open' && g.requiredSkills.isNotEmpty
                      ? g.requiredSkills
                            .where(
                              (s) => !widget.workerSkills.any(
                                (ws) =>
                                    ws.toLowerCase().trim() ==
                                    s.toLowerCase().trim(),
                              ),
                            )
                            .toList()
                      : <String>[];
                  return ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    onTap: () {
                      Navigator.pop(ctx);
                      _showGigSheet(context, g);
                    },
                    leading: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: typeColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      // Photo, else skill icon, else the handshake.
                      clipBehavior: Clip.antiAlias,
                      child: Center(
                        child: g.images.isNotEmpty
                            ? GigThumb(
                                url: g.images.first,
                                size: 44,
                                fallback: Icon(Icons.handshake_outlined, color: typeColor, size: 20),
                              )
                            : g.requiredSkills.isNotEmpty
                            ? SkillIcon(
                                g.requiredSkills.first,
                                color: typeColor,
                                size: 20,
                              )
                            : Icon(
                                Icons.handshake_outlined,
                                color: typeColor,
                                size: 20,
                              ),
                      ),
                    ),
                    title: Text(
                      g.title,
                      style: TextStyle(
                        color: onSurface,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: typeColor.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                typeLabel,
                                style: TextStyle(
                                  color: typeColor,
                                  fontSize: 10,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _salaryLabel(g),
                              style: TextStyle(
                                color: kAmberText,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (g.isMultiWorker) ...[
                              const SizedBox(width: 8),
                              Text(
                                '${g.openSlots}/${g.workerSlots} spots',
                                style: const TextStyle(
                                  color: Color(0xFF2E9E6B),
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (missing.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            'Missing: ${missing.join(', ')}',
                            style: const TextStyle(
                              color: Colors.red,
                              fontSize: 10,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ],
                    ),
                    // Taking/accepting a gig now only happens from the full
                    // detail sheet (which has its own verification + skill
                    // checks) — this list is just a quick way to find the
                    // right gig among the cluster, not to instantly apply.
                    trailing: TextButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _showGigSheet(context, g);
                      },
                      style: TextButton.styleFrom(
                        backgroundColor: typeColor.withValues(alpha: 0.1),
                        foregroundColor: typeColor,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text(
                        'View Gig',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      );
    }, isScrollControlled: true);
  }

  // ─────────────────────────────────────────────────────────────────────────
  //  Filter sheet — skill + radius
  // ─────────────────────────────────────────────────────────────────────────
  // Distance slider stops, in the shown unit (km, or mi in the US); the last
  // stop (null) is "Any". Also the steps the skills default radius snaps to.
  static const List<double?> _radiusOptions = [
    1, 2, 5, 10, 15, 25, 50, 75, 100, null,
  ];

  // Slider position for a radius in km: the closest stop (saved filters from
  // the old chips, or a region switch, may sit between stops).
  int _radiusStopIndex(double? radiusKm) {
    if (radiusKm == null) return _radiusOptions.length - 1;
    var best = 0;
    var bestDiff = double.infinity;
    for (var i = 0; i < _radiusOptions.length; i++) {
      final r = _radiusOptions[i];
      if (r == null) continue;
      final diff = (DistanceUnits.toKm(r) - radiusKm).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        best = i;
      }
    }
    return best;
  }

  void _showFilterSheet(BuildContext context) {
    final skills = _allSkillNames;
    _filtersAtSheetOpen = jsonEncode(_filtersToJson());
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) {
        final cardColor = Theme.of(ctx).cardColor;
        final onSurface = Theme.of(ctx).colorScheme.onSurface;
        final isDark = Theme.of(ctx).brightness == Brightness.dark;

        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            // Hierarchy: sheet title → group (Gigs, Where & when, Pay,
            // Order & display) → field label → the chosen value in amber.
            final matchCount = _allGigs.length;

            Widget groupTitle(String text) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                text,
                style: TextStyle(
                  color: onSurface,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
            );

            Widget sectionTitle(String text) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                text,
                style: TextStyle(
                  color: onSurface.withValues(alpha: 0.65),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            );

            Widget choiceChip({
              required String label,
              required bool selected,
              required VoidCallback onTap,
            }) {
              return GestureDetector(
                onTap: onTap,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? kAmber.withValues(alpha: 0.15)
                        : (isDark
                              ? Colors.white.withValues(alpha: 0.05)
                              : Colors.black.withValues(alpha: 0.04)),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: selected ? kAmber : Theme.of(ctx).dividerColor,
                    ),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      color: selected ? kAmber : onSurface,
                      fontSize: 12,
                      fontWeight: selected
                          ? FontWeight.bold
                          : FontWeight.normal,
                    ),
                  ),
                ),
              );
            }

            // Drawer: attached to the bottom, drag the handle to expand or
            // pull down to dismiss.
            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.75,
              minChildSize: 0.4,
              maxChildSize: 0.92,
              builder: (_, scrollController) => Container(
                decoration: BoxDecoration(
                  color: cardColor,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(24),
                  ),
                ),
                child: Column(
                  children: [
                    // Drag handle
                    Padding(
                      padding: const EdgeInsets.only(top: 10, bottom: 6),
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: kSub.withValues(alpha: 0.4),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        controller: scrollController,
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Filter Gigs',
                                        style: TextStyle(
                                          color: onSurface,
                                          fontSize: 19,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        _hasActiveFilter
                                            ? '${matchCount == 1 ? '1 gig matches' : '$matchCount gigs match'} your filters'
                                            : 'Showing all gigs',
                                        style: TextStyle(
                                          color: kSub,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                TextButton(
                                  onPressed:
                                      !_hasActiveFilter &&
                                          _sort == _GigSort.newest
                                      ? null
                                      : () {
                                          setSheetState(() {
                                            _skillFilter = _SkillFilter.all;
                                            _specificSkill = null;
                                            _radiusKm = null;
                                            _radiusTouched = true;
                                            _scheduleDateFilter = null;
                                            _pinDisplayMode =
                                                _PinDisplayMode.default_;
                                            _payTypeFilter = _PayTypeFilter.all;
                                            _payMin = null;
                                            _payMax = null;
                                            _sort = _GigSort.newest;
                                          });
                                          setState(() {
                                            _skillFilter = _SkillFilter.all;
                                            _specificSkill = null;
                                            _radiusKm = null;
                                            _radiusTouched = true;
                                            _scheduleDateFilter = null;
                                            _pinDisplayMode =
                                                _PinDisplayMode.default_;
                                            _payTypeFilter = _PayTypeFilter.all;
                                            _payMin = null;
                                            _payMax = null;
                                            _sort = _GigSort.newest;
                                          });
                                        },
                                  style: TextButton.styleFrom(
                                    foregroundColor: kAmber,
                                    disabledForegroundColor: kSub.withValues(
                                      alpha: 0.5,
                                    ),
                                  ),
                                  child: const Text(
                                    'Reset',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 20),
                            groupTitle('Gigs'),
                            sectionTitle('Skills'),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                choiceChip(
                                  label: 'All Gigs',
                                  selected: _skillFilter == _SkillFilter.all,
                                  onTap: () {
                                    setSheetState(
                                      () => _skillFilter = _SkillFilter.all,
                                    );
                                    setState(
                                      () => _skillFilter = _SkillFilter.all,
                                    );
                                  },
                                ),
                                choiceChip(
                                  label: 'Matches My Skills',
                                  selected:
                                      _skillFilter == _SkillFilter.mySkills,
                                  onTap: () {
                                    setSheetState(
                                      () =>
                                          _skillFilter = _SkillFilter.mySkills,
                                    );
                                    setState(
                                      () =>
                                          _skillFilter = _SkillFilter.mySkills,
                                    );
                                  },
                                ),
                                choiceChip(
                                  label: 'Specific Skill',
                                  selected:
                                      _skillFilter == _SkillFilter.specific,
                                  onTap: skills.isEmpty
                                      ? () {}
                                      : () {
                                          setSheetState(() {
                                            _skillFilter =
                                                _SkillFilter.specific;
                                            _specificSkill ??= skills.first;
                                          });
                                          setState(() {
                                            _skillFilter =
                                                _SkillFilter.specific;
                                            _specificSkill ??= skills.first;
                                          });
                                        },
                                ),
                              ],
                            ),
                            if (_skillFilter == _SkillFilter.specific) ...[
                              const SizedBox(height: 12),
                              if (skills.isEmpty)
                                Text(
                                  'Loading skills…',
                                  style: TextStyle(color: kSub, fontSize: 12),
                                )
                              else
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? Colors.white.withValues(alpha: 0.05)
                                        : Colors.black.withValues(alpha: 0.04),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: Theme.of(ctx).dividerColor,
                                    ),
                                  ),
                                  child: DropdownButtonHideUnderline(
                                    child: DropdownButton<String>(
                                      value: skills.contains(_specificSkill)
                                          ? _specificSkill
                                          : skills.first,
                                      isExpanded: true,
                                      icon: Icon(
                                        Icons.keyboard_arrow_down_rounded,
                                        color: kSub,
                                      ),
                                      style: TextStyle(
                                        color: onSurface,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                      ),
                                      dropdownColor: cardColor,
                                      borderRadius: BorderRadius.circular(12),
                                      items: skills
                                          .map(
                                            (s) => DropdownMenuItem(
                                              value: s,
                                              child: Text(s),
                                            ),
                                          )
                                          .toList(),
                                      onChanged: (s) {
                                        if (s == null) return;
                                        setSheetState(() => _specificSkill = s);
                                        setState(() => _specificSkill = s);
                                      },
                                    ),
                                  ),
                                ),
                            ],
                            const SizedBox(height: 22),
                            Divider(
                              height: 1,
                              color: Theme.of(ctx).dividerColor,
                            ),
                            const SizedBox(height: 18),
                            groupTitle('Where & when'),
                            sectionTitle('Distance'),
                            Builder(
                              builder: (_) {
                                final stop = _radiusStopIndex(_radiusKm);
                                final r = _radiusOptions[stop];
                                final first = _radiusOptions.first!;
                                String fmt(double v) =>
                                    '${v.toStringAsFixed(0)} ${DistanceUnits.unit}';
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      r == null
                                          ? 'Any distance'
                                          : 'Within ${fmt(r)}',
                                      style: TextStyle(
                                        color: kAmberText,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    SliderTheme(
                                      data: SliderTheme.of(ctx).copyWith(
                                        activeTrackColor: kAmber,
                                        inactiveTrackColor: kAmber.withValues(
                                          alpha: 0.2,
                                        ),
                                        thumbColor: kAmber,
                                        overlayColor: kAmber.withValues(
                                          alpha: 0.15,
                                        ),
                                        activeTickMarkColor: Colors.white
                                            .withValues(alpha: 0.7),
                                        inactiveTickMarkColor: kAmber
                                            .withValues(alpha: 0.5),
                                        trackHeight: 4,
                                        showValueIndicator:
                                            ShowValueIndicator.never,
                                      ),
                                      child: Slider(
                                        value: stop.toDouble(),
                                        min: 0,
                                        max: (_radiusOptions.length - 1)
                                            .toDouble(),
                                        divisions: _radiusOptions.length - 1,
                                        semanticFormatterCallback: (v) {
                                          final o = _radiusOptions[v.round()];
                                          return o == null
                                              ? 'Any distance'
                                              : 'Within ${fmt(o)}';
                                        },
                                        // Live in the sheet while dragging; the
                                        // list and map refilter once on release.
                                        onChanged: (v) {
                                          final o = _radiusOptions[v.round()];
                                          _radiusTouched = true;
                                          setSheetState(
                                            () => _radiusKm = o == null
                                                ? null
                                                : DistanceUnits.toKm(o),
                                          );
                                        },
                                        onChangeEnd: (_) => setState(() {}),
                                      ),
                                    ),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text(
                                            fmt(first),
                                            style: TextStyle(
                                              color: kSub,
                                              fontSize: 11,
                                            ),
                                          ),
                                          Text(
                                            'Any',
                                            style: TextStyle(
                                              color: kSub,
                                              fontSize: 11,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                            if (_radiusKm != null && _myLocation != null) ...[
                              const SizedBox(height: 8),
                              Text(
                                'If nothing is within this distance, the nearest gigs are shown instead.',
                                style: TextStyle(color: kSub, fontSize: 11),
                              ),
                            ],
                            if (_radiusKm != null && _myLocation == null) ...[
                              const SizedBox(height: 10),
                              Text(
                                'Your location isn\'t available yet — distance filter will apply once located.',
                                style: TextStyle(color: kSub, fontSize: 11),
                              ),
                            ],
                            const SizedBox(height: 18),
                            sectionTitle('Schedule'),
                            Row(
                              children: [
                                GestureDetector(
                                  onTap: () async {
                                    final now = DateTime.now();
                                    final picked = await showDatePicker(
                                      context: ctx,
                                      initialDate: _scheduleDateFilter ?? now,
                                      firstDate: now.subtract(
                                        const Duration(days: 365),
                                      ),
                                      lastDate: now.add(
                                        const Duration(days: 365),
                                      ),
                                      builder: (dctx, child) => Theme(
                                        data: Theme.of(dctx).copyWith(
                                          colorScheme: Theme.of(dctx)
                                              .colorScheme
                                              .copyWith(
                                                primary: kAmber,
                                                onPrimary: Colors.white,
                                              ),
                                        ),
                                        child: child!,
                                      ),
                                    );
                                    if (picked == null) return;
                                    setSheetState(
                                      () => _scheduleDateFilter = picked,
                                    );
                                    setState(
                                      () => _scheduleDateFilter = picked,
                                    );
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: _scheduleDateFilter != null
                                          ? kAmber.withValues(alpha: 0.15)
                                          : (isDark
                                                ? Colors.white.withValues(
                                                    alpha: 0.05,
                                                  )
                                                : Colors.black.withValues(
                                                    alpha: 0.04,
                                                  )),
                                      borderRadius: BorderRadius.circular(20),
                                      border: Border.all(
                                        color: _scheduleDateFilter != null
                                            ? kAmber
                                            : Theme.of(ctx).dividerColor,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.event_rounded,
                                          size: 14,
                                          color: _scheduleDateFilter != null
                                              ? kAmber
                                              : onSurface,
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          _scheduleDateFilter != null
                                              ? DateFormat(
                                                  'EEE, MMM d',
                                                ).format(_scheduleDateFilter!)
                                              : 'Any date',
                                          style: TextStyle(
                                            color: _scheduleDateFilter != null
                                                ? kAmber
                                                : onSurface,
                                            fontSize: 12,
                                            fontWeight:
                                                _scheduleDateFilter != null
                                                ? FontWeight.bold
                                                : FontWeight.normal,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                if (_scheduleDateFilter != null) ...[
                                  const SizedBox(width: 8),
                                  GestureDetector(
                                    onTap: () {
                                      setSheetState(
                                        () => _scheduleDateFilter = null,
                                      );
                                      setState(
                                        () => _scheduleDateFilter = null,
                                      );
                                    },
                                    child: Icon(
                                      Icons.close_rounded,
                                      size: 18,
                                      color: kSub,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 22),
                            Divider(
                              height: 1,
                              color: Theme.of(ctx).dividerColor,
                            ),
                            const SizedBox(height: 18),
                            groupTitle('Pay'),
                            sectionTitle('Pay type'),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                choiceChip(
                                  label: 'All',
                                  selected:
                                      _payTypeFilter == _PayTypeFilter.all,
                                  onTap: () {
                                    setSheetState(
                                      () => _payTypeFilter = _PayTypeFilter.all,
                                    );
                                    setState(
                                      () => _payTypeFilter = _PayTypeFilter.all,
                                    );
                                  },
                                ),
                                choiceChip(
                                  label: 'Hourly',
                                  selected:
                                      _payTypeFilter == _PayTypeFilter.hourly,
                                  onTap: () {
                                    setSheetState(
                                      () => _payTypeFilter =
                                          _PayTypeFilter.hourly,
                                    );
                                    setState(
                                      () => _payTypeFilter =
                                          _PayTypeFilter.hourly,
                                    );
                                  },
                                ),
                                choiceChip(
                                  label: 'Day',
                                  selected:
                                      _payTypeFilter == _PayTypeFilter.flat,
                                  onTap: () {
                                    setSheetState(
                                      () =>
                                          _payTypeFilter = _PayTypeFilter.flat,
                                    );
                                    setState(
                                      () =>
                                          _payTypeFilter = _PayTypeFilter.flat,
                                    );
                                  },
                                ),
                              ],
                            ),
                            const SizedBox(height: 18),
                            sectionTitle('Pay range'),
                            Builder(
                              builder: (_) {
                                final stops = _payStops;
                                final last = stops.length - 1;
                                final lo = _payStopIndex(_payMin, isMax: false);
                                final hi = _payStopIndex(_payMax, isMax: true);
                                String money(double v) =>
                                    CurrencyFormatter.format(v, _payCurrency);
                                final label = lo == 0 && hi == last
                                    ? 'Any pay'
                                    : hi == last
                                    ? '${money(stops[lo])} and up'
                                    : lo == 0
                                    ? 'Up to ${money(stops[hi])}'
                                    : '${money(stops[lo])} – ${money(stops[hi])}';
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      label,
                                      style: TextStyle(
                                        color: kAmberText,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    SliderTheme(
                                      data: SliderTheme.of(ctx).copyWith(
                                        activeTrackColor: kAmber,
                                        inactiveTrackColor: kAmber.withValues(
                                          alpha: 0.2,
                                        ),
                                        thumbColor: kAmber,
                                        overlayColor: kAmber.withValues(
                                          alpha: 0.15,
                                        ),
                                        activeTickMarkColor: Colors.white
                                            .withValues(alpha: 0.7),
                                        inactiveTickMarkColor: kAmber
                                            .withValues(alpha: 0.5),
                                        trackHeight: 4,
                                        showValueIndicator:
                                            ShowValueIndicator.never,
                                      ),
                                      child: RangeSlider(
                                        values: RangeValues(
                                          lo.toDouble(),
                                          hi.toDouble(),
                                        ),
                                        min: 0,
                                        max: last.toDouble(),
                                        divisions: last,
                                        semanticFormatterCallback: (v) {
                                          final i = v.round();
                                          return i == last
                                              ? 'No maximum'
                                              : money(stops[i]);
                                        },
                                        // Live in the sheet while dragging; the
                                        // list and map refilter once on release.
                                        onChanged: (v) {
                                          final a = v.start.round();
                                          final b = v.end.round();
                                          setSheetState(() {
                                            _payMin = a == 0 ? null : stops[a];
                                            _payMax = b == last
                                                ? null
                                                : stops[b];
                                          });
                                        },
                                        onChangeEnd: (_) => setState(() {}),
                                      ),
                                    ),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text(
                                            money(stops.first),
                                            style: TextStyle(
                                              color: kSub,
                                              fontSize: 11,
                                            ),
                                          ),
                                          Text(
                                            '${money(stops[last])}+',
                                            style: TextStyle(
                                              color: kSub,
                                              fontSize: 11,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (_hasPayRange) ...[
                                      const SizedBox(height: 6),
                                      Text(
                                        'Compares the hourly rate for hourly gigs and the total for flat-rate gigs.',
                                        style: TextStyle(
                                          color: kSub,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ],
                                  ],
                                );
                              },
                            ),
                            const SizedBox(height: 22),
                            Divider(
                              height: 1,
                              color: Theme.of(ctx).dividerColor,
                            ),
                            const SizedBox(height: 18),
                            groupTitle('Order & display'),
                            sectionTitle('Sort by'),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final sort in _GigSort.values)
                                  if (sort != _GigSort.nearest ||
                                      _myLocation != null)
                                  choiceChip(
                                    label: sort.label,
                                    selected: _sort == sort,
                                    onTap: () {
                                      setSheetState(() => _sort = sort);
                                      setState(() => _sort = sort);
                                    },
                                  ),
                              ],
                            ),
                            if (_showsMap)
                              const SizedBox(height: 18),
                            // Pin Display only affects how map markers are drawn —
                            // meaningless in list view, so it's hidden entirely
                            // there rather than shown as a dead control.
                            if (_showsMap) ...[
                              sectionTitle('Pin display'),
                              Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: Text(
                                  'Choose what shows on each map pin — the gig type icon, its pay rate, or how far it is from you.',
                                  style: TextStyle(
                                    color: kSub.withValues(alpha: 0.8),
                                    fontSize: 11.5,
                                  ),
                                ),
                              ),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  choiceChip(
                                    label: 'Default',
                                    selected:
                                        _pinDisplayMode ==
                                        _PinDisplayMode.default_,
                                    onTap: () {
                                      setSheetState(
                                        () => _pinDisplayMode =
                                            _PinDisplayMode.default_,
                                      );
                                      setState(
                                        () => _pinDisplayMode =
                                            _PinDisplayMode.default_,
                                      );
                                    },
                                  ),
                                  choiceChip(
                                    label: 'Salary',
                                    selected:
                                        _pinDisplayMode ==
                                        _PinDisplayMode.salary,
                                    onTap: () {
                                      setSheetState(
                                        () => _pinDisplayMode =
                                            _PinDisplayMode.salary,
                                      );
                                      setState(
                                        () => _pinDisplayMode =
                                            _PinDisplayMode.salary,
                                      );
                                    },
                                  ),
                                  choiceChip(
                                    label: 'Distance',
                                    selected:
                                        _pinDisplayMode ==
                                        _PinDisplayMode.distance,
                                    onTap: () {
                                      setSheetState(
                                        () => _pinDisplayMode =
                                            _PinDisplayMode.distance,
                                      );
                                      setState(
                                        () => _pinDisplayMode =
                                            _PinDisplayMode.distance,
                                      );
                                    },
                                  ),
                                ],
                              ),
                              if (_pinDisplayMode == _PinDisplayMode.distance &&
                                  _myLocation == null) ...[
                                const SizedBox(height: 10),
                                Text(
                                  'Your location isn\'t available yet — pins will show the default style until located.',
                                  style: TextStyle(color: kSub, fontSize: 11),
                                ),
                              ],
                              const SizedBox(height: 20),
                            ],
                          ],
                        ),
                      ),
                    ),
                    // Apply stays pinned under the scrolling filters.
                    Container(
                      padding: EdgeInsets.fromLTRB(
                        20,
                        12,
                        20,
                        12 + MediaQuery.of(ctx).padding.bottom,
                      ),
                      decoration: BoxDecoration(
                        color: cardColor,
                        border: Border(
                          top: BorderSide(color: Theme.of(ctx).dividerColor),
                        ),
                      ),
                      child: SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: ElevatedButton(
                          onPressed: () => Navigator.pop(ctx),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: kAmber,
                            foregroundColor: Colors.white,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          child: Text(
                            matchCount == 0
                                ? 'No gigs match'
                                : matchCount == 1
                                ? 'Show 1 gig'
                                : 'Show $matchCount gigs',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(_saveFilters);
  }

  static const Color _kSegActiveBg = Color(0xFF1F4D80);
  static const Color _kCardBorder = Color(0xFFE4E9F0);
  static const Color _kQuickDot = Color(0xFFF0A830);
  static const Color _kOpenDot = Color(0xFF2B6FB5);
  static const Color _kOfferedDot = Color(0xFF8B6FD8);

  Widget _buildViewModeToggle() {
    return TutorialAnchor(
      id: 'workerHome.gigViewToggle',
      child: Container(
        width: 138,
        height: 30,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          border: Border.all(color: Theme.of(context).dividerColor),
          borderRadius: BorderRadius.circular(15),
        ),
        child: Row(
          children: [
            Expanded(child: _buildViewModeSegment(_GigViewMode.both, 'Both')),
            Expanded(child: _buildViewModeSegment(_GigViewMode.map, 'Map')),
            Expanded(child: _buildViewModeSegment(_GigViewMode.list, 'List')),
          ],
        ),
      ),
    );
  }

  Widget _buildViewModeSegment(_GigViewMode mode, String label) {
    final active = _viewMode == mode;
    return GestureDetector(
      onTap: () => _setViewMode(mode),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? _kSegActiveBg : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? Colors.white : kSub,
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _buildFilterButton(BuildContext context, {required Color onSurface}) {
    final borderColor = Theme.of(context).dividerColor;
    return GestureDetector(
      onTap: () => _showFilterSheet(context),
      child: Container(
        padding: const EdgeInsets.all(7),
        decoration: BoxDecoration(
          color: _hasActiveFilter
              ? kAmber.withValues(alpha: 0.15)
              : borderColor.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: _hasActiveFilter
                ? kAmber.withValues(alpha: 0.6)
                : borderColor,
          ),
        ),
        child: Icon(
          Icons.tune_rounded,
          size: 16,
          color: _hasActiveFilter ? kAmber : onSurface,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _context = context;
    // Untouched defaults follow the live gigs, location and skills (see
    // _nearestSkillGigRadius); every change to those rebuilds this. Not
    // while the filter sheet is open: each chip tap rebuilds this screen,
    // and re-applying defaults then would undo the worker's pick (e.g. "All
    // Gigs" snapping back to "Matches My Skills") before the sheet closes.
    if (_usingDefaultFilters && _filtersAtSheetOpen == null) {
      _applyDefaultFilters();
    }
    if (widget.fullScreen) return _buildFullScreenLayout(context);

    final onSurface = Theme.of(context).colorScheme.onSurface;
    final offeredCount = _visibleOfferedGigs.length;

    // On narrow phones (< 360 dp) the heading gets its own line so it
    // isn't cut to "Gigs N…" by the view toggle and filter.
    final narrow = MediaQuery.sizeOf(context).width < 360;
    final heading = Text(
      'Gigs Near You',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: onSurface,
        fontSize: 17,
        fontWeight: FontWeight.bold,
      ),
    );
    final controls = <Widget>[
      if (offeredCount > 0)
        Container(
          margin: const EdgeInsets.only(right: 8),
          padding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 4,
          ),
          decoration: BoxDecoration(
            color: const Color(0xFF8B5CF6).withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: const Color(0xFF8B5CF6).withValues(alpha: 0.4),
            ),
          ),
          child: Text(
            '$offeredCount Offered',
            style: const TextStyle(
              color: Color(0xFF8B5CF6),
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      _buildViewModeToggle(),
      const SizedBox(width: 8),
      _buildFilterButton(context, onSurface: onSurface),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (narrow) ...[
          heading,
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: controls,
          ),
        ] else
          Row(children: [Expanded(child: heading), ...controls]),
        const SizedBox(height: 12),
        if (_showsMap) ...[
          _buildFallbackBanners(),
          EntranceAnimation(
            key: const ValueKey('map-block'),
            child: _buildMapBlock(context),
          ),
        ],
        // No EntranceAnimation here: it waits until 20% of its child is on
        // screen, and an infinite-scrolled list can be too tall to ever reach
        // that, which left the whole list invisible.
        // "Both": the list follows right under the map.
        if (_viewMode == _GigViewMode.both) const SizedBox(height: 16),
        if (_showsList)
          KeyedSubtree(
            key: const ValueKey('list-mode'),
            // Under the map ("Both") the list is below the first screen:
            // built once scrolled near (core/widgets/lazy_section.dart).
            // In "List" view it's the first thing on screen, so build now.
            child: _viewMode == _GigViewMode.both
                ? LazySection(
                    placeholderHeight: 480,
                    builder: (context) => _buildListMode(context),
                  )
                : _buildListMode(context),
          ),
      ],
    );
  }

  Widget _buildMapBlock(BuildContext context) {
    return Stack(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: Container(
            height: 332,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _kCardBorder),
            ),
            // Preview only: no map gestures here, so dragging over the map
            // scrolls the dashboard instead of moving the map. Tapping it
            // opens the full-screen map (overlay below).
            child: _useGoogleMaps
                ? GoogleMap(
                    style: _workerMapStyle(context),
                    scrollGesturesEnabled: false,
                    zoomGesturesEnabled: false,
                    rotateGesturesEnabled: false,
                    tiltGesturesEnabled: false,
                    compassEnabled: false,
                    mapToolbarEnabled: false,
                    onMapCreated: (controller) {
                      _googleMapController = controller;
                      final pending = _pendingCameraTarget;
                      final target = pending ?? _myLocation;
                      if (target != null) {
                        // A pending target came from "See this gig on the
                        // map" — zoom in past the clustering grid (see
                        // _gridSize) so this specific gig renders as its own
                        // pin instead of staying grouped into a cluster.
                        final zoom = pending != null ? 19.0 : 14.0;
                        controller.animateCamera(
                          CameraUpdate.newLatLngZoom(target, zoom),
                        );
                        if (pending != null) {
                          setState(() => _zoom = zoom);
                        }
                      }
                      _pendingCameraTarget = null;
                    },
                    initialCameraPosition: CameraPosition(
                      target:
                          _pendingCameraTarget ??
                          _myLocation ??
                          const LatLng(14.5995, 120.9842),
                      zoom: _myLocation != null || _pendingCameraTarget != null
                          ? 14.0
                          : 12.0,
                    ),
                    myLocationEnabled: false,
                    myLocationButtonEnabled: false,
                    zoomControlsEnabled: false,
                    markers: Set<Marker>.from(_buildGoogleMarkers()),
                    circles: _buildGigAreas(),
                    onCameraMove: (position) {
                      final newZoom = position.zoom;
                      if ((newZoom - _zoom).abs() >= 0.3) {
                        setState(() => _zoom = newZoom);
                      }
                    },
                  )
                : _buildOsmMap(),
          ),
        ),
        // Whole map = one big "open full screen" button. Only taps are
        // caught, so vertical drags still reach the page and scroll it.
        Positioned.fill(
          child: Semantics(
            button: true,
            label: 'Open the map full screen',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _openFullScreenMap(context),
            ),
          ),
        ),
        // Legend overlay chip — same info as the old standalone legend row
        Positioned(
          top: 8,
          left: 8,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _legendChipDot(_kOpenDot, 'Open'),
                const SizedBox(width: 8),
                _legendChipDot(_kOfferedDot, 'Offered'),
              ],
            ),
          ),
        ),
        // "Tap a pin for details" hint — moved onto the map as a bottom-center
        // overlay chip (bottom-left/right are already the expand/recenter buttons).
        Positioned(
          bottom: 12,
          left: 0,
          right: 0,
          child: IgnorePointer(
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.open_in_full_rounded, color: Colors.white, size: 12),
                    SizedBox(width: 5),
                    Text(
                      'Tap to explore map',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        // Recenter button
        Positioned(
          bottom: 12,
          right: 12,
          child: GestureDetector(
            onTap: _fetchAndCenterMap,
            child: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Icon(
                Icons.my_location_rounded,
                size: 18,
                color: _myLocation != null ? kBlue : kSub,
              ),
            ),
          ),
        ),
        // Fullscreen expand button
        Positioned(
          bottom: 12,
          left: 12,
          child: GestureDetector(
            onTap: () => _openFullScreenMap(context),
            child: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: const Icon(
                Icons.fullscreen_rounded,
                size: 20,
                color: kBlue,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _legendChipDot(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(color: Color(0xFF5A6778), fontSize: 9.5),
        ),
      ],
    );
  }

  Widget _buildListMode(BuildContext context) {
    final viewedIds = ViewedGigsStore.instance.viewed.value;
    final gigs = _allGigs;
    final queryWords = _searchWords(_searchQuery);
    final searching = queryWords.isNotEmpty;
    final filtered = searching
        ? _filteredGigs(
            applyRadius: false,
          ).where((g) => gigMatchesSearch(g, queryWords)).toList()
        : gigs;
    final searchIgnoresRadius =
        searching && _radiusKm != null && _myLocation != null;

    // After the results: an end marker, then every other gig (outside the
    // filters), so the list never just stops. Not while searching — a
    // search result is exactly what was asked for.
    final shownIds = {for (final g in filtered) g.id};
    final others = searching
        ? const <GigMarkerData>[]
        : _sorted(
            _unfilteredGigs.where((g) => !shownIds.contains(g.id)).toList(),
          );
    // Each entry is a gig, or null for the marker between the two parts.
    final items = <GigMarkerData?>[
      ...filtered,
      if (others.isNotEmpty) null,
      ...others,
    ];
    final hasMore = _visibleListCount < items.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: _listSurfaceColor(context),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Theme.of(context).dividerColor),
          ),
          child: Row(
            children: [
              Icon(Icons.search_rounded, size: 18, color: kSub),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _searchController,
                  onChanged: (v) => setState(() {
                    _searchQuery = v;
                    _visibleListCount = _kListPageSize;
                  }),
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    isCollapsed: true,
                    hintText: 'Search gigs, city, state or ZIP',
                    hintStyle: TextStyle(color: kSub, fontSize: 12.5),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (searchIgnoresRadius) ...[
          const SizedBox(height: 6),
          Text(
            'Search shows matches at any distance.',
            style: TextStyle(fontSize: 11.5, color: kSub),
          ),
        ],
        const SizedBox(height: 10),
        _buildSortButton(context, count: filtered.length),
        const SizedBox(height: 10),
        if (_gigsStillLoading)
          Column(
            children: [
              for (var i = 0; i < 3; i++) ...[
                const _GigListCardSkeleton(),
                const SizedBox(height: 10),
              ],
            ],
          )
        else if (items.isEmpty)
          _emptyListCard(
            searching
                ? "No gigs match '${_searchQuery.trim()}'"
                : 'No gigs nearby right now',
          )
        else ...[
          // In "Both" the note already sits above the map.
          if (filtered.isNotEmpty && _viewMode != _GigViewMode.both)
            _buildFallbackBanners(showButton: false),
          Column(
            children: [
              for (final entry
                  in items.take(_visibleListCount).toList().asMap().entries)
                if (entry.value == null)
                  _listItemWrapper(
                    index: entry.key,
                    hasMore: hasMore,
                    child: _endOfResultsMarker(matchCount: filtered.length),
                  )
                else ...[
                  _listItemWrapper(
                    index: entry.key,
                    hasMore: hasMore,
                    child: _GigListCard(
                      gig: entry.value!,
                      isViewed: viewedIds.contains(entry.value!.id),
                      accentColor: cardAccentForType(entry.value!.gigType),
                      typeLabel: gigTypeLabel(entry.value!.gigType),
                      distanceLabel: _myLocation != null
                          ? formatGigDistance(
                              Geolocator.distanceBetween(
                                _myLocation!.latitude,
                                _myLocation!.longitude,
                                entry.value!.position.latitude,
                                entry.value!.position.longitude,
                              ),
                            )
                          : null,
                      isBookmarked: widget.bookmarkedGigIds.contains(
                        entry.value!.id,
                      ),
                      onToggleBookmark: widget.onToggleBookmark == null
                          ? null
                          : () => widget.onToggleBookmark!(
                              entry.value!.id,
                              entry.value!.gigType,
                            ),
                      onTap: () => _showGigSheet(context, entry.value!),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
            ],
          ),
          // Nothing outside the filters: just say it's the end.
          if (!hasMore && others.isEmpty && filtered.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
              child: Center(
                child: Text(
                  searching
                      ? "That's every gig matching your search"
                      : "You've seen every gig",
                  style: TextStyle(color: kSub, fontSize: 12),
                ),
              ),
            ),
        ],
      ],
    );
  }

  // Between the results and the rest of the gigs.
  Widget _endOfResultsMarker({required int matchCount}) {
    final divider = Expanded(
      child: Divider(color: Theme.of(context).dividerColor, height: 1),
    );
    return Padding(
      padding: EdgeInsets.only(top: matchCount == 0 ? 0 : 8, bottom: 16),
      child: Row(
        children: [
          divider,
          Flexible(
            flex: 0,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Text(
                matchCount == 0
                    ? 'No matches · showing other gigs'
                    : 'End of results · showing other gigs',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: kSub,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          divider,
        ],
      ),
    );
  }

  /// Infinite scroll for the gig list. All gigs are already in memory; the
  /// list renders [_kListPageSize] at a time. When the 8th card of the latest
  /// batch scrolls into view, the next batch is added, so it's laid out before
  /// the user reaches the end. No entrance animation, so cards look like they
  /// were always there.
  static const int _kLoadAheadFromEnd = 3;

  Widget _listItemWrapper({
    required int index,
    required bool hasMore,
    required Widget child,
  }) {
    if (hasMore && index == _visibleListCount - _kLoadAheadFromEnd) {
      final threshold = _visibleListCount;
      return VisibilityDetector(
        key: ValueKey('gig-list-load-more-$threshold'),
        onVisibilityChanged: (info) {
          if (!mounted || info.visibleFraction <= 0) return;
          if (_visibleListCount != threshold) return;
          setState(() => _visibleListCount += _kListPageSize);
        },
        child: child,
      );
    }
    return child;
  }

  String _fmtDistance(double meters) => DistanceUnits.format(meters);

  // Same field the host's own profile screen reads
  // (gig_host_profile_screen.dart) — one doc read, shown on the gig sheet's
  // host row. Gracefully returns null (hidden) on any failure.
  Future<double?> _fetchHostRating(String hostId) async {
    if (hostId.isEmpty) return null;
    try {
      final doc = await FirebaseFirestore.instance
          .collection('users')
          .doc(hostId)
          .get();
      return RatingSummary.fromUserData(doc.data(), RateeRole.host).average;
    } catch (_) {
      return null;
    }
  }

  Widget _emptyListCard(String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
      decoration: BoxDecoration(
        color: _listSurfaceColor(context),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Text(
        message,
        textAlign: TextAlign.center,
        style: TextStyle(color: kSub, fontSize: 12.5),
      ),
    );
  }

  Widget _buildFullScreenLayout(BuildContext ctx) {
    final total = _allGigs.length;
    final offeredCount = _visibleOfferedGigs.length;
    final topPad = MediaQuery.of(ctx).padding.top;
    final bottomPad = MediaQuery.of(ctx).padding.bottom;

    return Stack(
      children: [
        // Map fills entire scaffold body
        Positioned.fill(
          child: _useGoogleMaps
              ? GoogleMap(
                  style: _workerMapStyle(context),
                  gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
                    Factory<OneSequenceGestureRecognizer>(
                      () => EagerGestureRecognizer(),
                    ),
                  },
                  onMapCreated: (c) {
                    _googleMapController = c;
                    final pending = _pendingCameraTarget;
                    final target = pending ?? _myLocation;
                    if (target != null) {
                      // See _buildMapBlock's onMapCreated — a pending target
                      // means "See this gig on the map" opened this screen,
                      // so zoom in past the clustering grid to land on its
                      // own pin rather than a cluster.
                      final zoom = pending != null ? 19.0 : 14.0;
                      c.animateCamera(CameraUpdate.newLatLngZoom(target, zoom));
                      if (pending != null) setState(() => _zoom = zoom);
                    }
                    _pendingCameraTarget = null;
                  },
                  initialCameraPosition: CameraPosition(
                    target:
                        _pendingCameraTarget ??
                        _myLocation ??
                        const LatLng(14.5995, 120.9842),
                    zoom: _pendingCameraTarget != null
                        ? 19.0
                        : (_myLocation != null ? 14.0 : 12.0),
                  ),
                  myLocationEnabled: false,
                  myLocationButtonEnabled: false,
                  zoomControlsEnabled: false,
                  markers: Set<Marker>.from(_buildGoogleMarkers()),
                  circles: _buildGigAreas(),
                  onCameraMove: (pos) {
                    if ((pos.zoom - _zoom).abs() >= 0.3) {
                      setState(() => _zoom = pos.zoom);
                    }
                  },
                )
              : _buildOsmMap(),
        ),

        // Top bar: close + title + count pill
        Positioned(
          top: topPad + 8,
          left: 12,
          right: 12,
          child: Row(
            children: [
              // Close button
              GestureDetector(
                onTap: () => Navigator.pop(ctx),
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: Theme.of(ctx).cardColor,
                    shape: BoxShape.circle,
                    boxShadow: const [
                      BoxShadow(color: Colors.black26, blurRadius: 6),
                    ],
                  ),
                  child: Icon(Icons.close_rounded, size: 18, color: kSub),
                ),
              ),
              const SizedBox(width: 8),
              // Title pill
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(ctx).cardColor.withValues(alpha: 0.93),
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: const [
                      BoxShadow(color: Colors.black26, blurRadius: 6),
                    ],
                  ),
                  child: const Text(
                    'Gigs Near You',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // Total count pill
              if (offeredCount > 0)
                Container(
                  margin: const EdgeInsets.only(right: 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF8B5CF6).withValues(alpha: 0.9),
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: const [
                      BoxShadow(color: Colors.black26, blurRadius: 6),
                    ],
                  ),
                  child: Text(
                    '$offeredCount Offered',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 11,
                    ),
                  ),
                ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: kGold.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: const [
                    BoxShadow(color: Colors.black26, blurRadius: 6),
                  ],
                ),
                child: Text(
                  '$total ${total == 1 ? 'Gig' : 'Gigs'}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () => _showFilterSheet(ctx),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: _hasActiveFilter
                        ? kAmber.withValues(alpha: 0.92)
                        : Theme.of(ctx).cardColor.withValues(alpha: 0.93),
                    shape: BoxShape.circle,
                    boxShadow: const [
                      BoxShadow(color: Colors.black26, blurRadius: 6),
                    ],
                  ),
                  child: Icon(
                    Icons.tune_rounded,
                    size: 18,
                    color: _hasActiveFilter ? Colors.white : kSub,
                  ),
                ),
              ),
            ],
          ),
        ),

        // No gigs for their skills / nothing within their distance notes
        if (_noSkillMatches || _nearestFallbackM != null)
          Positioned(
            top: topPad + 60,
            left: 12,
            right: 12,
            child: _buildFallbackBanners(overMap: true),
          ),

        // Legend (bottom-left)
        Positioned(
          bottom: bottomPad + 20,
          left: 12,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: Theme.of(ctx).cardColor.withValues(alpha: 0.93),
              borderRadius: BorderRadius.circular(14),
              boxShadow: const [
                BoxShadow(color: Colors.black26, blurRadius: 6),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const _LegendDot(color: kBlue, label: 'Open'),
                if (offeredCount > 0) ...[
                  const SizedBox(height: 6),
                  const _LegendDot(
                    color: Color(0xFF8B5CF6),
                    label: 'Offered to me',
                  ),
                ],
              ],
            ),
          ),
        ),

        // Recenter button (bottom-right)
        Positioned(
          bottom: bottomPad + 20,
          right: 12,
          child: GestureDetector(
            onTap: _fetchAndCenterMap,
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: Theme.of(ctx).cardColor,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Icon(
                Icons.my_location_rounded,
                size: 20,
                color: _myLocation != null ? kBlue : kSub,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  List-mode loading placeholder — shown while the gig streams' first
//  snapshot is still in flight, so it doesn't flash "No gigs nearby" first.
// ─────────────────────────────────────────────────────────────────────────────

class _GigListCardSkeleton extends StatefulWidget {
  const _GigListCardSkeleton();

  @override
  State<_GigListCardSkeleton> createState() => _GigListCardSkeletonState();
}

class _GigListCardSkeletonState extends State<_GigListCardSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget _bar({required double width, required double height}) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: kSub.withValues(alpha: 0.3),
      borderRadius: BorderRadius.circular(4),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _controller.drive(Tween(begin: 0.4, end: 1.0)),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: _listSurfaceColor(context),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Theme.of(context).dividerColor),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: kSub.withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _bar(width: 140, height: 12),
                      _bar(width: 40, height: 10),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _bar(width: 90, height: 10),
                      _bar(width: 56, height: 14),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _bar(width: 180, height: 9),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  List-mode gig card — same tap target/behavior as a map pin (_showGigSheet).
// ─────────────────────────────────────────────────────────────────────────────
class _GigListCard extends StatelessWidget {
  final GigMarkerData gig;
  final Color accentColor;
  final String typeLabel;
  final String? distanceLabel;
  final VoidCallback onTap;
  final bool isBookmarked;
  final VoidCallback? onToggleBookmark;
  /// Opened before: title drops from bold to regular weight.
  final bool isViewed;

  const _GigListCard({
    required this.gig,
    required this.accentColor,
    required this.typeLabel,
    required this.onTap,
    this.distanceLabel,
    this.isBookmarked = false,
    this.onToggleBookmark,
    this.isViewed = false,
  });

  // The card shows only the gig's general area (gigAreaLabel: city,
  // province) — the street address is for accepted workers only.

  @override
  Widget build(BuildContext context) {
    final scheduleText = gig.scheduledDate != null
        ? DateFormat('EEE, h:mm a').format(gig.scheduledDate!)
        : 'Flexible';
    // Delivery / errand gigs: "Makati → Pasig" (pick-up area → drop-off area).
    final pickupArea = gigAreaLabel(gig.address, gig.place);
    final dropoffArea =
        gig.hasDropoff ? gigAreaLabel(gig.dropoffAddress, gig.dropoffPlace) : '';
    final areaText = !gig.hasDropoff
        ? pickupArea
        : (pickupArea.isEmpty && dropoffArea.isEmpty)
        ? ''
        : '${pickupArea.isNotEmpty ? pickupArea : 'Pick-up'} → ${dropoffArea.isNotEmpty ? dropoffArea : 'Drop-off'}';
    final metaParts = [
      if (areaText.isNotEmpty) areaText,
      scheduleText,
      ?distanceLabel,
    ];

    // The gig's first required skill: its sub-category icon fills the tile
    // on the left, its name leads row 2.
    final skill = gig.requiredSkills.isNotEmpty
        ? gig.requiredSkills.first
        : null;
    // Skills without a sub-category icon get a neutral handshake, the same
    // for every gig type (the type is already the colored label in row 1).
    const fallbackIcon = Icons.handshake_outlined;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // Taken gigs (someone already working) are dimmed: still tappable to
    // look at, but clearly not up for grabs.
    return Opacity(
      opacity: gig.isTaken ? 0.55 : 1,
      child: GestureDetector(
      onTap: onTap,
      // Same background for every card (a tint on viewed cards read as
      // "disabled"). Unseen = outline + bold title; viewed = no outline +
      // regular title.
      child: Container(
        width: double.infinity,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: _listSurfaceColor(context),
          borderRadius: BorderRadius.circular(14),
          // Unseen cards keep the outline; viewed ones drop it (transparent,
          // not removed, so the card keeps its exact size when it flips).
          // Dark mode: the theme divider (#2D3F55) is almost the card colour
          // (#2A3B52) and vanished, so unseen cards get a lighter outline.
          border: Border.all(
            color: isViewed
                ? Colors.transparent
                : isDark
                ? Colors.white.withValues(alpha: 0.30)
                : const Color(0xFFCBD5E1), // one step darker than the divider
          ),
          // Unseen cards sit slightly raised (not opened yet); viewed ones
          // lie flat. Kept soft so it reads as depth, not a heavy drop.
          boxShadow: isViewed
              ? const []
              : [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.55 : 0.14),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Skill icon tile
              Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: isDark ? 0.18 : 0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                clipBehavior: Clip.antiAlias,
                // The gig's first photo when it has one.
                child: gig.images.isNotEmpty
                    ? GigThumb(
                        url: gig.images.first,
                        size: 44,
                        fallback: skill != null
                            ? SkillIcon(skill, size: 24, color: accentColor, fallback: fallbackIcon)
                            : Icon(fallbackIcon, size: 22, color: accentColor),
                      )
                    : skill != null
                    ? SkillIcon(
                        skill,
                        size: 24,
                        color: accentColor,
                        fallback: fallbackIcon,
                      )
                    : Icon(fallbackIcon, size: 22, color: accentColor),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Row 1: title ── type badge
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            gig.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            // Not viewed: bold. Viewed: regular weight, same
                            // colour, like read mail.
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.onSurface,
                              fontSize: 13.5,
                              fontWeight: isViewed
                                  ? FontWeight.w500
                                  : FontWeight.w800,
                            ),
                            semanticsLabel: isViewed
                                ? gig.title
                                : '${gig.title}, not viewed',
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (gig.isTaken) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: kSub.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'Taken',
                              style: TextStyle(
                                color: kSub,
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ] else if (gig.isMultiWorker) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(
                                0xFF2E9E6B,
                              ).withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '${gig.openSlots} of ${gig.workerSlots} spots',
                              style: const TextStyle(
                                color: Color(0xFF2E9E6B),
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: accentColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              typeLabel,
                              style: TextStyle(
                                color: accentColor,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        if (gig.gigType == 'open' && gig.hasApplied) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(
                                0xFF2E9E6B,
                              ).withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Text(
                              'Applied',
                              style: TextStyle(
                                color: Color(0xFF2E9E6B),
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    // Row 2: skill, then host on its own line ── pay.
                    // Separate lines so a long skill name can't push the
                    // host name out of view; each ellipsizes on its own.
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (skill != null)
                                Text.rich(
                                  TextSpan(
                                    children: [
                                      // The tile shows the photo, so the
                                      // skill's icon moves here, before its
                                      // name.
                                      if (gig.images.isNotEmpty)
                                        WidgetSpan(
                                          alignment:
                                              PlaceholderAlignment.middle,
                                          child: Padding(
                                            padding: const EdgeInsets.only(
                                              right: 4,
                                            ),
                                            child: SkillIcon(
                                              skill,
                                              size: 13,
                                              color: accentColor,
                                              fallback: fallbackIcon,
                                            ),
                                          ),
                                        ),
                                      TextSpan(text: skill),
                                      if (gig.petInfo != null &&
                                          petCardWarning(gig.petInfo!) != null)
                                        TextSpan(
                                          text: ' · ${petCardWarning(gig.petInfo!)}',
                                          style: const TextStyle(
                                            color: kPetWarning,
                                          ),
                                        ),
                                    ],
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: kSub,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              if (gig.hostName.isNotEmpty) ...[
                                if (skill != null) const SizedBox(height: 2),
                                Row(
                                  children: [
                                    Icon(
                                      Icons.person_outline_rounded,
                                      size: 13,
                                      color: kSub,
                                    ),
                                    const SizedBox(width: 4),
                                    Expanded(
                                      child: Text(
                                        gig.hostName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: kSub,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ] else if (skill == null)
                                Text(
                                  '—',
                                  style: TextStyle(color: kSub, fontSize: 11),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        RichText(
                          text: TextSpan(
                            children: [
                              TextSpan(
                                text: CurrencyFormatter.pay(
                                  gig.payType == 'hourly' &&
                                          gig.hourlyRate != null
                                      ? gig.hourlyRate!
                                      : gig.budget,
                                  gig.currencyCode,
                                ),
                                style: const TextStyle(
                                  color: Color(0xFF2B6FB5),
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              if (gig.payType == 'hourly' ||
                                  gig.isMultiWorker)
                              TextSpan(
                                text: gig.payType == 'hourly'
                                    ? '/hr'
                                    : '/worker',
                                style: TextStyle(
                                  color: kSub,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    // Row 3: location · schedule · distance ── chevron
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        // The pin stays on the FIRST line of the address
                        // when it wraps (not centred on the whole block);
                        // only the chevron centres on the row.
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                // 10.5 px text ≈ 13 px line box; nudge the
                                // 13 px icon onto the line's centre.
                                padding: EdgeInsets.only(top: 0.5),
                                child: Icon(
                                  Icons.location_on_outlined,
                                  size: 13,
                                  color: kSub,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  metaParts.isNotEmpty
                                      ? metaParts.join(' · ')
                                      : '—',
                                  style: TextStyle(
                                    color: kSub,
                                    fontSize: 10.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: kSub,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Legend dot
// ─────────────────────────────────────────────────────────────────────────────
class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;
  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 5),
      Text(label, style: TextStyle(color: kSub, fontSize: 11)),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
//  Gig detail sheet — 2x2 info grid cell (icon + micro-label + value)
// ─────────────────────────────────────────────────────────────────────────────
// Boxed variant used for PAY / WORK DURATION — the two figures a worker
// weighs most before taking the gig, so they get a tinted background
// instead of the plain icon-square rows used elsewhere in this grid.
class _BoxedInfoCell extends StatelessWidget {
  final String label;
  final Color color;
  final Widget child;
  const _BoxedInfoCell({
    required this.label,
    required this.color,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: kSub,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
            ),
          ),
          const SizedBox(height: 4),
          child,
        ],
      ),
    );
  }
}

class _InfoGridCell extends StatelessWidget {
  final IconData? icon;
  final String label;
  final String? value;
  final Widget? child;
  const _InfoGridCell({this.icon, required this.label, this.value, this.child});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (icon != null) ...[
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: _neutralSurface(isDark),
              borderRadius: BorderRadius.circular(9),
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: 15, color: kSub),
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: kSub,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.4,
                ),
              ),
              const SizedBox(height: 2),
              child ??
                  Text(
                    value ?? '—',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }
}


/// Square gig photo thumbnail (cover-fit); [fallback] while loading or if
/// the image can't be fetched. The parent clips it to its own shape.
class GigThumb extends StatelessWidget {
  final String url;
  final double size;
  final Widget fallback;
  const GigThumb({super.key, required this.url, required this.size, required this.fallback});

  @override
  Widget build(BuildContext context) {
    final px = (size * MediaQuery.devicePixelRatioOf(context)).ceil();
    return CachedNetworkImage(
      imageUrl: url,
      width: size,
      height: size,
      fit: BoxFit.cover,
      memCacheWidth: px,
      fadeInDuration: const Duration(milliseconds: 150),
      placeholder: (ctx, u) => Center(child: fallback),
      errorWidget: (ctx, u, e) => Center(child: fallback),
    );
  }
}


// Round 40 px buttons for the gig sheet's top row (save, report, close):
// same size, spacing and tap area, so they line up.
final ButtonStyle _sheetActionStyle = IconButton.styleFrom(
  fixedSize: const Size(40, 40),
  minimumSize: const Size(40, 40),
  padding: EdgeInsets.zero,
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  shape: const CircleBorder(),
);


// Drop-off row in the gig popup for delivery / errand gigs, under the
// pick-up location. Same privacy as the pick-up: area only until the
// worker is accepted.
class _DropoffInfo extends StatelessWidget {
  const _DropoffInfo({
    required this.gig,
    required this.fullAddress,
    required this.addressText,
  });

  final GigMarkerData gig;
  final bool fullAddress;
  final String addressText;

  @override
  Widget build(BuildContext context) {
    final pos = gig.dropoffPosition!;
    final km = gig.routeDistanceKm;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _InfoGridCell(
          icon: Icons.flag_rounded,
          label: km != null
              ? 'DROP-OFF · ${km.toStringAsFixed(1)} KM FROM PICK-UP'
              : 'DROP-OFF',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                addressText,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (!fullAddress) ...[
                const SizedBox(height: 2),
                Text(
                  'Exact address shown once you\'re accepted',
                  style: TextStyle(color: kSub.withValues(alpha: 0.9), fontSize: 11),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.only(left: 38),
          child: GestureDetector(
            onTap: () {
              if (fullAddress) {
                _openGigLocationInMaps(pos);
              } else {
                final (lat, lng) = approximateCoords(pos.latitude, pos.longitude);
                _openGigLocationInMaps(LatLng(lat, lng));
              }
            },
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.map_rounded, color: kBlue, size: 14),
                const SizedBox(width: 4),
                Text(
                  fullAddress ? 'View drop-off map' : 'View drop-off area',
                  style: const TextStyle(
                    color: kBlue,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Location rows of the gig sheet. A worker on the gig gets the exact pin
/// and full address once the host approved their request; until then (and
/// for everyone else) the area name and a ~1 km map, plus a request card.
class _GigLocationSection extends StatefulWidget {
  final GigMarkerData gig;
  final bool onGig;
  final String locationLabel;
  final String workerId;
  final String Function(String) dedupAddress;

  const _GigLocationSection({
    required this.gig,
    required this.onGig,
    required this.locationLabel,
    required this.workerId,
    required this.dedupAddress,
  });

  @override
  State<_GigLocationSection> createState() => _GigLocationSectionState();
}

class _GigLocationSectionState extends State<_GigLocationSection> {
  Stream<Map<String, dynamic>?>? _exact;
  // Whether the public gig doc holds the ~1 km location (posted with location
  // privacy). Older gigs have no private doc but their public location is
  // exact, so a worker on one sees the full address as before. Null until
  // read: the area shows meanwhile.
  bool? _publicApprox;

  @override
  void initState() {
    super.initState();
    if (widget.onGig) {
      final collection = GigLocationPrivacy.collectionFor(widget.gig.gigType);
      _exact = GigLocationPrivacy.exactStream(collection, widget.gig.id);
      FirebaseFirestore.instance
          .collection(collection)
          .doc(widget.gig.id)
          .get()
          .then((g) {
            if (!mounted) return;
            setState(() => _publicApprox =
                g.data()?[GigLocationPrivacy.precisionField] == 'approx');
          })
          .catchError((_) {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Map<String, dynamic>?>(
      stream: _exact,
      builder: (context, snap) {
        final exact = snap.data;
        final fullAddress =
            widget.onGig && (exact != null || _publicApprox == false);
        final gig = exact != null ? widget.gig.withExact(exact) : widget.gig;
        final onGig = widget.onGig;
        final locationLabel = widget.locationLabel;
        final dedupAddress = widget.dedupAddress;
        final isDark = Theme.of(context).brightness == Brightness.dark;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
          _InfoGridCell(
            icon: Icons.location_on_outlined,
            label: locationLabel,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  fullAddress
                      ? (addressOrPlace(gig.address, gig.place).isNotEmpty
                            ? dedupAddress(addressOrPlace(gig.address, gig.place))
                            : '—')
                      : gigAreaOrHidden(gig.address, gig.place),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (!fullAddress) ...[
                  const SizedBox(height: 2),
                  Text(
                    onGig
                        ? 'Exact address shown once the host shares it'
                        : 'Exact address shown once you\'re accepted',
                    style: TextStyle(color: kSub.withValues(alpha: 0.9), fontSize: 11),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.only(left: 38),
            child: GestureDetector(
              onTap: () {
                if (fullAddress) {
                  _openGigLocationInMaps(gig.position);
                } else {
                  final (lat, lng) = approximateCoords(
                    gig.position.latitude,
                    gig.position.longitude,
                  );
                  _openGigLocationInMaps(LatLng(lat, lng));
                }
              },
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.map_rounded, color: kBlue, size: 14),
                  const SizedBox(width: 4),
                  Text(
                    fullAddress ? 'View map' : 'View area',
                    style: TextStyle(
                      color: kBlue,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (gig.hasDropoff) ...[
            const SizedBox(height: 12),
            _DropoffInfo(
              gig: gig,
              fullAddress: fullAddress,
              addressText: fullAddress
                  ? (addressOrPlace(gig.dropoffAddress, gig.dropoffPlace).isNotEmpty
                        ? dedupAddress(addressOrPlace(gig.dropoffAddress, gig.dropoffPlace))
                        : '—')
                  : gigAreaOrHidden(gig.dropoffAddress, gig.dropoffPlace),
            ),
          ],
            if (onGig && !fullAddress) ...[
              const SizedBox(height: 12),
              WorkerExactLocationCard(
                collection: GigLocationPrivacy.collectionFor(widget.gig.gigType),
                gigId: widget.gig.id,
                hostId: widget.gig.hostId,
                gigTitle: widget.gig.title,
                workerName:
                    context.read<CurrentUserProvider>().currentName ?? '',
                workerId: widget.workerId,
                isDark: isDark,
              ),
            ],
          ],
        );
      },
    );
  }
}
