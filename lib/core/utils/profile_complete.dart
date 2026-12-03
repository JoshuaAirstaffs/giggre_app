// Whether a users/{uid} doc is a finished sign-up (vs. an Auth account whose
// profile write never landed, e.g. Google sign-up interrupted mid-way).
//
// Phone used to be the marker, but it's optional now: every sign-up path
// also saves legalAgeConfirmed, so either one means the profile was written.
// (Accounts from before legalAgeConfirmed existed all have a phone.)
bool isProfileComplete(Map<String, dynamic>? data) {
  if (data == null) return false;
  if (data['legalAgeConfirmed'] == true) return true;
  final phone = data['phone'];
  return phone is String && phone.isNotEmpty;
}
