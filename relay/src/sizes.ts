/**
 * Sizes of Mac → phone frames, as a coarse histogram of counters (no content, no ids): with wire protocol 5 a phone
 * keeps one stream for its whole foreground session and most frames are small deltas; the compressed snapshot is
 * the big one. Pure, so it is unit-tested without the Workers runtime (test/presence.test.ts).
 */

export const FRAME_SIZE_COUNTERS = [
  "mac_to_phone_le_256",  // frames ≤ 256 bytes (heartbeats, acks, most deltas)
  "mac_to_phone_le_1k",   // ≤ 1 KB (a prompt, a whole chat)
  "mac_to_phone_le_4k",   // ≤ 4 KB
  "mac_to_phone_le_16k",  // ≤ 16 KB (a compressed snapshot)
  "mac_to_phone_le_64k",  // ≤ 64 KB (a page of messages)
  "mac_to_phone_gt_64k",  // larger (an uncompressed snapshot from an old Mac, big message pages)
] as const;

export type FrameSizeCounter = (typeof FRAME_SIZE_COUNTERS)[number];

/** The histogram bucket a Mac → phone frame of `bytes` counts in. */
export function frameSizeBucket(bytes: number): FrameSizeCounter {
  if (bytes <= 256) return "mac_to_phone_le_256";
  if (bytes <= 1024) return "mac_to_phone_le_1k";
  if (bytes <= 4096) return "mac_to_phone_le_4k";
  if (bytes <= 16384) return "mac_to_phone_le_16k";
  if (bytes <= 65536) return "mac_to_phone_le_64k";
  return "mac_to_phone_gt_64k";
}
