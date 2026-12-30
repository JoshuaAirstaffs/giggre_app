import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:giggre_app/core/theme/app_colors.dart';
import 'package:giggre_app/core/utils/gig_route.dart';

import 'vehicle_info_screen.dart';

// ── Delivery vehicle ────────────────────────────────────────────────────────
//
// Workers who do delivery / courier gigs keep their vehicle on their user doc:
//
//   users/{uid}.vehicle {
//     type         'motorcycle' | 'car' | 'bicycle'
//     plate        String   (empty for bicycles)
//     makeModel    String   e.g. "Honda Click 125i"
//     color        String
//     photos       { front|left|right|back: {url, path} }  four required
//                  shots, Storage users/{uid}/profile/vehicle_<side>_*.jpg
//                  (hosts can see them)
//     photoUrl     String   = the front shot, for anything that shows one
//     photoPath    String
//     licenseUrl   String   Storage users/{uid}/documents/worker_drivers_license/*
//     licensePath  String   (owner + admin only; empty for bicycles)
//     orcrUrl      String   OR/CR (Official Receipt + Certificate of
//     orcrPath     String   Registration), same folder rules as the licence
//     ownsVehicle  bool     false → the worker isn't the registered owner and
//     authLetterUrl / authLetterPath  the owner's signed authorization letter
//     status       'pending' | 'approved' | 'rejected'   (admins set the last two)
//     remarks      String   admin's reason when rejected
//     updatedAt    Timestamp
//   }
//
// The licence photo is also listed in My Documents (category
// worker_drivers_license). Pending vehicles may already take delivery gigs;
// rejected or missing ones may not (see [guardVehicleInfo]).

const kVehicleField = 'vehicle';
const kDriversLicenseCategory = 'worker_drivers_license';
const kVehicleOrcrCategory = 'worker_vehicle_orcr';
const kVehicleAuthLetterCategory = 'worker_vehicle_auth_letter';

enum VehicleType {
  motorcycle('motorcycle', 'Motorcycle', Icons.two_wheeler_rounded),
  car('car', 'Car', Icons.directions_car_filled_rounded),
  bicycle('bicycle', 'Bicycle', Icons.pedal_bike_rounded);

  final String id;
  final String label;
  final IconData icon;
  const VehicleType(this.id, this.label, this.icon);

  /// Motor vehicles need a plate number and a driver's licence.
  bool get isMotor => this != VehicleType.bicycle;

  static VehicleType? fromId(Object? id) {
    for (final t in values) {
      if (t.id == id) return t;
    }
    return null;
  }
}

enum VehicleStatus { pending, approved, rejected }

/// The four required shots of the vehicle, in display order.
const kVehicleSides = ['front', 'left', 'right', 'back'];
const kVehicleSideLabels = {
  'front': 'Front',
  'left': 'Left side',
  'right': 'Right side',
  'back': 'Back',
};

class VehicleInfo {
  final VehicleType type;
  final String plate;
  final String makeModel;
  final String color;
  final String photoUrl;
  final String photoPath;

  /// side → download URL, for the sides that have a shot.
  final Map<String, String> photos;

  /// side → Storage path.
  final Map<String, String> photoPaths;
  final String licenseUrl;
  final String licensePath;
  final String orcrUrl;
  final String orcrPath;
  final bool ownsVehicle;
  final String authLetterUrl;
  final String authLetterPath;
  final VehicleStatus status;
  final String remarks;

  const VehicleInfo({
    required this.type,
    required this.plate,
    required this.makeModel,
    required this.color,
    required this.photoUrl,
    required this.photoPath,
    this.photos = const {},
    this.photoPaths = const {},
    required this.licenseUrl,
    required this.licensePath,
    this.orcrUrl = '',
    this.orcrPath = '',
    this.ownsVehicle = true,
    this.authLetterUrl = '',
    this.authLetterPath = '',
    required this.status,
    this.remarks = '',
  });

  /// The vehicle on a user doc, or null when none was ever saved.
  static VehicleInfo? fromUser(Map<String, dynamic>? user) {
    final raw = user?[kVehicleField];
    if (raw is! Map) return null;
    final type = VehicleType.fromId(raw['type']);
    if (type == null) return null;
    String s(String k) => (raw[k] as String?)?.trim() ?? '';
    final photos = <String, String>{};
    final photoPaths = <String, String>{};
    final rawPhotos = raw['photos'];
    if (rawPhotos is Map) {
      for (final side in kVehicleSides) {
        final p = rawPhotos[side];
        if (p is! Map) continue;
        final url = (p['url'] as String?) ?? '';
        if (url.isEmpty) continue;
        photos[side] = url;
        photoPaths[side] = (p['path'] as String?) ?? '';
      }
    }
    return VehicleInfo(
      type: type,
      plate: s('plate'),
      makeModel: s('makeModel'),
      color: s('color'),
      photoUrl: s('photoUrl'),
      photoPath: s('photoPath'),
      photos: photos,
      photoPaths: photoPaths,
      licenseUrl: s('licenseUrl'),
      licensePath: s('licensePath'),
      orcrUrl: s('orcrUrl'),
      orcrPath: s('orcrPath'),
      ownsVehicle: raw['ownsVehicle'] != false,
      authLetterUrl: s('authLetterUrl'),
      authLetterPath: s('authLetterPath'),
      status: switch (raw['status']) {
        'approved' => VehicleStatus.approved,
        'rejected' => VehicleStatus.rejected,
        _ => VehicleStatus.pending,
      },
      remarks: s('remarks'),
    );
  }

  /// One-line summary for hosts, e.g. "Red Honda Click 125i · ABC 1234".
  String get summary {
    final what = [color, makeModel].where((e) => e.isNotEmpty).join(' ');
    final name = what.isEmpty ? type.label : what;
    return plate.isEmpty ? name : '$name · $plate';
  }

  bool get canTakeDeliveries => status != VehicleStatus.rejected;

  /// Every shot to show, in side order (falls back to the single [photoUrl]
  /// for a vehicle saved before the four-shot form).
  List<(String label, String url)> get gallery => photos.isNotEmpty
      ? [
          for (final side in kVehicleSides)
            if (photos[side] != null) (kVehicleSideLabels[side]!, photos[side]!),
        ]
      : [if (photoUrl.isNotEmpty) ('Photo', photoUrl)];
}

Future<VehicleInfo?> _loadMyVehicle() async {
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (uid == null) return null;
  final snap = await FirebaseFirestore.instance
      .collection('users')
      .doc(uid)
      .get(const GetOptions(source: Source.server));
  return VehicleInfo.fromUser(snap.data());
}

/// Makes sure the signed-in worker has usable vehicle info before a delivery
/// action. Returns true when they have one (pending or approved), or after
/// they add / fix it now. [action] completes "to …" in the prompt, e.g.
/// "accept this delivery gig".
Future<bool> ensureVehicleInfo(
  BuildContext context, {
  required String action,
}) async {
  final VehicleInfo? vehicle;
  try {
    vehicle = await _loadMyVehicle();
  } catch (_) {
    // A read failure never blocks work.
    return true;
  }
  if (vehicle != null && vehicle.canTakeDeliveries) return true;
  if (!context.mounted) return false;

  final rejected = vehicle?.status == VehicleStatus.rejected;
  final accent = rejected ? const Color(0xFFDC2626) : kBlue;
  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final onSurface = Theme.of(ctx).colorScheme.onSurface;
      return AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        contentPadding: const EdgeInsets.fromLTRB(24, 24, 24, 12),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(
                rejected
                    ? Icons.error_outline_rounded
                    : Icons.two_wheeler_rounded,
                color: accent,
                size: 36,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              rejected ? 'Vehicle Not Approved' : 'Vehicle Needed',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              rejected
                  ? 'Your vehicle details were not approved'
                      '${vehicle!.remarks.isNotEmpty ? ': ${vehicle.remarks}' : '.'}'
                      ' Update them to $action.'
                  : 'Add your vehicle details to $action. '
                      'Hosts use them to know who to hand their items to.',
              style: TextStyle(
                fontSize: 13,
                height: 1.4,
                color: onSurface.withValues(alpha: 0.65),
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(
                  rejected ? 'Update Vehicle' : 'Add Vehicle',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ),
            const SizedBox(height: 4),
            SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(
                  'Not Now',
                  style: TextStyle(color: onSurface.withValues(alpha: 0.6)),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
  if (go != true || !context.mounted) return false;
  final saved = await VehicleInfoScreen.push(context);
  return saved;
}

/// Gate before applying for / accepting a gig: when it is a delivery gig
/// (see [RouteGigRules.gigNeedsVehicle]) the worker must have vehicle info.
Future<bool> guardVehicleInfo(
  BuildContext context,
  Map<String, dynamic>? gig, {
  String action = 'take this delivery gig',
}) async {
  try {
    if (!await RouteGigRules.instance.gigNeedsVehicle(gig)) return true;
  } catch (_) {
    return true;
  }
  if (!context.mounted) return false;
  return ensureVehicleInfo(context, action: action);
}

/// [guardVehicleInfo] for a gig known by id: reads `{gigType}_gigs/{gigId}`
/// (falling back to [fallback], e.g. the card's skills and stops, when the
/// read fails).
Future<bool> guardVehicleForGig(
  BuildContext context, {
  required String gigType,
  required String gigId,
  Map<String, dynamic>? fallback,
  String action = 'take this delivery gig',
}) async {
  Map<String, dynamic>? gig = fallback;
  try {
    final snap = await FirebaseFirestore.instance
        .collection('${gigType}_gigs')
        .doc(gigId)
        .get();
    gig = snap.data() ?? fallback;
  } catch (_) {}
  if (!context.mounted) return false;
  return guardVehicleInfo(context, gig, action: action);
}
