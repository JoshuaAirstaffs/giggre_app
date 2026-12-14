import { onDocumentCreated } from "firebase-functions/v2/firestore";
import * as admin from "firebase-admin";
import { firestoreTriggerRegion } from "./region";

// ── Hire Me post view counts ────────────────────────────────────────────────
// A host's view of a worker's post is recorded by the app as
// hire_posts/{postId}/views/{hostUid} (one per host, create-only in the
// rules). Only the worker may read that list, since it says which hosts
// looked, so the total is copied here onto the post as `viewCount` for the
// host cards and the worker's My posts list to show.
//
// The count is RECOUNTED from views rather than incremented, so retries and
// near-simultaneous views always end with the right number.

export const onHirePostViewed = onDocumentCreated(
  {
    document: "hire_posts/{postId}/views/{viewerId}",
    region: firestoreTriggerRegion(),
    maxInstances: 20,
    retry: true,
  },
  async (event) => {
    // Don't keep retrying an event for hours if something is persistently wrong.
    if (Date.now() - Date.parse(event.time) > 60 * 60 * 1000) return;
    const postRef = admin.firestore().collection("hire_posts").doc(event.params.postId);
    const total = (await postRef.collection("views").count().get()).data().count;
    const snap = await postRef.get();
    if (!snap.exists) return; // post deleted meanwhile
    if (snap.get("viewCount") === total) return;
    // Doesn't touch updatedAt, so the post's "Posted" date stays put.
    await postRef.update({ viewCount: total });
  },
);
