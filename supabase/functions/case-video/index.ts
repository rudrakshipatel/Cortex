// =============================================================================
// Curion — lecture videos of simulator cases
//
// The MP4s live in S3-compatible storage (Cloudflare R2), in a PRIVATE bucket. This
// function only hands out links that expire; the file never passes through it.
//
// POST { action, case_id, … }
//   play                      signed-in player who has finished this case
//                             → { video: { url, duration_seconds, poster_seconds } } or { video: null }
//   upload  { bytes }         admin → { url, key }: PUT the MP4 there (video/mp4)
//   save    { key, duration_seconds?, poster_seconds? }  admin, after the upload → { ok }
//   preview                   admin → same as play
//   remove                    admin → { ok }
//
// Env: VIDEO_S3_ENDPOINT (https://<account>.r2.cloudflarestorage.com), VIDEO_S3_BUCKET,
//      VIDEO_S3_KEY_ID, VIDEO_S3_SECRET, VIDEO_S3_REGION (default "auto").
// =============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { AwsClient } from "https://esm.sh/aws4fetch@1.0.20";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
/** One upload request may carry just under 5 GiB; 2 GB is far more than a lecture needs. */
export const MAX_BYTES = 2_000_000_000;
const UPLOAD_SECONDS = 2 * 3600;
const PLAY_SECONDS = 6 * 3600;

function storage() {
  const [endpoint, bucket, accessKeyId, secretAccessKey] =
    ["VIDEO_S3_ENDPOINT", "VIDEO_S3_BUCKET", "VIDEO_S3_KEY_ID", "VIDEO_S3_SECRET"].map((k) => Deno.env.get(k)?.trim());
  if (!endpoint || !bucket || !accessKeyId || !secretAccessKey) return null;
  const aws = new AwsClient({ accessKeyId, secretAccessKey, service: "s3", region: Deno.env.get("VIDEO_S3_REGION") ?? "auto", retries: 2 });
  const address = (key: string) => `${endpoint.replace(/\/+$/, "")}/${bucket}/${key}`;
  return {
    link: async (method: "GET" | "PUT", key: string, seconds: number) =>
      (await aws.sign(`${address(key)}?X-Amz-Expires=${seconds}`, { method, aws: { signQuery: true } })).url,
    /** The stored file's size, or null when it isn't there. */
    size: async (key: string): Promise<number | null> => {
      const r = await aws.fetch(address(key), { method: "HEAD", signal: AbortSignal.timeout(15_000) });
      if (r.status === 404) return null;
      if (!r.ok) throw new Error(`storage answered ${r.status}`);
      return Number(r.headers.get("content-length") ?? 0);
    },
    remove: async (key: string) => {
      const r = await aws.fetch(address(key), { method: "DELETE", signal: AbortSignal.timeout(15_000) });
      if (!r.ok && r.status !== 404) throw new Error(`storage answered ${r.status}`);
    },
  };
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  const url = Deno.env.get("SUPABASE_URL")!;
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const uid = token ? (await createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!).auth.getUser(token)).data?.user?.id : undefined;
  if (!uid) return json({ error: "Please sign in." }, 401);

  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  const caseId = typeof body?.case_id === "string" ? body.case_id.toLowerCase() : "";
  if (!UUID.test(caseId)) return json({ error: "Unknown case." }, 400);

  const service = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const files = storage();
  const row = async () => {
    const { data, error } = await service.from("simulator_case_videos")
      .select("object_key,duration_seconds,poster_seconds").eq("case_id", caseId).maybeSingle();
    if (error) throw error;
    return data as { object_key: string; duration_seconds: number | null; poster_seconds: number | null } | null;
  };
  const video = async () => {
    const found = files ? await row() : null;
    return found && files
      ? { url: await files.link("GET", found.object_key, PLAY_SECONDS), duration_seconds: found.duration_seconds, poster_seconds: found.poster_seconds }
      : null;
  };

  try {
    if (body.action === "play") {
      // A lecture gives the diagnosis away: only for a case this player has finished.
      const { data: finished, error } = await service.from("simulator_encounters")
        .select("id").eq("user_id", uid).eq("case_id", caseId).eq("status", "completed").limit(1);
      if (error) throw error;
      return json({ video: finished?.length ? await video() : null });
    }

    const { data: admin } = await service.from("admins").select("id").eq("id", uid).maybeSingle();
    if (!admin) return json({ error: "Admins only." }, 403);
    if (!files) return json({ error: "The video storage isn't set up on the server yet." }, 503);

    switch (body.action) {
      case "preview":
        return json({ video: await video() });

      case "upload": {
        const bytes = Number(body.bytes);
        if (!Number.isFinite(bytes) || bytes <= 0) return json({ error: "This video is empty." }, 400);
        if (bytes > MAX_BYTES) return json({ error: "This video is larger than 2 GB. Export a smaller version first." }, 400);
        const { data: found } = await service.from("simulator_cases").select("id").eq("id", caseId).is("owner_id", null).maybeSingle();
        if (!found) return json({ error: "Save the case first, then add its video." }, 404);
        // A new name every time: a replaced video is never served from an old copy.
        const key = `cases/${caseId}/${crypto.randomUUID()}.mp4`;
        return json({ url: await files.link("PUT", key, UPLOAD_SECONDS), key });
      }

      case "save": {
        const key = typeof body.key === "string" ? body.key : "";
        if (!key.startsWith(`cases/${caseId}/`) || !UUID.test(key.slice(`cases/${caseId}/`.length, -4)) || !key.endsWith(".mp4")) {
          return json({ error: "This upload doesn't belong to the case." }, 400);
        }
        const bytes = await files.size(key);
        if (!bytes) return json({ error: "The video didn't arrive. Upload it again." }, 409);
        const seconds = Math.round(Number(body.duration_seconds));
        // The moment shown before Play. A replaced video never keeps the old one's.
        const poster = typeof body.poster_seconds === "number" && body.poster_seconds >= 0 && body.poster_seconds < 3600
          ? Math.round(body.poster_seconds * 10) / 10 : null;
        const before = await row();
        const { error } = await service.from("simulator_case_videos").upsert({
          case_id: caseId, object_key: key, bytes, duration_seconds: seconds > 0 ? seconds : null, poster_seconds: poster,
          updated_at: new Date().toISOString(),
        });
        if (error) throw error;
        // The new one is in place; a leftover file only costs a little space.
        if (before && before.object_key !== key) {
          await files.remove(before.object_key).catch((e) => console.error("case-video leftover", before.object_key, String(e)));
        }
        return json({ ok: true });
      }

      case "remove": {
        const before = await row();
        const { error } = await service.from("simulator_case_videos").delete().eq("case_id", caseId);
        if (error) throw error;
        if (before) await files.remove(before.object_key).catch((e) => console.error("case-video leftover", before.object_key, String(e)));
        return json({ ok: true });
      }

      default:
        return json({ error: "Unknown action." }, 400);
    }
  } catch (e) {
    console.error("case-video", body.action, (e as Error)?.message ?? JSON.stringify(e));
    return json({ error: "The video server had a problem. Try again." }, 502);
  }
});
