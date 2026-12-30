import { onDocumentUpdated } from "firebase-functions/v2/firestore";
import { FieldValue, getFirestore } from "firebase-admin/firestore";
import * as logger from "firebase-functions/logger";
import { firestoreTriggerRegion } from "./region";
import { invoiceAmount, issueInvoice, markPaid } from "./invoices";

// ── Delivery auto-complete ───────────────────────────────────────────────────
// A multi-stop delivery gig (`drops` array, from DeliveryGigForm — items must
// already be paid for, post-gig.ts) pays the worker's delivery fee in cash at
// PICK-UP, per testers' real-world flow — not at the final drop-off. That
// payment happens entirely outside the app (handed over in person, same as
// cash always was), so by the time the worker's device marks the last stop
// delivered (status → 'task_complete'), there is nothing left for the host to
// confirm: the host's "Gig Complete" tap would just be a rubber-stamp on a
// payment that already happened before the route even started. Without this,
// the worker's own device sits on "Waiting for payment to be processed…"
// (delivery_job_screen.dart) until a host notices and taps through two
// screens for a payment they were never part of.
//
// As soon as the worker's own device marks the last stop delivered, this does
// the host's and the worker's confirmation writes itself and jumps straight
// to 'completed' — gigPoints.ts already treats paymentInitiatedAt landing
// together with status 'completed' as "approval and completion arrived
// together" and credits accordingly, so skipping the intermediate 'payment'
// status is safe.
//
// Every other delivery/errand/route gig (single dropoffLocation, no `drops`)
// is untouched — those still pay at the drop-off, so a host-pays one needs
// the host physically there. Delivery gigs (`drops`-array ones) are always
// single-worker (DeliveryTrackingPanel.tsx: "there's no sense in which a
// second worker is also 'on' this same route"), so only the gig doc itself is
// watched here, not a workers/{uid} slot doc.
const db = () => getFirestore();
const OPTS = { region: firestoreTriggerRegion(), maxInstances: 50 } as const;
const COLLECTIONS = ["quick_gigs", "open_gigs", "offered_gigs"] as const;

type Data = FirebaseFirestore.DocumentData;

const num = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);
const str = (v: unknown): string => (typeof v === "string" ? v : "");

function isMultiStopDelivery(gig: Data): boolean {
  const drops = gig.drops;
  return Array.isArray(drops) && drops.length > 0;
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

  // paidBy: "host" — the fee was paid by whoever's at pick-up (the host's
  // side), just before the route started rather than at the end.
  const progress = {
    ...gig,
    paymentMethod: "cash",
    paidBy: "host",
    finalAmount: pay.amount,
  };

  await Promise.all([
    db()
      .collection(col)
      .doc(gigId)
      .update({
        status: "completed",
        paymentMethod: "cash",
        paidBy: "host",
        paymentInitiatedAt: FieldValue.serverTimestamp(),
        paymentConfirmedAt: FieldValue.serverTimestamp(),
        finalAmount: pay.amount,
      }),
    db().collection("users").doc(workerId).update({ slot: "AVAILABLE" }),
    markPaid(col, gigId, progress, workerId),
  ]);
  logger.info("[deliveryAutoComplete] auto-completed multi-stop delivery (paid at pick-up)", {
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
    if (!isMultiStopDelivery(after)) return;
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
