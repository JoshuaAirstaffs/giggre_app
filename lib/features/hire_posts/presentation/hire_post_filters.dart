import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/distance_units.dart';
import '../../../core/widgets/skill_icon.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  Filters for the hosts' "Workers for hire" list: skill, distance, how
//  recently it was posted, and newest / nearest order. Posts only live 14
//  days, so "posted" stops at "this week".
// ─────────────────────────────────────────────────────────────────────────────

enum HireSort { newest, nearest }

enum HirePosted { any, today, week }

/// Distance choices, in the host's own unit (km, or mi for US users).
const List<int> kHireRangeOptions = [1, 5, 10];
const int kHireMaxRange = 10;

@immutable
class HireFilters {
  final String? skill;
  final int range;
  final HirePosted posted;
  final HireSort sort;

  const HireFilters({
    this.skill,
    this.range = kHireMaxRange,
    this.posted = HirePosted.any,
    this.sort = HireSort.newest,
  });

  /// How many filters differ from the default (for the badge).
  int get activeCount =>
      (skill != null ? 1 : 0) +
      (range != kHireMaxRange ? 1 : 0) +
      (posted != HirePosted.any ? 1 : 0) +
      (sort != HireSort.newest ? 1 : 0);

  /// Sort alone doesn't hide posts; this says whether anything is hidden.
  bool get narrows =>
      skill != null || range != kHireMaxRange || posted != HirePosted.any;

  double get rangeMeters => DistanceUnits.toKm(range.toDouble()) * 1000;

  bool postedOk(DateTime? postedAt, DateTime now) {
    if (posted == HirePosted.any) return true;
    if (postedAt == null) return false;
    final age = now.difference(postedAt);
    return posted == HirePosted.today
        ? age < const Duration(hours: 24)
        : age < const Duration(days: 7);
  }

  HireFilters copyWith({
    String? Function()? skill,
    int? range,
    HirePosted? posted,
    HireSort? sort,
  }) => HireFilters(
    skill: skill != null ? skill() : this.skill,
    range: range ?? this.range,
    posted: posted ?? this.posted,
    sort: sort ?? this.sort,
  );
}

/// The filter button for a header: tune icon, gold with a count when any
/// filter is on.
class HireFilterButton extends StatelessWidget {
  final HireFilters filters;
  final VoidCallback onTap;
  const HireFilterButton({
    super.key,
    required this.filters,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final n = filters.activeCount;
    final on = n > 0;
    return Material(
      color: on ? kGold.withValues(alpha: 0.12) : Colors.transparent,
      shape: StadiumBorder(
        side: BorderSide(
          color: on ? kGold.withValues(alpha: 0.5) : Theme.of(context).dividerColor,
        ),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.tune_rounded,
                size: 15,
                color: on ? kGoldText : kSub,
              ),
              const SizedBox(width: 4),
              Text(
                on ? 'Filters · $n' : 'Filters',
                style: TextStyle(
                  color: on ? kGoldText : kSub,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens the filter sheet. [skills] are the skills found on nearby posts.
/// Returns the new filters, or null if dismissed.
Future<HireFilters?> showHireFiltersSheet(
  BuildContext context, {
  required HireFilters current,
  required List<String> skills,
}) {
  return showModalBottomSheet<HireFilters>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
    builder: (_) => _HireFiltersSheet(current: current, skills: skills),
  );
}

class _HireFiltersSheet extends StatefulWidget {
  final HireFilters current;
  final List<String> skills;
  const _HireFiltersSheet({required this.current, required this.skills});

  @override
  State<_HireFiltersSheet> createState() => _HireFiltersSheetState();
}

class _HireFiltersSheetState extends State<_HireFiltersSheet> {
  late HireFilters _f = widget.current;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final unit = DistanceUnits.unit;
    // Keep a chosen skill visible even if no nearby post has it any more.
    final skills = {
      ...widget.skills,
      if (_f.skill != null) _f.skill!,
    }.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    Widget label(String text) => Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 8),
      child: Text(
        text,
        style: TextStyle(
          color: onSurface,
          fontSize: 13,
          fontWeight: FontWeight.w700,
        ),
      ),
    );

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Filter posts',
                      style: TextStyle(
                        color: onSurface,
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  if (_f.activeCount > 0)
                    TextButton(
                      onPressed: () => setState(() => _f = const HireFilters()),
                      child: Text(
                        'Reset',
                        style: TextStyle(
                          color: kGoldText,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    label('Skill'),
                    if (skills.isEmpty)
                      Text(
                        'No skills on nearby posts yet.',
                        style: TextStyle(color: kSub, fontSize: 12.5),
                      )
                    else
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _chip(
                            'Any skill',
                            _f.skill == null,
                            () => setState(
                              () => _f = _f.copyWith(skill: () => null),
                            ),
                          ),
                          for (final s in skills)
                            _chip(
                              s,
                              _f.skill == s,
                              () => setState(
                                () => _f = _f.copyWith(skill: () => s),
                              ),
                              icon: SkillIcon(
                                s,
                                size: 13,
                                color: _f.skill == s ? Colors.white : kSub,
                              ),
                            ),
                        ],
                      ),
                    label('Distance'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final r in kHireRangeOptions)
                          _chip(
                            'Within $r $unit',
                            _f.range == r,
                            () => setState(() => _f = _f.copyWith(range: r)),
                          ),
                      ],
                    ),
                    label('Posted'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final (v, t) in const [
                          (HirePosted.any, 'Any time'),
                          (HirePosted.today, 'Today'),
                          (HirePosted.week, 'This week'),
                        ])
                          _chip(
                            t,
                            _f.posted == v,
                            () => setState(() => _f = _f.copyWith(posted: v)),
                          ),
                      ],
                    ),
                    label('Sort by'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final (v, t) in const [
                          (HireSort.newest, 'Newest'),
                          (HireSort.nearest, 'Nearest'),
                        ])
                          _chip(
                            t,
                            _f.sort == v,
                            () => setState(() => _f = _f.copyWith(sort: v)),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: SizedBox(
                width: double.infinity,
                height: 46,
                child: FilledButton(
                  onPressed: () => Navigator.pop(context, _f),
                  style: FilledButton.styleFrom(
                    backgroundColor: kGold,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'Show results',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chip(String text, bool selected, VoidCallback onTap, {Widget? icon}) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Material(
      color: selected ? kGold : Colors.transparent,
      shape: StadiumBorder(
        side: BorderSide(
          color: selected ? kGold : Theme.of(context).dividerColor,
        ),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[icon, const SizedBox(width: 5)],
              Text(
                text,
                style: TextStyle(
                  color: selected ? Colors.white : onSurface,
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
