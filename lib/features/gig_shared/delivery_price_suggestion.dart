import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

import '../../core/theme/app_colors.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/distance_units.dart';

// ── Suggested pay for delivery gigs ─────────────────────────────────────────
// While posting a pick-up → drop-off gig, suggests a pay range from the road
// distance between the two points. Only a suggestion: the host can use it or
// type their own amount (gig estimates stay optional and non-binding).
//
// Rates live in general_config/delivery_pricing so they can be tuned without
// a release:
//   { enabled: bool,               // false hides the suggestion
//     spread: 0.1,                 // range = price ± 10%
//     rates: { PHP: { base, perKm, minimum, step },
//              USD: { base, perKm, minimum, step } } }
// Missing doc / fields fall back to [DeliveryPricing.defaults].

class DeliveryRate {
  final double base;
  final double perKm;
  final double minimum;
  final double step; // rounding step, e.g. 5 → ₱125, ₱130

  const DeliveryRate({
    required this.base,
    required this.perKm,
    required this.minimum,
    required this.step,
  });

  static double _num(Object? v, double fallback) =>
      v is num && v >= 0 ? v.toDouble() : fallback;

  DeliveryRate merge(Object? raw) => raw is Map
      ? DeliveryRate(
          base: _num(raw['base'], base),
          perKm: _num(raw['perKm'], perKm),
          minimum: _num(raw['minimum'], minimum),
          step: _num(raw['step'], step) > 0 ? _num(raw['step'], step) : step,
        )
      : this;
}

class DeliveryPricing {
  final bool enabled;
  final double spread;
  final Map<String, DeliveryRate> rates;

  const DeliveryPricing({
    required this.enabled,
    required this.spread,
    required this.rates,
  });

  // Starting values until the admin config is set. Placeholders — tune them
  // in general_config/delivery_pricing.
  static const defaults = DeliveryPricing(
    enabled: true,
    spread: 0.1,
    rates: {
      'PHP': DeliveryRate(base: 50, perKm: 12, minimum: 80, step: 5),
      'USD': DeliveryRate(base: 4, perKm: 1.2, minimum: 6, step: 0.5),
    },
  );

  static DeliveryPricing? _cached;
  static DateTime? _cachedAt;

  /// Re-read at most every 10 minutes; on a read error the defaults are used.
  static Future<DeliveryPricing> load() async {
    final at = _cachedAt;
    if (_cached != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 10)) {
      return _cached!;
    }
    try {
      final d = (await FirebaseFirestore.instance
              .collection('general_config')
              .doc('delivery_pricing')
              .get()
              .timeout(const Duration(seconds: 8)))
          .data();
      final rawRates = d?['rates'];
      final spread = d?['spread'];
      _cached = DeliveryPricing(
        enabled: d?['enabled'] != false,
        spread: spread is num && spread >= 0 && spread < 1
            ? spread.toDouble()
            : defaults.spread,
        rates: {
          for (final e in defaults.rates.entries)
            e.key: e.value.merge(rawRates is Map ? rawRates[e.key] : null),
        },
      );
      _cachedAt = DateTime.now();
    } catch (e) {
      debugPrint('[DeliveryPricing] load failed: $e');
      _cached ??= defaults;
    }
    return _cached!;
  }

  DeliveryRate rateFor(String currency) =>
      rates[currency] ?? rates['USD'] ?? defaults.rates['USD']!;

  /// Suggested (low, mid, high) for [km] of road.
  ({double low, double mid, double high}) suggest(double km, String currency) {
    final r = rateFor(currency);
    final price = max(r.minimum, r.base + r.perKm * km);
    double round(double v) => (v / r.step).round() * r.step;
    return (
      low: max(r.minimum, round(price * (1 - spread))),
      mid: round(price),
      high: round(price * (1 + spread)),
    );
  }
}

/// Road distance (km) and drive time (min) between two points from OSRM.
/// Falls back to the straight line × 1.3 when the router can't be reached
/// ([roadKnown] false).
Future<({double km, int? minutes, bool roadKnown})> deliveryRouteEstimate(
  double fromLat,
  double fromLng,
  double toLat,
  double toLng,
) async {
  final straightKm =
      Geolocator.distanceBetween(fromLat, fromLng, toLat, toLng) / 1000;
  try {
    final uri = Uri.parse(
      'https://router.project-osrm.org/route/v1/driving/'
      '$fromLng,$fromLat;$toLng,$toLat?overview=false',
    );
    final res = await http.get(uri).timeout(const Duration(seconds: 8));
    if (res.statusCode == 200) {
      final routes = (jsonDecode(res.body) as Map<String, dynamic>)['routes'];
      if (routes is List && routes.isNotEmpty) {
        final r = routes.first as Map<String, dynamic>;
        final m = (r['distance'] as num?)?.toDouble();
        final s = (r['duration'] as num?)?.toDouble();
        if (m != null && m > 0) {
          return (
            km: m / 1000,
            minutes: s == null ? null : max(1, (s / 60).round()),
            roadKnown: true,
          );
        }
      }
    }
  } catch (e) {
    debugPrint('[DeliveryPricing] route lookup failed: $e');
  }
  return (km: straightKm * 1.3, minutes: null, roadKnown: false);
}

/// "Suggested pay" card for the drop-off section of the posting screens.
/// Shows once both points are set; [onUse] fills the amount field.
// Same green as the drop-off point field, so the card reads as part of it.
const _kGreen = Color(0xFF16A34A);

class DeliveryPriceSuggestion extends StatefulWidget {
  final double? pickupLat;
  final double? pickupLng;
  final double? dropoffLat;
  final double? dropoffLng;
  final String currency;
  final ValueChanged<double> onUse;

  /// The Amount field, so the button shows "Amount set" while it holds the
  /// suggestion (and flips back if the host types something else).
  final TextEditingController? amountController;

  const DeliveryPriceSuggestion({
    super.key,
    required this.pickupLat,
    required this.pickupLng,
    required this.dropoffLat,
    required this.dropoffLng,
    required this.currency,
    required this.onUse,
    this.amountController,
  });

  @override
  State<DeliveryPriceSuggestion> createState() =>
      _DeliveryPriceSuggestionState();
}

class _DeliveryPriceSuggestionState extends State<DeliveryPriceSuggestion> {
  DeliveryPricing? _pricing;
  ({double km, int? minutes, bool roadKnown})? _route;
  bool _loading = false;
  int _request = 0;

  bool get _hasPoints =>
      widget.pickupLat != null &&
      widget.pickupLng != null &&
      widget.dropoffLat != null &&
      widget.dropoffLng != null;

  @override
  void initState() {
    super.initState();
    widget.amountController?.addListener(_onAmountChanged);
    // US → miles; rebuild once the region is known.
    DistanceUnits.region.addListener(_onAmountChanged);
    DistanceUnits.ensure(context);
    _refresh();
  }

  void _onAmountChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.amountController?.removeListener(_onAmountChanged);
    DistanceUnits.region.removeListener(_onAmountChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(DeliveryPriceSuggestion old) {
    super.didUpdateWidget(old);
    if (old.amountController != widget.amountController) {
      old.amountController?.removeListener(_onAmountChanged);
      widget.amountController?.addListener(_onAmountChanged);
    }
    if (old.pickupLat != widget.pickupLat ||
        old.pickupLng != widget.pickupLng ||
        old.dropoffLat != widget.dropoffLat ||
        old.dropoffLng != widget.dropoffLng) {
      _refresh();
    }
  }

  Future<void> _refresh() async {
    final id = ++_request;
    if (!_hasPoints) {
      setState(() => _route = null);
      final pricing = await DeliveryPricing.load();
      if (mounted && id == _request) setState(() => _pricing = pricing);
      return;
    }
    setState(() => _loading = true);
    final results = await Future.wait<Object>([
      DeliveryPricing.load(),
      deliveryRouteEstimate(
        widget.pickupLat!,
        widget.pickupLng!,
        widget.dropoffLat!,
        widget.dropoffLng!,
      ),
    ]);
    // A newer pick-up / drop-off came in while this one was loading.
    if (!mounted || id != _request) return;
    setState(() {
      _pricing = results[0] as DeliveryPricing;
      _route = results[1] as ({double km, int? minutes, bool roadKnown});
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pricing = _pricing;
    final route = _route;
    final Widget child;
    if (!_hasPoints || (pricing != null && !pricing.enabled)) {
      child = const SizedBox(key: ValueKey('none'), width: double.infinity);
    } else if (_loading || pricing == null || route == null) {
      child = Padding(
        key: const ValueKey('loading'),
        padding: const EdgeInsets.only(top: 10),
        child: Row(
          children: [
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 10),
            Text(
              'Working out a suggested pay…',
              style: TextStyle(color: kSub, fontSize: 12.5),
            ),
          ],
        ),
      );
    } else {
      child = _buildCard(context, pricing, route);
    }
    return AnimatedSize(
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 250),
        child: child,
      ),
    );
  }

  Widget _buildCard(
    BuildContext context,
    DeliveryPricing pricing,
    ({double km, int? minutes, bool roadKnown}) route,
  ) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final s = pricing.suggest(route.km, widget.currency);
    String fmt(double v) {
      final sym = CurrencyFormatter.symbol(widget.currency);
      return v == v.roundToDouble()
          ? CurrencyFormatter.format(v, widget.currency)
          : '$sym${v.toStringAsFixed(2)}';
    }

    // km, or miles for US users (DistanceUnits).
    final shown = DistanceUnits.format(route.km * 1000);
    final distance = route.roadKnown
        ? '$shown by road'
            '${route.minutes != null ? ' · ~${route.minutes} min drive' : ''}'
        : 'about $shown';

    final current = double.tryParse(widget.amountController?.text.trim() ?? '');
    final applied = current != null && (current - s.mid).abs() < 0.005;

    return Container(
      key: const ValueKey('card'),
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _kGreen.withValues(alpha: 0.35), width: 1.5),
        boxShadow: [
          BoxShadow(
            color: _kGreen.withValues(alpha: isDark ? 0 : 0.08),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: _kGreen.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.payments_rounded,
                  color: _kGreen,
                  size: 16,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'SUGGESTED PAY',
                style: const TextStyle(
                  color: _kGreen,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6,
                ),
              ),
              const Spacer(),
              // What the Amount field holds right now.
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: applied
                      ? _kGreen.withValues(alpha: 0.12)
                      : onSurface.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  current != null && current > 0
                      ? 'Your amount: ${fmt(current)}'
                      : 'No amount yet',
                  style: TextStyle(
                    color: applied ? _kGreen : onSurface.withValues(alpha: 0.7),
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${fmt(s.low)} – ${fmt(s.high)}',
            style: TextStyle(
              color: onSurface,
              fontSize: 18,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            distance,
            style: TextStyle(
              color: onSurface.withValues(alpha: 0.75),
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Based on distance only. Consider paying more for heavy or bulky '
            'items, or if the worker has to wait at the pick-up.',
            style: TextStyle(color: kSub, fontSize: 12, height: 1.35),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 46,
            child: applied
                ? OutlinedButton.icon(
                    onPressed: null,
                    icon: const Icon(Icons.check_circle_rounded, size: 20),
                    label: Text(
                      'Amount set to ${fmt(s.mid)}',
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      disabledForegroundColor: _kGreen,
                      side: const BorderSide(color: _kGreen),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  )
                : FilledButton.icon(
                    onPressed: () {
                      widget.onUse(s.mid);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'Amount set to ${fmt(s.mid)}',
                            style: const TextStyle(color: Colors.white),
                          ),
                          // Same green as the app's other success messages.
                          backgroundColor: Colors.green[700],
                          behavior: SnackBarBehavior.floating,
                          duration: const Duration(seconds: 2),
                        ),
                      );
                    },
                    icon: const Icon(Icons.touch_app_rounded, size: 20),
                    label: Text(
                      'Use ${fmt(s.mid)} as the amount',
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: _kGreen,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
