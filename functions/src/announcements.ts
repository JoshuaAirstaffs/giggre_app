import * as admin from "firebase-admin";
import * as logger from "firebase-functions/logger";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { firestoreTriggerRegion } from "./region";

// ── Scheduled announcements (advertisement pushes) ──────────────────────────
// Admins compose these on the admin site's Notifications page
// (giggre-admin app/api/admin/announcements/route.ts), which sends "now"
// pushes itself and saves scheduled ones as announcements/{id} with
// status "scheduled", `sendAt` (the next send) and `repeat`
// (none | daily | weekly | monthly, optional `until`). Every 5 minutes this
// sends the due ones and moves `sendAt` to the next time, or marks the doc
// "sent" when it doesn't repeat (sendAt is removed then, so the query below
// only ever sees active schedules).
//
// Delivery mirrors the admin route and push.ts: every token in
// users/{uid}.fcmTokens (banned users and accounts being deleted skipped,
// optionally one country), 500 per FCM call, dead tokens removed.

const FCM_LIMIT = 500;
const CHANNEL_ID = "announcements_v1";

const db = () => admin.firestore();

type Repeat = "none" | "daily" | "weekly" | "monthly";

/** Wall-clock parts of an instant in a zone. */
function partsIn(d: Date, tz: string) {
  const p = Object.fromEntries(
    new Intl.DateTimeFormat("en-US", {
      timeZone: tz, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit",
    }).formatToParts(d).map((x) => [x.type, x.value])
  );
  return { y: +p.year, mo: +p.month, d: +p.day, h: +p.hour, mi: +p.minute };
}

/** The instant a wall-clock time happens in a zone (same as giggre-admin lib/timeZones.ts zonedToUtc). */
function zonedToUtc(y: number, mo: number, d: number, h: number, mi: number, tz: string): Date {
  const want = Date.UTC(y, mo - 1, d, h, mi);
  let t = want;
  for (let i = 0; i < 2; i++) {
    const p = partsIn(new Date(t), tz);
    t += want - Date.UTC(p.y, p.mo - 1, p.d, p.h, p.mi);
  }
  return new Date(t);
}

/**
 * The first time after `now` that a repeating schedule starting at `from`
 * runs. Counted on the wall clock of `tz` (the zone the admin picked), so
 * "every day at 9:00 AM US Eastern" stays 9:00 AM across daylight saving.
 * Monthly keeps the first send's day of the month (clamped to the month's last day).
 */
function nextSendAt(from: Date, repeat: Repeat, now: number, tz: string): Date | null {
  if (repeat === "none") return null;
  const f = partsIn(from, tz);
  for (let n = 1; n < 100000; n++) {
    let y = f.y, mo = f.mo, d = f.d;
    if (repeat === "monthly") {
      const total = f.mo - 1 + n;
      y = f.y + Math.floor(total / 12);
      mo = (total % 12) + 1;
      d = Math.min(f.d, new Date(Date.UTC(y, mo, 0)).getUTCDate());
    } else {
      const day = new Date(Date.UTC(f.y, f.mo - 1, f.d + n * (repeat === "weekly" ? 7 : 1)));
      y = day.getUTCFullYear(); mo = day.getUTCMonth() + 1; d = day.getUTCDate();
    }
    const at = zonedToUtc(y, mo, d, f.h, f.mi, tz);
    if (at.getTime() > now) return at;
  }
  return null;
}

/** "Specific area" audience: users whose saved location is within radiusKm. */
interface Area { lat: number; lng: number; radiusKm: number }

function readArea(v: unknown): Area | null {
  if (!v || typeof v !== "object") return null;
  const a = v as Record<string, unknown>;
  const lat = Number(a.lat), lng = Number(a.lng), radiusKm = Number(a.radiusKm);
  if (![lat, lng, radiusKm].every(Number.isFinite) || Math.abs(lat) > 90 || Math.abs(lng) > 180 || radiusKm <= 0) return null;
  return { lat, lng, radiusKm };
}

function distanceKm(aLat: number, aLng: number, bLat: number, bLng: number) {
  const rad = Math.PI / 180;
  const dLat = (bLat - aLat) * rad, dLng = (bLng - aLng) * rad;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(aLat * rad) * Math.cos(bLat * rad) * Math.sin(dLng / 2) ** 2;
  return 6371 * 2 * Math.asin(Math.min(1, Math.sqrt(h)));
}

async function deliver(
  country: string,
  title: string,
  body: string,
  id: string,
  area: Area | null = null
) {
  const snap = await db()
    .collection("users")
    .select("fcmTokens", "countryCode", "isBanned", "pendingDeletion", "location")
    .get();
  const byToken = new Map<string, string>();
  let users = 0;
  for (const d of snap.docs) {
    const u = d.data();
    if (u.isBanned === true || u.pendingDeletion === true) continue;
    if (area) {
      // Users with no saved location can't be placed, so they're left out.
      const loc = u.location as admin.firestore.GeoPoint | undefined;
      if (!loc || distanceKm(area.lat, area.lng, loc.latitude, loc.longitude) > area.radiusKm) continue;
    } else if (country !== "ALL" && String(u.countryCode ?? "").toUpperCase() !== country) continue;
    const tokens = Array.isArray(u.fcmTokens)
      ? u.fcmTokens.filter((t: unknown): t is string => typeof t === "string" && !!t)
      : [];
    if (!tokens.length) continue;
    users++;
    for (const t of tokens) if (!byToken.has(t)) byToken.set(t, d.id);
  }

  const tokens = [...byToken.keys()];
  let success = 0;
  let failure = 0;
  const stale = new Map<string, string[]>();
  for (let i = 0; i < tokens.length; i += FCM_LIMIT) {
    const batch = tokens.slice(i, i + FCM_LIMIT);
    const res = await admin.messaging().sendEachForMulticast({
      tokens: batch,
      notification: { title, body },
      data: { type: "announcement", announcementId: id, channelId: CHANNEL_ID },
      android: {
        priority: "high",
        notification: { channelId: CHANNEL_ID, sound: "default" },
      },
      apns: { payload: { aps: { sound: "default" } } },
    });
    success += res.successCount;
    failure += res.failureCount;
    res.responses.forEach((r, j) => {
      const code = r.error?.code;
      if (
        !r.success &&
        (code === "messaging/invalid-registration-token" ||
          code === "messaging/registration-token-not-registered")
      ) {
        const uid = byToken.get(batch[j])!;
        stale.set(uid, [...(stale.get(uid) ?? []), batch[j]]);
      }
    });
  }
  await Promise.all(
    [...stale].map(([uid, dead]) =>
      db()
        .doc(`users/${uid}`)
        .update({ fcmTokens: admin.firestore.FieldValue.arrayRemove(...dead) })
        .catch(() => undefined)
    )
  );
  const removed = [...stale.values()].reduce((n, d) => n + d.length, 0);
  return { users, devices: byToken.size, success, failure, removed };
}

export const sendScheduledAnnouncements = onSchedule(
  {
    schedule: "every 5 minutes",
    timeZone: "Asia/Manila",
    region: firestoreTriggerRegion(),
    timeoutSeconds: 540,
  },
  async () => {
    const now = admin.firestore.Timestamp.now();
    const due = await db()
      .collection("announcements")
      .where("sendAt", "<=", now)
      .limit(20)
      .get();

    for (const doc of due.docs) {
      // Claim it, so an overlapping run (or a cancel) can't double-send.
      const claimed = await db().runTransaction(async (tx) => {
        const d = await tx.get(doc.ref);
        const a = d.data();
        if (!a || a.status !== "scheduled" || !(a.sendAt instanceof admin.firestore.Timestamp)) return null;
        if (a.sendAt.toMillis() > Date.now()) return null;
        tx.update(doc.ref, { status: "sending" });
        return a;
      });
      if (!claimed) continue;

      const repeat = (["daily", "weekly", "monthly"].includes(claimed.repeat) ? claimed.repeat : "none") as Repeat;
      const until = claimed.until instanceof admin.firestore.Timestamp ? claimed.until.toMillis() : null;
      const tz = typeof claimed.timeZone === "string" && claimed.timeZone ? claimed.timeZone : "Asia/Manila";
      // Counted from the first send (firstSendAt), so a monthly one started on the 31st doesn't drift to the 28th after February.
      const first = claimed.firstSendAt instanceof admin.firestore.Timestamp ? claimed.firstSendAt : claimed.sendAt;
      const next = nextSendAt(first.toDate(), repeat, Date.now(), tz);
      const more = !!next && (until == null || next.getTime() <= until);
      const FV = admin.firestore.FieldValue;

      try {
        const r = await deliver(
          String(claimed.country ?? "ALL"),
          String(claimed.title ?? ""),
          String(claimed.body ?? ""),
          doc.id,
          claimed.country === "AREA" ? readArea(claimed.area) : null
        );
        await doc.ref.update({
          ...r,
          status: more ? "scheduled" : "sent",
          sendAt: more ? admin.firestore.Timestamp.fromDate(next!) : FV.delete(),
          lastSentAt: admin.firestore.Timestamp.now(),
          sendCount: FV.increment(1),
          error: FV.delete(),
        });
        logger.info("announcement sent", { id: doc.id, ...r, next: more ? next!.toISOString() : null });
      } catch (err) {
        logger.error("announcement failed", { id: doc.id, error: String(err) });
        // A repeating one tries again at its next time; a one-off stops here.
        await doc.ref.update({
          status: more ? "scheduled" : "failed",
          sendAt: more ? admin.firestore.Timestamp.fromDate(next!) : FV.delete(),
          error: String(err).slice(0, 500),
        });
      }
    }
  }
);
