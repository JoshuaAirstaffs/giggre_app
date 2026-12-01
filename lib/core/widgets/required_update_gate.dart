import 'dart:async';
import 'dart:io' show Platform;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:in_app_update/in_app_update.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/app_colors.dart';

// ── Required update ─────────────────────────────────────────────────────────
//
// general_config/app_update { minVersion: "3.0.12", message?: "..." }
//
// When this app's version is below minVersion, the whole app is replaced by
// a full screen that only offers "Update now" — no way past it. Set it from
// the Firebase console (super admins only, see firestore.rules) AFTER the new
// version is live on both stores, so nobody is sent to a store that doesn't
// have it yet. Remove the field (or set it to "0.0.0") to turn it off.
//
// Versions are compared by name (3 parts), which is the same on iOS and
// Android. Optional updates still use the dismissible AppUpdateChecker.

const _iosStoreUrl = 'https://apps.apple.com/app/id6806056370';

/// -1 / 0 / 1 for "3.0.9" vs "3.0.12" style versions (build suffix ignored).
int compareVersions(String a, String b) {
  List<int> parts(String v) => v
      .split('+')
      .first
      .split('.')
      .map((p) => int.tryParse(p.trim()) ?? 0)
      .toList();
  final x = parts(a), y = parts(b);
  for (var i = 0; i < 3; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d.sign;
  }
  return 0;
}

class RequiredUpdateGate extends StatefulWidget {
  final Widget child;
  const RequiredUpdateGate({super.key, required this.child});

  @override
  State<RequiredUpdateGate> createState() => _RequiredUpdateGateState();
}

class _RequiredUpdateGateState extends State<RequiredUpdateGate> {
  String? _current;
  String? _minVersion;
  String? _message;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    if (kIsWeb) return;
    PackageInfo.fromPlatform().then((info) {
      if (mounted) setState(() => _current = info.version);
    });
    // The app runs normally until the config says otherwise (offline, no
    // doc, or a read error never blocks anyone).
    _sub = FirebaseFirestore.instance
        .collection('general_config')
        .doc('app_update')
        .snapshots()
        .listen((snap) {
      final d = snap.data();
      if (!mounted) return;
      setState(() {
        _minVersion = (d?['minVersion'] as String?)?.trim();
        _message = (d?['message'] as String?)?.trim();
      });
    }, onError: (_) {});
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  bool get _required {
    final cur = _current, min = _minVersion;
    if (cur == null || min == null || min.isEmpty) return false;
    return compareVersions(cur, min) < 0;
  }

  @override
  Widget build(BuildContext context) {
    if (!_required) return widget.child;
    return RequiredUpdateScreen(
      currentVersion: _current!,
      message: (_message?.isNotEmpty ?? false) ? _message! : null,
    );
  }
}

class RequiredUpdateScreen extends StatefulWidget {
  final String currentVersion;
  final String? message;
  const RequiredUpdateScreen({
    super.key,
    required this.currentVersion,
    this.message,
  });

  @override
  State<RequiredUpdateScreen> createState() => _RequiredUpdateScreenState();
}

class _RequiredUpdateScreenState extends State<RequiredUpdateScreen> {
  bool _opening = false;

  Future<void> _update() async {
    setState(() => _opening = true);
    try {
      if (Platform.isAndroid) {
        // Play's own update sheet when the app came from Play; otherwise
        // (sideloaded / test builds) the store page.
        try {
          final info = await InAppUpdate.checkForUpdate();
          if (info.updateAvailability == UpdateAvailability.updateAvailable &&
              info.immediateUpdateAllowed) {
            await InAppUpdate.performImmediateUpdate();
            return;
          }
        } catch (_) {}
        final pkg = (await PackageInfo.fromPlatform()).packageName;
        await launchUrl(
          Uri.parse('https://play.google.com/store/apps/details?id=$pkg'),
          mode: LaunchMode.externalApplication,
        );
      } else {
        await launchUrl(
          Uri.parse(_iosStoreUrl),
          mode: LaunchMode.externalApplication,
        );
      }
    } catch (e) {
      debugPrint('[RequiredUpdate] open store failed: $e');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final storeName = Platform.isIOS ? 'App Store' : 'Google Play';
    // Light status-bar icons: the screen is always dark.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 88,
                    height: 88,
                    decoration: BoxDecoration(
                      color: kGold.withValues(alpha: 0.14),
                      shape: BoxShape.circle,
                      border: Border.all(color: kGold.withValues(alpha: 0.45), width: 1.5),
                    ),
                    child: const Icon(Icons.system_update_rounded, color: kGold, size: 42),
                  ),
                  const SizedBox(height: 24),
                  const Text(
                    'Update required',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    widget.message ??
                        'This version of Giggre is no longer supported. Update to the latest version to keep posting and working gigs.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: kSubOnDark, fontSize: 15, height: 1.45),
                  ),
                  const SizedBox(height: 28),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: FilledButton.icon(
                      onPressed: _opening ? null : _update,
                      style: FilledButton.styleFrom(
                        backgroundColor: kGold,
                        foregroundColor: const Color(0xFF1A1200),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                      icon: _opening
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF1A1200)),
                            )
                          : const Icon(Icons.download_rounded),
                      label: Text('Update on $storeName'),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'You have version ${widget.currentVersion}',
                    style: const TextStyle(color: kSubOnDark, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
    );
  }
}
