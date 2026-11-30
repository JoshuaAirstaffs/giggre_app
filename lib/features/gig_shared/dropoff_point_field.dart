import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/country_check.dart';
import '../../core/utils/gig_area.dart';
import '../../core/utils/location_fallback.dart';
import '../../core/utils/google_geocode.dart';

/// The "Drop-off point" card on the post-gig forms, shown under the pick-up
/// location for delivery and errand gigs (see core/utils/gig_route.dart).
/// Like the pick-up, it has "Use My Location" and "Select on Map" buttons;
/// tapping the card also opens the screen's own map picker via [onPick].
class DropoffPointField extends StatelessWidget {
  const DropoffPointField({
    super.key,
    required this.address,
    required this.hasPoint,
    required this.onPick,
    this.onUseMyLocation,
    this.fromGps = false,
    this.locating = false,
    this.distanceKm,
    this.showError = false,
  });

  final String address;
  final bool hasPoint;
  final double? distanceKm;
  final bool showError;
  final VoidCallback onPick;

  /// Sets the drop-off to where the phone is now (see [locateDropoffHere]).
  final VoidCallback? onUseMyLocation;

  /// The current point came from "Use My Location" rather than the map.
  final bool fromGps;

  /// "Use My Location" is still finding the position / address.
  final bool locating;

  static const accent = Color(0xFF16A34A);

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final error = showError && !hasPoint;
    final color = error ? Colors.redAccent : accent;

    final String subtitle;
    if (locating) {
      subtitle = 'Getting your location…';
    } else if (error) {
      subtitle = 'A drop-off point is required for this skill';
    } else if (!hasPoint) {
      subtitle = 'Use your location or select it on the map';
    } else if (distanceKm != null) {
      subtitle = '${distanceKm!.toStringAsFixed(1)} km from pick-up (straight line)';
    } else {
      subtitle = fromGps ? 'Current GPS location' : 'Map-selected drop-off';
    }

    final card = Semantics(
      button: true,
      label: hasPoint ? 'Drop-off point: $address. Tap to change' : 'Choose a drop-off point',
      child: InkWell(
        onTap: onPick,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Theme.of(context).cardColor,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: error
                  ? Colors.redAccent.withValues(alpha: 0.5)
                  : hasPoint
                      ? accent.withValues(alpha: 0.5)
                      : Theme.of(context).dividerColor,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: locating
                    ? const Padding(
                        padding: EdgeInsets.all(11),
                        child: CircularProgressIndicator(strokeWidth: 2, color: accent),
                      )
                    : Icon(Icons.flag_rounded, color: color, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      hasPoint
                          ? (address.isNotEmpty ? address : 'Drop-off point set')
                          : 'Choose where it goes',
                      style: TextStyle(
                        color: hasPoint ? onSurface : (error ? Colors.redAccent : kSub),
                        fontSize: 13,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        color: error ? Colors.redAccent : (hasPoint ? accent : kSub),
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                hasPoint ? Icons.edit_location_alt_outlined : Icons.chevron_right_rounded,
                color: kSub,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );

    if (onUseMyLocation == null) return card;

    final gpsBtn = _ModeButton(
      icon: Icons.my_location_rounded,
      label: 'Use My Location',
      active: hasPoint && fromGps,
      onTap: locating ? null : onUseMyLocation,
    );
    final mapBtn = _ModeButton(
      icon: Icons.map_outlined,
      label: 'Select on Map',
      active: hasPoint && !fromGps,
      onTap: locating ? null : onPick,
    );
    final narrow = MediaQuery.sizeOf(context).width < 340;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        card,
        const SizedBox(height: 10),
        if (narrow) ...[gpsBtn, const SizedBox(height: 10), mapBtn]
        else
          Row(
            children: [
              Expanded(child: gpsBtn),
              const SizedBox(width: 10),
              Expanded(child: mapBtn),
            ],
          ),
      ],
    );
  }
}

/// Same look as the pick-up's location buttons, in the drop-off green.
class _ModeButton extends StatelessWidget {
  const _ModeButton({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    const accent = DropoffPointField.accent;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 14),
        decoration: BoxDecoration(
          color: active ? accent.withValues(alpha: 0.1) : Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: active ? accent.withValues(alpha: 0.6) : Theme.of(context).dividerColor,
            width: active ? 1.5 : 1,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: active ? accent : kSub, size: 16),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                style: TextStyle(
                  color: active ? accent : kSub,
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w600 : FontWeight.normal,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Where the phone is now, with an address — for "Use My Location" on the
/// drop-off. Shows a snackbar and returns null when location is off,
/// permission is denied, or the position can't be found.
Future<({GeoPoint point, String address})?> locateDropoffHere(
  BuildContext context,
) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String msg) => messenger.showSnackBar(SnackBar(content: Text(msg)));
  try {
    if (!await Geolocator.isLocationServiceEnabled()) {
      say('Turn on location services to use your location.');
      return null;
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
      say('Allow location access for Giggre to use your location.');
      return null;
    }
    final pos = await currentPositionOrLastKnown();
    final g = await googleReverseGeocode(pos.latitude, pos.longitude);
    var address = g?.address ?? '';
    if (address.isEmpty) {
      final place = await placeFromCoordinates(pos.latitude, pos.longitude);
      address = addressOrPlace('', place?.parts);
    }
    return (point: GeoPoint(pos.latitude, pos.longitude), address: address);
  } catch (_) {
    say("Couldn't get your location. Try again, or select it on the map.");
    return null;
  }
}
