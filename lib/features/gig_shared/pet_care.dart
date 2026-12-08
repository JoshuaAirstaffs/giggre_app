import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../core/services/cached_reads.dart';
import '../../core/theme/app_colors.dart';

// ── Pet care gigs ───────────────────────────────────────────────────────────
//
// Dog walking, pet sitting and the like ask the host about the pet(s), so a
// worker knows what they're taking on before accepting (allergies, big dogs,
// a dog that needs a muzzle). Stored on the gig as one map:
//
//   petInfo {
//     types       ['dog' | 'cat' | 'other']   at least one
//     count       int 1–5 (5 = "5 or more")
//     sizes       ['small' | 'medium' | 'large']   dogs only, optional
//     behaviour   [kPetBehaviours keys]       optional
//     behaviourOther  String  what 'Other' means, when picked
//     vaccinated  'yes' | 'no' | 'unsure'     optional
//     notes       String                      optional (feeding, medicine…)
//   }
//
// Which gigs ask: see [PetCareRules].

const kPetInfoField = 'petInfo';

const kPetTypes = {'dog': 'Dog', 'cat': 'Cat', 'other': 'Other'};
const kPetSizes = {'small': 'Small', 'medium': 'Medium', 'large': 'Large'};
const kPetBehaviours = {
  'friendly': 'Friendly',
  'shy': 'Shy',
  'pulls_leash': 'Pulls on leash',
  'reactive_dogs': 'Reactive to other dogs',
  'wary_strangers': 'Wary of strangers',
  'needs_muzzle': 'Needs a muzzle',
  'other': 'Other', // host describes it in behaviourOther
};

/// Behaviours that only make sense for dogs — hidden when no dog is picked.
const kDogOnlyBehaviours = {'pulls_leash', 'reactive_dogs', 'needs_muzzle'};

/// Behaviours a worker should notice before accepting — shown in orange.
const kPetWarningBehaviours = {
  'reactive_dogs',
  'wary_strangers',
  'needs_muzzle',
};
const kPetVaccinated = {'yes': 'Yes', 'no': 'No', 'unsure': 'Not sure'};
const kPetMaxCount = 5;

/// Orange for behaviour warnings (readable on light and dark).
const kPetWarning = Color(0xFFEA580C);

class PetInfo {
  final Set<String> types;
  final int count;
  final Set<String> sizes;
  final Set<String> behaviour;
  final String? vaccinated;
  final String notes;
  final String behaviourOther;

  const PetInfo({
    this.types = const {},
    this.count = 1,
    this.sizes = const {},
    this.behaviour = const {},
    this.vaccinated,
    this.notes = '',
    this.behaviourOther = '',
  });

  bool get isComplete => types.isNotEmpty && count >= 1;
  bool get hasDog => types.contains('dog');

  /// What's saved: no dog-only behaviours without a dog, and no 'Other'
  /// without its description.
  Set<String> get behaviourShown {
    var b = hasDog ? behaviour : behaviour.difference(kDogOnlyBehaviours);
    if (behaviourOther.trim().isEmpty) b = b.difference({'other'});
    return b;
  }

  PetInfo copyWith({
    Set<String>? types,
    int? count,
    Set<String>? sizes,
    Set<String>? behaviour,
    String? vaccinated,
    bool clearVaccinated = false,
    String? notes,
    String? behaviourOther,
  }) => PetInfo(
    types: types ?? this.types,
    count: count ?? this.count,
    sizes: sizes ?? this.sizes,
    behaviour: behaviour ?? this.behaviour,
    vaccinated: clearVaccinated ? null : (vaccinated ?? this.vaccinated),
    notes: notes ?? this.notes,
    behaviourOther: behaviourOther ?? this.behaviourOther,
  );

  /// From a gig doc; null when the gig has no pet info.
  static PetInfo? fromData(Map<String, dynamic>? d) {
    final m = d?[kPetInfoField];
    if (m is! Map) return null;
    Set<String> keys(Object? v, Map<String, String> allowed) => {
      if (v is List)
        for (final e in v)
          if (allowed.containsKey(e.toString())) e.toString(),
    };
    final vac = m['vaccinated']?.toString();
    return PetInfo(
      types: keys(m['types'], kPetTypes),
      count: ((m['count'] as num?)?.toInt() ?? 1).clamp(1, kPetMaxCount),
      sizes: keys(m['sizes'], kPetSizes),
      behaviour: keys(m['behaviour'], kPetBehaviours),
      vaccinated: kPetVaccinated.containsKey(vac) ? vac : null,
      notes: (m['notes'] as String? ?? '').trim(),
      behaviourOther: (m['behaviourOther'] as String? ?? '').trim(),
    );
  }

  Map<String, dynamic> toMap() {
    // Keep the chip order, not the tap order.
    List<String> ordered(Set<String> s, Map<String, String> all) =>
        all.keys.where(s.contains).toList();
    final n = notes.trim();
    final saved = behaviourShown;
    return {
      'types': ordered(types, kPetTypes),
      'count': count,
      if (hasDog && sizes.isNotEmpty) 'sizes': ordered(sizes, kPetSizes),
      if (saved.isNotEmpty) 'behaviour': ordered(saved, kPetBehaviours),
      if (saved.contains('other')) 'behaviourOther': behaviourOther.trim(),
      if (vaccinated != null) 'vaccinated': vaccinated,
      if (n.isNotEmpty) 'notes': n,
    };
  }

  /// "2 dogs", "1 cat", "3 pets" — for cards.
  String get countLabel {
    final c = count >= kPetMaxCount ? '$kPetMaxCount+' : '$count';
    if (types.length == 1) {
      final t = types.first;
      final word = t == 'other' ? 'pet' : t;
      return '$c $word${count == 1 ? '' : 's'}';
    }
    return '$c pets';
  }
}

/// Fields to write for a gig: the map on pet gigs; nothing on create, or a
/// delete on edit, otherwise (so switching skills doesn't leave it behind).
Map<String, dynamic> petInfoFields({
  required bool isPetGig,
  required bool isEdit,
  required PetInfo info,
  required String notes,
}) {
  if (!isPetGig || !info.isComplete) {
    return isEdit ? {kPetInfoField: FieldValue.delete()} : const {};
  }
  return {kPetInfoField: info.copyWith(notes: notes).toMap()};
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

  /// Pet type to pre-select from the skill / task type name: "Dog Walking"
  /// → dog, "Cat Whisperer" → cat; null when it doesn't say.
  String? defaultTypeFor({String? skill, String? taskTypeId}) {
    final text = '${skill ?? ''} ${_taskTypeNames[taskTypeId] ?? ''}'
        .toLowerCase();
    final dog = RegExp(r'\b(dogs?|puppy|puppies)\b').hasMatch(text);
    final cat = RegExp(r'\b(cats?|kittens?)\b').hasMatch(text);
    if (dog == cat) return null;
    return dog ? 'dog' : 'cat';
  }
}

// ── Form section ────────────────────────────────────────────────────────────

/// "About the pet(s)" on the post-gig forms. Type and count are required;
/// everything else is optional. Built from the same pieces as the rest of
/// the form: segment tiles (like Flat / Hourly), the stepper card (like the
/// worker count) and filled text fields.
class PetInfoField extends StatelessWidget {
  const PetInfoField({
    super.key,
    required this.info,
    required this.onChanged,
    required this.notesController,
    this.showError = false,
    this.accent = kBlue,
  });

  final PetInfo info;
  final ValueChanged<PetInfo> onChanged;
  final TextEditingController notesController;
  final bool showError;

  /// The posting screen's colour, so the controls match the rest of the form.
  final Color accent;

  static Set<String> _toggled(Set<String> s, String k) =>
      s.contains(k) ? ({...s}..remove(k)) : {...s, k};

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final typeMissing = showError && info.types.isEmpty;

    Widget label(String text, {bool required = false, bool optional = false}) =>
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text.rich(
            TextSpan(
              text: text,
              children: [
                if (required)
                  const TextSpan(
                    text: ' *',
                    style: TextStyle(color: Color(0xFFE53935)),
                  ),
                if (optional)
                  TextSpan(
                    text: ' (optional)',
                    style: TextStyle(
                      color: kSub,
                      fontWeight: FontWeight.normal,
                    ),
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

    // One row of equal tiles; [multi] lets several be on at once.
    Widget segments(
      Map<String, String> options,
      bool Function(String) isOn,
      void Function(String) onTap,
    ) => Row(
      children: [
        for (final (i, e) in options.entries.indexed) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: _Tile(
              label: e.value,
              selected: isOn(e.key),
              accent: accent,
              onTap: () => onTap(e.key),
            ),
          ),
        ],
      ],
    );

    final behaviours = [
      for (final e in kPetBehaviours.entries)
        if (info.hasDog || !kDogOnlyBehaviours.contains(e.key)) e,
    ];

    Widget behaviourTile(MapEntry<String, String> e) => _Tile(
      label: e.value,
      selected: info.behaviour.contains(e.key),
      accent: kPetWarningBehaviours.contains(e.key) ? kPetWarning : accent,
      onTap: () =>
          onChanged(info.copyWith(behaviour: _toggled(info.behaviour, e.key))),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        label('Pet type', required: true),
        segments(kPetTypes, info.types.contains, (k) {
          final types = _toggled(info.types, k);
          onChanged(
            info.copyWith(
              types: types,
              // Size and leash/muzzle are about dogs; drop them when no dog
              // is left.
              sizes: types.contains('dog') ? info.sizes : const {},
              behaviour: types.contains('dog')
                  ? info.behaviour
                  : info.behaviour.difference(kDogOnlyBehaviours),
            ),
          );
        }),
        if (typeMissing)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Pick at least one',
              style: TextStyle(color: kErrorText, fontSize: 11),
            ),
          ),
        const SizedBox(height: 16),
        label('How many', required: true),
        _CountStepper(
          text: info.types.isEmpty ? '${info.count}' : info.countLabel,
          accent: accent,
          onMinus: info.count > 1
              ? () => onChanged(info.copyWith(count: info.count - 1))
              : null,
          onPlus: info.count < kPetMaxCount
              ? () => onChanged(info.copyWith(count: info.count + 1))
              : null,
        ),
        if (info.hasDog) ...[
          const SizedBox(height: 16),
          label('Dog size', optional: true),
          segments(
            kPetSizes,
            info.sizes.contains,
            (k) => onChanged(info.copyWith(sizes: _toggled(info.sizes, k))),
          ),
        ],
        const SizedBox(height: 16),
        label('Behaviour', optional: true),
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
        label('Vaccinated', optional: true),
        segments(
          kPetVaccinated,
          (k) => info.vaccinated == k,
          (k) => onChanged(
            info.vaccinated == k
                ? info.copyWith(clearVaccinated: true)
                : info.copyWith(vaccinated: k),
          ),
        ),
        const SizedBox(height: 16),
        label('Notes for the worker', optional: true),
        TextField(
          controller: notesController,
          minLines: 3,
          maxLines: 6,
          maxLength: 500,
          textCapitalization: TextCapitalization.sentences,
          style: TextStyle(color: onSurface, fontSize: 14),
          decoration: _fieldDecoration(
            context,
            accent,
            'Feeding, medicine, leash or harness, anything to watch out for',
          ),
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

/// The worker-count stepper card, for the number of pets.
class _CountStepper extends StatelessWidget {
  const _CountStepper({
    required this.text,
    required this.accent,
    required this.onMinus,
    required this.onPlus,
  });

  final String text;
  final Color accent;
  final VoidCallback? onMinus;
  final VoidCallback? onPlus;

  @override
  Widget build(BuildContext context) {
    Widget button(IconData icon, VoidCallback? onTap, String tip) {
      final enabled = onTap != null;
      return Semantics(
        button: true,
        label: tip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: enabled ? 0.12 : 0.05),
              shape: BoxShape.circle,
            ),
            child: Icon(
              icon,
              color: enabled ? accent : kSub.withValues(alpha: 0.4),
              size: 18,
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Row(
        children: [
          button(Icons.remove_rounded, onMinus, 'Fewer'),
          Expanded(
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontSize: 15,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          button(Icons.add_rounded, onPlus, 'More'),
        ],
      ),
    );
  }
}

// ── Showing it ──────────────────────────────────────────────────────────────

/// Short text for gig cards: "2 cats", "1 dog · Large".
String petCardLine(PetInfo p) {
  final sizes = p.hasDog
      ? kPetSizes.entries
            .where((e) => p.sizes.contains(e.key))
            .map((e) => e.value)
      : const <String>[];
  return [p.countLabel, if (sizes.isNotEmpty) sizes.join('/')].join(' · ');
}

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
    final sizes = info.hasDog
        ? kPetSizes.entries
              .where((e) => info.sizes.contains(e.key))
              .map((e) => e.value)
              .toList()
        : const <String>[];
    final vaccinated = switch (info.vaccinated) {
      'yes' => 'Vaccinated',
      'no' => 'Not vaccinated',
      'unsure' => 'Vaccination unknown',
      _ => null,
    };
    final behaviours = [
      for (final e in kPetBehaviours.entries)
        if (e.key != 'other' && info.behaviourShown.contains(e.key)) e,
    ];
    final other = info.behaviourShown.contains('other')
        ? info.behaviourOther.trim()
        : '';
    final notes = info.notes.trim();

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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('PET INFO', style: labelStyle),
        const SizedBox(height: 6),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(Icons.pets_rounded, size: 15, color: textColor),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: info.countLabel,
                      style: TextStyle(
                        color: textColor,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (sizes.isNotEmpty)
                      TextSpan(text: ' · ${sizes.join(', ')}'),
                    if (vaccinated != null) TextSpan(text: ' · $vaccinated'),
                  ],
                ),
                style: TextStyle(color: mutedColor, fontSize: 13),
              ),
            ),
          ],
        ),
        if (behaviours.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final e in behaviours)
                pill(e.value, warning: kPetWarningBehaviours.contains(e.key)),
            ],
          ),
        ],
        if (other.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            other,
            style: TextStyle(color: textColor, fontSize: 13, height: 1.4),
          ),
        ],
        if (notes.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            notes,
            style: TextStyle(color: textColor, fontSize: 13, height: 1.4),
          ),
        ],
      ],
    );
  }
}
