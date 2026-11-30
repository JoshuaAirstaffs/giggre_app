import 'package:flutter/material.dart';

const kBg     = Color(0xFF0F172A);
const kCard   = Color(0xFF1E293B);
const kBlue   = Color(0xFF046BD2);
const kAmber  = Color(0xFFFBBF24);
const kGold   = Color(0xFFF0A830); // brand accent — stays the same in light & dark
/// Light mode or dark mode, kept in step by ThemeProvider so the text
/// colours below can switch without a BuildContext.
class AppBrightness {
  AppBrightness._();
  static bool isDark = false;
}

/// Secondary text and icons. The old single grey (#94A3B8) was only 2.6:1
/// on white; light mode now uses #5B6B80 (5.4:1 on white, 5.0:1 on the
/// #F1F5F9 page). Dark mode keeps #94A3B8 (7.0:1 on kBg, 5.7:1 on kCard).
Color get kSub => AppBrightness.isDark ? kSubOnDark : kSubOnLight;
const kSubOnLight = Color(0xFF5B6B80);

/// Always-dark surfaces (maintenance screen, calls, video): never swaps.
const kSubOnDark = Color(0xFF94A3B8);

/// Gold and amber as TEXT. Both are fine as fills, but as text on white
/// they are 2.0:1 / 1.7:1, so light mode uses deep gold #9A5A00 (5.5:1).
Color get kGoldText => AppBrightness.isDark ? kGold : kGoldOnLight;
Color get kAmberText => AppBrightness.isDark ? kAmber : kGoldOnLight;
const kGoldOnLight = Color(0xFF9A5A00);

/// Error text. Colors.redAccent is 3.2:1 on white; light mode uses
/// #C62828 (5.6:1). Dark mode keeps redAccent (5.6:1 on kBg).
Color get kErrorText => AppBrightness.isDark ? Colors.redAccent : kErrorOnLight;
const kErrorOnLight = Color(0xFFC62828);
const kBorder = Color(0xFF2D3F55);

// ── Chat text roles ─────────────────────────────────────────────────────────
// Shared by the one-to-one and group chats so their small text can't drift.
// Measured against the app's seed scheme: meta (68%) is 5.65:1 on the light
// chat background #F1F5F9, 5.88:1 on white, 6.91:1 on kBg, 6.05:1 on kCard;
// sender (80%) is 7.8–9.1:1. All clear WCAG AA (4.5:1).

/// Message time, pending / seen marks, day dividers, empty-state body.
Color chatMetaColor(BuildContext context) =>
    Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.68);

/// Time under a message run.
TextStyle chatMetaStyle(BuildContext context) => TextStyle(
  fontSize: 11,
  fontWeight: FontWeight.w500,
  color: chatMetaColor(context),
);

/// Who sent a run of group messages.
TextStyle chatSenderStyle(BuildContext context) => TextStyle(
  fontSize: 12,
  fontWeight: FontWeight.w600,
  color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.8),
);

/// Blue for text, links, icons and tinted badges. kBlue stays for fills
/// (white on kBlue is 5.2:1), but as text it drops to 4.4:1 on a light grey
/// bubble and ~2:1 on dark surfaces. Measured worst cases: light #0360BE
/// 5.12:1 (on its own 12% tint), dark #7AB8F7 4.80:1 (grey800 bubble).
Color blueText(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFF7AB8F7)
    : const Color(0xFF0360BE);

/// Widest a chat bubble gets. Phones never reach it; on an unfolded Fold,
/// tablets and landscape it keeps lines short enough to read (~60 chars)
/// instead of stretching across the screen.
const double kChatBubbleMaxWidth = 420;

/// "Not sent · Tap to retry" in both chats: red.shade700 on the light chat
/// background (4.55:1), red.shade300 on dark kBg (5.9:1).
Color chatFailedColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? Colors.red.shade300
    : Colors.red.shade700;
