import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../core/providers/current_user_provider.dart';
import '../../../core/services/rating_service.dart' show RateeRole;
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/distance_units.dart';
import '../../../core/widgets/skill_icon.dart';
import '../../chat/user_search_screen.dart' show openDirectChat;
import '../../gig_host/presentation/post_offered_gig_screen.dart';
import '../../gig_shared/user_profile_sheet.dart' show showUserProfileSheet;
import '../../reports/models/report_content_type.dart';
import '../../reports/report_service.dart';
import '../hire_post.dart';
import 'hire_post_filters.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  Workers for hire — host dashboard section: workers' "I'm looking for
//  work…" posts (hire_posts) within 10 km / 10 mi, newest first, narrowed
//  by the host's filters (hire_post_filters.dart). Offer gig
//  opens the Offered gig form with the worker picked; Message opens chat.
// ─────────────────────────────────────────────────────────────────────────────

const int _kInlinePosts = 3;

class _HirePostView {
  final String postId;
  final String workerId;
  final String name;
  final String photoUrl;
  final String message;
  final List<String> skills;
  final DateTime? postedAt;
  final double? distanceM;
  /// Hosts who've seen it (server-kept, functions/src/hirePosts.ts).
  final int views;
  const _HirePostView({
    required this.postId,
    required this.workerId,
    required this.name,
    required this.photoUrl,
    required this.message,
    this.skills = const [],
    this.postedAt,
    this.distanceM,
    this.views = 0,
  });
}

/// Every live, unexpired post within the widest range (10 km / 10 mi),
/// except the host's own. Filters narrow this further.
List<_HirePostView> _nearbyPosts(
  QuerySnapshot<Map<String, dynamic>>? snap, {
  required String myUid,
  required double? lat,
  required double? lng,
}) {
  final maxM = DistanceUnits.toKm(kHireMaxRange.toDouble()) * 1000;
  final now = DateTime.now();
  final posts = <_HirePostView>[];
  for (final d in snap?.docs ?? const []) {
    final data = d.data();
    final workerId = data['workerId'] as String? ?? '';
    if (workerId.isEmpty || workerId == myUid) continue;
    final expires = (data['expiresAt'] as Timestamp?)?.toDate();
    if (expires != null && expires.isBefore(now)) continue;
    final geo = data['location'] as GeoPoint?;
    double? dist;
    if (geo != null && lat != null && lng != null) {
      dist = Geolocator.distanceBetween(lat, lng, geo.latitude, geo.longitude);
      if (dist > maxM) continue;
    }
    posts.add(
      _HirePostView(
        postId: d.id,
        workerId: workerId,
        name: data['name'] as String? ?? 'Worker',
        photoUrl: data['photoUrl'] as String? ?? '',
        message: data['message'] as String? ?? '',
        skills: [
          for (final s in (data['skills'] as List? ?? const []))
            if (s.toString().trim().isNotEmpty) s.toString().trim(),
        ],
        postedAt:
            ((data['updatedAt'] ?? data['createdAt']) as Timestamp?)?.toDate(),
        distanceM: dist,
        views: (data['viewCount'] as num?)?.toInt() ?? 0,
      ),
    );
  }
  return posts;
}

List<_HirePostView> _applyFilters(List<_HirePostView> all, HireFilters f) {
  final now = DateTime.now();
  final rangeM = f.rangeMeters;
  final out = [
    for (final p in all)
      if ((p.distanceM == null || p.distanceM! <= rangeM) &&
          (f.skill == null || p.skills.contains(f.skill)) &&
          f.postedOk(p.postedAt, now))
        p,
  ];
  int newest(_HirePostView a, _HirePostView b) =>
      (b.postedAt ?? now).compareTo(a.postedAt ?? now);
  if (f.sort == HireSort.nearest) {
    // Posts with no known distance go last.
    out.sort((a, b) {
      final da = a.distanceM, db = b.distanceM;
      if (da == null && db == null) return newest(a, b);
      if (da == null) return 1;
      if (db == null) return -1;
      final c = da.compareTo(db);
      return c != 0 ? c : newest(a, b);
    });
  } else {
    out.sort(newest);
  }
  return out;
}

List<String> _skillsOf(List<_HirePostView> posts) => {
  for (final p in posts) ...p.skills,
}.toList();

Query<Map<String, dynamic>> _hirePostsQuery() => FirebaseFirestore.instance
    .collection(kHirePostsCollection)
    .where('status', isEqualTo: 'active')
    .limit(100);

class WorkersForHireSection extends StatefulWidget {
  final String hostName;
  const WorkersForHireSection({super.key, required this.hostName});

  @override
  State<WorkersForHireSection> createState() => _WorkersForHireSectionState();
}

class _WorkersForHireSectionState extends State<WorkersForHireSection> {
  final _myUid = FirebaseAuth.instance.currentUser?.uid ?? '';
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _stream =
      _hirePostsQuery().snapshots();
  // Shared with the See more screen, so filters carry over both ways.
  final _filters = ValueNotifier<HireFilters>(const HireFilters());

  @override
  void initState() {
    super.initState();
    DistanceUnits.region.addListener(_rebuild);
    _filters.addListener(_rebuild);
    DistanceUnits.ensure(context);
  }

  @override
  void dispose() {
    DistanceUnits.region.removeListener(_rebuild);
    _filters.dispose();
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  List<_HirePostView> _nearby(QuerySnapshot<Map<String, dynamic>>? snap) {
    final user = context.read<CurrentUserProvider>();
    return _nearbyPosts(
      snap,
      myUid: _myUid,
      lat: user.lastLat,
      lng: user.lastLng,
    );
  }

  Future<void> _openFilters(List<_HirePostView> nearby) async {
    final next = await showHireFiltersSheet(
      context,
      current: _filters.value,
      skills: _skillsOf(nearby),
    );
    if (next != null) _filters.value = next;
  }

  void _offer(_HirePostView p) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PostOfferedGigScreen(
          hostName: widget.hostName,
          preselectedWorkerId: p.workerId,
          preselectedWorkerName: p.name,
        ),
      ),
    );
  }

  void _profile(_HirePostView p) {
    showUserProfileSheet(
      context,
      uid: p.workerId,
      fallbackName: p.name,
      surface: 'workers_for_hire',
      role: RateeRole.worker,
      matchSkillsForCompletedGigs: p.skills,
    );
  }

  void _report(_HirePostView p) {
    ReportService.show(
      context,
      contentType: ReportContentType.hirePost,
      contentId: '$kHirePostsCollection/${p.postId}',
      contentSnapshot: p.message,
      contentAuthorId: p.workerId,
      surface: 'workers_for_hire',
      title: 'Report post',
    );
  }

  void _message(_HirePostView p) {
    openDirectChat(context, peerUid: p.workerId, peerName: p.name);
  }

  _HirePostCard _card(_HirePostView p) => _HirePostCard(
    post: p,
    onOffer: () => _offer(p),
    onMessage: () => _message(p),
    onReport: () => _report(p),
    onProfile: () => _profile(p),
  );

  void _seeAll() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _AllHirePostsScreen(
          filters: _filters,
          nearby: _nearby,
          card: _card,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        // Offline / not readable: shown as empty.
        final nearby = _nearby(snap.hasError ? null : snap.data);
        final f = _filters.value;
        final posts = _applyFilters(nearby, f);
        final shown = posts.take(_kInlinePosts).toList();
        final range = DistanceUnits.formatKmRounded(
          DistanceUnits.toKm(f.range.toDouble()),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Workers for hire',
                        style: TextStyle(
                          color: onSurface,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Looking for work within $range of you',
                        style: TextStyle(color: kSub, fontSize: 11.5),
                      ),
                    ],
                  ),
                ),
                if (nearby.isNotEmpty)
                  HireFilterButton(
                    filters: f,
                    onTap: () => _openFilters(nearby),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            if (shown.isEmpty)
              _HireEmptyCard(
                message: nearby.isEmpty
                    ? 'No workers have posted near you yet.'
                    : 'No posts match your filters.',
                onClear: nearby.isNotEmpty && f.narrows
                    ? () => _filters.value = const HireFilters()
                    : null,
              )
            else ...[
              for (final (i, p) in shown.indexed) ...[
                if (i > 0) const SizedBox(height: 12),
                _card(p),
              ],
              if (posts.length > _kInlinePosts)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Center(
                    child: TextButton(
                      onPressed: _seeAll,
                      child: Text(
                        'See all ${posts.length} posts',
                        style: TextStyle(
                          color: kGoldText,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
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

/// Full list behind "See all": live, with the same filters as the section.
class _AllHirePostsScreen extends StatefulWidget {
  final ValueNotifier<HireFilters> filters;
  final List<_HirePostView> Function(QuerySnapshot<Map<String, dynamic>>?)
  nearby;
  final _HirePostCard Function(_HirePostView) card;
  const _AllHirePostsScreen({
    required this.filters,
    required this.nearby,
    required this.card,
  });

  @override
  State<_AllHirePostsScreen> createState() => _AllHirePostsScreenState();
}

class _AllHirePostsScreenState extends State<_AllHirePostsScreen> {
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _stream =
      _hirePostsQuery().snapshots();

  @override
  void initState() {
    super.initState();
    widget.filters.addListener(_rebuild);
  }

  @override
  void dispose() {
    widget.filters.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        final nearby = widget.nearby(snap.hasError ? null : snap.data);
        final f = widget.filters.value;
        final posts = _applyFilters(nearby, f);
        return Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: const Text(
              'Workers for hire',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            actions: [
              if (nearby.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Center(
                    child: HireFilterButton(
                      filters: f,
                      onTap: () async {
                        final next = await showHireFiltersSheet(
                          context,
                          current: f,
                          skills: _skillsOf(nearby),
                        );
                        if (next != null) widget.filters.value = next;
                      },
                    ),
                  ),
                ),
            ],
          ),
          body: !snap.hasData && !snap.hasError
              ? const Center(child: CircularProgressIndicator())
              : posts.isEmpty
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: _HireEmptyCard(
                      message: nearby.isEmpty
                          ? 'No workers have posted near you yet.'
                          : 'No posts match your filters.',
                      onClear: nearby.isNotEmpty && f.narrows
                          ? () => widget.filters.value = const HireFilters()
                          : null,
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                  itemCount: posts.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (_, i) => widget.card(posts[i]),
                ),
        );
      },
    );
  }
}

class _HireEmptyCard extends StatelessWidget {
  final String message;
  final VoidCallback? onClear;
  const _HireEmptyCard({required this.message, this.onClear});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(16, 20, 16, onClear != null ? 8 : 20),
      margin: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: isDark ? kCard : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? kBorder : const Color(0xFFE4E9F0),
        ),
      ),
      child: Column(
        children: [
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(color: kSub, fontSize: 12.5),
          ),
          if (onClear != null)
            TextButton(
              onPressed: onClear,
              child: Text(
                'Clear filters',
                style: TextStyle(
                  color: kGoldText,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One post, X-style: avatar, name · time, distance, the text, then actions.
/// Counts a host's view once the card has been at least half on screen for
/// a second (scrolling past doesn't count). See recordHirePostView.
class _ViewTracker extends StatefulWidget {
  final String postId;
  final String ownerUid;
  final Widget child;
  const _ViewTracker({
    required this.postId,
    required this.ownerUid,
    required this.child,
  });

  @override
  State<_ViewTracker> createState() => _ViewTrackerState();
}

class _ViewTrackerState extends State<_ViewTracker> {
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return VisibilityDetector(
      key: ValueKey('hire-view-${widget.postId}'),
      onVisibilityChanged: (info) {
        if (info.visibleFraction >= 0.5) {
          _timer ??= Timer(const Duration(seconds: 1), () {
            recordHirePostView(
              widget.postId,
              widget.ownerUid,
              FirebaseAuth.instance.currentUser?.uid ?? '',
            );
          });
        } else {
          _timer?.cancel();
          _timer = null;
        }
      },
      child: widget.child,
    );
  }
}

class _HirePostCard extends StatelessWidget {
  final _HirePostView post;
  final VoidCallback onOffer;
  final VoidCallback onMessage;
  final VoidCallback onReport;
  final VoidCallback onProfile;
  const _HirePostCard({
    required this.post,
    required this.onOffer,
    required this.onMessage,
    required this.onReport,
    required this.onProfile,
  });

  /// The date it was last posted or edited, e.g. "Dec 11, 2026".
  static String _postedLabel(DateTime? t) =>
      t == null ? '' : DateFormat('MMM d, y').format(t);

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? kCard : Colors.white;
    final borderColor = isDark ? kBorder : const Color(0xFFE4E9F0);
    // Skill tags and the Message button sit on a slightly raised surface.
    final raised = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : const Color(0xFFF1F4F8);
    final titleColor = Theme.of(context).colorScheme.onSurface;
    final bodyColor = isDark ? const Color(0xFFE2E8F0) : const Color(0xFF2B3544);
    final mutedColor = isDark ? kSub : const Color(0xFF8A96A8);
    final posted = _postedLabel(post.postedAt);

    return _ViewTracker(
      postId: post.postId,
      ownerUid: post.workerId,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 16),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: borderColor, width: 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Author: photo, name, posted date · distance, flag ──
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: InkWell(
                    onTap: onProfile,
                    borderRadius: BorderRadius.circular(12),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 22,
                          backgroundColor: kGold.withValues(alpha: 0.18),
                          backgroundImage: post.photoUrl.isNotEmpty
                              ? CachedNetworkImageProvider(post.photoUrl)
                              : null,
                          child: post.photoUrl.isEmpty
                              ? Text(
                                  post.name.isNotEmpty
                                      ? post.name[0].toUpperCase()
                                      : '?',
                                  style: TextStyle(
                                    color: kGoldText,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                  ),
                                )
                              : null,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                post.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: titleColor,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Row(
                                children: [
                                  if (posted.isNotEmpty)
                                    Flexible(
                                      child: Text(
                                        posted,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: mutedColor,
                                          fontSize: 12.5,
                                        ),
                                      ),
                                    ),
                                  if (posted.isNotEmpty &&
                                      post.distanceM != null)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                      ),
                                      child: Text(
                                        '·',
                                        style: TextStyle(
                                          color: mutedColor,
                                          fontSize: 12.5,
                                        ),
                                      ),
                                    ),
                                  if (post.distanceM != null) ...[
                                    const Icon(
                                      Icons.location_on_rounded,
                                      size: 13,
                                      color: kGold,
                                    ),
                                    const SizedBox(width: 2),
                                    Text(
                                      '${DistanceUnits.format(post.distanceM!)} away',
                                      style: TextStyle(
                                        color: bodyColor,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                  if (post.views > 0)
                                    Semantics(
                                      label:
                                          'Seen by ${post.views} ${post.views == 1 ? 'host' : 'hosts'}',
                                      excludeSemantics: true,
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Padding(
                                            padding:
                                                const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                ),
                                            child: Text(
                                              '·',
                                              style: TextStyle(
                                                color: mutedColor,
                                                fontSize: 12.5,
                                              ),
                                            ),
                                          ),
                                          Text(
                                            '${post.views}',
                                            style: TextStyle(
                                              color: mutedColor,
                                              fontSize: 12.5,
                                            ),
                                          ),
                                          const SizedBox(width: 3),
                                          Icon(
                                            Icons.visibility_outlined,
                                            size: 14,
                                            color: mutedColor,
                                          ),
                                        ],
                                      ),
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
                IconButton(
                  onPressed: onReport,
                  tooltip: 'Report post',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.outlined_flag_rounded, size: 19, color: mutedColor),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 14),
                  // ── The post ──
                  Text(
                    post.message,
                    maxLines: 6,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: bodyColor,
                      fontSize: 14.5,
                      height: 1.5,
                    ),
                  ),
                  // ── Skills ──
                  if (post.skills.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    Text(
                      'SKILLS',
                      style: TextStyle(
                        color: mutedColor,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.8,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final skill in post.skills)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: raised,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SkillIcon(skill, size: 14, color: mutedColor),
                                const SizedBox(width: 6),
                                Text(
                                  skill,
                                  style: TextStyle(
                                    color: bodyColor,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 18),
                  // ── Actions ──
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: onMessage,
                          icon: const Icon(
                            Icons.chat_bubble_outline_rounded,
                            size: 17,
                          ),
                          label: const Text('Message'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: titleColor,
                            backgroundColor: raised,
                            side: BorderSide(color: borderColor),
                            minimumSize: const Size.fromHeight(44),
                            textStyle: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: onOffer,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('Offer gig'),
                          style: FilledButton.styleFrom(
                            backgroundColor: kGold,
                            foregroundColor: const Color(0xFF1A1206),
                            minimumSize: const Size.fromHeight(44),
                            textStyle: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
