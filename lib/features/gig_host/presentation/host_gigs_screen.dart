import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import '../../../core/widgets/skeleton.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../core/theme/app_colors.dart';
import 'widgets/host_gig_card.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  Full Gigs Screen — filterable, paginated
// ─────────────────────────────────────────────────────────────────────────────
class HostGigsScreen extends StatefulWidget {
  final String uid;
  // True when hosted as the "My gigs" tab root inside HostShell — suppresses
  // the AppBar's back arrow since there's no dashboard-level route to pop to.
  final bool isTabRoot;
  const HostGigsScreen({
    super.key,
    required this.uid,
    this.isTabRoot = false,
  });

  @override
  State<HostGigsScreen> createState() => _HostGigsScreenState();
}

class _HostGigsScreenState extends State<HostGigsScreen> {
  String _typeFilter = 'all';
  String _statusFilter = 'all';
  List<Map<String, dynamic>> _quick = [], _open = [], _offered = [];
  bool _loading = true;
  // Streams that have delivered their first snapshot (or failed). The
  // skeleton stays until all three are in, so the list doesn't jump as the
  // other two gig types land a moment later.
  final Set<String> _ready = {};
  StreamSubscription? _quickSub, _openSub, _offeredSub;

  static const _pageSize = 10;
  int _visibleCount = _pageSize;

  static const _activeStatuses = [
    'in_progress',
    // Multi-worker gigs sit at these coarse fill states while their workers
    // are en route or on the job — per-worker step detail lives in the
    // `workers` subcollection, not on the gig doc.
    'partially_filled',
    'filled',
    'navigating',
    'arrived',
    'working',
    'task_complete',
    'payment',
    'assigned',
    'cancellation_requested',
  ];

  // Posted and still waiting for someone: quick gigs scan, open gigs take
  // applications, offered gigs wait on the invited worker.
  static const _lookingStatuses = [
    'scanning',
    'open',
    'offered',
    'pending',
    'ringing',
    'calling',
  ];

  void _markReady(String key) {
    _ready.add(key);
    if (_ready.length >= 3) _loading = false;
  }

  @override
  void initState() {
    super.initState();
    if (widget.uid.isEmpty) {
      _loading = false;
      return;
    }
    final db = FirebaseFirestore.instance;

    void Function(Object) onErr(String key) => (Object e) {
      if (FirebaseAuth.instance.currentUser == null) return;
      debugPrint('[HostGigsScreen] $key stream error: $e');
      if (mounted) setState(() => _markReady(key));
    };

    _quickSub = db
        .collection('quick_gigs')
        .where('hostId', isEqualTo: widget.uid)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .listen(
          (s) {
            if (!mounted) return;
            setState(() {
              _quick = s.docs.map((d) {
                final m = Map<String, dynamic>.from(d.data());
                m['gigType'] = m['gigType'] ?? 'quick';
                m['docId'] = d.id;
                return m;
              }).toList();
              _markReady('quick');
            });
          },
          onError: onErr('quick'),
        );

    _openSub = db
        .collection('open_gigs')
        .where('hostId', isEqualTo: widget.uid)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .listen(
          (s) {
            if (!mounted) return;
            setState(() {
              _open = s.docs.map((d) {
                final m = Map<String, dynamic>.from(d.data());
                m['gigType'] = m['gigType'] ?? 'open';
                m['docId'] = d.id;
                return m;
              }).toList();
              _markReady('open');
            });
          },
          onError: onErr('open'),
        );

    _offeredSub = db
        .collection('offered_gigs')
        .where('hostId', isEqualTo: widget.uid)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .listen(
          (s) {
            if (!mounted) return;
            setState(() {
              _offered = s.docs.map((d) {
                final m = Map<String, dynamic>.from(d.data());
                m['gigType'] = m['gigType'] ?? 'offered';
                m['docId'] = d.id;
                return m;
              }).toList();
              _markReady('offered');
            });
          },
          onError: onErr('offered'),
        );
  }

  @override
  void dispose() {
    _quickSub?.cancel();
    _openSub?.cancel();
    _offeredSub?.cancel();
    super.dispose();
  }

  List<Map<String, dynamic>> get _filtered {
    List<Map<String, dynamic>> all;
    switch (_typeFilter) {
      case 'quick':
        all = List.from(_quick);
        break;
      case 'open':
        all = List.from(_open);
        break;
      case 'offered':
        all = List.from(_offered);
        break;
      default:
        all = [..._quick, ..._open, ..._offered];
    }

    if (_statusFilter == 'all') {
      // no-op — "All Statuses" means all, including completed/cancelled.
    } else if (_statusFilter == 'active') {
      all = all
          .where((d) => _activeStatuses.contains(d['status'] as String? ?? ''))
          .toList();
    } else if (_statusFilter == 'looking') {
      all = all
          .where((d) => _lookingStatuses.contains(d['status'] as String? ?? ''))
          .toList();
    } else {
      all = all
          .where((d) => (d['status'] as String? ?? '') == _statusFilter)
          .toList();
    }

    all.sort((a, b) {
      final aTs = a['createdAt'] as Timestamp?;
      final bTs = b['createdAt'] as Timestamp?;
      if (aTs == null && bTs == null) return 0;
      if (aTs == null) return -1;
      if (bTs == null) return 1;
      return bTs.compareTo(aTs);
    });
    return all;
  }

  bool get _hasAnyGigs =>
      _quick.isNotEmpty || _open.isNotEmpty || _offered.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final filtered = _filtered;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        elevation: 0,
        automaticallyImplyLeading: !widget.isTabRoot,
        leading: widget.isTabRoot
            ? null
            : IconButton(
                icon: Icon(
                  Icons.arrow_back_ios_new_rounded,
                  color: onSurface,
                  size: 20,
                ),
                onPressed: () => Navigator.pop(context),
              ),
        title: Text(
          'My Gigs',
          style: TextStyle(
            color: onSurface,
            fontSize: 17,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
      body: _loading
          ? const SkeletonCards()
          : Column(
              children: [
                // ── Stat cards (moved here from the dashboard) ───
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: _StatsRow(uid: widget.uid),
                ),
                const SizedBox(height: 12),

                // ── Filter dropdowns ─────────────────────────────
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: GigDropdown(
                          value: _typeFilter,
                          items: const [
                            ('all', 'All Types'),
                            ('quick', 'Quick Gig'),
                            ('open', 'Open Gig'),
                            ('offered', 'Offered Gig'),
                          ],
                          onChanged: (v) => setState(() {
                            _typeFilter = v;
                            _visibleCount = _pageSize;
                          }),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: GigDropdown(
                          value: _statusFilter,
                          items: const [
                            ('all', 'All Statuses'),
                            ('active', 'Active'),
                            ('looking', 'Looking for a Worker'),
                            ('no_worker', 'No Worker'),
                            ('completed', 'Completed'),
                            ('cancelled', 'Cancelled'),
                          ],
                          onChanged: (v) => setState(() {
                            _statusFilter = v;
                            _visibleCount = _pageSize;
                          }),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // ── Gig list ─────────────────────────────────────
                Expanded(
                  child: filtered.isEmpty
                      ? _EmptyGigsPlaceholder(
                          typeFilter: _typeFilter,
                          statusFilter: _statusFilter,
                          hasAnyGigs: _hasAnyGigs,
                          onClearFilters: () => setState(() {
                            _typeFilter = 'all';
                            _statusFilter = 'all';
                            _visibleCount = _pageSize;
                          }),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                          itemCount: _visibleCount < filtered.length
                              ? _visibleCount + 1
                              : filtered.length,
                          itemBuilder: (ctx, i) {
                            if (i == _visibleCount) {
                              return Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: OutlinedButton(
                                  onPressed: () => setState(
                                    () => _visibleCount += _pageSize,
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: kAmber,
                                    side: BorderSide(
                                      color: kAmber.withValues(alpha: 0.5),
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 12,
                                    ),
                                  ),
                                  child: Text(
                                    'Load More',
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              );
                            }
                            return HostGigCard(data: filtered[i]);
                          },
                        ),
                ),
              ],
            ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Stats Row — moved here from the host dashboard, which now leads with the
//  new-applicants summary card instead.
// ─────────────────────────────────────────────────────────────────────────────
class _StatsRow extends StatefulWidget {
  final String uid;
  const _StatsRow({required this.uid});

  @override
  State<_StatsRow> createState() => _StatsRowState();
}

class _StatsRowState extends State<_StatsRow> {
  int _total = 0, _active = 0, _done = 0;
  List<Map> _quick = [], _open = [], _offered = [];
  StreamSubscription? _quickSub, _openSub, _offeredSub;

  // Same rule as the "Active" filter below, so the number on the card
  // matches what the filter lists (multi-worker gigs have no single
  // assignedWorkerId, so status is the reliable signal).
  static bool _isActive(Map d) => _HostGigsScreenState._activeStatuses
      .contains(d['status'] as String? ?? '');

  void _recompute() {
    final all = [..._quick, ..._open, ..._offered];
    setState(() {
      _total = all.length;
      _active = all.where((d) => _isActive(d)).length;
      _done = all.where((d) => d['status'] == 'completed').length;
    });
  }

  @override
  void initState() {
    super.initState();
    if (widget.uid.isEmpty) return;
    final db = FirebaseFirestore.instance;
    void onErr(Object e) {
      if (FirebaseAuth.instance.currentUser == null) return;
      debugPrint('[_StatsRow] stream error: $e');
    }

    _quickSub = db.collection('quick_gigs').where('hostId', isEqualTo: widget.uid).snapshots().listen((s) {
      _quick = s.docs.map((d) => d.data() as Map).toList();
      _recompute();
    }, onError: onErr);
    _openSub = db.collection('open_gigs').where('hostId', isEqualTo: widget.uid).snapshots().listen((s) {
      _open = s.docs.map((d) => d.data() as Map).toList();
      _recompute();
    }, onError: onErr);
    _offeredSub = db.collection('offered_gigs').where('hostId', isEqualTo: widget.uid).snapshots().listen((s) {
      _offered = s.docs.map((d) => d.data() as Map).toList();
      _recompute();
    }, onError: onErr);
  }

  @override
  void dispose() {
    _quickSub?.cancel();
    _openSub?.cancel();
    _offeredSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _StatCard(label: 'Posted', value: _total, color: kAmber)),
          const SizedBox(width: 10),
          Expanded(child: _StatCard(label: 'Active', value: _active, color: const Color(0xFF22C55E))),
          const SizedBox(width: 10),
          Expanded(child: _StatCard(label: 'Done', value: _done, color: kBlue)),
        ],
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  final String label;
  final int value;
  final Color color;
  const _StatCard(
      {required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '$value',
            style: TextStyle(
                color: color,
                fontSize: 22,
                fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          Text(label,
              style: TextStyle(color: kSub, fontSize: 12)),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Dropdown filter widget
// ─────────────────────────────────────────────────────────────────────────────
class GigDropdown extends StatelessWidget {
  final String value;
  final List<(String, String)> items;
  final ValueChanged<String> onChanged;

  const GigDropdown({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cardColor = Theme.of(context).cardColor;
    final divider = Theme.of(context).dividerColor;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isActive = value != 'all';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: isActive ? kAmber.withValues(alpha: 0.07) : cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isActive ? kAmber.withValues(alpha: 0.5) : divider,
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          dropdownColor: cardColor,
          icon: Icon(
            Icons.keyboard_arrow_down_rounded,
            color: isActive ? kAmber : kSub,
            size: 18,
          ),
          style: TextStyle(
            color: isActive ? kAmber : onSurface,
            fontSize: 13,
            fontWeight: isActive ? FontWeight.w600 : FontWeight.normal,
          ),
          items: items
              .map(
                (e) => DropdownMenuItem(
                  value: e.$1,
                  child: Text(
                    e.$2,
                    style: TextStyle(
                      color: e.$1 == value ? kAmber : onSurface,
                      fontSize: 13,
                      fontWeight: e.$1 == value
                          ? FontWeight.w600
                          : FontWeight.normal,
                    ),
                  ),
                ),
              )
              .toList(),
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Empty state
// ─────────────────────────────────────────────────────────────────────────────
class _EmptyGigsPlaceholder extends StatelessWidget {
  final String typeFilter;
  final String statusFilter;
  final bool hasAnyGigs;
  final VoidCallback onClearFilters;
  const _EmptyGigsPlaceholder({
    required this.typeFilter,
    required this.statusFilter,
    required this.hasAnyGigs,
    required this.onClearFilters,
  });

  static const _typeLabels = {
    'quick': 'quick',
    'open': 'open',
    'offered': 'offered',
  };
  static const _statusLabels = {
    'active': 'active',
    'looking': 'waiting',
    'no_worker': 'unfilled',
    'completed': 'completed',
    'cancelled': 'cancelled',
  };

  @override
  Widget build(BuildContext context) {
    final filtered = typeFilter != 'all' || statusFilter != 'all';
    final words = [
      if (statusFilter != 'all') _statusLabels[statusFilter] ?? statusFilter,
      if (typeFilter != 'all') _typeLabels[typeFilter] ?? typeFilter,
      'gigs',
    ].join(' ');
    final title = !hasAnyGigs ? 'No gigs yet' : 'No $words';
    final body = !hasAnyGigs
        ? 'Gigs you post will show up here.'
        : 'Try a different filter.';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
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
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              body,
              textAlign: TextAlign.center,
              style: TextStyle(color: kSub, fontSize: 13),
            ),
            if (hasAnyGigs && filtered) ...[
              const SizedBox(height: 12),
              TextButton(
                onPressed: onClearFilters,
                child: const Text(
                  'Clear filters',
                  style: TextStyle(
                    color: kAmber,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
