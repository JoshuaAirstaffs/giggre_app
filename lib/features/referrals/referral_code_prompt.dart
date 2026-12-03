import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'package:giggre_app/main.dart' show flavor;
import '../../core/services/referral_link_service.dart';
import '../../core/theme/app_colors.dart';

// "Have a referral code?" — for accounts that joined without one (Google /
// Apple sign-up skips the profile form). Shown only in the first 7 days and
// only while no referrer is set; the server (applyReferralCode,
// functions/src/applyReferral.ts) enforces the same rules.
//
// Profile shows it [dismissible]; My Referral shows it without the ✕ so a
// dismissed card can still be used there.

const _kApplyWindow = Duration(days: 7);
final _functionsRegion = flavor == 'prod' ? 'us-central1' : 'asia-east2';

class ReferralCodePrompt extends StatefulWidget {
  final bool dismissible;
  final EdgeInsetsGeometry padding;

  const ReferralCodePrompt({
    super.key,
    this.dismissible = true,
    this.padding = EdgeInsets.zero,
  });

  @override
  State<ReferralCodePrompt> createState() => _ReferralCodePromptState();
}

class _ReferralCodePromptState extends State<ReferralCodePrompt> {
  final _controller = TextEditingController();
  VoidCallback? _unbind;
  bool _visible = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      final d = (await FirebaseFirestore.instance.collection('users').doc(uid).get()).data();
      if (d == null || !mounted) return;
      final referred = (d['referredBy'] as String?)?.isNotEmpty ?? false;
      final created = (d['createdAt'] as Timestamp?)?.toDate();
      final inWindow = created != null && DateTime.now().difference(created) < _kApplyWindow;
      final dismissed = widget.dismissible && d['referralPromptDismissed'] == true;
      if (referred || !inWindow || dismissed) return;
      setState(() => _visible = true);
      // A code from an invite link / the clipboard fills the field.
      _unbind = ReferralLinkService.instance.bindField(_controller);
      ReferralLinkService.instance.checkClipboardOnce();
    } catch (e) {
      debugPrint('[ReferralCodePrompt] load failed: $e');
    }
  }

  Future<void> _apply() async {
    final code = _controller.text.trim().toUpperCase();
    if (code.length != 8) {
      setState(() => _error = 'Referral code must be 8 characters (e.g. GX82KL19)');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await FirebaseFunctions.instanceFor(region: _functionsRegion)
          .httpsCallable('applyReferralCode')
          .call({'code': code});
      final name = (res.data as Map)['referrerName'] as String? ?? 'your friend';
      await ReferralLinkService.instance.clear();
      if (!mounted) return;
      setState(() => _visible = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("You joined with $name's referral code 🎉"),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } on FirebaseFunctionsException catch (e) {
      if (mounted) setState(() => _error = e.message ?? "Couldn't add the code. Try again.");
    } catch (_) {
      if (mounted) setState(() => _error = "Couldn't add the code. Check your connection and try again.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _dismiss() async {
    setState(() => _visible = false);
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .update({'referralPromptDismissed': true});
    } catch (e) {
      debugPrint('[ReferralCodePrompt] dismiss failed: $e');
    }
  }

  @override
  void dispose() {
    _unbind?.call();
    _controller.dispose();
    super.dispose();
  }

  // Shows up after its data loads, so instead of popping in (and pushing
  // the page down at once) it opens its space smoothly, then fades in and
  // rises; applying or dismissing closes it the same way.
  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 400),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.topCenter,
          children: [...previous, ?current],
        ),
        transitionBuilder: (child, anim) => FadeTransition(
          opacity: anim,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, 0.12),
              end: Offset.zero,
            ).animate(anim),
            child: child,
          ),
        ),
        child: _visible
            ? KeyedSubtree(key: const ValueKey('card'), child: _buildCard(context))
            : const SizedBox(key: ValueKey('none'), width: double.infinity),
      ),
    );
  }

  Widget _buildCard(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: widget.padding,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 14),
        decoration: BoxDecoration(
          color: kGold.withValues(alpha: isDark ? 0.10 : 0.08),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: kGold.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.card_giftcard_rounded, color: kGoldText, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Have a referral code?',
                    style: TextStyle(
                      color: onSurface,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (widget.dismissible)
                  IconButton(
                    tooltip: 'Dismiss',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded, size: 18, color: kSub),
                    onPressed: _busy ? null : _dismiss,
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 6, top: 2, bottom: 10),
              child: Text(
                "Enter a friend's code to join them. You can add one within 7 days of signing up.",
                style: TextStyle(color: kSub, fontSize: 12.5, height: 1.35),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      enabled: !_busy,
                      textCapitalization: TextCapitalization.characters,
                      maxLength: 8,
                      onSubmitted: (_) => _apply(),
                      decoration: InputDecoration(
                        isDense: true,
                        counterText: '',
                        hintText: 'e.g. GX82KL19',
                        filled: true,
                        fillColor: Theme.of(context).cardColor,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    height: 44,
                    child: FilledButton(
                      onPressed: _busy ? null : _apply,
                      style: FilledButton.styleFrom(
                        backgroundColor: kGold,
                        foregroundColor: const Color(0xFF1A1200),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      child: _busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF1A1200)),
                            )
                          : const Text('Apply', style: TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8, right: 6),
                child: Text(_error!, style: TextStyle(color: kErrorText, fontSize: 12)),
              ),
          ],
        ),
      ),
    );
  }
}
