import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// Numbered pager under a dashboard list (Option P of the pagination
/// mockup): "Showing 11–20 of 74 gigs", then ‹ 1 2 3 … 8 ›.
///
/// Only draws the controls; the list itself shows
/// `items.skip(page * pageSize).take(pageSize)`. Hidden when everything
/// fits on one page.
class ListPager extends StatelessWidget {
  /// Current page, 0-based.
  final int page;
  final int totalItems;
  final int pageSize;
  final ValueChanged<int> onPageChanged;

  /// Fill of the current page (blue for worker, gold for host).
  final Color accent;
  final Color onAccent;

  /// Plural noun for the "Showing" line, e.g. "gigs".
  final String noun;

  const ListPager({
    super.key,
    required this.page,
    required this.totalItems,
    required this.onPageChanged,
    this.pageSize = 10,
    this.accent = kBlue,
    this.onAccent = Colors.white,
    this.noun = 'gigs',
  });

  static int pageCount(int totalItems, int pageSize) =>
      totalItems <= 0 ? 1 : (totalItems + pageSize - 1) ~/ pageSize;

  /// Page numbers to show (1-based); null is an ellipsis. Always the first
  /// and last page and the ones next to the current one.
  static List<int?> visiblePages(int current, int count) {
    if (count <= 5) return [for (var i = 1; i <= count; i++) i];
    final set = <int>{1, count, current - 1, current, current + 1};
    if (current <= 2) set.addAll([1, 2, 3]);
    if (current >= count - 1) set.addAll([count - 2, count - 1, count]);
    final sorted = set.where((p) => p >= 1 && p <= count).toList()..sort();
    final out = <int?>[];
    for (var i = 0; i < sorted.length; i++) {
      if (i > 0) {
        final gap = sorted[i] - sorted[i - 1];
        // One missing number is shown as itself, not as "…".
        if (gap == 2) {
          out.add(sorted[i] - 1);
        } else if (gap > 2) {
          out.add(null);
        }
      }
      out.add(sorted[i]);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final count = pageCount(totalItems, pageSize);
    if (count <= 1) return const SizedBox.shrink();
    final int current = (page < 0 ? 0 : (page > count - 1 ? count - 1 : page)) + 1;
    final from = (current - 1) * pageSize + 1;
    final to = current * pageSize < totalItems ? current * pageSize : totalItems;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    // Full width so it centres even inside a start-aligned Column.
    return Container(
      width: double.infinity,
      alignment: Alignment.center,
      padding: const EdgeInsets.only(top: 6, bottom: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text.rich(
            TextSpan(
              style: TextStyle(color: kSub, fontSize: 12),
              children: [
                const TextSpan(text: 'Showing '),
                TextSpan(
                  text: '$from–$to',
                  style: TextStyle(color: onSurface, fontWeight: FontWeight.w700),
                ),
                const TextSpan(text: ' of '),
                TextSpan(
                  text: '$totalItems',
                  style: TextStyle(color: onSurface, fontWeight: FontWeight.w700),
                ),
                TextSpan(text: ' $noun'),
              ],
            ),
          ),
          const SizedBox(height: 10),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _PagerButton(
                  semantics: 'Previous page',
                  onTap: current > 1 ? () => onPageChanged(current - 2) : null,
                  child: const Icon(Icons.chevron_left_rounded, size: 20),
                ),
                for (final p in visiblePages(current, count)) ...[
                  const SizedBox(width: 5),
                  if (p == null)
                    SizedBox(
                      width: 20,
                      child: Text('…', textAlign: TextAlign.center, style: TextStyle(color: kSub)),
                    )
                  else
                    _PagerButton(
                      semantics: 'Page $p of $count',
                      selected: p == current,
                      accent: accent,
                      onAccent: onAccent,
                      onTap: p == current ? null : () => onPageChanged(p - 1),
                      child: Text('$p'),
                    ),
                ],
                const SizedBox(width: 5),
                _PagerButton(
                  semantics: 'Next page',
                  onTap: current < count ? () => onPageChanged(current) : null,
                  child: const Icon(Icons.chevron_right_rounded, size: 20),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PagerButton extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  final bool selected;
  final Color accent;
  final Color onAccent;
  final String semantics;

  const _PagerButton({
    required this.child,
    required this.onTap,
    required this.semantics,
    this.selected = false,
    this.accent = kBlue,
    this.onAccent = Colors.white,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final enabled = onTap != null || selected;
    final fg = selected
        ? onAccent
        : enabled
            ? theme.colorScheme.onSurface
            : kSub.withValues(alpha: 0.5);
    return Semantics(
      button: true,
      selected: selected,
      enabled: onTap != null,
      label: semantics,
      excludeSemantics: true,
      child: Material(
        color: selected ? accent : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: selected
              ? BorderSide.none
              : BorderSide(
                  color: dark ? kBorder : Colors.grey.withValues(alpha: 0.3),
                ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: SizedBox(
            width: 36,
            height: 36,
            child: Center(
              child: DefaultTextStyle.merge(
                style: TextStyle(color: fg, fontSize: 13.5, fontWeight: FontWeight.w700),
                child: IconTheme.merge(data: IconThemeData(color: fg), child: child),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
