import { DurableObject } from "cloudflare:workers";
import { needsNewToken, signProviderToken, type SignedToken } from "./push";

export interface SignerEnv {
  /** Wrangler secret: the text of the .p8 file. Unset: /v1/push answers 503. */
  APNS_KEY?: string;
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
}

/**
 * One instance (idFromName("apns")) that signs Apple's provider token for every room, so the whole relay uses the
 * same one: Apple refuses a provider that shows up with new tokens all the time.
 */
export class PushSigner extends DurableObject<SignerEnv> {
  private current?: SignedToken;

  constructor(ctx: DurableObjectState, env: SignerEnv) {
    super(ctx, env);
    ctx.blockConcurrencyWhile(async () => {
      this.current = await ctx.storage.get<SignedToken>("token");
    });
  }

  /** Null when the relay has no key. `rejected`: the token Apple just refused. */
  async token(rejected?: string): Promise<string | null> {
    const { APNS_KEY, APNS_KEY_ID, APNS_TEAM_ID } = this.env;
    if (!APNS_KEY || !APNS_KEY_ID || !APNS_TEAM_ID) return null;
    return this.ctx.blockConcurrencyWhile(async () => {
      const now = Date.now();
      if (needsNewToken(this.current, APNS_KEY_ID, now, rejected)) {
        this.current = { token: await signProviderToken(APNS_KEY, APNS_KEY_ID, APNS_TEAM_ID, now), at: now, keyId: APNS_KEY_ID };
        await this.ctx.storage.put("token", this.current);
      }
      return this.current!.token;
    });
  }
}
