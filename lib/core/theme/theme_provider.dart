import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';
import 'profile_tab_theme.dart';

class ThemeProvider extends ChangeNotifier {
  static const _prefsKey = 'isDarkMode';

  ThemeMode _mode = ThemeMode.light; // default: light

  ThemeProvider() {
    _loadSavedMode();
  }

  ThemeMode get mode => _mode;
  bool get isDark => _mode == ThemeMode.dark;

  Future<void> _loadSavedMode() async {
    final prefs = await SharedPreferences.getInstance();
    final savedIsDark = prefs.getBool(_prefsKey);
    if (savedIsDark == null) return;
    _mode = savedIsDark ? ThemeMode.dark : ThemeMode.light;
    _applyMode();
  }

  Future<void> setDark(bool isDark) async {
    _mode = isDark ? ThemeMode.dark : ThemeMode.light;
    _applyMode();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsKey, isDark);
  }

  void toggle() => setDark(!isDark);

  // kSub, kGoldText, kAmberText and kErrorText read AppBrightness, not the
  // Theme, so widgets that don't depend on the Theme wouldn't rebuild on a
  // switch. Update the flag, then mark every element for one rebuild (the
  // same thing a locale change does). Only runs when the mode changes.
  void _applyMode() {
    AppBrightness.isDark = isDark;
    notifyListeners();
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return;
    void mark(Element e) {
      e.markNeedsBuild();
      e.visitChildren(mark);
    }
    root.visitChildren(mark);
  }

  static ThemeData get lightTheme => ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1B6CA8),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFFF1F5F9),
        cardColor: Colors.white,
        dividerColor: const Color(0xFFE2E8F0),
        fontFamily: GoogleFonts.plusJakartaSans().fontFamily,
        extensions: const [ProfileTabTokens.light],
      );

  static ThemeData get darkTheme => ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1B6CA8),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
        scaffoldBackgroundColor: kBg,
        cardColor: kCard,
        dividerColor: kBorder,
        fontFamily: GoogleFonts.plusJakartaSans().fontFamily,
        extensions: const [ProfileTabTokens.dark],
      );
}
