import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:giggre_app/core/services/referral_link_service.dart';
import 'package:giggre_app/screens/app_contents/privacy_policy.dart';
import 'package:giggre_app/screens/app_contents/terms_and_conditions.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import '../../../main.dart';
import '../../../utils/user_utils.dart';
import 'dashboard_screen.dart';
import 'phone_autofill.dart';
import 'welcome_screen.dart';
import '../../../services/sound_service.dart';
import 'dart:math';
import 'package:giggre_app/core/services/public_lookup_service.dart';
import 'social_sign_in_button.dart';
import '../../../core/utils/profile_complete.dart';
import '../../../core/widgets/entrance_animation.dart';

// ─────────────────────────────────────────────
//  Country model & data
// ─────────────────────────────────────────────
class _Country {
  final String name;
  final String flag;
  final String dialCode;
  const _Country(this.name, this.flag, this.dialCode);
}

const List<_Country> _kCountries = [
  _Country('Philippines', '🇵🇭', '+63'),
  _Country('United States', '🇺🇸', '+1'),
  _Country('United Kingdom', '🇬🇧', '+44'),
  _Country('Australia', '🇦🇺', '+61'),
  _Country('Canada', '🇨🇦', '+1'),
  _Country('Singapore', '🇸🇬', '+65'),
  _Country('Japan', '🇯🇵', '+81'),
  _Country('South Korea', '🇰🇷', '+82'),
  _Country('China', '🇨🇳', '+86'),
  _Country('Hong Kong', '🇭🇰', '+852'),
  _Country('Taiwan', '🇹🇼', '+886'),
  _Country('India', '🇮🇳', '+91'),
  _Country('Indonesia', '🇮🇩', '+62'),
  _Country('Malaysia', '🇲🇾', '+60'),
  _Country('Thailand', '🇹🇭', '+66'),
  _Country('Vietnam', '🇻🇳', '+84'),
  _Country('Brunei', '🇧🇳', '+673'),
  _Country('Saudi Arabia', '🇸🇦', '+966'),
  _Country('United Arab Emirates', '🇦🇪', '+971'),
  _Country('Qatar', '🇶🇦', '+974'),
  _Country('Germany', '🇩🇪', '+49'),
  _Country('France', '🇫🇷', '+33'),
  _Country('Italy', '🇮🇹', '+39'),
  _Country('Spain', '🇪🇸', '+34'),
  _Country('Netherlands', '🇳🇱', '+31'),
  _Country('New Zealand', '🇳🇿', '+64'),
];

const _kDefaultCountry = _Country('United States', '🇺🇸', '+1');

// ─────────────────────────────────────────────
//  Country Code Picker Widget
// ─────────────────────────────────────────────
class _CountryCodePicker extends StatefulWidget {
  final _Country selected;
  final ValueChanged<_Country> onChanged;
  final bool isDark;

  const _CountryCodePicker({
    required this.selected,
    required this.onChanged,
    required this.isDark,
  });

  @override
  State<_CountryCodePicker> createState() => _CountryCodePickerState();
}

class _CountryCodePickerState extends State<_CountryCodePicker> {
  static const _blue = Color(0xFF1B6CA8);

  void _openPicker() {
    final searchCtrl = TextEditingController();
    List<_Country> filtered = List.from(_kCountries);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return Container(
              height: MediaQuery.of(context).size.height * 0.75,
              decoration: BoxDecoration(
                color: widget.isDark ? const Color(0xFF1E1E2E) : Colors.white,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
              ),
              child: Column(
                children: [
                  // Handle bar
                  const SizedBox(height: 12),
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.grey[300],
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      'Select Country',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: widget.isDark ? Colors.white : Colors.black87,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  // Search field
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: TextField(
                      controller: searchCtrl,
                      autofocus: true,
                      decoration: InputDecoration(
                        hintText: 'Search country...',
                        hintStyle: TextStyle(color: Colors.grey[400], fontSize: 14),
                        prefixIcon: const Icon(Icons.search, size: 20, color: Colors.grey),
                        filled: true,
                        fillColor: widget.isDark
                            ? const Color(0xFF2A2A3A)
                            : const Color(0xFFF7F8FA),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                      ),
                      onChanged: (val) {
                        setModalState(() {
                          filtered = _kCountries
                              .where((c) =>
                                  c.name.toLowerCase().contains(val.toLowerCase()) ||
                                  c.dialCode.contains(val))
                              .toList();
                        });
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Divider(height: 1),
                  // Country list
                  Expanded(
                    child: ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (_, i) {
                        final country = filtered[i];
                        final isSelected =
                            country.dialCode == widget.selected.dialCode &&
                            country.name == widget.selected.name;
                        return ListTile(
                          leading: Text(
                            country.flag,
                            style: const TextStyle(fontSize: 24),
                          ),
                          title: Text(
                            country.name,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: isSelected
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                              color: isSelected
                                  ? _blue
                                  : (widget.isDark ? Colors.white : Colors.black87),
                            ),
                          ),
                          trailing: Text(
                            country.dialCode,
                            style: TextStyle(
                              fontSize: 13,
                              color: isSelected ? _blue : Colors.grey[500],
                              fontWeight: isSelected
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                            ),
                          ),
                          onTap: () {
                            widget.onChanged(country);
                            Navigator.pop(ctx);
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: _openPicker,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 11),
        decoration: BoxDecoration(
          color: widget.isDark ? const Color(0xFF2A2A3A) : const Color(0xFFF7F8FA),
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(12),
            bottomLeft: Radius.circular(12),
          ),
          border: Border(
            right: BorderSide(
              color: widget.isDark ? Colors.white12 : Colors.grey.shade300,
              width: 1,
            ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.selected.flag, style: const TextStyle(fontSize: 20)),
            const SizedBox(width: 4),
            Text(
              widget.selected.dialCode,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: _blue,
              ),
            ),
            const SizedBox(width: 2),
            Icon(
              Icons.arrow_drop_down,
              size: 18,
              color: Colors.grey[400],
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
//  Phone field with country picker
// ─────────────────────────────────────────────
class _PhoneField extends StatefulWidget {
  final TextEditingController controller;
  final bool isDark;
  final ValueChanged<_Country>? onCountryChanged;

  const _PhoneField({
    required this.controller,
    required this.isDark,
    this.onCountryChanged,
  });

  @override
  State<_PhoneField> createState() => _PhoneFieldState();
}

class _PhoneFieldState extends State<_PhoneField> {
  _Country _selected = _kDefaultCountry;
  final _focusNode = FocusNode();
  bool _simHintRequested = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _selectCountry(_Country c) {
    setState(() => _selected = c);
    widget.onCountryChanged?.call(c);
  }

  // Autofill / paste / SIM hint give a full "+1 555…" number — move the dial
  // code into the country picker and keep only the national part here.
  void _applyInternationalNumber(String raw) {
    final split =
        splitInternationalNumber(raw, _kCountries.map((c) => c.dialCode));
    if (split == null) return;
    // Keep the current pick when it shares the code (e.g. US vs Canada, +1).
    final country = _selected.dialCode == split.dialCode
        ? _selected
        : _kCountries.firstWhere((c) => c.dialCode == split.dialCode);
    _selectCountry(country);
    widget.controller.value = TextEditingValue(
      text: split.national,
      selection: TextSelection.collapsed(offset: split.national.length),
    );
  }

  // First focus on an empty field: offer the SIM's number (Android only).
  Future<void> _onFocusChanged() async {
    if (!_focusNode.hasFocus ||
        _simHintRequested ||
        widget.controller.text.isNotEmpty) {
      return;
    }
    _simHintRequested = true;
    final number = await requestSimPhoneNumber();
    if (number != null && mounted) _applyInternationalNumber(number);
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _CountryCodePicker(
          selected: _selected,
          isDark: widget.isDark,
          onChanged: _selectCountry,
        ),
        Expanded(
          child: TextField(
            controller: widget.controller,
            focusNode: _focusNode,
            keyboardType: TextInputType.phone,
            // Off on iOS: accepting the QuickType phone suggestion aborts
            // inside UIKit (_UITextChoiceAccelerationAssistant) on iOS 18,
            // even with autocorrect off. Android keeps Google autofill.
            autofillHints: kIsWeb || !Platform.isIOS
                ? const [AutofillHints.telephoneNumber]
                : null,
            autocorrect: false,
            onChanged: _applyInternationalNumber,
            decoration: InputDecoration(
              hintText: 'Phone number (optional)',
              hintStyle: TextStyle(color: Colors.grey[400], fontSize: 14),
              filled: true,
              fillColor: widget.isDark
                  ? const Color(0xFF2A2A3A)
                  : const Color(0xFFF7F8FA),
              border: const OutlineInputBorder(
                borderRadius: BorderRadius.only(
                  topRight: Radius.circular(12),
                  bottomRight: Radius.circular(12),
                ),
                borderSide: BorderSide.none,
              ),
              enabledBorder: const OutlineInputBorder(
                borderRadius: BorderRadius.only(
                  topRight: Radius.circular(12),
                  bottomRight: Radius.circular(12),
                ),
                borderSide: BorderSide.none,
              ),
              focusedBorder: const OutlineInputBorder(
                borderRadius: BorderRadius.only(
                  topRight: Radius.circular(12),
                  bottomRight: Radius.circular(12),
                ),
                borderSide: BorderSide(color: Color(0xFF1B6CA8), width: 1.5),
              ),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            ),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────
//  CompleteProfileScreen
// ─────────────────────────────────────────────
class CompleteProfileScreen extends StatefulWidget {
  // Already-signed-in user (used by the Login screen's Google flow).
  final User? user;

  // Pending Google/Apple credential — not yet signed in. Used by the
  // Register screen's (and Login screen's) social sign-up flow so the
  // Firebase Auth account is only created once the user finishes entering
  // their name/phone below.
  final AuthCredential? pendingCredential;
  final String? pendingDisplayName;
  final String? pendingPhotoUrl;

  // 'google' or 'apple' — which provider pendingCredential came from, so
  // error messages, the stored signInMethod, and sign-out cleanup on abandon
  // match the flow the user actually started.
  final String pendingProvider;

  const CompleteProfileScreen({super.key, required this.user})
      : pendingCredential = null,
        pendingDisplayName = null,
        pendingPhotoUrl = null,
        pendingProvider = 'google';

  const CompleteProfileScreen.pendingGoogleAccount({
    super.key,
    required this.pendingCredential,
    this.pendingDisplayName,
    this.pendingPhotoUrl,
  }) : user = null,
       pendingProvider = 'google';

  const CompleteProfileScreen.pendingAppleAccount({
    super.key,
    required this.pendingCredential,
    this.pendingDisplayName,
  }) : user = null,
       pendingPhotoUrl = null,
       pendingProvider = 'apple';

  @override
  State<CompleteProfileScreen> createState() => _CompleteProfileScreenState();
}

class _CompleteProfileScreenState extends State<CompleteProfileScreen> {
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _referralCodeController = TextEditingController();
  _Country _selectedCountry = _kDefaultCountry;
  bool _isLoading = false;
  bool _agreedToTerms = false;
  bool _confirmedLegalAge = false;
  String _error = '';
  // Google / Apple sign-up: no form. "Setting up your account…", then
  // "Your account is set!" with the two consent boxes; ticking both saves the
  // profile (name/photo from the provider, a code from an invite link) and
  // goes to Home. Only brand-new accounts ever see this — returning users
  // log straight in. Phone and a typed referral code are added later
  // (Profile, and its "Have a referral code?" card). The full form only
  // shows when the provider gave no name, or the setup failed.
  bool _autoCreating = false;
  bool _consentReady = false;
  late final TapGestureRecognizer _termsTap;
  late final TapGestureRecognizer _privacyTap;

  static const _blue = Color(0xFF1B6CA8);
  static const _yellow = Color(0xFFF5A623);

  String get _providerLabel => widget.pendingProvider == 'apple' ? 'Apple' : 'Google';

  late final VoidCallback _unbindReferralLink;

  @override
  void initState() {
    super.initState();
    _unbindReferralLink =
        ReferralLinkService.instance.bindField(_referralCodeController);
    ReferralLinkService.instance.checkClipboardOnce();
    _termsTap = TapGestureRecognizer()
      ..onTap = () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => TermsAndConditions()),
      );
    _privacyTap = TapGestureRecognizer()
      ..onTap = () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => PrivacyPolicy()),
      );
    _nameController.text = widget.user?.displayName ?? widget.pendingDisplayName ?? '';
    if (_nameController.text.trim().isNotEmpty) {
      _autoCreating = true;
      Future.delayed(const Duration(milliseconds: 900), () {
        if (mounted) setState(() => _consentReady = true);
      });
    }
  }

  // "I changed my mind": no account is created. A pending Google/Apple
  // sign-in was never completed, so just go back (dispose clears Google's
  // remembered account). An already-signed-in user without a profile is
  // signed out and sent to Welcome.
  Future<void> _cancelSignup() async {
    if (_isLoading) return;
    if (widget.pendingCredential != null) {
      Navigator.of(context).pop();
      return;
    }
    try {
      await GoogleSignIn().signOut();
    } catch (_) {}
    await FirebaseAuth.instance.signOut();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const WelcomeScreen()),
      (route) => false,
    );
  }

  // Consent screen: once both boxes are ticked, finish on its own (a beat
  // later, so the second tick is seen).
  void _setConsent({bool? legalAge, bool? terms}) {
    setState(() {
      if (legalAge != null) _confirmedLegalAge = legalAge;
      if (terms != null) _agreedToTerms = terms;
    });
    if (_confirmedLegalAge && _agreedToTerms) {
      Future.delayed(const Duration(milliseconds: 400), () {
        if (mounted && _confirmedLegalAge && _agreedToTerms && !_isLoading) {
          _saveProfile();
        }
      });
    }
  }

  Future<String> _generateReferralCode() async {
    const letters = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    const digits = '0123456789';
    final rand = Random();
    while (true) {
      final code = [
        letters[rand.nextInt(letters.length)],
        letters[rand.nextInt(letters.length)],
        digits[rand.nextInt(digits.length)],
        digits[rand.nextInt(digits.length)],
        letters[rand.nextInt(letters.length)],
        letters[rand.nextInt(letters.length)],
        digits[rand.nextInt(digits.length)],
        digits[rand.nextInt(digits.length)],
      ].join();
      final query = await FirebaseFirestore.instance
          .collection('users')
          .where('referrals.referral_code', isEqualTo: code)
          .limit(1)
          .get();
      if (query.docs.isEmpty) return code;
    }
  }

  Future<Map<String, dynamic>?> _validateReferralCode(String code) =>
      // users/{uid} isn't readable before sign-in — the server checks it.
      PublicLookupService.lookupReferral(code);


  Future<void> _saveProfile() async {
    final name = _nameController.text.trim();
    final phone = normalizePhoneDigits(_phoneController.text);
    final referralCode = _referralCodeController.text.trim().toUpperCase();

    // Phone is optional.
    if (name.isEmpty) {
      setState(() => _error = 'Name is required.');
      return;
    }

    if (!_confirmedLegalAge) {
      setState(() => _error = 'Please confirm that you are of legal age to continue.');
      return;
    }

    if (!_agreedToTerms) {
      setState(
        () => _error =
            'Please agree to the Terms of Service and Privacy Policy to continue.',
      );
      return;
    }

    // Validated against the selected country, so a number in another
    // country's format (e.g. PH "0917…" with +1 selected) is rejected.
    // Optional: left blank → saved as ''.
    final fullPhone = phone.isEmpty
        ? ''
        : buildFullPhone(_selectedCountry.dialCode, phone);
    if (fullPhone == null) {
      setState(
        () => _error =
            "That doesn't look like a valid ${_selectedCountry.name} "
            '(${_selectedCountry.dialCode}) phone number. Check the number '
            'or change the country code.',
      );
      return;
    }

    Map<String, dynamic>? referralData;
    if (referralCode.isNotEmpty && _autoCreating) {
      // From an invite link: apply it if it's valid, never block sign-up.
      if (referralCode.length == 8) {
        referralData = await _validateReferralCode(referralCode);
      }
    } else if (referralCode.isNotEmpty) {
      if (referralCode.length != 8) {
        setState(() => _error = 'Referral code must be 8 characters (e.g. GX82KL19)');
        return;
      }
      referralData = await _validateReferralCode(referralCode);
      if (referralData == null) {
        setState(() => _error = 'Invalid referral code. Please check and try again.');
        return;
      }
    }

    setState(() {
      _isLoading = true;
      _error = '';
    });

    User authUser;
    if (widget.user != null) {
      authUser = widget.user!;
    } else {
      // Only now — once name & phone are filled in — do we actually create
      // the Firebase Auth account for this Google sign-up. This avoids
      // leaving an authenticated user with no profile if something goes
      // wrong (lost connection, app closed, email already registered,
      // etc.) before this point.
      try {
        isCompletingRegistration.value = true;
        final userCred = await FirebaseAuth.instance
            .signInWithCredential(widget.pendingCredential!);
        authUser = userCred.user!;
      } on FirebaseAuthException catch (e) {
        String message;
        switch (e.code) {
          case 'account-exists-with-different-credential':
            message =
                'This email is already linked to a different sign-in method. Log in with that method instead.';
            break;
          case 'network-request-failed':
            message = 'No internet connection. Check your connection and try again.';
            break;
          case 'user-disabled':
            message = 'This account has been disabled. Contact support for help.';
            break;
          case 'too-many-requests':
            message = 'Too many attempts. Please try again later.';
            break;
          default:
            message =
                '[${e.code}] ${e.message ?? "$_providerLabel Sign-In failed. Please try again."}';
        }
        isCompletingRegistration.value = false;
        if (mounted) setState(() { _error = message; _isLoading = false; });
        return;
      } catch (e) {
        isCompletingRegistration.value = false;
        if (mounted) {
          setState(() {
            _error = '$_providerLabel Sign-In failed: $e';
            _isLoading = false;
          });
        }
        return;
      }

      // This account may already be fully registered (e.g. the user
      // re-triggered sign-up on an existing account) — don't overwrite
      // their profile, just continue into the app.
      final existingDoc = await FirebaseFirestore.instance
          .collection('users')
          .doc(authUser.uid)
          .get();
      final existingData = existingDoc.data();
      if (existingDoc.exists && isProfileComplete(existingData)) {
        isCompletingRegistration.value = false;
        if (mounted) {
          Navigator.of(context).pushAndRemoveUntil(
            MaterialPageRoute(builder: (_) => const DashboardScreen()),
            (route) => false,
          );
        }
        return;
      }
    }

    try {
      final userId = await generateUserId();
      final String? referrerId = referralData?['userId'] as String?;
      final String? referrerName = referralData?['name'] as String?;

      final batch = FirebaseFirestore.instance.batch();
      final newUserRef = FirebaseFirestore.instance
          .collection('users')
          .doc(authUser.uid);

      batch.set(newUserRef, {
        'userId'          : userId,
        'email'           : authUser.email ?? '',
        'name'            : name,
        'legalAgeConfirmed'  : true,
        'legalAgeConfirmedAt': Timestamp.now(),
        'phone'           : fullPhone,
        'photoUrl'        : authUser.photoURL ?? widget.pendingPhotoUrl ?? '',
        'balance'         : 0,
        'createdAt'       : Timestamp.now(),
        'termsAccepted'   : true,
        'termsAcceptedAt' : Timestamp.now(),
        // Where Terms / legal age were agreed: the boxes on the Google/Apple
        // "Your account is set!" screen, or the sign-up form's boxes.
        'consentMethod'   : _autoCreating
            ? '${widget.user != null ? 'google' : widget.pendingProvider}_signup_consent'
            : 'signup_form',
        'skills'          : [],
        'openGigsUnlocked': false,
        'signInMethod'    : widget.user != null ? 'google' : widget.pendingProvider,
        // New workers start online (visible to hosts). Quick Gigs and Auto
        // Accept stay off until the worker turns them on.
        'availableForGigs': true,
        'slot'            : 'AVAILABLE',
        'isVerified'      : 'unverified',
        'referredBy'      : referrerId,
        'referrals'       : {
          'referral_code'         : await _generateReferralCode(),
          'referral_level'        : 0,
          'referrals_count'       : 0,
          'verified_referrals'    : 0,
          'not_verified_referrals': 0,
          'pending_referrals'     : 0,
          'cancelled_referrals'   : 0,
          'rejected_referrals'    : 0,
          'referredByUID'         : referrerId,
          'referredByName'        : referrerName,
        },
      });

      if (referrerId != null) {
        final referralListRef = FirebaseFirestore.instance
            .collection('users')
            .doc(referrerId)
            .collection('referrals_list')
            .doc(authUser.uid);
        batch.set(referralListRef, {
          'name'              : name,
          'email'             : authUser.email ?? '',
          'joined_at'         : Timestamp.now(),
          'referral_code_used': referralCode,
          'isVerified'        : 'unverified',
        });
      }
      // The referrer's counters + level are updated server-side
      // (onReferralJoined), so many sign-ups on one referral code at once
      // never contend on the referrer's doc and fail this batch.
      await batch.commit();
      if (referrerId != null) ReferralLinkService.instance.clear();

      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const DashboardScreen()),
          (route) => false,
        );
        Future.delayed(const Duration(milliseconds: 300), () {
          if (navigatorKey.currentContext != null) {
            ScaffoldMessenger.of(navigatorKey.currentContext!).showSnackBar(
              SnackBar(
                content: Row(children: [
                  const Icon(Icons.check_circle_outline, color: Colors.white),
                  const SizedBox(width: 10),
                  Expanded(child: Text(referrerName != null
                      ? "Welcome to Giggre! You joined with $referrerName's referral code."
                      : 'Welcome to Giggre! Your account is ready.')),
                ]),
                backgroundColor: const Color(0xFF1B6CA8),
                behavior: SnackBarBehavior.floating,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                duration: const Duration(seconds: 3),
              ),
            );
          }
        });
      }
    } catch (e) {
      // Firestore write failed — sign out and send back to login so the user
      // isn't left authenticated without a profile record. disconnect()
      // throws when the session isn't a Google sign-in — swallow it so that
      // doesn't abort the sign-out we actually need here.
      try {
        await GoogleSignIn().disconnect();
      } catch (_) {}
      await FirebaseAuth.instance.signOut();
      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(
            builder: (_) => const WelcomeScreen(
              errorMessage: 'Account setup failed. Please sign in again.',
            ),
          ),
          (route) => false,
        );
      }
    } finally {
      isCompletingRegistration.value = false;
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  void dispose() {
    // Leaving this screen without finishing means the picked Google account
    // was never actually signed into Firebase (see the deferred sign-in in
    // signInWithGoogle/_signupSignInWithGoogle) — but GoogleSignIn's own
    // plugin cache still remembers it as "selected", so the next attempt
    // would silently reuse the same account instead of showing the picker
    // again. Clear it here so backing out always gives a clean retry.
    if (widget.pendingCredential != null && widget.pendingProvider == 'google') {
      GoogleSignIn().signOut();
    }
    _unbindReferralLink();
    _nameController.dispose();
    _phoneController.dispose();
    _referralCodeController.dispose();
    _termsTap.dispose();
    _privacyTap.dispose();
    super.dispose();
  }

  InputDecoration _inputDecoration({
    required String hint,
    required IconData icon,
    required bool isDark,
  }) {
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: Colors.grey[400], fontSize: 14),
      prefixIcon: Icon(icon, color: _blue, size: 20),
      filled: true,
      fillColor: isDark ? const Color(0xFF2A2A3A) : const Color(0xFFF7F8FA),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: _blue, width: 1.5),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    );
  }

  Widget _sectionLabel(String label) {
    return Text(
      label.toUpperCase(),
      style: TextStyle(
        fontSize: 10,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.2,
        color: Colors.grey[400],
      ),
    );
  }

  Widget _buildSettingUp(Color bg) => Scaffold(
        backgroundColor: bg,
        body: const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: _blue),
              SizedBox(height: 18),
              Text(
                'Setting up your account…',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      );

  Widget _consentRow({
    required bool value,
    required ValueChanged<bool> onChanged,
    required Widget label,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: _isLoading ? null : () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: 44,
              height: 44,
              child: Checkbox(
                value: value,
                activeColor: _blue,
                onChanged: _isLoading ? null : (v) => onChanged(v ?? false),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(child: label),
          ],
        ),
      ),
    );
  }

  Widget _buildConsentScreen(bool isDark, Color cardColor) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final sub = isDark ? Colors.grey[400] : Colors.grey[700];
    final firstName = _nameController.text.trim().split(' ').first;
    final labelStyle = TextStyle(fontSize: 13.5, height: 1.4, color: onSurface);
    const linkStyle = TextStyle(
      fontWeight: FontWeight.w700,
      color: _blue,
      decoration: TextDecoration.underline,
    );
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        automaticallyImplyLeading: false,
        // Backing out before agreeing creates no account.
        leading: _isLoading
            ? null
            : IconButton(
                tooltip: 'Cancel',
                icon: const Icon(Icons.close_rounded, color: _blue),
                onPressed: _cancelSignup,
              ),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  EntranceAnimation(
                    type: EntranceAnimationType.fadeInSlideUp,
                    delay: const Duration(milliseconds: 100),
                    child: Container(
                      width: 76,
                      height: 76,
                      decoration: BoxDecoration(
                        color: const Color(0xFF2E9E6B).withValues(alpha: 0.12),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.check_rounded, color: Color(0xFF2E9E6B), size: 42),
                    ),
                  ),
                  const SizedBox(height: 20),
                  EntranceAnimation(
                    type: EntranceAnimationType.fadeInSlideUp,
                    delay: const Duration(milliseconds: 180),
                    child: Text(
                      'Your account is set!',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: onSurface, fontSize: 24, fontWeight: FontWeight.w800),
                    ),
                  ),
                  const SizedBox(height: 10),
                  EntranceAnimation(
                    type: EntranceAnimationType.fadeInSlideUp,
                    delay: const Duration(milliseconds: 260),
                    child: Text(
                      '${firstName.isNotEmpty ? 'Hi $firstName! ' : ''}Just one quick formality before you start. '
                      'Please check both boxes to continue.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: sub, fontSize: 14, height: 1.45),
                    ),
                  ),
                  const SizedBox(height: 24),
                  EntranceAnimation(
                    type: EntranceAnimationType.fadeInSlideUp,
                    delay: const Duration(milliseconds: 340),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(8, 10, 16, 10),
                      decoration: BoxDecoration(
                        color: cardColor,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: isDark ? Colors.white.withValues(alpha: 0.10) : const Color(0xFFE2E8F0),
                        ),
                      ),
                      child: Column(
                        children: [
                          _consentRow(
                            value: _confirmedLegalAge,
                            onChanged: (v) => _setConsent(legalAge: v),
                            label: Text(
                              'I confirm that I am of legal age and legally allowed to work and accept gigs.',
                              style: labelStyle,
                            ),
                          ),
                          _consentRow(
                            value: _agreedToTerms,
                            onChanged: (v) => _setConsent(terms: v),
                            label: Text.rich(
                              TextSpan(
                                style: labelStyle,
                                children: [
                                  const TextSpan(text: "I have read and agree to Giggre's "),
                                  TextSpan(text: 'Terms of Service', style: linkStyle, recognizer: _termsTap),
                                  const TextSpan(text: ' and '),
                                  TextSpan(text: 'Privacy Policy', style: linkStyle, recognizer: _privacyTap),
                                  const TextSpan(text: '.'),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    height: 24,
                    child: _isLoading
                        ? Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2, color: _blue),
                              ),
                              const SizedBox(width: 10),
                              Text('Taking you in…', style: TextStyle(color: sub, fontSize: 13)),
                            ],
                          )
                        : null,
                  ),
                  const SizedBox(height: 12),
                  if (!_isLoading)
                    EntranceAnimation(
                      type: EntranceAnimationType.fadeInSlideUp,
                      delay: const Duration(milliseconds: 440),
                      child: TextButton(
                        onPressed: _cancelSignup,
                        child: Text(
                          "I changed my mind, don't create my account",
                          style: TextStyle(color: sub, fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).scaffoldBackgroundColor;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardColor = isDark ? const Color(0xFF1E1E2E) : Colors.white;

    // Google / Apple sign-up (see _autoCreating). If the setup fails with an
    // error, the full form below shows with that error so they can retry.
    if (_autoCreating && _error.isEmpty) {
      // Cross-fade from "Setting up…" to the consent screen, whose parts
      // then fade in and rise one after another.
      return AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        child: _consentReady
            ? KeyedSubtree(
                key: const ValueKey('consent'),
                child: _buildConsentScreen(isDark, cardColor),
              )
            : KeyedSubtree(
                key: const ValueKey('setting-up'),
                child: _buildSettingUp(bg),
              ),
      );
    }

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        elevation: 0,
        leading: const BackButton(color: _blue),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Column(
              children: [
                Image.asset('assets/images/logo.png', height: 72),
                const SizedBox(height: 14),
                const Text(
                  'Complete Your Profile',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: _blue,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  "Just a few more details and you're all set!",
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: Colors.grey[500]),
                ),
                const SizedBox(height: 28),

                // ─── FORM CARD ───
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: cardColor,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [
                      BoxShadow(
                        color:
                            Colors.black.withOpacity(isDark ? 0.3 : 0.06),
                        blurRadius: 20,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _sectionLabel('Personal Info'),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _nameController,
                        textCapitalization: TextCapitalization.words,
                        decoration: _inputDecoration(
                          hint: 'Name',
                          icon: Icons.person_outline,
                          isDark: isDark,
                        ),
                      ),
                      const SizedBox(height: 12),
                      _PhoneField(
                        controller: _phoneController,
                        isDark: isDark,
                        onCountryChanged: (c) =>
                            setState(() => _selectedCountry = c),
                      ),
                      const SizedBox(height: 20),
                      _sectionLabel('Referral Code'),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _referralCodeController,
                        textCapitalization: TextCapitalization.characters,
                        decoration: _inputDecoration(
                          hint: 'e.g. GX82KL19  (Optional)',
                          icon: Icons.card_giftcard_outlined,
                          isDark: isDark,
                        ).copyWith(
                          suffixIcon: ValueListenableBuilder(
                            valueListenable: _referralCodeController,
                            builder: (_, val, __) => val.text.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.close,
                                        size: 18, color: Colors.grey),
                                    onPressed: () =>
                                        _referralCodeController.clear(),
                                  )
                                : const SizedBox.shrink(),
                          ),
                          helperText:
                              "Enter a friend's referral code to get started together",
                          helperStyle:
                              TextStyle(fontSize: 11, color: Colors.grey[400]),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // ─── LEGAL AGE ───
                _LegalAgeCheckbox(
                  value: _confirmedLegalAge,
                  onChanged: (v) => setState(() => _confirmedLegalAge = v),
                ),

                // ─── TERMS & CONDITIONS ───
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    // Explicit 44x44 tap target (the accessibility
                    // minimum) — shrinkWrap so Checkbox doesn't fall back
                    // to its own default 48x48 minimum and overflow this box.
                    SizedBox(
                      width: 44,
                      height: 44,
                      child: Checkbox(
                        value: _agreedToTerms,
                        onChanged: (v) =>
                            setState(() => _agreedToTerms = v ?? false),
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: RichText(
                        text: TextSpan(
                          style: TextStyle(fontSize: 9.5, color: Colors.grey[500]),
                          children: [
                            const TextSpan(
                              text: "I have read and agree to Giggre's ",
                            ),
                            TextSpan(
                              text: 'Terms of Service',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                decoration: TextDecoration.underline,
                              ),
                              recognizer: _termsTap,
                            ),
                            const TextSpan(text: ' and '),
                            TextSpan(
                              text: 'Privacy Policy',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                decoration: TextDecoration.underline,
                              ),
                              recognizer: _privacyTap,
                            ),
                            const TextSpan(text: '.'),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                if (_error.isNotEmpty) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: Colors.red[50],
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.red[200]!),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.error_outline,
                            color: Colors.red, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(_error,
                              style: const TextStyle(
                                  color: Colors.red, fontSize: 13)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],

                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: ElevatedButton(
                    onPressed: _isLoading ? null : _saveProfile,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _yellow,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30)),
                    ),
                    child: _isLoading
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                                color: Colors.white, strokeWidth: 2.5),
                          )
                        : Text('Save & Continue'.toUpperCase(),
                            style: const TextStyle(
                                fontSize: 15, fontWeight: FontWeight.bold)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
//  RegisterScreen
// ─────────────────────────────────────────────
class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _referralCode = TextEditingController();
  _Country _selectedCountry = _kDefaultCountry;

  bool isLoading = false;
  bool isGoogleLoading = false;
  bool isAppleLoading = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  bool _confirmedLegalAge = false;
  String error = '';

  static const _blue = Color(0xFF1B6CA8);
  static const _yellow = Color(0xFFF5A623);

  late final VoidCallback _unbindReferralLink;

  @override
  void initState() {
    super.initState();
    _unbindReferralLink = ReferralLinkService.instance.bindField(_referralCode);
    ReferralLinkService.instance.checkClipboardOnce();
  }

  Future<void> signInWithGoogle() async {
    setState(() {
      isGoogleLoading = true;
      error = '';
    });
    try {
      final googleSignIn = buildGoogleSignIn();
      // Force the account picker to reappear every attempt — signIn() alone
      // silently re-returns whatever account was picked last time (e.g. an
      // unregistered account chosen by mistake), even across app restarts.
      await googleSignIn.signOut();
      final googleUser = await googleSignIn.signIn();
      if (googleUser == null) {
        setState(() => isGoogleLoading = false);
        return;
      }
      final googleAuth  = await googleUser.authentication;
      final idToken     = googleAuth.idToken;
      final accessToken = googleAuth.accessToken;
      if (idToken == null && accessToken == null) {
        throw Exception('Failed to obtain Google credentials. Please try again.');
      }
      final credential = GoogleAuthProvider.credential(
        accessToken: accessToken,
        idToken: idToken,
      );
      // Don't create the Firebase Auth account yet — wait until the user
      // finishes entering their name/phone and taps Save & Continue, so we
      // never leave a half-registered account behind if they lose their
      // connection or back out before finishing (e.g. email turns out to
      // already be registered).
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => CompleteProfileScreen.pendingGoogleAccount(
            pendingCredential: credential,
            pendingDisplayName: googleUser.displayName,
            pendingPhotoUrl: googleUser.photoUrl,
          ),
        ),
      );
    } catch (e) {
      debugPrint('[GoogleSignIn] register error: $e');
      if (mounted) {
        setState(() => error = 'Google Sign-In failed. Please try again.');
      }
    } finally {
      if (mounted) setState(() => isGoogleLoading = false);
    }
  }

  Future<void> signInWithApple() async {
    setState(() {
      isAppleLoading = true;
      error = '';
    });
    try {
      final rawNonce = generateNonce();
      final appleCredential = await SignInWithApple.getAppleIDCredential(
        scopes: [
          AppleIDAuthorizationScopes.email,
          AppleIDAuthorizationScopes.fullName,
        ],
        nonce: sha256ofString(rawNonce),
      );
      final idToken = appleCredential.identityToken;
      if (idToken == null) {
        throw Exception('Failed to obtain Apple credentials. Please try again.');
      }
      final credential = OAuthProvider('apple.com').credential(
        idToken: idToken,
        rawNonce: rawNonce,
        accessToken: appleCredential.authorizationCode,
      );
      final displayName = [appleCredential.givenName, appleCredential.familyName]
          .where((s) => s != null && s.isNotEmpty)
          .join(' ');
      // Don't create the Firebase Auth account yet — same deferred pattern
      // as Google above, so we never leave a half-registered account behind.
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => CompleteProfileScreen.pendingAppleAccount(
            pendingCredential: credential,
            pendingDisplayName: displayName.isNotEmpty ? displayName : null,
          ),
        ),
      );
    } on SignInWithAppleAuthorizationException catch (e) {
      if (e.code != AuthorizationErrorCode.canceled && mounted) {
        setState(() => error = 'Apple Sign-In failed. Please try again.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => error = 'Apple Sign-In failed. Please try again.');
      }
    } finally {
      if (mounted) setState(() => isAppleLoading = false);
    }
  }

  Future<String> _generateReferralCode() async {
    const letters = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    const digits = '0123456789';
    final rand = Random();
    while (true) {
      final code = [
        letters[rand.nextInt(letters.length)],
        letters[rand.nextInt(letters.length)],
        digits[rand.nextInt(digits.length)],
        digits[rand.nextInt(digits.length)],
        letters[rand.nextInt(letters.length)],
        letters[rand.nextInt(letters.length)],
        digits[rand.nextInt(digits.length)],
        digits[rand.nextInt(digits.length)],
      ].join();
      final query = await FirebaseFirestore.instance
          .collection('users')
          .where('referrals.referral_code', isEqualTo: code)
          .limit(1)
          .get();
      if (query.docs.isEmpty) return code;
    }
  }

  Future<Map<String, dynamic>?> _validateReferralCode(String code) =>
      // users/{uid} isn't readable before sign-in — the server checks it.
      PublicLookupService.lookupReferral(code);


  Future<void> register() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text.trim();
    final confirmPassword = _confirmPasswordController.text.trim();
    final name = _nameController.text.trim();
    final phone = normalizePhoneDigits(_phoneController.text);
    final referralCode = _referralCode.text.trim().toUpperCase();

    // Phone is optional; everything else is required.
    if (email.isEmpty ||
        password.isEmpty ||
        confirmPassword.isEmpty ||
        name.isEmpty) {
      setState(() => error = 'Please fill in all required fields');
      return;
    }

    if (name.length < 2) {
      setState(() => error = 'Name must be at least 2 characters.');
      return;
    }

    if (!_confirmedLegalAge) {
      setState(() => error = 'Please confirm that you are of legal age to continue.');
      return;
    }

    if (!isPasswordStrong(password)) {
      setState(
        () => error =
            'Password must be at least 8 characters and include an uppercase '
            'letter, a lowercase letter, a number, and a special character.',
      );
      return;
    }
    if (password != confirmPassword) {
      setState(() => error = 'Passwords do not match');
      return;
    }

    // Validated against the selected country, so a number in another
    // country's format (e.g. PH "0917…" with +1 selected) is rejected.
    // Optional: left blank → saved as ''.
    final fullPhone = phone.isEmpty
        ? ''
        : buildFullPhone(_selectedCountry.dialCode, phone);
    if (fullPhone == null) {
      setState(
        () => error =
            "That doesn't look like a valid ${_selectedCountry.name} "
            '(${_selectedCountry.dialCode}) phone number. Check the number '
            'or change the country code.',
      );
      return;
    }

    Map<String, dynamic>? referralData;
    if (referralCode.isNotEmpty) {
      if (referralCode.length != 8) {
        setState(() =>
            error = 'Referral code must be 8 characters (e.g. GX82KL19)');
        return;
      }
      referralData = await _validateReferralCode(referralCode);
      if (referralData == null) {
        setState(() =>
            error = 'Invalid referral code. Please check and try again.');
        return;
      }
    }

    UserCredential? cred;
    try {
      setState(() {
        isLoading = true;
        error = '';
      });

      isCompletingRegistration.value = true;
      cred = await FirebaseAuth.instance.createUserWithEmailAndPassword(
        email: email,
        password: password,
      );
      final userId = await generateUserId();
      final newUid = cred.user!.uid;

      final String? referrerId =
          referralData != null ? referralData['userId'] as String : null;
      final String? referrerName =
          referralData != null ? referralData['name'] as String? : null;

      final batch = FirebaseFirestore.instance.batch();
      final newUserRef =
          FirebaseFirestore.instance.collection('users').doc(newUid);

      batch.set(newUserRef, {
        'userId'          : userId,
        'email'           : email,
        'name'            : name,
        'legalAgeConfirmed'  : true,
        'legalAgeConfirmedAt': Timestamp.now(),
        'phone'           : fullPhone,
        'balance'         : 0,
        'createdAt'       : Timestamp.now(),
        'skills'          : [],
        'openGigsUnlocked': false,
        'signInMethod'    : 'email',
        'slot'            : 'AVAILABLE',
        // New workers start online (visible to hosts). Quick Gigs and Auto
        // Accept stay off until the worker turns them on.
        'availableForGigs': true,
        'acceptanceRate'  : 1.0,
        'isVerified'      : 'unverified',
        'referredBy'      : referrerId,
        'referrals'       : {
          'referral_code'         : await _generateReferralCode(),
          'referral_level'        : 0,
          'referrals_count'       : 0,
          'verified_referrals'    : 0,
          'not_verified_referrals': 0,
          'pending_referrals'     : 0,
          'cancelled_referrals'   : 0,
          'rejected_referrals'    : 0,
          'referredByUID'         : referrerId,
          'referredByName'        : referrerName,
        },
      });

      if (referrerId != null) {
        final referralListRef = FirebaseFirestore.instance
            .collection('users')
            .doc(referrerId)
            .collection('referrals_list')
            .doc(newUid);
        batch.set(referralListRef, {
          'name'              : name,
          'email'             : email,
          'joined_at'         : Timestamp.now(),
          'referral_code_used': referralCode,
          'isVerified'        : 'unverified',
        });
      }
      // The referrer's counters + level are updated server-side
      // (onReferralJoined), so many sign-ups on one referral code at once
      // never contend on the referrer's doc and fail this batch.
      await batch.commit();

      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const DashboardScreen()),
          (route) => false,
        );
        Future.delayed(const Duration(milliseconds: 300), () {
          if (navigatorKey.currentContext != null) {
            ScaffoldMessenger.of(navigatorKey.currentContext!).showSnackBar(
              SnackBar(
                content: const Row(children: [
                  Icon(Icons.check_circle_outline, color: Colors.white),
                  SizedBox(width: 10),
                  Expanded(
                      child: Text(
                          'Welcome to Giggre! Your account is ready.')),
                ]),
                backgroundColor: const Color(0xFF1B6CA8),
                behavior: SnackBarBehavior.floating,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                duration: const Duration(seconds: 3),
              ),
            );
          }
        });
      }
    } on FirebaseAuthException catch (e) {
      String message;
      switch (e.code) {
        case 'email-already-in-use':
          message = 'This email is already registered. Try logging in instead.';
          break;
        case 'account-exists-with-different-credential':
          message = 'This email is linked to a Google account. Log in with Google instead.';
          break;
        case 'invalid-email':
          message = 'Please enter a valid email address.';
          break;
        case 'weak-password':
          message = 'Password is too weak. Please choose a stronger one.';
          break;
        case 'network-request-failed':
          message = 'No internet connection. Check your connection and try again.';
          break;
        case 'too-many-requests':
          message = 'Too many attempts. Please try again later.';
          break;
        case 'operation-not-allowed':
          message = 'Email registration is currently unavailable.';
          break;
        case 'user-disabled':
          message = 'This account has been disabled. Contact support for help.';
          break;
        default:
          message = e.message ?? 'Registration failed. Please try again.';
      }
      if (mounted) setState(() => error = message);
    } catch (e) {
      // Auth succeeded but Firestore failed — delete the auth account so the
      // email is not permanently locked out.
      await cred?.user?.delete();
      if (mounted)
        setState(() => error = 'Something went wrong. Please try again.');
    } finally {
      isCompletingRegistration.value = false;
      if (mounted) setState(() => isLoading = false);
    }
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _nameController.dispose();
    _phoneController.dispose();
    _unbindReferralLink();
    _referralCode.dispose();
    super.dispose();
  }

  Widget _sectionLabel(String label) {
    return Text(
      label.toUpperCase(),
      style: TextStyle(
        fontSize: 10,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.2,
        color: Colors.grey[400],
      ),
    );
  }

  InputDecoration _inputDecoration({
    required String hint,
    required IconData icon,
    required bool isDark,
  }) {
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: Colors.grey[400], fontSize: 14),
      prefixIcon: Icon(icon, color: _blue, size: 20),
      filled: true,
      fillColor: isDark ? const Color(0xFF2A2A3A) : const Color(0xFFF7F8FA),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: _blue, width: 1.5),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    required bool isDark,
    TextInputType keyboardType = TextInputType.text,
    TextCapitalization capitalization = TextCapitalization.none,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      textCapitalization: capitalization,
      decoration: _inputDecoration(hint: hint, icon: icon, isDark: isDark),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardColor = isDark ? const Color(0xFF1E1E2E) : Colors.white;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        automaticallyImplyLeading: false,
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // ─── HEADER ───
                Image.asset('assets/images/logo.png', height: 80),
                const SizedBox(height: 12),
                const Text(
                  'Create Account',
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    color: _blue,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Join Giggre and start earning today!',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: Colors.grey[500]),
                ),
                const SizedBox(height: 28),

                // ─── FORM CARD ───
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: cardColor,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black
                            .withOpacity(isDark ? 0.3 : 0.06),
                        blurRadius: 20,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _sectionLabel('Personal Info'),
                      const SizedBox(height: 10),
                      _field(
                        controller: _nameController,
                        hint: 'Name',
                        icon: Icons.person_outline,
                        capitalization: TextCapitalization.words,
                        isDark: isDark,
                      ),
                      const SizedBox(height: 12),
                      _PhoneField(
                        controller: _phoneController,
                        isDark: isDark,
                        onCountryChanged: (c) =>
                            setState(() => _selectedCountry = c),
                      ),
                      const SizedBox(height: 20),
                      _sectionLabel('Account Details'),
                      const SizedBox(height: 10),
                      _field(
                        controller: _emailController,
                        hint: 'Email Address',
                        icon: Icons.email_outlined,
                        keyboardType: TextInputType.emailAddress,
                        isDark: isDark,
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _passwordController,
                        obscureText: _obscurePassword,
                        decoration: _inputDecoration(
                          hint: 'Password',
                          icon: Icons.lock_outline,
                          isDark: isDark,
                        ).copyWith(
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              color: Colors.grey[400],
                              size: 20,
                            ),
                            onPressed: () => setState(
                                () => _obscurePassword = !_obscurePassword),
                          ),
                        ),
                      ),
                      _PasswordRequirementsChecklist(
                        passwordController: _passwordController,
                        isDark: isDark,
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _confirmPasswordController,
                        obscureText: _obscureConfirmPassword,
                        decoration: _inputDecoration(
                          hint: 'Confirm Password',
                          icon: Icons.lock_outline,
                          isDark: isDark,
                        ).copyWith(
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscureConfirmPassword
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              color: Colors.grey[400],
                              size: 20,
                            ),
                            onPressed: () => setState(() =>
                                _obscureConfirmPassword =
                                    !_obscureConfirmPassword),
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),
                      _sectionLabel('Referral Code'),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _referralCode,
                        textCapitalization: TextCapitalization.characters,
                        decoration: _inputDecoration(
                          hint: 'e.g. GX82KL19  (Optional)',
                          icon: Icons.card_giftcard_outlined,
                          isDark: isDark,
                        ).copyWith(
                          suffixIcon: ValueListenableBuilder(
                            valueListenable: _referralCode,
                            builder: (_, val, __) => val.text.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.close,
                                        size: 18, color: Colors.grey),
                                    onPressed: () => _referralCode.clear(),
                                  )
                                : const SizedBox.shrink(),
                          ),
                          helperText:
                              "Enter a friend's referral code to get started together",
                          helperStyle:
                              TextStyle(fontSize: 11, color: Colors.grey[400]),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // ─── LEGAL AGE ───
                _LegalAgeCheckbox(
                  value: _confirmedLegalAge,
                  onChanged: (v) => setState(() => _confirmedLegalAge = v),
                ),
                const SizedBox(height: 12),

                // ─── ERROR ───
                if (error.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: Colors.red[50],
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.red[200]!),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.error_outline,
                            color: Colors.red, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(error,
                              style: const TextStyle(
                                  color: Colors.red, fontSize: 13)),
                        ),
                      ],
                    ),
                  ),

                // ─── CREATE ACCOUNT BUTTON ───
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: ElevatedButton(
                    onPressed: isLoading
                        ? null
                        : () {
                            SoundService.tap();
                            register();
                          },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _yellow,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30)),
                    ),
                    child: isLoading
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                                color: Colors.white, strokeWidth: 2.5),
                          )
                        : Text('Create Account'.toUpperCase(),
                            style: const TextStyle(
                                fontSize: 15, fontWeight: FontWeight.bold)),
                  ),
                ),

                const SizedBox(height: 20),

                // ─── DIVIDER ───
                Row(
                  children: [
                    const Expanded(child: Divider()),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text('or sign up with',
                          style: TextStyle(
                              color: Colors.grey[400], fontSize: 12)),
                    ),
                    const Expanded(child: Divider()),
                  ],
                ),

                const SizedBox(height: 16),

                // ─── SOCIAL LOGO ROW ───
                _SocialLogoRow(
                  onGoogleTap: signInWithGoogle,
                  isGoogleLoading: isGoogleLoading,
                  onAppleTap: signInWithApple,
                  isAppleLoading: isAppleLoading,
                ),

                const SizedBox(height: 24),

                // ─── LOGIN LINK ───
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text('Already have an account? ',
                        style: TextStyle(
                            color: Colors.grey[500], fontSize: 13)),
                    GestureDetector(
                      onTap: () {
                        SoundService.tap();
                        Navigator.pop(context);
                      },
                      child: const Text('Log In',
                          style: TextStyle(
                              color: _blue,
                              fontWeight: FontWeight.bold,
                              fontSize: 13)),
                    ),
                  ],
                ),

                const SizedBox(height: 32),
              ],
            ),
          ),
        ),
      ),
    );
  }
} // ← end _RegisterScreenState

// Live password-strength feedback, shown only under the Password field —
// rebuilds off the controller directly so it updates per keystroke without
// needing a parent setState.
class _LegalAgeCheckbox extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;

  const _LegalAgeCheckbox({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // Explicit 44x44 tap target, matching the terms checkbox.
        SizedBox(
          width: 44,
          height: 44,
          child: Checkbox(
            value: value,
            onChanged: (v) => onChanged(v ?? false),
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onChanged(!value),
            child: Text(
              'I confirm that I am of legal age and legally allowed to work and accept gigs.',
              style: TextStyle(fontSize: 9.5, color: Colors.grey[500]),
            ),
          ),
        ),
      ],
    );
  }
}

class _PasswordRequirementsChecklist extends StatelessWidget {
  final TextEditingController passwordController;
  final bool isDark;

  const _PasswordRequirementsChecklist({
    required this.passwordController,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final mutedColor = isDark ? Colors.grey[500] : Colors.grey[400];
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: passwordController,
      builder: (context, value, _) {
        if (value.text.isEmpty) return const SizedBox(height: 8);
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(
            spacing: 10,
            runSpacing: 4,
            children: passwordRequirements.map((req) {
              final met = req.isMet(value.text);
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    met ? Icons.check_circle : Icons.circle_outlined,
                    size: 13,
                    color: met ? Colors.green : mutedColor,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    req.label,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: met ? Colors.green : mutedColor,
                      fontWeight: met ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ],
              );
            }).toList(),
          ),
        );
      },
    );
  }
}

// ─────────────────────────────────────────────────────
// Social Logo Row
// ─────────────────────────────────────────────────────
class _SocialLogoRow extends StatelessWidget {
  final VoidCallback onGoogleTap;
  final bool isGoogleLoading;
  final VoidCallback onAppleTap;
  final bool isAppleLoading;

  const _SocialLogoRow({
    required this.onGoogleTap,
    required this.isGoogleLoading,
    required this.onAppleTap,
    required this.isAppleLoading,
  });

  @override
  Widget build(BuildContext context) {
    // Apple only offers a native Sign in with Apple flow on iOS/macOS —
    // Android/web would need a separate Service ID + redirect URI we
    // haven't configured, so the button is hidden there for now.
    final showApple = !kIsWeb && (Platform.isIOS || Platform.isMacOS);
    return Column(
      children: [
        SizedBox(
          width: double.infinity,
          child: SocialSignInButton(
            provider: SocialProvider.google,
            loading: isGoogleLoading,
            onPressed: onGoogleTap,
          ),
        ),
        if (showApple) ...[
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: SocialSignInButton(
              provider: SocialProvider.apple,
              loading: isAppleLoading,
              onPressed: onAppleTap,
            ),
          ),
        ],
      ],
    );
  }
}