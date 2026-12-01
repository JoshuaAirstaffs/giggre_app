#!/usr/bin/env node
// One-time migration for gig location privacy
// (lib/core/services/gig_location_privacy.dart, firestore.rules
// "Gig location privacy").
//
// 1. Gigs (quick_gigs, open_gigs, offered_gigs) not yet migrated: copies the
//    exact location, address, place and drop-off into
//    {gig}/private/location, then replaces them on the public doc with the
//    ~1 km point and the area name, and sets locationPrecision: "approx".
// 2. Users: rounds the saved `location` to ~1 km (same as the app now does).
//
// Same rounding as the app, so re-running changes nothing. Deploy the new
// firestore.rules, functions and app/website FIRST, then run this.
//
// Uses your Firebase CLI login (run `firebase login` first). Dry run by
// default — prints what it would change; pass --apply to write.
//
//   node tools/migrate-location-privacy.mjs --project simpleproject-8ff7a
//   node tools/migrate-location-privacy.mjs --project simpleproject-8ff7a --apply
//   node tools/migrate-location-privacy.mjs --project giggre-prod            # dry run
//   node tools/migrate-location-privacy.mjs --project giggre-prod --apply    # prod: only with sign-off

import { createRequire } from "node:module";
import { execSync } from "node:child_process";
import path from "node:path";

const require = createRequire(import.meta.url);
const args = process.argv.slice(2);
const project = args[args.indexOf("--project") + 1];
const apply = args.includes("--apply");
if (!args.includes("--project") || !project || project.startsWith("--")) {
  console.error("Usage: node tools/migrate-location-privacy.mjs --project <projectId> [--apply]");
  process.exit(1);
}

const ft = path.join(execSync("npm root -g").toString().trim(), "firebase-tools");
const auth = require(path.join(ft, "lib/auth.js"));
const { configstore } = require(path.join(ft, "lib/configstore.js"));
const tokens = configstore.get("tokens");
if (!tokens?.refresh_token) {
  console.error("Not logged in. Run `firebase login` first.");
  process.exit(1);
}
const { access_token: token } = await auth.getAccessToken(tokens.refresh_token, []);
const root = `projects/${project}/databases/(default)/documents`;
const base = `https://firestore.googleapis.com/v1/${root}`;
const headers = { Authorization: `Bearer ${token}`, "Content-Type": "application/json" };

// ── Same maths as GigLocationPrivacy.approxPoint / approximateCoords ──────
const roundHalfAway = (x) => Math.sign(x) * Math.round(Math.abs(x));
function approxPoint(lat, lng, seed) {
  const rLat = roundHalfAway(lat * 100) / 100;
  const rLng = roundHalfAway(lng * 100) / 100;
  let h = 17;
  for (let i = 0; i < seed.length; i++) h = (h * 31 + seed.charCodeAt(i)) & 0x7fffffff;
  const dLat = ((h % 1000) / 1000 - 0.5) * 0.006;
  const dLng = ((Math.floor(h / 1000) % 1000) / 1000 - 0.5) * 0.006;
  return { latitude: rLat + dLat, longitude: rLng + dLng };
}

// ── Same as gigAreaLabel (lib/core/utils/gig_area.dart) ──────────────────
const PLACEHOLDERS = new Set(["gps location ready", "selected location", "could not get address", "location ready", "detecting location..."]);
const PLUS = /^[23456789CFGHJMPQRVWX]{2,8}\+[23456789CFGHJMPQRVWX]{0,3}[,\s]*/i;
const AREA_KEYS = new Set(["city", "province", "state", "region", "county", "country", "countryCode"]);
function areaLabel(address, place) {
  const city = place.city;
  const upper = place.province ?? place.state ?? place.region ?? place.county;
  const fromPlace = [];
  if (city) fromPlace.push(city);
  if (upper && upper !== city) fromPlace.push(upper);
  if (fromPlace.length) return fromPlace.join(", ");
  address = (address ?? "").trim().replace(PLUS, "").trim();
  if (!address || PLACEHOLDERS.has(address.toLowerCase())) return "";
  const segs = address.split(",").map((s) => s.trim()).filter(Boolean);
  if (segs.length <= 1) {
    const only = segs[0] ?? "";
    return /\d/.test(only) ? "" : only;
  }
  const rest = segs.slice(1)
    .map((s) => s.replace(/\b\d{3,6}\b/g, "").trim())
    .filter((s) => s && !/^\d/.test(s));
  if (!rest.length) return "";
  return rest.length <= 2 ? rest.join(", ") : rest.slice(-2).join(", ");
}

// ── REST value helpers ───────────────────────────────────────────────────
const strMap = (v) => {
  const out = {};
  for (const [k, x] of Object.entries(v?.mapValue?.fields ?? {})) if (x.stringValue !== undefined) out[k] = x.stringValue;
  return out;
};
const toMapValue = (obj) => ({ mapValue: { fields: Object.fromEntries(Object.entries(obj).map(([k, v]) => [k, { stringValue: v }])) } });
const areaOnly = (obj) => Object.fromEntries(Object.entries(obj).filter(([k]) => AREA_KEYS.has(k)));

async function patch(name, fields, mask, mustExist) {
  const q = mask.map((f) => `updateMask.fieldPaths=${encodeURIComponent(f)}`).join("&");
  const r = await fetch(`https://firestore.googleapis.com/v1/${name}?${q}${mustExist ? "&currentDocument.exists=true" : ""}`, {
    method: "PATCH", headers, body: JSON.stringify({ fields }),
  });
  if (!r.ok) throw new Error((await r.text()).slice(0, 200));
}

async function* listDocs(collection, mask) {
  let pageToken = "";
  do {
    const m = mask.map((f) => `mask.fieldPaths=${encodeURIComponent(f)}`).join("&");
    const res = await fetch(`${base}/${collection}?pageSize=300&${m}${pageToken ? `&pageToken=${encodeURIComponent(pageToken)}` : ""}`, { headers });
    const page = await res.json();
    if (!res.ok) throw new Error(`List ${collection} failed: ${JSON.stringify(page).slice(0, 300)}`);
    for (const d of page.documents ?? []) yield d;
    pageToken = page.nextPageToken ?? "";
  } while (pageToken);
}

console.log(`${apply ? "APPLY" : "DRY RUN"} on ${project}`);
const EXACT = ["location", "address", "place", "dropoffLocation", "dropoffAddress", "dropoffPlace"];
let failed = 0;

for (const col of ["quick_gigs", "open_gigs", "offered_gigs"]) {
  let scanned = 0, todo = 0, done = 0;
  for await (const doc of listDocs(col, [...EXACT, "hostId", "locationPrecision"])) {
    scanned++;
    const f = doc.fields ?? {};
    if (f.locationPrecision?.stringValue === "approx" || !f.location?.geoPointValue) continue;
    todo++;
    if (!apply) continue;
    const id = doc.name.split("/").pop();
    try {
      // 1. Private copy of the exact fields (first, so nothing is lost).
      const priv = { hostId: f.hostId ?? { stringValue: "" } };
      for (const k of EXACT) if (f[k] !== undefined) priv[k] = f[k];
      await patch(`${doc.name}/private/location`, priv, Object.keys(priv), false);

      // 2. Public doc: ~1 km point, area name, area-only place.
      const place = strMap(f.place);
      const pub = {
        location: { geoPointValue: approxPoint(f.location.geoPointValue.latitude ?? 0, f.location.geoPointValue.longitude ?? 0, id) },
        address: { stringValue: areaLabel(f.address?.stringValue ?? "", place) },
        locationPrecision: { stringValue: "approx" },
      };
      if (f.place) pub.place = toMapValue(areaOnly(place));
      if (f.dropoffLocation?.geoPointValue) {
        const dp = strMap(f.dropoffPlace);
        const g = f.dropoffLocation.geoPointValue;
        pub.dropoffLocation = { geoPointValue: approxPoint(g.latitude ?? 0, g.longitude ?? 0, `${id}-dropoff`) };
        pub.dropoffAddress = { stringValue: areaLabel(f.dropoffAddress?.stringValue ?? "", dp) };
        if (f.dropoffPlace) pub.dropoffPlace = toMapValue(areaOnly(dp));
      }
      await patch(doc.name, pub, Object.keys(pub), true);
      done++;
    } catch (e) {
      failed++;
      console.error(`  ${col}/${id}: ${e.message}`);
    }
  }
  console.log(`${col}: scanned ${scanned}, to migrate ${todo}${apply ? `, migrated ${done}` : ""}`);
}

{
  let scanned = 0, todo = 0, done = 0;
  for await (const doc of listDocs("users", ["location"])) {
    scanned++;
    const g = doc.fields?.location?.geoPointValue;
    if (!g) continue;
    const uid = doc.name.split("/").pop();
    const a = approxPoint(g.latitude ?? 0, g.longitude ?? 0, uid);
    if (Math.abs(a.latitude - (g.latitude ?? 0)) < 1e-9 && Math.abs(a.longitude - (g.longitude ?? 0)) < 1e-9) continue;
    todo++;
    if (!apply) continue;
    try {
      await patch(doc.name, { location: { geoPointValue: a } }, ["location"], true);
      done++;
    } catch (e) {
      failed++;
      console.error(`  users/${uid}: ${e.message}`);
    }
  }
  console.log(`users: scanned ${scanned}, locations to round ${todo}${apply ? `, rounded ${done}` : ""}`);
}

if (failed) console.log(`Failed: ${failed}`);
if (!apply) console.log("Dry run — nothing written. Re-run with --apply to write.");
