import '../services/display_currency.dart';
import 'dart:async';
import 'dart:convert';
import 'package:audioplayers/audioplayers.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:giggre_app/features/call/incoming_call_screen.dart';
import 'package:giggre_app/features/call/incoming_video_call_screen.dart';
import 'package:giggre_app/features/gig_host/presentation/widgets/gig_detail_sheet.dart';
import 'package:giggre_app/features/gig_points/presentation/gig_points_screen.dart';
import 'package:giggre_app/features/gig_worker/presentation/verification_screen.dart';
import 'package:giggre_app/features/gig_worker/presentation/widgets/toolchest_sheet.dart';
import 'package:giggre_app/features/group_chat/group_chat_screen.dart';
import 'package:giggre_app/features/vehicle/vehicle_info_screen.dart';
import 'package:giggre_app/screens/chat/chat.dart';
import '../services/currency_service.dart';
import '../services/push_notification_service.dart';
import '../services/app_version_reporter.dart';
import 'package:giggre_app/core/theme/app_colors.dart';

class CurrentUserProvider extends ChangeNotifier with WidgetsBindingObserver {
  // Keep DisplayCurrency (gig pay conversion) in step with the user's
  // location currency, and start the live rates once someone is signed in.
  @override
  void notifyListeners() {
    DisplayCurrency.setCode(_currencyCode);
    if (_uid != null) DisplayCurrency.start();
    super.notifyListeners();
  }

  CurrentUserProvider() {
    WidgetsBinding.instance.addObserver(this);
    _listenToGigVisibilityRules();
  }

  String? _currentEmail;
  String? _currentName;
  String? _uid;
  String? _userId;
  String? _isVerified;
  bool _allowGigAccessForUnverified = false;
  // The account that was already signed in when the app launched (a restored
  // session, not a login). Cleared on sign-out, so any later sign-in —
  // including the same account again — counts as a fresh login.
  String? _restoredSessionUid = FirebaseAuth.instance.currentUser?.uid;
  bool _verifyPromptHandled = false;
  StreamSubscription? _callSubscription;
  StreamSubscription? _gigVisibilityRulesSubscription;

  final _audioPlayer = AudioPlayer(); // ← new

  static final _notifications = FlutterLocalNotificationsPlugin();
  static bool _notificationsInitialized = false;
  static final _pushService = PushNotificationService(
    _notifications,
    _handleNotificationData,
  );

  static GlobalKey<NavigatorState>? navigatorKey;

  String _currencyCode = 'USD';
  // 2-letter ISO country of the device's GPS location, detected alongside
  // the currency below. Null until known.
  String? _countryCode;
  bool _currencyInitialized = false;
  bool _currencyRefreshing = false;

  // Last GPS fix seen anywhere in the app this session (captured off the
  // currency-detection flow below). Screens like the gig map read this
  // synchronously at init so they can center on the worker immediately
  // instead of showing a placeholder location while they run their own
  // GPS lookup.
  double? _lastLat;
  double? _lastLng;

  String? get currentEmail => _currentEmail;
  String? get currentName => _currentName;
  String? get uid => _uid;
  String? get userId => _userId;
  String? get isVerified => _isVerified;
  bool get allowGigAccessForUnverified => _allowGigAccessForUnverified;

  /// True exactly once per fresh login (never for a session restored at app
  /// launch) when the account isn't verified — HomeScreen uses it to show the
  /// "Account Not Verified" modal right after login instead of a permanent
  /// banner.
  bool takeVerifyPromptAfterLogin() {
    if (_verifyPromptHandled) return false;
    if (_uid == null || _uid == _restoredSessionUid) return false;
    _verifyPromptHandled = true;
    return _isVerified != 'verified';
  }
  bool get isLoggedIn => _uid != null;
  String get currencyCode => _currencyCode;
  String? get countryCode => _countryCode;
  double? get lastLat => _lastLat;
  double? get lastLng => _lastLng;

  bool _countryDetecting = false;

  /// Detects and saves the device's country when it isn't known yet — for
  /// sessions where the login-time detection in initCurrencyCode never
  /// produced one (e.g. accounts created before countryCode was stored).
  /// Screens that depend on the country call this; it no-ops otherwise.
  Future<void> ensureCountryCode() async {
    final uid = _uid;
    if (_countryCode != null || uid == null || _countryDetecting) return;
    _countryDetecting = true;
    try {
      String? country;
      await CurrencyService.detectCurrency(
        onPosition: setLastLocation,
        onCountry: (code) => country = code,
      );
      if (country == null || _uid != uid) return;
      _countryCode = country;
      notifyListeners();
      await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .update({'countryCode': country});
    } catch (e) {
      debugPrint('[CurrentUserProvider] country detection failed: $e');
    } finally {
      _countryDetecting = false;
    }
  }

  void setLastLocation(double lat, double lng) {
    _lastLat = lat;
    _lastLng = lng;
    // Login/restore fires the GPS fetch that feeds this without awaiting it
    // (see initCurrencyCode below), so the gig map/host worker map screens
    // typically finish their own initState — reading lastLat/lastLng once,
    // synchronously — before this value ever lands. Without notifying,
    // those screens would silently keep showing the Manila/placeholder
    // default until their own separate GPS fetch resolves, defeating the
    // whole point of caching a fix here. Listeners (see gig_map_section.dart
    // /gig_host_screen.dart) pick this up once it arrives, even if their
    // initState missed it.
    notifyListeners();
  }

  // Called once per session after setCurrentUserInfo. Applies the stored
  // currencyCode from the user doc immediately (GPS/reverse-geocode can take
  // up to 10s, and screens read currencyCode synchronously as soon as this
  // returns/before it resolves) then detects via GPS in the background and
  // persists to Firestore if it disagrees. No-op on subsequent calls within
  // the same session.
  Future<void> initCurrencyCode(
    String uid,
    Map<String, dynamic> userDoc,
  ) async {
    if (_currencyInitialized) return;
    _currencyInitialized = true;
    final existing = userDoc['currencyCode'] as String?;
    final existingCountry = userDoc['countryCode'] as String?;
    if (existing != null || existingCountry != null) {
      _currencyCode = existing ?? _currencyCode;
      _countryCode = existingCountry;
      notifyListeners();
    }
    final code = await CurrencyService.initForUser(
      uid,
      userDoc,
      onPosition: setLastLocation,
      onCountry: (country) {
        if (country == _countryCode) return;
        _countryCode = country;
        notifyListeners();
      },
      onDetectionFailed: () => _showLocationDetectionFailedDialog(uid),
    );
    if (code != _currencyCode) {
      _currencyCode = code;
      notifyListeners();
    }
  }

  // Shown only when a brand-new account has no stored currencyCode to fall
  // back on and GPS detection also failed — otherwise they'd be silently
  // stuck on the 'USD' default with no indication why or way to fix it.
  void _showLocationDetectionFailedDialog(String uid) {
    final context = navigatorKey?.currentContext;
    if (context == null) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dCtx) {
        var retrying = false;
        var stillFailed = false;
        return StatefulBuilder(
          builder: (dCtx, setDialogState) => AlertDialog(
            backgroundColor: Theme.of(dCtx).cardColor,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            icon: Container(
              width: 52,
              height: 52,
              decoration: const BoxDecoration(
                color: Color(0xFFFFEDED),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.location_off_rounded,
                color: Colors.redAccent,
                size: 28,
              ),
            ),
            title: Text(
              "Couldn't detect your location",
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(dCtx).colorScheme.onSurface,
                fontWeight: FontWeight.bold,
              ),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  "We couldn't detect your location, so pricing defaults to USD for now. Check that location access is allowed for the app, then reload.",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.grey,
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
                if (stillFailed) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Still no luck — please check your location settings.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: kErrorText,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
            actionsAlignment: MainAxisAlignment.center,
            actions: [
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: retrying
                      ? null
                      : () async {
                          setDialogState(() {
                            retrying = true;
                            stillFailed = false;
                          });
                          final ok = await _refreshCurrencyCode();
                          if (!dCtx.mounted) return;
                          if (ok) {
                            Navigator.of(dCtx).pop();
                          } else {
                            setDialogState(() {
                              retrying = false;
                              stillFailed = true;
                            });
                          }
                        },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.redAccent,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: retrying
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('Reload'),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // Re-detects location on every foreground resume so a user who travels
  // while staying logged in (app backgrounded, not signed out) gets synced
  // to the new country's currency, instead of being stuck with whatever was
  // detected at login for the rest of the session.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshCurrencyCode();
  }

  // Returns whether GPS detection itself succeeded this call (not whether it
  // changed anything) — the manual "Reload" retry in
  // _showLocationDetectionFailedDialog uses that to know whether to close
  // the dialog or let the user try again.
  Future<bool> _refreshCurrencyCode() async {
    if (_uid == null || _currencyRefreshing) return false;
    _currencyRefreshing = true;
    try {
      final detected = await CurrencyService.detectCurrency(
        onPosition: setLastLocation,
      );
      if (detected == null || _uid == null) return false;
      if (detected != _currencyCode) {
        _currencyCode = detected;
        notifyListeners();
        await FirebaseFirestore.instance.collection('users').doc(_uid).update({
          'currencyCode': detected,
        });
      }
      return true;
    } finally {
      _currencyRefreshing = false;
    }
  }

  static Future<void> initNotifications() async {
    if (_notificationsInitialized) return;
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@drawable/ic_stat_giggre'),
      iOS: DarwinInitializationSettings(),
    );
    await _notifications.initialize(
      settings,
      onDidReceiveNotificationResponse: _onNotificationTap,
    );

    final androidPlugin = _notifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    await androidPlugin?.requestNotificationsPermission();

    // Explicitly create channels so importance/sound are set correctly on
    // first install. Android locks these after first creation — every
    // channel below carries a version suffix bumped alongside this change so
    // existing installs pick up the custom gig_sound.mp3 too, not just fresh
    // ones. The file backing this must exist as a raw resource at
    // android/app/src/main/res/raw/gig_sound.mp3, not just the Flutter asset.
    const gigSound = RawResourceAndroidNotificationSound('gig_sound');
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'gig_chat_v2',
        'Gig Chat',
        description: 'Notifications for new chat messages',
        importance: Importance.max,
        sound: gigSound,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'gig_assignments_v2',
        'Gig Assignments',
        description: 'Notifications for gig assignments',
        importance: Importance.max,
        sound: gigSound,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'ticket_updates_v2',
        'Ticket Updates',
        description: 'Notifications for support ticket updates',
        importance: Importance.high,
        sound: gigSound,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'gig_applications_v4',
        'Gig Applications',
        description: 'Notifications when a worker applies to your gig',
        importance: Importance.max,
        sound: gigSound,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'gig_offers_v3',
        'Gig Offers',
        description: 'Notifications when a host offers you a gig directly',
        importance: Importance.max,
        sound: gigSound,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'gig_offer_declined_v1',
        'Offer Declined',
        description:
            'Notifications when a worker declines a gig you offered them',
        importance: Importance.max,
        sound: gigSound,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'gig_auto_cancelled_v3',
        'Gig Auto-Cancelled',
        description:
            'Notifications when a gig is auto-cancelled because its scheduled time passed with no worker selected',
        importance: Importance.max,
        sound: gigSound,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'gig_worker_progress_v3',
        'Worker Progress',
        description:
            'Notifications when your worker arrives, starts, or completes a gig',
        importance: Importance.max,
        sound: gigSound,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'nearby_gigs_v2',
        'Nearby Gigs',
        description:
            'Notifications when a new gig is posted near you',
        importance: Importance.max,
        sound: gigSound,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'verification_status_v1',
        'Verification Status',
        description:
            'Notifications when an admin approves or rejects your verification',
        importance: Importance.max,
        sound: gigSound,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'vehicle_status_v1',
        'Vehicle Status',
        description:
            'Notifications when an admin approves or rejects your vehicle',
        importance: Importance.max,
        sound: gigSound,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'skill_request_status_v1',
        'Skill Request Status',
        description:
            'Notifications when an admin approves or rejects a skill request',
        importance: Importance.max,
        sound: gigSound,
      ),
    );
    // Gig Points awarded on a confirmed gig completion — see
    // functions/src/gigPoints.ts (channelId 'gig_points_v1').
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'gig_points_v1',
        'Gig Points',
        description: 'Notifications when you earn Gig Points for a completed gig',
        importance: Importance.high,
      ),
    );
    // News and offers admins send from the admin site's Notifications page —
    // see functions/src/announcements.ts (channelId 'announcements_v1').
    // Its own channel so users can mute promos without muting gig alerts.
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'announcements_v1',
        'Announcements',
        description: 'News and offers from Giggre',
        importance: Importance.high,
      ),
    );
    // Gig Wallet top up / send request results — see
    // functions/src/walletRequests.ts (channelId 'wallet_v1').
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'wallet_v1',
        'Gig Wallet',
        description: 'Updates on your Gig Wallet top ups and transfers',
        importance: Importance.high,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'gig_cancellation_approved_v1',
        'Cancellation Approved',
        description:
            'Notifications when your own cancellation request for a gig has been approved',
        importance: Importance.max,
        sound: gigSound,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'gig_cancelled_by_host_v1',
        'Gig Cancelled',
        description:
            'Notifications when a host cancels a gig you were working on',
        importance: Importance.max,
        sound: gigSound,
      ),
    );
    // Distinct from gigSound — used only for the two tester-facing
    // broadcasts (daily 7am reminder + new-build announcement), not any
    // real gig event. Requires android/app/src/main/res/raw/test_sound.mp3.
    const testSound = RawResourceAndroidNotificationSound('test_sound');
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'tester_reminder_v3',
        'Testing Reminder',
        description:
            'Daily reminder for closed-testing testers (dev builds only)',
        importance: Importance.high,
        sound: testSound,
      ),
    );
    // The Cloud Function's onIncomingCall trigger targets this channel id —
    // without creating it here, Android silently drops the push entirely
    // (undocumented-to-users but confirmed FCM behavior for a notification
    // referencing a channel that doesn't exist on the device).
    // v2: uses the actual ringtone (incoming_call_sound) instead of gigSound —
    // channels are locked to their sound at creation, so this needed a new
    // channel id, not just changing v1's sound in place. Requires
    // android/app/src/main/res/raw/incoming_call_sound.mp3.
    const incomingCallSound = RawResourceAndroidNotificationSound(
      'incoming_call_sound',
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'incoming_call_v2',
        'Incoming Calls',
        description: 'Notifications for incoming voice/video calls',
        importance: Importance.max,
        sound: incomingCallSound,
      ),
    );

    // Every ID this app has ever created under a previous name, now
    // superseded — Android never deletes channels on its own, so without
    // this they pile up in system Settings as visually-identical duplicates
    // (same display name, different backing ID) each time a channel gets
    // renamed to fix its importance/sound/etc.
    const staleChannelIds = [
      'gig_chat',
      'gig_assignments',
      'ticket_updates',
      'gig_applications_v2',
      'gig_applications_v3',
      'gig_offers',
      'gig_offers_v2',
      'gig_auto_cancelled',
      'gig_auto_cancelled_v2',
      'gig_worker_progress',
      'gig_worker_progress_v2',
      'nearby_gigs',
      'tester_reminder',
      'tester_reminder_v2',
      'incoming_call_v1',
    ];
    for (final id in staleChannelIds) {
      await androidPlugin?.deleteNotificationChannel(id);
    }

    // Foreground display + background/terminated tap handling for FCM push.
    _pushService.listen();

    _notificationsInitialized = true;
  }

  static void _onNotificationTap(NotificationResponse response) {
    final payload = response.payload;
    if (payload == null) return;
    try {
      final data = jsonDecode(payload) as Map<String, dynamic>;
      _handleNotificationData(data);
    } catch (e) {
      debugPrint('[CurrentUserProvider] notification tap error: $e');
    }
  }

  static void _handleNotificationData(Map<String, dynamic> data) {
    final context = navigatorKey?.currentContext;
    if (context == null) return;

    if (data['type'] == 'new_applicant') {
      final gigId = data['gigId'] as String? ?? '';
      if (gigId.isEmpty) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => GigDetailSheet(gigId: gigId, gigType: 'open'),
          ),
        );
      });
      return;
    }

    if (data['type'] == 'verification_status') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const VerificationScreen()),
        );
      });
      return;
    }

    if (data['type'] == 'vehicle_status') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        VehicleInfoScreen.push(context);
      });
      return;
    }

    if (data['type'] == 'gig_points_awarded') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const GigPointsScreen()),
        );
      });
      return;
    }

    if (data['type'] == 'skill_request_status') {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ToolchestSheet.show(context, uid);
      });
      return;
    }

    if (data['type'] == 'gig_offered' ||
        data['type'] == 'gig_assigned' ||
        data['type'] == 'gig_auto_cancelled' ||
        data['type'] == 'worker_progress' ||
        data['type'] == 'ticket_updated' ||
        data['type'] == 'tester_reminder' ||
        data['type'] == 'new_version' ||
        data['type'] == 'nearby_gig' ||
        data['type'] == 'incoming_call') {
      // Tapping just brings the app to the foreground — the relevant screen's
      // own Firestore listener surfaces the change. For incoming_call
      // specifically, that's _listenToIncomingCall showing the full-screen
      // ring UI with its own (already working) Answer/Decline buttons.
      return;
    }

    if (data['type'] == 'group_message') {
      final groupId = data['groupId'] as String? ?? '';
      if (groupId.isEmpty) return;
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => GroupChatScreen(groupId: groupId)),
      );
      return;
    }

    final roomId = data['roomId'] as String? ?? '';
    final gigId = data['gigId'] as String? ?? '';
    final peerUid = data['peerUid'] as String? ?? '';
    final peerName = data['peerName'] as String? ?? 'Chat';
    if (roomId.isEmpty) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Chat(
          roomId: roomId,
          isGigChat: true,
          gigChatParams: GigChatParams(
            gigId: gigId,
            peerUid: peerUid,
            peerName: peerName,
          ),
        ),
      ),
    );
  }

  // Pushes a freshly-fetched (non-cached) status into the provider so gates
  // reading `isVerified` (e.g. HostShell's speed dial) reflect it immediately
  // after the user returns from VerificationScreen, instead of only updating
  // on the next login or manual pull-to-refresh.
  void updateVerificationStatus(String isVerified) {
    _isVerified = isVerified;
    notifyListeners();
  }

  void setCurrentUserInfo(
    String? email,
    String? name,
    String? uid,
    String? userId,
    String? isVerified,
  ) {
    _currentEmail = email;
    _currentName = name;
    _uid = uid;
    _userId = userId;
    _isVerified = isVerified;
    notifyListeners();
    _listenToIncomingCall(uid);
    if (uid != null) {
      _pushService.registerForUser(uid);
      // Which app version this user is on (shown in giggre-admin → Users).
      unawaited(AppVersionReporter.report(uid));
    }
  }

  // For sign-out paths that run before setCurrentUserInfo ever populated this
  // provider (e.g. the pendingDeletion/restoreError screens in main.dart) —
  // clearUser() can't help there since _uid is still null, so those call
  // sites pass FirebaseAuth's uid directly instead.
  //
  // Bounded here rather than at the call sites so every sign-out path gets the
  // timeout: a Firestore write's future doesn't complete until the server acks
  // it, so on a dropped or captive-portal connection this would hang forever
  // and the logout button would look dead. Losing the token removal is
  // recoverable — _saveToken() reclaims a stale token from the previous owner
  // on the next login.
  static Future<void> unregisterPushForUid(String uid) => _pushService
      .unregisterForUser(uid)
      .timeout(
        const Duration(seconds: 5),
        onTimeout: () => debugPrint(
          '[CurrentUserProvider] push unregister timed out; '
          'continuing sign-out',
        ),
      );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _gigVisibilityRulesSubscription?.cancel();
    _callSubscription?.cancel();
    _audioPlayer.dispose();
    super.dispose();
  }

  // Awaited by every logout call site so the FCM token removal below
  // reaches Firestore (isAuth() rule) before signOut() invalidates the
  // session — otherwise the write silently fails as permission-denied and
  // the token stays attached to this account, so the next account to log
  // in on this device keeps receiving this account's pushes too.
  Future<void> clearUser() async {
    final previousUid = _uid;
    _restoredSessionUid = null;
    _verifyPromptHandled = false;
    _currentEmail = null;
    _currentName = null;
    _uid = null;
    _currencyCode = 'USD';
    _countryCode = null;
    _currencyInitialized = false;
    _lastLat = null;
    _lastLng = null;
    _callSubscription?.cancel();
    _callSubscription = null;
    // Never dispose _audioPlayer here: this provider is app-scoped (created
    // above AuthGate in main.dart) and outlives any single session, so a
    // disposed player would still be the one a later login rings on — and
    // the next logout's stop() would throw "Player has ... already been
    // disposed", aborting this method before signOut() ever runs. Stop only;
    // the real dispose happens in dispose().
    try {
      await _stopRingtone();
    } catch (e) {
      debugPrint('[CurrentUserProvider] failed to stop ringtone: $e');
    }
    notifyListeners();
    if (previousUid != null) {
      // A failure here (network blip, expired token mid-request, Firestore
      // rules hiccup) must not block the rest of logout — every call site
      // awaits clearUser() with no try/catch of its own, so an uncaught
      // exception here would silently abort signOut() and the navigation
      // back to WelcomeScreen right where the app stood.
      try {
        await _pushService.unregisterForUser(previousUid);
      } catch (e) {
        debugPrint('[CurrentUserProvider] unregisterForUser failed: $e');
      }
    }
  }

  // ── Ringtone ──────────────────────────────────────────────────────────────

  Future<void> _startRingtone() async {
    debugPrint('🔊 starting ringtone');
    await _audioPlayer.setReleaseMode(ReleaseMode.loop);
    await _audioPlayer.play(AssetSource('sounds/incoming_call_sound.mp3'));
    debugPrint('🔊 play result');
  }

  Future<void> _stopRingtone() async {
    await _audioPlayer.stop();
  }

  // ── Gig visibility rules (remote feature flag) ────────────────────────────

  // Admin-controlled flag. Unverified users are no longer gated from going
  // online, applying, accepting or posting gigs, so this now only affects
  // how they're labelled on profiles — "Provisional" while it's on,
  // "Unverified" otherwise (see profile_header.dart/user_profile_sheet.dart).
  // Live listener (not a one-time fetch) so a toggle takes effect for
  // already-open screens immediately, the same as _MaintenanceGate.
  void _listenToGigVisibilityRules() {
    _gigVisibilityRulesSubscription = FirebaseFirestore.instance
        .collection('general_config')
        .doc('gig_visibility_rules')
        .snapshots()
        .listen((snap) {
          final value = snap.data()?['allowGigAccessForUnverified'] == true;
          if (value != _allowGigAccessForUnverified) {
            _allowGigAccessForUnverified = value;
            notifyListeners();
          }
        });
  }

  // ── Incoming call listener ────────────────────────────────────────────────

  void _listenToIncomingCall(String? uid) {
    if (uid == null) return;
    _callSubscription?.cancel();

    _callSubscription = FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .snapshots()
        .listen((snap) {
          debugPrint('🔔 user doc snapshot received');
          if (!snap.exists) return;
          final data = snap.data();
          if (data == null) return;

          final newIsVerified = data['isVerified'] as String?;
          if (newIsVerified != _isVerified) {
            _isVerified = newIsVerified;
            notifyListeners();
          }

          final incomingCall = data['incomingCall'];
          debugPrint('📞 incomingCall: $incomingCall');

          // Stop ringtone and dismiss the notification if the call is gone or
          // no longer ringing (declined, answered elsewhere, timed out, or
          // the caller hung up) — otherwise it would sit there, ongoing and
          // unswipeable on Android, for a call that's no longer happening.
          if (incomingCall == null || incomingCall['status'] != 'ringing') {
            _stopRingtone();
            cancelIncomingCallNotification(_notifications);
            return;
          }

          final context = navigatorKey?.currentContext;
          debugPrint('🧭 navigatorKey context: $context');
          if (context == null) return;

          // Start ringtone
          _startRingtone();

          final isVideo = incomingCall['isVideo'] == true;

          WidgetsBinding.instance.addPostFrameCallback((_) {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => isVideo
                    ? IncomingVideoCallScreen(
                        callerId: incomingCall['callerId'] ?? '',
                        callerName: incomingCall['callerName'] ?? 'Unknown',
                        channelName: incomingCall['channelName'] ?? '',
                        token: incomingCall['token'] ?? '',
                      )
                    : IncomingCallScreen(
                        callerId: incomingCall['callerId'] ?? '',
                        callerName: incomingCall['callerName'] ?? 'Unknown',
                        channelName: incomingCall['channelName'] ?? '',
                        token: incomingCall['token'] ?? '',
                      ),
              ),
            ).then((_) => _stopRingtone());
          });
        });
  }
}
