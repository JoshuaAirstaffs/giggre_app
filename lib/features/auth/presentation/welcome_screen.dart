import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:giggre_app/core/providers/current_user_provider.dart';
import 'package:giggre_app/core/services/referral_link_service.dart';
import 'package:giggre_app/screens/app_contents/privacy_policy.dart';
import 'package:giggre_app/screens/app_contents/terms_and_conditions.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import '../../../core/theme/profile_tab_theme.dart';
import '../../../utils/user_utils.dart';
import '../../../main.dart';
import 'dashboard_screen.dart';
import 'phone_autofill.dart';
import 'register_screen.dart';
import 'package:giggre_app/features/tutorial_videos/tutorial_videos_row.dart';
import 'package:giggre_app/features/tutorial_videos/tutorial_videos_service.dart';
import '../../../services/sound_service.dart';
import 'package:giggre_app/core/services/public_lookup_service.dart';
import 'social_sign_in_button.dart';
import '../../../core/utils/profile_complete.dart';

// Lets _MarqueeRow pause its ticker while a screen (e.g. Terms/Privacy) covers
// this one, and resume when the user comes back.
final RouteObserver<PageRoute<void>> welcomeRouteObserver =
    RouteObserver<PageRoute<void>>();

// ── Design tokens (shared accents — identical across light/dark) ───────────
const _kGold = Color(0xFFF0A830);
const _kGoldDeep = Color(0xFFD88810);
const _kSignupGoldLight = Color(0xFFB06E00);
const _kBlueAccent = Color(0xFF2B6FB5);
const _kSubline = Color(0xFF94A0B0);
const _kMuted2 = Color(0xFFB7C0CD);

const _kRow1 = ['briefcase', 'hammer', 'box', 'chefhat'];
const _kRow2 = ['hardhat', 'laptop', 'roller', 'toolbox'];
const _kRow3 = ['wrench', 'broom', 'clipboard', 'basket'];
const _kRow1Reversed = ['chefhat', 'box', 'hammer', 'briefcase'];
const _kAllTiles = [..._kRow1, ..._kRow2, ..._kRow3];

const _kMarqueeRows = [_kRow1, _kRow2, _kRow3, _kRow1Reversed, _kRow2];
const _kRowSpeeds = [18.0, 26.0, 21.0, 23.0, 19.0];
const _kRowReverse = [true, false, true, false, true];
const _kRowOffsets = [0.0, 25.0, 50.0, 75.0, 100.0];
const _kRowPitch = 102.0;

// Widest the welcome copy/CTAs and the login/signup sheet grow. Unfolded
// foldables and tablets centre them instead of stretching edge to edge.
const double _kMaxWelcomeWidth = 420;
const double _kMaxSheetWidth = 560;

// ── Country data (same list/format as the standalone signup screen) ───────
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

enum _PanelState { welcome, login, signup }

class WelcomeScreen extends StatefulWidget {
  final String? errorMessage;
  const WelcomeScreen({super.key, this.errorMessage});

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  _PanelState _panelState = _PanelState.welcome;

  // ── Login state (unchanged from the original LoginScreen) ──────────────
  final emailController = TextEditingController();
  final passwordController = TextEditingController();

  bool isLoading = false;
  bool isGoogleLoading = false;
  bool isAppleLoading = false;
  bool _obscurePassword = true;
  late String _error;
  bool _precached = false;

  static const _blue = Color(0xFF1B6CA8);

  // ── Signup state (unchanged from the original RegisterScreen) ──────────
  final _signupNameController = TextEditingController();
  final _signupPhoneController = TextEditingController();
  final _signupEmailController = TextEditingController();
  final _signupPasswordController = TextEditingController();
  final _signupConfirmPasswordController = TextEditingController();
  final _signupReferralController = TextEditingController();
  _Country _selectedCountry = _kDefaultCountry;

  bool _signupIsLoading = false;
  bool _signupIsGoogleLoading = false;
  bool _signupIsAppleLoading = false;
  bool _signupObscurePassword = true;
  bool _signupObscureConfirmPassword = true;
  bool _agreedToTerms = false;
  bool _confirmedLegalAge = false;
  String _signupError = '';

  void _navigateByRole(String? role) {
    if (role == 'gigworker') {
      Navigator.pushReplacementNamed(context, '/gigworker');
    } else if (role == 'gighost') {
      Navigator.pushReplacementNamed(context, '/gighost');
    } else {
      Navigator.pushReplacementNamed(context, '/dashboard');
    }
  }

  Future<void> _handlePostSignIn(User user) async {
    final userRef = FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid);
    final userDoc = await userRef.get();

    if (!mounted) return;

    final data = userDoc.data();

    final bool needsProfile = !userDoc.exists || !isProfileComplete(data);

    if (needsProfile) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => CompleteProfileScreen(user: user)),
      );
      return;
    }

    if (needsNewUserId(data?['userId'] as String?)) {
      final newId = await generateUserId();
      await userRef.update({'userId': newId});
    }

    final freshDoc = await userRef.get();
    if (!mounted) return;
    _navigateByRole(freshDoc.data()?['role']);
  }

  Future<void> login() async {
    final email = emailController.text.trim();
    final password = passwordController.text.trim();

    if (email.isEmpty || password.isEmpty) {
      setState(() => _error = 'Please enter your email and password.');
      return;
    }

    setState(() {
      isLoading = true;
      _error = '';
    });

    try {
      final cred = await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: email,
        password: password,
      );

      final uid = cred.user!.uid;
      final userRef = FirebaseFirestore.instance.collection('users').doc(uid);
      final doc = await userRef.get();

      if (doc.exists && needsNewUserId(doc.data()?['userId'] as String?)) {
        final newId = await generateUserId();
        await userRef.update({'userId': newId});
      }

      if (!mounted) return;

      final docData = doc.data() ?? {};
      final provider = context.read<CurrentUserProvider>();
      provider.setCurrentUserInfo(
        cred.user?.email,
        docData['name'],
        uid,
        docData['userId'],
        docData['isVerified'],
      );
      provider.initCurrencyCode(uid, docData);
      _navigateByRole(docData['role']);
    } on FirebaseAuthException catch (e) {
      String message;
      switch (e.code) {
        case 'user-not-found':
          message = 'No account found with this email.';
          break;
        case 'wrong-password':
          message = 'Incorrect password. Please try again.';
          break;
        case 'invalid-credential':
          message = 'Invalid email or password.';
          break;
        case 'user-disabled':
          message = 'This account has been disabled. Contact support for help.';
          break;
        case 'too-many-requests':
          message = 'Too many failed attempts. Please try again later.';
          break;
        case 'network-request-failed':
          message = 'No internet connection. Check your connection and try again.';
          break;
        case 'invalid-email':
          message = 'Please enter a valid email address.';
          break;
        default:
          message = e.message ?? 'Login failed. Please try again.';
      }
      if (mounted) setState(() => _error = message);
    } catch (e) {
      if (mounted)
        setState(() => _error = 'Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => isLoading = false);
    }
  }

  Future<void> signInWithGoogle() async {
    setState(() {
      isGoogleLoading = true;
      _error = '';
    });
    try {
      UserCredential userCred;
      if (kIsWeb) {
        final provider = GoogleAuthProvider();
        userCred = await FirebaseAuth.instance.signInWithPopup(provider);
      } else {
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
        final googleAuth = await googleUser.authentication;
        final idToken = googleAuth.idToken;
        final accessToken = googleAuth.accessToken;
        if (idToken == null && accessToken == null) {
          throw Exception(
            'Failed to obtain Google credentials. Please try again.',
          );
        }
        final credential = GoogleAuthProvider.credential(
          accessToken: accessToken,
          idToken: idToken,
        );

        // Check whether this email already has an account *before* touching
        // Firebase Auth. If it doesn't, this is really a sign-up — send the
        // user straight to the name/phone/referral form (no Register screen
        // needed) without creating an Auth account until they finish it.
        // users/{uid} isn't readable before sign-in — ask the server.
        final hasAccount =
            await PublicLookupService.accountExists(googleUser.email);

        if (!hasAccount) {
          if (mounted) {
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
          }
          return;
        }

        userCred = await FirebaseAuth.instance.signInWithCredential(credential);
      }
      await _handlePostSignIn(userCred.user!);
    } on FirebaseAuthException catch (e) {
      debugPrint('[GoogleSignIn] FirebaseAuthException: ${e.code} ${e.message}');
      if (mounted)
        setState(() => _error = e.message ?? 'Google Sign-In failed.');
    } catch (e) {
      debugPrint('[GoogleSignIn] error: $e');
      if (mounted)
        setState(() => _error = 'Google Sign-In failed. Please try again.');
    } finally {
      if (mounted) setState(() => isGoogleLoading = false);
    }
  }

  Future<void> signInWithApple() async {
    setState(() {
      isAppleLoading = true;
      _error = '';
    });
    try {
      UserCredential userCred;
      if (kIsWeb) {
        final provider = OAuthProvider('apple.com')
          ..addScope('email')
          ..addScope('name');
        userCred = await FirebaseAuth.instance.signInWithPopup(provider);
      } else {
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

        // Apple only fills in email/name on the very first authorization for
        // this app — on repeat sign-ins appleCredential.email is null, so
        // fall back to decoding the identityToken's email claim (present on
        // every sign-in) to still be able to tell new vs. existing accounts
        // apart before creating a Firebase Auth user (mirrors the Google
        // flow above).
        final appleEmail =
            appleCredential.email ?? emailFromAppleIdToken(idToken);
        final displayName =
            [appleCredential.givenName, appleCredential.familyName]
                .where((s) => s != null && s.isNotEmpty)
                .join(' ');

        // users/{uid} isn't readable before sign-in — ask the server.
        final hasAccount = appleEmail == null
            ? null
            : await PublicLookupService.accountExists(appleEmail);

        if (hasAccount == false) {
          if (mounted) {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => CompleteProfileScreen.pendingAppleAccount(
                  pendingCredential: credential,
                  pendingDisplayName: displayName.isNotEmpty ? displayName : null,
                ),
              ),
            );
          }
          return;
        }

        userCred = await FirebaseAuth.instance.signInWithCredential(credential);
      }
      await _handlePostSignIn(userCred.user!);
    } on SignInWithAppleAuthorizationException catch (e) {
      if (e.code != AuthorizationErrorCode.canceled && mounted) {
        setState(() => _error = 'Apple Sign-In failed. Please try again.');
      }
    } on FirebaseAuthException catch (e) {
      if (mounted) setState(() => _error = e.message ?? 'Apple Sign-In failed.');
    } catch (e) {
      if (mounted)
        setState(() => _error = 'Apple Sign-In failed. Please try again.');
    } finally {
      if (mounted) setState(() => isAppleLoading = false);
    }
  }

  Future<void> _sendPasswordReset() async {
    final email = emailController.text.trim();
    if (email.isEmpty) {
      setState(() => _error = 'Please enter your email address first.');
      return;
    }
    try {
      await FirebaseAuth.instance.sendPasswordResetEmail(email: email);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Row(
              children: [
                Icon(Icons.check_circle_outline, color: Colors.white),
                SizedBox(width: 10),
                Expanded(
                  child: Text('Password reset email sent! Check your inbox.'),
                ),
              ],
            ),
            backgroundColor: _blue,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } on FirebaseAuthException catch (e) {
      if (mounted)
        setState(() => _error = e.message ?? 'Failed to send reset email.');
    }
  }

  // ── Signup handlers (moved verbatim from RegisterScreen) ───────────────
  Future<void> _signupSignInWithGoogle() async {
    setState(() {
      _signupIsGoogleLoading = true;
      _signupError = '';
    });
    try {
      final googleSignIn = buildGoogleSignIn();
      // Force the account picker to reappear every attempt — signIn() alone
      // silently re-returns whatever account was picked last time (e.g. an
      // unregistered account chosen by mistake), even across app restarts.
      await googleSignIn.signOut();
      final googleUser = await googleSignIn.signIn();
      if (googleUser == null) {
        setState(() => _signupIsGoogleLoading = false);
        return;
      }
      final googleAuth = await googleUser.authentication;
      final idToken = googleAuth.idToken;
      final accessToken = googleAuth.accessToken;
      if (idToken == null && accessToken == null) {
        throw Exception(
          'Failed to obtain Google credentials. Please try again.',
        );
      }
      final credential = GoogleAuthProvider.credential(
        accessToken: accessToken,
        idToken: idToken,
      );
      // Don't create the Firebase Auth account yet — wait until the user
      // finishes entering their name/phone and taps Create account, so we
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
      debugPrint('[GoogleSignIn] signup error: $e');
      if (mounted) {
        setState(
          () => _signupError = 'Google Sign-In failed. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _signupIsGoogleLoading = false);
    }
  }

  Future<void> _signupSignInWithApple() async {
    setState(() {
      _signupIsAppleLoading = true;
      _signupError = '';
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
      final displayName =
          [appleCredential.givenName, appleCredential.familyName]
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
        setState(
          () => _signupError = 'Apple Sign-In failed. Please try again.',
        );
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => _signupError = 'Apple Sign-In failed. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _signupIsAppleLoading = false);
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


  Future<void> _register() async {
    final email = _signupEmailController.text.trim();
    final password = _signupPasswordController.text.trim();
    final confirmPassword = _signupConfirmPasswordController.text.trim();
    final name = _signupNameController.text.trim();
    final phone = normalizePhoneDigits(_signupPhoneController.text);
    final referralCode = _signupReferralController.text.trim().toUpperCase();

    // Phone is optional; everything else is required.
    if (email.isEmpty ||
        password.isEmpty ||
        confirmPassword.isEmpty ||
        name.isEmpty) {
      setState(() => _signupError = 'Please fill in all required fields');
      return;
    }

    if (name.length < 2) {
      setState(() => _signupError = 'Name must be at least 2 characters.');
      return;
    }

    if (!_confirmedLegalAge) {
      setState(
        () => _signupError =
            'Please confirm that you are of legal age to continue.',
      );
      return;
    }

    if (!_agreedToTerms) {
      setState(
        () => _signupError =
            'Please agree to the Terms of Service and Privacy Policy to continue.',
      );
      return;
    }
    if (!isPasswordStrong(password)) {
      setState(
        () => _signupError =
            'Password must be at least 8 characters and include an uppercase '
            'letter, a lowercase letter, a number, and a special character.',
      );
      return;
    }
    if (password != confirmPassword) {
      setState(() => _signupError = 'Passwords do not match');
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
        () => _signupError =
            "That doesn't look like a valid ${_selectedCountry.name} "
            '(${_selectedCountry.dialCode}) phone number. Check the number '
            'or change the country code.',
      );
      return;
    }

    Map<String, dynamic>? referralData;
    if (referralCode.isNotEmpty) {
      if (referralCode.length != 8) {
        setState(
          () => _signupError =
              'Referral code must be 8 characters (e.g. GX82KL19)',
        );
        return;
      }
      referralData = await _validateReferralCode(referralCode);
      if (referralData == null) {
        setState(
          () => _signupError =
              'Invalid referral code. Please check and try again.',
        );
        return;
      }
    }

    UserCredential? cred;
    try {
      setState(() {
        _signupIsLoading = true;
        _signupError = '';
      });

      isCompletingRegistration.value = true;
      cred = await FirebaseAuth.instance.createUserWithEmailAndPassword(
        email: email,
        password: password,
      );
      final userId = await generateUserId();
      final newUid = cred.user!.uid;

      final String? referrerId = referralData != null
          ? referralData['userId'] as String
          : null;
      final String? referrerName = referralData != null
          ? referralData['name'] as String?
          : null;

      final batch = FirebaseFirestore.instance.batch();
      final newUserRef = FirebaseFirestore.instance
          .collection('users')
          .doc(newUid);

      batch.set(newUserRef, {
        'userId': userId,
        'email': email,
        'name': name,
        'legalAgeConfirmed': true,
        'legalAgeConfirmedAt': Timestamp.now(),
        'phone': fullPhone,
        'balance': 0,
        'createdAt': Timestamp.now(),
        'termsAccepted': true,
        'termsAcceptedAt': Timestamp.now(),
        'skills': [],
        'openGigsUnlocked': false,
        'signInMethod': 'email',
        'slot': 'AVAILABLE',
        // New workers start online (visible to hosts). Quick Gigs and Auto
        // Accept stay off until the worker turns them on.
        'availableForGigs': true,
        'acceptanceRate': 1.0,
        'isVerified': 'unverified',
        'referredBy': referrerId,
        'referrals': {
          'referral_code': await _generateReferralCode(),
          'referral_level': 0,
          'referrals_count': 0,
          'verified_referrals': 0,
          'not_verified_referrals': 0,
          'pending_referrals': 0,
          'cancelled_referrals': 0,
          'rejected_referrals': 0,
          'referredByUID': referrerId,
          'referredByName': referrerName,
        },
      });

      if (referrerId != null) {
        final referralListRef = FirebaseFirestore.instance
            .collection('users')
            .doc(referrerId)
            .collection('referrals_list')
            .doc(newUid);
        batch.set(referralListRef, {
          'name': name,
          'email': email,
          'joined_at': Timestamp.now(),
          'referral_code_used': referralCode,
          'isVerified': 'unverified',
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
                content: const Row(
                  children: [
                    Icon(Icons.check_circle_outline, color: Colors.white),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Welcome to Giggre! Your account is ready.',
                      ),
                    ),
                  ],
                ),
                backgroundColor: const Color(0xFF1B6CA8),
                behavior: SnackBarBehavior.floating,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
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
      if (mounted) setState(() => _signupError = message);
    } catch (e) {
      // Auth succeeded but Firestore failed — delete the auth account so the
      // email is not permanently locked out.
      await cred?.user?.delete();
      if (mounted) {
        setState(
          () => _signupError = 'Something went wrong. Please try again.',
        );
      }
    } finally {
      isCompletingRegistration.value = false;
      if (mounted) setState(() => _signupIsLoading = false);
    }
  }

  void _goToLogin() => setState(() => _panelState = _PanelState.login);
  void _goToSignup() {
    setState(() => _panelState = _PanelState.signup);
    ReferralLinkService.instance.checkClipboardOnce();
  }

  void _goToWelcome() => setState(() => _panelState = _PanelState.welcome);

  late final VoidCallback _unbindReferralLink;

  @override
  void initState() {
    super.initState();
    _error = widget.errorMessage ?? '';
    _unbindReferralLink =
        ReferralLinkService.instance.bindField(_signupReferralController);
    if (!kIsWeb) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await Permission.notification.request();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_precached) return;
    _precached = true;
    for (final name in _kAllTiles) {
      precacheImage(AssetImage('assets/welcome/tile_$name.webp'), context);
    }
  }

  @override
  void dispose() {
    emailController.dispose();
    passwordController.dispose();
    _signupNameController.dispose();
    _signupPhoneController.dispose();
    _signupEmailController.dispose();
    _signupPasswordController.dispose();
    _signupConfirmPasswordController.dispose();
    _unbindReferralLink();
    _signupReferralController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<ProfileTabTokens>()!;
    final isWelcome = _panelState == _PanelState.welcome;
    final isPanelOpen = !isWelcome;
    final media = MediaQuery.of(context);
    final bottomSafe = media.padding.bottom;
    final keyboardInset = media.viewInsets.bottom;
    final desiredPanelHeight =
        (_panelState == _PanelState.signup ? 766.0 : 560.0) + bottomSafe;
    final maxPanelHeight =
        media.size.height - media.padding.top - keyboardInset - 16;
    final panelHeight = min(desiredPanelHeight, maxPanelHeight);

    return PopScope(
      canPop: isWelcome,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && isPanelOpen) _goToWelcome();
      },
      child: Scaffold(
        backgroundColor: tokens.screenBg,
        resizeToAvoidBottomInset: false,
        body: Stack(
          children: [
            const Positioned.fill(child: _Marquee()),

            // Welcome copy + CTAs — fades out as the panel rises.
            IgnorePointer(
              ignoring: isPanelOpen,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 150),
                opacity: isPanelOpen ? 0 : 1,
                child: _WelcomeContent(
                  tokens: tokens,
                  onCreateAccount: () {
                    SoundService.tap();
                    _goToSignup();
                  },
                  onLogIn: () {
                    SoundService.tap();
                    _goToLogin();
                  },
                ),
              ),
            ),

            // Login/signup panel — slides up over the marquee (which never
            // rebuilds) and animates height when swapping between the two.
            Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: EdgeInsets.only(bottom: keyboardInset),
                child: AnimatedSlide(
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOutCubic,
                  offset: isWelcome ? const Offset(0, 1) : Offset.zero,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeOutCubic,
                    width: min(media.size.width, _kMaxSheetWidth),
                    height: panelHeight,
                    decoration: BoxDecoration(
                      color: tokens.cardSurface,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(28),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: const Color.fromRGBO(11, 22, 38, 0.12),
                          offset: const Offset(0, -14),
                          blurRadius: 36,
                        ),
                      ],
                    ),
                    child: Column(
                      children: [
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onVerticalDragEnd: (details) {
                            final velocity = details.primaryVelocity ?? 0;
                            if (velocity > 250) _goToWelcome();
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            alignment: Alignment.center,
                            child: Container(
                              width: 36,
                              height: 4,
                              decoration: BoxDecoration(
                                color: tokens.cardBorder,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 180),
                            child: _panelState == _PanelState.signup
                                ? _SignupPanel(
                                    key: const ValueKey('signup'),
                                    tokens: tokens,
                                    nameController: _signupNameController,
                                    phoneController: _signupPhoneController,
                                    emailController: _signupEmailController,
                                    passwordController: _signupPasswordController,
                                    confirmPasswordController:
                                        _signupConfirmPasswordController,
                                    referralController: _signupReferralController,
                                    selectedCountry: _selectedCountry,
                                    onCountryChanged: (c) =>
                                        setState(() => _selectedCountry = c),
                                    obscurePassword: _signupObscurePassword,
                                    onToggleObscure: () => setState(
                                      () => _signupObscurePassword =
                                          !_signupObscurePassword,
                                    ),
                                    obscureConfirmPassword:
                                        _signupObscureConfirmPassword,
                                    onToggleObscureConfirm: () => setState(
                                      () => _signupObscureConfirmPassword =
                                          !_signupObscureConfirmPassword,
                                    ),
                                    agreedToTerms: _agreedToTerms,
                                    onAgreedToTermsChanged: (v) =>
                                        setState(() => _agreedToTerms = v),
                                    confirmedLegalAge: _confirmedLegalAge,
                                    onConfirmedLegalAgeChanged: (v) =>
                                        setState(() => _confirmedLegalAge = v),
                                    error: _signupError,
                                    isLoading: _signupIsLoading,
                                    isGoogleLoading: _signupIsGoogleLoading,
                                    isAppleLoading: _signupIsAppleLoading,
                                    onCreateAccount: () {
                                      SoundService.tap();
                                      _register();
                                    },
                                    onGoogleTap: _signupSignInWithGoogle,
                                    onAppleTap: _signupSignInWithApple,
                                    onLogin: () {
                                      SoundService.tap();
                                      _goToLogin();
                                    },
                                  )
                                : _LoginPanel(
                                    key: const ValueKey('login'),
                                    tokens: tokens,
                                    emailController: emailController,
                                    passwordController: passwordController,
                                    obscurePassword: _obscurePassword,
                                    onToggleObscure: () => setState(
                                      () => _obscurePassword = !_obscurePassword,
                                    ),
                                    error: _error,
                                    isLoading: isLoading,
                                    isGoogleLoading: isGoogleLoading,
                                    isAppleLoading: isAppleLoading,
                                    onLogin: () {
                                      SoundService.tap();
                                      login();
                                    },
                                    onForgotPassword: () {
                                      SoundService.tap();
                                      _sendPasswordReset();
                                    },
                                    onGoogleTap: signInWithGoogle,
                                    onAppleTap: signInWithApple,
                                    onSignUp: () {
                                      SoundService.tap();
                                      _goToSignup();
                                    },
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // Back chip — only tappable/visible while the panel is open.
            Positioned(
              top: MediaQuery.of(context).padding.top + 12,
              left: 16,
              child: IgnorePointer(
                ignoring: !isPanelOpen,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 200),
                  opacity: isPanelOpen ? 1 : 0,
                  child: _BackChip(tokens: tokens, onTap: _goToWelcome),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Welcome state — copy + CTAs over a scrim that fades the lower marquee rows.
// ─────────────────────────────────────────────────────────────────────────────
class _WelcomeContent extends StatelessWidget {
  final ProfileTabTokens tokens;
  final VoidCallback onCreateAccount;
  final VoidCallback onLogIn;
  const _WelcomeContent({
    required this.tokens,
    required this.onCreateAccount,
    required this.onLogIn,
  });

  @override
  Widget build(BuildContext context) {
    final bottomSafe = MediaQuery.of(context).padding.bottom;

    // Anchored to the bottom; on a screen too short for the whole block
    // (unfolded foldables in landscape, small phones with large text) it
    // scrolls instead of overflowing. The fade lives on the block itself so
    // the marquee never shows through the copy, whatever its height.
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              IgnorePointer(
                child: Container(
                  height: 96,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        tokens.screenBg.withValues(alpha: 0),
                        tokens.screenBg,
                      ],
                    ),
                  ),
                ),
              ),
              ColoredBox(
                color: tokens.screenBg,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: _kMaxWelcomeWidth),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(28, 0, 28, 32 + bottomSafe),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Image.asset('assets/images/logo.png', height: 48),
                          const SizedBox(height: 22),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: Column(
                              children: [
                                // Hosts' needs, then workers' wants; line 2
                                // changes 1.2 s after line 1.
                                _SloganLine(
                                  leads: const [
                                    'Need Help?',
                                    'Need a Plumber?',
                                    'Need a Cleaner?',
                                    'Need a Hand?',
                                  ],
                                  alignment: Alignment.centerLeft,
                                  tokens: tokens,
                                ),
                                _SloganLine(
                                  leads: const [
                                    'Want Cash?',
                                    'Want Extra Cash?',
                                    'Free Today?',
                                    'Want Quick Gigs?',
                                  ],
                                  alignment: Alignment.centerRight,
                                  tokens: tokens,
                                  startDelay: const Duration(milliseconds: 1200),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Find work or get trusted help near you. Fast, fair, and local.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12, color: tokens.textMuted),
                          ),
                          // Admin's tutorial videos (Content Management →
                          // Tutorial Videos → Welcome); hidden when none.
                          TutorialVideosRow(
                            placement: TutorialPlacement.welcome,
                            padding: const EdgeInsets.only(top: 20),
                            textColor: tokens.textPrimary,
                            mutedColor: tokens.textMuted,
                            cardColor: tokens.cardSurface,
                            borderColor: tokens.cardBorder,
                          ),
                          const SizedBox(height: 26),
                          SizedBox(
                            width: double.infinity,
                            height: 52,
                            child: ElevatedButton(
                              onPressed: onCreateAccount,
                              style:
                                  ElevatedButton.styleFrom(
                                    elevation: 0,
                                    padding: EdgeInsets.zero,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(26),
                                    ),
                                  ).copyWith(
                                    backgroundColor: WidgetStateProperty.all(
                                      Colors.transparent,
                                    ),
                                    shadowColor: WidgetStateProperty.all(
                                      Colors.transparent,
                                    ),
                                  ),
                              child: Ink(
                                decoration: BoxDecoration(
                                  gradient: const LinearGradient(
                                    colors: [_kGold, _kGoldDeep],
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                  ),
                                  borderRadius: BorderRadius.circular(26),
                                ),
                                child: const Center(
                                  child: Text(
                                    'Create account',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            height: 52,
                            child: OutlinedButton(
                              onPressed: onLogIn,
                              style: OutlinedButton.styleFrom(
                                backgroundColor: tokens.cardSurface,
                                side: BorderSide(color: tokens.cardBorder, width: 1.5),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(26),
                                ),
                              ),
                              child: Text(
                                'Log In',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One slogan line whose question rotates ("Need Help?" → "Need a Plumber?"
/// …) while the orange "Giggre it!" stays put. Each question holds for
/// [_hold], then slides up and the next slides in. [startDelay] staggers the
/// second line so the two never change at the same moment. With Reduce
/// Motion on, it just shows the first question.
class _SloganLine extends StatefulWidget {
  final List<String> leads;
  final Alignment alignment;
  final ProfileTabTokens tokens;
  final Duration startDelay;
  const _SloganLine({
    required this.leads,
    required this.alignment,
    required this.tokens,
    this.startDelay = Duration.zero,
  });

  @override
  State<_SloganLine> createState() => _SloganLineState();
}

class _SloganLineState extends State<_SloganLine> {
  static const _hold = Duration(milliseconds: 2400);
  int _index = 0;
  Timer? _start;
  Timer? _ticker;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduceMotion || widget.leads.length < 2) {
      _stop();
      _index = 0;
      return;
    }
    if (_start != null || _ticker != null) return;
    _start = Timer(_hold + widget.startDelay, () {
      _start = null;
      if (!mounted) return;
      _advance();
      _ticker = Timer.periodic(_hold, (_) => _advance());
    });
  }

  void _advance() {
    if (!mounted) return;
    setState(() => _index = (_index + 1) % widget.leads.length);
  }

  void _stop() {
    _start?.cancel();
    _ticker?.cancel();
    _start = null;
    _ticker = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A small fixed stagger around the center (not edge-pinned), so the two
    // lines stay close together on wide screens like foldables.
    const stagger = 36.0;
    final toLeft = widget.alignment == Alignment.centerLeft;
    final leadStyle = TextStyle(
      fontSize: 20,
      height: 1.25,
      fontWeight: FontWeight.w500,
      color: widget.tokens.textPrimary,
    );
    final rotator = ClipRect(
      child: Stack(
        alignment: Alignment.centerRight,
        children: [
          // Invisible copies size the slot to the longest question, so
          // "Giggre it!" never shifts as the words change.
          for (final lead in widget.leads)
            ExcludeSemantics(
              child: Opacity(opacity: 0, child: Text(lead, style: leadStyle)),
            ),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 380),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.centerRight,
              children: [...previous, ?current],
            ),
            transitionBuilder: (child, animation) {
              final incoming = child.key == ValueKey(_index);
              final slide = Tween<Offset>(
                begin: incoming ? const Offset(0, 1) : const Offset(0, -1),
                end: Offset.zero,
              ).animate(animation);
              return FadeTransition(
                opacity: animation,
                child: SlideTransition(position: slide, child: child),
              );
            },
            child: Text(
              widget.leads[_index],
              key: ValueKey(_index),
              style: leadStyle,
            ),
          ),
        ],
      ),
    );
    return Padding(
      padding: EdgeInsets.only(
        left: toLeft ? 0 : stagger,
        right: toLeft ? stagger : 0,
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            rotator,
            const Text(
              ' Giggre it!',
              style: TextStyle(
                fontSize: 20,
                height: 1.25,
                fontWeight: FontWeight.w900,
                color: _kGold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BackChip extends StatelessWidget {
  final ProfileTabTokens tokens;
  final VoidCallback onTap;
  const _BackChip({required this.tokens, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: tokens.cardSurface.withValues(alpha: 0.92),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: tokens.cardBorder, width: 1),
      ),
      elevation: 2,
      shadowColor: const Color.fromRGBO(11, 22, 38, 0.12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: SizedBox(
          width: 38,
          height: 38,
          child: Icon(Icons.arrow_back, size: 18, color: tokens.textPrimary),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Marquee background — five auto-scrolling rows, mounted once for the life
//  of the screen so it never restarts when the panel state changes.
// ─────────────────────────────────────────────────────────────────────────────
class _Marquee extends StatelessWidget {
  const _Marquee();

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final topPad = media.padding.top;
    // Tall phones (Flip-style) would otherwise show a bare band between the
    // last row and the welcome copy; rows beyond the first five reuse them.
    final rowCount = max(
      _kMarqueeRows.length,
      ((media.size.height - topPad - 20) / _kRowPitch).ceil(),
    );
    return Stack(
      children: List.generate(rowCount, (n) {
        final i = n % _kMarqueeRows.length;
        return Positioned(
          top: topPad + 20 + n * _kRowPitch,
          left: 0,
          right: 0,
          height: 116,
          child: _MarqueeRow(
            tileNames: _kMarqueeRows[i],
            speed: _kRowSpeeds[i],
            reverse: _kRowReverse[i],
            initialOffset: _kRowOffsets[i],
          ),
        );
      }),
    );
  }
}

class _MarqueeRow extends StatefulWidget {
  final List<String> tileNames;
  final double speed; // px/sec
  final bool reverse;
  final double initialOffset;

  const _MarqueeRow({
    required this.tileNames,
    required this.speed,
    required this.reverse,
    required this.initialOffset,
  });

  @override
  State<_MarqueeRow> createState() => _MarqueeRowState();
}

class _MarqueeRowState extends State<_MarqueeRow>
    with SingleTickerProviderStateMixin, RouteAware {
  late final ScrollController _scrollCtrl;
  late final AnimationController _ticker;
  PageRoute<void>? _subscribedRoute;

  @override
  void initState() {
    super.initState();
    _scrollCtrl = ScrollController(initialScrollOffset: widget.initialOffset);
    _ticker =
        AnimationController(vsync: this, duration: const Duration(seconds: 1))
          ..addListener(_onTick)
          ..repeat();
  }

  void _onTick() {
    if (!_scrollCtrl.hasClients) return;
    _scrollCtrl.jumpTo(_scrollCtrl.offset + widget.speed / 60);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute<void> && route != _subscribedRoute) {
      if (_subscribedRoute != null) welcomeRouteObserver.unsubscribe(this);
      _subscribedRoute = route;
      welcomeRouteObserver.subscribe(this, route);
    }
  }

  @override
  void didPushNext() => _ticker.stop();

  @override
  void didPopNext() {
    if (!_ticker.isAnimating) _ticker.repeat();
  }

  @override
  void dispose() {
    welcomeRouteObserver.unsubscribe(this);
    _ticker.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ListView.builder(
        controller: _scrollCtrl,
        scrollDirection: Axis.horizontal,
        reverse: widget.reverse,
        physics: const NeverScrollableScrollPhysics(),
        clipBehavior: Clip.none,
        itemCount: 1000,
        itemBuilder: (_, i) => Padding(
          padding: const EdgeInsets.only(right: 14),
          child: Center(
            child: _MarqueeTile(
              name: widget.tileNames[i % widget.tileNames.length],
            ),
          ),
        ),
      ),
    );
  }
}

class _MarqueeTile extends StatelessWidget {
  final String name;
  const _MarqueeTile({required this.name});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 88,
      height: 88,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(
            color: Color.fromRGBO(0, 0, 0, 0.08),
            blurRadius: 18,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Image.asset('assets/welcome/tile_$name.webp', width: 88),
    );
  }
}

Widget _sectionLabel(String label) {
  return Text(
    label.toUpperCase(),
    style: const TextStyle(
      fontSize: 10,
      fontWeight: FontWeight.w700,
      letterSpacing: 1.2,
      color: _kSubline,
    ),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
//  Login panel content — same controllers/validators as before.
// ─────────────────────────────────────────────────────────────────────────────
class _LoginPanel extends StatelessWidget {
  final ProfileTabTokens tokens;
  final TextEditingController emailController;
  final TextEditingController passwordController;
  final bool obscurePassword;
  final VoidCallback onToggleObscure;
  final String error;
  final bool isLoading;
  final bool isGoogleLoading;
  final bool isAppleLoading;
  final VoidCallback onLogin;
  final VoidCallback onForgotPassword;
  final VoidCallback onGoogleTap;
  final VoidCallback onAppleTap;
  final VoidCallback onSignUp;

  const _LoginPanel({
    super.key,
    required this.tokens,
    required this.emailController,
    required this.passwordController,
    required this.obscurePassword,
    required this.onToggleObscure,
    required this.error,
    required this.isLoading,
    required this.isGoogleLoading,
    required this.isAppleLoading,
    required this.onLogin,
    required this.onForgotPassword,
    required this.onGoogleTap,
    required this.onAppleTap,
    required this.onSignUp,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final signupGold = isDark ? _kGold : _kSignupGoldLight;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(child: Image.asset('assets/images/logo.png', height: 32)),
          const SizedBox(height: 14),
          Text(
            'Welcome back!',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w800,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Log in to find your next gig or manage your posts.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
          ),
          const SizedBox(height: 22),

          // ─── SOCIAL LOGO ROW ───
          _SocialLogoRow(
            tokens: tokens,
            onGoogleTap: onGoogleTap,
            isGoogleLoading: isGoogleLoading,
            onAppleTap: onAppleTap,
            isAppleLoading: isAppleLoading,
          ),
          const SizedBox(height: 16),

          // ─── DIVIDER ───
          Row(
            children: [
              Expanded(child: Divider(color: tokens.divider)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  'or continue with',
                  style: TextStyle(color: tokens.textMuted, fontSize: 12),
                ),
              ),
              Expanded(child: Divider(color: tokens.divider)),
            ],
          ),
          const SizedBox(height: 22),

          // ─── EMAIL ───
          _AuthField(
            tokens: tokens,
            controller: emailController,
            hintText: 'Email Address',
            icon: Icons.email_outlined,
            keyboardType: TextInputType.emailAddress,
          ),
          const SizedBox(height: 12),

          // ─── PASSWORD ───
          _AuthField(
            tokens: tokens,
            controller: passwordController,
            hintText: 'Password',
            icon: Icons.lock_outline,
            obscureText: obscurePassword,
            suffixIcon: IconButton(
              icon: Icon(
                obscurePassword ? Icons.visibility_off : Icons.visibility,
                color: tokens.textMuted,
                size: 20,
              ),
              onPressed: onToggleObscure,
            ),
          ),
          const SizedBox(height: 14),

          // ─── ERROR ───
          if (error.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.red[50],
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.red[200]!),
              ),
              child: Row(
                children: [
                  const Icon(Icons.error_outline, color: Colors.red, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      error,
                      style: const TextStyle(color: Colors.red, fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],

          // ─── LOGIN BUTTON ───
          SizedBox(
            height: 52,
            child: ElevatedButton(
              onPressed: isLoading ? null : onLogin,
              style:
                  ElevatedButton.styleFrom(
                    backgroundColor: _kGold,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(15),
                    ),
                  ).copyWith(
                    backgroundColor: WidgetStateProperty.all(
                      Colors.transparent,
                    ),
                    shadowColor: WidgetStateProperty.all(Colors.transparent),
                  ),
              child: Ink(
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [_kGold, _kGoldDeep],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Container(
                  alignment: Alignment.center,
                  child: isLoading
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.4,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'Log In',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),

          // ─── FORGOT PASSWORD ───
          Center(
            child: TextButton(
              onPressed: onForgotPassword,
              child: const Text(
                'Forgot password?',
                style: TextStyle(
                  color: _kBlueAccent,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),

          // ─── SIGN UP ───
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                "Don't have an account? ",
                style: TextStyle(color: tokens.textMuted, fontSize: 12.5),
              ),
              GestureDetector(
                onTap: onSignUp,
                child: Text(
                  'Sign up',
                  style: TextStyle(
                    color: signupGold,
                    fontWeight: FontWeight.w700,
                    fontSize: 12.5,
                  ),
                ),
              ),
            ],
          ),
          TutorialVideosRow(
            placement: TutorialPlacement.login,
            title: 'Need help logging in?',
            padding: const EdgeInsets.only(top: 18),
            textColor: tokens.textPrimary,
            mutedColor: tokens.textMuted,
            cardColor: tokens.cardSurface,
            borderColor: tokens.cardBorder,
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Signup panel content — same controllers/validators as the old RegisterScreen.
// ─────────────────────────────────────────────────────────────────────────────
class _SignupPanel extends StatelessWidget {
  final ProfileTabTokens tokens;
  final TextEditingController nameController;
  final TextEditingController phoneController;
  final TextEditingController emailController;
  final TextEditingController passwordController;
  final TextEditingController confirmPasswordController;
  final TextEditingController referralController;
  final _Country selectedCountry;
  final ValueChanged<_Country> onCountryChanged;
  final bool obscurePassword;
  final VoidCallback onToggleObscure;
  final bool obscureConfirmPassword;
  final VoidCallback onToggleObscureConfirm;
  final bool agreedToTerms;
  final ValueChanged<bool> onAgreedToTermsChanged;
  final bool confirmedLegalAge;
  final ValueChanged<bool> onConfirmedLegalAgeChanged;
  final String error;
  final bool isLoading;
  final bool isGoogleLoading;
  final bool isAppleLoading;
  final VoidCallback onCreateAccount;
  final VoidCallback onGoogleTap;
  final VoidCallback onAppleTap;
  final VoidCallback onLogin;

  const _SignupPanel({
    super.key,
    required this.tokens,
    required this.nameController,
    required this.phoneController,
    required this.emailController,
    required this.passwordController,
    required this.confirmPasswordController,
    required this.referralController,
    required this.selectedCountry,
    required this.onCountryChanged,
    required this.obscurePassword,
    required this.onToggleObscure,
    required this.obscureConfirmPassword,
    required this.onToggleObscureConfirm,
    required this.agreedToTerms,
    required this.onAgreedToTermsChanged,
    required this.confirmedLegalAge,
    required this.onConfirmedLegalAgeChanged,
    required this.error,
    required this.isLoading,
    required this.isGoogleLoading,
    required this.isAppleLoading,
    required this.onCreateAccount,
    required this.onGoogleTap,
    required this.onAppleTap,
    required this.onLogin,
  });

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Create account',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w800,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Join Giggre and start earning today!',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
          ),
          const SizedBox(height: 20),

          // ─── SOCIAL LOGO ROW ───
          _SocialLogoRow(
            tokens: tokens,
            onGoogleTap: onGoogleTap,
            isGoogleLoading: isGoogleLoading,
            onAppleTap: onAppleTap,
            isAppleLoading: isAppleLoading,
          ),
          const SizedBox(height: 16),

          // ─── DIVIDER ───
          Row(
            children: [
              Expanded(child: Divider(color: tokens.divider)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  'or sign up with',
                  style: TextStyle(color: tokens.textMuted, fontSize: 12),
                ),
              ),
              Expanded(child: Divider(color: tokens.divider)),
            ],
          ),
          const SizedBox(height: 20),

          _sectionLabel('Personal Info'),
          const SizedBox(height: 10),
          _AuthField(
            tokens: tokens,
            controller: nameController,
            hintText: 'Name',
            icon: Icons.person_outline,
          ),
          const SizedBox(height: 12),
          _SignupPhoneRow(
            tokens: tokens,
            controller: phoneController,
            selectedCountry: selectedCountry,
            onCountryChanged: onCountryChanged,
          ),
          const SizedBox(height: 20),

          _sectionLabel('Account Details'),
          const SizedBox(height: 10),
          _AuthField(
            tokens: tokens,
            controller: emailController,
            hintText: 'Email Address',
            icon: Icons.email_outlined,
            keyboardType: TextInputType.emailAddress,
          ),
          const SizedBox(height: 12),
          _AuthField(
            tokens: tokens,
            controller: passwordController,
            hintText: 'Password',
            icon: Icons.lock_outline,
            obscureText: obscurePassword,
            suffixIcon: IconButton(
              icon: Icon(
                obscurePassword ? Icons.visibility_off : Icons.visibility,
                color: tokens.textMuted,
                size: 20,
              ),
              onPressed: onToggleObscure,
            ),
          ),
          _PasswordRequirementsChecklist(
            tokens: tokens,
            passwordController: passwordController,
          ),
          const SizedBox(height: 12),
          _AuthField(
            tokens: tokens,
            controller: confirmPasswordController,
            hintText: 'Confirm Password',
            icon: Icons.lock_outline,
            obscureText: obscureConfirmPassword,
            suffixIcon: IconButton(
              icon: Icon(
                obscureConfirmPassword
                    ? Icons.visibility_off
                    : Icons.visibility,
                color: tokens.textMuted,
                size: 20,
              ),
              onPressed: onToggleObscureConfirm,
            ),
          ),
          const SizedBox(height: 20),

          Row(
            children: [
              _sectionLabel('Referral Code'),
              const Spacer(),
              const Text(
                'Optional',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: _kMuted2,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _ReferralField(tokens: tokens, controller: referralController),
          const SizedBox(height: 14),

          // ─── ERROR ───
          if (error.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.red[50],
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.red[200]!),
              ),
              child: Row(
                children: [
                  const Icon(Icons.error_outline, color: Colors.red, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      error,
                      style: const TextStyle(color: Colors.red, fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],

          // ─── LEGAL AGE ───
          _LegalAgeLine(
            confirmed: confirmedLegalAge,
            onChanged: onConfirmedLegalAgeChanged,
          ),

          // ─── TERMS & CONDITIONS ───
          _ConsentLine(
            agreed: agreedToTerms,
            onChanged: onAgreedToTermsChanged,
          ),
          const SizedBox(height: 14),

          // ─── CREATE ACCOUNT BUTTON ───
          SizedBox(
            height: 52,
            child: ElevatedButton(
              onPressed: isLoading ? null : onCreateAccount,
              style:
                  ElevatedButton.styleFrom(
                    elevation: 0,
                    padding: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(15),
                    ),
                  ).copyWith(
                    backgroundColor: WidgetStateProperty.all(
                      Colors.transparent,
                    ),
                    shadowColor: WidgetStateProperty.all(Colors.transparent),
                  ),
              child: Ink(
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [_kGold, _kGoldDeep],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Container(
                  alignment: Alignment.center,
                  child: isLoading
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.4,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'Create account',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),

          // ─── LOG IN ───
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                'Already have an account? ',
                style: TextStyle(color: tokens.textMuted, fontSize: 12.5),
              ),
              GestureDetector(
                onTap: onLogin,
                child: const Text(
                  'Log In',
                  style: TextStyle(
                    color: _kBlueAccent,
                    fontWeight: FontWeight.w700,
                    fontSize: 12.5,
                  ),
                ),
              ),
            ],
          ),
          TutorialVideosRow(
            placement: TutorialPlacement.signup,
            title: 'How to register',
            padding: const EdgeInsets.only(top: 18),
            textColor: tokens.textPrimary,
            mutedColor: tokens.textMuted,
            cardColor: tokens.cardSurface,
            borderColor: tokens.cardBorder,
          ),
        ],
      ),
    );
  }
}

// Live password-strength feedback, shown only under the Password field —
// rebuilds off the controller directly so it updates per keystroke without
// needing a parent setState.
class _PasswordRequirementsChecklist extends StatelessWidget {
  final ProfileTabTokens tokens;
  final TextEditingController passwordController;

  const _PasswordRequirementsChecklist({
    required this.tokens,
    required this.passwordController,
  });

  @override
  Widget build(BuildContext context) {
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
                    color: met ? Colors.green : tokens.textMuted,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    req.label,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: met ? Colors.green : tokens.textMuted,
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

class _ReferralField extends StatelessWidget {
  final ProfileTabTokens tokens;
  final TextEditingController controller;
  const _ReferralField({required this.tokens, required this.controller});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 48,
      child: TextField(
        controller: controller,
        textCapitalization: TextCapitalization.characters,
        style: TextStyle(fontSize: 14, color: tokens.textPrimary),
        decoration: InputDecoration(
          isDense: true,
          hintText: 'e.g. GX82KL19',
          hintStyle: TextStyle(color: tokens.textMuted, fontSize: 14),
          prefixIcon: Icon(
            Icons.card_giftcard_outlined,
            color: tokens.textMuted,
            size: 19,
          ),
          filled: true,
          fillColor: tokens.insetBg,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 14,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: tokens.cardBorder, width: 1),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: tokens.cardBorder, width: 1),
          ),
          focusedBorder: const OutlineInputBorder(
            borderRadius: BorderRadius.all(Radius.circular(14)),
            borderSide: BorderSide(color: _kBlueAccent, width: 1.4),
          ),
        ),
      ),
    );
  }
}

class _LegalAgeLine extends StatelessWidget {
  final bool confirmed;
  final ValueChanged<bool> onChanged;

  const _LegalAgeLine({required this.confirmed, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // Same default padded tap target as _ConsentLine's checkbox.
        Checkbox(
          value: confirmed,
          onChanged: (v) => onChanged(v ?? false),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onChanged(!confirmed),
            child: const Text(
              'I confirm that I am of legal age and legally allowed to work and accept gigs.',
              style: TextStyle(fontSize: 9.5, color: _kMuted2),
            ),
          ),
        ),
      ],
    );
  }
}

class _ConsentLine extends StatefulWidget {
  final bool agreed;
  final ValueChanged<bool> onChanged;

  const _ConsentLine({required this.agreed, required this.onChanged});

  @override
  State<_ConsentLine> createState() => _ConsentLineState();
}

class _ConsentLineState extends State<_ConsentLine> {
  late final TapGestureRecognizer _termsTap;
  late final TapGestureRecognizer _privacyTap;

  @override
  void initState() {
    super.initState();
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
  }

  @override
  void dispose() {
    _termsTap.dispose();
    _privacyTap.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const linkStyle = TextStyle(
      fontWeight: FontWeight.w700,
      color: _kMuted2,
      decoration: TextDecoration.underline,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // No manual sizing here — Checkbox's default materialTapTargetSize
        // (padded) gives it a 48x48 tap area, clearing the 44x44 minimum
        // touch target guideline, while the visible glyph stays small.
        Checkbox(
          value: widget.agreed,
          onChanged: (v) => widget.onChanged(v ?? false),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: RichText(
            text: TextSpan(
              style: const TextStyle(fontSize: 9.5, color: _kMuted2),
              children: [
                const TextSpan(text: "I have read and agree to Giggre's "),
                TextSpan(
                  text: 'Terms of Service',
                  style: linkStyle,
                  recognizer: _termsTap,
                ),
                const TextSpan(text: ' and '),
                TextSpan(
                  text: 'Privacy Policy',
                  style: linkStyle,
                  recognizer: _privacyTap,
                ),
                const TextSpan(text: '.'),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Phone row — country prefix box + phone field, same controller/behavior as
//  the old signup screen's country picker.
// ─────────────────────────────────────────────────────────────────────────────
class _SignupPhoneRow extends StatefulWidget {
  final ProfileTabTokens tokens;
  final TextEditingController controller;
  final _Country selectedCountry;
  final ValueChanged<_Country> onCountryChanged;

  const _SignupPhoneRow({
    required this.tokens,
    required this.controller,
    required this.selectedCountry,
    required this.onCountryChanged,
  });

  @override
  State<_SignupPhoneRow> createState() => _SignupPhoneRowState();
}

class _SignupPhoneRowState extends State<_SignupPhoneRow> {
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

  // Autofill / paste / SIM hint give a full "+1 555…" number — move the dial
  // code into the country picker and keep only the national part here.
  void _applyInternationalNumber(String raw) {
    final split =
        splitInternationalNumber(raw, _kCountries.map((c) => c.dialCode));
    if (split == null) return;
    // Keep the current pick when it shares the code (e.g. US vs Canada, +1).
    final current = widget.selectedCountry;
    final country = current.dialCode == split.dialCode
        ? current
        : _kCountries.firstWhere((c) => c.dialCode == split.dialCode);
    widget.onCountryChanged(country);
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
    final tokens = widget.tokens;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _CountryPrefixBox(
          tokens: tokens,
          selected: widget.selectedCountry,
          onChanged: widget.onCountryChanged,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: SizedBox(
            height: 48,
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
              style: TextStyle(fontSize: 14, color: tokens.textPrimary),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Phone number (optional)',
                hintStyle: TextStyle(color: tokens.textMuted, fontSize: 14),
                filled: true,
                fillColor: tokens.insetBg,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: tokens.cardBorder, width: 1),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: tokens.cardBorder, width: 1),
                ),
                focusedBorder: const OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(14)),
                  borderSide: BorderSide(color: _kBlueAccent, width: 1.4),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _CountryPrefixBox extends StatelessWidget {
  final ProfileTabTokens tokens;
  final _Country selected;
  final ValueChanged<_Country> onChanged;
  const _CountryPrefixBox({
    required this.tokens,
    required this.selected,
    required this.onChanged,
  });

  void _openPicker(BuildContext context) {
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
                color: tokens.cardSurface,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
              ),
              child: Column(
                children: [
                  const SizedBox(height: 12),
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: tokens.cardBorder,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Select Country',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: TextField(
                      controller: searchCtrl,
                      autofocus: true,
                      style: TextStyle(color: tokens.textPrimary),
                      decoration: InputDecoration(
                        hintText: 'Search country...',
                        hintStyle: TextStyle(
                          color: tokens.textMuted,
                          fontSize: 14,
                        ),
                        prefixIcon: Icon(
                          Icons.search,
                          size: 20,
                          color: tokens.textMuted,
                        ),
                        filled: true,
                        fillColor: tokens.insetBg,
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
                              .where(
                                (c) =>
                                    c.name.toLowerCase().contains(
                                      val.toLowerCase(),
                                    ) ||
                                    c.dialCode.contains(val),
                              )
                              .toList();
                        });
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  Divider(height: 1, color: tokens.divider),
                  Expanded(
                    child: ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (_, i) {
                        final country = filtered[i];
                        final isSelected =
                            country.dialCode == selected.dialCode &&
                            country.name == selected.name;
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
                                  ? _kBlueAccent
                                  : tokens.textPrimary,
                            ),
                          ),
                          trailing: Text(
                            country.dialCode,
                            style: TextStyle(
                              fontSize: 13,
                              color: isSelected
                                  ? _kBlueAccent
                                  : tokens.textMuted,
                              fontWeight: isSelected
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                            ),
                          ),
                          onTap: () {
                            onChanged(country);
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
      onTap: () => _openPicker(context),
      child: Container(
        width: 92,
        height: 48,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: tokens.insetBg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: tokens.cardBorder, width: 1),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(selected.flag, style: const TextStyle(fontSize: 16)),
            const SizedBox(width: 4),
            Text(
              selected.dialCode,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
              ),
            ),
            Icon(Icons.arrow_drop_down, size: 16, color: tokens.textMuted),
          ],
        ),
      ),
    );
  }
}

class _AuthField extends StatelessWidget {
  final ProfileTabTokens tokens;
  final TextEditingController controller;
  final String hintText;
  final IconData icon;
  final TextInputType? keyboardType;
  final bool obscureText;
  final Widget? suffixIcon;
  final String? errorText;

  const _AuthField({
    required this.tokens,
    required this.controller,
    required this.hintText,
    required this.icon,
    this.keyboardType,
    this.obscureText = false,
    this.suffixIcon,
    this.errorText,
  });

  @override
  Widget build(BuildContext context) {
    final field = TextField(
      controller: controller,
      keyboardType: keyboardType,
      obscureText: obscureText,
      style: TextStyle(fontSize: 14, color: tokens.textPrimary),
      decoration: InputDecoration(
        isDense: true,
        hintText: hintText,
        hintStyle: TextStyle(color: tokens.textMuted, fontSize: 14),
        prefixIcon: Icon(icon, color: tokens.textMuted, size: 19),
        suffixIcon: suffixIcon,
        errorText: errorText,
        filled: true,
        fillColor: tokens.insetBg,
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: tokens.cardBorder, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: tokens.cardBorder, width: 1),
        ),
        focusedBorder: const OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(14)),
          borderSide: BorderSide(color: _kBlueAccent, width: 1.4),
        ),
      ),
    );
    // Fixed height keeps uniform field sizing, but that clips the errorText
    // this field can now show — only let it size naturally while an error
    // is actually displayed.
    return errorText != null ? field : SizedBox(height: 48, child: field);
  }
}

// ─────────────────────────────────────────────────────
// Social Logo Row
// ─────────────────────────────────────────────────────
class _SocialLogoRow extends StatelessWidget {
  final ProfileTabTokens tokens;
  final VoidCallback onGoogleTap;
  final bool isGoogleLoading;
  final VoidCallback onAppleTap;
  final bool isAppleLoading;

  const _SocialLogoRow({
    required this.tokens,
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
    return Row(
      children: [
        Expanded(
          child: SocialSignInButton(
            provider: SocialProvider.google,
            loading: isGoogleLoading,
            onPressed: onGoogleTap,
          ),
        ),
        if (showApple) ...[
          const SizedBox(width: 12),
          Expanded(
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
