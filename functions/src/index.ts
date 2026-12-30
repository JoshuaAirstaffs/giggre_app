import { setGlobalOptions } from "firebase-functions/v2";
import {
  onDocumentCreated,
  onDocumentUpdated,
  onDocumentWritten,
} from "firebase-functions/v2/firestore";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { onCall, onRequest, HttpsError } from "firebase-functions/v2/https";
import { defineSecret } from "firebase-functions/params";
import * as admin from "firebase-admin";
import { RtcTokenBuilder, RtcRole } from "agora-token";
import {
  sendPushToUser,
  sendIncomingCallPush,
  sendCancelIncomingCallPush,
  broadcastToAllUsers,
} from "./push";
import { containsBlockedTerm, logAutoModeration } from "./wordFilter";
import { firestoreTriggerRegion, isDevProject } from "./region";

admin.initializeApp();

// Resolved per project: dev's database is asia-east2 and prod's is nam5, and
// a Firestore document trigger must sit in a region compatible with the
// database it watches. This was hardcoded to asia-east2, which is correct for
// dev and silently wrong for prod — the 20 document triggers below inherit it.
// maxInstances: most copies of one function running at once (a cost cap).
// Sized for ~500 users active together — see the per-file OPTS for overrides.
setGlobalOptions({ region: firestoreTriggerRegion(), maxInstances: 100 });

// Every user doc in the dev Firebase project belongs to a closed-testing
// tester by definition, so tester-broadcast tooling below needs no per-user
// filtering — it just no-ops outside that project. isDevProject lives in
// ./region alongside the trigger-region logic that shares its project check.

// Shared secret checked against the x-release-secret header on
// publishVersionAnnouncement, so only trusted deploy tooling can trigger a
// tester-wide broadcast. Set via:
//   firebase functions:secrets:set RELEASE_ANNOUNCE_SECRET --project dev
// Only defined for the dev project — defineSecret() registers the param with
// the deploy-time discovery step regardless of whether any exported function
// ends up referencing it, so calling it unconditionally would make every
// prod deploy require RELEASE_ANNOUNCE_SECRET to exist in prod's Secret
// Manager even though publishVersionAnnouncement itself never deploys there.
const releaseAnnounceSecret = isDevProject()
  ? defineSecret("RELEASE_ANNOUNCE_SECRET")
  : undefined;

// ── Chat messages ───────────────────────────────────────────────────────────
// Mirrors the participant/support-room resolution the client used to do in
// CurrentUserProvider._listenToGigChatMessages.
export const onChatMessageCreated = onDocumentCreated(
  "chat_rooms/{roomId}/messages/{messageId}",
  async (event) => {
    const msg = event.data?.data();
    if (!msg) return;
    const senderId = msg.senderId as string | undefined;
    if (!senderId) return;

    const { roomId } = event.params;
    const roomSnap = await admin
      .firestore()
      .collection("chat_rooms")
      .doc(roomId)
      .get();
    const room = roomSnap.data();
    if (!room) return;

    const participants: string[] = room.participants ?? [];
    const isSupport = room.isSupport === true;

    // A pending message request (directMessages.ts) lands silently in the
    // recipient's Requests until they accept it.
    const pendingFor =
      room.requestStatus === "pending" ? (room.requestTo as string) : null;
    const recipients = (
      participants.length
        ? participants.filter((p) => p !== senderId)
        : isSupport && room.userId && room.userId !== senderId
        ? [room.userId as string]
        : []
    ).filter((uid) => uid !== pendingFor);
    if (!recipients.length) return;

    const gigId = (room.gigId as string) ?? "";
    const createdByUid = (room.createdByUid as string) ?? "";
    const createdByName = (room.createdByName as string) ?? "";
    const sendTo = (room.sendTo as string) ?? "Someone";
    const senderName =
      senderId === createdByUid && createdByName ? createdByName : sendTo;
    const text = (msg.text as string) || "New message";

    await Promise.all(
      recipients.map((uid) =>
        sendPushToUser(uid, {
          title: senderName,
          body: text,
          channelId: "gig_chat_v2",
          data: {
            type: "chat_message",
            roomId,
            gigId,
            peerUid: senderId,
            peerName: senderName,
          },
        })
      )
    );
  }
);

// ── Nearby workers (open gig posted) ────────────────────────────────────────
// Mirrors the Haversine distance calc already used client-side in
// quick_gig_matching_service.dart, so "nearby" means the same thing here as
// it does for quick-gig auto-dispatch matching.
const NEARBY_WORKER_RADIUS_KM = 10;
// A worker gets at most one "New Gig Nearby" push per window, however many
// gigs are posted near them — 40 hosts posting at once is one alert, not 40.
// The app's gig list shows every new gig anyway; the push is only a nudge.
const NEARBY_PUSH_COOLDOWN_MS = 15 * 60 * 1000;

/**
 * Claims this worker's nearby-gig push slot. Returns true (and stamps the
 * time) only if they haven't had one within NEARBY_PUSH_COOLDOWN_MS. A
 * transaction, so simultaneous gig posts can't both claim it. Kept in its
 * own collection (server-only; no client rules) rather than on users/{uid},
 * so it doesn't wake every listener on the user doc.
 */
async function claimNearbyPushSlot(uid: string): Promise<boolean> {
  const db = admin.firestore();
  const ref = db.collection("nearby_push_state").doc(uid);
  try {
    return await db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      const last = snap.get("lastSentAt") as
        | admin.firestore.Timestamp
        | undefined;
      if (last && Date.now() - last.toMillis() < NEARBY_PUSH_COOLDOWN_MS) {
        return false;
      }
      tx.set(ref, { lastSentAt: admin.firestore.Timestamp.now() });
      return true;
    });
  } catch (e) {
    // Heavy contention on one worker's slot means other gigs are claiming
    // it right now — one of them will notify, so skipping is correct.
    console.warn("nearby push slot claim failed; skipping", uid, String(e));
    return false;
  }
}

function distanceKm(
  a: admin.firestore.GeoPoint,
  b: admin.firestore.GeoPoint
): number {
  const R = 6371;
  const lat1 = (a.latitude * Math.PI) / 180;
  const lat2 = (b.latitude * Math.PI) / 180;
  const dLat = ((b.latitude - a.latitude) * Math.PI) / 180;
  const dLon = ((b.longitude - a.longitude) * Math.PI) / 180;
  const h =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(lat1) * Math.cos(lat2) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.atan2(Math.sqrt(h), Math.sqrt(1 - h));
}

// A worker's real skill set lives in skillsXP's keys (what the client calls
// _skills — see gig_worker_screen.dart), not the legacy/unused `skills`
// array field. Matching is case/whitespace-insensitive, same as the client's
// own _matchesSkill helper in gig_map_section.dart.
function hasMatchingSkill(
  requiredSkills: string[],
  workerSkillsXP: Record<string, unknown> | undefined
): boolean {
  if (!requiredSkills.length) return true;
  const workerSkills = Object.keys(workerSkillsXP ?? {}).map((s) =>
    s.toLowerCase().trim()
  );
  return requiredSkills.some((s) => workerSkills.includes(s.toLowerCase().trim()));
}

export const onOpenGigPosted = onDocumentCreated(
  "open_gigs/{gigId}",
  async (event) => {
    const gig = event.data?.data();
    if (!gig) return;
    const gigLocation = gig.location as admin.firestore.GeoPoint | undefined;
    if (!gigLocation) return;

    const hostId = gig.hostId as string | undefined;
    const requiredSkills = (gig.requiredSkills as string[] | undefined) ?? [];

    // Only workers who've marked themselves available get pinged, matching
    // the same filter quick-gig auto-dispatch already uses.
    const workersSnap = await admin
      .firestore()
      .collection("users")
      .where("availableForGigs", "==", true)
      .get();

    const nearbyWorkerIds = workersSnap.docs
      .filter((doc) => doc.id !== hostId)
      .filter((doc) => {
        const data = doc.data();
        const geo = data.location as admin.firestore.GeoPoint | undefined;
        if (!geo || distanceKm(gigLocation, geo) > NEARBY_WORKER_RADIUS_KM) {
          return false;
        }
        return hasMatchingSkill(requiredSkills, data.skillsXP);
      })
      .map((doc) => doc.id);

    await Promise.all(
      nearbyWorkerIds.map(async (uid) => {
        if (!(await claimNearbyPushSlot(uid))) return;
        await sendPushToUser(uid, {
          title: "New Gig Nearby",
          body: "A new gig matches your skills. Check it out!",
          channelId: "nearby_gigs_v2",
          collapseKey: "nearby_gig",
          data: { type: "nearby_gig", gigId: event.params.gigId },
        });
      })
    );
  }
);

// ── New applicant (host side) ───────────────────────────────────────────────
export const onApplicantNotificationCreated = onDocumentCreated(
  "notifications/{notifId}",
  async (event) => {
    const data = event.data?.data();
    if (!data || data.category !== "new_applicant") return;
    const hostUid = data.userId as string | undefined;
    if (!hostUid) return;

    const workerName = (data.workerName as string) ?? "Someone";
    const gigTitle = (data.gigTitle as string) ?? "your gig";
    const gigId = (data.gigId as string) ?? "";

    await sendPushToUser(hostUid, {
      title: "New Application",
      body: `${workerName} applied to your gig "${gigTitle}"`,
      channelId: "gig_applications_v4",
      data: { type: "new_applicant", gigId },
    });
  }
);

// ── Gig offer (worker side) ─────────────────────────────────────────────────
export const onGigOfferCreated = onDocumentCreated(
  "offered_gigs/{gigId}",
  async (event) => {
    const data = event.data?.data();
    if (!data || data.status !== "offered") return;
    const workerId = data.workerId as string | undefined;
    if (!workerId) return;

    const hostName = (data.hostName as string) ?? "A host";
    const gigTitle = (data.title as string) ?? "a gig";

    await sendPushToUser(workerId, {
      title: "New Gig Offer",
      body: `${hostName} offered you the gig "${gigTitle}"`,
      channelId: "gig_offers_v3",
      data: { type: "gig_offered", gigId: event.params.gigId },
    });
  }
);

// ── Support ticket status change ────────────────────────────────────────────
export const onTicketUpdated = onDocumentUpdated(
  "support_tickets/{ticketId}",
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;
    if (before.status === after.status) return;

    const uid = after.userId as string | undefined;
    if (!uid) return;

    await sendPushToUser(uid, {
      title: "Ticket Updated",
      body: `Your ticket "${after.subject}" is now ${after.status}`,
      channelId: "ticket_updates_v2",
      data: { type: "ticket_updated" },
    });
  }
);

// ── Verification status (admin decision) ────────────────────────────────────
// Fires when an admin approves/rejects a user's verification request in
// Firestore (users/{uid}.isVerified). Ignores the 'pending'/'unverified'
// transitions the user themselves triggers from VerificationScreen.
export const onVerificationStatusChanged = onDocumentUpdated(
  "users/{uid}",
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;

    const uid = event.params.uid;

    // Vehicle review (giggre-admin's Vehicles page sets vehicle.status).
    // The admin page also writes the in-app notifications doc, so this only
    // sends the push. Workers saving their vehicle set it to 'pending',
    // which is skipped. Handled here, not in its own users/{uid} trigger, so
    // user updates don't run two functions.
    const prevVehicle = before.vehicle?.status as string | undefined;
    const newVehicle = after.vehicle?.status as string | undefined;
    if (prevVehicle !== newVehicle &&
        (newVehicle === "approved" || newVehicle === "rejected")) {
      const ok = newVehicle === "approved";
      const remarks = (after.vehicle?.remarks as string | undefined)?.trim();
      await sendPushToUser(uid, {
        title: ok ? "Vehicle Approved" : "Vehicle Not Approved",
        body: ok
          ? "Your vehicle has been approved. You're all set for delivery gigs."
          : `${remarks ? `Reason: ${remarks}. ` : ""}Update it from Profile → My Vehicle to take delivery gigs again.`,
        channelId: "vehicle_status_v1",
        data: { type: "vehicle_status", status: newVehicle },
      });
    }

    const prevStatus = before.isVerified as string | undefined;
    const newStatus = after.isVerified as string | undefined;
    if (prevStatus === newStatus) return;
    if (newStatus !== "verified" && newStatus !== "rejected") return;

    const isApproved = newStatus === "verified";
    await sendPushToUser(uid, {
      title: isApproved ? "Verification Approved" : "Verification Rejected",
      body: isApproved
        ? "You're verified! You can now take on gigs that require it."
        : "Your verification request was rejected. Please review and resubmit your documents.",
      channelId: "verification_status_v1",
      data: { type: "verification_status", status: newStatus },
    });
  }
);

// ── Skill request decision (admin decision) ─────────────────────────────────
// Fires when an admin approves/rejects a worker's skill_requests doc
// (see SkillRequestForm._submit). Ignores the initial create ('pending').
export const onSkillRequestStatusChanged = onDocumentUpdated(
  "skill_requests/{requestId}",
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;

    const prevStatus = before.status as string | undefined;
    const newStatus = after.status as string | undefined;
    if (prevStatus === newStatus) return;
    if (newStatus !== "approved" && newStatus !== "rejected") return;

    const uid = after.userId as string | undefined;
    if (!uid) return;

    const skillName = (after.skillName as string) || "your skill";
    const isApproved = newStatus === "approved";
    const message = isApproved
      ? `Your request to add "${skillName}" has been approved.`
      : `Your request to add "${skillName}" was rejected. Check the remarks in your Toolchest.`;

    await Promise.all([
      sendPushToUser(uid, {
        title: isApproved ? "Skill Request Approved" : "Skill Request Rejected",
        body: message,
        channelId: "skill_request_status_v1",
        data: { type: "skill_request_status", status: newStatus },
      }),
      // Surfaced in WorkerNotificationsSheet's activity list (reads
      // notifications where userId == uid && category == 'skill_request').
      admin.firestore().collection("notifications").add({
        userId: uid,
        category: "skill_request",
        request_status: newStatus,
        message,
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
      }),
    ]);
  }
);

// ── New verification request (admin notification) ──────────────────────────
// verification_requests/{uid} is one doc per user (VerificationScreen
// _submit sets it with merge), so a first submission and a resubmission after
// a rejection / cancel are both "status became pending". Drops an entry in
// giggre-admin's notification bell for admins with the Verification module.
export const onVerificationRequestSubmitted = onDocumentWritten(
  "verification_requests/{uid}",
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!after || after.status !== "pending" || before?.status === "pending") return;
    // giggre-admin's Undo puts a reviewed request back to pending and stamps
    // reviewUndoneAt; that isn't a new submission, so no bell.
    const undone = after.reviewUndoneAt as admin.firestore.Timestamp | undefined;
    const undoneBefore = before?.reviewUndoneAt as admin.firestore.Timestamp | undefined;
    if (undone && !(undoneBefore && undone.isEqual(undoneBefore))) return;
    const name = (after.name as string) || (after.email as string) || "A user";
    const attempt = Number(after.attemptCount) || 1;
    try {
      await admin.firestore().collection("admin_notifications").add({
        type: "verification_request",
        requiredPermission: "verification",
        title: attempt > 1 ? "Verification resubmitted" : "New verification request",
        message: `${name} submitted their ID for verification${attempt > 1 ? ` (attempt ${attempt})` : ""}. Review it in Verification.`,
        link: "/verification",
        sourceCollection: "verification_requests",
        sourceId: event.params.uid,
        meta: { userId: after.userId ?? event.params.uid, name: after.name || null, email: after.email || null },
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
        readBy: {},
      });
    } catch (err) {
      console.error("[onVerificationRequestSubmitted] admin notification failed", err);
    }
  }
);

// ── New skill request (admin notification) ─────────────────────────────────
// Fires when a worker submits a skill_requests doc (SkillRequestForm._submit)
// and drops an entry in giggre-admin's notification bell for admins with
// the User Skills module ("library-gsin").
export const onSkillRequestCreated = onDocumentCreated(
  "skill_requests/{requestId}",
  async (event) => {
    const data = event.data?.data();
    if (!data) return;
    const name = (data.userName as string) || (data.userEmail as string) || "A worker";
    const skill = (data.skillName as string) || "a skill";
    const category = data.skillCategory ? ` (${data.skillCategory})` : "";
    try {
      await admin.firestore().collection("admin_notifications").add({
        type: "skill_request",
        requiredPermission: "library-gsin",
        title: "New skill request",
        message: `${name} requested to add "${skill}"${category}. Review it in User Skills.`,
        link: "/user-skills?tab=requests",
        sourceCollection: "skill_requests",
        sourceId: event.params.requestId,
        meta: { userId: data.userId ?? null, name: data.userName ?? null, email: data.userEmail ?? null },
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
        readBy: {},
      });
    } catch (err) {
      console.error("[onSkillRequestCreated] admin notification failed", err);
    }
  }
);

// ── Worker progress milestones (host side) ──────────────────────────────────
// Fires when arrivedAt / workStartedAt / workCompletedAt transitions from
// unset to set, across all three gig collections.
type Milestone = [field: string, title: (n: string) => string, body: (n: string, t: string) => string];
const PROGRESS_MILESTONES: Milestone[] = [
  ["arrivedAt", (n) => `${n} Has Arrived`, (n, t) => `${n} is ready to start "${t}"`],
  ["workStartedAt", (n) => `${n} Started Working`, (n, t) => `${n} is working on "${t}"`],
  ["workCompletedAt", (n) => `${n} Completed the Task`, (n, t) => `${n} finished "${t}" and is awaiting your confirmation`],
];

// Pick-up → drop-off gigs (gig has a dropoffLocation, see the app's
// gig_route.dart): the same three fields mean "at the pick-up", "picked up,
// delivering" and "delivered". On a receiver-pays delivery
// (deliveryPayer: 'receiver') the worker confirms the receiver's cash
// themselves, so the host also hears when that happens (paymentConfirmedAt
// on a doc the host approved with paidBy: 'receiver').
function deliveryMilestones(receiverPays: boolean, receiverName: string): Milestone[] {
  const receiver = receiverName || "The receiver";
  return [
    // Stamped once by the worker's app within 40 m (working_ui.dart, _checkNearAlert).
    ["nearPickupAt", (n) => `${n} Is Almost at the Pick-up`, (n, t) => `${n} is less than 40 m from the pick-up for "${t}".`],
    ["nearDropoffAt", (n) => `${n} Is Almost at the Drop-off`, (n, t) => `${n} is less than 40 m from the drop-off with "${t}".`],
    ["arrivedAt", (n) => `${n} Is at the Pick-up`, (n, t) => `${n} reached the pick-up for "${t}" and is collecting the item.`],
    ["workStartedAt", (n) => `${n} Picked Up Your Item`, (n, t) => `${n} is on the way to the drop-off with "${t}".`],
    [
      "workCompletedAt",
      () => "Item Delivered!",
      (n, t) => receiverPays
        ? `${n} delivered "${t}". Check the drop-off photo and confirm the delivery.`
        : `${n} delivered "${t}". Check the drop-off photo, then pay ${n}.`,
    ],
    ...(receiverPays
      ? [[
        "paymentConfirmedAt",
        () => "Delivery Complete",
        (n: string, t: string) => `${receiver} paid ${n} for "${t}". The gig is complete.`,
      ] as Milestone]
      : []),
  ];
}

/** Which messages apply to this gig (delivery wording when it has a drop-off). */
function milestonesFor(gig: FirebaseFirestore.DocumentData | undefined, progressDoc: FirebaseFirestore.DocumentData): Milestone[] {
  if (!gig?.dropoffLocation) return PROGRESS_MILESTONES;
  const receiverPays = gig.deliveryPayer === "receiver";
  const list = deliveryMilestones(receiverPays, (gig.receiverName as string) ?? "");
  // The "receiver paid" push only for a completion the host approved as
  // receiver-pays (gig_detail_sheet.dart writes paidBy on that doc).
  return list.filter(([field]) => field !== "paymentConfirmedAt" || progressDoc.paidBy === "receiver");
}

function makeWorkerProgressTrigger(collection: string) {
  return onDocumentUpdated(`${collection}/{gigId}`, async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;

    const hostId = after.hostId as string | undefined;
    if (!hostId) return;

    const workerName =
      (after.assignedWorkerName as string) ??
      (after.workerName as string) ??
      "Your worker";
    const gigTitle = (after.title as string) ?? "your gig";

    for (const [field, title, body] of milestonesFor(after, after)) {
      if (!before[field] && after[field]) {
        await sendPushToUser(hostId, {
          title: title(workerName),
          body: body(workerName, gigTitle),
          channelId: "gig_worker_progress_v3",
          data: { type: "worker_progress", gigId: event.params.gigId },
        });
      }
    }
  });
}

export const onQuickGigProgress = makeWorkerProgressTrigger("quick_gigs");
export const onOpenGigProgress = makeWorkerProgressTrigger("open_gigs");
export const onOfferedGigProgress = makeWorkerProgressTrigger("offered_gigs");

// ── Worker progress milestones — multi-worker gigs ──────────────────────────
// Multi-worker gigs record each worker's arrivedAt/workStartedAt/
// workCompletedAt on their own `workers/{workerId}` subcollection doc instead
// of the parent gig doc, so the trigger above never fires for them. This is
// the subcollection equivalent — one push per worker's own milestone.
function makeWorkerProgressSlotTrigger(collection: string) {
  return onDocumentUpdated(
    `${collection}/{gigId}/workers/{workerId}`,
    async (event) => {
      const before = event.data?.before.data();
      const after = event.data?.after.data();
      if (!before || !after) return;

      const hostId = after.hostId as string | undefined;
      if (!hostId) return;

      const workerName = (after.workerName as string) ?? "Your worker";
      let gigTitle = "your gig";
      let gig: FirebaseFirestore.DocumentData | undefined;
      try {
        const gigSnap = await admin
          .firestore()
          .collection(collection)
          .doc(event.params.gigId)
          .get();
        gig = gigSnap.data();
        gigTitle = (gig?.title as string) ?? gigTitle;
      } catch {
        // Best-effort — notification still fires with the generic title.
      }

      for (const [field, title, body] of milestonesFor(gig, after)) {
        if (!before[field] && after[field]) {
          await sendPushToUser(hostId, {
            title: title(workerName),
            body: body(workerName, gigTitle),
            channelId: "gig_worker_progress_v3",
            data: {
              type: "worker_progress",
              gigId: event.params.gigId,
              workerId: event.params.workerId,
            },
          });
        }
      }
    }
  );
}

export const onQuickGigWorkerSlotProgress = makeWorkerProgressSlotTrigger("quick_gigs");
export const onOpenGigWorkerSlotProgress = makeWorkerProgressSlotTrigger("open_gigs");
export const onOfferedGigWorkerSlotProgress = makeWorkerProgressSlotTrigger("offered_gigs");

// ── Gig assigned (worker side) ──────────────────────────────────────────────
// Fires the moment a gig's status enters an "assigned" state (navigating /
// in_progress) with a worker attached, across all three gig collections.
const ASSIGNED_STATUSES = new Set(["navigating", "in_progress"]);

// Quick Gig's `in_progress` is a pending offer still awaiting the worker's
// accept/decline within the review window (see quick_gig_matching_service.dart's
// _dispatchToWorker/_dispatchToWorkerSlot) — nothing is final yet, so it gets
// its own "offer" wording instead of the "assigned" wording that fits Open/
// Offered Gigs, where the host's selection already is the final assignment.
function gigAssignedMessage(gigTypeLabel: string, gigTitle: string) {
  if (gigTypeLabel === "Quick Gig") {
    return {
      title: "New Quick Gig Offer!",
      body: `You've got a quick gig offer: ${gigTitle}. Respond before it expires.`,
    };
  }
  return {
    title: `You're Assigned to a ${gigTypeLabel}!`,
    body: `You've been assigned to: ${gigTitle}. Head to the location now.`,
  };
}

function makeGigAssignedTrigger(collection: string, gigTypeLabel: string) {
  return onDocumentUpdated(`${collection}/{gigId}`, async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;

    const workerId =
      (after.assignedWorkerId as string) ?? (after.workerId as string);
    const wasAssigned = ASSIGNED_STATUSES.has(before.status);
    const isAssigned = ASSIGNED_STATUSES.has(after.status);
    if (!workerId || wasAssigned || !isAssigned) return;

    const gigTitle = (after.title as string) ?? "a gig";

    await sendPushToUser(workerId, {
      ...gigAssignedMessage(gigTypeLabel, gigTitle),
      channelId: "gig_assignments_v2",
      data: { type: "gig_assigned", gigId: event.params.gigId },
    });
  });
}

export const onQuickGigAssigned = makeGigAssignedTrigger("quick_gigs", "Quick Gig");
export const onOpenGigAssigned = makeGigAssignedTrigger("open_gigs", "Open Gig");
export const onOfferedGigAssigned = makeGigAssignedTrigger("offered_gigs", "Offered Gig");

// ── Gig assigned — multi-worker gigs ────────────────────────────────────────
// Each worker on a multi-worker gig gets their own `workers/{workerId}` doc
// created already-assigned (Open Gig: host picks straight from applicants),
// so this fires on subcollection doc CREATE rather than a gig-doc status
// transition.
function makeGigAssignedSlotTrigger(collection: string, gigTypeLabel: string) {
  return onDocumentCreated(
    `${collection}/{gigId}/workers/{workerId}`,
    async (event) => {
      const after = event.data?.data();
      if (!after) return;
      const workerId = event.params.workerId as string;
      if (!ASSIGNED_STATUSES.has(after.status)) return;

      let gigTitle = "a gig";
      try {
        const gigSnap = await admin
          .firestore()
          .collection(collection)
          .doc(event.params.gigId)
          .get();
        gigTitle = (gigSnap.data()?.title as string) ?? gigTitle;
      } catch {
        // Best-effort — notification still fires with the generic title.
      }

      await sendPushToUser(workerId, {
        ...gigAssignedMessage(gigTypeLabel, gigTitle),
        channelId: "gig_assignments_v2",
        data: { type: "gig_assigned", gigId: event.params.gigId },
      });
    }
  );
}

export const onQuickGigSlotAssigned = makeGigAssignedSlotTrigger("quick_gigs", "Quick Gig");
export const onOpenGigSlotAssigned = makeGigAssignedSlotTrigger("open_gigs", "Open Gig");
export const onOfferedGigSlotAssigned = makeGigAssignedSlotTrigger("offered_gigs", "Offered Gig");

// ── Offered gig declined (host side) ────────────────────────────────────────
// A host directly offers a gig to one or more specific named workers, so
// unlike Quick Gig's automated candidate-by-candidate search (where a decline
// just quietly moves on to the next candidate), a decline here is meaningful
// and actionable — the host picked that person and should know right away.
export const onOfferedGigDeclined = onDocumentUpdated(
  "offered_gigs/{gigId}",
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;
    if (before.status === "declined" || after.status !== "declined") return;

    const hostId = after.hostId as string | undefined;
    if (!hostId) return;
    const workerName = (after.workerName as string) ?? "The worker";
    const gigTitle = (after.title as string) ?? "your gig";

    await sendPushToUser(hostId, {
      title: "Offer Declined",
      body: `${workerName} declined your offer for "${gigTitle}".`,
      channelId: "gig_offer_declined_v1",
      data: { type: "gig_offer_declined", gigId: event.params.gigId },
    });
  }
);

// Multi-worker equivalent — each named worker's decline lives on their own
// `workers/{workerId}` doc rather than the gig doc's single `status` field,
// so one worker declining never touches the others' offers.
export const onOfferedGigSlotDeclined = onDocumentUpdated(
  "offered_gigs/{gigId}/workers/{workerId}",
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;
    if (before.status === "declined" || after.status !== "declined") return;

    const hostId = after.hostId as string | undefined;
    if (!hostId) return;
    const workerName = (after.workerName as string) ?? "A worker";

    let gigTitle = "your gig";
    try {
      const gigSnap = await admin
        .firestore()
        .collection("offered_gigs")
        .doc(event.params.gigId)
        .get();
      gigTitle = (gigSnap.data()?.title as string) ?? gigTitle;
    } catch {
      // Best-effort — notification still fires with the generic title.
    }

    await sendPushToUser(hostId, {
      title: "Offer Declined",
      body: `${workerName} declined your offer for "${gigTitle}".`,
      channelId: "gig_offer_declined_v1",
      data: {
        type: "gig_offer_declined",
        gigId: event.params.gigId,
        workerId: event.params.workerId,
      },
    });
  }
);

// ── Schedule-expiry auto-cancel (host side) ─────────────────────────────────
// Was previously a client-side Timer in CurrentUserProvider, which only fired
// if the host's app happened to be open at the exact expiry moment. Moving it
// to a scheduled function makes the cancellation (and its notification) fire
// reliably regardless of app state.
export const checkExpiredGigSchedules = onSchedule(
  "every 5 minutes",
  async () => {
    const now = admin.firestore.Timestamp.now();
    const db = admin.firestore();
    const collections: Array<[string, string]> = [
      ["open_gigs", "open"],
      ["offered_gigs", "offered"],
    ];

    for (const [collection, expectedStatus] of collections) {
      const expired = await db
        .collection(collection)
        .where("status", "==", expectedStatus)
        .where("scheduledDate", "<=", now)
        .get();

      for (const doc of expired.docs) {
        const hostId = doc.data().hostId as string | undefined;
        let gigTitle: string | undefined;

        await db.runTransaction(async (tx) => {
          const snap = await tx.get(doc.ref);
          const data = snap.data();
          if (!data || data.status !== expectedStatus || !data.scheduledDate) {
            return;
          }
          gigTitle = (data.title as string) ?? "your gig";
          tx.update(doc.ref, {
            status: "cancelled",
            cancelledAt: admin.firestore.FieldValue.serverTimestamp(),
            cancellation_reason: admin.firestore.FieldValue.arrayUnion({
              reason: "No worker selected before the scheduled time",
              approved: true,
              requestedBy: "system",
            }),
          });
        });

        if (gigTitle && hostId) {
          await sendPushToUser(hostId, {
            title: "Gig Cancelled",
            body: `No worker was selected for "${gigTitle}" before its scheduled time, so the gig has been cancelled.`,
            channelId: "gig_auto_cancelled_v3",
            data: { type: "gig_auto_cancelled", gigId: doc.id },
          });
        }
      }
    }
  }
);

// ── Quick Gig search-timeout sweep (host side) ──────────────────────────────
// QuickGigMatchingService.startAutoSearch (quick_gig_matching_service.dart)
// runs entirely client-side, in the host's own app process — there is no
// server-side matching loop. If the host's app dies mid-search, nothing is
// left running to ever resolve the gig, so it can get stuck forever at
// 'scanning' (still looking for a candidate) or 'in_progress' (an offer was
// sent but the worker never responded). This sweep is the server-side
// backstop that closes those out, mirroring checkExpiredGigSchedules above.
//
// The cutoff isn't just searchStartedAt + search_timeout_minutes: a client
// that's still alive is allowed to let one last in-flight review window run
// past that deadline before it writes no_worker itself (see the "Allows any
// in-flight review window to complete" comment in the Dart matching
// service), so this sweep adds review_window_seconds plus a small safety
// margin on top to avoid racing a host app that's still legitimately
// finishing up.
const DEFAULT_SEARCH_TIMEOUT_MINUTES = 5;
const DEFAULT_REVIEW_WINDOW_SECONDS = 30;
const QUICK_GIG_EXPIRY_GRACE_MS = 60 * 1000;
// Bounded so a backlog (or a bad deploy window) can't run the scheduled
// function past its timeout — whatever's left is picked up 5 minutes later.
const QUICK_GIG_SWEEP_BATCH_SIZE = 200;

// `update` on a user doc that no longer exists (deleted account) throws
// NOT_FOUND, which takes down the whole transaction — and, uncaught, the rest
// of the sweep with it. A merged set always succeeds, so one dead account
// can't wedge the backstop.
function freeWorkerSlot(
  tx: admin.firestore.Transaction,
  db: admin.firestore.Firestore,
  workerId: string
): void {
  tx.set(
    db.collection("users").doc(workerId),
    { slot: "AVAILABLE" },
    { merge: true }
  );
}

async function getQuickGigMatchingConfig(): Promise<{
  searchTimeoutMinutes: number;
  reviewWindowSeconds: number;
}> {
  const doc = await admin
    .firestore()
    .collection("quick_gig_config")
    .doc("matching_engine")
    .get();
  const data = doc.data() ?? {};
  return {
    searchTimeoutMinutes:
      (data.search_timeout_minutes as number | undefined) ??
      DEFAULT_SEARCH_TIMEOUT_MINUTES,
    reviewWindowSeconds:
      (data.review_window_seconds as number | undefined) ??
      DEFAULT_REVIEW_WINDOW_SECONDS,
  };
}

export const checkExpiredQuickGigSearches = onSchedule(
  "every 5 minutes",
  async () => {
    const db = admin.firestore();
    const { searchTimeoutMinutes, reviewWindowSeconds } =
      await getQuickGigMatchingConfig();

    const cutoff = admin.firestore.Timestamp.fromMillis(
      Date.now() -
        (searchTimeoutMinutes * 60 * 1000 +
          reviewWindowSeconds * 1000 +
          QUICK_GIG_EXPIRY_GRACE_MS)
    );

    // Two separate equality+range queries (one per status) rather than a
    // single `in` filter — matches this file's existing style
    // (checkExpiredGigSchedules) and keeps the required composite index simple.
    for (const status of ["scanning", "in_progress"]) {
      const stale = await db
        .collection("quick_gigs")
        .where("status", "==", status)
        .where("searchStartedAt", "<=", cutoff)
        .limit(QUICK_GIG_SWEEP_BATCH_SIZE)
        .get();

      for (const doc of stale.docs) {
        // One unsweepable gig must not abort the run — every remaining doc
        // here, and the whole second status pass, would otherwise be skipped
        // on every invocation until someone cleaned it up by hand.
        try {
          await db.runTransaction(async (tx) => {
            // ── Reads first (Firestore requires all reads before writes) ──
            const snap = await tx.get(doc.ref);
            const data = snap.data();
            // Re-check inside the transaction — a worker's accept/decline
            // landing at the same moment always wins over this timeout.
            if (!data || data.status !== status) return;

            const workerSlots = (data.workerSlots as number | undefined) ?? 1;
            const filledSlotCount =
              (data.filledSlotCount as number | undefined) ?? 0;

            // A multi-worker gig keeps each dispatched candidate on their own
            // workers/{workerId} doc and never writes assignedWorkerId, while
            // the gig itself stays at 'scanning' the whole time (see the
            // `if (filledSlotCount == 0)` write in _runMultiSlotSearch). The
            // LOCKED candidate is therefore only reachable via the
            // subcollection — reading assignedWorkerId would find nothing.
            const pendingSlots =
              workerSlots > 1
                ? (
                    await tx.get(
                      doc.ref
                        .collection("workers")
                        .where("status", "==", "in_progress")
                    )
                  ).docs
                : [];

            // ── Writes ────────────────────────────────────────────────────
            // A gig that already has workers on the job is not a failed
            // search. 'scanning' alone doesn't mean nobody accepted: the
            // host's "Start New Search" button (gig_detail_sheet.dart) puts
            // an actively-worked multi-worker gig straight back to
            // 'scanning', so writing no_worker here would strand workers
            // mid-gig. Mirrors _endMultiSlotSearch's filled > 0 branch.
            if (filledSlotCount > 0) {
              tx.update(doc.ref, { status: "partially_filled" });
            } else {
              tx.update(doc.ref, {
                status: "no_worker",
                assignedWorkerId: admin.firestore.FieldValue.delete(),
                assignedWorkerName: admin.firestore.FieldValue.delete(),
              });
            }

            // Any candidate still at 'in_progress' was dispatched and never
            // responded — their slot is LOCKED and needs freeing, or they sit
            // unable to receive any future offer. Same cleanup the Dart loop
            // does when a review window times out, minus the acceptanceRate
            // penalty (this path only runs when the host's app died, so the
            // worker isn't necessarily the one who went quiet).
            for (const slot of pendingSlots) {
              freeWorkerSlot(tx, db, slot.id);
              tx.update(slot.ref, { status: "declined" });
            }

            // Legacy single-worker gigs keep the candidate on the gig doc.
            if (status === "in_progress") {
              const assignedWorkerId = data.assignedWorkerId as
                | string
                | undefined;
              if (assignedWorkerId) freeWorkerSlot(tx, db, assignedWorkerId);
            }
          });
        } catch (err) {
          console.error(
            `[checkExpiredQuickGigSearches] could not sweep ${doc.id}`,
            err
          );
        }
      }
    }
  }
);

// ── Auto-approve stale worker cancellation requests ─────────────────────────
// A worker's cancellation request (WorkingUI._showCancelReasonDialog) sits at
// status:'cancellation_requested' awaiting admin review. Leaving the worker
// stuck mid-gig indefinitely if no admin ever acts isn't acceptable, so
// auto-approve it once it's been sitting for 5 minutes untouched. Host-
// initiated requests are left alone — only the worker side gets this timeout.
const CANCELLATION_AUTO_APPROVE_MS = 5 * 60 * 1000;

// The gig status a multi-worker gig should fall back to once a slot empties
// out and isn't replaced — mirrors the client's _cancelQuickGig/_cancelOpenGig
// (gig_worker_screen.dart) "still open for business" status per collection.
function emptyStatusForCollection(collection: string): string {
  switch (collection) {
    case "open_gigs":
      return "open";
    case "offered_gigs":
      return "offered";
    default:
      return "scanning"; // quick_gigs
  }
}

// Re-reads the doc inside a transaction (rather than trusting the query
// snapshot) so a human admin approving/rejecting in the same moment always
// wins over the timeout — returns whether this call actually cancelled it.
//
// Cancelling a slot must also free it up (decrement filledSlotCount / reopen
// the single-slot gig for search) the same way the client's
// _cancelQuickGig/_cancelOpenGig/_cancelOfferedGig (gig_worker_screen.dart)
// do — those only run if the cancelling worker's own device is around to
// react to the 'cancelled' write, so this auto-approve path (which fires
// from a Cloud Scheduler job, with nobody's device guaranteed to be open)
// has to do that bookkeeping itself instead of just flipping the status.
async function autoApproveIfStaleWorkerCancellation(
  ref: admin.firestore.DocumentReference
): Promise<boolean> {
  return admin.firestore().runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const data = snap.data();
    if (!data || data.status !== "cancellation_requested") return false;

    const reasons = data.cancellation_reason as
      | Array<Record<string, unknown>>
      | undefined;
    if (!reasons || reasons.length === 0) return false;
    const lastIndex = reasons.length - 1;
    const lastReason = reasons[lastIndex];
    if (lastReason.requestedBy !== "worker" || lastReason.approved != null) {
      return false;
    }

    const requestedAt = data.cancellationRequestedAt as
      | admin.firestore.Timestamp
      | undefined;
    if (!requestedAt) return false;
    if (Date.now() - requestedAt.toMillis() < CANCELLATION_AUTO_APPROVE_MS) {
      return false;
    }

    // Multi-worker gigs track each worker's progress on its own
    // {collection}/{gigId}/workers/{workerId} doc (see WorkerSlotModel) — the
    // parent gig doc only holds the coarse filledSlotCount aggregate. All
    // transaction reads must precede writes, so grab the parent up front.
    const isSlotDoc = ref.parent.id === "workers";
    const gigRef = isSlotDoc ? ref.parent.parent : null;
    const gigSnap = gigRef ? await tx.get(gigRef) : null;

    const updatedReasons = [...reasons];
    updatedReasons[lastIndex] = {
      ...lastReason,
      approved: true,
      approvedBy: "system",
    };

    if (isSlotDoc && gigRef) {
      const gigData = gigSnap?.data();
      if (gigData) {
        const gigStatus = (gigData.status as string) ?? "";
        if (!["cancelled", "completed", "no_worker"].includes(gigStatus)) {
          const filled =
            ((gigData.filledSlotCount as number | undefined) ?? 1) - 1;
          const newFilled = filled < 0 ? 0 : filled;
          const gigCollection =
            (data.gigCollection as string) || gigRef.parent.id;
          tx.update(gigRef, {
            filledSlotCount: newFilled,
            status:
              newFilled > 0
                ? "partially_filled"
                : emptyStatusForCollection(gigCollection),
            exclusionList: admin.firestore.FieldValue.arrayUnion(ref.id),
          });
        }
      }
      // Keep the slot doc, marked cancelled, rather than deleting it — the
      // host's list hides cancelled slots but reads them to show who left and
      // on whose request (releasedWorkersFor in
      // lib/core/utils/cancellation_request.dart), same as a slot an admin
      // approved by hand.
      tx.update(ref, {
        status: "cancelled",
        cancelledAt: admin.firestore.FieldValue.serverTimestamp(),
        cancellation_reason: updatedReasons,
      });
      return true;
    }

    // Single-worker gig doc. requestedBy === "worker" is already guaranteed
    // above, so (mirroring the client's _cancelQuickGig/_cancelOpenGig)
    // reopen the gig for search instead of leaving it permanently cancelled.
    const collection = ref.parent.id;
    if (collection === "quick_gigs") {
      const workerId =
        (data.assignedWorkerId as string | undefined) ??
        (data.workerId as string | undefined);
      tx.update(ref, {
        status: "scanning",
        assignedWorkerId: admin.firestore.FieldValue.delete(),
        assignedWorkerName: admin.firestore.FieldValue.delete(),
        workerId: admin.firestore.FieldValue.delete(),
        searchStartedAt: admin.firestore.FieldValue.serverTimestamp(),
        ...(workerId
          ? { exclusionList: admin.firestore.FieldValue.arrayUnion(workerId) }
          : {}),
        cancelledAt: admin.firestore.FieldValue.serverTimestamp(),
        cancellation_reason: updatedReasons,
      });
      return true;
    }
    if (collection === "open_gigs") {
      tx.update(ref, {
        workerId: admin.firestore.FieldValue.delete(),
        status: "open",
        cancelledAt: admin.firestore.FieldValue.serverTimestamp(),
        cancellation_reason: updatedReasons,
      });
      return true;
    }

    // offered_gigs (single-worker) — the client has no equivalent reopen
    // logic for this case either, so just mark it cancelled as before.
    tx.update(ref, {
      status: "cancelled",
      cancelledAt: admin.firestore.FieldValue.serverTimestamp(),
      cancellation_reason: updatedReasons,
    });
    return true;
  });
}

export const autoApproveStaleWorkerCancellations = onSchedule(
  "every 2 minutes",
  async () => {
    const db = admin.firestore();
    const cutoff = admin.firestore.Timestamp.fromMillis(
      Date.now() - CANCELLATION_AUTO_APPROVE_MS
    );

    // Single-worker gigs — status lives on the gig doc itself.
    for (const collection of ["quick_gigs", "open_gigs", "offered_gigs"]) {
      const stale = await db
        .collection(collection)
        .where("status", "==", "cancellation_requested")
        .where("cancellationRequestedAt", "<=", cutoff)
        .get();

      for (const doc of stale.docs) {
        const data = doc.data();
        if (!(await autoApproveIfStaleWorkerCancellation(doc.ref))) continue;

        // Tell the worker who asked to cancel — not the host, who has no
        // action left to take once this auto-approves.
        const workerId =
          (data.assignedWorkerId as string | undefined) ??
          (data.workerId as string | undefined);
        if (!workerId) continue;
        const gigTitle = (data.title as string) ?? "your gig";
        await sendPushToUser(workerId, {
          title: "Cancellation Approved",
          body: `Your cancellation request for "${gigTitle}" has been approved.`,
          channelId: "gig_cancellation_approved_v1",
          data: { type: "gig_cancellation_approved", gigId: doc.id },
        });
      }
    }

    // Multi-worker gigs — status lives on each worker's own subcollection
    // doc (see WorkerSlotModel), so a collection-group query is needed to
    // catch these across all three parent collections in one pass.
    const staleSlots = await db
      .collectionGroup("workers")
      .where("status", "==", "cancellation_requested")
      .where("cancellationRequestedAt", "<=", cutoff)
      .get();

    for (const doc of staleSlots.docs) {
      const data = doc.data();
      if (!(await autoApproveIfStaleWorkerCancellation(doc.ref))) continue;

      // Tell the worker who asked to cancel — not the host, who has no
      // action left to take once this auto-approves.
      const workerId = (data.workerId as string | undefined) ?? doc.id;
      if (!workerId) continue;
      const gigCollection = (data.gigCollection as string) ?? "";
      const gigId = (data.gigId as string) ?? doc.ref.parent.parent?.id ?? "";
      let gigTitle = "your gig";
      if (gigCollection && gigId) {
        try {
          const gigSnap = await db.collection(gigCollection).doc(gigId).get();
          gigTitle = (gigSnap.data()?.title as string) ?? gigTitle;
        } catch {
          // Best-effort — notification still fires with the generic title.
        }
      }

      await sendPushToUser(workerId, {
        title: "Cancellation Approved",
        body: `Your cancellation request for "${gigTitle}" has been approved.`,
        channelId: "gig_cancellation_approved_v1",
        data: {
          type: "gig_cancellation_approved",
          gigId,
          workerId: doc.id,
        },
      });
    }
  }
);

// ── Cancelling a multi-worker gig cascades to every filled slot ─────────────
// A multi-worker gig's own workers each track their own progress on
// {collection}/{gigId}/workers/{workerId} (see WorkerSlotModel) — WorkingUI
// listens to that doc, not the parent gig doc. So when the host cancels the
// gig (approved either immediately — no worker yet — or by an admin/the
// 5-minute worker-timeout above) and the parent doc's status lands on
// 'cancelled', already-assigned workers would otherwise never find out and
// keep working a dead gig. Mirror the same status/reason onto every slot
// that's still active so each worker's own listener picks it up. This must
// NOT run the other way — a single worker cancelling their own slot only
// ever touches that one slot doc, never the parent, so it can't accidentally
// cascade back up and cancel the whole gig or its other workers.
const WORKER_ACTIVE_SLOT_STATUSES = [
  "navigating",
  "arrived",
  "working",
  "task_complete",
  "payment",
  "cancellation_requested",
];

function makeGigCancellationCascadeTrigger(collection: string) {
  return onDocumentUpdated(`${collection}/{gigId}`, async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;
    if (before.status === "cancelled" || after.status !== "cancelled") return;
    if (((after.workerSlots as number) ?? 1) <= 1) return;

    const db = admin.firestore();
    const workersRef = db
      .collection(collection)
      .doc(event.params.gigId)
      .collection("workers");
    const activeSlots = await workersRef
      .where("status", "in", WORKER_ACTIVE_SLOT_STATUSES)
      .get();
    if (activeSlots.empty) return;

    const reasons = after.cancellation_reason as
      | Array<Record<string, unknown>>
      | undefined;
    const lastReason =
      reasons && reasons.length ? reasons[reasons.length - 1] : undefined;
    const gigTitle = (after.title as string) ?? "your gig";

    const batch = db.batch();
    for (const doc of activeSlots.docs) {
      batch.update(doc.ref, {
        status: "cancelled",
        cancelledAt: admin.firestore.FieldValue.serverTimestamp(),
        cancellation_reason: admin.firestore.FieldValue.arrayUnion({
          reason: (lastReason?.reason as string) ?? "Gig cancelled by host",
          approved: true,
          requestedBy: (lastReason?.requestedBy as string) ?? "host",
          cascadedFromGig: true,
        }),
      });
      const workerId = (doc.data().workerId as string) ?? doc.id;
      if (workerId) {
        batch.update(db.collection("users").doc(workerId), {
          slot: "AVAILABLE",
        });
      }
    }
    await batch.commit();

    for (const doc of activeSlots.docs) {
      const workerId = (doc.data().workerId as string) ?? doc.id;
      if (!workerId) continue;
      await sendPushToUser(workerId, {
        title: "Gig Cancelled",
        body: `"${gigTitle}" was cancelled — you no longer need to continue.`,
        channelId: "gig_cancelled_by_host_v1",
        data: { type: "gig_cancelled_by_host", gigId: event.params.gigId },
      });
    }
  });
}

export const onQuickGigCancelledCascade =
  makeGigCancellationCascadeTrigger("quick_gigs");
export const onOpenGigCancelledCascade =
  makeGigCancellationCascadeTrigger("open_gigs");
export const onOfferedGigCancelledCascade =
  makeGigCancellationCascadeTrigger("offered_gigs");

// Called manually (via curl) right after a new dev build is published —
// see functions/README.md for the exact command. Not automatic: it doesn't
// poll the Play Developer API, it just needs a nudge once you've uploaded
// the new AAB/APK to the closed-testing track. Gated at export time (like
// sendDailyTestReminder above) so it never gets created outside dev — it
// also skips needing RELEASE_ANNOUNCE_SECRET provisioned in prod's Secret
// Manager, which it would otherwise require just to deploy.
export const publishVersionAnnouncement = releaseAnnounceSecret
  ? onRequest({ secrets: [releaseAnnounceSecret] }, async (req, res) => {
      if (!isDevProject()) {
        res.status(404).send("Not found");
        return;
      }
      if (req.method !== "POST") {
        res.status(405).send("Method not allowed");
        return;
      }
      if (req.get("x-release-secret") !== releaseAnnounceSecret.value()) {
        res.status(401).send("Unauthorized");
        return;
      }

      const version = req.body?.version as string | undefined;
      if (!version) {
        res.status(400).send("Missing 'version' in request body");
        return;
      }
      const notes = req.body?.notes as string | undefined;

      await broadcastToAllUsers({
        title: "New Test Build Available",
        body: notes
          ? `Version ${version} is now available: ${notes}`
          : `Version ${version} is now available. Update the app to get it.`,
        channelId: "tester_reminder_v3",
        data: { type: "new_version", version },
      });

      res.status(200).json({ ok: true });
    })
  : undefined;

// ── Referral counters (verification status change) ─────────────────────────
// Keeps a referrer's referrals_list mirror + aggregate counters in sync with
// the referred user's isVerified status (set on register — see
// register_screen.dart/welcome_screen.dart's referredBy/referrals_list write).
function referralCounterKey(status: string | undefined): string | null {
  switch (status) {
    case "unverified":
      return "referrals.not_verified_referrals";
    case "pending":
      return "referrals.pending_referrals";
    case "verified":
      return "referrals.verified_referrals";
    case "cancelled":
      return "referrals.cancelled_referrals";
    case "rejected":
      return "referrals.rejected_referrals";
    default:
      return null;
  }
}

// Pinned to us-central1 (rather than this codebase's default asia-east2) to
// match a pre-existing deploy of this same function already running there in
// prod — updates it in place instead of requiring a delete+recreate. Means
// this one trigger takes a cross-region hop from the asia-east2 Firestore
// database, unlike every other function here.
export const onVerificationChange = onDocumentUpdated(
  { document: "users/{userId}", region: "us-central1" },
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;
    if (before.isVerified === after.isVerified) return;

    const referrerId = after.referredBy as string | undefined;
    if (!referrerId) return;

    const userId = event.params.userId;
    const referrerRef = admin.firestore().collection("users").doc(referrerId);
    const referralDoc = referrerRef.collection("referrals_list").doc(userId);

    const decrementKey = referralCounterKey(before.isVerified);
    const incrementKey = referralCounterKey(after.isVerified);

    const batch = admin.firestore().batch();
    batch.update(referralDoc, { isVerified: after.isVerified });

    const updates: Record<string, FirebaseFirestore.FieldValue> = {};
    if (decrementKey) updates[decrementKey] = admin.firestore.FieldValue.increment(-1);
    if (incrementKey) updates[incrementKey] = admin.firestore.FieldValue.increment(1);
    if (Object.keys(updates).length > 0) {
      batch.update(referrerRef, updates);
    }

    await batch.commit();
  }
);

// ── Agora voice/video call tokens ───────────────────────────────────────────
// The client used to join Agora channels with an empty token string, which
// only worked while this Agora project had no Primary Certificate set. Once
// a certificate is configured, Agora requires a real token to join — and
// joining without one stopped failing gracefully, it crashes the native SDK
// outright on iOS. Token generation has to happen server-side: the App
// Certificate must never be shipped in the client.
//
// Set the certificate per project with:
//   firebase functions:secrets:set AGORA_APP_CERTIFICATE --project dev
//   firebase functions:secrets:set AGORA_APP_CERTIFICATE --project prod
const agoraAppCertificate = defineSecret("AGORA_APP_CERTIFICATE");

// Same App ID already embedded client-side (voice_call_screen.dart /
// video_call_screen.dart) — the App ID itself isn't sensitive, only the
// certificate is.
const AGORA_APP_ID = "75426b0c60784c2ebd9ab32cfcc5288f";

const AGORA_TOKEN_EXPIRE_SECONDS = 3600;

// Deployed to BOTH regions on every project. App builds up to 3.0.9 call it
// in asia-east2 even on prod (hardcoded), while the rest of prod lives in
// us-central1 — a callable doesn't watch Firestore, so it can run anywhere,
// and keeping the asia-east2 copy keeps calls working on those installed
// versions. Newer builds call their flavor's region (agora_token_service.dart).
export const generateAgoraToken = onCall(
  { secrets: [agoraAppCertificate], region: ["us-central1", "asia-east2"] },
  (request) => {
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "Must be signed in.");
    }
    const channelName = request.data?.channelName as string | undefined;
    if (!channelName || typeof channelName !== "string") {
      throw new HttpsError("invalid-argument", "Missing 'channelName'.");
    }

    // uid 0 means "valid for any uid" in Agora's token spec — every call
    // screen joins with uid: 0 (see voice_call_screen.dart/
    // video_call_screen.dart), so one token generated by the caller works
    // for both ends of the call.
    const token = RtcTokenBuilder.buildTokenWithUid(
      AGORA_APP_ID,
      agoraAppCertificate.value(),
      channelName,
      0,
      RtcRole.PUBLISHER,
      AGORA_TOKEN_EXPIRE_SECONDS,
      AGORA_TOKEN_EXPIRE_SECONDS
    );

    return { token };
  }
);

// ── Incoming call (voice/video) ─────────────────────────────────────────────
// Fires when call_service.dart writes users/{uid}.incomingCall.status =
// 'ringing' (see initiateCall), so the callee gets woken up even if the app
// is backgrounded/terminated and its Firestore incomingCall listener
// (current_user_provider.dart._listenToIncomingCall) isn't running.
export const onIncomingCall = onDocumentUpdated(
  "users/{userId}",
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!after) return;

    const statusAfter = after.incomingCall?.status;
    const statusBefore = before?.incomingCall?.status;

    if (statusAfter === "ringing" && statusBefore !== "ringing") {
      const call = after.incomingCall;
      const isVideo = call.isVideo === true;
      const icon = isVideo ? "📹" : "📞";
      const callerName = call.callerName ?? "Someone";

      await sendIncomingCallPush(event.params.userId, {
        title: `${icon} ${callerName} wants to ${isVideo ? "video" : "voice"} call`,
        body: "Tap to answer/decline the call",
        androidChannelId: "incoming_call_v2",
        iosSound: "incoming_call_sound.caf",
        data: {
          type: "incoming_call",
          callerName: call.callerName ?? "",
          callerId: call.callerId ?? "",
          channelName: call.channelName ?? "",
          token: call.token ?? "",
          isVideo: isVideo ? "true" : "false",
        },
      });
      return;
    }

    // Was ringing, now isn't (answered/declined/timed out, or incomingCall
    // was deleted outright) — a killed device has nothing else to tell it to
    // dismiss the notification sendIncomingCallPush showed it above, since
    // it isn't running to see this same Firestore change any other way.
    if (statusBefore === "ringing" && statusAfter !== "ringing") {
      await sendCancelIncomingCallPush(event.params.userId);
    }
  }
);

// ── Server-side word filter backstop ────────────────────────────────────────
// ContentFilterService (lib/core/services/content_filter_service.dart)
// already blocks these same submissions client-side before they round-trip
// to Firestore — these triggers are the backstop for a modified client or a
// direct API call that skips it. See wordFilter.ts for the shared matcher,
// which mirrors the client's whole-word/phrase regex exactly.

function makeGigWordFilterTrigger(collection: string) {
  return onDocumentCreated(`${collection}/{gigId}`, async (event) => {
    const gig = event.data?.data();
    if (!gig) return;
    const title = gig.title as string | undefined;
    const description = gig.description as string | undefined;
    if (!(await containsBlockedTerm(title, description))) return;

    await event.data?.ref.delete();
    await logAutoModeration(collection, event.params.gigId, "deleted", [
      "title",
      "description",
    ]);
  });
}

export const onQuickGigWordFilter = makeGigWordFilterTrigger("quick_gigs");
export const onOpenGigWordFilter = makeGigWordFilterTrigger("open_gigs");
export const onOfferedGigWordFilter = makeGigWordFilterTrigger("offered_gigs");

// Chat messages are redacted in place (not deleted) — deleting would leave a
// confusing gap in an otherwise-continuous conversation the other
// participant may already be reading.
export const onChatMessageWordFilter = onDocumentCreated(
  "chat_rooms/{roomId}/messages/{messageId}",
  async (event) => {
    const msg = event.data?.data();
    if (!msg) return;
    const text = msg.text as string | undefined;
    if (!(await containsBlockedTerm(text))) return;

    await event.data?.ref.update({
      text: "[Message removed for violating community guidelines]",
    });
    await logAutoModeration(
      "chat_rooms/*/messages",
      event.params.messageId,
      "redacted",
      ["text"]
    );
  }
);

// Profile edits are reverted to their previous value rather than deleted —
// there's no sane "delete" for a user document. Only re-checks name/bio
// when one of them actually changed, so this stays a no-op on the vast
// majority of user-doc updates (rating, balance, tokens, etc.).
export const onUserProfileWordFilter = onDocumentUpdated(
  "users/{uid}",
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;

    const nameChanged = before.name !== after.name;
    const bioChanged = before.bio !== after.bio;
    if (!nameChanged && !bioChanged) return;

    const checkName = nameChanged
      ? (after.name as string | undefined)
      : undefined;
    const checkBio = bioChanged ? (after.bio as string | undefined) : undefined;
    if (!(await containsBlockedTerm(checkName, checkBio))) return;

    const revert: Record<string, unknown> = {};
    const matchedFields: string[] = [];
    if (nameChanged) {
      revert.name = before.name ?? "";
      matchedFields.push("name");
    }
    if (bioChanged) {
      revert.bio = before.bio ?? "";
      matchedFields.push("bio");
    }
    await event.data?.after.ref.update(revert);
    await logAutoModeration("users", event.params.uid, "redacted", matchedFields);
  }
);

// Support tickets are deleted outright, same as gigs — brand new, nothing
// else references them yet at create time. A mirrored first chat message
// (contact_us.dart's authenticated branch) lives in chat_rooms/*/messages
// and is independently caught by onChatMessageWordFilter above.
export const onSupportTicketWordFilter = onDocumentCreated(
  "support_tickets/{ticketId}",
  async (event) => {
    const ticket = event.data?.data();
    if (!ticket) return;
    const subject = ticket.subject as string | undefined;
    const message = ticket.message as string | undefined;
    if (!(await containsBlockedTerm(subject, message))) return;

    await event.data?.ref.delete();
    await logAutoModeration(
      "support_tickets",
      event.params.ticketId,
      "deleted",
      ["subject", "message"]
    );
  }
);

// ── Ratings ─────────────────────────────────────────────────────────────────
// Aggregation, blind reveal, and comment moderation for the append-only
// `ratings` collection. Defined in their own module; each function pins its
// own region there rather than inheriting setGlobalOptions above, which this
// module's body runs too late to provide. See functions/src/ratings.ts.
export {
  onRatingCreated,
  revealStaleRatings,
  onRatingWordFilter,
} from "./ratings";

// ── Badges ──────────────────────────────────────────────────────────────────
// Monthly Best host / Best worker awards. See functions/src/badges.ts.
export { awardMonthlyBadges } from "./badges";

// ── Referral tree ───────────────────────────────────────────────────────────
// The app's My Referrals → Referral tree. See functions/src/referralTree.ts.
export { getMyReferralTree } from "./referralTree";

// User search + direct message requests. See functions/src/directMessages.ts.
export {
  syncPublicProfile,
  backfillPublicProfiles,
  startDirectChat,
  onMessageRequestAccepted,
} from "./directMessages";

// One active gig at a time: withdraw a worker's other Open Gig applications
// once they start a gig. See functions/src/applications.ts.
export {
  syncApplicantIds,
  withdrawOnQuickGigStart,
  withdrawOnOpenGigStart,
  withdrawOnOfferedGigStart,
  withdrawOnQuickGigSlotStart,
  withdrawOnOpenGigSlotStart,
  withdrawOnOfferedGigSlotStart,
} from "./applications";

// General skills every user starts with. See functions/src/defaultSkills.ts.
export { grantDefaultSkillsOnSignup } from "./defaultSkills";
export { cleanupDeliveryPhotos } from "./deliveryPhotos";

// Hire Me posts: copies each post's host view total onto the post.
// See functions/src/hirePosts.ts.
export { onHirePostViewed } from "./hirePosts";

// Exact-location requests (approx gig locations). See functions/src/locationRequests.ts.
export {
  onQuickGigLocationRequested,
  onOpenGigLocationRequested,
  onOfferedGigLocationRequested,
  onQuickGigLocationAnswered,
  onOpenGigLocationAnswered,
  onOfferedGigLocationAnswered,
} from "./locationRequests";

// Work invoices (proof of work + payment record). See functions/src/invoices.ts.
export {
  onQuickGigInvoice,
  onOpenGigInvoice,
  onOfferedGigInvoice,
  onQuickGigSlotInvoice,
  onOpenGigSlotInvoice,
  onOfferedGigSlotInvoice,
} from "./invoices";

// Auto-completes a receiver-pays delivery gig the moment the worker marks
// the last stop delivered, instead of waiting on the host's "Gig Complete"
// tap. See functions/src/deliveryAutoComplete.ts.
export {
  onQuickGigDeliveryAutoComplete,
  onOpenGigDeliveryAutoComplete,
  onOfferedGigDeliveryAutoComplete,
} from "./deliveryAutoComplete";

// Scheduled advertisement pushes from the admin Notifications page. See functions/src/announcements.ts.
export { sendScheduledAnnouncements } from "./announcements";

// Group chats. See functions/src/groupChats.ts.
export {
  createGroup,
  addGroupMembers,
  removeGroupMember,
  leaveGroup,
  updateGroup,
  makeGroupAdmin,
  deleteGroup,
  onGroupMessageCreated,
} from "./groupChats";

// ── Gig Points ──────────────────────────────────────────────────────────────
// Awards points to workers on host-approved gig completion, plus admin-only
// adjustment and blocked-award retry callables. See functions/src/gigPoints.ts.
export {
  onQuickGigPointsAward,
  onOpenGigPointsAward,
  onOfferedGigPointsAward,
  onQuickGigSlotPointsAward,
  onOpenGigSlotPointsAward,
  onOfferedGigSlotPointsAward,
  adjustGigPoints,
  retryGigPointsAwards,
} from "./gigPoints";

// ── Gig Points conversion ───────────────────────────────────────────────────
// Points ⇄ GigCash conversion requests reviewed by admins, and the admin user
// lookup for manual adjustments. See functions/src/gigPointsRequests.ts.
export {
  createGigPointsRequest,
  cancelGigPointsRequest,
  decideGigPointsRequest,
  adminFindGigPointsUser,
} from "./gigPointsRequests";

// ── Gig Wallet ──────────────────────────────────────────────────────────────
// Server-only ledger for wallets/{uid}. See functions/src/wallet.ts.
export { adminAdjustWallet } from "./wallet";

// ── Gig Wallet requests ─────────────────────────────────────────────────────
// Top Up (manual proof) and Send requests reviewed by admins. See
// functions/src/walletRequests.ts.
export {
  lookupWalletRecipient,
  createWalletRequest,
  cancelWalletRequest,
  decideWalletRequest,
  adminFindWalletUser,
} from "./walletRequests";

// ── Exchange rates ──────────────────────────────────────────────────────────
// Live USD→PHP rate for Gig Points / Gig Wallet. See functions/src/fx.ts.
export { refreshFxRates, adminRefreshFxRates } from "./fx";
export { adminUnverifiedUsage } from "./unverifiedLimits";
// Pre-sign-in lookups (users/{uid} is no longer publicly readable).
export { checkAccountExists, lookupReferralCode } from "./publicLookups";
export { applyReferralCode } from "./applyReferral";
export { onReferralJoined } from "./referralCounts";
export {
  adminSavePromoCode, adminSetPromoActive, adminDeletePromoCode, redeemPromoCode,
  adminSendPromoToGroup, adminFindPromoUser, adminCreateRestrictedCodes,
  onQuickGigPromoCashback, onOpenGigPromoCashback, onOfferedGigPromoCashback,
} from "./promos";
// GSIN Library: GSINS / GSKU codes for gigs (admin-only identifiers).
export {
  onQuickGigAssignGsku, onOpenGigAssignGsku, onOfferedGigAssignGsku,
  onOpenGigSkillChanged, onOfferedGigSkillChanged,
  adminCreateGsinTaskType, adminAssignGigTaskType, adminBackfillGigCodes,
} from "./gsin";
