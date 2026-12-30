import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_polyline_points/flutter_polyline_points.dart';
import 'package:geolocator/geolocator.dart';
import 'package:giggre_app/features/call/call_user_action.dart';
import 'package:giggre_app/features/chat/gig_chat_action.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:latlong2/latlong.dart' as ll;
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/map_style.dart';
import '../../../../core/utils/cancellation_request.dart';
import '../../../../core/utils/currency_formatter.dart';
import 'gig_map_section.dart';
import 'delivery_photo_step.dart';
import '../../../../core/services/delivery_photo_service.dart';
import 'worker_payment_confirm_sheet.dart';
import '../../../../core/services/gms_availability.dart';
import '../../../../core/widgets/gig_completion_celebration.dart';
import '../../../../core/widgets/payment_confirm_modal.dart';
import '../../../../core/services/rating_service.dart';
import '../../../../core/widgets/rating_dialog.dart';
import '../../../gig_shared/active_gig_theme.dart';
import '../../../gig_shared/active_gig_step.dart';
import '../../../gig_shared/active_gig_widgets.dart';
import '../../../gig_shared/route_pins.dart';
import '../../../gig_shared/gig_description_block.dart';
import '../../../gig_shared/pet_care.dart';
import '../../../gig_shared/delivery_payment.dart';
import 'package:provider/provider.dart';
import '../../../../core/providers/current_user_provider.dart';
import '../../../../core/services/gig_location_privacy.dart';
import '../../../gig_shared/location_request_widgets.dart';
import '../../../../core/services/invoice_service.dart';
import '../../../gig_shared/invoice_widgets.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  Route step model + helpers (used by _fetchRoute)
// ─────────────────────────────────────────────────────────────────────────────
class _RouteStep {
  final String instruction;
  final IconData icon;
  final double distanceM;
  const _RouteStep({
    required this.instruction,
    required this.icon,
    required this.distanceM,
  });
}

String _buildStepInstruction(Map<String, dynamic> step) {
  final maneuver = step['maneuver'] as Map<String, dynamic>? ?? {};
  final type = maneuver['type'] as String? ?? '';
  final modifier = maneuver['modifier'] as String? ?? '';
  final name = (step['name'] as String? ?? '').trim();
  final onto = name.isNotEmpty ? ' onto $name' : '';
  switch (type) {
    case 'depart':
      return 'Head out${onto.isNotEmpty ? onto : ''}';
    case 'arrive':
      return 'Arrive at destination';
    case 'turn':
      return 'Turn ${_stepDir(modifier)}$onto';
    case 'new name':
    case 'continue':
      return 'Continue${onto.isEmpty ? ' straight' : onto}';
    case 'merge':
      return 'Merge ${_stepDir(modifier)}$onto';
    case 'on ramp':
      return 'Take the ramp ${_stepDir(modifier)}';
    case 'off ramp':
      return 'Take exit${onto.isNotEmpty ? onto : ''}';
    case 'fork':
      return 'Keep ${_stepDir(modifier)} at the fork';
    case 'end of road':
      return 'Turn ${_stepDir(modifier)} at end of road';
    case 'roundabout':
    case 'rotary':
      {
        final exit = maneuver['exit'] as int?;
        return exit != null
            ? 'Take exit $exit at roundabout'
            : 'Enter the roundabout';
      }
    default:
      return name.isNotEmpty ? 'Continue on $name' : 'Continue';
  }
}

String _stepDir(String modifier) {
  switch (modifier) {
    case 'uturn':
      return 'around';
    case 'sharp right':
      return 'sharp right';
    case 'right':
      return 'right';
    case 'slight right':
      return 'slightly right';
    case 'slight left':
      return 'slightly left';
    case 'left':
      return 'left';
    case 'sharp left':
      return 'sharp left';
    default:
      return 'straight';
  }
}

IconData _iconForStepData(Map<String, dynamic> step) {
  final maneuver = step['maneuver'] as Map<String, dynamic>? ?? {};
  final type = maneuver['type'] as String? ?? '';
  final modifier = maneuver['modifier'] as String? ?? '';
  switch (type) {
    case 'depart':
      return Icons.navigation_rounded;
    case 'arrive':
      return Icons.location_on_rounded;
    case 'roundabout':
    case 'rotary':
      return Icons.roundabout_right_rounded;
    case 'merge':
      return Icons.merge_rounded;
    case 'on ramp':
    case 'off ramp':
      return Icons.ramp_right_rounded;
    default:
      if (modifier.contains('left')) return Icons.turn_left_rounded;
      if (modifier.contains('right')) return Icons.turn_right_rounded;
      return Icons.straight_rounded;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Working UI — full-screen view shown when a quick gig is active
// ─────────────────────────────────────────────────────────────────────────────
class WorkingUI extends StatefulWidget {
  final GigMarkerData gig;
  final VoidCallback onComplete;
  final VoidCallback onCancel;
  // Fired right after the cancellation *request* is submitted (before admin
  // approval) — lets the caller take the worker back to the dashboard
  // immediately. Distinct from onCancel, which only fires once an admin
  // actually approves the request (see _onAdminCancelled) and runs the
  // real cleanup (freeing the slot, backfill search, etc.) — firing that
  // early would wrongly tear down a gig that's still awaiting review.
  final VoidCallback? onCancellationRequested;
  final String gigCollection;

  const WorkingUI({
    super.key,
    required this.gig,
    required this.onComplete,
    required this.onCancel,
    this.onCancellationRequested,
    this.gigCollection = 'quick_gigs',
  });

  @override
  State<WorkingUI> createState() => _WorkingUIState();
}

class _WorkingUIState extends State<WorkingUI> {
  GigStep _step = GigStep.navigating;

  // The gig as the worker may see it: the public ~1 km location until the
  // host approves their request, then the exact one from the private
  // record (core/services/gig_location_privacy.dart).
  Map<String, dynamic>? _exactData;
  StreamSubscription? _exactSub;
  GigMarkerData get _gig =>
      _exactData == null ? widget.gig : widget.gig.withExact(_exactData!);
  // Only the ~1 km point is known: no route, no automatic arrival, and the
  // map shows an area circle instead of a pin.
  // Only gigs posted with location privacy (public doc marked
  // locationPrecision: 'approx') are approximate. Older gigs have no private
  // doc but their public location IS exact, so they work as before.
  bool _publicApprox = false;
  // This worker's exact-location request: null, pending, approved, denied.
  String? _locRequestStatus;
  StreamSubscription? _locRequestSub;
  bool get _approxOnly => _exactData == null && _publicApprox;
  // With only the ~1 km pin the worker can't know where to go, so arrival
  // waits for the host to share the exact spot. If the host declines, they
  // arrange the meeting point in chat and the worker confirms by hand.
  bool get _arrivalNeedsExact => _approxOnly && _locRequestStatus != 'denied';

  GigStep _lastActiveStep = GigStep.navigating;
  String _lastStatusString = 'navigating';
  bool _cancelPending = false;
  // A cancellation can be asked for by either side, so the pending notice has
  // to know which — otherwise a host-initiated request reads to the worker as
  // "admin is reviewing your request".
  bool _cancelRequestedByHost = false;
  // Whether this listener has seen a live (non-pending) status yet — see the
  // lastProgressStatus fallback in _listenGig.
  bool _sawActiveStatus = false;

  // Guard: show host rating dialog only once
  bool _ratingShown = false;
  // Open invoice drawer, if any. Finishing the gig pops the top route, so
  // it waits for the worker to close this first (see delivery_job_screen).
  Future<void>? _invoiceSheet;
  // Guard: handle admin-approved cancellation only once
  bool _cancelledHandled = false;
  // Show arrival confirmation prompt when geofence triggers
  bool _arrivedPromptVisible = false;
  final _arrivedSoundPlayer = AudioPlayer();
  // Guard: show worker payment confirmation only once
  bool _paymentConfirmShown = false;

  // Who pays on a delivery gig (read once from the gig doc). Receiver pays
  // → no payment code: the worker confirms the receiver's cash themselves.
  DeliveryPayment? _payment;
  bool _confirmingCash = false;
  bool get _receiverPays =>
      _gig.hasDropoff && (_payment?.receiverPays ?? false);

  // Stopwatch (working step)
  late final Stopwatch _stopwatch;
  late final Timer _timer;
  Duration _elapsed = Duration.zero;
  Duration _elapsedOffset = Duration.zero; // pre-loaded on restore

  // Worker location tracking
  LatLng? _workerLocation;
  StreamSubscription<Position>? _locationSub;
  static const _arrivedThresholdMeters = 40.0;
  // Delivery gigs: "Delivered" only shows within this distance of the
  // drop-off (straight line, same as the distance on the map).
  static const _deliveredThresholdMeters = 20.0;

  // Actual road route
  List<LatLng> _routePoints = [];

  // Delivery / errand gigs have two legs: 'On my way' goes to the pick-up
  // point (the gig's location), then once the job starts ('working') the
  // map, route, distance and directions switch to the drop-off point.
  bool get _onDeliveryLeg =>
      _gig.hasDropoff && _step == GigStep.working;
  bool get _isTravelling => _step == GigStep.navigating || _onDeliveryLeg;
  GigMarkerData get _mapGig => _onDeliveryLeg
      ? _gig.withPosition(
          _gig.dropoffPosition!,
          newAddress: _gig.dropoffAddress,
        )
      : _gig;
  // Within _deliveredThresholdMeters of the exact drop-off. Without a live
  // position or the exact drop-off (still ~1 km) it can't be checked, so the
  // button isn't held back.
  bool get _nearDropoff {
    final me = _workerLocation;
    final drop = _gig.dropoffPosition;
    if (me == null || drop == null || _approxOnly) return true;
    return Geolocator.distanceBetween(
          me.latitude,
          me.longitude,
          drop.latitude,
          drop.longitude,
        ) <=
        _deliveredThresholdMeters;
  }

  LatLng? _lastRouteFetch;
  int? _routeEtaSeconds;
  List<_RouteStep> _routeSteps = [];

  // Firestore live listener
  StreamSubscription? _gigSub;

  // Draggable bottom sheet (map underneath) — dragged down to _sheetMin
  // reveals the map full-screen; the floating arrow-up button then
  // animates it back to _sheetInitial.
  final _sheetController = DraggableScrollableController();
  bool _sheetCollapsed = false;
  static const _sheetMin = 0.14;
  static const _sheetInitial = 0.55;

  // Location status
  String? _locationWarning;
  StreamSubscription<ServiceStatus>? _locationServiceSub;

  // On a multi-worker gig, this worker's own `workers/{uid}` subcollection
  // doc is the write/listen target instead of the gig doc — every other
  // write in this widget goes through _targetRef so one worker's progress
  // never touches another worker's slot on the same gig. Null (legacy
  // single-worker gigs, or quick/offered gigs not yet on this model) falls
  // back to the gig doc unchanged.
  String? _slotWorkerId;

  DocumentReference<Map<String, dynamic>> get _targetRef {
    final gigRef = FirebaseFirestore.instance
        .collection(widget.gigCollection)
        .doc(_gig.id);
    final slotId = _slotWorkerId;
    return slotId == null ? gigRef : gigRef.collection('workers').doc(slotId);
  }

  @override
  void initState() {
    super.initState();
    _stopwatch = Stopwatch();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _stopwatch.isRunning) {
        setState(() => _elapsed = _elapsedOffset + _stopwatch.elapsed);
      }
    });
    _sheetController.addListener(_onSheetSizeChanged);
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      _locRequestSub = GigLocationPrivacy.requestStatus(
        widget.gigCollection,
        widget.gig.id,
        uid,
      ).listen((st) {
        if (mounted && st != _locRequestStatus) {
          setState(() => _locRequestStatus = st);
        }
      });
    }
    _exactSub = GigLocationPrivacy.exactStream(
      widget.gigCollection,
      widget.gig.id,
    ).listen((exact) {
      if (!mounted || (exact == null && _exactData == null)) return;
      setState(() {
        _exactData = exact;
        // New destination: drop the old route and fetch it again.
        _routePoints = [];
        _lastRouteFetch = null;
      });
      final here = _workerLocation;
      if (_isTravelling && here != null) {
        _lastRouteFetch = here;
        _fetchRoute(
          here,
          LatLng(_mapGig.position.latitude, _mapGig.position.longitude),
        );
      }
    });
    _init();
  }

  void _onSheetSizeChanged() {
    if (!_sheetController.isAttached) return;
    final collapsed = _sheetController.size <= _sheetMin + 0.02;
    if (collapsed != _sheetCollapsed) {
      setState(() => _sheetCollapsed = collapsed);
    }
  }

  void _toggleSheet() {
    _sheetController.animateTo(
      _sheetCollapsed ? _sheetInitial : _sheetMin,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _init() async {
    await _resolveSlotRef();
    if (!mounted) return;
    try {
      final g = await FirebaseFirestore.instance
          .collection(widget.gigCollection)
          .doc(_gig.id)
          .get();
      if (mounted) {
        setState(() {
          _publicApprox = g.data()?[GigLocationPrivacy.precisionField] == 'approx';
          if (_gig.hasDropoff) _payment = DeliveryPayment.fromData(g.data());
        });
      }
    } catch (_) {}
    if (!mounted) return;
    _listenGig();
    _startLocation();
    _restoreElapsedIfWorking();
    // Delivery photos that didn't finish uploading last time.
    DeliveryPhotoService.retryPending();
  }

  Future<void> _resolveSlotRef() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      final snap = await FirebaseFirestore.instance
          .collection(widget.gigCollection)
          .doc(_gig.id)
          .collection('workers')
          .doc(uid)
          .get();
      if (snap.exists && mounted) setState(() => _slotWorkerId = uid);
    } catch (_) {}
  }

  // ── Firestore listener ────────────────────────────────────────────────────
  void _listenGig() {
    _gigSub = _targetRef.snapshots().listen((snap) {
      if (!mounted || !snap.exists) return;

      final status = snap.data()?['status'] as String? ?? 'navigating';

      // Single-worker gigs: who pays lives on this same doc — keep it live
      // (multi-worker slot docs don't carry it; _init reads the gig doc).
      if (_gig.hasDropoff &&
          snap.data()?.containsKey(kDeliveryPayerField) == true) {
        final pay = DeliveryPayment.fromData(snap.data());
        if (pay.payer != _payment?.payer ||
            pay.receiverName != _payment?.receiverName ||
            pay.receiverPhone != _payment?.receiverPhone) {
          setState(() => _payment = pay);
        }
      }

      if (status == 'cancelled' && !_cancelledHandled) {
        _cancelledHandled = true;
        // Read the requester off this snapshot rather than _cancelRequestedByHost:
        // a gig can go straight to 'cancelled' without this listener ever
        // seeing the pending state (app restored after approval, say).
        final byHost = isHostRequestedCancellation(snap.data());
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _onAdminCancelled(byHost: byHost),
        );
        return;
      }

      final isCancelPending = status == 'cancellation_requested';
      final cancelRequestedByHost =
          isCancelPending && isHostRequestedCancellation(snap.data());

      // A pending request freezes the doc's status, so the tracker holds the
      // step the gig was on. If this listener started up mid-request (the
      // host asked while the screen was closed) there's no in-memory step to
      // hold — fall back to the lastProgressStatus whoever requested it
      // stamped, rather than resetting the worker to 'On the way'.
      final newStep = isCancelPending
          ? (_sawActiveStatus
                ? _lastActiveStep
                : gigStepFromStatus(_frozenStatus(snap.data())))
          : gigStepFromStatus(status);

      if (!isCancelPending) {
        _sawActiveStatus = true;
        _lastActiveStep = newStep;
        _lastStatusString = status;
      }

      if (newStep != _step ||
          isCancelPending != _cancelPending ||
          cancelRequestedByHost != _cancelRequestedByHost) {
        final legChanged =
            _gig.hasDropoff &&
            (newStep == GigStep.working) != (_step == GigStep.working);
        setState(() {
          _step = newStep;
          _cancelPending = isCancelPending;
          _cancelRequestedByHost = cancelRequestedByHost;
          if (legChanged) {
            // New destination: drop the old route and fetch the next leg.
            _routePoints = [];
            _lastRouteFetch = null;
          }
        });
        final here = _workerLocation;
        if (legChanged && _isTravelling && here != null) {
          _lastRouteFetch = here;
          _fetchRoute(
            here,
            LatLng(_mapGig.position.latitude, _mapGig.position.longitude),
          );
        }
      }

      if (newStep == GigStep.working && !_stopwatch.isRunning) {
        _stopwatch.start();
      }

      if (newStep == GigStep.payment && !_paymentConfirmShown && !_receiverPays) {
        _paymentConfirmShown = true;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _showWorkerPaymentConfirm(),
        );
      }

      if (newStep == GigStep.completed && !_ratingShown) {
        // Only trigger from the stream when the payment sheet was never opened
        // this session (app-restore path). The normal path goes through
        // _onPaymentConfirmed which already handles pop + rating.
        if (!_paymentConfirmShown) {
          _ratingShown = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _showHostRatingAndComplete(snap.data()!);
          });
        }
      }
    }, onError: (e) => debugPrint('[WorkingUI] gig stream error: $e'));
  }

  // ── Location stream + geofence ────────────────────────────────────────────
  /// "Retry" on the location warning: drop the old stream and start again.
  Future<void> _restartLocation() async {
    await _locationSub?.cancel();
    _locationSub = null;
    if (mounted) setState(() => _locationWarning = null);
    await _startLocation();
  }

  Future<void> _startLocation() async {
    try {
      bool enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        if (mounted)
          setState(
            () => _locationWarning =
                'Location is turned off. Tracking is paused.',
          );
        _locationServiceSub?.cancel();
        _locationServiceSub = Geolocator.getServiceStatusStream().listen((
          status,
        ) {
          if (!mounted) return;
          if (status == ServiceStatus.enabled) {
            _locationServiceSub?.cancel();
            _locationServiceSub = null;
            setState(() => _locationWarning = null);
            _startLocation();
          }
        });
        return;
      }
      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (mounted) {
          setState(
            () => _locationWarning = perm == LocationPermission.deniedForever
                ? 'Location permanently denied. Enable in app settings.'
                : 'Location permission denied. Tracking is paused.',
          );
        }
        return;
      }
      if (mounted) setState(() => _locationWarning = null);
      _locationSub =
          Geolocator.getPositionStream(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              distanceFilter: 5,
            ),
          ).listen(
            (pos) {
              if (!mounted) return;
              final loc = LatLng(pos.latitude, pos.longitude);
              setState(() {
                _workerLocation = loc;
                // A position came through, so tracking works again — drop a
                // warning left by an earlier one-off stream error.
                _locationWarning = null;
              });
              _checkGeofence(pos);
              _checkNearAlert(pos);
              // Re-fetch route only while travelling (to the gig, or on a
              // delivery's drop-off leg) and moved >30 m from last fetch
              if (_isTravelling) {
                // Persist location to Firestore so host can track worker in real-time
                _targetRef
                    .update({
                      'workerLocation': GeoPoint(pos.latitude, pos.longitude),
                    })
                    .catchError((_) {});

                final gigPos = LatLng(
                  _mapGig.position.latitude,
                  _mapGig.position.longitude,
                );
                final shouldFetch =
                    _lastRouteFetch == null ||
                    Geolocator.distanceBetween(
                          _lastRouteFetch!.latitude,
                          _lastRouteFetch!.longitude,
                          loc.latitude,
                          loc.longitude,
                        ) >
                        30;
                if (shouldFetch) {
                  _lastRouteFetch = loc;
                  _fetchRoute(loc, gigPos);
                }
              }
            },
            onError: (e) {
              debugPrint('[WorkingUI] location stream error: $e');
              if (!mounted) return;
              if (e is LocationServiceDisabledException) {
                setState(
                  () => _locationWarning =
                      'Location turned off. Tracking is paused.',
                );
                _startLocation();
              } else if (e is PermissionDefinitionsNotFoundException) {
                setState(
                  () => _locationWarning =
                      'Location permission revoked. Tracking is paused.',
                );
              } else {
                setState(
                  () => _locationWarning =
                      'Location error. Tracking may be interrupted.',
                );
              }
            },
          );
    } catch (e) {
      debugPrint('[WorkingUI] _startLocation error: $e');
      if (mounted)
        setState(() => _locationWarning = 'Could not start location tracking.');
    }
  }

  void _checkGeofence(Position pos) {
    // ~1 km point only: arrival is confirmed by hand (see build).
    if (_step != GigStep.navigating || _approxOnly) return;
    final dist = Geolocator.distanceBetween(
      pos.latitude,
      pos.longitude,
      _gig.position.latitude,
      _gig.position.longitude,
    );
    final withinRange = dist <= _arrivedThresholdMeters;
    // Reactive, not a one-shot latch — walking back out of range hides the
    // prompt again, and walking back in shows it again.
    if (withinRange != _arrivedPromptVisible) {
      setState(() => _arrivedPromptVisible = withinRange);
      if (withinRange) {
        _arrivedSoundPlayer.play(AssetSource('sounds/gig_sound.mp3'));
      }
    }
  }

  // Delivery gigs: the host gets a push when the worker comes within
  // _nearAlertMeters of the pick-up (on the way there) or the drop-off (while
  // delivering). The app stamps nearPickupAt / nearDropoffAt once; the
  // progress trigger in functions/src/index.ts sends the push when the field
  // first appears, so a re-stamp after a restart never notifies twice.
  static const _nearAlertMeters = 40.0;
  final Set<String> _nearAlertsSent = {};

  void _checkNearAlert(Position pos) {
    if (!_gig.hasDropoff || _approxOnly) return;
    final LatLng target;
    final String field;
    if (_step == GigStep.navigating) {
      target = LatLng(_gig.position.latitude, _gig.position.longitude);
      field = 'nearPickupAt';
    } else if (_step == GigStep.working && _gig.dropoffPosition != null) {
      final d = _gig.dropoffPosition!;
      target = LatLng(d.latitude, d.longitude);
      field = 'nearDropoffAt';
    } else {
      return;
    }
    if (_nearAlertsSent.contains(field)) return;
    final dist = Geolocator.distanceBetween(
      pos.latitude,
      pos.longitude,
      target.latitude,
      target.longitude,
    );
    if (dist > _nearAlertMeters) return;
    _nearAlertsSent.add(field);
    _targetRef
        .update({field: FieldValue.serverTimestamp()})
        .catchError((e) {
          debugPrint('[WorkingUI] $field write failed: $e');
          _nearAlertsSent.remove(field); // try again on the next position
        });
  }

  Future<void> _confirmArrival() async {
    setState(() => _arrivedPromptVisible = false);
    await _targetRef.update({
      'status': 'arrived',
      'arrivedAt': FieldValue.serverTimestamp(),
    });
  }

  /// On app restore, if the gig is already in 'working' status, pre-load the
  /// elapsed time from Firestore so the timer shows the correct running total.
  // The step a doc is really on: while a cancellation is pending its status
  // reads 'cancellation_requested', and the step it froze at lives in
  // lastProgressStatus (written by every requester — see
  // hostCancellationRequestUpdate and _showCancelReasonDialog below).
  static String _frozenStatus(Map<String, dynamic>? data) {
    final status = data?['status'] as String? ?? 'navigating';
    if (status != 'cancellation_requested') return status;
    return data?['lastProgressStatus'] as String? ?? 'working';
  }

  Future<void> _restoreElapsedIfWorking() async {
    try {
      final snap = await _targetRef.get();
      if (!snap.exists || !mounted) return;
      final data = snap.data()!;
      // Counts a gig frozen mid-work by a pending cancellation as working —
      // otherwise the stopwatch restarts from zero on that screen.
      if (_frozenStatus(data) != 'working') return;
      final startTs = data['workStartedAt'] as Timestamp?;
      if (startTs == null) return;
      final alreadyElapsed = DateTime.now().difference(startTs.toDate());
      if (!mounted) return;
      setState(() => _elapsedOffset = alreadyElapsed);
      if (!_stopwatch.isRunning) _stopwatch.start();
    } catch (_) {}
  }

  /// Save workStartedAt + set status to 'working'. On a delivery gig the
  /// worker first photographs the item at the pick-up; backing out of the
  /// camera leaves the status unchanged.
  Future<void> _startWork() async {
    final photo = await _takeDeliveryPhoto(DeliveryPhotoKind.pickup);
    if (_gig.hasDropoff && deliveryPhotosRequired && photo == null) return;
    await _targetRef.update({
      'status': 'working',
      'workStartedAt': FieldValue.serverTimestamp(),
      if (photo != null) ...DeliveryPhotoService.takenFields(DeliveryPhotoKind.pickup),
    });
    if (photo != null) _uploadDeliveryPhoto(photo, DeliveryPhotoKind.pickup);
  }

  /// Stop timer, save duration fields + set status to 'task_complete'. On a
  /// delivery gig the worker first photographs the item at the drop-off.
  Future<void> _completeWork() async {
    final photo = await _takeDeliveryPhoto(DeliveryPhotoKind.dropoff);
    if (_gig.hasDropoff && deliveryPhotosRequired && photo == null) return;
    _stopwatch.stop();
    final total = _elapsedOffset + _stopwatch.elapsed;
    await _targetRef.update({
      'status': 'task_complete',
      'durationSeconds': total.inSeconds,
      'workCompletedAt': FieldValue.serverTimestamp(),
      if (photo != null) ...DeliveryPhotoService.takenFields(DeliveryPhotoKind.dropoff),
    });
    if (photo != null) _uploadDeliveryPhoto(photo, DeliveryPhotoKind.dropoff);
    // The backend issues the work invoice from this status change; show it
    // (the sheet waits until it's ready) so the worker sees their proof.
    if (mounted) _openInvoice();
  }

  void _openInvoice() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final sheet = showInvoiceSheet(
      context,
      invoiceId: InvoiceService.idFor(widget.gigCollection, _gig.id, uid),
      viewerIsWorker: true,
    );
    _invoiceSheet = sheet;
    sheet.whenComplete(() {
      if (identical(_invoiceSheet, sheet)) _invoiceSheet = null;
    });
  }

  // ── Delivery proof photos (pick-up → drop-off gigs only) ──────────────────
  Future<File?> _takeDeliveryPhoto(DeliveryPhotoKind kind) async {
    if (!_gig.hasDropoff || !deliveryPhotosRequired) return null;
    return showDeliveryPhotoStep(context, kind: kind);
  }

  /// Fire-and-forget: the status already moved on, the photo follows.
  void _uploadDeliveryPhoto(File photo, DeliveryPhotoKind kind) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    DeliveryPhotoService.upload(
      file: photo,
      progressRef: _targetRef,
      collection: widget.gigCollection,
      gigId: _gig.id,
      workerUid: uid,
      kind: kind,
    );
  }

  // ── Cancel gig — show reason form, save to Firestore, await admin review ──
  Future<void> _showCancelReasonDialog() async {
    final controller = TextEditingController();
    try {
      final submitted =
          await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (_) => _CancelReasonDialog(controller: controller),
          ) ??
          false;
      if (!submitted || !mounted) return;
      final reason = controller.text.trim();
      if (reason.isEmpty) return;
      await _targetRef.update({
        'cancellation_reason': FieldValue.arrayUnion([
          {'reason': reason, 'approved': null, 'requestedBy': 'worker'},
        ]),
        'lastProgressStatus': _lastStatusString,
        'cancellationRequestedAt': FieldValue.serverTimestamp(),
        'status': 'cancellation_requested',
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Cancellation request submitted. Pending admin review.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      // Redirect to the dashboard and close this screen right away — the
      // worker doesn't wait around here for admin approval; onCancel (which
      // tears the gig down for real) only fires once that approval lands.
      //
      // Deferred a frame: WorkingUI isn't its own route — it's swapped out
      // inline by a ternary in gig_worker_screen.dart, so this callback's
      // setState structurally unmounts WorkingUI's whole subtree. Calling
      // it synchronously right after the reason dialog's Navigator.pop
      // (whose Future can resolve before the dialog's own exit
      // animation/overlay teardown finishes, especially once the Firestore
      // write above resolves near-instantly from local cache) tore down an
      // ancestor the still-closing dialog depended on mid-teardown,
      // tripping Flutter's `_dependents.isEmpty` assertion.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.onCancellationRequested?.call();
      });
    } catch (e) {
      // Previously had no catch: a failed write (permission, network, a bad
      // multi-worker slot ref) surfaced nothing to the user — no error, no
      // redirect — leaving the screen looking silently stuck.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to submit cancellation request: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      controller.dispose();
    }
  }

  // ── Admin approved cancellation — notify and exit ─────────────────────────
  void _onAdminCancelled({bool byHost = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          byHost
              ? "The host's cancellation request was approved — this gig has been cancelled."
              : 'Your cancellation request has been approved.',
        ),
        backgroundColor: Colors.redAccent,
        behavior: SnackBarBehavior.floating,
      ),
    );
    widget.onCancel();
  }

  // ── Payment step — show confirmation sheet for worker to verify code ───────
  void _showWorkerPaymentConfirm() {
    if (!mounted) return;
    WorkerPaymentConfirmSheet.show(
      context: context,
      gigId: _gig.id,
      gigCollection: widget.gigCollection,
      budget: _gig.budget,
      currencyCode: _gig.currencyCode,
      hostName: _gig.hostName,
      slotWorkerId: _slotWorkerId,
      onConfirmed: _onPaymentConfirmed,
    );
  }

  /// Receiver-pays delivery: the host already confirmed the delivery; the
  /// worker confirms the receiver paid them cash. Completes the gig the same
  /// way a payment code does (earnings, Gig Points, rating).
  Future<void> _confirmCashReceived() async {
    final payer = _payment?.payerLabel ?? 'the receiver';
    final snap = await _targetRef.get();
    final amount = (snap.data()?['finalAmount'] as num?)?.toDouble() ?? _gig.budget;
    if (!mounted) return;
    final money = CurrencyFormatter.format(amount, _gig.currencyCode);
    final ok = await showCashReceivedModal(
      context,
      payerName: payer,
      amountText: money,
    );
    if (ok != true || !mounted) return;
    setState(() => _confirmingCash = true);
    // Stops the stream's own "completed" path from showing the rating too.
    _paymentConfirmShown = true;
    try {
      final paid = await WorkerPaymentConfirmSheet.completePayment(
        gigCollection: widget.gigCollection,
        gigId: _gig.id,
        slotWorkerId: _slotWorkerId,
        fallbackAmount: amount,
        currencyCode: _gig.currencyCode,
      );
      if (!mounted || _ratingShown) return;
      _ratingShown = true;
      _showThankYouThenRating(paid);
    } catch (e) {
      debugPrint('[WorkingUI] cash received failed: $e');
      _paymentConfirmShown = false;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't confirm the payment. Please try again.")),
        );
      }
    } finally {
      if (mounted) setState(() => _confirmingCash = false);
    }
  }

  // Called by WorkerPaymentConfirmSheet after Firestore update succeeds.
  // WorkingUI owns the pop so it always closes the right route, then shows
  // the rating dialog without any race against the Firestore stream.
  void _onPaymentConfirmed(double paidAmount) {
    if (!mounted || _ratingShown) return;
    _ratingShown = true;
    // Pop the payment sheet — this context owns the navigator that holds it.
    if (Navigator.of(context).canPop()) Navigator.of(context).pop();
    // Wait a frame so the sheet's pop transition fully settles before pushing
    // the celebration dialog on the same navigator.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _showThankYouThenRating(paidAmount);
    });
  }

  Future<void> _showThankYouThenRating(double paidAmount) async {
    if (mounted) {
      try {
        await GigCompletionCelebration.show(
          context: context,
          title: 'Thank You!',
          subtitle:
              'You have received ${CurrencyFormatter.format(paidAmount, _gig.currencyCode)} — great job getting this gig done!',
          icon: Icons.celebration_rounded,
        );
      } catch (e, st) {
        debugPrint('[WorkingUI] celebration dialog error: $e\n$st');
      }
    }
    if (!mounted) return;
    _showHostRatingAndComplete({
      'hostId': _gig.hostId,
      'hostName': _gig.hostName,
    });
  }

  // ── Show host rating dialog, then call onComplete ─────────────────────────
  Future<void> _showHostRatingAndComplete(Map<String, dynamic> data) async {
    final hostId = data['hostId'] as String? ?? '';
    final hostName = data['hostName'] as String? ?? 'Host';
    if (hostId.isNotEmpty && mounted) {
      await RatingDialog.show(
        context: context,
        rateeId: hostId,
        rateeName: hostName,
        rateeRole: RateeRole.host,
        gigId: _gig.id,
        gigCollection: widget.gigCollection,
        gigTitle: _gig.title,
        slotWorkerId: _slotWorkerId,
      );
    }
    // Leave the invoice open until the worker closes it themselves.
    final invoice = _invoiceSheet;
    if (invoice != null) await invoice;
    widget.onComplete();
  }

  // ── Fetch actual road route via OSRM ─────────────────────────────────────
  Future<void> _fetchRoute(LatLng from, LatLng to) async {
    // Directions to the rounded point would lead somewhere that isn't the
    // gig; wait for the host to share the exact spot.
    if (_approxOnly) return;
    try {
      final uri = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/'
        '${from.longitude},${from.latitude};'
        '${to.longitude},${to.latitude}'
        '?overview=full&geometries=polyline&steps=true',
      );
      final response = await http.get(uri).timeout(const Duration(seconds: 10));
      if (!mounted || response.statusCode != 200) return;
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final routes = data['routes'] as List?;
      if (routes == null || routes.isEmpty) return;
      final route = routes[0] as Map<String, dynamic>;
      final geometry = route['geometry'] as String;
      final decoded = PolylinePoints().decodePolyline(geometry);

      final durS = (route['duration'] as num?)?.toInt();

      final steps = <_RouteStep>[];
      final legs = route['legs'] as List?;
      if (legs != null && legs.isNotEmpty) {
        final rawSteps =
            (legs[0] as Map<String, dynamic>)['steps'] as List? ?? [];
        for (final s in rawSteps) {
          final step = s as Map<String, dynamic>;
          final dist = (step['distance'] as num?)?.toDouble() ?? 0;
          steps.add(
            _RouteStep(
              instruction: _buildStepInstruction(step),
              icon: _iconForStepData(step),
              distanceM: dist,
            ),
          );
        }
      }

      if (mounted) {
        setState(() {
          _routePoints = decoded
              .map((p) => LatLng(p.latitude, p.longitude))
              .toList();
          _routeEtaSeconds = durS;
          _routeSteps = steps;
        });
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _timer.cancel();
    _stopwatch.stop();
    _sheetController.dispose();
    _locationSub?.cancel();
    _locationServiceSub?.cancel();
    _gigSub?.cancel();
    _exactSub?.cancel();
    _locRequestSub?.cancel();
    _arrivedSoundPlayer.dispose();
    super.dispose();
  }

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final s = d.inSeconds % 60;
    if (h > 0) {
      return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final stepIndex = GigStep.values.indexOf(_step);
    final baseCopy = workerInstructionFor(
      _step,
      amount: _gig.budget,
      currencyCode: _gig.currencyCode,
    );
    // Delivery / errand gigs: say which point each leg is heading to.
    final copy = _arrivalNeedsExact && _step == GigStep.navigating
        ? (_gig.hasDropoff
              // One request covers the whole delivery: the shared location
              // holds both the pick-up and the drop-off.
              ? const GigStepCopy(
                  'Get the exact pick-up first',
                  "The host hasn't shared the exact pick-up yet. Ask for it below — once they share it you'll get the route to the pick-up and the drop-off.",
                )
              : const GigStepCopy(
                  'Get the exact location first',
                  "The host hasn't shared the exact spot yet. Ask for it below — the route and arrival check unlock once they share it.",
                ))
        : _approxOnly && _step == GigStep.navigating
        ? const GigStepCopy(
            'Head to the meeting point',
            "The host kept the exact spot private. Agree on where to meet in chat, and confirm your arrival once you're there.",
          )
        : !_gig.hasDropoff
        ? baseCopy
        : _step == GigStep.navigating
        ? const GigStepCopy(
            'Head to the pick-up point',
            "We'll detect your arrival automatically within 40 m — no need to check in.",
          )
        : _step == GigStep.arrived
        ? const GigStepCopy(
            "You're at the pick-up point",
            'Collect the item, then tap Start Gig to head to the drop-off.',
          )
        : _step == GigStep.working
        ? GigStepCopy(
            'Deliver to the drop-off point',
            _receiverPays
                ? 'Follow the map to the drop-off and hand it to ${_payment!.payerLabel}, who pays you in cash. Tap Delivered once it\'s handed over — it shows when you\'re within 20 m.'
                : 'Follow the map to the drop-off. Tap Delivered once it\'s handed over — it shows when you\'re within 20 m.',
          )
        : _receiverPays && _step == GigStep.taskComplete
        ? GigStepCopy(
            'Delivered!',
            'Waiting for the host to confirm the delivery. Then collect your cash from ${_payment!.payerLabel}.',
          )
        : _receiverPays && _step == GigStep.payment
        ? GigStepCopy(
            'Collect your pay',
            'Collect your cash from ${_payment!.payerLabel}, then tap "Cash received".',
          )
        : baseCopy;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final topInset = MediaQuery.of(context).padding.top;

    return Scaffold(
      backgroundColor: activeGigScreenBg(isDark),
      body: Stack(
        children: [
          // ── Full-screen map, always underneath ──────────────────────
          Positioned.fill(
            child: _ActiveGigMapCard(
              // Rebuilt per leg so it re-fits the camera on the new destination.
              key: ValueKey(_onDeliveryLeg),
              gig: _mapGig,
              // Delivery gigs show both points the whole time; the route
              // still leads only to the current leg's target (_mapGig).
              pickup: _gig.hasDropoff ? _gig.position : null,
              dropoff: _gig.dropoffPosition,
              onDeliveryLeg: _onDeliveryLeg,
              workerLocation: _workerLocation,
              // Once arrived there's no more route to travel — drop the
              // polyline so the map isn't showing stale directions to a
              // place the worker is already at.
              routePoints:
                  _isTravelling && !_approxOnly ? _routePoints : const [],
              approximate: _approxOnly,
              // Straight-line distance, not the OSRM driving-route distance
              // — this is what the 40m arrival geofence (_checkGeofence)
              // actually compares against, so the number shown here always
              // matches what triggers "arrived" instead of a road-distance
              // figure that can read as "already within range" while the
              // geofence (correctly) hasn't fired yet.
              routeDistanceM: _isTravelling && _workerLocation != null
                  ? Geolocator.distanceBetween(
                      _workerLocation!.latitude,
                      _workerLocation!.longitude,
                      _mapGig.position.latitude,
                      _mapGig.position.longitude,
                    )
                  : null,
              // Keeps the fitted route/markers centered in the strip still
              // visible above the sheet, instead of behind it.
              bottomPadding:
                  MediaQuery.of(context).size.height *
                  (_sheetCollapsed ? _sheetMin : _sheetInitial),
            ),
          ),

          // ── Floating back button over the map ───────────────────────
          Positioned(
            top: topInset + 10,
            left: 12,
            child: MapRoundButton(
              icon: Icons.arrow_back_ios_new_rounded,
              onTap: () => Navigator.of(context).maybePop(),
            ),
          ),

          // ── Draggable bottom sheet — drag down to reveal the full map,
          // snaps between _sheetMin (collapsed) and _sheetInitial (open).
          DraggableScrollableSheet(
            controller: _sheetController,
            initialChildSize: _sheetInitial,
            minChildSize: _sheetMin,
            maxChildSize: _sheetInitial,
            snap: true,
            snapSizes: const [_sheetMin, _sheetInitial],
            builder: (ctx, scrollController) => Container(
              decoration: BoxDecoration(
                color: activeGigScreenBg(isDark),
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.08),
                    blurRadius: 16,
                    offset: const Offset(0, -4),
                  ),
                ],
              ),
              child: SafeArea(
                top: false,
                child: Column(
                  children: [
                    // Drag handle — handled manually (jumpTo/animateTo)
                    // rather than relying solely on the sheet's built-in
                    // scroll-position-driven drag, since that coordination
                    // can get out-competed by the native map view sitting
                    // underneath wherever the sheet overlaps it.
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onVerticalDragUpdate: (details) {
                        if (!_sheetController.isAttached) return;
                        final screenHeight = MediaQuery.of(context).size.height;
                        final newSize =
                            (_sheetController.size -
                                    details.delta.dy / screenHeight)
                                .clamp(_sheetMin, _sheetInitial);
                        _sheetController.jumpTo(newSize);
                      },
                      onVerticalDragEnd: (details) {
                        if (!_sheetController.isAttached) return;
                        final current = _sheetController.size;
                        final mid = (_sheetMin + _sheetInitial) / 2;
                        final target = current < mid
                            ? _sheetMin
                            : _sheetInitial;
                        _sheetController.animateTo(
                          target,
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOut,
                        );
                      },
                      child: Container(
                        width: double.infinity,
                        color: Colors.transparent,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Center(
                          child: Container(
                            width: 40,
                            height: 4,
                            decoration: BoxDecoration(
                              color: isDark ? Colors.white24 : Colors.black12,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        controller: scrollController,
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // ── Location warning ─────────────────────
                            if (_locationWarning != null) ...[
                              Container(
                                width: double.infinity,
                                color: Colors.orange.shade700,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 8,
                                ),
                                child: Row(
                                  children: [
                                    const Icon(
                                      Icons.location_off_rounded,
                                      color: Colors.white,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        _locationWarning!,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                    if (!_locationWarning!.contains('settings'))
                                      TextButton(
                                        onPressed: _restartLocation,
                                        style: TextButton.styleFrom(
                                          foregroundColor: Colors.white,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                          ),
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        child: const Text(
                                          'Retry',
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                    if (_locationWarning!.contains('settings'))
                                      TextButton(
                                        onPressed: () =>
                                            Geolocator.openAppSettings(),
                                        style: TextButton.styleFrom(
                                          foregroundColor: Colors.white,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                          ),
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        child: const Text(
                                          'Settings',
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],

                            ActiveGigProgressCard(
                              stepIndex: stepIndex,
                              title: copy.title,
                              body: copy.body,
                              elapsed: _step == GigStep.working
                                  ? _fmt(_elapsed)
                                  : null,
                              arrivedPromptVisible: !_cancelPending &&
                                  (_arrivedPromptVisible ||
                                      (_approxOnly &&
                                          !_arrivalNeedsExact &&
                                          _step == GigStep.navigating)),
                              arrivedPromptText: _approxOnly
                                  ? 'Confirm once you’ve reached the gig.'
                                  : "You're at the location — confirm your arrival.",
                              onConfirmArrival: _confirmArrival,
                              isCancelPending: _cancelPending,
                              cancelRequestedByHost: _cancelRequestedByHost,
                              showStartGig:
                                  !_cancelPending && _step == GigStep.arrived,
                              onStartGig: _startWork,
                              showGigComplete:
                                  !_cancelPending &&
                                  _step == GigStep.working &&
                                  (!_gig.hasDropoff || _nearDropoff),
                              onGigComplete: _completeWork,
                              gigCompleteLabel: _gig.hasDropoff
                                  ? 'Delivered'
                                  : 'Gig Complete',
                              accent: kWorkerAccent,
                              stepLabels: _gig.hasDropoff
                                  ? kStepLabelsDelivery
                                  : kStepLabels,
                            ),
                            const SizedBox(height: 16),

                            // ── Work invoice (proof of work) once the gig is done.
                            if (_step == GigStep.taskComplete ||
                                _step == GigStep.payment ||
                                _step == GigStep.completed) ...[
                              SizedBox(
                                width: double.infinity,
                                height: 44,
                                child: OutlinedButton.icon(
                                  onPressed: _openInvoice,
                                  icon: const Icon(Icons.receipt_long_rounded, size: 19),
                                  label: const Text(
                                    'View work invoice',
                                    style: TextStyle(fontWeight: FontWeight.w700),
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: kWorkerAccent.solid,
                                    side: BorderSide(color: kWorkerAccent.solid),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],

                            // ── Reopen payment code entry (worker backed out of
                            // it earlier). _paymentConfirmShown only ever flips
                            // once — if the sheet gets dismissed via back press,
                            // nothing else re-triggers it, so this button calls
                            // _showWorkerPaymentConfirm directly instead of
                            // relying on that one-shot flag.
                            if (_step == GigStep.payment && _receiverPays) ...[
                              SizedBox(
                                width: double.infinity,
                                height: 46,
                                child: ElevatedButton.icon(
                                  onPressed: _confirmingCash ? null : _confirmCashReceived,
                                  icon: _confirmingCash
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                        )
                                      : const Icon(Icons.payments_rounded, size: 20),
                                  label: Text(
                                    'Cash received from ${_payment!.payerLabel}',
                                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF22C55E),
                                    foregroundColor: Colors.white,
                                    elevation: 0,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 16),
                            ] else if (_step == GigStep.payment) ...[
                              SizedBox(
                                width: double.infinity,
                                height: 46,
                                child: ElevatedButton.icon(
                                  onPressed: _showWorkerPaymentConfirm,
                                  icon: const Icon(
                                    Icons.qr_code_scanner_rounded,
                                    size: 20,
                                  ),
                                  label: const Text(
                                    'Enter Payment Code',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF22C55E),
                                    foregroundColor: Colors.white,
                                    elevation: 0,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 16),
                            ],

                            // Who to hand the item to (receiver-pays deliveries).
                            if (_receiverPays &&
                                _step != GigStep.completed) ...[
                              _ReceiverCard(payment: _payment!),
                              const SizedBox(height: 12),
                            ],

                            // Exact location not shared yet: ask the host.
                            if (_approxOnly &&
                                _step != GigStep.completed) ...[
                              WorkerExactLocationCard(
                                collection: widget.gigCollection,
                                gigId: widget.gig.id,
                                hostId: widget.gig.hostId,
                                gigTitle: widget.gig.title,
                                workerName: context
                                        .read<CurrentUserProvider>()
                                        .currentName ??
                                    '',
                                workerId:
                                    FirebaseAuth.instance.currentUser?.uid ?? '',
                                isDark: Theme.of(context).brightness ==
                                    Brightness.dark,
                              ),
                              const SizedBox(height: 12),
                            ],

                            _GigHostCard(gig: _gig),

                            const SizedBox(height: 20),

                            // ── Cancel gig (only while still on the way /
                            // working) ──────────────────────────────────────
                            if (!_cancelPending &&
                                (_step == GigStep.navigating ||
                                    _step == GigStep.arrived ||
                                    _step == GigStep.working))
                              CancelGigSection(
                                onPressed: _showCancelReasonDialog,
                                label: 'Cancel Application',
                                caption:
                                    'Cancelling after being selected may affect your worker rating',
                              ),

                            const SizedBox(height: 20),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // ── Arrow-up button — only while the sheet is collapsed ─────
          if (_sheetCollapsed)
            Positioned(
              right: 16,
              bottom: 24 + MediaQuery.of(context).padding.bottom,
              child: MapRoundButton(
                icon: Icons.keyboard_arrow_up_rounded,
                onTap: _toggleSheet,
              ),
            ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Full-bleed tracking map shown at the top of the active-gig screen —
//  edge-to-edge, no card border/radius, since it now fills its own section
//  instead of sitting embedded inside the scrollable content below.
// ─────────────────────────────────────────────────────────────────────────────
class _ActiveGigMapCard extends StatefulWidget {
  final GigMarkerData gig;
  // Delivery gigs: both points, shown with their own pins on every leg.
  final LatLng? pickup;
  final LatLng? dropoff;
  final bool onDeliveryLeg;
  final LatLng? workerLocation;
  final List<LatLng> routePoints;
  final double? routeDistanceM;
  final double bottomPadding;
  // Exact location not shared yet: the gig is shown as a ~1 km area.
  final bool approximate;

  const _ActiveGigMapCard({
    super.key,
    required this.gig,
    this.pickup,
    this.dropoff,
    this.onDeliveryLeg = false,
    required this.workerLocation,
    required this.routePoints,
    this.routeDistanceM,
    this.bottomPadding = 0,
    this.approximate = false,
  });

  @override
  State<_ActiveGigMapCard> createState() => _ActiveGigMapCardState();
}

class _ActiveGigMapCardState extends State<_ActiveGigMapCard> {
  // Unchanged from the previous _NavigatingSectionState — tapping the
  // destination marker still opens the same in-app-browser directions link.
  Future<void> _openNavigation() async {
    final dest = widget.gig.position;
    final dirUri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1'
      '&destination=${dest.latitude},${dest.longitude}'
      '&travelmode=driving',
    );
    await launchUrl(dirUri, mode: LaunchMode.inAppBrowserView);
  }

  @override
  Widget build(BuildContext context) {
    final distText = widget.routeDistanceM != null
        ? ' · ${widget.approximate ? '~' : ''}${fmtDist(widget.routeDistanceM!)}'
        : '';
    // Below the floating back button / status pill the parent screen draws
    // over this map, so the legend never sits underneath them.
    final chipTop = MediaQuery.of(context).padding.top + 56;
    return Stack(
      children: [
        Positioned.fill(
          child: _NavMapCore(
            gig: widget.gig,
            pickup: widget.pickup,
            dropoff: widget.dropoff,
            onDeliveryLeg: widget.onDeliveryLeg,
            workerLocation: widget.workerLocation,
            routePoints: widget.routePoints,
            approximate: widget.approximate,
            onDestinationTap: widget.approximate ? null : _openNavigation,
            // Smaller than the default 60 so the fixed padding doesn't eat
            // too much of the frame and force excess zoom-out.
            fitPadding: 20,
            bottomPadding: widget.bottomPadding,
          ),
        ),
        Positioned(
          left: 8,
          top: chipTop,
          child: MapInfoChip(
            primaryLabel: 'You',
            primaryDotColor: kWorkerAccent.solid,
            secondaryLabel: widget.approximate
                ? 'Gig area (~1 km)$distText'
                : widget.dropoff == null
                ? 'Gig  - - Route$distText'
                : widget.onDeliveryLeg
                    ? 'Drop-off  - - Route$distText'
                    : 'Pick-up  - - Route$distText',
            secondaryDotColor: widget.dropoff == null
                ? Colors.red
                : widget.onDeliveryLeg
                    ? _kDropoffPin
                    : _kPickupPin,
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Navigation map core — renders the Google/OSM map, always full-bleed within
//  whatever bounds its parent gives it.
// ─────────────────────────────────────────────────────────────────────────────
// Delivery gig pin colors (the pins themselves: route_pins.dart).
final _kPickupPin = RoutePin.pickup.color;
// Radius of the area shown while the exact location isn't shared.
const double _kAreaRadiusM = 1000;
final _kDropoffPin = RoutePin.dropoff.color;

class _NavMapCore extends StatefulWidget {
  final GigMarkerData gig;
  // Delivery gigs: pick-up and drop-off pins on every leg (null otherwise —
  // then the single red gig pin is used as before).
  final LatLng? pickup;
  final LatLng? dropoff;
  final bool onDeliveryLeg;
  final LatLng? workerLocation;
  final List<LatLng> routePoints;
  final VoidCallback? onDestinationTap;
  final double fitPadding;
  // Exact location not shared yet: a ~1 km circle instead of the gig pin.
  final bool approximate;
  // Extra bottom inset, in logical pixels, matching how much of the map
  // the draggable bottom sheet currently covers — keeps the fitted
  // route/markers centered in the visible area instead of behind it.
  final double bottomPadding;

  const _NavMapCore({
    required this.gig,
    this.pickup,
    this.dropoff,
    this.onDeliveryLeg = false,
    required this.workerLocation,
    required this.routePoints,
    this.onDestinationTap,
    this.fitPadding = 60,
    this.bottomPadding = 0,
    this.approximate = false,
  });

  @override
  State<_NavMapCore> createState() => _NavMapCoreState();
}

class _NavMapCoreState extends State<_NavMapCore> {
  GoogleMapController? _googleMapController;
  // Box / flag pins for delivery gigs (route_pins.dart), drawn once.
  BitmapDescriptor? _pickupIcon;
  BitmapDescriptor? _dropoffIcon;
  bool _useGoogleMaps = GmsAvailability.cachedIsAvailable;
  final _osmController = fm.MapController();
  bool _osmMapReady = false;

  @override
  void initState() {
    super.initState();
    GmsAvailability.isAvailable.then((v) {
      if (mounted) setState(() => _useGoogleMaps = v);
    });
    if (widget.dropoff != null) {
      Future.wait([
        routePinIcon(RoutePin.pickup),
        routePinIcon(RoutePin.dropoff),
      ]).then((icons) {
        if (mounted) {
          setState(() {
            _pickupIcon = icons[0];
            _dropoffIcon = icons[1];
          });
        }
      });
    }
  }

  @override
  void dispose() {
    _googleMapController?.dispose();
    _osmController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_NavMapCore oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Also re-fit when the route arrives/changes (it's fetched async, often
    // slightly after the location update that triggered this rebuild), so
    // the polyline itself is never left clipped outside the fitted bounds.
    if (widget.workerLocation != oldWidget.workerLocation ||
        widget.routePoints.length != oldWidget.routePoints.length ||
        widget.bottomPadding != oldWidget.bottomPadding) {
      _animateToFit();
    }
  }

  // Fits the camera so both the worker's live position and the gig
  // destination stay in view, instead of a fixed zoom that may crop one out.
  void _animateToFit() {
    final worker = widget.workerLocation;
    final gigPos = LatLng(
      widget.gig.position.latitude,
      widget.gig.position.longitude,
    );
    if (worker == null) {
      if (_useGoogleMaps) {
        _googleMapController?.animateCamera(
          CameraUpdate.newLatLngZoom(gigPos, 15.0),
        );
      } else if (_osmMapReady) {
        _osmController.move(ll.LatLng(gigPos.latitude, gigPos.longitude), 15.0);
      }
      return;
    }

    // Fit the worker, the current leg's destination (widget.gig — the
    // pick-up, then the drop-off) and the route still ahead, so the camera
    // zooms in as the worker closes in. Every route point counts, or a curvy
    // road can bow outside the bounds and get clipped. The other delivery
    // point is left out: keeping both pick-up and drop-off in frame stopped
    // the zoom at their distance apart.
    var swLat = min(gigPos.latitude, worker.latitude);
    var swLng = min(gigPos.longitude, worker.longitude);
    var neLat = max(gigPos.latitude, worker.latitude);
    var neLng = max(gigPos.longitude, worker.longitude);
    for (final p in widget.routePoints) {
      swLat = min(swLat, p.latitude);
      swLng = min(swLng, p.longitude);
      neLat = max(neLat, p.latitude);
      neLng = max(neLng, p.longitude);
    }
    // At least ~150 m across, so the last few metres don't zoom to street
    // furniture level.
    const minSpan = 0.0014;
    if (neLat - swLat < minSpan) {
      final c = (neLat + swLat) / 2;
      swLat = c - minSpan / 2;
      neLat = c + minSpan / 2;
    }
    if (neLng - swLng < minSpan) {
      final c = (neLng + swLng) / 2;
      swLng = c - minSpan / 2;
      neLng = c + minSpan / 2;
    }

    if (_useGoogleMaps) {
      _googleMapController?.animateCamera(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(
            southwest: LatLng(swLat, swLng),
            northeast: LatLng(neLat, neLng),
          ),
          widget.fitPadding,
        ),
      );
    } else if (_osmMapReady) {
      _osmController.fitCamera(
        fm.CameraFit.bounds(
          bounds: fm.LatLngBounds(
            ll.LatLng(swLat, swLng),
            ll.LatLng(neLat, neLng),
          ),
          padding: EdgeInsets.fromLTRB(
            widget.fitPadding,
            widget.fitPadding,
            widget.fitPadding,
            widget.fitPadding + widget.bottomPadding,
          ),
        ),
      );
    }
  }

  Set<Marker> _buildGoogleMarkers() {
    // Worker location is shown by the native blue dot (myLocationEnabled: true).
    // Only the gig destination needs a pin.
    final gigPos = LatLng(
      widget.gig.position.latitude,
      widget.gig.position.longitude,
    );
    final pickup = widget.pickup, dropoff = widget.dropoff;
    if (pickup != null && dropoff != null) {
      return {
        Marker(
          markerId: const MarkerId('pickup'),
          position: pickup,
          icon: _pickupIcon ??
              BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueOrange),
          anchor: _pickupIcon != null ? kRoutePinAnchor : const Offset(0.5, 1),
          // Already collected on the delivery leg — keep it, but faded.
          alpha: widget.onDeliveryLeg ? 0.45 : 1,
          zIndexInt: widget.onDeliveryLeg ? 0 : 1,
          infoWindow: InfoWindow(
            title: widget.onDeliveryLeg ? 'Pick-up (done)' : 'Pick-up',
            snippet: widget.onDeliveryLeg ? null : 'Tap for directions',
          ),
        ),
        Marker(
          markerId: const MarkerId('dropoff'),
          position: dropoff,
          icon: _dropoffIcon ??
              BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen),
          anchor: _dropoffIcon != null ? kRoutePinAnchor : const Offset(0.5, 1),
          zIndexInt: widget.onDeliveryLeg ? 1 : 0,
          infoWindow: InfoWindow(
            title: 'Drop-off',
            snippet: widget.onDeliveryLeg
                ? 'Tap for directions'
                : 'Next, after the pick-up',
          ),
        ),
      };
    }
    if (widget.approximate) return {};
    return {
      Marker(
        markerId: const MarkerId('gig'),
        position: gigPos,
        icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed),
        // No custom onTap — tapping shows the info window, and Android's
        // native map toolbar (Directions / Open in Google Maps) appears
        // alongside it automatically since mapToolbarEnabled defaults to true.
        infoWindow: InfoWindow(
          title: widget.gig.title.isNotEmpty
              ? widget.gig.title
              : 'Gig Location',
          snippet: 'Tap for directions',
        ),
      ),
    };
  }

  Set<Polyline> _buildPolylines() {
    if (widget.routePoints.isEmpty) return {};
    return {
      Polyline(
        polylineId: const PolylineId('route'),
        points: widget.routePoints,
        color: kBlue,
        width: 4,
      ),
    };
  }

  Widget _buildOsmMap() {
    final gigPos = ll.LatLng(
      widget.gig.position.latitude,
      widget.gig.position.longitude,
    );
    final workerPos = widget.workerLocation != null
        ? ll.LatLng(
            widget.workerLocation!.latitude,
            widget.workerLocation!.longitude,
          )
        : null;
    final osmMarkers = <fm.Marker>[];
    if (workerPos != null) {
      osmMarkers.add(
        fm.Marker(
          point: workerPos,
          width: 28,
          height: 28,
          child: Container(
            decoration: BoxDecoration(
              color: Colors.lightBlue,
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
    fm.Marker pinAt(LatLng at, RoutePin pin, {required bool current, bool faded = false}) =>
        fm.Marker(
          point: ll.LatLng(at.latitude, at.longitude),
          width: kRoutePinWidth,
          height: kRoutePinHeight,
          // Tip of the pin on the point.
          alignment: Alignment.topCenter,
          child: GestureDetector(
            onTap: current ? widget.onDestinationTap : null,
            child: RoutePinMarker(pin: pin, faded: faded),
          ),
        );
    if (widget.pickup != null && widget.dropoff != null) {
      osmMarkers.add(pinAt(widget.pickup!, RoutePin.pickup,
          current: !widget.onDeliveryLeg, faded: widget.onDeliveryLeg));
      osmMarkers.add(pinAt(widget.dropoff!, RoutePin.dropoff,
          current: widget.onDeliveryLeg));
    } else if (!widget.approximate) {
    osmMarkers.add(
      fm.Marker(
        point: gigPos,
        width: 32,
        height: 32,
        child: GestureDetector(
          onTap: widget.onDestinationTap,
          child: Container(
            decoration: BoxDecoration(
              color: Colors.red,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
              boxShadow: const [
                BoxShadow(color: Colors.black26, blurRadius: 4),
              ],
            ),
            child: const Icon(
              Icons.work_rounded,
              color: Colors.white,
              size: 16,
            ),
          ),
        ),
      ),
    );
    }
    final routePoints = widget.routePoints
        .map((p) => ll.LatLng(p.latitude, p.longitude))
        .toList();
    return fm.FlutterMap(
      mapController: _osmController,
      options: fm.MapOptions(
        initialCenter: workerPos ?? gigPos,
        initialZoom: 14.0,
        onMapReady: () {
          if (mounted) setState(() => _osmMapReady = true);
          _animateToFit();
        },
        interactionOptions: const fm.InteractionOptions(
          flags:
              fm.InteractiveFlag.pinchZoom |
              fm.InteractiveFlag.doubleTapZoom |
              fm.InteractiveFlag.drag,
        ),
      ),
      children: [
        fm.TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.giggre.mobile',
        ),
        if (widget.approximate)
          fm.CircleLayer(
            circles: [
              fm.CircleMarker(
                point: gigPos,
                radius: _kAreaRadiusM,
                useRadiusInMeter: true,
                color: Colors.red.withValues(alpha: 0.12),
                borderColor: Colors.red.withValues(alpha: 0.55),
                borderStrokeWidth: 2,
              ),
            ],
          ),
        if (routePoints.isNotEmpty)
          fm.PolylineLayer(
            polylines: [
              fm.Polyline(points: routePoints, color: kBlue, strokeWidth: 4),
            ],
          ),
        fm.MarkerLayer(markers: osmMarkers),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final gigPos = LatLng(
      widget.gig.position.latitude,
      widget.gig.position.longitude,
    );
    final initialTarget = widget.workerLocation ?? gigPos;

    final mapWidget = _useGoogleMaps
        ? GoogleMap(
            style: Theme.of(context).brightness == Brightness.dark
                ? kDarkMapStyle
                : null,
            onMapCreated: (controller) {
              _googleMapController = controller;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _animateToFit();
              });
            },
            initialCameraPosition: CameraPosition(
              target: initialTarget,
              zoom: 14.0,
            ),
            myLocationEnabled: true,
            myLocationButtonEnabled: false,
            zoomControlsEnabled: false,
            padding: EdgeInsets.only(bottom: widget.bottomPadding),
            markers: _buildGoogleMarkers(),
            polylines: _buildPolylines(),
            circles: widget.approximate
                ? {
                    Circle(
                      circleId: const CircleId('gig-area'),
                      center: gigPos,
                      radius: _kAreaRadiusM,
                      fillColor: Colors.red.withValues(alpha: 0.12),
                      strokeColor: Colors.red.withValues(alpha: 0.55),
                      strokeWidth: 2,
                    ),
                  }
                : const <Circle>{},
            // No EagerGestureRecognizer override here — this map is now the
            // full-screen background behind a DraggableScrollableSheet, and
            // an eager recognizer on the map would win every gesture arena
            // contest against the sheet's own drag handling, making the
            // sheet undraggable wherever it overlaps the map.
          )
        : _buildOsmMap();

    return mapWidget;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Receiver card — on a receiver-pays delivery, who the worker hands the item
//  to (and collects the cash from), with Call / Text when the host gave a
//  number.
// ─────────────────────────────────────────────────────────────────────────────
class _ReceiverCard extends StatelessWidget {
  final DeliveryPayment payment;
  const _ReceiverCard({required this.payment});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final name = payment.receiverName.isNotEmpty ? payment.receiverName : 'Receiver';
    final phone = payment.receiverPhone;
    final green = RoutePin.dropoff.color;

    Future<void> contact(String scheme) async {
      var opened = false;
      try {
        opened = await launchUrl(Uri(scheme: scheme, path: phone));
      } catch (_) {}
      if (opened || !context.mounted) return;
      // No phone / messages app (e.g. the iOS Simulator, a tablet) — copy
      // the number so it can still be used.
      await Clipboard.setData(ClipboardData(text: phone));
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            scheme == 'tel'
                ? "This device can't make calls. $name's number was copied."
                : "This device can't send texts. $name's number was copied.",
          ),
        ),
      );
    }

    Widget action(IconData icon, String label, String scheme) => Expanded(
      child: OutlinedButton.icon(
        onPressed: () => contact(scheme),
        icon: Icon(icon, size: 18),
        label: Text(label),
        style: OutlinedButton.styleFrom(
          foregroundColor: green,
          side: BorderSide(color: green.withValues(alpha: 0.5)),
          padding: const EdgeInsets.symmetric(vertical: 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
    );

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: activeGigCardBg(isDark),
        borderRadius: BorderRadius.circular(kActiveGigCardRadius),
        border: Border.all(color: activeGigCardBorder(isDark)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'RECEIVER',
            style: TextStyle(
              fontSize: 11,
              letterSpacing: 0.8,
              fontWeight: FontWeight.w700,
              color: activeGigTextMuted(isDark),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'Pays you in cash at the drop-off',
            style: TextStyle(fontSize: 11, color: activeGigTextMuted(isDark)),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              CircleAvatar(
                radius: 22,
                backgroundColor: green.withValues(alpha: 0.12),
                child: Icon(Icons.person_rounded, color: green),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: activeGigTextPrimary(isDark),
                      ),
                    ),
                    if (phone.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        phone,
                        style: TextStyle(fontSize: 12.5, color: activeGigTextSecondary(isDark)),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (phone.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                action(Icons.call_rounded, 'Call', 'tel'),
                const SizedBox(width: 10),
                action(Icons.sms_rounded, 'Text', 'sms'),
              ],
            ),
          ] else ...[
            const SizedBox(height: 8),
            Text(
              'No number given. Message the host if you can\'t find them.',
              style: TextStyle(fontSize: 12, color: activeGigTextMuted(isDark)),
            ),
          ],
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Gig + host card
// ─────────────────────────────────────────────────────────────────────────────
class _GigHostCard extends StatelessWidget {
  final GigMarkerData gig;
  const _GigHostCard({required this.gig});

  String get _initials {
    final parts = gig.hostName.trim().split(' ');
    if (parts.length >= 2) {
      return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
    }
    return gig.hostName.isNotEmpty ? gig.hostName[0].toUpperCase() : '?';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: activeGigCardBg(isDark),
        borderRadius: BorderRadius.circular(kActiveGigCardRadius),
        border: Border.all(color: activeGigCardBorder(isDark)),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  gig.title,
                  style: TextStyle(
                    color: activeGigTextPrimary(isDark),
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              RichText(
                textAlign: TextAlign.right,
                text: TextSpan(
                  children: [
                    TextSpan(
                      text: CurrencyFormatter.pay(
                        gig.payType == 'hourly' && gig.hourlyRate != null
                            ? gig.hourlyRate!
                            : gig.budget,
                        gig.currencyCode,
                      ),
                      style: TextStyle(
                        color: kWorkerAccent.solid,
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    // Flat rate: amount only, plus "/ you" when the gig
                    // takes several workers (it's this worker's share).
                    if (gig.payType == 'hourly' || gig.isMultiWorker)
                    TextSpan(
                      text: gig.payType == 'hourly' ? ' / hr' : ' / you',
                      style: TextStyle(
                        color: activeGigTextMuted(isDark),
                        fontSize: 10,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    // Converted from another currency: the original amount.
                    TextSpan(
                      text: CurrencyFormatter.origSuffix(
                        gig.payType == 'hourly' && gig.hourlyRate != null
                            ? gig.hourlyRate!
                            : gig.budget,
                        gig.currencyCode,
                      ),
                      style: TextStyle(
                        color: activeGigTextMuted(isDark),
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (gig.isMultiWorker) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(
                  Icons.groups_rounded,
                  color: activeGigTextMuted(isDark),
                  size: 12,
                ),
                const SizedBox(width: 5),
                Text(
                  'You\'re one of ${gig.workerSlots} workers on this gig, paid independently',
                  style: TextStyle(
                    color: activeGigTextMuted(isDark),
                    fontSize: 10.5,
                  ),
                ),
              ],
            ),
          ],
          if (gig.address.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.location_on_outlined,
                  color: activeGigTextMuted(isDark),
                  size: 14,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    dedupedAddress(gig.address),
                    style: TextStyle(
                      color: activeGigTextMuted(isDark),
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
          ],
          // The job itself — what the host asked for.
          if (gig.description.trim().isNotEmpty) ...[
            const SizedBox(height: 12),
            GigDescriptionBlock(
              text: gig.description.trim(),
              accent: kWorkerAccent.solid,
            ),
          ],
          if (gig.petInfo != null) ...[
            const SizedBox(height: 12),
            PetInfoSummary(
              info: gig.petInfo!,
              labelStyle: TextStyle(
                fontSize: 10.5,
                letterSpacing: 0.8,
                fontWeight: FontWeight.w700,
                color: activeGigTextMuted(isDark),
              ),
              textColor: activeGigTextSecondary(isDark),
              mutedColor: activeGigTextMuted(isDark),
            ),
          ],
          const SizedBox(height: 14),
          Divider(
            height: 0,
            thickness: 1,
            color: activeGigDividerColor(isDark),
          ),
          const SizedBox(height: 14),
          if (gig.hostId.isNotEmpty)
            Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: kWorkerAccent.solid.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    _initials,
                    style: TextStyle(
                      color: kWorkerAccent.solid,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        gig.hostName.isNotEmpty ? gig.hostName : '—',
                        style: TextStyle(
                          color: activeGigTextPrimary(isDark),
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        'Your host',
                        style: TextStyle(
                          color: activeGigTextMuted(isDark),
                          fontSize: 10.5,
                        ),
                      ),
                    ],
                  ),
                ),
                PartyActionCircle(
                  bg: kWorkerAccent.solid.withValues(alpha: 0.12),
                  child: CallUserAction(
                    targetUserId: gig.hostId,
                    targetUserName: gig.hostName,
                    callType: CallType.voice,
                    iconColor: kWorkerAccent.solid,
                    gigId: gig.id,
                    viewerIsWorker: true,
                  ),
                ),
                const SizedBox(width: 8),
                PartyActionCircle(
                  bg: kWorkerAccent.solid.withValues(alpha: 0.12),
                  child: CallUserAction(
                    targetUserId: gig.hostId,
                    targetUserName: gig.hostName,
                    callType: CallType.video,
                    iconColor: kWorkerAccent.solid,
                    gigId: gig.id,
                    viewerIsWorker: true,
                  ),
                ),
                const SizedBox(width: 8),
                PartyActionCircle(
                  bg: kWorkerAccent.solid,
                  child: GigChatAction(
                    gigId: gig.id,
                    targetUserId: gig.hostId,
                    targetUserName: gig.hostName,
                    iconColor: Colors.white,
                    viewerIsWorker: true,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Cancel Reason Dialog — worker states reason; admin decides approval
// ─────────────────────────────────────────────────────────────────────────────
class _CancelReasonDialog extends StatefulWidget {
  final TextEditingController controller;
  const _CancelReasonDialog({required this.controller});

  @override
  State<_CancelReasonDialog> createState() => _CancelReasonDialogState();
}

class _CancelReasonDialogState extends State<_CancelReasonDialog> {
  bool _hasText = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
  }

  void _onChanged() {
    final has = widget.controller.text.trim().isNotEmpty;
    if (has != _hasText) setState(() => _hasText = has);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cardColor = Theme.of(context).cardColor;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return AlertDialog(
      backgroundColor: cardColor,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      contentPadding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.redAccent.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.cancel_outlined,
              color: Colors.redAccent,
              size: 28,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'Request Cancellation',
            style: TextStyle(
              color: onSurface,
              fontSize: 17,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Your request will be reviewed by an admin before the gig is cancelled.',
            style: TextStyle(color: kSub, fontSize: 12),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: widget.controller,
            maxLines: 4,
            minLines: 3,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(color: onSurface, fontSize: 13),
            decoration: InputDecoration(
              hintText: 'Describe your reason for cancelling...',
              hintStyle: TextStyle(
                color: kSub.withValues(alpha: 0.6),
                fontSize: 13,
              ),
              filled: true,
              fillColor: isDark
                  ? Colors.white.withValues(alpha: 0.05)
                  : Colors.black.withValues(alpha: 0.04),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: Colors.redAccent.withValues(alpha: 0.3),
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: Colors.redAccent.withValues(alpha: 0.25),
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(
                  color: Colors.redAccent,
                  width: 1.5,
                ),
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text('Go Back', style: TextStyle(color: kSub)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: ElevatedButton(
                  onPressed: _hasText
                      ? () => Navigator.pop(context, true)
                      : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.redAccent,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: Colors.redAccent.withValues(
                      alpha: 0.35,
                    ),
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                  child: const Text(
                    'Submit Request',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
