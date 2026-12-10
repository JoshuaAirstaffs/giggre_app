import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../core/services/cached_reads.dart';
import '../../core/theme/app_colors.dart';

// ── Pet care gigs ───────────────────────────────────────────────────────────
//
// Dog walking, pet sitting and the like ask the host two things a worker
// should know before accepting: how the pet behaves and whether it's
// vaccinated. Everything else (what pet, how many, feeding, medicine) goes in
// the gig description, whose placeholder asks for it ([kPetDescriptionHint]).
// Stored on the gig as one map:
//
//   petInfo {
//     behaviour       [kPetBehaviours keys]   optional
//     behaviourOther  String  what 'Other' means, when picked
//     vaccinated      'yes' | 'no' | 'unsure' optional
//   }
//
// Which gigs ask: see [PetCareRules].

const kPetInfoField = 'petInfo';

const kPetBehaviours = {
  'friendly': 'Friendly',
  'shy': 'Shy',
  'pulls_leash': 'Pulls on leash',
  'reactive_dogs': 'Reactive to other dogs',
  'wary_strangers': 'Wary of strangers',
  'needs_muzzle': 'Needs a muzzle',
  'other': 'Other', // host describes it in behaviourOther
};

/// Behaviours that only make sense for dogs — hidden on cat gigs.
const kDogOnlyBehaviours = {'pulls_leash', 'reactive_dogs', 'needs_muzzle'};

/// Behaviours a worker should notice before accepting — shown in orange.
const kPetWarningBehaviours = {
  'reactive_dogs',
  'wary_strangers',
  'needs_muzzle',
};
const kPetVaccinated = {'yes': 'Yes', 'no': 'No', 'unsure': 'Not sure'};

/// Description placeholder on pet gigs: the details the form doesn't ask.
const kPetDescriptionHint =
    'Tell the worker about your pet(s): type and breed, how many, size, '
    'feeding, medicine, leash or harness, anything to watch out for';

/// Orange for behaviour warnings (readable on light and dark).
const kPetWarning = Color(0xFFEA580C);

class PetInfo {
  final Set<String> behaviour;
  final String? vaccinated;
  final String behaviourOther;

  const PetInfo({
    this.behaviour = const {},
    this.vaccinated,
    this.behaviourOther = '',
  });

  /// What's saved: no 'Other' without its description.
  Set<String> get behaviourShown => behaviourOther.trim().isEmpty
      ? behaviour.difference({'other'})
      : behaviour;

  bool get isEmpty => behaviourShown.isEmpty && vaccinated == null;

  PetInfo copyWith({
    Set<String>? behaviour,
    String? vaccinated,
    bool clearVaccinated = false,
    String? behaviourOther,
  }) => PetInfo(
    behaviour: behaviour ?? this.behaviour,
    vaccinated: clearVaccinated ? null : (vaccinated ?? this.vaccinated),
    behaviourOther: behaviourOther ?? this.behaviourOther,
  );

  /// From a gig doc; null when the gig has no pet info.
  static PetInfo? fromData(Map<String, dynamic>? d) {
    final m = d?[kPetInfoField];
    if (m is! Map) return null;
    final b = m['behaviour'];
    final vac = m['vaccinated']?.toString();
    final info = PetInfo(
      behaviour: {
        if (b is List)
          for (final e in b)
            if (kPetBehaviours.containsKey(e.toString())) e.toString(),
      },
      vaccinated: kPetVaccinated.containsKey(vac) ? vac : null,
      behaviourOther: (m['behaviourOther'] as String? ?? '').trim(),
    );
    return info.isEmpty ? null : info;
  }

  Map<String, dynamic> toMap() {
    final saved = behaviourShown;
    return {
      // Keep the tile order, not the tap order.
      if (saved.isNotEmpty)
        'behaviour': kPetBehaviours.keys.where(saved.contains).toList(),
      if (saved.contains('other')) 'behaviourOther': behaviourOther.trim(),
      if (vaccinated != null) 'vaccinated': vaccinated,
    };
  }
}

/// Fields to write for a gig: the map when the host filled something in;
/// nothing on create, or a delete on edit, otherwise (so switching skills or
/// clearing it doesn't leave it behind).
Map<String, dynamic> petInfoFields({
  required bool isPetGig,
  required bool isEdit,
  required PetInfo info,
}) {
  if (!isPetGig || info.isEmpty) {
    return isEdit ? {kPetInfoField: FieldValue.delete()} : const {};
  }
  return {kPetInfoField: info.toMap()};
}

// ── Which gigs are pet gigs ─────────────────────────────────────────────────

/// Whole words that make a skill or task type a pet one, so "Dog Walking"
/// and "Cat Sitting" match but "Communication Skills" (has "cat") doesn't.
final _petWords = RegExp(
  r'\b(pets?|dogs?|cats?|puppy|puppies|kittens?|animals?)\b',
  caseSensitive: false,
);

/// A gig asks about the pet when its skill or task type is pet care:
///  • any task type in a GSIN category whose name has "pet" / "animal"
///    (e.g. Pet Care Services), and any skill linked to one;
///  • any skill or task type whose name has a pet word ([_petWords]).
/// Loaded from the library, so admins can add pet skills without an update.
class PetCareRules {
  PetCareRules._();
  static final PetCareRules instance = PetCareRules._();

  final Set<String> _skillNames = {};
  final Set<String> _taskTypeIds = {};
  final Map<String, String> _taskTypeNames = {};
  Future<void>? _loading;

  Future<void> ensureLoaded() => _loading ??= _load();

  /// After the posting screen re-fetched the library (TaskTypeField).
  Future<void> reload() => _loading = _load();

  Future<void> _load() async {
    try {
      final db = FirebaseFirestore.instance;
      final res = await Future.wait([
        CachedReads.query(
          db.collection('skills'),
          key: 'skills',
          maxAge: CachedReads.referenceMaxAge,
        ),
        CachedReads.query(
          db.collection('gsin_task_types'),
          key: 'gsin_task_types',
          maxAge: CachedReads.referenceMaxAge,
        ),
        CachedReads.query(
          db.collection('gsin_categories'),
          key: 'gsin_categories',
          maxAge: CachedReads.referenceMaxAge,
        ),
      ]);
      final petCategories = {
        for (final d in res[2].docs)
          if (_petWords.hasMatch((d.data()['name'] ?? '').toString())) d.id,
      };
      final petSkillIds = <String>{};
      for (final d in res[1].docs) {
        final name = (d.data()['name'] ?? '').toString();
        _taskTypeNames[d.id] = name;
        if (petCategories.contains(d.data()['categoryId']) ||
            _petWords.hasMatch(name)) {
          _taskTypeIds.add(d.id);
          final ids = d.data()['skillIds'];
          if (ids is List) petSkillIds.addAll(ids.map((e) => e.toString()));
        }
      }
      for (final d in res[0].docs) {
        final name = _key(d.data()['name']);
        if (name.isEmpty) continue;
        if (petSkillIds.contains(d.id) || _petWords.hasMatch(name)) {
          _skillNames.add(name);
        }
      }
    } catch (_) {
      _loading = null;
    }
  }

  static String _key(Object? v) => (v ?? '').toString().trim().toLowerCase();

  bool isPetSkill(String? skill) {
    final k = _key(skill);
    return k.isNotEmpty && (_skillNames.contains(k) || _petWords.hasMatch(k));
  }

  bool isPetTaskType(String? taskTypeId) =>
      taskTypeId != null &&
      taskTypeId.isNotEmpty &&
      _taskTypeIds.contains(taskTypeId);

  /// True when the skill / task type is about cats and not dogs ("Cat
  /// Sitting"), so the dog-only behaviours are left out.
  bool isCatOnly({String? skill, String? taskTypeId}) {
    final text = '${skill ?? ''} ${_taskTypeNames[taskTypeId] ?? ''}'
        .toLowerCase();
    final dog = RegExp(r'\b(dogs?|puppy|puppies)\b').hasMatch(text);
    final cat = RegExp(r'\b(cats?|kittens?)\b').hasMatch(text);
    return cat && !dog;
  }
}

// ── Form section ────────────────────────────────────────────────────────────

/// "About the pet(s)" on the post-gig forms: behaviour and vaccinated, both
/// optional. Built from the same segment tiles as the rest of the form
/// (like Flat / Hourly).
class PetInfoField extends StatelessWidget {
  const PetInfoField({
    super.key,
    required this.info,
    required this.onChanged,
    this.catOnly = false,
    this.accent = kBlue,
  });

  final PetInfo info;
  final ValueChanged<PetInfo> onChanged;

  /// Cat gig: leave out the leash / muzzle / other-dogs behaviours.
  final bool catOnly;

  /// The posting screen's colour, so the controls match the rest of the form.
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;

    Widget label(String text) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text.rich(
        TextSpan(
          text: text,
          children: [
            TextSpan(
              text: ' (optional)',
              style: TextStyle(color: kSub, fontWeight: FontWeight.normal),
            ),
          ],
        ),
        style: TextStyle(
          color: onSurface,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    );

    final behaviours = [
      for (final e in kPetBehaviours.entries)
        if (!catOnly || !kDogOnlyBehaviours.contains(e.key)) e,
    ];

    Widget behaviourTile(MapEntry<String, String> e) => _Tile(
      label: e.value,
      selected: info.behaviour.contains(e.key),
      accent: kPetWarningBehaviours.contains(e.key) ? kPetWarning : accent,
      onTap: () => onChanged(
        info.copyWith(
          behaviour: info.behaviour.contains(e.key)
              ? ({...info.behaviour}..remove(e.key))
              : {...info.behaviour, e.key},
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        label('Behaviour'),
        // Two per row; an odd one out keeps half the width.
        for (var i = 0; i < behaviours.length; i += 2) ...[
          if (i > 0) const SizedBox(height: 8),
          Row(
            children: [
              for (final j in [i, i + 1]) ...[
                if (j > i) const SizedBox(width: 8),
                Expanded(
                  child: j >= behaviours.length
                      ? const SizedBox.shrink()
                      : behaviourTile(behaviours[j]),
                ),
              ],
            ],
          ),
        ],
        if (info.behaviour.contains('other')) ...[
          const SizedBox(height: 10),
          TextFormField(
            key: const ValueKey('petBehaviourOther'),
            initialValue: info.behaviourOther,
            onChanged: (v) => onChanged(info.copyWith(behaviourOther: v)),
            autofocus: info.behaviourOther.isEmpty,
            maxLength: 200,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(color: onSurface, fontSize: 14),
            decoration: _fieldDecoration(
              context,
              accent,
              'Describe it, e.g. the black cat scratches when picked up',
            ),
          ),
        ],
        const SizedBox(height: 16),
        label('Vaccinated'),
        Row(
          children: [
            for (final (i, e) in kPetVaccinated.entries.indexed) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(
                child: _Tile(
                  label: e.value,
                  selected: info.vaccinated == e.key,
                  accent: accent,
                  onTap: () => onChanged(
                    info.vaccinated == e.key
                        ? info.copyWith(clearVaccinated: true)
                        : info.copyWith(vaccinated: e.key),
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

/// Same look as the form's other text fields (_buildTextField).
InputDecoration _fieldDecoration(
  BuildContext context,
  Color accent,
  String hint,
) {
  final border = Theme.of(context).dividerColor;
  OutlineInputBorder outline(Color c, [double w = 1]) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: BorderSide(color: c, width: w),
  );
  return InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(
      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.35),
      fontSize: 14,
    ),
    filled: true,
    fillColor: Theme.of(context).cardColor,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    border: outline(border),
    enabledBorder: outline(border),
    focusedBorder: outline(accent, 1.5),
  );
}

/// A selectable tile — the Flat / Hourly segment look.
class _Tile extends StatelessWidget {
  const _Tile({
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textColor = Theme.of(context).colorScheme.onSurface;
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          constraints: const BoxConstraints(minHeight: 44),
          alignment: Alignment.center,
          padding: EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: 0.15)
                : Theme.of(context).cardColor,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? accent : Theme.of(context).dividerColor,
            ),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            // Two lines rather than cut "Reactive to other dogs" on narrow phones.
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected ? accent : textColor,
              fontSize: 13,
              fontWeight: selected ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }
}

// ── Showing it ──────────────────────────────────────────────────────────────

/// Vaccination for gig cards ("Not vaccinated"); null when not given.
String? petCardLine(PetInfo p) => switch (p.vaccinated) {
  'yes' => 'Vaccinated',
  'no' => 'Not vaccinated',
  'unsure' => 'Vaccination unknown',
  _ => null,
};

/// The first warning behaviour ("Needs a muzzle"), for the card; null if none.
String? petCardWarning(PetInfo p) {
  for (final e in kPetBehaviours.entries) {
    if (kPetWarningBehaviours.contains(e.key) &&
        p.behaviourShown.contains(e.key)) {
      return e.value;
    }
  }
  return null;
}

/// The "PET INFO" block on gig details and the in-progress screens. Colours
/// come from the screen so it sits in either look (map sheet / active gig).
class PetInfoSummary extends StatelessWidget {
  const PetInfoSummary({
    super.key,
    required this.info,
    required this.labelStyle,
    required this.textColor,
    required this.mutedColor,
  });

  final PetInfo info;
  final TextStyle labelStyle;
  final Color textColor;
  final Color mutedColor;

  @override
  Widget build(BuildContext context) {
    final behaviours = [
      for (final e in kPetBehaviours.entries)
        if (e.key != 'other' && info.behaviourShown.contains(e.key)) e,
    ];
    final other = info.behaviourShown.contains('other')
        ? info.behaviourOther.trim()
        : '';

    Widget pill(String text, {bool warning = false}) {
      final c = warning ? kPetWarning : textColor;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: warning
              ? kPetWarning.withValues(alpha: 0.12)
              : mutedColor.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (warning) ...[
              const Icon(
                Icons.warning_amber_rounded,
                size: 13,
                color: kPetWarning,
              ),
              const SizedBox(width: 4),
            ],
            Text(
              text,
              style: TextStyle(
                color: c,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }

    // One labelled row per fact, so a worker can scan it like a form.
    Widget row(String label, Widget value) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(
                label,
                style: TextStyle(color: mutedColor, fontSize: 12.5),
              ),
            ),
          ),
          Expanded(child: value),
        ],
      ),
    );
    Text value(String text, {Color? color}) => Text(
      text,
      style: TextStyle(
        color: color ?? textColor,
        fontSize: 13,
        fontWeight: FontWeight.w600,
        height: 1.35,
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('PET INFO', style: labelStyle),
        const SizedBox(height: 2),
        if (behaviours.isNotEmpty || other.isNotEmpty)
          row(
            'Behaviour',
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (behaviours.isNotEmpty)
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final e in behaviours)
                        pill(
                          e.value,
                          warning: kPetWarningBehaviours.contains(e.key),
                        ),
                    ],
                  ),
                if (other.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(
                      top: behaviours.isNotEmpty ? 6 : 0,
                    ),
                    child: value(other),
                  ),
              ],
            ),
          ),
        if (info.vaccinated != null)
          row(
            'Vaccinated',
            value(
              kPetVaccinated[info.vaccinated]!,
              color: info.vaccinated == 'no' ? kPetWarning : null,
            ),
          ),
      ],
    );
  }
}
