import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_polyline_points/flutter_polyline_points.dart';
import 'package:geolocator/geolocator.dart';
import 'package:giggre_app/features/call/call_user_action.dart';
import 'package:giggre_app/features/chat/gig_chat_action.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/providers/current_user_provider.dart';
import '../../../../core/services/delivery_photo_service.dart';
import '../../../../core/services/gig_location_privacy.dart';
import '../../../../core/services/gms_availability.dart';
import '../../../../core/services/invoice_service.dart';
import '../../../../core/services/rating_service.dart';
import '../../../../core/theme/map_style.dart';
import '../../../../core/utils/cancellation_request.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/delivery_stops.dart';
import '../../../../core/widgets/gig_completion_celebration.dart';
import '../../../../core/widgets/rating_dialog.dart';
import '../../../gig_shared/active_gig_step.dart';
import '../../../gig_shared/active_gig_theme.dart';
import '../../../gig_shared/active_gig_widgets.dart';
import '../../../gig_shared/invoice_widgets.dart';
import '../../../gig_shared/location_request_widgets.dart';
import '../../../gig_shared/route_pins.dart';
import 'delivery_photo_step.dart';
import 'gig_map_section.dart';
import 'worker_payment_confirm_sheet.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  DeliveryJobScreen — the active-job screen for a multi-stop delivery gig
//  (an ordered pickup + list of drop-offs, `GigMarkerData.drops` —
//  core/utils/delivery_stops.dart). A separate screen from WorkingUI rather
//  than an extension of it: WorkingUI's two-leg logic is deeply wired around
//  exactly one fixed drop-off, and generalizing it in place risked regressing
//  every existing single-dropoff/no-dropoff gig. Same widget API as WorkingUI
//  (gig/gigCollection/onComplete/onCancel/onCancellationRequested) so
//  gig_worker_screen.dart can swap between the two as a drop-in alternative.
//
//  V1 scope: see the proud-honking-pnueli plan — geofence-based auto-arrival,
//  near-pickup/near-dropoff push triggers, and the abono/receiver-pays cash
//  nuances are explicitly deferred. The worker does photograph the items at
//  pick-up and again at each stop before it can be marked delivered — see
//  _takeDeliveryPhoto/_uploadDeliveryPhoto, reusing WorkingUI's
//  DeliveryPhotoService/showDeliveryPhotoStep but with one photo "kind" per
//  stop (DeliveryPhotoKind.stop(index)) instead of a single fixed dropoff.
//  The payment/rating/completion tail below is the same reusable chain
//  WorkingUI already uses.
// ─────────────────────────────────────────────────────────────────────────────
class DeliveryJobScreen extends StatefulWidget {
  final GigMarkerData gig;
  final VoidCallback onComplete;
  final VoidCallback onCancel;
  final VoidCallback? onCancellationRequested;
  final String gigCollection;

  const DeliveryJobScreen({
    super.key,
    required this.gig,
    required this.onComplete,
    required this.onCancel,
    this.onCancellationRequested,
    this.gigCollection = 'quick_gigs',
  });

  @override
  State<DeliveryJobScreen> createState() => _DeliveryJobScreenState();
}

class _DeliveryJobScreenState extends State<DeliveryJobScreen> {
  GigStep _step = GigStep.navigating;
  int _currentDropIndex = 0;
  String _lastStatusString = 'navigating';
  bool _cancelPending = false;
  bool _cancelRequestedByHost = false;
  bool _paymentConfirmShown = false;
  bool _ratingShown = false;
  // The invoice drawer opened when the last stop was delivered. Finishing
  // the gig pops the top route, so it waits for this to close first —
  // otherwise rating the host would close the worker's invoice for them.
  Future<void>? _invoiceSheet;
  bool _cancelledHandled = false;

  // Multi-worker gigs write progress to workers/{uid} instead of the gig doc
  // directly — same convention as WorkingUI._targetRef.
  String? _slotWorkerId;

  // The gig as the worker may see it: the public ~1 km location/address
  // until the host approves their request, then the exact one from the
  // private record (core/services/gig_location_privacy.dart) — same
  // mechanism WorkingUI uses. `drops` is never blurred (see
  // GigLocationPrivacy._exactFields), so only pickup position/address
  // actually change once revealed.
  Map<String, dynamic>? _exactData;
  StreamSubscription? _exactSub;
  bool _publicApprox = false;
  String? _locRequestStatus;
  StreamSubscription? _locRequestSub;
  GigMarkerData get _gig =>
      _exactData == null ? widget.gig : widget.gig.withExact(_exactData!);
  bool get _approxOnly => _exactData == null && _publicApprox;

  StreamSubscription? _gigSub;
  StreamSubscription<Position>? _locationSub;
  LatLng? _workerLocation;

  GoogleMapController? _mapController;
  final Set<Marker> _markers = {};
  final Set<Polyline> _polylines = {};
  bool _routeLoaded = false;
  bool _useGoogleMaps = GmsAvailability.cachedIsAvailable;
  // Last worker position a live route was fetched from — re-fetch once
  // moved far enough, not on every single position tick.
  LatLng? _lastLiveRouteFetchFrom;
  // True until the worker touches the map. While true, each live-route
  // refresh re-fits the camera to the current leg; once they zoom or pan to
  // look around, it stops snapping back (re-center button brings it back).
  bool _followRoute = true;

  // Draggable bottom sheet (map underneath) — dragged down to _sheetMin
  // reveals the map full-screen; the floating arrow-up button then animates
  // it back to _sheetInitial. Same pattern as WorkingUI.
  final _sheetController = DraggableScrollableController();
  bool _sheetCollapsed = false;
  static const _sheetMin = 0.14;
  static const _sheetInitial = 0.55;

  List<DeliveryDrop> get _drops => _gig.drops;
  LatLng get _pickup => _gig.position;
  bool get _isLastStop => _currentDropIndex >= _drops.length - 1;
  // Where the live route (and the worker's "next task") currently points —
  // the pickup while navigating there, else whichever drop is next.
  LatLng get _currentTarget {
    if (_step == GigStep.working && _drops.isNotEmpty) {
      final i = _currentDropIndex.clamp(0, _drops.length - 1);
      return LatLng(_drops[i].location.latitude, _drops[i].location.longitude);
    }
    return _pickup;
  }

  // Same 40 m threshold WorkingUI uses for its pickup-arrival geofence
  // (_arrivedThresholdMeters/_nearAlertMeters) — close enough to actually be
  // at the stop, not just nearby. Distance to the current target, or null
  // while it can't be measured (no live fix yet, or the pickup is still only
  // the ~1 km approximate point — see _approxOnly).
  static const _actionProximityMeters = 40.0;
  double? get _distanceToTarget {
    final me = _workerLocation;
    if (me == null || _approxOnly) return null;
    final target = _currentTarget;
    return Geolocator.distanceBetween(
      me.latitude,
      me.longitude,
      target.latitude,
      target.longitude,
    );
  }

  // Disabled by default — only enabled once the worker's own position is
  // confirmed within range, not merely while we can't tell either way.
  bool get _nearCurrentTarget {
    final d = _distanceToTarget;
    return d != null && d <= _actionProximityMeters;
  }

  DocumentReference<Map<String, dynamic>> get _targetRef {
    final gigRef = FirebaseFirestore.instance
        .collection(widget.gigCollection)
        .doc(widget.gig.id);
    final slotId = _slotWorkerId;
    return slotId == null ? gigRef : gigRef.collection('workers').doc(slotId);
  }

  @override
  void initState() {
    super.initState();
    _sheetController.addListener(_onSheetSizeChanged);
    GmsAvailability.isAvailable.then((v) {
      if (mounted) setState(() => _useGoogleMaps = v);
    });
    _initLocationPrivacy();
    _resolveSlotRef().then((_) => _listenGig());
    _buildMarkers();
    _startLocation();
    DeliveryPhotoService.retryPending();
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
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  @override
  void dispose() {
    _sheetController.dispose();
    _gigSub?.cancel();
    _exactSub?.cancel();
    _locRequestSub?.cancel();
    _locationSub?.cancel();
    _mapController?.dispose();
    super.dispose();
  }

  // ── Location privacy: ~1 km pin/address until the host approves this
  //    worker's reveal request — see GigMarkerData.withExact above ─────────
  Future<void> _initLocationPrivacy() async {
    try {
      final snap = await FirebaseFirestore.instance
          .collection(widget.gigCollection)
          .doc(widget.gig.id)
          .get();
      if (mounted) {
        setState(() {
          _publicApprox =
              snap.data()?[GigLocationPrivacy.precisionField] == 'approx';
        });
      }
    } catch (_) {}
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      _locRequestSub =
          GigLocationPrivacy.requestStatus(
            widget.gigCollection,
            widget.gig.id,
            uid,
          ).listen((st) {
            if (mounted && st != _locRequestStatus) {
              setState(() => _locRequestStatus = st);
            }
          });
    }
    _exactSub =
        GigLocationPrivacy.exactStream(
          widget.gigCollection,
          widget.gig.id,
        ).listen((exact) {
          if (!mounted || (exact == null && _exactData == null)) return;
          setState(() => _exactData = exact);
          _buildMarkers();
          _refreshLiveRoute(force: true);
        });
  }

  Future<void> _resolveSlotRef() async {
    if (!widget.gig.isMultiWorker) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      final snap = await FirebaseFirestore.instance
          .collection(widget.gigCollection)
          .doc(widget.gig.id)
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
      final data = snap.data()!;
      final status = data['status'] as String? ?? 'navigating';
      final dropIndex = (data['currentDropIndex'] as num?)?.toInt() ?? 0;
      debugPrint(
        '[DeliveryJobScreen][DEBUG-INVOICE] targetRef=${_targetRef.path} '
        'isMultiWorker=${widget.gig.isMultiWorker} slotWorkerId=$_slotWorkerId '
        'workerSlots=${data['workerSlots']} assignedWorkerId=${data['assignedWorkerId']} '
        'workerId=${data['workerId']} status=$status',
      );

      if (status == 'cancelled' && !_cancelledHandled) {
        _cancelledHandled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) => widget.onCancel());
        return;
      }

      final isCancelPending = status == 'cancellation_requested';
      final frozenStatus = isCancelPending
          ? ((data['lastProgressStatus'] as String?) ?? 'working')
          : status;
      final newStep = gigStepFromStatus(frozenStatus);
      final clampedDropIndex = _drops.isEmpty
          ? 0
          : dropIndex.clamp(0, _drops.length - 1);

      if (!isCancelPending) _lastStatusString = status;

      if (newStep != _step ||
          clampedDropIndex != _currentDropIndex ||
          isCancelPending != _cancelPending) {
        setState(() {
          _step = newStep;
          _currentDropIndex = clampedDropIndex;
          _cancelPending = isCancelPending;
          _cancelRequestedByHost =
              isCancelPending && isHostRequestedCancellation(data);
        });
        _buildMarkers();
        // The leg just changed (new step, or moved on to the next drop) —
        // the live route is stale even if the worker hasn't moved.
        _refreshLiveRoute(force: true);
      }

      if (newStep == GigStep.payment && !_paymentConfirmShown) {
        _paymentConfirmShown = true;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _showWorkerPaymentConfirm(),
        );
      }

      if (newStep == GigStep.completed &&
          !_ratingShown &&
          !_paymentConfirmShown) {
        _ratingShown = true;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _showHostRatingAndComplete(),
        );
      }
    }, onError: (e) => debugPrint('[DeliveryJobScreen] gig stream error: $e'));
  }

  // ── Worker location — shown on the in-app map, and persisted to Firestore
  //    while travelling (navigating to pickup, or working a leg between
  //    stops) so the host's web tracking panel can show it live, same as
  //    WorkingUI's own location stream does ────────────────────────────────
  Future<void> _startLocation() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return;
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return;
      }
      _locationSub =
          Geolocator.getPositionStream(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              distanceFilter: 15,
            ),
          ).listen((pos) {
            if (!mounted) return;
            setState(
              () => _workerLocation = LatLng(pos.latitude, pos.longitude),
            );
            debugPrint(
              '[DeliveryJobScreen][DEBUG-PROXIMITY] step=$_step dropIndex=$_currentDropIndex '
              'distance=${_distanceToTarget?.toStringAsFixed(1)} near=$_nearCurrentTarget '
              'me=${pos.latitude},${pos.longitude} target=${_currentTarget.latitude},${_currentTarget.longitude}',
            );
            if (_step == GigStep.navigating || _step == GigStep.working) {
              _targetRef
                  .update({
                    'workerLocation': GeoPoint(pos.latitude, pos.longitude),
                  })
                  .catchError((_) {});
            }
            _refreshLiveRoute();
          });
    } catch (_) {}
  }

  // ── Map: pickup + numbered drop pins, faded once passed ──────────────────
  Future<void> _buildMarkers() async {
    final pickupIcon = await routePinIcon(RoutePin.pickup);
    final dropIcons = await Future.wait(
      List.generate(_drops.length, (i) => dropNumberPinIcon(i + 1)),
    );
    if (!mounted) return;
    final markers = <Marker>{
      Marker(
        markerId: const MarkerId('pickup'),
        position: _pickup,
        icon: pickupIcon,
        infoWindow: InfoWindow(title: 'Pick-up', snippet: _gig.address),
      ),
    };
    for (var i = 0; i < _drops.length; i++) {
      final d = _drops[i];
      final passed = _step == GigStep.working
          ? i < _currentDropIndex
          : _step.index > GigStep.working.index;
      markers.add(
        Marker(
          markerId: MarkerId('drop_$i'),
          position: LatLng(d.location.latitude, d.location.longitude),
          icon: dropIcons[i],
          alpha: passed ? 0.45 : 1,
          infoWindow: InfoWindow(title: 'Stop ${i + 1}', snippet: d.address),
        ),
      );
    }
    setState(() {
      _markers
        ..clear()
        ..addAll(markers);
    });
  }

  Future<List<LatLng>> _fetchLeg(LatLng from, LatLng to) async {
    try {
      final uri = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/'
        '${from.longitude},${from.latitude};${to.longitude},${to.latitude}'
        '?overview=full&geometries=polyline',
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return [from, to];
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final routes = data['routes'] as List?;
      if (routes == null || routes.isEmpty) return [from, to];
      final geometry =
          (routes[0] as Map<String, dynamic>)['geometry'] as String;
      return PolylinePoints()
          .decodePolyline(geometry)
          .map((p) => LatLng(p.latitude, p.longitude))
          .toList();
    } catch (_) {
      return [from, to];
    }
  }

  // ── Live route: a single leg at a time — worker's current position →
  //    whichever point is the "next task" right now (pickup while
  //    navigating, else the current drop), never the whole multi-stop plan
  //    at once. Re-fetched as the worker moves (throttled to >30 m, same as
  //    WorkingUI) or the moment the target itself changes (force: true,
  //    from _listenGig/_initLocationPrivacy). Shows nothing at all while the
  //    pickup is still only the ~1 km approximate point (_approxOnly) — a
  //    precise-looking route to an imprecise pin would be misleading; see
  //    the "ask the host" overlay in _map instead.
  Future<void> _refreshLiveRoute({bool force = false}) async {
    if (_approxOnly) return;
    final me = _workerLocation;
    if (me == null ||
        !(_step == GigStep.navigating || _step == GigStep.working)) {
      return;
    }
    final last = _lastLiveRouteFetchFrom;
    if (!force &&
        last != null &&
        Geolocator.distanceBetween(
              last.latitude,
              last.longitude,
              me.latitude,
              me.longitude,
            ) <=
            30) {
      return;
    }
    _lastLiveRouteFetchFrom = me;
    final target = _currentTarget;
    final points = await _fetchLeg(me, target);
    if (!mounted) return;
    setState(() {
      _routeLoaded = true;
      _polylines
        ..clear()
        ..add(
          Polyline(
            polylineId: const PolylineId('route'),
            points: points,
            color: const Color(0xFF2B6FB5),
            width: 4,
          ),
        );
    });
    // A new target (force) re-follows; otherwise respect the worker's view.
    if (force) _followRoute = true;
    if (_followRoute) _fitBounds([me, target]);
  }

  void _recenter() {
    setState(() => _followRoute = true);
    final me = _workerLocation;
    _fitBounds(me != null ? [me, _currentTarget] : [_currentTarget]);
  }

  void _fitBounds(List<LatLng> points) {
    final controller = _mapController;
    if (controller == null || points.isEmpty) return;
    if (points.length == 1) {
      controller.animateCamera(CameraUpdate.newLatLngZoom(points.first, 15));
      return;
    }
    var minLat = points.first.latitude, maxLat = points.first.latitude;
    var minLng = points.first.longitude, maxLng = points.first.longitude;
    for (final p in points) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }
    // Uniform padding only — same as WorkingUI's Google Maps path. The
    // asymmetric bottom inset that actually keeps fitted content out from
    // under the draggable sheet comes from GoogleMap.padding below, which
    // the native SDK already factors into this fit; it doesn't need (and
    // doubling up with a manual camera shift here would overcorrect it).
    controller.animateCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(minLat, minLng),
          northeast: LatLng(maxLat, maxLng),
        ),
        48,
      ),
    );
  }

  /// Turn-by-turn directions from where the worker is now to [dest], in the
  /// Google Maps app (the link opens the app when it's installed, otherwise
  /// the browser). Falls back to the in-app browser if nothing can open it.
  Future<void> _openNavigationTo(LatLng dest) async {
    final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1'
      '&destination=${dest.latitude},${dest.longitude}'
      '&travelmode=driving'
      '&dir_action=navigate',
    );
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!opened) {
      try {
        opened = await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
      } catch (_) {}
    }
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Couldn\'t open Google Maps.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  // ── Stop progress actions ─────────────────────────────────────────────────
  // Each one photographs the item first — of it at the pick-up before
  // leaving, and again at whichever stop is being marked delivered, in
  // whatever order the worker actually visits them — and only advances once
  // that photo is taken (backing out of the camera leaves progress
  // unchanged). See _takeDeliveryPhoto/_uploadDeliveryPhoto below.
  bool _photoBusy = false;

  Future<void> _startDelivery() async {
    if (_photoBusy) return;
    setState(() => _photoBusy = true);
    final photo = await _takeDeliveryPhoto(DeliveryPhotoKind.pickup);
    if (!mounted) return;
    setState(() => _photoBusy = false);
    if (deliveryPhotosRequired && photo == null) return;
    await _targetRef.update({
      'status': 'working',
      'workStartedAt': FieldValue.serverTimestamp(),
      'currentDropIndex': 0,
      if (photo != null)
        ...DeliveryPhotoService.takenFields(DeliveryPhotoKind.pickup),
    });
    if (photo != null) _uploadDeliveryPhoto(photo, DeliveryPhotoKind.pickup);
  }

  Future<void> _markCurrentStopDelivered() async {
    if (_photoBusy) return;
    final kind = DeliveryPhotoKind.stop(_currentDropIndex);
    setState(() => _photoBusy = true);
    final photo = await _takeDeliveryPhoto(kind);
    if (!mounted) return;
    setState(() => _photoBusy = false);
    if (deliveryPhotosRequired && photo == null) return;
    final photoFields = photo == null
        ? null
        : DeliveryPhotoService.takenFields(kind);
    if (_isLastStop) {
      await _targetRef.update({
        'status': 'task_complete',
        'workCompletedAt': FieldValue.serverTimestamp(),
        ...?photoFields,
      });
      if (photo != null) _uploadDeliveryPhoto(photo, kind);
      if (mounted) _openInvoice();
    } else {
      await _targetRef.update({
        'currentDropIndex': _currentDropIndex + 1,
        ...?photoFields,
      });
      if (photo != null) _uploadDeliveryPhoto(photo, kind);
    }
  }

  // ── Delivery proof photos — one at the pick-up, one per stop ──────────────
  Future<File?> _takeDeliveryPhoto(DeliveryPhotoKind kind) async {
    if (!deliveryPhotosRequired) return null;
    return showDeliveryPhotoStep(context, kind: kind);
  }

  /// Fire-and-forget: progress already moved on, the photo follows.
  void _uploadDeliveryPhoto(File photo, DeliveryPhotoKind kind) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    DeliveryPhotoService.upload(
      file: photo,
      progressRef: _targetRef,
      collection: widget.gigCollection,
      gigId: widget.gig.id,
      workerUid: uid,
      kind: kind,
    );
  }

  void _openInvoice() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final sheet = showInvoiceSheet(
      context,
      invoiceId: InvoiceService.idFor(widget.gigCollection, widget.gig.id, uid),
      viewerIsWorker: true,
    );
    _invoiceSheet = sheet;
    sheet.whenComplete(() {
      if (identical(_invoiceSheet, sheet)) _invoiceSheet = null;
    });
  }

  // ── Payment / rating / completion tail — same reusable chain WorkingUI
  //    uses, nothing delivery-specific about any of it ──────────────────────
  void _showWorkerPaymentConfirm() {
    if (!mounted) return;
    WorkerPaymentConfirmSheet.show(
      context: context,
      gigId: widget.gig.id,
      gigCollection: widget.gigCollection,
      budget: widget.gig.budget,
      currencyCode: widget.gig.currencyCode,
      hostName: widget.gig.hostName,
      slotWorkerId: _slotWorkerId,
      onConfirmed: _onPaymentConfirmed,
    );
  }

  void _onPaymentConfirmed(double paidAmount) {
    if (!mounted || _ratingShown) return;
    _ratingShown = true;
    if (Navigator.of(context).canPop()) Navigator.of(context).pop();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _showThankYouThenRating(paidAmount),
    );
  }

  Future<void> _showThankYouThenRating(double paidAmount) async {
    if (mounted) {
      try {
        await GigCompletionCelebration.show(
          context: context,
          title: 'Thank You!',
          subtitle:
              'You have received ${CurrencyFormatter.format(paidAmount, widget.gig.currencyCode)} — great job getting this delivery done!',
          icon: Icons.celebration_rounded,
        );
      } catch (_) {}
    }
    if (!mounted) return;
    await _showHostRatingAndComplete();
  }

  Future<void> _showHostRatingAndComplete() async {
    final hostId = widget.gig.hostId;
    if (hostId.isNotEmpty && mounted) {
      await RatingDialog.show(
        context: context,
        rateeId: hostId,
        rateeName: widget.gig.hostName,
        rateeRole: RateeRole.host,
        gigId: widget.gig.id,
        gigCollection: widget.gigCollection,
        gigTitle: widget.gig.title,
        slotWorkerId: _slotWorkerId,
      );
    }
    // Leave the invoice open until the worker closes it themselves.
    final invoice = _invoiceSheet;
    if (invoice != null) await invoice;
    widget.onComplete();
  }

  // ── Cancel ─────────────────────────────────────────────────────────────
  Future<void> _requestCancellation() async {
    final controller = TextEditingController();
    final submitted =
        await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Cancel this delivery?'),
            content: TextField(
              controller: controller,
              autofocus: true,
              maxLines: 3,
              decoration: const InputDecoration(
                hintText: 'Reason for cancelling',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Never mind'),
              ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('Submit'),
              ),
            ],
          ),
        ) ??
        false;
    if (!submitted || !mounted) return;
    final reason = controller.text.trim();
    controller.dispose();
    if (reason.isEmpty) return;
    try {
      await _targetRef.update({
        'cancellation_reason': FieldValue.arrayUnion([
          {
            'reason': reason,
            'approved': null,
            'requestedBy': kCancelRequesterWorker,
          },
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
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => widget.onCancellationRequested?.call(),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to submit cancellation request: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  // ── UI ─────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = activeGigCardBg(isDark);
    final cardBorder = activeGigCardBorder(isDark);
    final textPrimary = activeGigTextPrimary(isDark);
    final textSecondary = activeGigTextSecondary(isDark);
    final topInset = MediaQuery.of(context).padding.top;

    return Scaffold(
      backgroundColor: activeGigScreenBg(isDark),
      body: Stack(
        children: [
          // ── Full-screen map, always underneath — same drag-down-to-
          // reveal layout as WorkingUI, instead of a fixed-height strip
          // that could never show more than a sliver of the route.
          Positioned.fill(
            child: _map(
              isDark,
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

          // ── Re-center: shown once the worker has moved the map ─────────
          if (!_followRoute && _useGoogleMaps)
            Positioned(
              top: topInset + 10,
              right: 12,
              child: Semantics(
                label: 'Re-center map on route',
                child: MapRoundButton(
                  icon: Icons.my_location_rounded,
                  onTap: _recenter,
                ),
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
                    // rather than relying solely on the sheet's own
                    // scroll-position-driven drag, since that coordination
                    // can get out-competed by the native map view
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
                            Text(
                              widget.gig.title,
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                color: textPrimary,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 12),
                            _statusBanner(textPrimary, textSecondary),
                            const SizedBox(height: 16),
                            _stopsCard(
                              cardBg,
                              cardBorder,
                              textPrimary,
                              textSecondary,
                            ),
                            const SizedBox(height: 16),
                            _actionButton(textSecondary),
                            const SizedBox(height: 16),
                            _hostCard(cardBg, cardBorder, textPrimary),
                            if (_step != GigStep.completed) ...[
                              const SizedBox(height: 16),
                              Center(
                                child: TextButton(
                                  onPressed: _cancelPending
                                      ? null
                                      : _requestCancellation,
                                  child: Text(
                                    _cancelPending
                                        ? (_cancelRequestedByHost
                                              ? 'Host requested cancellation — pending review'
                                              : 'Cancellation pending review')
                                        : 'Cancel this delivery',
                                  ),
                                ),
                              ),
                            ],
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

  Widget _map(bool isDark, {required double bottomPadding}) {
    if (!_useGoogleMaps) {
      return Container(
        color: activeGigCardBg(isDark),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(16),
        child: Text(
          "Map isn't available on this device — use the stop list below to navigate each leg.",
          textAlign: TextAlign.center,
          style: TextStyle(color: activeGigTextSecondary(isDark)),
        ),
      );
    }
    return Stack(
      children: [
        Listener(
          // Any touch on the map = the worker is looking around: stop
          // auto-fitting until they tap re-center.
          onPointerDown: (_) {
            if (_followRoute) setState(() => _followRoute = false);
          },
          child: GoogleMap(
            initialCameraPosition: CameraPosition(target: _pickup, zoom: 13),
            onMapCreated: (c) {
              _mapController = c;
              // A live route (_routeLoaded) fits tightly to the current leg;
              // until one loads — including while _approxOnly blocks it
              // entirely — fit every stop instead, so the first frame is
              // still centered above the sheet rather than sitting at the
              // raw initialCameraPosition.
              _fitBounds(
                _routeLoaded
                    ? [_workerLocation ?? _pickup, _currentTarget]
                    : [
                        _pickup,
                        for (final d in _drops)
                          LatLng(d.location.latitude, d.location.longitude),
                      ],
              );
            },
            markers: _markers,
            polylines: _polylines,
            myLocationEnabled: _workerLocation != null,
            myLocationButtonEnabled: false,
            zoomControlsEnabled: false,
            padding: EdgeInsets.only(bottom: bottomPadding),
            style: isDark ? kDarkMapStyle : null,
          ),
        ),
        if (!_routeLoaded && !_approxOnly)
          const Positioned(
            top: 8,
            right: 8,
            child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        // Pickup is still only the ~1 km approximate point — a route/pin
        // wouldn't mean anything yet, so block the map with the same "ask
        // the host" action WorkingUI shows inline, instead of drawing one.
        if (_approxOnly && _step != GigStep.completed)
          // Inset by bottomPadding so this centers in the strip actually
          // visible above the draggable sheet, not the full map area (whose
          // center sits behind the sheet once it's past roughly half-open).
          Positioned(
            left: 0,
            top: 0,
            right: 0,
            bottom: bottomPadding,
            child: Container(
              color: Colors.black.withValues(alpha: 0.55),
              alignment: Alignment.center,
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: WorkerExactLocationCard(
                  collection: widget.gigCollection,
                  gigId: widget.gig.id,
                  hostId: widget.gig.hostId,
                  gigTitle: widget.gig.title,
                  workerName:
                      context.read<CurrentUserProvider>().currentName ?? '',
                  workerId: FirebaseAuth.instance.currentUser?.uid ?? '',
                  isDark: isDark,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _statusBanner(Color primary, Color secondary) {
    final label = kStepLabelsDelivery[_step.index];
    final sub = (_step == GigStep.working && _drops.isNotEmpty)
        ? 'Stop ${_currentDropIndex + 1} of ${_drops.length}'
        : null;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: kWorkerAccent.solid.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(kActiveGigCardRadius),
      ),
      child: Row(
        children: [
          Icon(Icons.local_shipping_rounded, color: kWorkerAccent.solid),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(fontWeight: FontWeight.w700, color: primary),
                ),
                if (sub != null)
                  Text(sub, style: TextStyle(color: secondary, fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _stopsCard(
    Color cardBg,
    Color border,
    Color primary,
    Color secondary,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        border: Border.all(color: border),
        borderRadius: BorderRadius.circular(kActiveGigCardRadius),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _stopRow(
            icon: Icons.inventory_2_rounded,
            iconColor: RoutePin.pickup.color,
            label: 'Pick-up',
            address: _gig.address,
            done: _step.index > GigStep.navigating.index,
            current: _step == GigStep.navigating,
            primary: primary,
            secondary: secondary,
            onNavigate: () => _openNavigationTo(_pickup),
          ),
          for (var i = 0; i < _drops.length; i++) ...[
            Divider(height: 20, color: border),
            _stopRow(
              icon: Icons.flag_rounded,
              iconColor: RoutePin.dropoff.color,
              label: 'Stop ${i + 1}',
              address: _drops[i].address,
              note: _drops[i].note,
              done: _step == GigStep.working
                  ? i < _currentDropIndex
                  : _step.index > GigStep.working.index,
              current: _step == GigStep.working && i == _currentDropIndex,
              primary: primary,
              secondary: secondary,
              onNavigate: () => _openNavigationTo(
                LatLng(
                  _drops[i].location.latitude,
                  _drops[i].location.longitude,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _stopRow({
    required IconData icon,
    required Color iconColor,
    required String label,
    required String address,
    String? note,
    required bool done,
    required bool current,
    required Color primary,
    required Color secondary,
    required VoidCallback onNavigate,
  }) {
    return Semantics(
      container: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: done || current
                    ? iconColor
                    : iconColor.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Icon(
                done ? Icons.check_rounded : icon,
                size: 16,
                color: done || current ? Colors.white : iconColor,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontWeight: current ? FontWeight.w700 : FontWeight.w600,
                      color: primary,
                    ),
                  ),
                  Text(
                    address,
                    style: TextStyle(color: secondary, fontSize: 12),
                  ),
                  if (note != null && note.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: 'Note: ',
                              style: TextStyle(
                                color: primary,
                                fontWeight: FontWeight.w700,
                                fontStyle: FontStyle.normal,
                              ),
                            ),
                            TextSpan(text: note),
                          ],
                        ),
                        style: TextStyle(
                          color: secondary,
                          fontSize: 12,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            // Stops already done don't need directions any more.
            if (!done) ...[
              const SizedBox(width: 8),
              _navigateButton(
                current: current,
                label: label,
                onPressed: onNavigate,
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// "Navigate" pill on a stop: solid for the stop the worker is heading to
  /// now, outlined for the ones after it.
  Widget _navigateButton({
    required bool current,
    required String label,
    required VoidCallback onPressed,
  }) {
    final accent = kWorkerAccent.solid;
    final style = current
        ? FilledButton.styleFrom(
            backgroundColor: accent,
            foregroundColor: Colors.white,
          )
        : OutlinedButton.styleFrom(
            foregroundColor: accent,
            side: BorderSide(color: accent.withValues(alpha: 0.6)),
          );
    final shaped = style.copyWith(
      minimumSize: const WidgetStatePropertyAll(Size(0, 34)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 12),
      ),
      tapTargetSize: MaterialTapTargetSize.padded,
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(17)),
      ),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
      ),
    );
    const icon = Icon(Icons.navigation_rounded, size: 15);
    const text = Text('Navigate');
    return Semantics(
      label: 'Navigate to $label in Google Maps',
      button: true,
      excludeSemantics: true,
      child: current
          ? FilledButton.icon(
              onPressed: onPressed,
              style: shaped,
              icon: icon,
              label: text,
            )
          : OutlinedButton.icon(
              onPressed: onPressed,
              style: shaped,
              icon: icon,
              label: text,
            ),
    );
  }

  // Disabled until the worker is actually within range of whichever stop the
  // button would act on — see _nearCurrentTarget — so progress can't be
  // marked from across town. The hint beneath shows how far is left.
  Widget _proximityGatedButton({
    required String label,
    required VoidCallback onPressed,
    required Color hintColor,
  }) {
    final near = _nearCurrentTarget;
    final enabled = !_photoBusy && near;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Enabled and disabled must read differently at a glance: solid
        // accent + white text + arrow vs grey + dimmed text + lock.
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: kWorkerAccent.solid,
            foregroundColor: Colors.white,
            disabledBackgroundColor: onSurface.withValues(alpha: 0.10),
            disabledForegroundColor: onSurface.withValues(alpha: 0.45),
            padding: const EdgeInsets.symmetric(vertical: 14),
            textStyle: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          onPressed: enabled ? onPressed : null,
          child: _photoBusy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      enabled
                          ? Icons.arrow_forward_rounded
                          : Icons.lock_outline_rounded,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Text(label),
                  ],
                ),
        ),
        if (!near) ...[
          const SizedBox(height: 6),
          Text(
            _proximityHint(),
            textAlign: TextAlign.center,
            style: TextStyle(color: hintColor, fontSize: 12),
          ),
        ],
      ],
    );
  }

  String _proximityHint() {
    final d = _distanceToTarget;
    if (d == null) return "Get closer to confirm you're there to continue.";
    final meters = d.round();
    final label = meters < 1000
        ? '$meters m'
        : '${(meters / 1000).toStringAsFixed(1)} km';
    return 'Get within ${_actionProximityMeters.round()} m to continue — $label away.';
  }

  Widget _actionButton(Color hintColor) {
    if (_cancelPending) return const SizedBox.shrink();
    switch (_step) {
      case GigStep.navigating:
        return _proximityGatedButton(
          label: 'Start delivery',
          onPressed: _startDelivery,
          hintColor: hintColor,
        );
      case GigStep.working:
        final label = _isLastStop
            ? 'Mark final stop delivered'
            : 'Mark stop ${_currentDropIndex + 1} delivered';
        return _proximityGatedButton(
          label: label,
          onPressed: _markCurrentStopDelivered,
          hintColor: hintColor,
        );
      case GigStep.taskComplete:
        return const Center(
          child: Text('Waiting for payment to be processed…'),
        );
      case GigStep.payment:
        return const Center(child: Text('Processing payment…'));
      case GigStep.arrived:
      case GigStep.completed:
        return const SizedBox.shrink();
    }
  }

  Widget _hostCard(Color cardBg, Color border, Color primary) {
    final gig = widget.gig;
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        border: Border.all(color: border),
        borderRadius: BorderRadius.circular(kActiveGigCardRadius),
      ),
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: kWorkerAccent.solid.withValues(alpha: 0.15),
            child: Text(
              gig.hostName.isNotEmpty ? gig.hostName[0].toUpperCase() : '?',
              style: TextStyle(
                color: kWorkerAccent.solid,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              gig.hostName,
              style: TextStyle(fontWeight: FontWeight.w600, color: primary),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          CallUserAction(
            targetUserId: gig.hostId,
            targetUserName: gig.hostName,
            callType: CallType.voice,
            iconColor: kWorkerAccent.solid,
            gigId: gig.id,
            viewerIsWorker: true,
          ),
          CallUserAction(
            targetUserId: gig.hostId,
            targetUserName: gig.hostName,
            callType: CallType.video,
            iconColor: kWorkerAccent.solid,
            gigId: gig.id,
            viewerIsWorker: true,
          ),
          GigChatAction(
            gigId: gig.id,
            targetUserId: gig.hostId,
            targetUserName: gig.hostName,
            iconColor: kWorkerAccent.solid,
            viewerIsWorker: true,
          ),
        ],
      ),
    );
  }
}
