import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart' as ph;
import '../../../../core/theme/app_colors.dart';
import 'worker_widgets.dart';

enum _Check { checking, ok, off }

/// "Phone setup" checklist on the Settings screen: notifications, the push
/// connection (this phone's FCM token is on the user's doc, which is what
/// functions/src/push.ts sends to), location services and location access.
/// Each failing row has a Fix button; everything re-checks when the user
/// comes back from the system settings.
class DeviceChecklist extends StatefulWidget {
  const DeviceChecklist({super.key});

  @override
  State<DeviceChecklist> createState() => _DeviceChecklistState();
}

class _DeviceChecklistState extends State<DeviceChecklist>
    with WidgetsBindingObserver {
  _Check _notif = _Check.checking;
  bool _notifAskable = false; // never asked yet, so the system prompt works
  _Check _push = _Check.checking;
  String? _pushError;
  _Check _gps = _Check.checking;
  _Check _location = _Check.checking;
  bool _locationAskable = false;
  bool _fixing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkAll();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkAll();
  }

  Future<void> _checkAll() async {
    await Future.wait([_checkNotif(), _checkLocation()]);
    await _checkPush();
  }

  Future<void> _checkNotif() async {
    final s = await FirebaseMessaging.instance.getNotificationSettings();
    final status = s.authorizationStatus;
    if (!mounted) return;
    setState(() {
      _notif = status == AuthorizationStatus.authorized ||
              status == AuthorizationStatus.provisional
          ? _Check.ok
          : _Check.off;
      _notifAskable = status == AuthorizationStatus.notDetermined;
    });
  }

  Future<void> _checkLocation() async {
    final gpsOn = await Geolocator.isLocationServiceEnabled();
    final perm = await Geolocator.checkPermission();
    if (!mounted) return;
    setState(() {
      _gps = gpsOn ? _Check.ok : _Check.off;
      _location = perm == LocationPermission.always ||
              perm == LocationPermission.whileInUse
          ? _Check.ok
          : _Check.off;
      _locationAskable = perm == LocationPermission.denied;
    });
  }

  /// Fetches this phone's push token and checks it's saved on the account.
  /// [save] also writes it when it's missing (the Fix button).
  Future<void> _checkPush({bool save = false}) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    if (mounted) setState(() => _push = _Check.checking);
    String? token;
    String? error;
    try {
      token = await FirebaseMessaging.instance
          .getToken()
          .timeout(const Duration(seconds: 20));
    } catch (e) {
      error = 'Couldn\'t get a push token: $e';
    }
    var saved = false;
    if (token != null) {
      try {
        final ref = FirebaseFirestore.instance.collection('users').doc(uid);
        if (save) {
          await ref.update({
            'fcmTokens': FieldValue.arrayUnion([token]),
          });
        }
        final doc = await ref.get(const GetOptions(source: Source.server));
        final tokens = List<String>.from(doc.data()?['fcmTokens'] ?? []);
        saved = tokens.contains(token);
        if (!saved) error = 'This phone isn\'t connected to your account yet.';
      } catch (e) {
        error = 'Couldn\'t save the push token: $e';
      }
    } else {
      error ??= 'No push token from this phone.';
    }
    debugPrint('[DeviceChecklist] push saved=$saved error=$error');
    if (!mounted) return;
    setState(() {
      _push = saved ? _Check.ok : _Check.off;
      _pushError = saved ? null : error;
    });
  }

  Future<void> _run(Future<void> Function() fix) async {
    if (_fixing) return;
    setState(() => _fixing = true);
    try {
      await fix();
    } finally {
      if (mounted) setState(() => _fixing = false);
      await _checkAll();
    }
  }

  Future<void> _fixNotif() => _run(() async {
        if (_notifAskable) {
          await FirebaseMessaging.instance.requestPermission(
              alert: true, badge: true, sound: true);
        } else {
          await ph.openAppSettings();
        }
      });

  Future<void> _fixPush() async {
    await _run(() => _checkPush(save: true));
    final err = _pushError;
    if (!mounted || _push != _Check.off || err == null) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Push connection failed',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        content: SelectableText(err,
            style: const TextStyle(fontSize: 13, height: 1.4)),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: err));
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Error copied')));
            },
            child: const Text('Copy'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _fixGps() => _run(() async {
        await Geolocator.openLocationSettings();
      });

  Future<void> _fixLocation() => _run(() async {
        if (_locationAskable) {
          await Geolocator.requestPermission();
        } else {
          await Geolocator.openAppSettings();
        }
      });

  @override
  Widget build(BuildContext context) {
    return MenuCard(children: [
      _row(
        icon: Icons.notifications_active_outlined,
        label: 'Notifications',
        okText: 'Allowed',
        offText: 'Turn on to get gig offers, messages and updates.',
        state: _notif,
        onFix: _fixNotif,
      ),
      const WorkerDivider(),
      _row(
        icon: Icons.cloud_sync_outlined,
        label: 'Push connection',
        okText: 'This phone receives your notifications',
        offText: _notif == _Check.off
            ? 'Turn on notifications first.'
            : (_pushError ?? 'Not connected.'),
        state: _push,
        onFix: _notif == _Check.off ? _fixNotif : _fixPush,
        fixLabel: _notif == _Check.off ? 'Fix' : 'Connect',
      ),
      const WorkerDivider(),
      _row(
        icon: Icons.gps_fixed_rounded,
        label: 'Location services',
        okText: 'On',
        offText: 'Your phone\'s location is off. Turn it on to see nearby gigs.',
        state: _gps,
        onFix: _fixGps,
      ),
      const WorkerDivider(),
      _row(
        icon: Icons.location_on_outlined,
        label: 'Location access',
        okText: 'Allowed',
        offText: 'Giggre can\'t use your location. Allow it to see nearby gigs.',
        state: _location,
        onFix: _fixLocation,
      ),
    ]);
  }

  Widget _row({
    required IconData icon,
    required String label,
    required String okText,
    required String offText,
    required _Check state,
    required VoidCallback onFix,
    String fixLabel = 'Fix',
  }) {
    const green = Color(0xFF16A34A);
    const red = Color(0xFFDC2626);
    final Widget trailing = switch (state) {
      _Check.checking => const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      _Check.ok =>
        const Icon(Icons.check_circle_rounded, color: green, size: 22),
      _Check.off => TextButton(
          onPressed: _fixing ? null : onFix,
          style: TextButton.styleFrom(
            foregroundColor: red,
            backgroundColor: red.withValues(alpha: 0.08),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            minimumSize: const Size(0, 32),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8)),
          ),
          child: Text(fixLabel,
              style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
    };
    return MenuRow(
      icon: icon,
      iconColor: state == _Check.off ? red : kBlue,
      label: label,
      subtitle: switch (state) {
        _Check.checking => 'Checking…',
        _Check.ok => okText,
        _Check.off => offText,
      },
      onTap: state == _Check.off && !_fixing ? onFix : () {},
      showArrow: false,
      trailing: trailing,
    );
  }
}
