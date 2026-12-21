import { onDocumentUpdated } from "firebase-functions/v2/firestore";
import { FieldValue, getFirestore } from "firebase-admin/firestore";
import * as logger from "firebase-functions/logger";
import { firestoreTriggerRegion } from "./region";
import { invoiceAmount, issueInvoice, markPaid } from "./invoices";

// ── Delivery auto-complete (receiver-pays) ──────────────────────────────────
// A multi-stop delivery gig whose receiver (not the host) pays the worker
// cash directly at the final drop-off (deliveryPayer: 'receiver', set at
// posting — post-gig.ts) has no host-mediated payment step to actually wait
// for: the host's "Gig Complete" / "Confirm the delivery" taps
// (host-gigs.ts's confirmReceiverPaysDelivery) are just a rubber-stamp on
// something that already happened without the host present. Without this,
// the worker's own device sits on "Waiting for payment to be processed…"
// (delivery_job_screen.dart) until a host notices and taps through two
// screens for a payment they were never part of.
//
// As soon as the worker's own device marks the last stop delivered (status
// → 'task_complete'), this does the host's and the worker's confirmation
// writes itself and jumps straight to 'completed' — gigPoints.ts already
// treats paymentInitiatedAt landing together with status 'completed' as
// "approval and completion arrived together" and credits accordingly, so
// skipping the intermediate 'payment' status is safe.
//
// Host-pays route gigs (and every non-delivery gig) are untouched — the
// host is the one physically handing over cash there, so that step can't be
// automated away. Delivery gigs are always single-worker
// (DeliveryTrackingPanel.tsx: "there's no sense in which a second worker is
// also 'on' this same route"), so only the gig doc itself is watched here,
// not a workers/{uid} slot doc.
const db = () => getFirestore();
const OPTS = { region: firestoreTriggerRegion(), maxInstances: 50 } as const;
const COLLECTIONS = ["quick_gigs", "open_gigs", "offered_gigs"] as const;

type Data = FirebaseFirestore.DocumentData;

const num = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);
const str = (v: unknown): string => (typeof v === "string" ? v : "");

function isReceiverPaysDelivery(gig: Data): boolean {
  const drops = gig.drops;
  return Array.isArray(drops) && drops.length > 0 && str(gig.deliveryPayer) === "receiver";
}

async function autoComplete(col: string, gigId: string, gig: Data, workerId: string) {
  if (!workerId) return;
  const pay = invoiceAmount({
    payType: str(gig.payType) || "flat",
    flatRate: num(gig.ratePerSlot) ?? num(gig.budget) ?? 0,
    hourlyRate: num(gig.hourlyRate),
    durationSeconds: num(gig.durationSeconds),
    estimateHours: num(gig.workDurationHours),
  });

  // Make sure the invoice exists before marking it paid — issueInvoice is
  // idempotent (no-ops if it's already there), so this is safe even if the
  // separate invoices.ts trigger is reacting to the same event concurrently.
  await issueInvoice(col, gigId, gig, null, workerId);

  const progress = {
    ...gig,
    paymentMethod: "cash",
    paidBy: "receiver",
    finalAmount: pay.amount,
  };

  await Promise.all([
    db()
      .collection(col)
      .doc(gigId)
      .update({
        status: "completed",
        paymentMethod: "cash",
        paidBy: "receiver",
        paymentInitiatedAt: FieldValue.serverTimestamp(),
        paymentConfirmedAt: FieldValue.serverTimestamp(),
        finalAmount: pay.amount,
      }),
    db().collection("users").doc(workerId).update({ slot: "AVAILABLE" }),
    markPaid(col, gigId, progress, workerId),
  ]);
  logger.info("[deliveryAutoComplete] auto-completed receiver-pays delivery", {
    collection: col,
    gigId,
    workerId,
  });
}

function gigTrigger(col: string) {
  return onDocumentUpdated({ ...OPTS, document: `${col}/{gigId}` }, async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;
    if ((num(after.workerSlots) ?? 1) > 1) return; // delivery gigs are always single-worker
    if (str(before.status) === "task_complete" || str(after.status) !== "task_complete") return;
    if (!isReceiverPaysDelivery(after)) return;
    const workerId = str(after.assignedWorkerId) || str(after.workerId);
    try {
      await autoComplete(col, event.params.gigId, after, workerId);
    } catch (e) {
      logger.error("[deliveryAutoComplete] failed", { collection: col, gigId: event.params.gigId, error: String(e) });
    }
  });
}

export const onQuickGigDeliveryAutoComplete = gigTrigger(COLLECTIONS[0]);
export const onOpenGigDeliveryAutoComplete = gigTrigger(COLLECTIONS[1]);
export const onOfferedGigDeliveryAutoComplete = gigTrigger(COLLECTIONS[2]);
