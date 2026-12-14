import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';

import '../../../core/providers/current_user_provider.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/worker_skills.dart';
import '../../../core/widgets/skill_icon.dart';
import '../../gig_shared/user_profile_sheet.dart' show ProfileAvatar;
import '../hire_post.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  Hire Me post — the worker writes a short "I'm looking for work…" post for
//  hosts nearby, like a status update. Opened from My posts
//  (my_hire_posts_screen.dart): [postId] edits that post, null writes a new
//  one in the next free slot. Data model: ../hire_post.dart.
// ─────────────────────────────────────────────────────────────────────────────
class HireMePostScreen extends StatefulWidget {
  final String? postId;
  const HireMePostScreen({super.key, this.postId});

  @override
  State<HireMePostScreen> createState() => _HireMePostScreenState();
}

class _HireMePostScreenState extends State<HireMePostScreen> {
  final _uid = FirebaseAuth.instance.currentUser?.uid ?? '';
  final _ctrl = TextEditingController();
  late String? _postId = widget.postId;

  bool _loading = true;
  bool _saving = false;
  bool _showError = false;

  String _name = '';
  String _photoUrl = '';
  String? _avatarId;
  int? _views; // hosts who saw the post; null until loaded

  // Skills: the worker's own (workerSkillsFrom) and the ones on the post.
  List<String> _mySkills = [];
  final Set<String> _skills = {};
  Set<String> _savedSkills = {};

  // Existing post, if any.
  bool _exists = false;
  String _status = 'active';
  DateTime? _expiresAt;
  String _savedText = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  // Profile and post load separately, so one failing (e.g. the post rule
  // not deployed yet) doesn't blank the other.
  Future<void> _load() async {
    final auth = FirebaseAuth.instance.currentUser;
    String nonEmpty(Object? v) => v is String ? v.trim() : '';
    try {
      final user =
          (await FirebaseFirestore.instance.collection('users').doc(_uid).get())
              .data() ??
          {};
      _name = nonEmpty(user['name']);
      _photoUrl = nonEmpty(user['photoUrl']);
      // Same source as the profile / Toolchest (skillsXP, strongest first).
      _mySkills = workerSkillsFrom(user);
      _avatarId = user['avatarId'] as String?;
    } catch (e) {
      debugPrint('[HireMePost] profile load: $e');
    }
    // Same fallbacks as the profile tab: signed-in account, then the app's
    // cached name.
    if (_name.isEmpty) {
      _name = nonEmpty(auth?.displayName);
    }
    if (_name.isEmpty && mounted) {
      _name = nonEmpty(context.read<CurrentUserProvider>().currentName);
    }
    if (_photoUrl.isEmpty) _photoUrl = nonEmpty(auth?.photoURL);
    try {
      final post = _postId == null
          ? null
          : (await hirePostRef(_postId!).get()).data();
      if (post != null) {
        _exists = true;
        _status = post['status'] as String? ?? 'active';
        _expiresAt = (post['expiresAt'] as Timestamp?)?.toDate();
        _savedText = post['message'] as String? ?? '';
        _savedSkills = {
          for (final s in (post['skills'] as List? ?? const [])) s.toString(),
        };
        _skills.addAll(_savedSkills);
        // Kept on the post by functions/src/hirePosts.ts.
        _views = (post['viewCount'] as num?)?.toInt() ?? 0;
        _ctrl.text = _savedText;
      }
    } catch (e) {
      // No post yet, or it couldn't be read: start a new one.
      debugPrint('[HireMePost] post load: $e');
    }
    if (mounted) setState(() => _loading = false);
  }

  String? get _error {
    final t = _ctrl.text.trim();
    if (t.length < kHireMessageMin) {
      return 'Write a bit more, at least $kHireMessageMin characters';
    }
    if (hireMessageHasContact(t)) {
      return 'Remove phone numbers, emails, links and social accounts. '
          'Hosts can message you in the app.';
    }
    return null;
  }

  bool get _changed =>
      _ctrl.text.trim() != _savedText.trim() ||
      _skills.length != _savedSkills.length ||
      !_skills.containsAll(_savedSkills);

  bool get _expired =>
      _expiresAt != null && _expiresAt!.isBefore(DateTime.now());

  Future<GeoPoint?> _location() async {
    final provider = context.read<CurrentUserProvider>();
    if (provider.lastLat != null && provider.lastLng != null) {
      return approxGeoPoint(provider.lastLat!, provider.lastLng!);
    }
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return null;
      }
      final pos = await Geolocator.getCurrentPosition();
      return approxGeoPoint(pos.latitude, pos.longitude);
    } catch (_) {
      return null;
    }
  }

  /// Whether this post may go live: the worker's other live posts must be
  /// under kHireMaxLive. Shows why not, and returns false, when full.
  Future<bool> _roomToGoLive() async {
    try {
      final others = await liveHirePostCount(_uid, exceptPostId: _postId);
      if (others < kHireMaxLive) return true;
    } catch (_) {
      // Can't check: let the write go ahead (the rules still cap the total).
      return true;
    }
    if (mounted) {
      _snack(
        'You can have $kHireMaxLive live posts at a time. Hide or delete '
        'one first.',
        error: true,
      );
    }
    return false;
  }

  Future<void> _post() async {
    FocusScope.of(context).unfocus();
    if (_error != null) {
      setState(() => _showError = true);
      return;
    }
    setState(() => _saving = true);
    // Saving makes the post live, so it needs a free live spot unless it
    // already is live.
    final alreadyLive = _exists && _status == 'active' && !_expired;
    if (!alreadyLive && !await _roomToGoLive()) {
      if (mounted) setState(() => _saving = false);
      return;
    }
    if (_postId == null) {
      String? id;
      try {
        id = await nextHirePostId(_uid);
      } catch (_) {}
      if (!mounted) return;
      if (id == null) {
        setState(() => _saving = false);
        _snack(
          'You have $kHirePostSlots posts saved. Delete an old one to write '
          'a new one.',
          error: true,
        );
        return;
      }
      _postId = id;
    }
    final geo = await _location();
    if (!mounted) return;
    if (geo == null) {
      setState(() => _saving = false);
      _snack(
        'Turn on location so hosts near you can see your post.',
        error: true,
      );
      return;
    }
    final data = <String, dynamic>{
      'workerId': _uid,
      'name': _name,
      'photoUrl': _photoUrl,
      'message': _ctrl.text.trim(),
      // Profile order, not tap order. A skill since removed from the
      // profile stays on the post until the worker untaps it.
      'skills': [
        for (final s in _mySkills)
          if (_skills.contains(s)) s,
        for (final s in _skills)
          if (!_mySkills.contains(s)) s,
      ],
      'location': geo,
      'status': 'active',
      'updatedAt': FieldValue.serverTimestamp(),
      // Posting or editing keeps it up for another kHirePostDays.
      'expiresAt': Timestamp.fromDate(
        DateTime.now().add(const Duration(days: kHirePostDays)),
      ),
      if (!_exists) 'createdAt': FieldValue.serverTimestamp(),
    };
    try {
      await hirePostRef(_postId!).set(data, SetOptions(merge: true));
      if (!mounted) return;
      _snack(_exists ? 'Post updated' : 'Your post is live');
      Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      _snack('Couldn\'t post. Please try again.', error: true);
    }
  }

  Future<void> _setPaused(bool paused) async {
    final status = paused ? 'paused' : 'active';
    if (!paused && !await _roomToGoLive()) return;
    try {
      await hirePostRef(
        _postId!,
      ).update({'status': status, 'updatedAt': FieldValue.serverTimestamp()});
      if (!mounted) return;
      setState(() => _status = status);
      _snack(paused ? 'Post hidden from hosts' : 'Post is live again');
    } catch (_) {
      if (mounted) _snack('Couldn\'t update your post.', error: true);
    }
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this post?'),
        content: const Text('Hosts will no longer see it.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete', style: TextStyle(color: kErrorText)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await deleteHirePost(_postId!);
      if (!mounted) return;
      _snack('Post deleted');
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) _snack('Couldn\'t delete your post.', error: true);
    }
  }

  void _snack(String text, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text, style: const TextStyle(color: Colors.white)),
        backgroundColor: error ? Colors.red[700] : Colors.green[700],
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  // ── UI ────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    // New: needs text. Existing: needs an edit, or it's expired (repost).
    final canPost =
        !_saving &&
        _ctrl.text.trim().isNotEmpty &&
        (!_exists || _changed || _expired);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        elevation: 0,
        title: Text(
          _exists ? 'Edit post' : 'Create post',
          style: TextStyle(
            color: onSurface,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        actions: [
          if (_exists)
            PopupMenuButton<String>(
              tooltip: 'More',
              onSelected: (v) => switch (v) {
                'pause' => _setPaused(true),
                'resume' => _setPaused(false),
                _ => _delete(),
              },
              itemBuilder: (_) => [
                if (!_expired)
                  PopupMenuItem(
                    value: _status == 'paused' ? 'resume' : 'pause',
                    child: Text(
                      _status == 'paused' ? 'Show to hosts' : 'Hide from hosts',
                    ),
                  ),
                PopupMenuItem(
                  value: 'delete',
                  child: Text(
                    'Delete post',
                    style: TextStyle(color: kErrorText),
                  ),
                ),
              ],
            ),
          // Post / Save, top right like a social composer.
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(
              child: FilledButton(
                onPressed: canPost ? _post : null,
                style: FilledButton.styleFrom(
                  backgroundColor: kBlue,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(72, 36),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Text(
                        !_exists ? 'Post' : (_expired ? 'Repost' : 'Save'),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
              ),
            ),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _composer(onSurface),
    );
  }

  Widget _composer(Color onSurface) {
    return ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                _author(),
                const SizedBox(height: 14),
                TextField(
                  controller: _ctrl,
                  autofocus: !_exists,
                  minLines: 6,
                  maxLines: null,
                  maxLength: kHireMessageMax,
                  textCapitalization: TextCapitalization.sentences,
                  onChanged: (_) => setState(() {}),
                  style: TextStyle(color: onSurface, fontSize: 17, height: 1.4),
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    hintMaxLines: 2,
                    hintText: 'What kind of work are you looking for?',
                    hintStyle: TextStyle(
                      color: onSurface.withValues(alpha: 0.4),
                      fontSize: 17,
                      height: 1.4,
                    ),
                  ),
                ),
                if (_showError && _error != null)
                  Text(
                    _error!,
                    style: TextStyle(color: kErrorText, fontSize: 12.5),
                  ),
                const SizedBox(height: 12),
                _skillsPicker(onSurface),
                const SizedBox(height: 20),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline_rounded, size: 15, color: kSub),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Hosts nearby see your post for $kHirePostDays days '
                        'and can offer you a gig or message you. Keep phone '
                        'numbers and links out.',
                        style: TextStyle(color: kSub, fontSize: 12, height: 1.4),
                      ),
                    ),
                  ],
                ),
              ],
            );
  }

  // Optional: up to kHireMaxSkills of the worker's own skills. A compact
  // select field; tapping opens a checklist sheet.
  Widget _skillsPicker(Color onSurface) {
    final picked = [
      ..._mySkills.where(_skills.contains),
      ..._skills.where((s) => !_mySkills.contains(s)),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(
          TextSpan(
            text: 'Skills',
            children: [
              TextSpan(
                text: ' (optional)',
                style: TextStyle(color: kSub, fontWeight: FontWeight.normal),
              ),
            ],
          ),
          style: TextStyle(
            color: onSurface,
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Semantics(
          button: true,
          label: 'Select skills',
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: _mySkills.isEmpty && picked.isEmpty ? null : _pickSkills,
            child: Container(
              width: double.infinity,
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Theme.of(context).dividerColor),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: picked.isEmpty
                        ? Text(
                            _mySkills.isEmpty
                                ? 'Add skills in Profile → My Toolchest first'
                                : 'Select up to $kHireMaxSkills skills',
                            style: TextStyle(
                              color: onSurface.withValues(alpha: 0.4),
                              fontSize: 14,
                            ),
                          )
                        : Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final skill in picked)
                                _SkillChip(
                                  label: skill,
                                  selected: true,
                                  enabled: true,
                                  onTap: () =>
                                      setState(() => _skills.remove(skill)),
                                ),
                            ],
                          ),
                  ),
                  Icon(Icons.expand_more_rounded, color: kSub),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _pickSkills() async {
    FocusScope.of(context).unfocus();
    final options = [
      ..._mySkills,
      ..._skills.where((s) => !_mySkills.contains(s)),
    ];
    final draft = {..._skills};
    final result = await showModalBottomSheet<Set<String>>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final full = draft.length >= kHireMaxSkills;
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.7,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Select skills (${draft.length}/$kHireMaxSkills)',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, draft),
                          child: const Text(
                            'Done',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(bottom: 8),
                      children: [
                        for (final skill in options)
                          CheckboxListTile(
                            value: draft.contains(skill),
                            onChanged: !draft.contains(skill) && full
                                ? null
                                : (on) => setSheet(() {
                                    on == true
                                        ? draft.add(skill)
                                        : draft.remove(skill);
                                  }),
                            activeColor: kBlue,
                            controlAffinity: ListTileControlAffinity.trailing,
                            secondary: SkillIcon(
                              skill,
                              size: 20,
                              color: blueText(ctx),
                            ),
                            title: Text(skill),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (!mounted) return;
    // Done or swiped away: keep what was ticked either way.
    setState(() {
      _skills
        ..clear()
        ..addAll(result ?? draft);
    });
  }

  // Avatar + name, and where the post stands (Live until… / Hidden / Expired).
  Widget _author() {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final paused = _status == 'paused';
    final (Color dot, String status) = !_exists
        ? (kSub, 'Visible to hosts nearby')
        : _expired
        ? (kErrorText, 'Expired · tap Repost to show it again')
        : paused
        ? (kSub, 'Hidden from hosts')
        : (
            const Color(0xFF16A34A),
            _expiresAt == null ? 'Live' : 'Live until ${_date(_expiresAt!)}',
          );
    return Row(
      children: [
        ProfileAvatar(
          photoUrl: _photoUrl,
          name: _name,
          size: 44,
          avatarId: _avatarId,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _name.isEmpty ? 'You' : _name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: onSurface,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      status,
                      style: TextStyle(color: kSub, fontSize: 12),
                    ),
                  ),
                ],
              ),
              // Only the worker sees this (hosts never see the number).
              if (_exists && _views != null) ...[
                const SizedBox(height: 3),
                Semantics(
                  label: 'Seen by $_views ${_views == 1 ? 'host' : 'hosts'}',
                  excludeSemantics: true,
                  child: Row(
                    children: [
                      Text(
                        '$_views',
                        style: TextStyle(
                          color: kSub,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(Icons.visibility_outlined, size: 14, color: kSub),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  static String _date(DateTime d) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${months[d.month - 1]} ${d.day}';
  }
}

/// A skill to put on the post; greyed out once the max is picked.
class _SkillChip extends StatelessWidget {
  const _SkillChip({
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final color = selected
        ? blueText(context)
        : onSurface.withValues(alpha: enabled ? 0.85 : 0.35);
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: selected
                ? kBlue.withValues(alpha: 0.12)
                : Theme.of(context).cardColor,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected ? kBlue : Theme.of(context).dividerColor,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SkillIcon(label, size: 15, color: color),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: color,
                  fontSize: 13,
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
