import 'package:flutter/material.dart';
import '../../../core/widgets/skeleton.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:provider/provider.dart';
import '../../../core/providers/current_user_provider.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/models/submitted_rating.dart';
import '../../../core/services/rating_service.dart';
import '../../../core/utils/gig_area.dart';
import '../../gig_shared/post_gig_actions.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  Gig History Screen — all completed gigs for the current worker
// ─────────────────────────────────────────────────────────────────────────────

class GigHistoryScreen extends StatefulWidget {
  const GigHistoryScreen({super.key});

  @override
  State<GigHistoryScreen> createState() => _GigHistoryScreenState();
}

class _GigHistoryScreenState extends State<GigHistoryScreen> {
  bool _loading = true;
  List<_HistoryItem> _items = [];
  Map<String, double> _earningsByCode = {};
  // null = no filter ("All"). Chip row only shows once the worker has
  // actually earned in more than one currency.
  String? _currencyFilter;

  List<String> get _availableCurrencies =>
      (_items.map((i) => i.currencyCode).toSet().toList()..sort());

  List<_HistoryItem> get _filteredItems => _currencyFilter == null
      ? _items
      : _items.where((i) => i.currencyCode == _currencyFilter).toList();

  /// The ratings this worker has already given, resolved once for the whole
  /// list so each row doesn't cost its own read — and so a rated row can show
  /// the stars and review it left. Null means the lookup failed; each card
  /// then resolves itself rather than the list silently offering to re-rate
  /// everything.
  Map<String, SubmittedRating>? _ratingsGiven;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) {
      setState(() => _loading = false);
      return;
    }

    final gigResults = await Future.wait([
      _fetchCollection('quick_gigs', uid, 'Quick'),
      _fetchCollection('open_gigs', uid, 'Open'),
      _fetchCollection('offered_gigs', uid, 'Offered'),
      _fetchMultiWorkerCompletions(uid),
    ]);
    Map<String, SubmittedRating>? ratingsGiven;
    try {
      ratingsGiven = await RatingService.ratingsGivenBy(uid);
    } catch (e) {
      debugPrint('[GigHistoryScreen] ratings-given lookup failed: $e');
    }
    final userDoc = await FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .get();

    final all = gigResults.expand((e) => e).toList()
      ..sort((a, b) => b.completedAt.compareTo(a.completedAt));

    final earningsData =
        ((userDoc.data() ?? {})['earnings'] as Map<String, dynamic>?) ?? {};
    final rawTotal = (earningsData['total'] as Map<String, dynamic>?) ?? {};
    final byCode = rawTotal.map(
      (k, v) => MapEntry(k, (v as num?)?.toDouble() ?? 0.0),
    );

    if (!mounted) return;
    setState(() {
      _items = all;
      _ratingsGiven = ratingsGiven;
      _earningsByCode = Map<String, double>.from(byCode);
      _loading = false;
    });
  }

  Future<List<_HistoryItem>> _fetchCollection(
    String collection,
    String uid,
    String type,
  ) async {
    final snap = await FirebaseFirestore.instance
        .collection(collection)
        .where('workerId', isEqualTo: uid)
        .where('status', isEqualTo: 'completed')
        .get();

    return snap.docs.map((doc) {
      final d = doc.data();
      final completedAt =
          (d['completedAt'] as Timestamp?)?.toDate() ??
          (d['createdAt'] as Timestamp?)?.toDate() ??
          DateTime.now();
      // `finalAmount` is what the host's payment flow actually confirmed
      // (hourly-computed, flat, or manually adjusted) — `budget` alone is
      // only the posting-time estimate, wrong for any completed hourly gig.
      final finalAmount =
          (d['finalAmount'] as num?)?.toDouble() ??
          (d['adjustedAmount'] as num?)?.toDouble();
      return _HistoryItem(
        id: doc.id,
        type: type,
        title: d['title'] as String? ?? type,
        area: _areaOf(d),
        budget: finalAmount ?? (d['budget'] as num?)?.toDouble() ?? 0,
        currencyCode: (d['currencyCode'] as String?) ?? 'USD',
        completedAt: completedAt,
        hostName: d['hostName'] as String? ?? '',
        gigId: doc.id,
        gigCollection: collection,
        hostId: d['hostId'] as String? ?? '',
        workerSlots: (d['workerSlots'] as num?)?.toInt() ?? 1,
      );
    }).toList();
  }

  /// "City, Province" for a gig doc: no street, since a finished gig's
  /// location is often someone's home or workplace.
  static String _areaOf(Map<String, dynamic>? d) {
    if (d == null) return '';
    final place = <String, String>{
      for (final MapEntry(:key, :value)
          in ((d['place'] as Map?) ?? const {}).entries)
        if (key is String && value is String) key: value,
    };
    return gigAreaLabel(d['address'] as String? ?? '', place);
  }

  // Multi-worker gigs: this worker's own completion lives on their
  // `workers/{uid}` subcollection doc (rate/completedAt/etc.), not on the
  // top-level gig doc's `workerId`/`status` fields — those top-level fields
  // are never set for a multi-worker gig, so _fetchCollection's per-collection
  // queries above would silently miss these entirely without this fallback.
  Future<List<_HistoryItem>> _fetchMultiWorkerCompletions(String uid) async {
    final slotSnap = await FirebaseFirestore.instance
        .collectionGroup('workers')
        .where('workerId', isEqualTo: uid)
        .where('status', isEqualTo: 'completed')
        .get();
    if (slotSnap.docs.isEmpty) return [];

    final items = await Future.wait(slotSnap.docs.map((doc) async {
      final d = doc.data();
      final gigId = d['gigId'] as String?;
      final gigCollection = d['gigCollection'] as String?;
      if (gigId == null || gigCollection == null) return null;
      final typeLabel = gigCollection == 'quick_gigs'
          ? 'Quick'
          : gigCollection == 'offered_gigs'
              ? 'Offered'
              : 'Open';
      final gigSnap = await FirebaseFirestore.instance
          .collection(gigCollection)
          .doc(gigId)
          .get();
      final gigData = gigSnap.data();
      final completedAt = (d['completedAt'] as Timestamp?)?.toDate() ??
          (d['acceptedAt'] as Timestamp?)?.toDate() ??
          DateTime.now();
      // `finalAmount` lives on this same worker-slot doc (written by
      // _confirmWorkerSlotCompleted) — `rate` alone is only the
      // posting-time estimate, wrong for a completed hourly gig.
      final finalAmount =
          (d['finalAmount'] as num?)?.toDouble() ??
          (d['adjustedAmount'] as num?)?.toDouble();
      return _HistoryItem(
        id: '${gigId}_${doc.id}',
        type: typeLabel,
        title: gigData?['title'] as String? ?? typeLabel,
        area: _areaOf(gigData),
        budget: finalAmount ?? (d['rate'] as num?)?.toDouble() ?? 0,
        currencyCode: (d['currencyCode'] as String?) ?? 'USD',
        completedAt: completedAt,
        hostName: d['hostName'] as String? ?? gigData?['hostName'] as String? ?? '',
        gigId: gigId,
        gigCollection: gigCollection,
        hostId: d['hostId'] as String? ?? gigData?['hostId'] as String? ?? '',
        slotWorkerId: uid,
        workerSlots: (gigData?['workerSlots'] as num?)?.toInt() ?? 1,
      );
    }));
    return items.whereType<_HistoryItem>().toList();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final filtered = _filteredItems;
    final filter = _currencyFilter;
    // Filtered to one currency: show just that currency's total rather
    // than the full multi-currency breakdown — otherwise unchanged.
    final headerEarnings = filter == null
        ? _earningsByCode
        : {filter: _earningsByCode[filter] ?? 0};

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Column(
        children: [
          _GigHistoryHeader(
            isDark: isDark,
            earningsByCode: headerEarnings,
            gigCount: filtered.length,
          ),
          if (_availableCurrencies.length > 1)
            _CurrencyFilterBar(
              currencies: _availableCurrencies,
              selected: _currencyFilter,
              onSelected: (c) => setState(() => _currencyFilter = c),
            ),
          Expanded(
            child: _loading
                ? const SkeletonCards()
                : filtered.isEmpty
                    ? _EmptyState(onSurface: onSurface)
                    : RefreshIndicator(
                        color: kBlue,
                        onRefresh: _load,
                        child: ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                          itemCount: filtered.length,
                          itemBuilder: (ctx, i) {
                            final prev = i > 0 ? filtered[i - 1] : null;
                            final item = filtered[i];
                            final showHeader = prev == null ||
                                !_sameMonth(prev.completedAt, item.completedAt);
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (showHeader) _MonthHeader(date: item.completedAt),
                                _GigHistoryCard(
                                  item: item,
                                  ratingsGiven: _ratingsGiven,
                                ),
                                const SizedBox(height: 10),
                              ],
                            );
                          },
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  bool _sameMonth(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month;
}

// ─────────────────────────────────────────────────────────────────────────────
//  Data model
// ─────────────────────────────────────────────────────────────────────────────

class _HistoryItem {
  final String id;
  final String type;
  final String title;

  /// City and province only ("Cordon, Isabela"), never the street.
  final String area;
  final double budget;
  final String currencyCode;
  final DateTime completedAt;
  final String hostName;
  final int workerSlots;

  /// The gig's own path — distinct from [id], which is only a list key and
  /// carries the slot doc id too on multi-worker gigs. Rating and reporting
  /// need the real one.
  final String gigId;
  final String gigCollection;
  final String hostId;

  /// Set on multi-worker gigs, where this worker's completion (and their
  /// rating of the host) is scoped to their own slot doc.
  final String? slotWorkerId;

  const _HistoryItem({
    required this.id,
    required this.type,
    required this.title,
    required this.area,
    required this.budget,
    required this.currencyCode,
    required this.completedAt,
    required this.hostName,
    required this.gigId,
    required this.gigCollection,
    required this.hostId,
    this.slotWorkerId,
    this.workerSlots = 1,
  });

  bool get isMultiWorker => workerSlots > 1;
}

// ─────────────────────────────────────────────────────────────────────────────
//  Header
// ─────────────────────────────────────────────────────────────────────────────

class _GigHistoryHeader extends StatelessWidget {
  final bool isDark;
  final Map<String, double> earningsByCode;
  final int gigCount;

  const _GigHistoryHeader({
    required this.isDark,
    required this.earningsByCode,
    required this.gigCount,
  });

  @override
  Widget build(BuildContext context) {
    final sortedEntries = earningsByCode.isEmpty
        ? [MapEntry(context.watch<CurrentUserProvider>().currencyCode, 0.0)]
        : (earningsByCode.entries.toList()
            ..sort((a, b) => a.key.compareTo(b.key)));

    final earningsValue = sortedEntries
        .map((e) => CurrencyFormatter.format(e.value, e.key))
        .join('  ·  ');

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: isDark
              ? [const Color(0xFF0A1628), const Color(0xFF0F2040)]
              : [const Color(0xFF046BD2), const Color(0xFF1E88E5)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  GestureDetector(
                    onTap: () => Navigator.pop(context),
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.arrow_back_ios_new_rounded,
                        color: Colors.white,
                        size: 16,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Text(
                    'Gig History',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: _StatChip(
                      label: 'Total Gigs',
                      value: '$gigCount',
                      icon: Icons.work_history_rounded,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _StatChip(
                      label: 'Total Earned',
                      value: earningsValue,
                      icon: Icons.payments_rounded,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatChip extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;

  const _StatChip({
    required this.label,
    required this.value,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(icon, color: Colors.white.withValues(alpha: 0.8), size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  label,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.65),
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Currency filter — only shown once the worker has earned in more than
//  one currency (mixed quick/open/offered gigs across countries).
// ─────────────────────────────────────────────────────────────────────────────

class _CurrencyFilterBar extends StatelessWidget {
  final List<String> currencies;
  final String? selected;
  final ValueChanged<String?> onSelected;

  const _CurrencyFilterBar({
    required this.currencies,
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    Widget chip(String label, String? value) {
      final isSelected = selected == value;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: GestureDetector(
          onTap: () => onSelected(value),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            decoration: BoxDecoration(
              color: isSelected
                  ? kBlue.withValues(alpha: 0.15)
                  : (isDark
                        ? Colors.white.withValues(alpha: 0.05)
                        : Colors.black.withValues(alpha: 0.04)),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isSelected ? kBlue : Theme.of(context).dividerColor,
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: isSelected ? kBlue : onSurface,
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: SizedBox(
        height: 34,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [chip('All', null), ...currencies.map((c) => chip(c, c))],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Month separator
// ─────────────────────────────────────────────────────────────────────────────

class _MonthHeader extends StatelessWidget {
  final DateTime date;
  const _MonthHeader({required this.date});

  static const _months = [
    '',
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Text(
        '${_months[date.month]} ${date.year}',
        style: TextStyle(
          color: kSub,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Card
// ─────────────────────────────────────────────────────────────────────────────

class _GigHistoryCard extends StatelessWidget {
  final _HistoryItem item;
  final Map<String, SubmittedRating>? ratingsGiven;
  const _GigHistoryCard({required this.item, this.ratingsGiven});

  Color get _typeColor {
    switch (item.type) {
      case 'Quick':
        return kAmber;
      case 'Open':
        return const Color(0xFF10B981);
      default:
        return kBlue;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cardColor = Theme.of(context).cardColor;
    final divider = Theme.of(context).dividerColor;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    final d = item.completedAt;
    final dateStr =
        '${d.month}/${d.day}/${d.year}  ${_hour(d.hour)}:${d.minute.toString().padLeft(2, '0')} ${d.hour >= 12 ? 'PM' : 'AM'}';

    return Container(
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: divider),
      ),
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: _typeColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              Icons.check_circle_rounded,
              color: _typeColor,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.title,
                        style: TextStyle(
                          color: onSurface,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '+${CurrencyFormatter.format(item.budget, item.currencyCode)}',
                      style: const TextStyle(
                        color: Color(0xFF10B981),
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    _TypeBadge(label: item.type, color: _typeColor),
                    if (item.isMultiWorker) ...[
                      const SizedBox(width: 6),
                      _TypeBadge(
                        label: '1 of ${item.workerSlots} workers',
                        color: const Color(0xFF10B981),
                      ),
                    ],
                    if (item.hostName.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'by ${item.hostName}',
                          style: TextStyle(color: kSub, fontSize: 11),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ],
                ),
                // City and province only, never the street: a finished
                // gig's location is often someone's home or workplace.
                if (item.area.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(
                        Icons.location_on_rounded,
                        color: kSub,
                        size: 12,
                      ),
                      const SizedBox(width: 3),
                      Expanded(
                        child: Text(
                          item.area,
                          style: TextStyle(color: kSub, fontSize: 11),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(
                      Icons.access_time_rounded,
                      color: kSub,
                      size: 11,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      dateStr,
                      style: TextStyle(color: kSub, fontSize: 11),
                    ),
                  ],
                ),
                // The rating dialog is offered once, at payment confirmation,
                // and can be skipped; reporting a host had no post-completion
                // entry point at all. Both live here for every finished gig.
                if (item.hostId.isNotEmpty &&
                    item.gigCollection.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  PostGigActions(
                    gigId: item.gigId,
                    gigCollection: item.gigCollection,
                    gigTitle: item.title,
                    rateeId: item.hostId,
                    rateeName:
                        item.hostName.isEmpty ? 'Host' : item.hostName,
                    rateeRole: RateeRole.host,
                    slotWorkerId: item.slotWorkerId,
                    surface: 'gig_history',
                    compact: true,
                    ratingsGiven: ratingsGiven,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  int _hour(int h) => h == 0
      ? 12
      : h > 12
      ? h - 12
      : h;
}

class _TypeBadge extends StatelessWidget {
  final String label;
  final Color color;
  const _TypeBadge({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Empty state
// ─────────────────────────────────────────────────────────────────────────────

class _EmptyState extends StatelessWidget {
  final Color onSurface;
  const _EmptyState({required this.onSurface});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.work_history_outlined,
            size: 64,
            color: onSurface.withValues(alpha: 0.2),
          ),
          const SizedBox(height: 16),
          Text(
            'No completed gigs yet',
            style: TextStyle(
              color: onSurface.withValues(alpha: 0.5),
              fontSize: 16,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Your finished gigs will appear here',
            style: TextStyle(color: kSub, fontSize: 13),
          ),
        ],
      ),
    );
  }
}
