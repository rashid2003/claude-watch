/**
 * GET /app/v1/manifest.json — what the Mac and iPhone apps read at launch and every few hours: the minimum and
 * latest version per platform (below the minimum the app shows a blocking "Update required" screen) and
 * announcement cards. Content only, never code (App Store guideline 2.5.2).
 *
 * The JSON lives in `relay/app/manifest.json` and is bundled at deploy, so changing it means editing that file and
 * running `npm run deploy`. Schema: `AppManifest` in Sources/WatchProtocol/AppManifest.swift. Apps fail open: a
 * missing or broken manifest never blocks anyone, and they keep their last good copy.
 *
 * No Workers-only imports here, so `node --test` can load this file directly.
 */

const MAX_AGE = 300; // 5 minutes at the edge and in the app's HTTP stack

let memo: { body: string; etag: string } | undefined;

async function etagFor(body: string): Promise<string> {
  if (memo?.body === body) return memo.etag;
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(body));
  const hex = Array.from(new Uint8Array(digest).slice(0, 16), (b) => b.toString(16).padStart(2, "0")).join("");
  memo = { body, etag: `"${hex}"` };
  return memo.etag;
}

/** `If-None-Match` may list several tags, weak or strong, or `*`. */
function matches(header: string | null, etag: string): boolean {
  if (!header) return false;
  return header.split(",").some((t) => {
    const tag = t.trim().replace(/^W\//, "");
    return tag === "*" || tag === etag;
  });
}

export async function appManifest(req: Request, manifest: unknown): Promise<Response> {
  if (req.method !== "GET" && req.method !== "HEAD") {
    return new Response("method not allowed\n", { status: 405, headers: { Allow: "GET, HEAD" } });
  }
  const body = JSON.stringify(manifest);
  const etag = await etagFor(body);
  const headers: Record<string, string> = {
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": `public, max-age=${MAX_AGE}`,
    ETag: etag,
    "Access-Control-Allow-Origin": "*",
    "X-Content-Type-Options": "nosniff",
  };
  if (matches(req.headers.get("If-None-Match"), etag)) return new Response(null, { status: 304, headers });
  return new Response(req.method === "HEAD" ? null : body, { headers });
}
