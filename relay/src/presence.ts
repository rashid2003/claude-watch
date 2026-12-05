/**
 * Why a Mac is off the relay, for phones that try to reach it meanwhile. The Mac sends `{"t":"away","why":"sleep"}`
 * on its control socket before it sleeps; a control socket that just closes means "gone". Phones that ask with
 * `?presence=1` get `mac offline;since=<epoch s>;why=<sleep|gone>` as the close reason; older phones match the bare
 * "mac offline" exactly, so they keep getting just that. Must stay under the 123-byte close-reason limit.
 */

export interface Away {
  why: string;
  at: number; // ms
}

export interface Presence {
  away?: Away;
  lastSeen?: number; // ms: when the control socket closed without an away
}

const WHY = /^[a-z]{1,16}$/;

/** The `why` of a control `away` frame, or null for anything else (pings never get here: auto-response). */
export function parseAway(msg: string | ArrayBuffer): string | null {
  if (typeof msg !== "string" || msg.length > 200) return null;
  try {
    const o = JSON.parse(msg) as { t?: unknown; why?: unknown };
    if (o?.t !== "away") return null;
    return typeof o.why === "string" && WHY.test(o.why) ? o.why : "away";
  } catch {
    return null;
  }
}

export function offlineReason(p: Presence, detailed: boolean): string {
  const base = "mac offline";
  if (!detailed) return base;
  const secs = (ms: number) => Math.floor(ms / 1000);
  if (p.away) return `${base};since=${secs(p.away.at)};why=${p.away.why}`;
  if (p.lastSeen) return `${base};since=${secs(p.lastSeen)};why=gone`;
  return base;
}
