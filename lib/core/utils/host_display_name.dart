import 'package:cloud_firestore/cloud_firestore.dart';

// The name a host goes by on their gigs: their Business Name (profile,
// users/{uid}.company) when they filled it in, otherwise their full name.
// Saved on each gig as `hostName` when it's posted.

String hostDisplayName(Map<String, dynamic>? user, {String fallback = ''}) {
  final company = (user?['company'] as String?)?.trim() ?? '';
  if (company.isNotEmpty) return company;
  final name = (user?['name'] as String?)?.trim() ?? '';
  return name.isNotEmpty ? name : fallback;
}

/// Reads the host's profile; on any error keeps [fallback] (their full name
/// as the app already knows it) so posting never fails over this.
Future<String> fetchHostDisplayName(String uid, {String fallback = ''}) async {
  try {
    final doc =
        await FirebaseFirestore.instance.collection('users').doc(uid).get();
    return hostDisplayName(doc.data(), fallback: fallback);
  } catch (_) {
    return fallback;
  }
}
