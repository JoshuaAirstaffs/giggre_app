import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/skill_icon.dart';
import '../hire_post.dart';
import 'hire_me_post_screen.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  My posts — the worker's Hire Me posts, opened from the raised Hire Me
//  button (WorkerShell). Live ones first, then hidden / expired. Tap one to
//  edit, hide, repost or delete it; New post writes another (up to
//  kHireMaxLive live at once).
// ─────────────────────────────────────────────────────────────────────────────
class MyHirePostsScreen extends StatefulWidget {
  const MyHirePostsScreen({super.key});

  @override
  State<MyHirePostsScreen> createState() => _MyHirePostsScreenState();
}

class _MyHirePostsScreenState extends State<MyHirePostsScreen> {
  final _uid = FirebaseAuth.instance.currentUser?.uid ?? '';
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _stream =
      myHirePostsQuery(_uid).snapshots();

  void _open([String? postId]) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => HireMePostScreen(postId: postId)),
    );
  }

  void _newPost(int liveCount, int total) {
    if (total >= kHirePostSlots) {
      _snack(
        'You have $kHirePostSlots posts saved. Delete an old one to write a '
        'new one.',
      );
      return;
    }
    if (liveCount >= kHireMaxLive) {
      _snack(
        'You can have $kHireMaxLive live posts at a time. Hide or delete one '
        'first.',
      );
      return;
    }
    _open();
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text, style: const TextStyle(color: Colors.white)),
        backgroundColor: Colors.red[700],
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        final now = DateTime.now();
        final docs = [...?snap.data?.docs];
        DateTime? when(Map<String, dynamic> d) =>
            ((d['updatedAt'] ?? d['createdAt']) as Timestamp?)?.toDate();
        // Live first, then newest.
        docs.sort((a, b) {
          final la = hirePostIsLive(a.data(), now);
          final lb = hirePostIsLive(b.data(), now);
          if (la != lb) return la ? -1 : 1;
          return (when(b.data()) ?? now).compareTo(when(a.data()) ?? now);
        });
        final live = docs.where((d) => hirePostIsLive(d.data(), now)).length;
        final loading = !snap.hasData && !snap.hasError;

        return Scaffold(
          appBar: AppBar(
            backgroundColor: Theme.of(context).scaffoldBackgroundColor,
            elevation: 0,
            title: Text(
              'My posts',
              style: TextStyle(
                color: onSurface,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            actions: [
              if (docs.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Center(
                    child: IconButton.filled(
                      onPressed: () => _newPost(live, docs.length),
                      tooltip: 'New post',
                      icon: const Icon(Icons.add_rounded, size: 22),
                      style: IconButton.styleFrom(
                        backgroundColor: kBlue,
                        foregroundColor: Colors.white,
                        fixedSize: const Size(38, 38),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          body: loading
              ? const Center(child: CircularProgressIndicator())
              : docs.isEmpty
              ? _Empty(onCreate: () => _open())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 4, bottom: 12),
                      child: Text(
                        '$live of $kHireMaxLive live · hosts nearby see live '
                        'posts for $kHirePostDays days',
                        style: TextStyle(color: kSub, fontSize: 12.5),
                      ),
                    ),
                    for (final (i, d) in docs.indexed) ...[
                      if (i > 0) const SizedBox(height: 12),
                      _MyPostCard(
                        postId: d.id,
                        data: d.data(),
                        onTap: () => _open(d.id),
                      ),
                    ],
                  ],
                ),
        );
      },
    );
  }
}

class _Empty extends StatelessWidget {
  final VoidCallback onCreate;
  const _Empty({required this.onCreate});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: kBlue.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.campaign_rounded,
                color: blueText(context),
                size: 30,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Let hosts find you',
              style: TextStyle(
                color: onSurface,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Write a short post about the work you\'re looking for. Hosts '
              'nearby can offer you a gig or message you.',
              textAlign: TextAlign.center,
              style: TextStyle(color: kSub, fontSize: 13, height: 1.45),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: onCreate,
              icon: const Icon(Icons.edit_rounded, size: 18),
              label: const Text(
                'Create post',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: kBlue,
                foregroundColor: Colors.white,
                minimumSize: const Size(180, 46),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One of the worker's posts: status, the text, skills, views.
class _MyPostCard extends StatefulWidget {
  final String postId;
  final Map<String, dynamic> data;
  final VoidCallback onTap;
  const _MyPostCard({
    required this.postId,
    required this.data,
    required this.onTap,
  });

  @override
  State<_MyPostCard> createState() => _MyPostCardState();
}

class _MyPostCardState extends State<_MyPostCard> {
  late Future<int?> _views = hirePostViewCount(widget.postId);

  @override
  void didUpdateWidget(_MyPostCard old) {
    super.didUpdateWidget(old);
    if (old.postId != widget.postId) {
      _views = hirePostViewCount(widget.postId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.data;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? kCard : Colors.white;
    final borderColor = isDark ? kBorder : const Color(0xFFE4E9F0);
    final raised = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : const Color(0xFFF1F4F8);
    final bodyColor = isDark ? const Color(0xFFE2E8F0) : const Color(0xFF2B3544);
    final mutedColor = isDark ? kSub : const Color(0xFF8A96A8);

    final now = DateTime.now();
    final expires = (d['expiresAt'] as Timestamp?)?.toDate();
    final expired = expires != null && !expires.isAfter(now);
    final paused = (d['status'] as String? ?? 'active') == 'paused';
    final (Color dot, String status) = expired
        ? (kErrorText, 'Expired · tap to repost')
        : paused
        ? (mutedColor, 'Hidden from hosts')
        : (
            const Color(0xFF16A34A),
            expires == null
                ? 'Live'
                : 'Live until ${DateFormat('MMM d').format(expires)}',
          );
    final skills = [
      for (final s in (d['skills'] as List? ?? const [])) s.toString(),
    ];
    final posted =
        ((d['updatedAt'] ?? d['createdAt']) as Timestamp?)?.toDate();

    return Material(
      color: cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: borderColor),
      ),
      child: InkWell(
        onTap: widget.onTap,
        customBorder: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: dot,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      status,
                      style: TextStyle(
                        color: expired ? kErrorText : mutedColor,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, color: mutedColor),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                d['message'] as String? ?? '',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: (expired || paused)
                      ? bodyColor.withValues(alpha: 0.6)
                      : bodyColor,
                  fontSize: 14,
                  height: 1.45,
                ),
              ),
              if (skills.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final skill in skills)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: raised,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SkillIcon(skill, size: 12, color: mutedColor),
                            const SizedBox(width: 5),
                            Text(
                              skill,
                              style: TextStyle(
                                color: bodyColor,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  if (posted != null)
                    Text(
                      'Posted ${DateFormat('MMM d').format(posted)}',
                      style: TextStyle(color: mutedColor, fontSize: 12),
                    ),
                  const Spacer(),
                  FutureBuilder<int?>(
                    future: _views,
                    builder: (_, v) {
                      final n = v.data;
                      if (n == null) return const SizedBox.shrink();
                      return Semantics(
                        label: 'Seen by $n ${n == 1 ? 'host' : 'hosts'}',
                        excludeSemantics: true,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '$n',
                              style: TextStyle(
                                color: mutedColor,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              Icons.visibility_outlined,
                              size: 15,
                              color: mutedColor,
                            ),
                          ],
                        ),
                      );
                    },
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
