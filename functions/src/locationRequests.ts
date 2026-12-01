import {
  onDocumentCreated,
  onDocumentUpdated,
} from "firebase-functions/v2/firestore";
import { sendPushToUser } from "./push";
import { firestoreTriggerRegion } from "./region";

// ── Exact-location requests ─────────────────────────────────────────────────
// Public gig docs only carry a ~1 km location; the exact one is in
// {gigs}/{gigId}/private/location. A worker on the gig asks the host through
// {gigs}/{gigId}/location_requests/{workerId} (lib/core/services/
// gig_location_privacy.dart). These triggers tell the host about a new (or
// repeated) request and tell the worker the answer.
const OPTS = { region: firestoreTriggerRegion(), maxInstances: 100 } as const;
const COLLECTIONS = ["quick_gigs", "open_gigs", "offered_gigs"];

async function notifyHost(
  collection: string,
  gigId: string,
  data: FirebaseFirestore.DocumentData
): Promise<void> {
  const hostId = data.hostId as string | undefined;
  if (!hostId) return;
  const worker = (data.workerName as string | undefined)?.trim() || "Your worker";
  const title = (data.gigTitle as string | undefined) ?? "your gig";
  await sendPushToUser(hostId, {
    title: "Exact location requested",
    body: `${worker} is asking for the exact location of "${title}".`,
    channelId: "gig_worker_progress_v3",
    collapseKey: `loc_req_${gigId}_${data.workerId}`,
    data: {
      type: "location_request",
      gigId,
      gigCollection: collection,
      workerId: String(data.workerId ?? ""),
    },
  });
}

function makeRequestCreated(collection: string) {
  return onDocumentCreated(
    { ...OPTS, document: `${collection}/{gigId}/location_requests/{workerId}` },
    async (event) => {
      const data = event.data?.data();
      if (!data || data.status !== "pending") return;
      await notifyHost(collection, event.params.gigId, data);
    }
  );
}

function makeRequestUpdated(collection: string) {
  return onDocumentUpdated(
    { ...OPTS, document: `${collection}/{gigId}/location_requests/{workerId}` },
    async (event) => {
      const before = event.data?.before.data();
      const after = event.data?.after.data();
      if (!before || !after || before.status === after.status) return;
      const gigId = event.params.gigId;

      // Asked again after a denial.
      if (after.status === "pending") {
        await notifyHost(collection, gigId, after);
        return;
      }
      if (after.status !== "approved" && after.status !== "denied") return;
      const approved = after.status === "approved";
      const title = (after.gigTitle as string | undefined) ?? "your gig";
      await sendPushToUser(event.params.workerId, {
        title: approved ? "Exact location shared" : "Location kept private",
        body: approved
          ? `The host shared the exact location of "${title}".`
          : `The host kept the exact location of "${title}" private. Message them to arrange where to meet.`,
        channelId: "gig_worker_progress_v3",
        collapseKey: `loc_req_${gigId}_${event.params.workerId}`,
        data: {
          type: "location_request_answer",
          gigId,
          gigCollection: collection,
          status: String(after.status),
        },
      });
    }
  );
}

export const onQuickGigLocationRequested = makeRequestCreated(COLLECTIONS[0]);
export const onOpenGigLocationRequested = makeRequestCreated(COLLECTIONS[1]);
export const onOfferedGigLocationRequested = makeRequestCreated(COLLECTIONS[2]);
export const onQuickGigLocationAnswered = makeRequestUpdated(COLLECTIONS[0]);
export const onOpenGigLocationAnswered = makeRequestUpdated(COLLECTIONS[1]);
export const onOfferedGigLocationAnswered = makeRequestUpdated(COLLECTIONS[2]);
