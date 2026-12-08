import 'dart:io' show Platform;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Saves which app version a user is on, as `users/{uid}.app`:
/// `{ version: "3.0.12", build: 166, platform: "android" | "ios",
///    os: "Android 14", updatedAt }`.
///
/// The admin site (giggre-admin → Users) shows it per user and counts users
/// per version. Written only when the version (or account) changes on this
/// phone, so it costs one write per update, not one per launch. Owners may
/// write their own doc, so no Firestore rules change is needed.
class AppVersionReporter {
  AppVersionReporter._();

  static String? _doneFor; // "uid|version+build" reported in this process

  static Future<void> report(String uid) async {
    if (kIsWeb) return;
    try {
      final info = await PackageInfo.fromPlatform();
      final build = int.tryParse(info.buildNumber) ?? 0;
      final key = '$uid|${info.version}+$build';
      if (_doneFor == key) return;

      final prefs = await SharedPreferences.getInstance();
      const prefKey = 'app_version_reported';
      if (prefs.getString(prefKey) == key) {
        _doneFor = key;
        return;
      }

      final platform = Platform.isAndroid
          ? 'android'
          : Platform.isIOS
              ? 'ios'
              : Platform.operatingSystem;
      String os = '';
      try {
        final device = DeviceInfoPlugin();
        if (Platform.isAndroid) {
          os = 'Android ${(await device.androidInfo).version.release}';
        } else if (Platform.isIOS) {
          os = 'iOS ${(await device.iosInfo).systemVersion}';
        }
      } catch (_) {
        // The OS version is a nice-to-have; the app version still gets saved.
      }

      await FirebaseFirestore.instance.collection('users').doc(uid).update({
        'app': {
          'version': info.version,
          'build': build,
          'platform': platform,
          if (os.isNotEmpty) 'os': os,
          'updatedAt': FieldValue.serverTimestamp(),
        },
      });
      await prefs.setString(prefKey, key);
      _doneFor = key;
    } catch (e) {
      debugPrint('[AppVersionReporter] failed to save app version: $e');
    }
  }
}
