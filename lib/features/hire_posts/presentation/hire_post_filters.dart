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
/// [kHireAnyRange] means no limit ("More than 50"), same as the website.
const int kHireAnyRange = 0;
const List<int> kHireRangeOptions = [1, 5, 10, 50, kHireAnyRange];
const int kHireDefaultRange = 10;

@immutable
class HireFilters {
  final String? skill;
  final int range;
  final HirePosted posted;
  final HireSort sort;

  const HireFilters({
    this.skill,
    this.range = kHireDefaultRange,
    this.posted = HirePosted.any,
    this.sort = HireSort.newest,
  });

  /// How many filters differ from the default (for the badge).
  int get activeCount =>
      (skill != null ? 1 : 0) +
      (range != kHireDefaultRange ? 1 : 0) +
      (posted != HirePosted.any ? 1 : 0) +
      (sort != HireSort.newest ? 1 : 0);

  /// Whether these filters hide more than the defaults do (sort alone
  /// doesn't hide posts, and a wider distance shows more, not fewer).
  bool get narrows =>
      skill != null ||
      posted != HirePosted.any ||
      (range != kHireAnyRange && range < kHireDefaultRange);

  bool get anyDistance => range == kHireAnyRange;

  double get rangeMeters => anyDistance
      ? double.infinity
      : DistanceUnits.toKm(range.toDouble()) * 1000;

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

/// Opens the filter sheet. [skills] is the skill catalog plus any skill
/// found on posts.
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
                        'Skills couldn\'t load. Check your connection.',
                        style: TextStyle(color: kSub, fontSize: 12.5),
                      )
                    else
                      _skillField(skills),
                    label('Distance'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final r in kHireRangeOptions)
                          _chip(
                            r == kHireAnyRange
                                ? 'More than 50 $unit'
                                : 'Within $r $unit',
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

  // One select-style field instead of a chip per skill: nearby posts can
  // carry dozens of skills. Tapping opens a searchable list.
  Widget _skillField(List<String> skills) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final selected = _f.skill;
    return Semantics(
      button: true,
      label: 'Skill filter: ${selected ?? 'Any skill'}',
      child: Material(
        color: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected != null ? kGold : Theme.of(context).dividerColor,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () async {
            final picked = await showModalBottomSheet<_SkillPick>(
              context: context,
              isScrollControlled: true,
              showDragHandle: true,
              builder: (_) => _SkillPickerSheet(
                skills: skills,
                selected: selected,
              ),
            );
            if (picked == null || !mounted) return;
            setState(() => _f = _f.copyWith(skill: () => picked.skill));
          },
          child: SizedBox(
            height: 48,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  if (selected != null) ...[
                    SkillIcon(selected, size: 16, color: kGoldText),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Text(
                      selected ?? 'Any skill',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: onSurface,
                        fontSize: 14,
                        fontWeight:
                            selected != null ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ),
                  Text(
                    '${skills.length} skills',
                    style: TextStyle(color: kSub, fontSize: 12),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.expand_more_rounded, color: kSub),
                ],
              ),
            ),
          ),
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

/// Result of the skill picker; `skill` null means "Any skill".
class _SkillPick {
  final String? skill;
  const _SkillPick(this.skill);
}

/// Searchable list of every skill.
class _SkillPickerSheet extends StatefulWidget {
  final List<String> skills;
  final String? selected;
  const _SkillPickerSheet({required this.skills, required this.selected});

  @override
  State<_SkillPickerSheet> createState() => _SkillPickerSheetState();
}

class _SkillPickerSheetState extends State<_SkillPickerSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final q = _query.trim().toLowerCase();
    final matches = [
      for (final s in widget.skills)
        if (q.isEmpty || s.toLowerCase().contains(q)) s,
    ];

    Widget row(String? skill) {
      final isSelected = widget.selected == skill;
      return ListTile(
        dense: true,
        leading: skill == null
            ? Icon(Icons.apps_rounded, size: 20, color: kSub)
            : SkillIcon(skill, size: 20, color: kSub),
        title: Text(
          skill ?? 'Any skill',
          style: TextStyle(
            color: onSurface,
            fontSize: 14,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
        trailing: isSelected
            ? Icon(Icons.check_rounded, color: kGoldText)
            : null,
        onTap: () => Navigator.pop(context, _SkillPick(skill)),
      );
    }

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.75,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  autofocus: false,
                  onChanged: (v) => setState(() => _query = v),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Search skills',
                    prefixIcon: const Icon(Icons.search_rounded),
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    if (q.isEmpty) row(null),
                    for (final s in matches) row(s),
                    if (matches.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'No skills match "${_query.trim()}".',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: kSub, fontSize: 13),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
