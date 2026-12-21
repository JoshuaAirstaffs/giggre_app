import { onDocumentUpdated } from "firebase-functions/v2/firestore";
import { FieldValue, getFirestore, Timestamp } from "firebase-admin/firestore";
import * as logger from "firebase-functions/logger";
import { sendPushToUser } from "./push";
import { firestoreTriggerRegion } from "./region";

// ── Work Invoices ───────────────────────────────────────────────────────────
// Proof that a worker did a gig, shown to the host at payment and kept by
// both as the payment record. Written only here (firestore.rules lets the
// worker add a note and the host approve / dispute — nothing else).
//
//   task_complete  → invoice created ("submitted"), host notified
//   completed      → invoice marked "paid" with what was actually paid
//
// One invoice per worker: id = {collection}_{gigId}_{workerId}. Works for
// single-worker gigs (status on the gig doc) and multi-worker gigs (status
// on {gig}/workers/{workerId}). Amounts and times come from the gig and slot
// docs, never from the phone. Location is the public area only.
const OPTS = { region: firestoreTriggerRegion(), maxInstances: 100 } as const;
const COLLECTIONS = ["quick_gigs", "open_gigs", "offered_gigs"] as const;
const GIG_TYPE: Record<string, string> = {
  quick_gigs: "quick",
  open_gigs: "open",
  offered_gigs: "offered",
};
// Hourly gigs bill time worked, capped at this many times the host's estimate.
export const HOURLY_CAP_MULTIPLIER = 1.5;

type Data = FirebaseFirestore.DocumentData;

const db = () => getFirestore();
export const invoiceId = (col: string, gigId: string, workerId: string) =>
  `${col}_${gigId}_${workerId}`;

const num = (v: unknown): number | null =>
  typeof v === "number" && Number.isFinite(v) ? v : null;
const str = (v: unknown): string => (typeof v === "string" ? v : "");
const ts = (v: unknown): Timestamp | null => (v instanceof Timestamp ? v : null);

/** Pay for the invoice: flat rate, or minutes worked × hourly rate (capped). */
export function invoiceAmount(input: {
  payType: string;
  flatRate: number;
  hourlyRate: number | null;
  durationSeconds: number | null;
  estimateHours: number | null;
}) {
  if (input.payType !== "hourly" || input.hourlyRate == null || input.durationSeconds == null) {
    return { amount: input.flatRate, hoursWorked: null, hoursBilled: null, capped: false };
  }
  // Same rounding as the app's hourlyPayAmount: nearest minute.
  const hoursWorked = Math.round(input.durationSeconds / 60) / 60;
  const cap = input.estimateHours != null && input.estimateHours > 0
    ? input.estimateHours * HOURLY_CAP_MULTIPLIER
    : null;
  const hoursBilled = cap != null ? Math.min(hoursWorked, cap) : hoursWorked;
  const amount = Math.round(input.hourlyRate * hoursBilled * 100) / 100;
  return { amount, hoursWorked, hoursBilled, capped: cap != null && hoursWorked > cap };
}

async function nextInvoiceNumber(): Promise<string> {
  const year = new Date().getUTCFullYear();
  const ref = db().collection("counters").doc(`invoices_${year}`);
  const n = await db().runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const next = (num(snap.data()?.seq) ?? 0) + 1;
    tx.set(ref, { seq: next, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    return next;
  });
  return `GGR-${year}-${String(n).padStart(6, "0")}`;
}

export async function issueInvoice(col: string, gigId: string, gig: Data, slot: Data | null, workerId: string) {
  const id = invoiceId(col, gigId, workerId);
  const ref = db().collection("invoices").doc(id);
  if ((await ref.get()).exists) return; // already issued (retries, re-complete)

  const progress = slot ?? gig; // where the worker's times live
  const payType = str(gig.payType) || "flat";
  const flatRate =
    num(slot?.rate) ?? num(gig.ratePerSlot) ?? num(gig.budget) ?? 0;
  const pay = invoiceAmount({
    payType,
    flatRate,
    hourlyRate: num(gig.hourlyRate),
    durationSeconds: num(progress.durationSeconds),
    estimateHours: num(gig.workDurationHours),
  });

  const workerName =
    str(slot?.workerName) || str(gig.assignedWorkerName) || str(gig.workerName) || "Worker";
  const number = await nextInvoiceNumber();
  const created = await db().runTransaction(async (tx) => {
    if ((await tx.get(ref)).exists) return false;
    tx.create(ref, {
      number,
      status: "submitted",
      gigId,
      gigCollection: col,
      gigType: GIG_TYPE[col] ?? "",
      isSlot: slot != null,
      gigTitle: str(gig.title) || "Gig",
      gsins: str(gig.gsins) || null,
      gsku: str(gig.gsku) || null,
      // Public area only (gig docs hold the ~1 km location + area name).
      area: str(gig.address),
      workerId,
      workerName,
      hostId: str(gig.hostId),
      hostName: str(gig.hostName),
      currencyCode: str(slot?.currencyCode) || str(gig.currencyCode) || "USD",
      payType,
      flatRate: payType === "hourly" ? null : flatRate,
      hourlyRate: payType === "hourly" ? num(gig.hourlyRate) : null,
      estimateHours: num(gig.workDurationHours),
      hoursWorked: pay.hoursWorked,
      hoursBilled: pay.hoursBilled,
      capped: pay.capped,
      amount: pay.amount,
      acceptedAt:
        // Open gigs record the host picking the worker as selectedAt, quick
        // gigs as assignedAt; offered gigs (and slots) as acceptedAt.
        ts(progress.acceptedAt) ?? ts(progress.selectedAt) ?? ts(progress.assignedAt) ??
        ts(gig.acceptedAt) ?? ts(gig.selectedAt) ?? ts(gig.assignedAt),
      arrivedAt: ts(progress.arrivedAt),
      workStartedAt: ts(progress.workStartedAt),
      workCompletedAt: ts(progress.workCompletedAt),
      durationSeconds: num(progress.durationSeconds),
      hasDeliveryPhotos: Boolean(progress.pickupPhotoAt || progress.dropoffPhotoAt),
      workerNote: "",
      createdAt: FieldValue.serverTimestamp(),
    });
    return true;
  });
  if (!created) return;

  const hostId = str(gig.hostId);
  if (hostId) {
    await sendPushToUser(hostId, {
      title: "Work invoice received",
      body: `${workerName} finished "${str(gig.title) || "your gig"}". Review the invoice before you pay.`,
      channelId: "gig_worker_progress_v3",
      collapseKey: `invoice_${id}`,
      data: { type: "invoice", invoiceId: id, gigId, gigCollection: col },
    }).catch((e) => logger.warn("[invoices] host push failed", e));
  }
}

export async function markPaid(col: string, gigId: string, progress: Data, workerId: string) {
  const id = invoiceId(col, gigId, workerId);
  const ref = db().collection("invoices").doc(id);
  const updated = await db().runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists || snap.data()?.status === "paid") return null;
    const inv = snap.data()!;
    const paid = num(progress.finalAmount) ?? num(inv.amount) ?? 0;
    tx.update(ref, {
      status: "paid",
      paidAmount: paid,
      paymentMethod: str(progress.paymentMethod) || null,
      paidBy: str(progress.paidBy) || "host",
      adjustedFromInvoice: Math.abs(paid - (num(inv.amount) ?? paid)) > 0.009,
      adjustmentReason: str(progress.amountAdjustmentReason) || null,
      paidAt: ts(progress.paymentConfirmedAt) ?? FieldValue.serverTimestamp(),
    });
    return inv;
  });
  if (!updated) return;
  await sendPushToUser(workerId, {
    title: "Receipt ready",
    body: `Your invoice ${str(updated.number)} for "${str(updated.gigTitle)}" is marked paid.`,
    channelId: "gig_worker_progress_v3",
    collapseKey: `invoice_${id}`,
    data: { type: "invoice", invoiceId: id, gigId, gigCollection: col },
  }).catch((e) => logger.warn("[invoices] worker push failed", e));
}

async function voidInvoice(col: string, gigId: string, workerId: string) {
  const ref = db().collection("invoices").doc(invoiceId(col, gigId, workerId));
  const snap = await ref.get();
  if (!snap.exists || snap.data()?.status === "paid") return;
  await ref.update({ status: "void", voidedAt: FieldValue.serverTimestamp() });
}

function handle(col: string, gigId: string, before: Data, after: Data, gig: Data, slot: Data | null, workerId: string) {
  const was = str(before.status);
  const now = str(after.status);
  if (!workerId || was === now) return Promise.resolve();
  if (now === "task_complete") return issueInvoice(col, gigId, gig, slot, workerId);
  if (now === "completed") return markPaid(col, gigId, after, workerId);
  if (now === "cancelled") return voidInvoice(col, gigId, workerId);
  return Promise.resolve();
}

function gigTrigger(col: string) {
  return onDocumentUpdated({ ...OPTS, document: `${col}/{gigId}` }, async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;
    // Multi-worker gigs track each worker on their own slot doc.
    if ((num(after.workerSlots) ?? 1) > 1) return;
    const workerId = str(after.assignedWorkerId) || str(after.workerId);
    await handle(col, event.params.gigId, before, after, after, null, workerId);
  });
}

function slotTrigger(col: string) {
  return onDocumentUpdated({ ...OPTS, document: `${col}/{gigId}/workers/{workerId}` }, async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after || str(before.status) === str(after.status)) return;
    const gigSnap = await db().collection(col).doc(event.params.gigId).get();
    const gig = gigSnap.data();
    if (!gig) return;
    await handle(col, event.params.gigId, before, after, gig, after, event.params.workerId);
  });
}

export const onQuickGigInvoice = gigTrigger(COLLECTIONS[0]);
export const onOpenGigInvoice = gigTrigger(COLLECTIONS[1]);
export const onOfferedGigInvoice = gigTrigger(COLLECTIONS[2]);
export const onQuickGigSlotInvoice = slotTrigger(COLLECTIONS[0]);
export const onOpenGigSlotInvoice = slotTrigger(COLLECTIONS[1]);
export const onOfferedGigSlotInvoice = slotTrigger(COLLECTIONS[2]);
