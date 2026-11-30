// What the handler needs from Supabase. The live version uses the service role, server side
// only: runner_media_path (which refuses a wrong runner token) and a signed download link from
// the private feedback-media bucket.

import { createClient } from '@supabase/supabase-js';

export const MEDIA_BUCKET = 'feedback-media';

export class NotAllowed extends Error {}

export interface Store {
  /** The video path of an actionable feedback item, null when it has none. Throws NotAllowed for a bad token. */
  mediaPath(token: string, id: string): Promise<string | null>;
  /** A link that downloads the object for `seconds`, or null when the object is missing. */
  signedUrl(path: string, seconds: number): Promise<string | null>;
}

export function liveStore(url: string, serviceRoleKey: string): Store {
  const db = createClient(url, serviceRoleKey, { auth: { persistSession: false, autoRefreshToken: false } });
  return {
    async mediaPath(token, id) {
      const { data, error } = await db.rpc('runner_media_path', { p_token: token, p_id: id });
      if (error?.code === '42501') throw new NotAllowed();
      if (error) throw new Error(`runner_media_path: ${error.message}`);
      return (data as string | null) || null;
    },
    async signedUrl(path, seconds) {
      const { data, error } = await db.storage.from(MEDIA_BUCKET).createSignedUrl(path, seconds);
      return error || !data ? null : data.signedUrl;
    },
  };
}
