import '../../../core/widgets/keep_alive.dart';
import '../../../core/utils/location_fallback.dart';
import '../../../core/widgets/unverified_limit_progress.dart';
import 'dart:async';
import 'package:giggre_app/core/services/unverified_limit.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../../core/widgets/skeleton.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../core/models/rating_summary.dart';
import '../../../core/services/rating_service.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import 'package:provider/provider.dart';
import '../../../core/widgets/entrance_animation.dart';
import '../../../core/widgets/dashboard_header_bar.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/services/earnings_service.dart';
import '../../../core/utils/cancellation_request.dart';
import '../../../core/utils/worker_active_gig.dart';
import '../../../core/utils/gig_route.dart';
import '../../../core/utils/delivery_stops.dart';
import '../../gig_host/services/quick_gig_matching_service.dart';
import '../../tutorial/controller/tutorial_controller.dart';
import '../../tutorial/flows/gig_worker_home_flow.dart';
import 'widgets/dashboard_summary_card.dart';
import 'widgets/dispatch_offer_card.dart';
import 'widgets/gig_map_section.dart';
import 'widgets/worker_header.dart';
import 'widgets/worker_notifications_sheet.dart';
import 'widgets/working_ui.dart';
import 'widgets/delivery_job_screen.dart';
import 'widgets/offered_gig_offer_card.dart';
import 'widgets/gig_assigned_popup.dart'; // exports GigAssignedDialog
import 'widgets/pending_cancellation_card.dart';
import '../../../widgets/active_gig_bar.dart';
import '../../../widgets/content_carousel.dart';
import '../../../core/services/gig_location_privacy.dart';
import '../../gig_shared/pet_care.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  Main screen
// ─────────────────────────────────────────────────────────────────────────────
class GigWorkerScreen extends StatefulWidget {
  // When true, an already-in-progress gig is restored straight into WorkingUI
  // on entry (used by ActiveGigBar's "View" button). Defaults to false so
  // normal entry (e.g. Home's "Continue as Gig Worker") always lands on the
  // regular dashboard — the bar is the only entry point into the restore.
  final bool restoreActiveGigOnEntry;

  // True when hosted as the Home tab root inside WorkerShell — suppresses the
  // header's back arrow since there's no dashboard-level route to pop to.
  final bool isTabRoot;
  final VoidCallback? onSwitchToHost;
  // Header house button → the Home screen.
  final VoidCallback? onGoHome;

  // Bumped by WorkerShell each time this tab is switched to, so its entrance
  // animations can replay instead of only ever playing once.
  final int animationGeneration;
  // False while another tab of the worker shell is showing (the dashboard
  // stays mounted underneath): the carousel's videos stop.
  final bool isTabActive;
  // False while ModeShell shows Host mode (this stays mounted, hidden): the
  // worker goes offline and pop-ups wait until Worker mode is shown again.
  final bool modeActive;

  const GigWorkerScreen({
    super.key,
    this.restoreActiveGigOnEntry = false,
    this.isTabRoot = false,
    this.onSwitchToHost,
    this.onGoHome,
    this.animationGeneration = 0,
    this.isTabActive = true,
    this.modeActive = true,
  });

  @override
  State<GigWorkerScreen> createState() => _GigWorkerScreenState();
}

class _GigWorkerScreenState extends State<GigWorkerScreen>
    with WidgetsBindingObserver {
  bool _loading = true;
  // Only true when entered via ActiveGigBar's "View" — keeps the loading
  // spinner up (instead of flashing the dashboard) until _checkForActiveGig's
  // async lookup resolves and WorkingUI is ready to show.
  bool _awaitingActiveGigRestore = false;
  String _isVerified = '';

  // Profile data
  String _userId = '';
  String _name = '';
  String _email = '';
  String _phone = '';
  List<String> _skills = [];
  Set<String> _bookmarkedGigIds = {};
  RatingSummary _rating = RatingSummary.empty;
  String _memberSince = '';

  // Toggles
  bool _availableForGigs = false;
  bool _autoAccept = false;
  bool _seekingQuickGigs = false;

  // Earnings grouped by currency code
  Map<String, double> _earningsByCode = {};
  Map<String, double> _weeklyByCode = {};

  // Active gigs (when working)
  GigMarkerData? _activeQuickGig;
  GigMarkerData? _activeOpenGig;
  GigMarkerData? _activeOfferedGig;

  // Bottom-docked bar shown on the dashboard when a gig is in progress but
  // not yet restored into WorkingUI (see GigWorkerScreen.restoreActiveGigOnEntry).
  Stream<ActiveGigInfo?>? _activeGigBarStream;

  // ActiveGigBar hides as soon as a cancellation is requested (it no longer
  // treats 'cancellation_requested' as active), so this drives the small
  // PendingCancellationCard that's the worker's only feedback for that state.
  // Carries who asked, since the host can request one too.
  Stream<PendingCancellation?>? _pendingCancellationStream;

  // Incoming dispatch offer (quick gig)
  GigMarkerData? _dispatchedGig;

  // Incoming offered gig (direct personal offer from host)
  GigMarkerData? _pendingOfferedGig;
  String _pendingOfferedGigDesc = '';
  String _pendingOfferedGigSkill = '';

  StreamSubscription? _dispatchSub;
  StreamSubscription? _offeredGigSub;
  StreamSubscription? _openGigAssignSub;
  // Multi-worker gigs: this worker's own assignment lives on a
  // `workers/{uid}` subcollection doc (not the gig doc's `workerId`/`status`
  // fields), so _openGigAssignSub's query never fires for them — this is the
  // subcollection equivalent, across all three gig collections at once via a
  // collection-group query.
  StreamSubscription? _multiWorkerAssignSub;
  // Multi-worker Quick Gig equivalent of _startDispatchSub — a candidate
  // being reviewed for a slot has their own `workers/{uid}` doc at
  // status:'in_progress' rather than the gig doc's `assignedWorkerId`/status.
  StreamSubscription? _multiWorkerDispatchSub;
  // Multi-worker Offered Gig equivalent of _startOfferedGigSub — each named
  // worker's pending offer lives on their own `workers/{uid}` doc at
  // status:'offered' rather than the gig doc's `workerId`/status.
  StreamSubscription? _multiWorkerOfferedGigSub;
  StreamSubscription? _bookmarksSub;
  StreamSubscription? _profileSub;

  // Decline suspension
  DateTime? _suspendedUntil;
  Timer? _suspensionTimer;

  // True while WorkingUI is pushed as a route so the body doesn't render a duplicate.
  bool _workingUIRouteActive = false;

  // Dashboard scroll + the "back to top" button, shown once the worker has
  // scrolled about a screen down (e.g. deep into the infinite gig list).
  final _scrollController = ScrollController();
  final _showScrollToTop = ValueNotifier<bool>(false);
  // Page scrolled at all → the pinned title bar turns solid.
  final _headerSolid = ValueNotifier<bool>(false);
  static const double _kScrollToTopThreshold = 800;

  void _onDashboardScroll() {
    if (!_scrollController.hasClients) return;
    final show = _scrollController.offset > _kScrollToTopThreshold;
    if (show != _showScrollToTop.value) _showScrollToTop.value = show;
    final solid = _scrollController.offset > 6;
    if (solid != _headerSolid.value) _headerSolid.value = solid;
  }

  void _scrollToTop() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 500),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void initState() {
    super.initState();
    _awaitingActiveGigRestore = widget.restoreActiveGigOnEntry;
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_onDashboardScroll);
    _listenToProfile();
    if (widget.modeActive) _setOnlineStatus(true);
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      _activeGigBarStream = watchActiveWorkerGig(uid);
      _pendingCancellationStream = watchPendingCancellation(uid);
      _listenToBookmarks(uid);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.modeActive) {
        context.read<TutorialController>().startIfNeeded(gigWorkerHomeFlow);
      }
    });
  }

  // Pop-ups raised while Host mode is showing, run when Worker mode returns.
  // Keyed so a repeat (e.g. the same suspension) only shows once.
  final Map<String, VoidCallback> _whenShown = {};

  void _runWhenShown(String key, VoidCallback fn) {
    if (widget.modeActive) {
      fn();
    } else {
      _whenShown[key] = fn;
    }
  }

  @override
  void didUpdateWidget(GigWorkerScreen old) {
    super.didUpdateWidget(old);
    if (old.modeActive == widget.modeActive) return;
    _setOnlineStatus(widget.modeActive);
    if (!widget.modeActive) return;
    final pending = List<VoidCallback>.of(_whenShown.values);
    _whenShown.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final fn in pending) {
        fn();
      }
      context.read<TutorialController>().startIfNeeded(gigWorkerHomeFlow);
    });
  }

  @override
  void dispose() {
    _profileSub?.cancel();
    _dispatchSub?.cancel();
    _offeredGigSub?.cancel();
    _openGigAssignSub?.cancel();
    _multiWorkerAssignSub?.cancel();
    _multiWorkerDispatchSub?.cancel();
    _multiWorkerOfferedGigSub?.cancel();
    _bookmarksSub?.cancel();
    _suspensionTimer?.cancel();
    _scrollController.dispose();
    _showScrollToTop.dispose();
    _headerSolid.dispose();
    _setOnlineStatus(false);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (widget.modeActive) _setOnlineStatus(true);
      // Restore WorkingUI if worker has an ongoing gig they came back to
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid != null && widget.restoreActiveGigOnEntry)
        _checkForActiveGig(uid);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _setOnlineStatus(false);
    }
  }

  Future<void> _setOnlineStatus(bool online) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      await FirebaseFirestore.instance.collection('users').doc(uid).update({
        'isOnline': online,
      });
    } catch (_) {}
  }

  void _listenToBookmarks(String uid) {
    _bookmarksSub?.cancel();
    _bookmarksSub = FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('savedGigs')
        .snapshots()
        .listen((snapshot) {
          final ids = snapshot.docs.map((doc) => doc.id).toSet();
          if (mounted) setState(() => _bookmarkedGigIds = ids);
        });
  }

  Future<void> _toggleSavedGig(String gigId, String gigType) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final ref = FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('savedGigs')
        .doc(gigId);
    final wasSaved = _bookmarkedGigIds.contains(gigId);
    // Flip locally before the write resolves — _listenToBookmarks' snapshot
    // round-trip would otherwise leave the icon unchanged for a beat after
    // every tap. Reverted below if the write actually fails.
    setState(() {
      _bookmarkedGigIds = Set.of(_bookmarkedGigIds);
      if (wasSaved) {
        _bookmarkedGigIds.remove(gigId);
      } else {
        _bookmarkedGigIds.add(gigId);
      }
    });
    try {
      if (wasSaved) {
        await ref.delete();
      } else {
        await ref.set({
          'gigType': gigType,
          'savedAt': FieldValue.serverTimestamp(),
        });
      }
    } catch (e) {
      debugPrint('[GigWorkerScreen] toggle saved gig error: $e');
      if (mounted) {
        setState(() {
          _bookmarkedGigIds = Set.of(_bookmarkedGigIds);
          if (wasSaved) {
            _bookmarkedGigIds.add(gigId);
          } else {
            _bookmarkedGigIds.remove(gigId);
          }
        });
      }
    }
  }

  void _listenToProfile() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    _profileSub?.cancel();
    _profileSub = FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .snapshots()
        .listen((doc) {
          final data = doc.data() ?? {};

          final createdAt = data['createdAt'];
          String memberSince = '';
          if (createdAt is Timestamp) {
            final d = createdAt.toDate();
            memberSince = '${_monthName(d.month)} ${d.year}';
          }

          final suspendedUntilTs = data['suspended_until'] as Timestamp?;
          DateTime? suspendedUntil;
          if (suspendedUntilTs != null) {
            final dt = suspendedUntilTs.toDate();
            if (dt.isAfter(DateTime.now())) suspendedUntil = dt;
          }

          if (!mounted) return;

          final isFirstLoad = _loading;
          final wasNotSuspended = _suspendedUntil == null;

          setState(() {
            _userId = data['userId'] as String? ?? '';
            _name = data['name'] as String? ?? '';
            _email = data['email'] as String? ?? '';
            _phone = data['phone'] as String? ?? '';
            final skillsXP = data['skillsXP'] as Map<String, dynamic>? ?? {};
            _skills = skillsXP.keys.toList();
            _rating = RatingSummary.fromUserData(data, RateeRole.worker);
            _availableForGigs = data['availableForGigs'] as bool? ?? false;
            _autoAccept = data['autoAccept'] as bool? ?? false;
            _seekingQuickGigs = data['seekingQuickGigs'] as bool? ?? false;
            _memberSince = memberSince;
            _suspendedUntil = suspendedUntil;
            _loading = false;
            _isVerified = data['isVerified'] as String? ?? '';

            // Earnings — read directly from the aggregated field on the user doc.
            final earningsData =
                (data['earnings'] as Map<String, dynamic>?) ?? {};
            final storedWeek = earningsData['currentWeek'] as String? ?? '';
            final currentWeek = EarningsService.currentWeekLabel();
            final rawTotal =
                (earningsData['total'] as Map<String, dynamic>?) ?? {};
            final rawWeekly = storedWeek == currentWeek
                ? (earningsData['weekly'] as Map<String, dynamic>?) ?? {}
                : <String, dynamic>{};
            _earningsByCode = rawTotal.map(
              (k, v) => MapEntry(k, (v as num?)?.toDouble() ?? 0),
            );
            _weeklyByCode = rawWeekly.map(
              (k, v) => MapEntry(k, (v as num?)?.toDouble() ?? 0),
            );
          });

          if (isFirstLoad) {
            _saveLocationToFirestore();
            _startDispatchSub(uid);
            _startOfferedGigSub(uid);
            _startOpenGigAssignSub(uid);
            _startMultiWorkerAssignSub(uid);
            _startMultiWorkerDispatchSub(uid);
            _startMultiWorkerOfferedGigSub(uid);
            if (widget.restoreActiveGigOnEntry) _checkForActiveGig(uid);
          }

          if (suspendedUntil != null) {
            _startSuspensionTimer();
            if (wasNotSuspended) {
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => _showSuspensionDialog(),
              );
            }
          }
        }, onError: (e) => debugPrint('[GigWorker] profile stream error: $e'));
  }

  /// On app resume/init, restore WorkingUI if worker has an ongoing gig.
  Future<void> _checkForActiveGig(String uid) async {
    if (_activeQuickGig != null ||
        _activeOpenGig != null ||
        _activeOfferedGig != null)
      return;
    const activeStatuses = [
      'navigating',
      'arrived',
      'working',
      'task_complete',
      'payment',
      'cancellation_requested',
    ];
    try {
      // Check quick gigs first
      final quickSnap = await FirebaseFirestore.instance
          .collection('quick_gigs')
          .where('workerId', isEqualTo: uid)
          .where('status', whereIn: activeStatuses)
          .limit(1)
          .get();
      if (quickSnap.docs.isNotEmpty) {
        final doc = quickSnap.docs.first;
        final data = doc.data();
        final geo = data['location'] as GeoPoint?;
        if (geo != null && mounted) {
          setState(
            () => _activeQuickGig = GigMarkerData(
              id: doc.id,
              title: data['title'] as String? ?? 'Quick Gig',
              gigType: 'quick',
              budget: (data['budget'] as num?)?.toDouble() ?? 0,
              currencyCode: data['currencyCode'] as String? ?? 'USD',
              payType: data['payType'] as String? ?? 'flat',
              hourlyRate: (data['hourlyRate'] as num?)?.toDouble(),
              workDurationHours: (data['workDurationHours'] as num?)
                  ?.toDouble(),
              description: (data['description'] as String?) ?? '',
              images: (data['images'] as List?)?.whereType<String>().toList() ?? const [],
              status: data['status'] as String? ?? 'navigating',
              hostName: data['hostName'] as String? ?? '',
              address: data['address'] as String? ?? '',
              position: LatLng(geo.latitude, geo.longitude),
              dropoffPosition: dropoffLatLngOf(data),
              dropoffAddress: GigDropoff.fromData(data)?.address ?? '',
              petInfo: PetInfo.fromData(data),
              routeDistanceKm: GigDropoff.fromData(data)?.distanceKm,
              dropoffPlace: GigDropoff.fromData(data)?.place ?? const {},
              drops: parseDrops(data),
              assignedWorkerId: uid,
              hostId: data['hostId'] as String? ?? '',
              workerSlots: (data['workerSlots'] as num?)?.toInt() ?? 1,
              filledSlotCount: (data['filledSlotCount'] as num?)?.toInt() ?? 0,
            ),
          );
        }
        return;
      }
      // Check open gigs
      final openSnap = await FirebaseFirestore.instance
          .collection('open_gigs')
          .where('workerId', isEqualTo: uid)
          .where('status', whereIn: activeStatuses)
          .limit(1)
          .get();
      if (openSnap.docs.isNotEmpty) {
        final doc = openSnap.docs.first;
        final data = doc.data();
        debugPrint('Open Data $data');
        final geo = data['location'] as GeoPoint?;
        if (geo != null && mounted) {
          setState(
            () => _activeOpenGig = GigMarkerData(
              id: doc.id,
              title: data['title'] as String? ?? 'Open Gig',
              gigType: 'open',
              budget: (data['budget'] as num?)?.toDouble() ?? 0,
              currencyCode: data['currencyCode'] as String? ?? 'USD',
              payType: data['payType'] as String? ?? 'flat',
              hourlyRate: (data['hourlyRate'] as num?)?.toDouble(),
              workDurationHours: (data['workDurationHours'] as num?)
                  ?.toDouble(),
              description: (data['description'] as String?) ?? '',
              images: (data['images'] as List?)?.whereType<String>().toList() ?? const [],
              status: data['status'] as String? ?? 'navigating',
              hostName: data['hostName'] as String? ?? '',
              address: data['address'] as String? ?? '',
              position: LatLng(geo.latitude, geo.longitude),
              dropoffPosition: dropoffLatLngOf(data),
              dropoffAddress: GigDropoff.fromData(data)?.address ?? '',
              petInfo: PetInfo.fromData(data),
              routeDistanceKm: GigDropoff.fromData(data)?.distanceKm,
              dropoffPlace: GigDropoff.fromData(data)?.place ?? const {},
              drops: parseDrops(data),
              assignedWorkerId: uid,
              hostId: data['hostId'] as String? ?? '',
              workerSlots: (data['workerSlots'] as num?)?.toInt() ?? 1,
              filledSlotCount: (data['filledSlotCount'] as num?)?.toInt() ?? 0,
            ),
          );
        }
        return;
      }
      // Check offered gigs
      final offeredSnap = await FirebaseFirestore.instance
          .collection('offered_gigs')
          .where('workerId', isEqualTo: uid)
          .where('status', whereIn: activeStatuses)
          .limit(1)
          .get();
      if (offeredSnap.docs.isNotEmpty) {
        final doc = offeredSnap.docs.first;
        final data = doc.data();
        final geo = data['location'] as GeoPoint?;
        if (geo != null && mounted) {
          setState(
            () => _activeOfferedGig = GigMarkerData(
              id: doc.id,
              title: data['title'] as String? ?? 'Offered Gig',
              gigType: 'offered',
              budget: (data['budget'] as num?)?.toDouble() ?? 0,
              currencyCode: data['currencyCode'] as String? ?? 'USD',
              payType: data['payType'] as String? ?? 'flat',
              hourlyRate: (data['hourlyRate'] as num?)?.toDouble(),
              workDurationHours: (data['workDurationHours'] as num?)
                  ?.toDouble(),
              description: (data['description'] as String?) ?? '',
              images: (data['images'] as List?)?.whereType<String>().toList() ?? const [],
              status: data['status'] as String? ?? 'navigating',
              hostName: data['hostName'] as String? ?? '',
              address: data['address'] as String? ?? '',
              position: LatLng(geo.latitude, geo.longitude),
              dropoffPosition: dropoffLatLngOf(data),
              dropoffAddress: GigDropoff.fromData(data)?.address ?? '',
              petInfo: PetInfo.fromData(data),
              routeDistanceKm: GigDropoff.fromData(data)?.distanceKm,
              dropoffPlace: GigDropoff.fromData(data)?.place ?? const {},
              drops: parseDrops(data),
              assignedWorkerId: uid,
              experienceLevel: data['experienceLevel'] as String? ?? '',
              requiredSkills: data['skillRequired'] != null
                  ? [data['skillRequired'] as String]
                  : [],
              hostId: data['hostId'] as String? ?? '',
              workerSlots: (data['workerSlots'] as num?)?.toInt() ?? 1,
              filledSlotCount: (data['filledSlotCount'] as num?)?.toInt() ?? 0,
            ),
          );
        }
        return;
      }
      // None of the legacy single-worker collections had an active gig —
      // fall back to this worker's own multi-worker `workers/{uid}` slot
      // doc (collection-group query across all three gig collections).
      final slotSnap = await FirebaseFirestore.instance
          .collectionGroup('workers')
          .where('workerId', isEqualTo: uid)
          .where('status', whereIn: activeStatuses)
          .limit(1)
          .get();
      if (slotSnap.docs.isNotEmpty) {
        final slot = slotSnap.docs.first.data();
        final gigId = slot['gigId'] as String?;
        final gigCollection = slot['gigCollection'] as String?;
        if (gigId != null && gigCollection != null) {
          final gigSnap = await FirebaseFirestore.instance
              .collection(gigCollection)
              .doc(gigId)
              .get();
          final gigData = gigSnap.data();
          final geo = gigData?['location'] as GeoPoint?;
          if (gigData != null && geo != null && mounted) {
            final gig = GigMarkerData(
              id: gigId,
              title: gigData['title'] as String? ?? 'Gig',
              gigType: gigCollection == 'quick_gigs'
                  ? 'quick'
                  : gigCollection == 'offered_gigs'
                  ? 'offered'
                  : 'open',
              budget: (slot['rate'] as num?)?.toDouble() ?? 0,
              currencyCode: slot['currencyCode'] as String? ?? 'USD',
              payType: gigData['payType'] as String? ?? 'flat',
              hourlyRate: (gigData['hourlyRate'] as num?)?.toDouble(),
              workDurationHours: (gigData['workDurationHours'] as num?)
                  ?.toDouble(),
              description: (gigData['description'] as String?) ?? '',
              status: slot['status'] as String? ?? 'navigating',
              hostName:
                  slot['hostName'] as String? ??
                  gigData['hostName'] as String? ??
                  '',
              address: gigData['address'] as String? ?? '',
              position: LatLng(geo.latitude, geo.longitude),
              dropoffPosition: dropoffLatLngOf(gigData),
              dropoffAddress: GigDropoff.fromData(gigData)?.address ?? '',
              petInfo: PetInfo.fromData(gigData),
              routeDistanceKm: GigDropoff.fromData(gigData)?.distanceKm,
              dropoffPlace: GigDropoff.fromData(gigData)?.place ?? const {},
              drops: parseDrops(gigData),
              assignedWorkerId: uid,
              hostId:
                  slot['hostId'] as String? ??
                  gigData['hostId'] as String? ??
                  '',
              scheduledDate: (gigData['scheduledDate'] as Timestamp?)?.toDate(),
              workerSlots: (gigData['workerSlots'] as num?)?.toInt() ?? 1,
              filledSlotCount:
                  (gigData['filledSlotCount'] as num?)?.toInt() ?? 0,
            );
            setState(() {
              if (gigCollection == 'quick_gigs') {
                _activeQuickGig = gig;
              } else if (gigCollection == 'offered_gigs') {
                _activeOfferedGig = gig;
              } else {
                _activeOpenGig = gig;
              }
            });
          }
        }
      }
    } catch (_) {
    } finally {
      if (mounted && _awaitingActiveGigRestore) {
        setState(() => _awaitingActiveGigRestore = false);
      }
    }
  }

  // ── Offered gig stream — listens for pending direct offers ────────────────
  void _startOfferedGigSub(String uid) {
    _offeredGigSub?.cancel();
    _offeredGigSub = FirebaseFirestore.instance
        .collection('offered_gigs')
        .where('workerId', isEqualTo: uid)
        .where('status', isEqualTo: 'offered')
        .snapshots()
        .listen(
          (snap) {
            if (!mounted) return;
            if (snap.docs.isEmpty) {
              setState(() => _pendingOfferedGig = null);
              return;
            }
            final doc = snap.docs.first;
            final data = doc.data();
            final geo = data['location'] as GeoPoint?;
            if (geo == null) return;
            setState(() {
              _pendingOfferedGig = GigMarkerData(
                id: doc.id,
                title: data['title'] as String? ?? 'Offered Gig',
                gigType: 'offered',
                budget: (data['budget'] as num?)?.toDouble() ?? 0,
                currencyCode: data['currencyCode'] as String? ?? 'USD',
                payType: data['payType'] as String? ?? 'flat',
                hourlyRate: (data['hourlyRate'] as num?)?.toDouble(),
                workDurationHours: (data['workDurationHours'] as num?)
                    ?.toDouble(),
                description: (data['description'] as String?) ?? '',
                images: (data['images'] as List?)?.whereType<String>().toList() ?? const [],
                status: 'offered',
                hostName: data['hostName'] as String? ?? '',
                address: data['address'] as String? ?? '',
                position: LatLng(geo.latitude, geo.longitude),
                dropoffPosition: dropoffLatLngOf(data),
                dropoffAddress: GigDropoff.fromData(data)?.address ?? '',
                petInfo: PetInfo.fromData(data),
                routeDistanceKm: GigDropoff.fromData(data)?.distanceKm,
                dropoffPlace: GigDropoff.fromData(data)?.place ?? const {},
              drops: parseDrops(data),
                assignedWorkerId: uid,
                experienceLevel: data['experienceLevel'] as String? ?? '',
                requiredSkills: data['skillRequired'] != null
                    ? [data['skillRequired'] as String]
                    : [],
                hostId: data['hostId'] as String? ?? '',
                scheduledDate: (data['scheduledDate'] as Timestamp?)?.toDate(),
                workerSlots: (data['workerSlots'] as num?)?.toInt() ?? 1,
                filledSlotCount:
                    (data['filledSlotCount'] as num?)?.toInt() ?? 0,
              );
              _pendingOfferedGigDesc = data['description'] as String? ?? '';
              _pendingOfferedGigSkill = data['skillRequired'] as String? ?? '';
            });
          },
          onError: (e) =>
              debugPrint('[GigWorker] offered gig stream error: $e'),
        );
  }

  // Multi-worker Offered Gig equivalent of _startOfferedGigSub.
  void _startMultiWorkerOfferedGigSub(String uid) {
    _multiWorkerOfferedGigSub?.cancel();
    _multiWorkerOfferedGigSub = FirebaseFirestore.instance
        .collectionGroup('workers')
        .where('workerId', isEqualTo: uid)
        .where('gigCollection', isEqualTo: 'offered_gigs')
        .where('status', isEqualTo: 'offered')
        .snapshots()
        .listen(
          (snap) async {
            if (!mounted) return;
            if (snap.docs.isEmpty) {
              if (_pendingOfferedGig != null &&
                  _pendingOfferedGig!.isMultiWorker) {
                setState(() => _pendingOfferedGig = null);
              }
              return;
            }
            final slot = snap.docs.first.data();
            final gigId = slot['gigId'] as String?;
            if (gigId == null) return;
            try {
              final gigSnap = await FirebaseFirestore.instance
                  .collection('offered_gigs')
                  .doc(gigId)
                  .get();
              final gigData = gigSnap.data();
              final geo = gigData?['location'] as GeoPoint?;
              if (gigData == null || geo == null || !mounted) return;
              setState(() {
                _pendingOfferedGig = GigMarkerData(
                  id: gigId,
                  title: gigData['title'] as String? ?? 'Offered Gig',
                  gigType: 'offered',
                  budget: (slot['rate'] as num?)?.toDouble() ?? 0,
                  currencyCode: slot['currencyCode'] as String? ?? 'USD',
                  payType: gigData['payType'] as String? ?? 'flat',
                  hourlyRate: (gigData['hourlyRate'] as num?)?.toDouble(),
                  workDurationHours: (gigData['workDurationHours'] as num?)
                      ?.toDouble(),
                  description: (gigData['description'] as String?) ?? '',
                  status: 'offered',
                  hostName:
                      slot['hostName'] as String? ??
                      gigData['hostName'] as String? ??
                      '',
                  address: gigData['address'] as String? ?? '',
                  position: LatLng(geo.latitude, geo.longitude),
                  dropoffPosition: dropoffLatLngOf(gigData),
                  dropoffAddress: GigDropoff.fromData(gigData)?.address ?? '',
                  petInfo: PetInfo.fromData(gigData),
                  routeDistanceKm: GigDropoff.fromData(gigData)?.distanceKm,
                  dropoffPlace: GigDropoff.fromData(gigData)?.place ?? const {},
                drops: parseDrops(gigData),
                  assignedWorkerId: uid,
                  experienceLevel: gigData['experienceLevel'] as String? ?? '',
                  requiredSkills: gigData['skillRequired'] != null
                      ? [gigData['skillRequired'] as String]
                      : [],
                  hostId:
                      slot['hostId'] as String? ??
                      gigData['hostId'] as String? ??
                      '',
                  scheduledDate: (gigData['scheduledDate'] as Timestamp?)
                      ?.toDate(),
                  workerSlots: (gigData['workerSlots'] as num?)?.toInt() ?? 1,
                  filledSlotCount:
                      (gigData['filledSlotCount'] as num?)?.toInt() ?? 0,
                );
                _pendingOfferedGigDesc =
                    gigData['description'] as String? ?? '';
                _pendingOfferedGigSkill =
                    gigData['skillRequired'] as String? ?? '';
              });
            } catch (e) {
              debugPrint(
                '[GigWorker] multi-worker offered gig lookup error: $e',
              );
            }
          },
          onError: (e) => debugPrint(
            '[GigWorker] multi-worker offered gig stream error: $e',
          ),
        );
  }

  // Watches for open gig assignments initiated by the host (worker doesn't tap accept).
  void _startOpenGigAssignSub(String uid) {
    _openGigAssignSub?.cancel();
    bool firstLoad = true;
    _openGigAssignSub = FirebaseFirestore.instance
        .collection('open_gigs')
        .where('workerId', isEqualTo: uid)
        .where('status', isEqualTo: 'navigating')
        .snapshots()
        .listen(
          (snap) {
            if (firstLoad) {
              firstLoad = false;
              return;
            }
            if (!mounted) return;
            for (final change in snap.docChanges) {
              if (change.type == DocumentChangeType.added) {
                final data = change.doc.data()!;
                final geo = data['location'] as GeoPoint?;
                if (geo == null) continue;
                final gig = GigMarkerData(
                  id: change.doc.id,
                  title: data['title'] as String? ?? 'Open Gig',
                  gigType: 'open',
                  budget: (data['budget'] as num?)?.toDouble() ?? 0,
                  currencyCode: data['currencyCode'] as String? ?? 'USD',
                  payType: data['payType'] as String? ?? 'flat',
                  hourlyRate: (data['hourlyRate'] as num?)?.toDouble(),
                  workDurationHours: (data['workDurationHours'] as num?)
                      ?.toDouble(),
                  description: (data['description'] as String?) ?? '',
                  images: (data['images'] as List?)?.whereType<String>().toList() ?? const [],
                  status: 'navigating',
                  hostName: data['hostName'] as String? ?? '',
                  address: data['address'] as String? ?? '',
                  position: LatLng(geo.latitude, geo.longitude),
                  dropoffPosition: dropoffLatLngOf(data),
                  dropoffAddress: GigDropoff.fromData(data)?.address ?? '',
                  petInfo: PetInfo.fromData(data),
                  routeDistanceKm: GigDropoff.fromData(data)?.distanceKm,
                  dropoffPlace: GigDropoff.fromData(data)?.place ?? const {},
              drops: parseDrops(data),
                  assignedWorkerId: uid,
                  hostId: data['hostId'] as String? ?? '',
                  scheduledDate: (data['scheduledDate'] as Timestamp?)
                      ?.toDate(),
                  workerSlots: (data['workerSlots'] as num?)?.toInt() ?? 1,
                  filledSlotCount:
                      (data['filledSlotCount'] as num?)?.toInt() ?? 0,
                );
                _showAssignedPopup(gig);
                break;
              }
            }
          },
          onError: (e) =>
              debugPrint('[GigWorker] open gig assign stream error: $e'),
        );
  }

  // Multi-worker gigs: fires the same "You're assigned!" flow as
  // _startOpenGigAssignSub, but sourced from a `workers/{uid}` subcollection
  // doc becoming 'navigating' (Open Gig: host picks straight from
  // applicants, no separate accept step) rather than the gig doc itself.
  void _startMultiWorkerAssignSub(String uid) {
    _multiWorkerAssignSub?.cancel();
    bool firstLoad = true;
    _multiWorkerAssignSub = FirebaseFirestore.instance
        .collectionGroup('workers')
        .where('workerId', isEqualTo: uid)
        .where('status', isEqualTo: 'navigating')
        .snapshots()
        .listen(
          (snap) {
            if (firstLoad) {
              firstLoad = false;
              return;
            }
            if (!mounted) return;
            for (final change in snap.docChanges) {
              if (change.type != DocumentChangeType.added) continue;
              _handleMultiWorkerAssignment(change.doc.data()!);
              break;
            }
          },
          onError: (e) =>
              debugPrint('[GigWorker] multi-worker assign stream error: $e'),
        );
  }

  Future<void> _handleMultiWorkerAssignment(Map<String, dynamic> slot) async {
    final gigId = slot['gigId'] as String?;
    final gigCollection = slot['gigCollection'] as String?;
    if (gigId == null || gigCollection == null) return;
    try {
      final gigSnap = await FirebaseFirestore.instance
          .collection(gigCollection)
          .doc(gigId)
          .get();
      final gigData = gigSnap.data();
      final geo = gigData?['location'] as GeoPoint?;
      if (gigData == null || geo == null || !mounted) return;
      final gigType = gigCollection == 'quick_gigs'
          ? 'quick'
          : gigCollection == 'offered_gigs'
          ? 'offered'
          : 'open';
      final gig = GigMarkerData(
        id: gigId,
        title: gigData['title'] as String? ?? 'Gig',
        gigType: gigType,
        budget: (slot['rate'] as num?)?.toDouble() ?? 0,
        currencyCode: slot['currencyCode'] as String? ?? 'USD',
        payType: gigData['payType'] as String? ?? 'flat',
        hourlyRate: (gigData['hourlyRate'] as num?)?.toDouble(),
        workDurationHours: (gigData['workDurationHours'] as num?)?.toDouble(),
        description: (gigData['description'] as String?) ?? '',
        status: 'navigating',
        hostName:
            slot['hostName'] as String? ?? gigData['hostName'] as String? ?? '',
        address: gigData['address'] as String? ?? '',
        position: LatLng(geo.latitude, geo.longitude),
        dropoffPosition: dropoffLatLngOf(gigData),
        dropoffAddress: GigDropoff.fromData(gigData)?.address ?? '',
        petInfo: PetInfo.fromData(gigData),
        routeDistanceKm: GigDropoff.fromData(gigData)?.distanceKm,
        dropoffPlace: GigDropoff.fromData(gigData)?.place ?? const {},
        drops: parseDrops(gigData),
        assignedWorkerId: FirebaseAuth.instance.currentUser?.uid,
        hostId: slot['hostId'] as String? ?? gigData['hostId'] as String? ?? '',
        scheduledDate: (gigData['scheduledDate'] as Timestamp?)?.toDate(),
        workerSlots: (gigData['workerSlots'] as num?)?.toInt() ?? 1,
        filledSlotCount: (gigData['filledSlotCount'] as num?)?.toInt() ?? 0,
      );
      _showAssignedPopup(gig);
    } catch (e) {
      debugPrint('[GigWorker] multi-worker assignment lookup error: $e');
    }
  }

  void _showAssignedPopup(GigMarkerData gig) {
    if (!mounted) return;
    if (!widget.modeActive) {
      _runWhenShown('assigned_${gig.id}', () => _showAssignedPopup(gig));
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showDialog(
        context: context,
        barrierDismissible: true,
        builder: (ctx) => GigAssignedDialog(
          gig: gig,
          onGoToLocation: () {
            Navigator.of(ctx).pop(); // close the dialog
            _openWorkingUIRoute(gig);
          },
        ),
      );
    });
  }

  void _openWorkingUIRoute(GigMarkerData gig) {
    if (!mounted) return;

    final String collection;
    final Future<void> Function() onComplete;
    final Future<void> Function() onCancel;

    if (gig.gigType == 'quick') {
      collection = 'quick_gigs';
      onComplete = _finishQuickGig;
      onCancel = _cancelQuickGig;
    } else if (gig.gigType == 'open') {
      collection = 'open_gigs';
      onComplete = _finishOpenGig;
      onCancel = _cancelOpenGig;
    } else {
      collection = 'offered_gigs';
      onComplete = _finishOfferedGig;
      onCancel = _cancelOfferedGig;
    }

    setState(() => _workingUIRouteActive = true);

    Future<void> handleComplete() async {
      await onComplete();
      if (mounted) {
        setState(() => _workingUIRouteActive = false);
        Navigator.of(context).maybePop();
      }
    }

    Future<void> handleCancel() async {
      await onCancel();
      if (mounted) {
        setState(() => _workingUIRouteActive = false);
        Navigator.of(context).maybePop();
      }
    }

    void handleCancellationRequested() {
      if (mounted) {
        // Clear the active-gig field too, not just the route flag —
        // otherwise it's still non-null once the route pops, and
        // build() immediately re-shows an inline WorkingUI/DeliveryJobScreen
        // for the same gig instead of landing on the dashboard.
        setState(() {
          _workingUIRouteActive = false;
          if (collection == 'quick_gigs') {
            _activeQuickGig = null;
          } else if (collection == 'open_gigs') {
            _activeOpenGig = null;
          } else {
            _activeOfferedGig = null;
          }
        });
        Navigator.of(context).maybePop();
      }
    }

    Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (_) => gig.isMultiStopDelivery
                ? DeliveryJobScreen(
                    gig: gig,
                    gigCollection: collection,
                    onComplete: handleComplete,
                    onCancel: handleCancel,
                    onCancellationRequested: handleCancellationRequested,
                  )
                : WorkingUI(
                    gig: gig,
                    gigCollection: collection,
                    onComplete: handleComplete,
                    onCancel: handleCancel,
                    onCancellationRequested: handleCancellationRequested,
                  ),
          ),
        )
        .then((_) {
          // Reached only when the route was dismissed via back gesture /
          // hardware back button — onComplete/onCancel above already pop
          // (and already clear their _activeXGig field) for every other
          // exit path, so this only ever fires for a bare "back" press.
          // _activeQuickGig/_activeOpenGig/_activeOfferedGig double as the
          // "restore this gig's WorkingUI in-place" flag read by build()
          // below, so leaving it set here would immediately re-show
          // WorkingUI instead of the dashboard the back press asked for —
          // clear it so "back" actually lands on the dashboard. The gig
          // itself isn't touched (no cancel/complete call), so it's still
          // reachable from the dashboard's ActiveGigBar afterward.
          if (mounted) {
            setState(() {
              _workingUIRouteActive = false;
              if (collection == 'quick_gigs') {
                _activeQuickGig = null;
              } else if (collection == 'open_gigs') {
                _activeOpenGig = null;
              } else {
                _activeOfferedGig = null;
              }
            });
          }
        });
  }

  Future<void> _acceptOfferedGig(GigMarkerData gig) async {
    if (!await guardUnverifiedLimit(
      context,
      amount: gig.budget,
      currencyCode: gig.currencyCode,
      action: LimitAction.accept,
    )) {
      return;
    }
    if (!mounted) return;
    if (_suspendedUntil != null && DateTime.now().isBefore(_suspendedUntil!)) {
      _showSuspensionDialog();
      return;
    }
    final currentUid = FirebaseAuth.instance.currentUser?.uid;
    if (currentUid == null) return;
    final pendingBy = await workerPendingCancellationRequestedBy(currentUid);
    if (pendingBy != null) {
      if (mounted)
        _showAlreadyActiveGigDialog(pendingCancellationBy: pendingBy);
      return;
    }
    if (await workerHasActiveGig(currentUid)) {
      if (mounted) _showAlreadyActiveGigDialog();
      return;
    }
    if (gig.isMultiWorker) {
      // Multi-worker offer: claim this worker's own slot doc and bump the
      // gig's filledSlotCount transactionally — unlike Quick Gig there's no
      // background matching service to do this, so the accepting worker's
      // own action is what advances the aggregate.
      final db = FirebaseFirestore.instance;
      final gigRef = db.collection('offered_gigs').doc(gig.id);
      final slotRef = gigRef.collection('workers').doc(currentUid);
      await db.runTransaction((tx) async {
        final gigSnap = await tx.get(gigRef);
        final gigData = gigSnap.data() ?? {};
        final slots = (gigData['workerSlots'] as num?)?.toInt() ?? 1;
        final filled = (gigData['filledSlotCount'] as num?)?.toInt() ?? 0;
        final newFilled = filled + 1;
        tx.update(slotRef, {
          'status': 'navigating',
          'acceptedAt': FieldValue.serverTimestamp(),
        });
        tx.update(gigRef, {
          'filledSlotCount': newFilled,
          'status': newFilled >= slots ? 'filled' : 'partially_filled',
        });
      });
    } else {
      await FirebaseFirestore.instance
          .collection('offered_gigs')
          .doc(gig.id)
          .update({
            'status': 'navigating',
            'acceptedAt': FieldValue.serverTimestamp(),
          });
    }
    if (mounted) {
      setState(() {
        _pendingOfferedGig = null;
        _activeOfferedGig = gig;
      });
      _showAssignedPopup(gig);
    }
  }

  Future<void> _declineOfferedGig(GigMarkerData gig) async {
    if (gig.isMultiWorker) {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return;
      // Only this worker's own slot is declined — the other named workers
      // on the same offer are completely unaffected.
      await FirebaseFirestore.instance
          .collection('offered_gigs')
          .doc(gig.id)
          .collection('workers')
          .doc(uid)
          .update({'status': 'declined'});
    } else {
      await FirebaseFirestore.instance
          .collection('offered_gigs')
          .doc(gig.id)
          .update({'status': 'declined'});
    }
    if (mounted) setState(() => _pendingOfferedGig = null);
  }

  Future<void> _finishOfferedGig() async {
    if (mounted) setState(() => _activeOfferedGig = null);
  }

  Future<void> _cancelOfferedGig() async {
    // Nothing to clean up: a multi-worker slot stays, marked cancelled, for
    // the host's list to read (releasedWorkersFor) — same as
    // _cancelQuickGig/_cancelOpenGig. Deleting it here used to be refused by
    // the rules (admins only) and left the worker stuck on this gig.
    if (mounted) setState(() => _activeOfferedGig = null);
  }

  void _startDispatchSub(String uid) {
    _dispatchSub?.cancel();
    _dispatchSub = FirebaseFirestore.instance
        .collection('quick_gigs')
        .where('assignedWorkerId', isEqualTo: uid)
        .where('status', isEqualTo: 'in_progress')
        .snapshots()
        .listen((snap) {
          if (!mounted) return;
          if (snap.docs.isEmpty) {
            setState(() => _dispatchedGig = null);
            return;
          }
          final doc = snap.docs.first;
          final data = doc.data();
          final geo = data['location'] as GeoPoint?;
          if (geo == null) return;
          final gig = GigMarkerData(
            id: doc.id,
            title: data['title'] as String? ?? 'Quick Gig',
            gigType: 'quick',
            budget: (data['budget'] as num?)?.toDouble() ?? 0,
            currencyCode: data['currencyCode'] as String? ?? 'USD',
            payType: data['payType'] as String? ?? 'flat',
            hourlyRate: (data['hourlyRate'] as num?)?.toDouble(),
            workDurationHours: (data['workDurationHours'] as num?)?.toDouble(),
            description: (data['description'] as String?) ?? '',
            images: (data['images'] as List?)?.whereType<String>().toList() ?? const [],
            status: 'in_progress',
            hostName: data['hostName'] as String? ?? '',
            address: data['address'] as String? ?? '',
            position: LatLng(geo.latitude, geo.longitude),
            dropoffPosition: dropoffLatLngOf(data),
            dropoffAddress: GigDropoff.fromData(data)?.address ?? '',
            petInfo: PetInfo.fromData(data),
            routeDistanceKm: GigDropoff.fromData(data)?.distanceKm,
            dropoffPlace: GigDropoff.fromData(data)?.place ?? const {},
            drops: parseDrops(data),
            assignedWorkerId: uid,
            hostId: data['hostId'] as String? ?? '',
            scheduledDate: (data['scheduledDate'] as Timestamp?)?.toDate(),
            workerSlots: (data['workerSlots'] as num?)?.toInt() ?? 1,
            filledSlotCount: (data['filledSlotCount'] as num?)?.toInt() ?? 0,
          );
          // Auto-accept: skip review window and accept immediately
          if (_autoAccept) {
            _acceptDispatch(gig);
            return;
          }
          setState(() => _dispatchedGig = gig);
        }, onError: (e) => debugPrint('[GigWorker] dispatch stream error: $e'));
  }

  // Multi-worker Quick Gig equivalent of _startDispatchSub.
  void _startMultiWorkerDispatchSub(String uid) {
    _multiWorkerDispatchSub?.cancel();
    _multiWorkerDispatchSub = FirebaseFirestore.instance
        .collectionGroup('workers')
        .where('workerId', isEqualTo: uid)
        .where('gigCollection', isEqualTo: 'quick_gigs')
        .where('status', isEqualTo: 'in_progress')
        .snapshots()
        .listen(
          (snap) async {
            if (!mounted) return;
            if (snap.docs.isEmpty) {
              if (_dispatchedGig != null && _dispatchedGig!.isMultiWorker) {
                setState(() => _dispatchedGig = null);
              }
              return;
            }
            final slot = snap.docs.first.data();
            final gigId = slot['gigId'] as String?;
            if (gigId == null) return;
            try {
              final gigSnap = await FirebaseFirestore.instance
                  .collection('quick_gigs')
                  .doc(gigId)
                  .get();
              final gigData = gigSnap.data();
              final geo = gigData?['location'] as GeoPoint?;
              if (gigData == null || geo == null || !mounted) return;
              final gig = GigMarkerData(
                id: gigId,
                title: gigData['title'] as String? ?? 'Quick Gig',
                gigType: 'quick',
                budget: (slot['rate'] as num?)?.toDouble() ?? 0,
                currencyCode: slot['currencyCode'] as String? ?? 'USD',
                payType: gigData['payType'] as String? ?? 'flat',
                hourlyRate: (gigData['hourlyRate'] as num?)?.toDouble(),
                workDurationHours: (gigData['workDurationHours'] as num?)
                    ?.toDouble(),
                description: (gigData['description'] as String?) ?? '',
                status: 'in_progress',
                hostName:
                    slot['hostName'] as String? ??
                    gigData['hostName'] as String? ??
                    '',
                address: gigData['address'] as String? ?? '',
                position: LatLng(geo.latitude, geo.longitude),
                dropoffPosition: dropoffLatLngOf(gigData),
                dropoffAddress: GigDropoff.fromData(gigData)?.address ?? '',
                petInfo: PetInfo.fromData(gigData),
                routeDistanceKm: GigDropoff.fromData(gigData)?.distanceKm,
                dropoffPlace: GigDropoff.fromData(gigData)?.place ?? const {},
                drops: parseDrops(gigData),
                assignedWorkerId: uid,
                hostId:
                    slot['hostId'] as String? ??
                    gigData['hostId'] as String? ??
                    '',
                scheduledDate: (gigData['scheduledDate'] as Timestamp?)
                    ?.toDate(),
                workerSlots: (gigData['workerSlots'] as num?)?.toInt() ?? 1,
                filledSlotCount:
                    (gigData['filledSlotCount'] as num?)?.toInt() ?? 0,
              );
              if (_autoAccept) {
                _acceptDispatch(gig);
                return;
              }
              setState(() => _dispatchedGig = gig);
            } catch (e) {
              debugPrint('[GigWorker] multi-worker dispatch lookup error: $e');
            }
          },
          onError: (e) =>
              debugPrint('[GigWorker] multi-worker dispatch stream error: $e'),
        );
  }

  Future<void> _saveLocationToFirestore() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      bool enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) return;
      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return;
      }
      final pos = await currentPositionOrLastKnown();
      // Saved rounded to ~1 km: users docs are readable by others (the Host
      // map, nearby matching), so they never get a worker's exact spot.
      await FirebaseFirestore.instance.collection('users').doc(uid).update({
        'location': GigLocationPrivacy.approxPoint(
          GeoPoint(pos.latitude, pos.longitude),
          uid,
        ),
      });
    } catch (_) {}
  }

  Future<void> _setToggle(String field, bool value) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    await FirebaseFirestore.instance.collection('users').doc(uid).update({
      field: value,
    });
  }

  // Online is the main switch: going offline also turns Quick Gigs and Auto
  // Accept off (they can't work while offline), saved in one write. Going
  // online leaves them off for the worker to choose.
  Future<void> _setOnline(bool value) async {
    setState(() {
      _availableForGigs = value;
      if (!value) {
        _seekingQuickGigs = false;
        _autoAccept = false;
      }
    });
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    await FirebaseFirestore.instance.collection('users').doc(uid).update({
      'availableForGigs': value,
      if (!value) 'seekingQuickGigs': false,
      if (!value) 'autoAccept': false,
    });
  }

  Future<void> _toggleQuickGigs(bool value) async {
    if (value &&
        _suspendedUntil != null &&
        DateTime.now().isBefore(_suspendedUntil!)) {
      return; // blocked — suspension banner is already visible
    }
    setState(() => _seekingQuickGigs = value);
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final updates = <String, dynamic>{'seekingQuickGigs': value};
    if (value) {
      updates['availableForGigs'] = true;
      updates['slot'] = 'AVAILABLE';
    }
    await FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .update(updates);
    if (value && mounted) setState(() => _availableForGigs = true);
  }

  Future<void> _onQuickGigStarted(GigMarkerData gig) async {
    final currentUid = FirebaseAuth.instance.currentUser?.uid;
    final pendingBy = currentUid == null
        ? null
        : await workerPendingCancellationRequestedBy(currentUid);
    if (pendingBy != null) {
      if (mounted)
        _showAlreadyActiveGigDialog(pendingCancellationBy: pendingBy);
      return;
    }
    if (currentUid != null && await workerHasActiveGig(currentUid)) {
      if (mounted) _showAlreadyActiveGigDialog();
      return;
    }
    if (mounted) setState(() => _activeQuickGig = gig);
  }

  void _onOpenGigApplied(GigMarkerData gig) {
    setState(() => _activeOpenGig = gig);
  }

  Future<void> _finishOpenGig() async {
    if (mounted) setState(() => _activeOpenGig = null);
  }

  Future<void> _cancelOpenGig() async {
    // onCancel is only reached via admin-approved cancellation
    // (_onAdminCancelled in WorkingUI), so the status is already 'cancelled'
    // in Firestore on entry here.
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final gig = _activeOpenGig;
    // Caught so the worker always gets off the gig's screen — an uncaught
    // failure here used to leave them stuck on a gig they'd been removed from.
    try {
      if (uid != null && gig != null) {
        if (gig.isMultiWorker) {
          // This worker's own `workers/{uid}` slot doc already carries the
          // approved 'cancelled' status. It stays — the host's list hides it
          // but reads it to show who left (releasedWorkersFor), and only
          // admins may delete slot docs anyway.
          final gigRef = FirebaseFirestore.instance
              .collection('open_gigs')
              .doc(gig.id);
          final slotSnap = await gigRef.collection('workers').doc(uid).get();

          // Free up the slot this worker vacated so the host can assign a new
          // applicant into it — mirrors _cancelQuickGig's same guard, just
          // without the auto backfill search (Open Gigs fill from applicants,
          // not auto-matching). Only if the gig isn't already closed out for
          // some other reason (host cancelled it, etc.) in the meantime, and
          // not when the auto-approve function approved it — that already
          // freed the slot, and doing it again would count this worker out
          // twice.
          if (!cancellationApprovedBySystem(slotSnap.data())) {
            await FirebaseFirestore.instance.runTransaction((tx) async {
              final snap = await tx.get(gigRef);
              if (!snap.exists) return;
              final data = snap.data()!;
              final status = data['status'] as String? ?? '';
              if (['cancelled', 'completed', 'no_worker'].contains(status)) {
                return;
              }
              final filled =
                  ((data['filledSlotCount'] as num?)?.toInt() ?? 1) - 1;
              final newFilled = filled < 0 ? 0 : filled;
              tx.update(gigRef, {
                'filledSlotCount': newFilled,
                'status': newFilled > 0 ? 'partially_filled' : 'open',
              });
            });
          }
        } else {
          // Single-slot gigs have only one status field shared by both
          // "worker's own cancellation was approved" and "host cancelled the
          // whole gig outright" — unlike multi-worker gigs, where each has its
          // own doc. Check who actually requested it before reopening: the
          // host still wants this gig filled if their worker backed out, but
          // not if the host cancelled it themselves.
          final gigRef = FirebaseFirestore.instance
              .collection('open_gigs')
              .doc(gig.id);
          final snap = await gigRef.get();
          final reasons = snap.data()?['cancellation_reason'] as List?;
          final requestedBy = reasons != null && reasons.isNotEmpty
              ? ((reasons.last as Map<String, dynamic>?)?['requestedBy']
                    as String?)
              : null;
          await gigRef.update({
            'workerId': FieldValue.delete(),
            if (requestedBy == 'worker') 'status': 'open',
            // else: host cancelled the whole gig — its 'cancelled' status is
            // already the terminal write the host made; leave it as-is.
          });
        }
      }
    } catch (e) {
      debugPrint('[GigWorkerScreen] open gig cancel cleanup error: $e');
    }
    if (mounted) setState(() => _activeOpenGig = null);
  }

  Future<void> _acceptDispatch(GigMarkerData gig) async {
    if (_suspendedUntil != null && DateTime.now().isBefore(_suspendedUntil!)) {
      _showSuspensionDialog();
      return;
    }
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final pendingBy = await workerPendingCancellationRequestedBy(uid);
    if (pendingBy != null) {
      if (mounted)
        _showAlreadyActiveGigDialog(pendingCancellationBy: pendingBy);
      return;
    }
    if (await workerHasActiveGig(uid)) {
      if (mounted) _showAlreadyActiveGigDialog();
      return;
    }
    if (gig.isMultiWorker) {
      // Multi-worker gig: this candidate's own slot doc is the source of
      // truth — the matching service's search loop is the one that bumps
      // the gig's filledSlotCount once it sees this doc turn 'navigating'.
      await Future.wait([
        FirebaseFirestore.instance
            .collection('quick_gigs')
            .doc(gig.id)
            .collection('workers')
            .doc(uid)
            .update({
              'status': 'navigating',
              'acceptedAt': FieldValue.serverTimestamp(),
            }),
        FirebaseFirestore.instance.collection('users').doc(uid).update({
          'slot': 'LOCKED',
          'acceptanceRate': FieldValue.increment(0.02),
        }),
      ]);
    } else {
      await Future.wait([
        FirebaseFirestore.instance.collection('quick_gigs').doc(gig.id).update({
          'status': 'navigating',
          'acceptedAt': FieldValue.serverTimestamp(),
          'workerId': uid,
        }),
        FirebaseFirestore.instance.collection('users').doc(uid).update({
          'slot': 'LOCKED',
          'acceptanceRate': FieldValue.increment(0.02),
        }),
      ]);
    }
    if (mounted) {
      setState(() {
        _dispatchedGig = null;
        _activeQuickGig = gig;
      });
      _showAssignedPopup(gig);
    }
  }

  Future<void> _declineDispatch(GigMarkerData gig) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    final userSnap = await FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .get();
    final data = userSnap.data() ?? {};

    final today = DateTime.now();
    final todayStr =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    final storedDate = data['decline_count_date'] as String? ?? '';
    final isNewDay = storedDate != todayStr;

    final currentDeclineCount = isNewDay
        ? 0
        : (data['decline_count'] as num?)?.toInt() ?? 0;
    final newDeclineCount = currentDeclineCount + 1;

    if (gig.isMultiWorker) {
      await Future.wait([
        FirebaseFirestore.instance
            .collection('quick_gigs')
            .doc(gig.id)
            .collection('workers')
            .doc(uid)
            .update({'status': 'declined'}),
        FirebaseFirestore.instance.collection('quick_gigs').doc(gig.id).update({
          'exclusionList': FieldValue.arrayUnion([uid]),
        }),
        FirebaseFirestore.instance.collection('users').doc(uid).update({
          'slot': 'AVAILABLE',
          'acceptanceRate': FieldValue.increment(-0.10),
          'decline_count': newDeclineCount,
          'decline_count_date': todayStr,
        }),
      ]);
    } else {
      await Future.wait([
        FirebaseFirestore.instance.collection('quick_gigs').doc(gig.id).update({
          'status': 'scanning',
          'assignedWorkerId': FieldValue.delete(),
          'assignedWorkerName': FieldValue.delete(),
          'exclusionList': FieldValue.arrayUnion([uid]),
        }),
        FirebaseFirestore.instance.collection('users').doc(uid).update({
          'slot': 'AVAILABLE',
          'acceptanceRate': FieldValue.increment(-0.10),
          'decline_count': newDeclineCount,
          'decline_count_date': todayStr,
        }),
      ]);
    }
    if (mounted) setState(() => _dispatchedGig = null);
    await _checkAndApplySuspension(uid, newDeclineCount);
  }

  // Called by WorkingUI when Firestore status becomes 'completed' (set by host).
  // Host already updated the gig doc; we only reset the worker's slot here.
  Future<void> _finishQuickGig() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      await FirebaseFirestore.instance.collection('users').doc(uid).update({
        'slot': 'AVAILABLE',
      });
    }
    if (mounted) setState(() => _activeQuickGig = null);
    _toggleQuickGigs(false);
  }

  Future<void> _cancelQuickGig() async {
    // onCancel is only reached via admin-approved cancellation
    // (_onAdminCancelled in WorkingUI).
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final gig = _activeQuickGig;
    if (uid != null && gig != null) {
      // Caught so the worker is still freed up and taken off the gig's
      // screen below — an uncaught failure here used to leave them stuck on
      // a gig they'd been removed from, and still marked busy.
      try {
        if (gig.isMultiWorker) {
          // This worker's own `workers/{uid}` slot doc already carries the
          // approved 'cancelled' status. It stays — the host's list hides it
          // but reads it to show who left (releasedWorkersFor), and only
          // admins may delete slot docs anyway. Never overwrite the shared gig
          // doc's status here — doing so would wrongly cancel the whole gig
          // out from under every other worker's slot.
          final gigRef = FirebaseFirestore.instance
              .collection('quick_gigs')
              .doc(gig.id);
          final slotSnap = await gigRef.collection('workers').doc(uid).get();

          // Free up the slot this worker vacated so the gig's fill count
          // reflects reality, then look for a replacement — but only if the
          // gig isn't already closed out for some other reason in the meantime,
          // and not when the auto-approve function approved it — that already
          // freed the slot, and doing it again would count this worker out
          // twice.
          if (!cancellationApprovedBySystem(slotSnap.data())) {
            await FirebaseFirestore.instance.runTransaction((tx) async {
              final snap = await tx.get(gigRef);
              if (!snap.exists) return;
              final data = snap.data()!;
              final status = data['status'] as String? ?? '';
              if (['cancelled', 'completed', 'no_worker'].contains(status)) {
                return;
              }
              final filled =
                  ((data['filledSlotCount'] as num?)?.toInt() ?? 1) - 1;
              final newFilled = filled < 0 ? 0 : filled;
              tx.update(gigRef, {
                'filledSlotCount': newFilled,
                'status': newFilled > 0 ? 'partially_filled' : 'scanning',
              });
            });

            QuickGigMatchingService.startBackfillSearch(
              gigId: gig.id,
              gigLocation: GeoPoint(
                gig.position.latitude,
                gig.position.longitude,
              ),
              cancelledWorkerId: uid,
            );
          }
        } else {
          // Single-slot gigs have only one status field shared by both
          // "worker's own cancellation was approved" and "host cancelled the
          // whole gig outright" — unlike multi-worker gigs, where each has its
          // own doc. Check who actually requested it before deciding whether
          // to reopen the search: the host still wants this gig done if their
          // worker backed out, but not if the host cancelled it themselves.
          final gigRef = FirebaseFirestore.instance
              .collection('quick_gigs')
              .doc(gig.id);
          final snap = await gigRef.get();
          final reasons = snap.data()?['cancellation_reason'] as List?;
          final requestedBy = reasons != null && reasons.isNotEmpty
              ? ((reasons.last as Map<String, dynamic>?)?['requestedBy']
                    as String?)
              : null;
          if (requestedBy == 'worker') {
            // Reopen the search instead of leaving the gig permanently
            // 'cancelled' — mirrors the multi-worker backfill above, just via
            // the regular auto-search loop since there's only one slot.
            // Excluding this worker (on top of whatever exclusionList already
            // had) keeps them from being immediately re-matched to the gig
            // they just cancelled out of.
            await gigRef.update({
              'status': 'scanning',
              'assignedWorkerId': FieldValue.delete(),
              'assignedWorkerName': FieldValue.delete(),
              'workerId': FieldValue.delete(),
              'searchStartedAt': FieldValue.serverTimestamp(),
              'exclusionList': FieldValue.arrayUnion([uid]),
            });
            QuickGigMatchingService.startAutoSearch(
              gigId: gig.id,
              gigLocation: GeoPoint(
                gig.position.latitude,
                gig.position.longitude,
              ),
            );
          }
          // else: host cancelled the whole gig — its 'cancelled' status is
          // already the terminal write the host made; leave it as-is.
        }
      } catch (e) {
        debugPrint('[GigWorkerScreen] quick gig cancel cleanup error: $e');
      }
      try {
        await FirebaseFirestore.instance.collection('users').doc(uid).update({
          'slot': 'AVAILABLE',
        });
      } catch (e) {
        debugPrint('[GigWorkerScreen] reset slot after cancel error: $e');
      }
    }
    if (mounted) setState(() => _activeQuickGig = null);
  }

  Future<void> _checkAndApplySuspension(String uid, int newDeclineCount) async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('quick_gig_config')
          .doc('decline_suspension')
          .get();
      final data = doc.data() ?? {};
      final freeLimit = (data['free_decline_limit'] as num?)?.toInt() ?? 0;

      if (newDeclineCount <= freeLimit) return;

      final tierTable = data['suspension_tier_table'] as List<dynamic>? ?? [];
      if (tierTable.isEmpty) return;

      // Triggers are relative to the free limit.
      // e.g. freeLimit=5, trigger=2 → fires at decline #7.
      final declinesOverLimit = newDeclineCount - freeLimit;

      int? suspensionMinutes;
      int highestTrigger = 0;
      for (final tier in tierTable) {
        final trigger = (tier['decline_count_trigger'] as num?)?.toInt() ?? 0;
        final mins =
            (tier['suspension_duration_minutes'] as num?)?.toInt() ?? 0;
        if (declinesOverLimit >= trigger && trigger >= highestTrigger) {
          highestTrigger = trigger;
          suspensionMinutes = mins;
        }
      }

      if (suspensionMinutes == null || suspensionMinutes <= 0) return;

      final suspendedUntil = DateTime.now().add(
        Duration(minutes: suspensionMinutes),
      );
      await FirebaseFirestore.instance.collection('users').doc(uid).update({
        'suspended_until': Timestamp.fromDate(suspendedUntil),
        'seekingQuickGigs': false,
        'slot': 'AVAILABLE',
      });

      if (!mounted) return;
      // Only update seekingQuickGigs locally; let the profile listener manage
      // _suspendedUntil and the suspension timer so wasNotSuspended fires once
      // and the suspension dialog is shown exactly once.
      setState(() => _seekingQuickGigs = false);
    } catch (_) {}
  }

  void _startSuspensionTimer() {
    _suspensionTimer?.cancel();
    _suspensionTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_suspendedUntil == null || DateTime.now().isAfter(_suspendedUntil!)) {
        _suspensionTimer?.cancel();
        if (mounted) setState(() => _suspendedUntil = null);
        return;
      }
      setState(() {});
    });
  }

  // pendingCancellationBy: who asked for the still-unapproved cancellation
  // ('worker' | 'host' | 'system'), or null when the block is just a plain
  // in-progress gig. The host can request one too, so the copy can't assume
  // it was this worker's.
  void _showAlreadyActiveGigDialog({String? pendingCancellationBy}) {
    final pendingCancellation = pendingCancellationBy != null;
    final byHost = pendingCancellationBy == kCancelRequesterHost;
    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        icon: Container(
          width: 52,
          height: 52,
          decoration: const BoxDecoration(
            color: Color(0xFFFFF3CD),
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.info_outline_rounded,
            color: Colors.orange,
            size: 28,
          ),
        ),
        title: Text(
          pendingCancellation
              ? (byHost
                    ? 'Host Cancellation Pending'
                    : 'Cancellation Still Pending')
              : 'Finish Your Current Gig First',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Theme.of(ctx).colorScheme.onSurface,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          pendingCancellation
              ? (byHost
                    ? "The host's request to cancel your gig hasn't been reviewed by the admin yet."
                    : "Your cancellation request hasn't been approved by the admin yet.")
              : "You need to finish your current gig before taking or accepting another one.",
          textAlign: TextAlign.center,
          style: TextStyle(color: kSub, fontSize: 14, height: 1.5),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: const Text('Got it'),
            ),
          ),
        ],
      ),
    );
  }

  void _showSuspensionDialog() {
    if (!mounted || _suspendedUntil == null) return;
    if (!widget.modeActive) {
      _runWhenShown('suspension', _showSuspensionDialog);
      return;
    }
    final until = _suspendedUntil!;
    final dateStr =
        '${until.day} ${_monthName(until.month)} ${until.year}'
        ' at ${until.hour.toString().padLeft(2, '0')}:${until.minute.toString().padLeft(2, '0')}';

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        icon: Container(
          width: 52,
          height: 52,
          decoration: const BoxDecoration(
            color: Color(0xFFFFEDED),
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.block_rounded,
            color: Colors.redAccent,
            size: 28,
          ),
        ),
        title: Text(
          'Account Suspended',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Theme.of(ctx).colorScheme.onSurface,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          'Your account has been temporarily suspended due to excessive gig declines.\n\n'
          'You can resume accepting gigs after:\n$dateStr',
          textAlign: TextAlign.center,
          style: TextStyle(color: kSub, fontSize: 14, height: 1.5),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                if (mounted) {
                  Navigator.of(context).popUntil((route) => route.isFirst);
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: const Text('Understood'),
            ),
          ),
        ],
      ),
    );
  }

  String _monthName(int m) {
    const months = [
      '',
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return months[m];
  }

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: (_loading || _awaitingActiveGigRestore)
          ? const SkeletonDashboard()
          : !_workingUIRouteActive && _activeQuickGig != null
          ? (_activeQuickGig!.isMultiStopDelivery
                ? DeliveryJobScreen(
                    gig: _activeQuickGig!,
                    gigCollection: 'quick_gigs',
                    onComplete: _finishQuickGig,
                    onCancel: _cancelQuickGig,
                    onCancellationRequested: () =>
                        setState(() => _activeQuickGig = null),
                  )
                : WorkingUI(
                    gig: _activeQuickGig!,
                    gigCollection: 'quick_gigs',
                    onComplete: _finishQuickGig,
                    onCancel: _cancelQuickGig,
                    onCancellationRequested: () =>
                        setState(() => _activeQuickGig = null),
                  ))
          : !_workingUIRouteActive && _activeOpenGig != null
          ? (_activeOpenGig!.isMultiStopDelivery
                ? DeliveryJobScreen(
                    gig: _activeOpenGig!,
                    gigCollection: 'open_gigs',
                    onComplete: _finishOpenGig,
                    onCancel: _cancelOpenGig,
                    onCancellationRequested: () =>
                        setState(() => _activeOpenGig = null),
                  )
                : WorkingUI(
                    gig: _activeOpenGig!,
                    gigCollection: 'open_gigs',
                    onComplete: _finishOpenGig,
                    onCancel: _cancelOpenGig,
                    onCancellationRequested: () =>
                        setState(() => _activeOpenGig = null),
                  ))
          : !_workingUIRouteActive && _activeOfferedGig != null
          ? (_activeOfferedGig!.isMultiStopDelivery
                ? DeliveryJobScreen(
                    gig: _activeOfferedGig!,
                    gigCollection: 'offered_gigs',
                    onComplete: _finishOfferedGig,
                    onCancel: _cancelOfferedGig,
                    onCancellationRequested: () =>
                        setState(() => _activeOfferedGig = null),
                  )
                : WorkingUI(
                    gig: _activeOfferedGig!,
                    gigCollection: 'offered_gigs',
                    onComplete: _finishOfferedGig,
                    onCancel: _cancelOfferedGig,
                    onCancellationRequested: () =>
                        setState(() => _activeOfferedGig = null),
                  ))
          : StreamBuilder<ActiveGigInfo?>(
              stream: _activeGigBarStream,
              builder: (context, activeGigBarSnap) {
                final activeGigForBar = activeGigBarSnap.data;
                final showActiveGigBar =
                    activeGigForBar != null &&
                    _dispatchedGig == null &&
                    _pendingOfferedGig == null;
                // The header band scrolls away; its title row (home,
                // tutorial, bell, Worker ⇄ Host) stays pinned on top.
                Widget header(DashboardHeaderPart part, {bool solid = false}) =>
                    WorkerHeader(
                      userId: _userId,
                      email: _email,
                      phone: _phone,
                      rating: _rating,
                      memberSince: _memberSince,
                      isDark: isDark,
                      showBackButton: !widget.isTabRoot,
                      onNotifications: () =>
                          WorkerNotificationsSheet.show(context),
                      onSwitchToHost: widget.onSwitchToHost,
                      onGoHome: widget.onGoHome,
                      onTutorial: () => context
                          .read<TutorialController>()
                          .restart(gigWorkerHomeFlow),
                      subtitle: part == DashboardHeaderPart.bar
                          ? null
                          : EarningsHeaderLine(
                              totalByCurrency: _earningsByCode,
                              weeklyByCurrency: _weeklyByCode,
                            ),
                      part: part,
                      solid: solid,
                    );
                return Stack(
                  children: [
                    CustomScrollView(
                      controller: _scrollController,
                      slivers: [
                        // Header + Availability card share one sliver so the
                        // card's Transform.translate can visually overlap the
                        // header's bottom edge — a Transform can't bleed
                        // across a sliver boundary into a neighboring sliver.
                        SliverToBoxAdapter(
                          child: Column(
                            children: [
                              // Title row is pinned over the page (below).
                              header(DashboardHeaderPart.band),
                              Transform.translate(
                                offset: const Offset(0, -24),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                  ),
                                  child: EntranceAnimation(
                                    key: ValueKey(
                                      'availability-${widget.animationGeneration}',
                                    ),
                                    type: EntranceAnimationType.fadeInSlideUp,
                                    // Online + Quick Gigs + Auto Accept in
                                    // one card.
                                    child: AvailabilityCard(
                                      isOnline: _availableForGigs,
                                      onOnlineChanged: _setOnline,
                                      seekingQuickGigs: _seekingQuickGigs,
                                      onQuickGigsChanged: _toggleQuickGigs,
                                      autoAccept: _autoAccept,
                                      onAutoAcceptChanged: (v) {
                                        setState(() => _autoAccept = v);
                                        _setToggle('autoAccept', v);
                                      },
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            16,
                            0,
                            16,
                            showActiveGigBar ? 32 + 86 : 32,
                          ),
                          sliver: SliverList(
                            delegate: SliverChildListDelegate([
                              // No leading spacer — the availability card's
                              // Transform.translate above already leaves its
                              // own ~24px reserved (unpainted) gap before this.

                              // ── Cancellation pending ───────────────────────
                              StreamBuilder<PendingCancellation?>(
                                stream: _pendingCancellationStream,
                                builder: (context, pendingSnap) {
                                  final pending = pendingSnap.data;
                                  if (pending == null) {
                                    return const SizedBox.shrink();
                                  }
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 16),
                                    child: PendingCancellationCard(
                                      requestedByHost: pending.byHost,
                                    ),
                                  );
                                },
                              ),

                              // ── Unverified earning limit ────────────────
                              // Shows only for unverified users while the
                              // admin limit is on; otherwise takes no space.
                              const UnverifiedLimitProgressCard(
                                bottomSpacing: 10,
                              ),

                              // ── Carousel (giggre-admin → Content
                              // Management → Carousel → Gig Worker). Takes no
                              // space when it has no slides or is hidden.
                              KeepAliveWrapper(
                                // Lazy list: keep it mounted so scrolling back up doesn't
                                // re-fetch the slides and restart the video.
                                child: ContentCarousel(
                                  section: ContentCarousel.workerSection,
                                  height: ContentCarousel.bannerHeight,
                                  soundOnFirstPlay: false,
                                  active: widget.isTabActive,
                                  showLoading: false,
                                  padding: const EdgeInsets.only(bottom: 16),
                                ),
                              ),

                              // ── Gig Map ───────────────────────────────────
                              // Tiny threshold: in list mode this section can
                              // be many screens tall, so the default 20% may
                              // never be on screen and it would stay invisible.
                              EntranceAnimation(
                                delay: const Duration(milliseconds: 160),
                                visibleFraction: 0.01,
                                child: GigMapSection(
                                  uid: uid,
                                  workerName: _name,
                                  seekingQuickGigs: _seekingQuickGigs,
                                  onQuickGigStarted: _onQuickGigStarted,
                                  onOpenGigApplied: _onOpenGigApplied,
                                  onOfferedGigAccepted: _acceptOfferedGig,
                                  isVerified: _isVerified,
                                  workerSkills: _skills,
                                  bookmarkedGigIds: _bookmarkedGigIds,
                                  onToggleBookmark: _toggleSavedGig,
                                ),
                              ),
                              const SizedBox(height: 16),
                            ]),
                          ),
                        ),
                      ],
                    ),
                    // Pinned title row (see header() above).
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: ValueListenableBuilder<bool>(
                        valueListenable: _headerSolid,
                        builder: (context, solid, _) =>
                            header(DashboardHeaderPart.bar, solid: solid),
                      ),
                    ),
                    if (_dispatchedGig != null)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: DispatchOfferCard(
                          gig: _dispatchedGig!,
                          onAccept: () => _acceptDispatch(_dispatchedGig!),
                          onDecline: () => _declineDispatch(_dispatchedGig!),
                        ),
                      ),
                    if (_pendingOfferedGig != null && _dispatchedGig == null)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: OfferedGigOfferCard(
                          gig: _pendingOfferedGig!,
                          description: _pendingOfferedGigDesc,
                          skillRequired: _pendingOfferedGigSkill,
                          onAccept: () =>
                              _acceptOfferedGig(_pendingOfferedGig!),
                          onDecline: () =>
                              _declineOfferedGig(_pendingOfferedGig!),
                          // Dismiss locally only — leaves the offer's
                          // Firestore status untouched (still 'offered'), so
                          // it resurfaces via _startOfferedGigSub next time
                          // rather than being declined.
                          onDecideLater: () =>
                              setState(() => _pendingOfferedGig = null),
                        ),
                      ),
                    if (showActiveGigBar)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: ActiveGigBar(gig: activeGigForBar),
                      ),
                    // Back to top. Hidden behind the dispatch/offer cards,
                    // lifted above the active gig bar.
                    if (_dispatchedGig == null && _pendingOfferedGig == null)
                      Positioned(
                        right: 16,
                        bottom: showActiveGigBar ? 96 : 16,
                        child: _ScrollToTopButton(
                          visible: _showScrollToTop,
                          onPressed: _scrollToTop,
                        ),
                      ),
                  ],
                );
              },
            ),
    );
  }
}

class _ScrollToTopButton extends StatelessWidget {
  const _ScrollToTopButton({required this.visible, required this.onPressed});

  final ValueListenable<bool> visible;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: visible,
      builder: (context, show, child) => IgnorePointer(
        ignoring: !show,
        child: AnimatedScale(
          scale: show ? 1 : 0.6,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutBack,
          child: AnimatedOpacity(
            opacity: show ? 1 : 0,
            duration: const Duration(milliseconds: 180),
            child: child,
          ),
        ),
      ),
      child: Semantics(
        button: true,
        label: 'Back to top',
        child: Material(
          color: kBlue,
          shape: const CircleBorder(),
          elevation: 4,
          shadowColor: Colors.black38,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: const SizedBox(
              width: 46,
              height: 46,
              child: Icon(
                Icons.keyboard_arrow_up_rounded,
                color: Colors.white,
                size: 28,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
