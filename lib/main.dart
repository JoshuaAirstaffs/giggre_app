import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'core/widgets/skeleton.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:giggre_app/core/providers/current_user_provider.dart';
import 'package:giggre_app/core/services/content_filter_service.dart';
import 'package:giggre_app/core/services/push_notification_service.dart';
import 'package:giggre_app/core/services/referral_link_service.dart';
import 'package:giggre_app/core/services/sign_out_service.dart';
import 'package:giggre_app/screens/chat/chat.dart';
import 'package:giggre_app/screens/maintenance_screen.dart';
import 'package:giggre_app/core/widgets/required_update_gate.dart';
import 'package:provider/provider.dart';
import 'features/auth/presentation/login_screen.dart';
import 'features/auth/presentation/register_screen.dart';
import 'features/auth/presentation/welcome_screen.dart';
import 'core/widgets/main_navigation.dart';
import 'core/widgets/app_update_checker.dart';
import 'core/widgets/location_gate.dart';
import 'core/theme/theme_provider.dart';
import 'core/utils/app_orientation.dart';
import 'features/tutorial/controller/tutorial_controller.dart';
import 'features/tutorial/services/tutorial_service.dart';
import 'features/tutorial/widgets/tutorial_overlay.dart';
import 'features/live_support/live_support_bubble.dart'; // TEMP: live support
import 'services/delete_acc_service.dart';
import 'firebase_options_dev.dart' as dev;
import 'firebase_options_prod.dart' as prod;

const String flavor = String.fromEnvironment('FLAVOR', defaultValue: 'dev');

// Web OAuth client used as GoogleSignIn's serverClientId — must match the
// Firebase project this flavor actually talks to (google-services.json's
// client_type 3 entry), or Google Sign-In requests a token for the wrong
// project and Firebase Auth rejects new-account creation against it.
final String googleServerClientId = flavor == 'prod'
    ? '935744152330-8d6f8pjehgouqmrnrnj0k2vlf0rutclj.apps.googleusercontent.com'
    : '770115931871-jivlg6kqm5it9n07co1kjhf3vkjj3on3.apps.googleusercontent.com';

// iOS-native OAuth client used as GoogleSignIn's clientId. GoogleService-Info.plist
// isn't bundled into the Runner target (that would hardcode prod config into dev
// builds), so the native SDK has no client ID to read on iOS unless we pass one
// explicitly here — omitting it crashes Google Sign-In on iOS.
final String googleIosClientId = flavor == 'prod'
    ? '935744152330-lps42fobq27ht4kmn9f0gagmeln4fnn7.apps.googleusercontent.com'
    : '770115931871-42as1vtljgj07rurcakgkv9c5i8qgfco.apps.googleusercontent.com';

// dart:io isn't available on web, so Platform.isIOS must stay behind a !kIsWeb guard.
GoogleSignIn buildGoogleSignIn() => GoogleSignIn(
  clientId: (!kIsWeb && Platform.isIOS) ? googleIosClientId : null,
  serverClientId: kIsWeb ? null : googleServerClientId,
);

// Set by a signup flow between creating the Firebase Auth account and
// finishing the Firestore profile write. _MaintenanceGate's auth-state
// listener reacts to the *auth* account existing, which fires before that
// Firestore write lands — without this guard it reads the profile mid-write,
// sees no phone/doc yet, and bounces the new user to CompleteProfileScreen
// instead of the Dashboard the signup flow is about to show.
//
// A ValueNotifier, not a plain bool: AuthGate's build() swaps in a bare
// loading Scaffold in place of whatever screen is running the signup (e.g.
// WelcomeScreen's inline form), which un-mounts it. That screen's own
// `if (mounted) Navigator...` on completion then never fires, so once the
// flag flips back to false something has to actively tell AuthGate to
// re-render — a raw bool assignment is invisible to Flutter and leaves the
// spinner stuck forever. AuthGate listens to this and rebuilds on change.
final ValueNotifier<bool> isCompletingRegistration = ValueNotifier<bool>(false);

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<NavigatorState> callNavigatorKey = GlobalKey<NavigatorState>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Portrait on phones, free rotation on tablets (see app_orientation.dart)
  restoreAppOrientations();
  String? firebaseError;
  try {
    try {
      await Firebase.initializeApp(
        options: flavor == 'prod'
            ? prod.DefaultFirebaseOptions.currentPlatform
            : dev.DefaultFirebaseOptions.currentPlatform,
      );
    } catch (e) {
      // Android can auto-initialize the default app from google-services.json
      // before this call runs — that app is already the one we want, so a
      // duplicate-app conflict here just means Firebase is ready to use.
      // Caught broadly (not `on FirebaseException`) since it's not confirmed
      // which exception type this surfaces as natively.
      if (!e.toString().contains('duplicate-app')) rethrow;
    }
    // Must be a top-level function, registered on every app start (not just
    // first run) — this is what lets Android build the real incoming-call
    // notification (Answer/Decline actions, non-dismissible) even when the
    // app is fully killed, instead of auto-rendering a plain one from the
    // bare push payload. See firebaseMessagingBackgroundHandler's own doc.
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
    await CurrentUserProvider.initNotifications();
    await ContentFilterService.instance.initialize();
    await ReferralLinkService.instance.initialize();
    FilePicker.platform;
    CurrentUserProvider.navigatorKey = navigatorKey;
  } catch (e) {
    firebaseError = e.toString();
  }
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider(create: (_) => CurrentUserProvider()),
        ChangeNotifierProvider(
          create: (_) => TutorialController(TutorialService()),
        ),
      ],
      child: GiggreApp(firebaseError: firebaseError),
    ),
  );
}

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  // Pre-set to true if there's a cached user so the very first frame shows
  // loading rather than LoginScreen while the Firestore restore runs.
  bool _restoringSession = FirebaseAuth.instance.currentUser != null;
  bool _pendingDeletion = false;
  DateTime? _scheduledDeleteAt;
  String _deletionStatus = 'pending_deletion';
  String? _accountError;
  // Set when Firestore is unreachable during restore — shows a retry screen
  // instead of opening the app without completing the pendingDeletion check.
  bool _restoreError = false;
  // UID for which _doRestore has completed — guards against the LoginScreen
  // calling setCurrentUserInfo before _doRestore runs its pendingDeletion check.
  String? _restoredForUid;
  // True when a Firebase Auth session exists but registration was never
  // finished (no Firestore profile yet, or no phone on file) — e.g. the app
  // was closed or lost connection right after Google sign-in completed.
  bool _needsProfile = false;
  late final Stream<User?> _authStream;

  @override
  void initState() {
    super.initState();
    _authStream = FirebaseAuth.instance.authStateChanges();
    isCompletingRegistration.addListener(_onCompletingRegistrationChanged);
    // Re-evaluate once a logout finishes (or fails and leaves the user
    // signed in, which must then be restored).
    isSigningOut.addListener(_onCompletingRegistrationChanged);
    final currentUser = FirebaseAuth.instance.currentUser;
    if (currentUser != null) {
      _doRestore(currentUser);
    }
  }

  @override
  void dispose() {
    isCompletingRegistration.removeListener(_onCompletingRegistrationChanged);
    isSigningOut.removeListener(_onCompletingRegistrationChanged);
    super.dispose();
  }

  void _onCompletingRegistrationChanged() {
    if (mounted) setState(() {});
  }

  bool _looksIncomplete(DocumentSnapshot<Map<String, dynamic>> doc) {
    if (!doc.exists) return true;
    final phone = doc.data()?['phone'] as String?;
    return phone == null || phone.isEmpty;
  }

  // Returns true (and has already updated state) if this account's profile
  // is incomplete and needs handling — false if phone is present and normal
  // restore should continue.
  //
  // Google's deferred-credential signup can legitimately leave an Auth
  // account with no Firestore profile yet if the app is killed between
  // sign-in and the profile write landing — CompleteProfileScreen exists to
  // resume exactly that. Any other sign-in method (email/password) collects
  // name/phone on the same form as account creation, so ending up here means
  // that write genuinely failed — there's no in-progress signup to resume,
  // so sign out and send them back to Welcome instead of re-prompting for
  // data they already entered once.
  Future<bool> _handleIncompleteProfile(User user, String? phone) async {
    if (phone != null && phone.isNotEmpty) return false;

    // Google and Apple both use the deferred-credential sign-up that can be
    // interrupted before the profile write — resume it, don't sign out.
    final isGoogleUser = user.providerData.any(
      (p) => p.providerId == 'google.com' || p.providerId == 'apple.com',
    );
    if (isGoogleUser) {
      if (mounted) {
        setState(() {
          _needsProfile = true;
          _restoredForUid = user.uid;
        });
      }
      return true;
    }

    await FirebaseAuth.instance.signOut();
    if (mounted) {
      setState(() {
        _accountError = 'Registration did not finish. Please sign up again.';
      });
    }
    return true;
  }

  // Core restore logic — called both from initState and from the stream path.
  // Reads users/{uid} for the restore. Since users/{uid} is readable only by
  // signed-in users (firestore.rules), a cold start (e.g. after swiping the
  // app away) could send this read before Firestore had the restored sign-in
  // attached — it was refused and the app fell back to the Welcome screen as
  // if logged out. So: make sure the ID token is ready first, and retry a
  // refused/unavailable read a few times before giving up.
  Future<DocumentSnapshot<Map<String, dynamic>>> _readProfile(User user) async {
    const delays = [Duration(milliseconds: 600), Duration(milliseconds: 1500), Duration(seconds: 3)];
    for (var attempt = 0; ; attempt++) {
      try {
        await user.getIdToken();
        return await FirebaseFirestore.instance.collection('users').doc(user.uid).get();
      } on FirebaseException catch (e) {
        final retryable = e.code == 'permission-denied' || e.code == 'unavailable' || e.code == 'unauthenticated';
        if (!retryable || attempt >= delays.length) rethrow;
        debugPrint('[AuthGate] profile read ${e.code}, retrying (${attempt + 1})');
        await Future.delayed(delays[attempt]);
      }
    }
  }

  Future<void> _doRestore(User user) async {
    if (mounted) setState(() => _restoreError = false);
    try {
      var doc = await _readProfile(user);

      // A signup flow for this exact user may be mid-flight: it creates the
      // Auth account (firing this restore via authStateChanges()) before its
      // own Firestore profile write lands. Wait that out and re-read once,
      // rather than bouncing a brand new, about-to-be-complete account to
      // CompleteProfileScreen.
      if (isCompletingRegistration.value && _looksIncomplete(doc)) {
        while (isCompletingRegistration.value) {
          await Future.delayed(const Duration(milliseconds: 150));
        }
        if (!mounted) return;
        doc = await FirebaseFirestore.instance
            .collection('users')
            .doc(user.uid)
            .get();
      }

      if (!mounted) return;
      if (doc.exists) {
        final data = doc.data()!;

        if (data['pendingDeletion'] == true) {
          final ts = data['scheduledDeleteAt'];
          final reqSnap = await FirebaseFirestore.instance
              .collection('account_delete_requests')
              .where('userId', isEqualTo: user.uid)
              .where('status', whereIn: ['pending_deletion', 'approved'])
              .limit(1)
              .get();
          final status = reqSnap.docs.isNotEmpty
              ? reqSnap.docs.first['status'] as String
              : 'pending_deletion';
          if (mounted) {
            setState(() {
              _pendingDeletion = true;
              _scheduledDeleteAt = ts != null
                  ? (ts as Timestamp).toDate()
                  : null;
              _deletionStatus = status;
              _restoredForUid = user.uid;
            });
          }
          return;
        }

        if (await _handleIncompleteProfile(user, data['phone'] as String?)) {
          return;
        }
        if (!mounted) return;

        final provider = context.read<CurrentUserProvider>();
        provider.setCurrentUserInfo(
          user.email,
          data['name'],
          user.uid,
          data['userId'],
          data['isVerified'],
        );
        provider.initCurrencyCode(user.uid, data);
        if (mounted) {
          setState(() {
            _needsProfile = false;
            _restoredForUid = user.uid;
          });
        }
      } else {
        // No profile at all yet — same "finish registration" case as above.
        await _handleIncompleteProfile(user, null);
        return;
      }
    } catch (_) {
      // Firestore unreachable — do not open the home screen. The pendingDeletion
      // check must succeed before granting access. Show a retry screen instead.
      if (mounted) setState(() => _restoreError = true);
    } finally {
      if (mounted) setState(() => _restoringSession = false);
    }
  }

  // Called from the stream builder when Firebase has a user but the provider
  // is still empty (e.g. the stream fired before initState's restore finished).
  Future<void> _restoreSession(User user) async {
    // Mid-logout the provider is already empty but Firebase still has the
    // user — don't log them back in (see isSigningOut).
    if (_restoringSession || isSigningOut.value) return;
    setState(() => _restoringSession = true);
    await _doRestore(user);
  }

  @override
  Widget build(BuildContext context) {
    // Watch the provider so a rebuild fires as soon as setCurrentUserInfo runs.
    final provider = context.watch<CurrentUserProvider>();

    return StreamBuilder<User?>(
      stream: _authStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting ||
            _restoringSession ||
            isCompletingRegistration.value) {
          return const Scaffold(
            body: SkeletonSplash(),
          );
        }

        // Still signed in on this device (currentUser is restored natively on
        // a cold start, even while the stream's first event is null).
        final signedInUser = snapshot.data ?? FirebaseAuth.instance.currentUser;

        if (_restoreError && signedInUser != null) {
          return _RestoreErrorScreen(onRetry: () => _doRestore(signedInUser));
        }

        // No Firebase user — signed out. Reset all gate state and go to login.
        if (signedInUser == null && !provider.isLoggedIn) {
          if (_pendingDeletion ||
              _restoredForUid != null ||
              _restoreError ||
              _needsProfile) {
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => setState(() {
                _pendingDeletion = false;
                _scheduledDeleteAt = null;
                _restoredForUid = null;
                _restoreError = false;
                _needsProfile = false;
              }),
            );
          }
          return WelcomeScreen(errorMessage: _accountError);
        }

        if (_pendingDeletion) {
          return _PendingDeletionScreen(
            scheduledDeleteAt: _scheduledDeleteAt,
            deletionStatus: _deletionStatus,
            onCancelled: () => setState(() {
              _pendingDeletion = false;
              _scheduledDeleteAt = null;
              _deletionStatus = 'pending_deletion';
            }),
          );
        }

        // Auth account exists but registration was never completed — send
        // them to finish it instead of the Dashboard or Login screen.
        if (_needsProfile &&
            _restoredForUid == FirebaseAuth.instance.currentUser?.uid) {
          return CompleteProfileScreen(
            user: snapshot.data ?? FirebaseAuth.instance.currentUser!,
          );
        }

        // Trust currentUser (synchronous, already restored by native SDK on
        // cold start) over the stream — authStateChanges() can emit a null
        // first event after a full process restart before it catches up,
        // which previously fell through to LoginScreen despite a valid
        // restored session. Also require _doRestore ran for this user so the
        // pendingDeletion check always runs before we open the home screen.
        if (provider.isLoggedIn &&
            _restoredForUid == FirebaseAuth.instance.currentUser?.uid) {
          // Signed in — any invite code has done its job (or this account
          // predates it), so don't carry it into a later sign-up.
          if (ReferralLinkService.instance.pendingCode.value != null) {
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => ReferralLinkService.instance.clear(),
            );
          }
          return const MainNavigation();
        }

        if (signedInUser != null) {
          // Signed in but the provider is empty (rare race) — restore, never
          // show the Welcome screen to a signed-in user. Unless a logout is
          // in flight: then just wait for signOut() to land.
          if (!isSigningOut.value) {
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => _restoreSession(signedInUser),
            );
          }
          return const Scaffold(
            body: SkeletonSplash(),
          );
        }

        return WelcomeScreen(errorMessage: _accountError);
      },
    );
  }
}

class _PendingDeletionScreen extends StatelessWidget {
  final DateTime? scheduledDeleteAt;
  final String deletionStatus;
  final VoidCallback onCancelled;

  const _PendingDeletionScreen({
    required this.scheduledDeleteAt,
    required this.deletionStatus,
    required this.onCancelled,
  });

  @override
  Widget build(BuildContext context) {
    final isApproved = deletionStatus == 'approved';

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.delete_forever_outlined,
                  color: Colors.redAccent,
                  size: 48,
                ),
              ),
              const SizedBox(height: 24),
              Text(
                isApproved
                    ? 'Account Deletion Approved'
                    : 'Account Pending Deletion',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              Text(
                isApproved
                    ? 'Your account deletion request has been approved by the admin. The deletion process will be completed after 30 days from the date you submitted your request. After completion, your profile and account details cannot be restored. Your account will be permanently deactivated, and your identity will be anonymized in shared gig records and other related history data.'
                    : 'Your account deletion request is pending admin review. Once approved, the deletion process will be completed after 30 days from the date you submitted your request. You can cancel this request at any time to restore full access.',
                style: const TextStyle(
                  fontSize: 14,
                  color: Colors.grey,
                  height: 1.5,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 32),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () async {
                    final cancelled = await DeleteAccountService.cancelDeletion(
                      context,
                    );
                    if (cancelled) onCancelled();
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF1B6CA8),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'Cancel Deletion',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: () async {
                  // No navigation: AuthGate renders this screen, so it also
                  // decides what replaces it once the auth state clears.
                  await signOutAndCleanup(context.read<CurrentUserProvider>());
                },
                child: const Text(
                  'Log Out',
                  style: TextStyle(color: Colors.grey, fontSize: 14),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RestoreErrorScreen extends StatelessWidget {
  final VoidCallback onRetry;
  const _RestoreErrorScreen({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.wifi_off_outlined, size: 48, color: Colors.grey),
              const SizedBox(height: 24),
              const Text(
                'Unable to connect',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              const Text(
                'A connection is required to verify your account status. Please check your internet connection and try again.',
                style: TextStyle(fontSize: 14, color: Colors.grey, height: 1.5),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 32),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: onRetry,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF1B6CA8),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'Try Again',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: () async {
                  // No navigation: AuthGate renders this screen, so it also
                  // decides what replaces it once the auth state clears.
                  await signOutAndCleanup(context.read<CurrentUserProvider>());
                },
                child: const Text(
                  'Log Out',
                  style: TextStyle(color: Colors.grey, fontSize: 14),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FirebaseErrorScreen extends StatelessWidget {
  final String error;
  const _FirebaseErrorScreen(this.error);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, color: Colors.red, size: 48),
              const SizedBox(height: 16),
              const Text(
                'Firebase failed to initialize',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Text(
                error,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13, color: Colors.grey),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MaintenanceGate extends StatelessWidget {
  const _MaintenanceGate();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DocumentSnapshot>(
      stream: FirebaseFirestore.instance
          .collection('general_config')
          .doc('maintenance')
          .snapshots(),
      builder: (context, snapshot) {
        // Hold on splash-style loader until we have a definitive answer
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: SkeletonSplash(),
          );
        }

        if (snapshot.hasData && snapshot.data!.exists) {
          final data = snapshot.data!.data() as Map<String, dynamic>;
          if (data['enabled'] == true) {
            return MaintenanceScreen(
              message:
                  data['message'] as String? ??
                  'We\'re currently performing scheduled maintenance. Please check back shortly.',
              startDate: data['startDate'] as String?,
              endDate: data['endDate'] as String?,
            );
          }
        }

        return const AuthGate();
      },
    );
  }
}

class GiggreApp extends StatelessWidget {
  final String? firebaseError;
  const GiggreApp({super.key, this.firebaseError});

  @override
  Widget build(BuildContext context) {
    final themeProvider = context.watch<ThemeProvider>();
    return MaterialApp(
      title: 'Giggre',
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: ThemeProvider.lightTheme,
      darkTheme: ThemeProvider.darkTheme,
      themeMode: themeProvider.mode,
      // RequiredUpdateGate is outermost: below general_config/app_update's
      // minVersion, nothing else in the app (overlays, prompts) shows.
      builder: (context, child) => RequiredUpdateGate(
        child: TutorialOverlayHost(
          child: AppUpdateChecker(
            child: Stack(
              children: [
                child ?? const SizedBox(),
                LiveSupportBubble(navigatorKey: navigatorKey), // TEMP: live support
                LocationGate(navigatorKey: navigatorKey),
              ],
            ),
          ),
        ),
      ),
      navigatorObservers: [
        welcomeRouteObserver,
        liveSupportRouteObserver, // TEMP: live support
      ],
      home: firebaseError != null
          ? _FirebaseErrorScreen(firebaseError!)
          : const _MaintenanceGate(),
      routes: {
        '/login': (_) => const LoginScreen(),
        '/register': (_) => const RegisterScreen(),
        '/dashboard': (_) => const MainNavigation(),
        '/gigworker': (_) => const MainNavigation(),
        '/gighost': (_) => const MainNavigation(),
      },
      onGenerateRoute: (settings) {
        if (settings.name?.startsWith('/chat/') == true) {
          final roomId = settings.name!.split('/').last;
          return MaterialPageRoute(builder: (_) => Chat(roomId: roomId));
        }
        return null;
      },
    );
  }
}
