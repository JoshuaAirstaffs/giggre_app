import { onCall, HttpsError } from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import { firestoreTriggerRegion } from "./region";

// ── Referral code entered AFTER sign-up ─────────────────────────────────────
// Google / Apple sign-up goes straight to Home (no profile form), so a code a
// friend gave them is entered later: the Home card or My Referral
// (lib/features/referrals/referral_code_prompt.dart). Done here, not by the
// client, so the rules hold: only within APPLY_WINDOW of joining, only once,
// never your own code, never someone you referred.
//
// Writes the same two things sign-up does (users/{uid}.referredBy +
// referrals.referredByUID/Name, and users/{referrer}/referrals_list/{uid});
// onReferralJoined then recounts the referrer's counters.

const APPLY_WINDOW_MS = 7 * 24 * 60 * 60 * 1000;
const STATUSES = ["unverified", "pending", "verified", "cancelled", "rejected"];

export const applyReferralCode = onCall(
  { region: firestoreTriggerRegion(), maxInstances: 20 },
  async (request) => {
    const uid = request.auth?.uid;
    if (!uid) throw new HttpsError("unauthenticated", "Please sign in again.");
    const code = String((request.data ?? {}).code ?? "").trim().toUpperCase();
    if (!/^[A-Z0-9]{8}$/.test(code)) {
      throw new HttpsError("invalid-argument", "Referral code must be 8 characters (e.g. GX82KL19).");
    }

    const db = admin.firestore();
    const found = await db.collection("users").where("referrals.referral_code", "==", code).limit(1).get();
    if (found.empty) throw new HttpsError("not-found", "Invalid referral code. Please check and try again.");
    const referrerRef = found.docs[0].ref;
    if (referrerRef.id === uid) throw new HttpsError("failed-precondition", "You can't use your own referral code.");

    const userRef = db.collection("users").doc(uid);
    const referrerName = await db.runTransaction(async (tx) => {
      const [userSnap, referrerSnap] = await Promise.all([tx.get(userRef), tx.get(referrerRef)]);
      const user = userSnap.data();
      const referrer = referrerSnap.data();
      if (!user) throw new HttpsError("not-found", "Your profile isn't set up yet.");
      if (!referrer) throw new HttpsError("not-found", "Invalid referral code. Please check and try again.");
      if (user.referredBy) throw new HttpsError("already-exists", "You've already used a referral code.");
      const created = user.createdAt instanceof admin.firestore.Timestamp ? user.createdAt.toMillis() : 0;
      if (!created || Date.now() - created > APPLY_WINDOW_MS) {
        throw new HttpsError("deadline-exceeded", "Referral codes can only be added in your first 7 days.");
      }
      if (referrer.referredBy === uid) {
        throw new HttpsError("failed-precondition", "You can't use the code of someone you referred.");
      }

      const name = typeof referrer.name === "string" && referrer.name ? referrer.name : "User";
      const status = STATUSES.includes(user.isVerified) ? user.isVerified : "unverified";
      tx.update(userRef, {
        "referredBy": referrerRef.id,
        "referrals.referredByUID": referrerRef.id,
        "referrals.referredByName": name,
        "referralCodeAppliedAt": admin.firestore.FieldValue.serverTimestamp(),
      });
      tx.set(referrerRef.collection("referrals_list").doc(uid), {
        name: typeof user.name === "string" ? user.name : "",
        email: typeof user.email === "string" ? user.email : "",
        joined_at: user.createdAt ?? admin.firestore.FieldValue.serverTimestamp(),
        referral_code_used: code,
        isVerified: status,
      });
      return name;
    });

    return { ok: true, referrerName };
  },
);
