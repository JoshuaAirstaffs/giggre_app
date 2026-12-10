import '../../../widgets/content_carousel.dart';
import '../../../core/utils/location_fallback.dart';
import 'dart:async';
import 'dart:ui' as ui;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../../../core/widgets/skeleton.dart';
import '../../../core/widgets/dashboard_header_bar.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../core/widgets/keep_alive.dart';
import '../../../core/models/rating_summary.dart';
import '../../../core/services/rating_service.dart';
import 'package:http/http.dart' as http;
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:latlong2/latlong.dart' as ll;
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/providers/current_user_provider.dart';
import '../../../core/services/gms_availability.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/map_style.dart';
import '../../../core/widgets/entrance_animation.dart';
import 'post_quick_gig_screen.dart';
import 'post_open_gig_screen.dart';
import 'post_offered_gig_screen.dart';
import '../models/gig_template_model.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/utils/distance_units.dart';
import '../../../core/utils/host_active_gig.dart';
import 'widgets/notifications_sheet.dart';
import 'widgets/gig_detail_sheet.dart';
import 'widgets/host_gig_card.dart';
import 'host_gigs_screen.dart';
import '../../../core/widgets/skill_icon.dart';
import '../../../core/widgets/lazy_section.dart';
import '../../../core/services/batch_reads.dart';

class GigHostScreen extends StatefulWidget {
  // True when hosted as the Home tab root inside HostShell — suppresses the
  // header's back arrow since there's no dashboard-level route to pop to.
  final bool isTabRoot;
  final VoidCallback? onSwitchToWorker;
  // Header house button → the Home screen (Home isn't in the bottom nav, so
  // Dashboard · My gigs · Post Gig · Chat · Profile stays even).
  final VoidCallback? onGoHome;

  // Bumped by HostShell each time this tab is switched to, so its entrance
  // animations can replay instead of only ever playing once.
  final int animationGeneration;
  // False while another tab of the host shell is showing (the dashboard
  // stays mounted underneath): the carousel's videos stop.
  final bool isTabActive;

  const GigHostScreen({
    super.key,
    this.isTabRoot = false,
    this.onSwitchToWorker,
    this.onGoHome,
    this.animationGeneration = 0,
    this.isTabActive = true,
  });

  @override
  State<GigHostScreen> createState() => _GigHostScreenState();
}

class _GigHostScreenState extends State<GigHostScreen> {
  String _userName = '';
  final GlobalKey<_WorkerMapSectionState> _workerMapKey = GlobalKey<_WorkerMapSectionState>();

  // Host's open gigs: count + how many have applicants waiting (header
  // subtitle and the bell's dot). One listener shared by band and bar.
  StreamSubscription<QuerySnapshot>? _openGigsSub;
  final _openCounts = ValueNotifier<({int open, int waiting})?>(null);
  // Page scrolled at all → the pinned title bar turns solid.
  final _headerSolid = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    _loadUser();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      _openGigsSub = FirebaseFirestore.instance
          .collection('open_gigs')
          .where('hostId', isEqualTo: uid)
          .where('status', isEqualTo: 'open')
          .snapshots()
          .listen((snap) {
        var waiting = 0;
        for (final d in snap.docs) {
          final applicants = d.data()['applicants'] as List?;
          if (applicants != null && applicants.isNotEmpty) waiting++;
        }
        _openCounts.value = (open: snap.docs.length, waiting: waiting);
      }, onError: (e) => debugPrint('[GigHost] open gigs stream error: $e'));
    }
  }

  @override
  void dispose() {
    _openGigsSub?.cancel();
    _openCounts.dispose();
    _headerSolid.dispose();
    super.dispose();
  }

  // The header band scrolls away; its title row (home, bell, templates,
  // Worker ⇄ Host) stays pinned on top ([DashboardHeaderPart.bar]).
  Widget _headerPart(DashboardHeaderPart part, {bool solid = false}) {
    return ValueListenableBuilder<({int open, int waiting})?>(
      valueListenable: _openCounts,
      builder: (context, counts, _) {
        final open = counts?.open ?? 0;
        final waiting = counts?.waiting ?? 0;
        return DashboardHeaderBar(
          colors: const [kGold, Color(0xFFD88810)],
          isHost: true,
          part: part,
          solid: solid,
          onGoHome: widget.onGoHome,
          showBack: !widget.isTabRoot,
          onSwitchMode: widget.onSwitchToWorker,
          // Same height as the worker's earnings line.
          subtitle: counts == null || part == DashboardHeaderPart.bar
              ? null
              : Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '$open open ${open == 1 ? 'gig' : 'gigs'}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      TextSpan(
                        text: waiting == 0
                            ? ' · no applicants waiting'
                            : ' · $waiting with applicants waiting',
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
          actions: [
            HeaderCircleButton(
              icon: Icons.notifications_outlined,
              tooltip: 'Notifications',
              showDot: waiting > 0,
              onTap: () => NotificationsSheet.show(context),
            ),
            HeaderCircleButton(
              icon: Icons.bookmark_add_outlined,
              tooltip: 'Save Template',
              onTap: _showTemplates,
            ),
          ],
        );
      },
    );
  }

  Future<void> _loadUser() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final doc = await FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .get();
    if (!mounted) return;
    setState(() {
      _userName = doc.data()?['name'] ?? '';
    });
  }

  // Dashboard "View": scrolls to the "Workers Near You" map (the Online
  // Workers list sits right under it).
  void _scrollToWorkerMap() {
    final ctx = _workerMapKey.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeInOut,
        alignment: 0.05,
      );
    }
  }

  void _showTemplates() {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _TemplatesSheet(hostId: uid, hostName: _userName),
    );
  }

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.depth == 0) {
            final solid = n.metrics.pixels > 6;
            if (solid != _headerSolid.value) _headerSolid.value = solid;
          }
          return false;
        },
        child: Stack(
          children: [
      CustomScrollView(
        slivers: [
          // ── Gold header band + overlapping stat cards ──────────
          SliverToBoxAdapter(
            child: _HostHeader(
              band: _headerPart(DashboardHeaderPart.band),
              uid: uid,
              showBackButton: !widget.isTabRoot,
              onTemplates: _showTemplates,
              onViewWorkers: _scrollToWorkerMap,
              onSwitchToWorker: widget.onSwitchToWorker,
              onGoHome: widget.onGoHome,
            ),
          ),

          // ── Body content ──────────────────────────────────────
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                // ── Carousel (giggre-admin → Content Management →
                // Carousel → Gig Host). Takes no space when it has no
                // slides or is hidden.
                KeepAliveWrapper(
                  // Lazy list: keep it mounted so scrolling back up doesn't
                  // re-fetch the slides and restart the video.
                  child: ContentCarousel(
                    section: ContentCarousel.hostSection,
                    height: ContentCarousel.bannerHeight,
                    soundOnFirstPlay: false,
                    active: widget.isTabActive,
                    showLoading: false,
                    padding: const EdgeInsets.only(bottom: 16),
                  ),
                ),

                // ── Workers Near You ───────────────────────────
                EntranceAnimation(
                  type: EntranceAnimationType.fadeInSlideUp,
                  child: _WorkerMapSection(
                    key: _workerMapKey,
                    hostName: _userName,
                  ),
                ),
                const SizedBox(height: 24),

                // ── Active Gigs ──────────────────────────────────
                // Below the first screen: its three live gig listeners
                // start once scrolled near (core/widgets/lazy_section.dart).
                LazySection(
                  placeholderHeight: 0,
                  builder: (_) => _ActiveGigsSection(
                    uid: uid,
                    animationGeneration: widget.animationGeneration,
                  ),
                ),

                // ── Your Gigs ──────────────────────────────────
                EntranceAnimation(
                  key: ValueKey('your-gigs-${widget.animationGeneration}'),
                  delay: const Duration(milliseconds: 80),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Your Gigs',
                        style: TextStyle(
                          color: onSurface,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      GestureDetector(
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => HostGigsScreen(uid: uid),
                          ),
                        ),
                        child: Text(
                          'See all',
                          style: TextStyle(
                            color: kGoldText,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                LazySection(
                  placeholderHeight: 240,
                  builder: (_) => _GigPreviewList(
                    uid: uid,
                    animationGeneration: widget.animationGeneration,
                  ),
                ),
              ]),
            ),
          ),
        ],
      ),
            // Pinned title row (see _headerPart).
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ValueListenableBuilder<bool>(
                valueListenable: _headerSolid,
                builder: (context, solid, _) =>
                    _headerPart(DashboardHeaderPart.bar, solid: solid),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Gold header band
// ─────────────────────────────────────────────────────────────────────────────
class _HostHeader extends StatelessWidget {
  final String uid;
  final bool showBackButton;
  final VoidCallback onTemplates;
  final VoidCallback onViewWorkers;
  final VoidCallback? onSwitchToWorker;
  final VoidCallback? onGoHome;
  final Widget band;

  const _HostHeader({
    required this.band,
    required this.uid,
    required this.showBackButton,
    required this.onTemplates,
    required this.onViewWorkers,
    this.onSwitchToWorker,
    this.onGoHome,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Gold band (title row pinned separately — see GigHostScreen).
        band,
        // Workers-online card — always shown, overlapping the header's
        // curved bottom edge, translated up by exactly half its own height
        // (52/2) so the curve crosses its vertical center, matching the
        // worker dashboard's header/AvailabilityCard overlap.
        Transform.translate(
          offset: const Offset(0, -26),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _WorkersOnlineCard(uid: uid, onViewWorkers: onViewWorkers),
          ),
        ),
        // Applicant-waiting card — sits directly under the workers-online
        // card in normal flow. No extra top padding: the translate above
        // already leaves its own ~26px reserved (unpainted) gap before this.
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: _ApplicantWaitingCard(uid: uid),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Applicant-priority banner — summarizes open gigs that currently have at least
//  one applicant still waiting to be selected (status still 'open', so the
//  count/visibility comes straight from the same `open_gigs` +
//  `applicants` array already streamed for the dashboard's notification
//  bell — nothing gets counted here that isn't actually pending). The
//  `notifications` collection (category: 'new_applicant', fired on every
//  apply — see gig_map_section.dart _applyToOpenGig) is only used as a
//  best-effort source for "earliest application" display time; it never
//  affects the count or whether the card shows at all.
// ─────────────────────────────────────────────────────────────────────────────
const _kBannerBg = Color(0xFFFFF7E8);
const _kBannerBorder = Color(0xFFF2DFB8);
const _kBannerTitle = Color(0xFF17263D);
const _kBannerSub = Color(0xFF8A7A55);
const _kGoldDark = Color(0xFFD88810);
const _kGoldText = Color(0xFFB06E00);
const _kGreenDot = Color(0xFF2E9E6B);
const _kAvatarBlue = Color(0xFF2B6FB5);

// ─────────────────────────────────────────────────────────────────────────────
//  Workers-online card — always shown, overlapping the header's curved
//  bottom edge (positioned by the parent _HostHeader via Transform.translate).
//  "Online" here specifically means ready for quick gigs (isOnline AND
//  seekingQuickGigs), matching this card's own "quick gig offers" subtitle —
//  reuses the same users/isOnline stream shape as _WorkerMapSection, just
//  filtered client-side by a different flag.
// ─────────────────────────────────────────────────────────────────────────────
// Host dashboard "workers online" range: 10 of the region's unit (10 mi in
// the US, 10 km elsewhere — DistanceUnits). When nobody is that close, the
// card and the map fall back to the nearest online workers instead.
double _workerRangeMeters() => DistanceUnits.toKm(10) * 1000;
const int _kNearestWorkersCount = 10;

// Workers Near You: map and list together, or just one — same switch as the
// worker's Gigs Near You. Remembered per device.
enum _WorkersViewMode { both, map, list }
const String _kWorkersViewModePrefKey = 'host_workers_view_mode';

class _WorkersOnlineCard extends StatefulWidget {
  final String uid;
  final VoidCallback onViewWorkers;
  const _WorkersOnlineCard({required this.uid, required this.onViewWorkers});

  @override
  State<_WorkersOnlineCard> createState() => _WorkersOnlineCardState();
}

class _WorkersOnlineCardState extends State<_WorkersOnlineCard> {
  StreamSubscription? _onlineSub;
  // Nobody within range → distance to the nearest online worker (null when
  // someone is in range, or the host's location isn't known yet).
  double? _nearestM;
  LatLng? _myLocation;
  // Locations of all online + seeking-quick-gigs workers, unfiltered by
  // distance — recomputed into _onlineWorkers whenever either this or
  // _myLocation changes (see _recomputeOnlineCount).
  List<GeoPoint> _seekingLocations = [];
  int _onlineWorkers = 0;

  void _onRegionChanged() {
    if (mounted) setState(_recomputeOnlineCount);
  }

  @override
  void initState() {
    super.initState();
    if (widget.uid.isEmpty) return;
    DistanceUnits.region.addListener(_onRegionChanged);
    DistanceUnits.ensure(context);
    _fetchMyLocation();
    _onlineSub = FirebaseFirestore.instance
        .collection('users')
        .where('isOnline', isEqualTo: true)
        .snapshots()
        .listen(
          (snap) {
            // Same workers the View list / map show: online, available for
            // gigs, not the host themself.
            _seekingLocations = snap.docs
                .where((d) => d.id != widget.uid && d.data()['availableForGigs'] == true)
                .map((d) => d.data()['location'] as GeoPoint?)
                .whereType<GeoPoint>()
                .toList();
            if (mounted) setState(_recomputeOnlineCount);
          },
          onError: (e) {
            if (FirebaseAuth.instance.currentUser == null) return;
            debugPrint('[_WorkersOnlineCard] stream error: $e');
          },
        );
  }

  // Falls back to counting everyone if the host's own location hasn't
  // resolved yet, same as _WorkerMapSection's _recomputeVisibleWorkers.
  void _recomputeOnlineCount() {
    final loc = _myLocation;
    _nearestM = null;
    if (loc == null) {
      _onlineWorkers = _seekingLocations.length;
      return;
    }
    final distances = _seekingLocations
        .map((geo) => Geolocator.distanceBetween(loc.latitude, loc.longitude, geo.latitude, geo.longitude))
        .toList()
      ..sort();
    final range = _workerRangeMeters();
    _onlineWorkers = distances.where((d) => d <= range).length;
    if (_onlineWorkers == 0 && distances.isNotEmpty) {
      // Nobody in range — the map below shows the nearest ones instead.
      _nearestM = distances.first;
    }
  }

  Future<void> _fetchMyLocation() async {
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) return;
      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever)
        return;
      final pos = await currentPositionOrLastKnown();
      if (!mounted) return;
      setState(() {
        _myLocation = LatLng(pos.latitude, pos.longitude);
        _recomputeOnlineCount();
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    DistanceUnits.region.removeListener(_onRegionChanged);
    _onlineSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cardColor = Theme.of(context).cardColor;
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(15),
      ),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: const BoxDecoration(
              color: _kGreenDot,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _nearestM != null
                      ? 'No workers within ${DistanceUnits.formatKmRounded(DistanceUnits.toKm(10))} · nearest ${DistanceUnits.format(_nearestM!)}'
                      : _myLocation == null
                          ? '$_onlineWorkers ${_onlineWorkers == 1 ? 'worker' : 'workers'} online near you'
                          : '$_onlineWorkers ${_onlineWorkers == 1 ? 'worker' : 'workers'} online within ${DistanceUnits.formatKmRounded(DistanceUnits.toKm(10))}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _nearestM != null
                      ? 'Tap View to see the nearest on the map'
                      : 'Available for gigs · tap View to see the map',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: kSub, fontSize: 10.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            height: 30,
            child: OutlinedButton(
              onPressed: widget.onViewWorkers,
              style: OutlinedButton.styleFrom(
                foregroundColor: _kGoldText,
                side: const BorderSide(color: _kGoldDark),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(15),
                ),
              ),
              child: const Text(
                'View',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Applicant-waiting card — sits in normal flow directly under the
//  workers-online card, only rendered when at least one open gig (status
//  still 'open') has an applicant waiting (count/visibility comes straight
//  from the same `open_gigs` + `applicants` array already streamed for the
//  dashboard's notification bell). The `notifications` collection (category:
//  'new_applicant', fired on every apply — see gig_map_section.dart
//  _applyToOpenGig) is only used as a best-effort source for "most recent
//  applicant" display; it never affects the count or whether the card shows.
// ─────────────────────────────────────────────────────────────────────────────
class _ApplicantWaitingCard extends StatefulWidget {
  final String uid;
  const _ApplicantWaitingCard({required this.uid});

  @override
  State<_ApplicantWaitingCard> createState() => _ApplicantWaitingCardState();
}

class _ApplicantWaitingCardState extends State<_ApplicantWaitingCard> {
  StreamSubscription? _gigsSub;
  StreamSubscription? _notifSub;
  // Open gigs (status still 'open') that have >=1 applicant waiting.
  List<Map<String, dynamic>> _pendingGigs = [];
  List<Map<String, dynamic>> _applicantNotifs = [];

  @override
  void initState() {
    super.initState();
    if (widget.uid.isEmpty) return;
    final db = FirebaseFirestore.instance;
    void onErr(Object e) {
      if (FirebaseAuth.instance.currentUser == null) return;
      debugPrint('[_ApplicantWaitingCard] stream error: $e');
    }

    _gigsSub = db
        .collection('open_gigs')
        .where('hostId', isEqualTo: widget.uid)
        .where('status', isEqualTo: 'open')
        .snapshots()
        .listen((snap) {
          final pending = snap.docs
              .map((d) {
                final data = Map<String, dynamic>.from(d.data());
                data['id'] = d.id;
                return data;
              })
              .where((d) {
                final applicants = d['applicants'] as List?;
                return applicants != null && applicants.isNotEmpty;
              })
              .toList();
          if (mounted) setState(() => _pendingGigs = pending);
        }, onError: onErr);

    // Same query shape as NotificationsSheet (userId + createdAt ordering,
    // category filtered client-side) — no new Firestore index needed.
    _notifSub = db
        .collection('notifications')
        .where('userId', isEqualTo: widget.uid)
        .orderBy('createdAt', descending: true)
        .limit(100)
        .snapshots()
        .listen((snap) {
          final notifs = snap.docs
              .map((d) => d.data())
              .where((d) => d['category'] == 'new_applicant')
              .toList();
          if (mounted) setState(() => _applicantNotifs = notifs);
        }, onError: onErr);
  }

  @override
  void dispose() {
    _gigsSub?.cancel();
    _notifSub?.cancel();
    super.dispose();
  }

  static String _timeAgo(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  // Newest new_applicant notification for one specific gig, if any.
  Map<String, dynamic>? _mostRecentNotifFor(String gigId) {
    final matches =
        _applicantNotifs.where((n) => (n['gigId'] as String?) == gigId).toList()
          ..sort((a, b) {
            final aTs = (a['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
            final bTs = (b['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
            return bTs.compareTo(aTs);
          });
    return matches.isNotEmpty ? matches.first : null;
  }

  @override
  Widget build(BuildContext context) {
    if (_pendingGigs.isEmpty) return const SizedBox.shrink();

    // One banner per pending gig — a worker who applied to 2 different gigs
    // must surface 2 banners, not collapse into a single aggregate one.
    // Freshest activity (by that gig's own most recent applicant notif) first.
    final gigs = [..._pendingGigs]
      ..sort((a, b) {
        final aTs =
            (_mostRecentNotifFor(a['id'] as String)?['createdAt'] as Timestamp?)
                ?.toDate() ??
            DateTime(0);
        final bTs =
            (_mostRecentNotifFor(b['id'] as String)?['createdAt'] as Timestamp?)
                ?.toDate() ??
            DateTime(0);
        return bTs.compareTo(aTs);
      });

    return Column(
      children: [
        for (var i = 0; i < gigs.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          _buildBanner(gigs[i]),
        ],
      ],
    );
  }

  Widget _buildBanner(Map<String, dynamic> gig) {
    final gigId = gig['id'] as String;
    final applicants = gig['applicants'] as List;
    final applicantCount = applicants.length;
    final notif = _mostRecentNotifFor(gigId);
    final mostRecentTs = (notif?['createdAt'] as Timestamp?)?.toDate();
    final applicantName =
        notif?['workerName'] as String? ??
        (applicants.isNotEmpty
            ? (applicants.last as Map<String, dynamic>)['workerName']
                      as String? ??
                  'A worker'
            : 'A worker');
    final gigTitle = gig['title'] as String? ?? 'your gig';

    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: _kBannerBg,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: _kBannerBorder),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 13,
            backgroundColor: _kAvatarBlue,
            child: Text(
              applicantName.isNotEmpty ? applicantName[0].toUpperCase() : '?',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$applicantCount ${applicantCount == 1 ? 'worker' : 'workers'} interested',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _kBannerTitle,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  mostRecentTs != null
                      ? '$gigTitle · ${_timeAgo(mostRecentTs)}'
                      : gigTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _kBannerSub, fontSize: 10.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            height: 30,
            child: ElevatedButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) =>
                        GigDetailSheet(gigId: gigId, gigType: 'open'),
                  ),
                );
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: _kGoldDark,
                foregroundColor: Colors.white,
                elevation: 0,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(15),
                ),
              ),
              child: const Text(
                'Review',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Gig Type Card
// ─────────────────────────────────────────────────────────────────────────────
class _GigTypeCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final String example;
  final IconData icon;
  final Color accentColor;
  final String badge;
  final Color badgeColor;
  final VoidCallback? onTap;

  const _GigTypeCard({
    required this.title,
    required this.subtitle,
    required this.example,
    required this.icon,
    required this.accentColor,
    required this.badge,
    required this.badgeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final cardColor = Theme.of(context).cardColor;
    final borderColor = Theme.of(context).dividerColor;
    final titleColor = Theme.of(context).colorScheme.onSurface;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: enabled ? accentColor.withValues(alpha: 0.08) : cardColor,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: enabled ? accentColor.withValues(alpha: 0.5) : borderColor,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 50,
              height: 50,
              decoration: BoxDecoration(
                color: accentColor.withValues(alpha: enabled ? 0.18 : 0.08),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                icon,
                color: enabled
                    ? accentColor
                    : accentColor.withValues(alpha: 0.4),
                size: 26,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: enabled
                              ? titleColor
                              : titleColor.withValues(alpha: 0.4),
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: badgeColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: badgeColor.withValues(alpha: 0.4),
                          ),
                        ),
                        child: Text(
                          badge,
                          style: TextStyle(
                            color: badgeColor,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.8,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: enabled ? kSub : kSub.withValues(alpha: 0.5),
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    example,
                    style: TextStyle(
                      color: enabled
                          ? accentColor.withValues(alpha: 0.7)
                          : kSub.withValues(alpha: 0.3),
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            if (enabled)
              Icon(
                Icons.arrow_forward_ios_rounded,
                color: accentColor.withValues(alpha: 0.6),
                size: 16,
              ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Gig Area Preview — 5 most recent across all types
// ─────────────────────────────────────────────────────────────────────────────
// ─────────────────────────────────────────────────────────────────────────────
//  Active Gigs — the host's gigs currently underway (worker en route, on
//  the job, wrapping up, or awaiting payout). Shown above "Your Gigs" so a
//  host with something in-flight sees it first. Renders nothing at all
//  (no header either) once loaded if there's nothing active, so it never
//  shows an empty state on top of the full list right below it.
// ─────────────────────────────────────────────────────────────────────────────
class _ActiveGigsSection extends StatefulWidget {
  final String uid;
  final int animationGeneration;
  const _ActiveGigsSection({required this.uid, this.animationGeneration = 0});

  @override
  State<_ActiveGigsSection> createState() => _ActiveGigsSectionState();
}

class _ActiveGigsSectionState extends State<_ActiveGigsSection> {
  List<Map<String, dynamic>> _quick = [], _open = [], _offered = [];
  bool _loading = true;
  StreamSubscription? _quickSub, _openSub, _offeredSub;

  @override
  void initState() {
    super.initState();
    if (widget.uid.isEmpty) return;
    final db = FirebaseFirestore.instance;
    void onErr(Object e) {
      if (FirebaseAuth.instance.currentUser == null) return;
      debugPrint('[_ActiveGigsSection] stream error: $e');
    }

    // Same query shape as _GigPreviewList (hostId + orderBy only, no status
    // filter) so this doesn't need its own hostId+status composite index —
    // active-ness is filtered client-side in `_active` below instead.
    _quickSub = db
        .collection('quick_gigs')
        .where('hostId', isEqualTo: widget.uid)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .listen(
          (s) => setState(() {
            _quick = s.docs.map((d) {
              final m = Map<String, dynamic>.from(d.data());
              m['gigType'] = m['gigType'] ?? 'quick';
              m['docId'] = d.id;
              return m;
            }).toList();
            _loading = false;
          }),
          onError: onErr,
        );

    _openSub = db
        .collection('open_gigs')
        .where('hostId', isEqualTo: widget.uid)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .listen(
          (s) => setState(() {
            _open = s.docs.map((d) {
              final m = Map<String, dynamic>.from(d.data());
              m['gigType'] = m['gigType'] ?? 'open';
              m['docId'] = d.id;
              return m;
            }).toList();
            _loading = false;
          }),
          onError: onErr,
        );

    _offeredSub = db
        .collection('offered_gigs')
        .where('hostId', isEqualTo: widget.uid)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .listen(
          (s) => setState(() {
            _offered = s.docs.map((d) {
              final m = Map<String, dynamic>.from(d.data());
              m['gigType'] = m['gigType'] ?? 'offered';
              m['docId'] = d.id;
              return m;
            }).toList();
            _loading = false;
          }),
          onError: onErr,
        );
  }

  @override
  void dispose() {
    _quickSub?.cancel();
    _openSub?.cancel();
    _offeredSub?.cancel();
    super.dispose();
  }

  List<Map<String, dynamic>> get _active {
    final all = [..._quick, ..._open, ..._offered].where((d) {
      final s = d['status'] as String? ?? '';
      return kHostActiveGigStatuses.contains(s);
    }).toList();
    all.sort((a, b) {
      final aTs = a['createdAt'] as Timestamp?;
      final bTs = b['createdAt'] as Timestamp?;
      if (aTs == null || bTs == null) return 0;
      return bTs.toDate().compareTo(aTs.toDate());
    });
    return all;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const SizedBox.shrink();

    final active = _active;
    if (active.isEmpty) return const SizedBox.shrink();

    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          EntranceAnimation(
            key: ValueKey('active-gigs-${widget.animationGeneration}'),
            type: EntranceAnimationType.fadeInSlideUp,
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: const BoxDecoration(
                    color: Color(0xFF2E9E6B),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  'Active Gigs',
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          ...active.asMap().entries.map(
            (entry) => EntranceAnimation(
              key: ValueKey(
                'active-gig-${entry.key}-${widget.animationGeneration}',
              ),
              type: EntranceAnimationType.fadeInSlideUp,
              delay: Duration(milliseconds: entry.key * 40),
              child: HostGigCard(data: entry.value, showActions: false),
            ),
          ),
        ],
      ),
    );
  }
}

class _GigPreviewList extends StatefulWidget {
  final String uid;
  final int animationGeneration;
  const _GigPreviewList({required this.uid, this.animationGeneration = 0});

  @override
  State<_GigPreviewList> createState() => _GigPreviewListState();
}

class _GigPreviewListState extends State<_GigPreviewList> {
  List<Map<String, dynamic>> _quick = [], _open = [], _offered = [];
  bool _loading = true;
  StreamSubscription? _quickSub, _openSub, _offeredSub;

  @override
  void initState() {
    super.initState();
    if (widget.uid.isEmpty) return;
    final db = FirebaseFirestore.instance;
    void onErr(Object e) {
      if (FirebaseAuth.instance.currentUser == null) return;
      debugPrint('[_GigPreviewList] stream error: $e');
    }

    _quickSub = db
        .collection('quick_gigs')
        .where('hostId', isEqualTo: widget.uid)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .listen(
          (s) => setState(() {
            _quick = s.docs.map((d) {
              final m = Map<String, dynamic>.from(d.data());
              m['gigType'] = m['gigType'] ?? 'quick';
              m['docId'] = d.id;
              return m;
            }).toList();
            _loading = false;
          }),
          onError: onErr,
        );

    _openSub = db
        .collection('open_gigs')
        .where('hostId', isEqualTo: widget.uid)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .listen(
          (s) => setState(() {
            _open = s.docs.map((d) {
              final m = Map<String, dynamic>.from(d.data());
              m['gigType'] = m['gigType'] ?? 'open';
              m['docId'] = d.id;
              return m;
            }).toList();
            _loading = false;
          }),
          onError: onErr,
        );

    _offeredSub = db
        .collection('offered_gigs')
        .where('hostId', isEqualTo: widget.uid)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .listen(
          (s) => setState(() {
            _offered = s.docs.map((d) {
              final m = Map<String, dynamic>.from(d.data());
              m['gigType'] = m['gigType'] ?? 'offered';
              m['docId'] = d.id;
              return m;
            }).toList();
            _loading = false;
          }),
          onError: onErr,
        );
  }

  @override
  void dispose() {
    _quickSub?.cancel();
    _openSub?.cancel();
    _offeredSub?.cancel();
    super.dispose();
  }

  List<Map<String, dynamic>> get _latest {
    final all = [..._quick, ..._open, ..._offered].where((d) {
      final s = d['status'] as String? ?? '';
      return s != 'cancelled' && s != 'completed';
    }).toList();
    all.sort((a, b) {
      final aTs = a['createdAt'] as Timestamp?;
      final bTs = b['createdAt'] as Timestamp?;
      if (aTs == null || bTs == null) return 0;
      return bTs.toDate().compareTo(aTs.toDate());
    });
    return all.take(5).toList();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const SkeletonCards(count: 3, padding: EdgeInsets.zero);
    }

    final preview = _latest;

    if (preview.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Column(
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: kAmber.withValues(alpha: 0.08),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.inbox_outlined, color: kAmber, size: 30),
            ),
            const SizedBox(height: 16),
            Text(
              'No gigs posted yet',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Use the post options above to create a gig.',
              textAlign: TextAlign.center,
              style: TextStyle(color: kSub, fontSize: 13),
            ),
          ],
        ),
      );
    }

    return Column(
      children: preview
          .asMap()
          .entries
          .map(
            (entry) => EntranceAnimation(
              key: ValueKey(
                'gig-preview-${entry.key}-${widget.animationGeneration}',
              ),
              type: EntranceAnimationType.fadeInSlideUp,
              delay: Duration(milliseconds: entry.key * 40),
              child: HostGigCard(data: entry.value, showActions: false),
            ),
          )
          .toList(),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Worker Data
// ─────────────────────────────────────────────────────────────────────────────
class _WorkerData {
  final String id;
  final String name;
  final String skill;
  final LatLng position;
  final String photoUrl;
  final RatingSummary summary;

  _WorkerData({
    required this.id,
    required this.name,
    required this.skill,
    required this.position,
    this.photoUrl = '',
    this.summary = RatingSummary.empty,
  });
}

// ─────────────────────────────────────────────────────────────────────────────
//  Worker Map Section
// ─────────────────────────────────────────────────────────────────────────────
class _WorkerCluster {
  final LatLng center;
  final int count;
  final _WorkerData? singleWorker;
  final List<_WorkerData> workers;

  const _WorkerCluster({
    required this.center,
    required this.count,
    required this.workers,
    this.singleWorker,
  });
}

class _WorkerMapSection extends StatefulWidget {
  final String hostName;
  const _WorkerMapSection({super.key, required this.hostName});

  @override
  State<_WorkerMapSection> createState() => _WorkerMapSectionState();
}

class _WorkerMapSectionState extends State<_WorkerMapSection> {
  // Last resolved host location, kept for the life of the app so reopening
  // this map (a new State instance) can seed straight to it instead of
  // flashing the Manila default while a fresh GPS fix is fetched.
  static LatLng? _lastKnownHostLocation;

  GoogleMapController? _googleMapController;
  bool _useGoogleMaps = true;
  final _osmController = fm.MapController();
  bool _osmMapReady = false;
  double _zoom = 12.0;
  LatLng? _myLocation;
  // All online + available workers with a location, unfiltered by distance.
  List<_WorkerData> _allWorkers = [];
  // Cached result of filtering _allWorkers to within range of _myLocation —
  // recomputed only when either input changes (see _recomputeVisibleWorkers),
  // NOT on every read. _buildClusters()'s nested loop indexes into this list
  // many times per build; if this were a getter re-filtering from scratch on
  // every access (as it briefly was), that nested-loop access pattern turns
  // an O(n) filter into effectively O(n^3) and stalls the main thread badly
  // enough to crash the app on a device with more than a handful of workers.
  List<_WorkerData> _workers = [];
  StreamSubscription? _workerSub;
  BuildContext? _context;
  // Generic "W" fallback shown before a worker's own photo icon has loaded,
  // and for workers without a photoUrl at all.
  BitmapDescriptor? _blueCircleIcon;
  // Per-worker profile-photo marker icons, keyed by worker id — built lazily
  // (see _ensureWorkerAvatarIcons/_loadWorkerPhotoIcon) so the map doesn't
  // block on fetching every online worker's photo up front.
  final Map<String, BitmapDescriptor> _workerAvatarIcons = {};
  final Set<String> _fetchingAvatarFor = {};
  // Separate controller for the full-screen map route (a distinct GoogleMap
  // widget instance from the inline preview's, so each needs its own).
  GoogleMapController? _fullScreenGoogleMapController;
  // Bumped whenever live map data changes so the full-screen route (pushed
  // via Navigator, so outside this State's own rebuild scope) can rebuild
  // via ValueListenableBuilder without duplicating the worker/location
  // subscriptions that already live in this State.
  final ValueNotifier<int> _fullScreenTick = ValueNotifier(0);

  // Set when nobody is within range and _workers holds the nearest online
  // workers instead (distance to the closest one).
  double? _nearestFallbackM;

  // Workers within range of the host (10 mi US / 10 km elsewhere — see
  // _workerRangeMeters). If nobody is that close, the nearest
  // _kNearestWorkersCount online workers instead. Falls back to the
  // unfiltered list while the host's own location hasn't resolved yet, so
  // the map isn't empty just because location permission/fix is pending.
  void _recomputeVisibleWorkers() {
    final loc = _myLocation;
    final wasFallback = _nearestFallbackM != null;
    _nearestFallbackM = null;
    if (loc == null) {
      _workers = _allWorkers;
      return;
    }
    double dist(_WorkerData w) => Geolocator.distanceBetween(
      loc.latitude,
      loc.longitude,
      w.position.latitude,
      w.position.longitude,
    );
    final range = _workerRangeMeters();
    final inRange = _allWorkers.where((w) => dist(w) <= range).toList();
    if (inRange.isNotEmpty || _allWorkers.isEmpty) {
      _workers = inRange;
      return;
    }
    final byDistance = [..._allWorkers]..sort((a, b) => dist(a).compareTo(dist(b)));
    _workers = byDistance.take(_kNearestWorkersCount).toList();
    _nearestFallbackM = dist(_workers.first);
    // First time falling back: pan out so the nearest workers are on screen.
    if (!wasFallback) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showNearestWorkersOnMap();
      });
    }
  }

  void _onRegionChanged() {
    if (!mounted) return;
    setState(_recomputeVisibleWorkers);
    _fullScreenTick.value++;
  }

  // Fit the host and the nearest worker on the map.
  void _showNearestWorkersOnMap() {
    final me = _myLocation;
    if (me == null || _workers.isEmpty) return;
    final w = _workers.first.position;
    final south = me.latitude < w.latitude ? me.latitude : w.latitude;
    final north = me.latitude < w.latitude ? w.latitude : me.latitude;
    final west = me.longitude < w.longitude ? me.longitude : w.longitude;
    final east = me.longitude < w.longitude ? w.longitude : me.longitude;
    if (_useGoogleMaps) {
      final bounds = LatLngBounds(southwest: LatLng(south, west), northeast: LatLng(north, east));
      _googleMapController?.animateCamera(CameraUpdate.newLatLngBounds(bounds, 60));
      _fullScreenGoogleMapController?.animateCamera(CameraUpdate.newLatLngBounds(bounds, 60));
    } else if (_osmMapReady) {
      _osmController.fitCamera(
        fm.CameraFit.bounds(
          bounds: fm.LatLngBounds(ll.LatLng(south, west), ll.LatLng(north, east)),
          padding: const EdgeInsets.all(60),
        ),
      );
    }
  }

  late final CurrentUserProvider _userProvider;

  _WorkersViewMode _viewMode = _WorkersViewMode.both;
  bool get _showsMap => _viewMode != _WorkersViewMode.list;

  Future<void> _loadSavedViewMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_kWorkersViewModePrefKey);
      final mode = _WorkersViewMode.values.where((m) => m.name == saved).firstOrNull;
      if (mode != null && mode != _viewMode && mounted) {
        setState(() => _viewMode = mode);
      }
    } catch (_) {}
  }

  void _setViewMode(_WorkersViewMode mode) {
    if (mode == _viewMode) return;
    setState(() {
      _viewMode = mode;
      // List only: the map widget goes away, so drop its controller — it's
      // recreated (onMapCreated / onMapReady) when the map comes back.
      if (mode == _WorkersViewMode.list) {
        _googleMapController = null;
        _osmMapReady = false;
      }
    });
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setString(_kWorkersViewModePrefKey, mode.name))
        .catchError((_) => false);
  }

  Widget _buildViewModeToggle() {
    Widget segment(_WorkersViewMode mode, String label) {
      final active = _viewMode == mode;
      return Expanded(
        child: Semantics(
          button: true,
          selected: active,
          child: GestureDetector(
            onTap: () => _setViewMode(mode),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: active ? kGold : Colors.transparent,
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
          ),
        ),
      );
    }

    return Container(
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
          segment(_WorkersViewMode.both, 'Both'),
          segment(_WorkersViewMode.map, 'Map'),
          segment(_WorkersViewMode.list, 'List'),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _loadSavedViewMode();
    _userProvider = context.read<CurrentUserProvider>();
    _myLocation =
        (_userProvider.lastLat != null && _userProvider.lastLng != null)
        ? LatLng(_userProvider.lastLat!, _userProvider.lastLng!)
        : _lastKnownHostLocation;
    // Login/restore kicks off the GPS fetch that feeds the provider's cached
    // location WITHOUT awaiting it, so this screen routinely finishes
    // mounting (the read above) before that fetch lands — the provider only
    // has a value already on a second+ visit within the same app process.
    // Listening picks up the first-visit case too, once it arrives.
    _userProvider.addListener(_onProviderLocationChanged);
    DistanceUnits.region.addListener(_onRegionChanged);
    DistanceUnits.ensure(context);
    _initMap();
    _startWorkersSub();
    _loadBlueCircleIcon();
  }

  void _onProviderLocationChanged() {
    if (!mounted || _myLocation != null) return;
    final lat = _userProvider.lastLat;
    final lng = _userProvider.lastLng;
    if (lat == null || lng == null) return;
    final loc = LatLng(lat, lng);
    setState(() {
      _myLocation = loc;
      _recomputeVisibleWorkers();
    });
    _lastKnownHostLocation = loc;
    _fullScreenTick.value++;
    if (_useGoogleMaps) {
      _googleMapController?.animateCamera(
        CameraUpdate.newLatLngZoom(loc, 14.0),
      );
      _fullScreenGoogleMapController?.animateCamera(
        CameraUpdate.newLatLngZoom(loc, 14.0),
      );
    } else if (_osmMapReady) {
      _osmController.move(ll.LatLng(loc.latitude, loc.longitude), 14.0);
    }
  }

  // Draws a fixed-size blue circle with a "W" letter (blue fill, white
  // ring) at runtime — the fallback shown for a worker pin until that
  // worker's own profile-photo icon has loaded (or permanently, if they have
  // no photo). There's no built-in circular hue for the default teardrop
  // marker, and a `Circle` overlay is sized in real-world meters so it'd
  // shrink/grow with zoom instead of staying a consistent marker size.
  Future<void> _loadBlueCircleIcon() async {
    const double size = 88;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    const center = Offset(size / 2, size / 2);
    const radius = size / 2 - 6;
    canvas.drawCircle(center, radius, Paint()..color = _kAvatarBlue);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5,
    );
    final pb =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(
              textAlign: TextAlign.center,
              fontWeight: FontWeight.bold,
              fontSize: radius,
            ),
          )
          ..pushStyle(
            ui.TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: radius,
            ),
          )
          ..addText('W');
    final paragraph = pb.build()
      ..layout(const ui.ParagraphConstraints(width: size));
    canvas.drawParagraph(
      paragraph,
      Offset(0, center.dy - paragraph.height / 2),
    );
    final picture = recorder.endRecording();
    final img = await picture.toImage(size.toInt(), size.toInt());
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null || !mounted) return;
    setState(() {
      _blueCircleIcon = BitmapDescriptor.bytes(
        bytes.buffer.asUint8List(),
        width: 20,
        height: 20,
      );
    });
  }

  // Kicks off a photo fetch for every worker with a photoUrl that doesn't
  // have a cached (or in-flight) marker icon yet. Fire-and-forget by design —
  // each call independently updates _workerAvatarIcons and setState()s once
  // it resolves, so markers upgrade from the "W" fallback to the real photo
  // as fetches complete rather than blocking the map on all of them at once.
  void _ensureWorkerAvatarIcons(List<_WorkerData> workers) {
    for (final w in workers) {
      if (w.photoUrl.isEmpty) continue;
      if (_workerAvatarIcons.containsKey(w.id)) continue;
      if (_fetchingAvatarFor.contains(w.id)) continue;
      _fetchingAvatarFor.add(w.id);
      _loadWorkerPhotoIcon(w);
    }
  }

  Future<void> _loadWorkerPhotoIcon(_WorkerData worker) async {
    const double size = 64;
    const double border = 4;
    const double radius = size / 2 - border;
    const center = Offset(size / 2, size / 2);

    ui.Image? photo;
    try {
      final res = await http.get(Uri.parse(worker.photoUrl));
      if (res.statusCode == 200) {
        final codec = await ui.instantiateImageCodec(
          res.bodyBytes,
          targetWidth: size.toInt(),
        );
        final frame = await codec.getNextFrame();
        photo = frame.image;
      }
    } catch (_) {}

    _fetchingAvatarFor.remove(worker.id);
    if (photo == null || !mounted) return;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawCircle(center, size / 2, Paint()..color = Colors.white);
    canvas.save();
    canvas.clipPath(
      Path()..addOval(Rect.fromCircle(center: center, radius: radius)),
    );
    paintImage(
      canvas: canvas,
      rect: Rect.fromCircle(center: center, radius: radius),
      image: photo,
      fit: BoxFit.cover,
    );
    canvas.restore();

    final picture = recorder.endRecording();
    final img = await picture.toImage(size.toInt(), size.toInt());
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null || !mounted) return;
    setState(() {
      _workerAvatarIcons[worker.id] = BitmapDescriptor.bytes(
        bytes.buffer.asUint8List(),
        width: 20,
        height: 20,
      );
    });
    _fullScreenTick.value++;
  }

  Future<void> _initMap() async {
    final hasGms = await GmsAvailability.isAvailable;
    if (mounted) setState(() => _useGoogleMaps = hasGms);
    _fetchAndCenterMap();
  }

  // OSM-path equivalent of the "W" fallback baked into _blueCircleIcon for
  // Google Maps — shown while a worker's photo loads, or if they have none.
  static Widget _workerFallbackAvatar() => Container(
    color: _kAvatarBlue,
    alignment: Alignment.center,
    child: const Text(
      'W',
      style: TextStyle(
        color: Colors.white,
        fontSize: 10,
        fontWeight: FontWeight.bold,
      ),
    ),
  );

  @override
  void dispose() {
    _userProvider.removeListener(_onProviderLocationChanged);
    DistanceUnits.region.removeListener(_onRegionChanged);
    _workerSub?.cancel();
    _googleMapController?.dispose();
    _fullScreenGoogleMapController?.dispose();
    _osmController.dispose();
    _fullScreenTick.dispose();
    super.dispose();
  }

  Future<void> _fetchAndCenterMap() async {
    try {
      bool enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) return;
      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever)
        return;

      // Cheap, cached fix first so the map can jump straight to roughly the
      // right place instead of sitting on the Manila default while the slow
      // high-accuracy fix below is still resolving.
      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null && mounted && _myLocation == null) {
        final quickLoc = LatLng(lastKnown.latitude, lastKnown.longitude);
        setState(() {
          _myLocation = quickLoc;
          _recomputeVisibleWorkers();
        });
        _lastKnownHostLocation = quickLoc;
        context.read<CurrentUserProvider>().setLastLocation(
          quickLoc.latitude,
          quickLoc.longitude,
        );
        _fullScreenTick.value++;
        if (_useGoogleMaps) {
          _googleMapController?.animateCamera(
            CameraUpdate.newLatLngZoom(quickLoc, 14.0),
          );
          _fullScreenGoogleMapController?.animateCamera(
            CameraUpdate.newLatLngZoom(quickLoc, 14.0),
          );
        } else if (_osmMapReady) {
          _osmController.move(
            ll.LatLng(quickLoc.latitude, quickLoc.longitude),
            14.0,
          );
        }
      }

      final pos = await currentPositionOrLastKnown();
      if (!mounted) return;
      final loc = LatLng(pos.latitude, pos.longitude);
      setState(() {
        _myLocation = loc;
        _recomputeVisibleWorkers();
      });
      _lastKnownHostLocation = loc;
      context.read<CurrentUserProvider>().setLastLocation(
        loc.latitude,
        loc.longitude,
      );
      _fullScreenTick.value++;
      _ensureWorkerAvatarIcons(_workers);
      if (_useGoogleMaps) {
        _googleMapController?.animateCamera(
          CameraUpdate.newLatLngZoom(loc, 14.0),
        );
        _fullScreenGoogleMapController?.animateCamera(
          CameraUpdate.newLatLngZoom(loc, 14.0),
        );
      } else if (_osmMapReady) {
        _osmController.move(ll.LatLng(loc.latitude, loc.longitude), 14.0);
      }
    } catch (_) {}
  }

  void _startWorkersSub() {
    final myUid = FirebaseAuth.instance.currentUser?.uid;
    if (myUid == null) return;
    _workerSub = FirebaseFirestore.instance
        .collection('users')
        .where('isOnline', isEqualTo: true)
        .snapshots()
        .listen(
          (snap) {
            // Exclude the host's own doc — a host account that's also gone online
            // as a worker before (common on a shared test account) would otherwise
            // show up as a worker pin right on top of the host's own location dot.
            final workers = snap.docs
                .where(
                  (d) => d.id != myUid && d.data()['availableForGigs'] == true,
                )
                .map((d) {
                  final data = d.data();
                  final geo = data['location'] as GeoPoint?;
                  if (geo == null) return null;
                  final skills =
                      (data['skills'] as List?)?.cast<String>() ?? [];
                  return _WorkerData(
                    id: d.id,
                    name: data['name'] as String? ?? 'Worker',
                    skill: skills.isNotEmpty ? skills.first : 'General',
                    position: LatLng(geo.latitude, geo.longitude),
                    photoUrl: data['photoUrl'] as String? ?? '',
                    summary: RatingSummary.fromUserData(data, RateeRole.worker),
                  );
                })
                .whereType<_WorkerData>()
                .toList();
            if (mounted) {
              setState(() {
                _allWorkers = workers;
                _recomputeVisibleWorkers();
              });
              _fullScreenTick.value++;
              _ensureWorkerAvatarIcons(_workers);
            }
          },
          onError: (e) {
            if (FirebaseAuth.instance.currentUser == null) return;
            debugPrint('[_WorkerMapSection] stream error: $e');
          },
        );
  }

  // Cluster radius in metres shrinks as zoom increases
  static double _clusterRadius(double zoom) {
    if (zoom >= 15) return 20.0;
    if (zoom >= 14) return 60.0;
    if (zoom >= 13) return 200.0;
    if (zoom >= 12) return 600.0;
    if (zoom >= 11) return 1800.0;
    if (zoom >= 10) return 5000.0;
    return 15000.0;
  }

  List<_WorkerCluster> _buildClusters() {
    final radiusM = _clusterRadius(_zoom);
    final assigned = List.filled(_workers.length, false);
    final clusters = <_WorkerCluster>[];

    for (int i = 0; i < _workers.length; i++) {
      if (assigned[i]) continue;
      assigned[i] = true;
      final group = [_workers[i]];

      for (int j = i + 1; j < _workers.length; j++) {
        if (assigned[j]) continue;
        final dist = Geolocator.distanceBetween(
          _workers[i].position.latitude,
          _workers[i].position.longitude,
          _workers[j].position.latitude,
          _workers[j].position.longitude,
        );
        if (dist <= radiusM) {
          assigned[j] = true;
          group.add(_workers[j]);
        }
      }

      final avgLat =
          group.fold(0.0, (s, w) => s + w.position.latitude) / group.length;
      final avgLng =
          group.fold(0.0, (s, w) => s + w.position.longitude) / group.length;
      clusters.add(
        _WorkerCluster(
          center: LatLng(avgLat, avgLng),
          count: group.length,
          workers: group,
          singleWorker: group.length == 1 ? group.first : null,
        ),
      );
    }
    return clusters;
  }

  // Worker locations are saved rounded to ~1 km (GigLocationPrivacy), so
  // each lone worker also gets a soft 1 km circle: the pin is only roughly
  // where they are. Clusters keep their plain count pin.
  static const double _kWorkerAreaRadiusM = 1000;

  Set<Circle> _buildWorkerAreas() {
    return {
      for (final cluster in _buildClusters())
        if (cluster.count == 1 && cluster.singleWorker != null)
          Circle(
            circleId: CircleId('area_${cluster.singleWorker!.id}'),
            center: cluster.center,
            radius: _kWorkerAreaRadiusM,
            fillColor: kBlue.withValues(alpha: 0.10),
            strokeColor: kBlue.withValues(alpha: 0.45),
            strokeWidth: 1,
          ),
    };
  }

  Set<Marker> _buildMarkers() {
    final ctx = _context;
    final clusters = _buildClusters();
    return clusters.map((cluster) {
      if (cluster.count == 1 && cluster.singleWorker != null) {
        final worker = cluster.singleWorker!;
        return Marker(
          markerId: MarkerId('worker_${worker.id}'),
          position: cluster.center,
          icon:
              _workerAvatarIcons[worker.id] ??
              _blueCircleIcon ??
              BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
          onTap: ctx != null ? () => _showWorkerSheet(ctx, worker) : null,
        );
      }
      // Cluster marker — use yellow/amber hue
      return Marker(
        markerId: MarkerId(
          'cluster_${cluster.center.latitude}_${cluster.center.longitude}',
        ),
        position: cluster.center,
        icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueYellow),
        onTap: ctx != null ? () => _showWorkerList(ctx, cluster.workers) : null,
      );
    }).toSet();
  }

  Widget _buildOsmMap({bool interactive = true}) {
    final ctx = _context;
    final clusters = _buildClusters();
    final osmMarkers = <fm.Marker>[];
    for (final cluster in clusters) {
      if (cluster.count == 1 && cluster.singleWorker != null) {
        final worker = cluster.singleWorker!;
        osmMarkers.add(
          fm.Marker(
            point: ll.LatLng(cluster.center.latitude, cluster.center.longitude),
            width: 20,
            height: 20,
            child: GestureDetector(
              onTap: ctx != null ? () => _showWorkerSheet(ctx, worker) : null,
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 1.5),
                  boxShadow: const [
                    BoxShadow(color: Colors.black26, blurRadius: 4),
                  ],
                ),
                child: ClipOval(
                  child: worker.photoUrl.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: worker.photoUrl,
                          fit: BoxFit.cover,
                          placeholder: (_, _) => _workerFallbackAvatar(),
                          errorWidget: (_, _, _) => _workerFallbackAvatar(),
                        )
                      : _workerFallbackAvatar(),
                ),
              ),
            ),
          ),
        );
      } else {
        osmMarkers.add(
          fm.Marker(
            point: ll.LatLng(cluster.center.latitude, cluster.center.longitude),
            width: 36,
            height: 36,
            child: GestureDetector(
              onTap: ctx != null
                  ? () => _showWorkerList(ctx, cluster.workers)
                  : null,
              child: Container(
                decoration: BoxDecoration(
                  color: kAmber,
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
                      color: Colors.black,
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
          point: ll.LatLng(_myLocation!.latitude, _myLocation!.longitude),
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
              Icons.my_location_rounded,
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
        initialCenter: _myLocation != null
            ? ll.LatLng(_myLocation!.latitude, _myLocation!.longitude)
            : const ll.LatLng(14.5995, 120.9842),
        initialZoom: _zoom,
        // Dashboard preview: no dragging/zooming (the page scrolls instead).
        interactionOptions: interactive
            ? const fm.InteractionOptions()
            : const fm.InteractionOptions(flags: fm.InteractiveFlag.none),
        onMapReady: () {
          if (mounted) setState(() => _osmMapReady = true);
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
            for (final cluster in clusters)
              if (cluster.count == 1 && cluster.singleWorker != null)
                fm.CircleMarker(
                  point: ll.LatLng(
                    cluster.center.latitude,
                    cluster.center.longitude,
                  ),
                  radius: _kWorkerAreaRadiusM,
                  useRadiusInMeter: true,
                  color: kBlue.withValues(alpha: 0.10),
                  borderColor: kBlue.withValues(alpha: 0.45),
                  borderStrokeWidth: 1,
                ),
          ],
        ),
        fm.MarkerLayer(markers: osmMarkers),
      ],
    );
  }

  Future<({int completedGigs, bool isFavorite})> _fetchWorkerSheetData(
    String workerId,
  ) async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    // The 3 gig-type counts and the host's favorites, all at once.
    final (counts, hostDoc) = await (
      BatchReads.completedGigCounts([workerId]),
      FirebaseFirestore.instance.collection('users').doc(uid).get(),
    ).wait;
    final count = counts[workerId] ?? 0;
    final favIds =
        (hostDoc.data()?['favoriteWorkerIds'] as List?)?.cast<String>() ?? [];
    return (completedGigs: count, isFavorite: favIds.contains(workerId));
  }

  void _showWorkerSheet(BuildContext context, _WorkerData worker) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final cardColor = Theme.of(ctx).cardColor;
        final onSurface = Theme.of(ctx).colorScheme.onSurface;
        final borderColor = Theme.of(ctx).dividerColor;
        return FutureBuilder<({int completedGigs, bool isFavorite})>(
          future: _fetchWorkerSheetData(worker.id),
          builder: (_, snap) {
            final completed = snap.data?.completedGigs ?? 0;
            final isFavorite = snap.data?.isFavorite ?? false;
            final loaded = snap.connectionState == ConnectionState.done;
            return Container(
              margin: const EdgeInsets.all(16),
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
              decoration: BoxDecoration(
                color: cardColor,
                borderRadius: BorderRadius.circular(24),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircleAvatar(
                    radius: 32,
                    backgroundColor: kBlue.withValues(alpha: 0.15),
                    backgroundImage: worker.photoUrl.isNotEmpty
                        ? CachedNetworkImageProvider(worker.photoUrl)
                        : null,
                    child: worker.photoUrl.isEmpty
                        ? const Icon(Icons.person, color: kBlue, size: 30)
                        : null,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    worker.name,
                    style: TextStyle(
                      color: onSurface,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    worker.skill,
                    style: TextStyle(color: kSub, fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: Color(0xFF22C55E),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Text(
                        'Online now',
                        style: TextStyle(
                          color: Color(0xFF22C55E),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      vertical: 12,
                      horizontal: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: borderColor),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _StatCell(
                          icon: Icons.star_rounded,
                          iconColor: Colors.amber,
                          value: worker.summary.shortLabel,
                          label: worker.summary.hasRatings
                              ? 'Rating (${worker.summary.count})'
                              : 'No ratings yet',
                        ),
                        Container(width: 1, height: 36, color: borderColor),
                        _StatCell(
                          icon: Icons.check_circle_rounded,
                          iconColor: const Color(0xFF10B981),
                          value: loaded ? '$completed' : '—',
                          label: 'Gigs Done',
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (loaded && isFavorite)
                    SizedBox(
                      width: double.infinity,
                      height: 46,
                      child: ElevatedButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => PostOfferedGigScreen(
                                hostName: widget.hostName,
                                preselectedWorkerId: worker.id,
                                preselectedWorkerName: worker.name,
                              ),
                            ),
                          );
                        },
                        icon: const Icon(Icons.send_rounded, size: 16),
                        label: const Text(
                          'Offer a Gig',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: kBlue,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                  if (loaded && !isFavorite)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        'Add this worker to your Favorites to offer a gig',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: kSub.withValues(alpha: 0.8),
                          fontSize: 12,
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                ],
              ),
            );
          },
        );
      },
    );
  }

  // Workers shown (in range, or the nearest ones), nearest first, with a
  // distance label when the host's location is known.
  ({List<_WorkerData> list, String Function(_WorkerData)? distanceOf}) _sortedWorkers() {
    final me = _myLocation;
    final list = [..._workers];
    if (me == null) return (list: list, distanceOf: null);
    double dist(_WorkerData w) =>
        Geolocator.distanceBetween(me.latitude, me.longitude, w.position.latitude, w.position.longitude);
    list.sort((a, b) => dist(a).compareTo(dist(b)));
    return (list: list, distanceOf: (w) => DistanceUnits.format(dist(w)));
  }

  void _offerTo(_WorkerData w) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PostOfferedGigScreen(
          hostName: widget.hostName,
          preselectedWorkerId: w.id,
          preselectedWorkerName: w.name,
        ),
      ),
    );
  }

  static const int _kInlineWorkers = 5;

  // "Online Workers" — under the map, above Your Gigs: the nearest few,
  // tap one to offer a gig; See more opens every nearby worker on a screen.
  // Both and List views: the 5 nearest, See more for everyone else.
  // [all] is the List view (no map above): no "Online Workers" title, and
  // the rows fade up.
  Widget _buildOnlineWorkersList(BuildContext context, {bool all = false}) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sorted = _sortedWorkers();
    final shown = sorted.list.take(_kInlineWorkers).toList();
    final range = DistanceUnits.formatKmRounded(DistanceUnits.toKm(10));
    final subtitle = sorted.list.isEmpty
        ? 'No one is online for gigs right now'
        : _nearestFallbackM != null
            ? 'None within $range — showing the nearest'
            : _myLocation == null
                ? 'Available for gigs'
                : 'Within $range of you · nearest first';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!all) ...[
                    Text(
                      'Online Workers',
                      style: TextStyle(color: onSurface, fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 2),
                  ],
                  Text(subtitle, style: TextStyle(color: kSub, fontSize: 11.5)),
                ],
              ),
            ),
            if (sorted.list.length > _kInlineWorkers)
              TextButton(
                onPressed: showWorkersInRangeList,
                child: Text(
                  'See more',
                  style: TextStyle(color: kGoldText, fontWeight: FontWeight.w700, fontSize: 13),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          decoration: BoxDecoration(
            color: Theme.of(context).cardColor,
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: shown.isEmpty
              ? Padding(
                  padding: EdgeInsets.symmetric(vertical: 20, horizontal: 12),
                  child: Text(
                    'Post a gig and workers will see it when they come online.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: kSub, fontSize: 12.5),
                  ),
                )
              : Column(
                  children: [
                    for (var i = 0; i < shown.length; i++) ...[
                      if (i > 0)
                        Divider(
                          height: 1,
                          color: isDark ? kBorder.withValues(alpha: 0.4) : Colors.grey.withValues(alpha: 0.12),
                        ),
                      // List view: fade up one after another (as on the
                      // Nearby workers screen); keyed by worker so live
                      // updates don't replay it.
                      if (all)
                        EntranceAnimation(
                          key: ValueKey('online-anim-${shown[i].id}'),
                          type: EntranceAnimationType.fadeInSlideUp,
                          delay: Duration(milliseconds: i < 10 ? i * 60 : 0),
                          child: _ClusterWorkerTile(
                            key: ValueKey('online-${shown[i].id}'),
                            w: shown[i],
                            distanceLabel: sorted.distanceOf?.call(shown[i]),
                            onOffer: () => _offerTo(shown[i]),
                          ),
                        )
                      else
                        _ClusterWorkerTile(
                          key: ValueKey('online-${shown[i].id}'),
                          w: shown[i],
                          distanceLabel: sorted.distanceOf?.call(shown[i]),
                          onOffer: () => _offerTo(shown[i]),
                        ),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  /// "See more": every nearby worker on its own screen, nearest first. Kept
  /// live through _fullScreenTick (bumped with every worker/location update
  /// here), so it needs no Firestore listener of its own.
  void showWorkersInRangeList() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ValueListenableBuilder<int>(
          valueListenable: _fullScreenTick,
          builder: (ctx, _, _) => _buildNearbyWorkersScreen(ctx),
        ),
      ),
    );
  }

  Widget _buildNearbyWorkersScreen(BuildContext ctx) {
    final onSurface = Theme.of(ctx).colorScheme.onSurface;
    final isDark = Theme.of(ctx).brightness == Brightness.dark;
    final sorted = _sortedWorkers();
    final list = sorted.list;
    final range = DistanceUnits.formatKmRounded(DistanceUnits.toKm(10));
    final subtitle = list.isEmpty
        ? 'No one is online for gigs right now'
        : _nearestFallbackM != null
            ? 'None within $range — showing the nearest ${list.length}'
            : '${list.length} ${list.length == 1 ? 'worker' : 'workers'} within $range · nearest first';
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Nearby workers',
              style: TextStyle(color: onSurface, fontSize: 17, fontWeight: FontWeight.bold),
            ),
            Text(subtitle, style: TextStyle(color: kSub, fontSize: 11.5)),
          ],
        ),
      ),
      body: list.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  'Post a gig and workers will see it when they come online.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: kSub, fontSize: 13),
                ),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              itemCount: list.length,
              separatorBuilder: (_, _) => Divider(
                height: 1,
                color: isDark ? kBorder.withValues(alpha: 0.4) : Colors.grey.withValues(alpha: 0.12),
              ),
              // Fade up one after another. Keyed by worker, so live updates
              // don't replay it for rows already shown; rows reached by
              // scrolling (past the first screen) come in without a wait.
              itemBuilder: (_, i) => EntranceAnimation(
                key: ValueKey('nearby-anim-${list[i].id}'),
                type: EntranceAnimationType.fadeInSlideUp,
                delay: Duration(milliseconds: i < 10 ? i * 60 : 0),
                child: _ClusterWorkerTile(
                  key: ValueKey('nearby-${list[i].id}'),
                  w: list[i],
                  distanceLabel: sorted.distanceOf?.call(list[i]),
                  onOffer: () => _offerTo(list[i]),
                ),
              ),
            ),
    );
  }

  void _showWorkerList(
    BuildContext context,
    List<_WorkerData> workers, {
    String? title,
    String? note,
    String Function(_WorkerData)? distanceOf,
  }) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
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
                        Icons.people_alt_outlined,
                        color: kAmber,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title ?? '${workers.length} Workers in this area',
                          style: TextStyle(
                            color: onSurface,
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          'Tap a worker to offer a gig',
                          style: TextStyle(color: kSub, fontSize: 11),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (note != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                  child: Row(
                    children: [
                      const Icon(Icons.near_me_rounded, color: kAmber, size: 16),
                      const SizedBox(width: 6),
                      Expanded(child: Text(note, style: TextStyle(color: kSub, fontSize: 12))),
                    ],
                  ),
                ),
              if (workers.isEmpty)
                Padding(
                  padding: EdgeInsets.fromLTRB(24, 24, 24, 12),
                  child: Text(
                    'No one is online for gigs right now. Post a gig and workers will see it when they come online.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: kSub, fontSize: 12.5),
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
                  itemCount: workers.length,
                  separatorBuilder: (_, i) => Divider(
                    height: 1,
                    color: isDark
                        ? kBorder.withValues(alpha: 0.4)
                        : Colors.grey.withValues(alpha: 0.1),
                  ),
                  itemBuilder: (_, i) {
                    final w = workers[i];
                    return _ClusterWorkerTile(
                      w: w,
                      distanceLabel: distanceOf?.call(w),
                      onOffer: () {
                        Navigator.pop(ctx);
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => PostOfferedGigScreen(
                              hostName: widget.hostName,
                              preselectedWorkerId: w.id,
                              preselectedWorkerName: w.name,
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // Pushes a full-screen route showing the same live map — back button/
  // gesture pops it naturally since it's a real route, and _fullScreenTick
  // (bumped alongside every existing worker/location setState in this
  // State) keeps it in sync without a second Firestore subscription.
  void _openFullScreen() {
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ValueListenableBuilder<int>(
          valueListenable: _fullScreenTick,
          builder: (_, _, _) => Scaffold(
            backgroundColor: Colors.black,
            body: SafeArea(child: _buildMapStack(isFullScreen: true)),
          ),
        ),
      ),
    );
  }

  void _closeFullScreen() {
    Navigator.of(context, rootNavigator: true).pop();
    _fullScreenGoogleMapController?.dispose();
    _fullScreenGoogleMapController = null;
  }

  Widget _buildMapStack({required bool isFullScreen}) {
    final borderColor = Theme.of(context).dividerColor;
    final height = isFullScreen ? MediaQuery.of(context).size.height : 280.0;
    final radius = isFullScreen ? 0.0 : 16.0;

    return Stack(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: Container(
            height: height,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              border: isFullScreen ? null : Border.all(color: borderColor),
            ),
            child: _useGoogleMaps
                ? GoogleMap(
                    style: Theme.of(context).brightness == Brightness.dark
                        ? kDarkMapStyle
                        : null,
                    // Full screen: the map takes every gesture. Dashboard:
                    // preview only — drags scroll the page, a tap opens it
                    // full screen (overlay below).
                    gestureRecognizers: isFullScreen
                        ? <Factory<OneSequenceGestureRecognizer>>{
                            Factory<OneSequenceGestureRecognizer>(
                              () => EagerGestureRecognizer(),
                            ),
                          }
                        : const <Factory<OneSequenceGestureRecognizer>>{},
                    scrollGesturesEnabled: isFullScreen,
                    zoomGesturesEnabled: isFullScreen,
                    rotateGesturesEnabled: isFullScreen,
                    tiltGesturesEnabled: isFullScreen,
                    mapToolbarEnabled: isFullScreen,
                    onMapCreated: (controller) {
                      if (isFullScreen) {
                        _fullScreenGoogleMapController = controller;
                      } else {
                        _googleMapController = controller;
                      }
                      if (_myLocation != null) {
                        controller.animateCamera(
                          CameraUpdate.newLatLngZoom(_myLocation!, 14.0),
                        );
                      }
                    },
                    initialCameraPosition: CameraPosition(
                      target: _myLocation ?? const LatLng(14.5995, 120.9842),
                      zoom: _myLocation != null ? 14.0 : 12.0,
                    ),
                    myLocationEnabled: true,
                    myLocationButtonEnabled: false,
                    zoomControlsEnabled: false,
                    markers: _buildMarkers(),
                    circles: _buildWorkerAreas(),
                    onCameraMove: (position) {
                      final newZoom = position.zoom;
                      if ((newZoom - _zoom).abs() >= 0.3) {
                        setState(() => _zoom = newZoom);
                        _fullScreenTick.value++;
                      }
                    },
                  )
                : _buildOsmMap(interactive: isFullScreen),
          ),
        ),
        // Dashboard map = preview: the whole map is one "open full screen"
        // button. Only taps are caught, so drags still scroll the page.
        if (!isFullScreen)
          Positioned.fill(
            child: Semantics(
              button: true,
              label: 'Open the map full screen',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _openFullScreen,
              ),
            ),
          ),
        if (!isFullScreen)
          Positioned(
            top: 10,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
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
                        style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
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
                color: _myLocation != null ? const Color(0xFF22C55E) : kSub,
              ),
            ),
          ),
        ),
        // Full-screen toggle button
        Positioned(
          bottom: 12,
          left: 12,
          child: GestureDetector(
            onTap: isFullScreen ? _closeFullScreen : _openFullScreen,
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
                isFullScreen
                    ? Icons.fullscreen_exit_rounded
                    : Icons.fullscreen_rounded,
                size: 18,
                color: kSub,
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    _context = context;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final narrow = MediaQuery.sizeOf(context).width < 360;
    final heading = Text(
      'Workers Near You',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: onSurface,
        fontSize: 17,
        fontWeight: FontWeight.bold,
      ),
    );
    final controls = <Widget>[_buildViewModeToggle()];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Section header — on narrow phones (< 360 dp) the controls get
        // their own line so the heading isn't cut off.
        if (narrow) ...[
          heading,
          const SizedBox(height: 8),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: controls),
        ] else
          Row(children: [Expanded(child: heading), ...controls]),
        const SizedBox(height: 12),

        // Nobody within range → note + the nearest online workers on the map
        if (_nearestFallbackM != null) ...[
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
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
                    'No workers online within ${DistanceUnits.formatKmRounded(DistanceUnits.toKm(10))}. '
                    'Showing the nearest — ${DistanceUnits.format(_nearestFallbackM!)} away.',
                    style: TextStyle(color: onSurface, fontSize: 12, height: 1.3),
                  ),
                ),
                if (_showsMap)
                  TextButton(
                    onPressed: _showNearestWorkersOnMap,
                    child: const Text('Show', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],

        // Map
        if (_showsMap) ...[
          _buildMapStack(isFullScreen: false),
          const SizedBox(height: 8),
          Center(
            child: Text(
              'Tap the map to explore · Worker locations are approximate (~1 km)',
              style: TextStyle(color: kSub.withValues(alpha: 0.7), fontSize: 11),
            ),
          ),
        ],

        // "Both": the nearest few under the map (built once scrolled near —
        // core/widgets/lazy_section.dart), See more for everyone.
        if (_viewMode == _WorkersViewMode.both) ...[
          const SizedBox(height: 24),
          LazySection(
            placeholderHeight: 320,
            builder: (context) => _buildOnlineWorkersList(context),
          ),
        ],
        // "List": the same 5 nearest + See more, without the map.
        if (_viewMode == _WorkersViewMode.list)
          _buildOnlineWorkersList(context, all: true),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Stat Cell (used in worker bottom sheet)
// ─────────────────────────────────────────────────────────────────────────────
class _StatCell extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String value;
  final String label;

  const _StatCell({
    required this.icon,
    required this.iconColor,
    required this.value,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: iconColor, size: 18),
        const SizedBox(height: 4),
        Text(
          value,
          style: TextStyle(
            color: onSurface,
            fontSize: 15,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 2),
        Text(label, style: TextStyle(color: kSub, fontSize: 11)),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Cluster Worker Tile (used inside cluster bottom sheet)
// ─────────────────────────────────────────────────────────────────────────────
class _ClusterWorkerTile extends StatefulWidget {
  final _WorkerData w;
  final VoidCallback onOffer;
  final String? distanceLabel; // shown when opened from the dashboard list
  const _ClusterWorkerTile({super.key, required this.w, required this.onOffer, this.distanceLabel});

  @override
  State<_ClusterWorkerTile> createState() => _ClusterWorkerTileState();
}

class _ClusterWorkerTileState extends State<_ClusterWorkerTile> {
  int _completedGigs = 0;
  bool _isFavorite = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _fetchData();
  }

  Future<void> _fetchData() async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    // The 3 gig-type counts and the host's favorites, all at once.
    final (counts, hostDoc) = await (
      BatchReads.completedGigCounts([widget.w.id]),
      FirebaseFirestore.instance.collection('users').doc(uid).get(),
    ).wait;
    final count = counts[widget.w.id] ?? 0;
    final favIds =
        (hostDoc.data()?['favoriteWorkerIds'] as List?)?.cast<String>() ?? [];
    if (!mounted) return;
    setState(() {
      _completedGigs = count;
      _isFavorite = favIds.contains(widget.w.id);
      _loading = false;
    });
  }

  // Tap a worker → "Offer a gig to …?". Offers go to favorite workers, so a
  // non-favorite is added to Favorites first (asked in the same dialog).
  Future<void> _confirmOffer() async {
    final w = widget.w;
    final fav = _isFavorite;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        backgroundColor: Theme.of(dCtx).cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        contentPadding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 28,
              backgroundColor: kBlue.withValues(alpha: 0.12),
              backgroundImage: w.photoUrl.isNotEmpty ? CachedNetworkImageProvider(w.photoUrl) : null,
              child: w.photoUrl.isEmpty ? const Icon(Icons.person, color: kBlue, size: 26) : null,
            ),
            const SizedBox(height: 12),
            Text(
              'Offer a gig to ${w.name}?',
              textAlign: TextAlign.center,
              style: TextStyle(color: onSurface, fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Text(
              fav
                  ? 'You\'ll set up the gig next, with ${w.name} already selected.'
                  : '${w.name} isn\'t in your Favorites yet — offers go to favorite workers, so we\'ll add them first.',
              textAlign: TextAlign.center,
              style: TextStyle(color: kSub, fontSize: 13, height: 1.4),
            ),
          ],
        ),
        actionsAlignment: MainAxisAlignment.spaceBetween,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx, false),
            child: Text('Cancel', style: TextStyle(color: kSub)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dCtx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: kBlue,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: Text(fav ? 'Offer a gig' : 'Add & offer a gig', style: const TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (!fav) {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return;
      try {
        await FirebaseFirestore.instance.collection('users').doc(uid).set({
          'favoriteWorkerIds': FieldValue.arrayUnion([w.id]),
        }, SetOptions(merge: true));
        if (mounted) setState(() => _isFavorite = true);
      } catch (e) {
        debugPrint('[_ClusterWorkerTile] add favorite failed: $e');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Couldn\'t add to Favorites. Please try again.')),
          );
        }
        return;
      }
    }
    widget.onOffer();
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final w = widget.w;

    return InkWell(
      onTap: _confirmOffer,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
      child: Row(
        children: [
          // Avatar
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: kBlue.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: w.photoUrl.isNotEmpty
                ? ClipOval(
                    child: CachedNetworkImage(
                      imageUrl: w.photoUrl,
                      width: 44,
                      height: 44,
                      fit: BoxFit.cover,
                      errorWidget: (context, error, _) =>
                          const Icon(Icons.person, color: kBlue, size: 22),
                    ),
                  )
                : const Icon(Icons.person, color: kBlue, size: 22),
          ),
          const SizedBox(width: 12),
          // Info
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  w.name,
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Icon(
                      Icons.work_outline_rounded,
                      color: kSub,
                      size: 12,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        w.skill,
                        style: TextStyle(color: kSub, fontSize: 12),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        color: Color(0xFF22C55E),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Text(
                      'Online',
                      style: TextStyle(color: Color(0xFF22C55E), fontSize: 11),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  runSpacing: 2,
                  children: [
                    const Icon(
                      Icons.star_rounded,
                      color: Colors.amber,
                      size: 13,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      w.summary.shortLabel,
                      style: TextStyle(
                        color: onSurface,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 10),
                    const Icon(
                      Icons.check_circle_rounded,
                      color: Color(0xFF10B981),
                      size: 13,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      _loading ? '—' : '$_completedGigs done',
                      style: TextStyle(color: kSub, fontSize: 12),
                    ),
                    if (widget.distanceLabel != null) ...[
                      const SizedBox(width: 10),
                      Icon(Icons.near_me_rounded, color: kSub, size: 12),
                      const SizedBox(width: 3),
                      Text(widget.distanceLabel!, style: TextStyle(color: kSub, fontSize: 12)),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          // Offer — asks first (and adds to Favorites if needed)
          TextButton(
            onPressed: _confirmOffer,
            style: TextButton.styleFrom(
              backgroundColor: kBlue.withValues(alpha: 0.1),
              foregroundColor: kBlue,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              _loading || _isFavorite ? 'Offer' : '+ Offer',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Saved Templates Sheet
// ─────────────────────────────────────────────────────────────────────────────
class _TemplatesSheet extends StatelessWidget {
  final String hostId;
  final String hostName;
  const _TemplatesSheet({required this.hostId, required this.hostName});

  static const _purple = Color(0xFF8B5CF6);

  Future<void> _deleteTemplate(BuildContext context, String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Delete Template',
          style: TextStyle(
            color: Theme.of(ctx).colorScheme.onSurface,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          'Remove this template?',
          style: TextStyle(color: kSub, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Keep', style: TextStyle(color: kSub)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Delete',
              style: TextStyle(color: kErrorText),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await FirebaseFirestore.instance
        .collection('gig_templates')
        .doc(id)
        .delete();
  }

  void _useTemplate(BuildContext context, GigTemplateModel t) {
    Navigator.pop(context);
    switch (t.gigType) {
      case 'open':
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => PostOpenGigScreen(hostName: hostName, template: t),
          ),
        );
        break;
      case 'offered':
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) =>
                PostOfferedGigScreen(hostName: hostName, template: t),
          ),
        );
        break;
      default:
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => PostQuickGigScreen(hostName: hostName, template: t),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final cardColor = Theme.of(context).cardColor;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      minChildSize: 0.4,
      maxChildSize: 0.92,
      expand: false,
      builder: (ctx, scroll) => Container(
        decoration: BoxDecoration(
          color: cardColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: StreamBuilder<QuerySnapshot>(
          stream: FirebaseFirestore.instance
              .collection('gig_templates')
              .where('hostId', isEqualTo: hostId)
              .snapshots(),
          builder: (ctx, snapshot) {
            final docs = snapshot.data?.docs ?? [];
            final templates =
                docs.map((d) => GigTemplateModel.fromDoc(d)).toList()
                  ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

            return ListView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
              children: [
                Center(
                  child: Container(
                    margin: const EdgeInsets.symmetric(vertical: 12),
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: isDark ? Colors.white24 : Colors.black12,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: kAmber.withValues(alpha: 0.15),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.bookmark_rounded,
                        color: kAmber,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Saved Templates',
                            style: TextStyle(
                              color: onSurface,
                              fontSize: 17,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            '${templates.length} template${templates.length != 1 ? 's' : ''}',
                            style: TextStyle(color: kSub, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (snapshot.connectionState == ConnectionState.waiting)
                  const Center(
                    child: Padding(
                      padding: EdgeInsets.all(32),
                      child: CircularProgressIndicator(
                        color: kAmber,
                        strokeWidth: 2,
                      ),
                    ),
                  )
                else if (templates.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 40),
                    child: Column(
                      children: [
                        Container(
                          width: 72,
                          height: 72,
                          decoration: BoxDecoration(
                            color: kAmber.withValues(alpha: 0.1),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.bookmark_add_outlined,
                            color: kAmber,
                            size: 34,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'No templates yet',
                          style: TextStyle(
                            color: onSurface,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Fill in a gig form and tap\n"Save as Template" to reuse it later.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: kSub,
                            fontSize: 13,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  ...templates.map((t) => _buildCard(context, t, isDark)),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildCard(BuildContext context, GigTemplateModel t, bool isDark) {
    final Color accent;
    final IconData typeIcon;
    final String typeLabel;
    switch (t.gigType) {
      case 'open':
        accent = kBlue;
        typeIcon = Icons.workspace_premium_outlined;
        typeLabel = 'Open Gig';
        break;
      case 'offered':
        accent = _purple;
        typeIcon = Icons.send_rounded;
        typeLabel = 'Offered Gig';
        break;
      default:
        accent = kAmber;
        typeIcon = Icons.flash_on_rounded;
        typeLabel = 'Quick Gig';
    }
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Theme.of(context).dividerColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.15 : 0.04),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
        onTap: () => _useTemplate(context, t),
        leading: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(typeIcon, color: accent, size: 20),
        ),
        title: Text(
          t.name,
          style: TextStyle(
            color: onSurface,
            fontSize: 14,
            fontWeight: FontWeight.bold,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 4),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    typeLabel,
                    style: TextStyle(
                      color: accent,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  CurrencyFormatter.format(t.budget, t.currencyCode),
                  style: TextStyle(
                    color: kAmberText,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (t.skillRequired.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  SkillIcon(
                    t.skillRequired,
                    size: 12,
                    color: kSub,
                    fallback: null,
                    gap: 4,
                  ),
                  Flexible(
                    child: Text(
                      t.skillRequired,
                      style: TextStyle(color: kSub, fontSize: 11),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ],
            ),
            if (t.title.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                t.title,
                style: TextStyle(color: kSub, fontSize: 12),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
        trailing: IconButton(
          icon: const Icon(
            Icons.delete_outline_rounded,
            color: Colors.redAccent,
            size: 20,
          ),
          onPressed: () => _deleteTemplate(context, t.id!),
        ),
      ),
    );
  }
}
