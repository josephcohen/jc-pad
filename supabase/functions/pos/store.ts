// What the handler needs from the database and storage. The live version uses the service
// role, server side only, after the handler has checked the app key. Rows are returned as the
// database has them (snake_case, timestamps as PostgREST writes them); the handler shapes the
// replies.

import { createClient } from '@supabase/supabase-js';
import type { Cursor } from './cursor.ts';

export interface ReaderSummaryRow {
  id: string;
  url: string;
  title: string;
  saved_at: string;
}

export interface ReaderRow extends ReaderSummaryRow {
  byline: string | null;
  site_name: string | null;
  archived_at: string | null;
  markdown: string;
}

export interface ReaderContent {
  title: string;
  byline: string | null;
  site_name: string | null;
  markdown: string;
}

export interface CaptureRow {
  id: string;
  text: string;
  url: string | null;
  source: string;
  created_at: string;
}

export interface TaskRow {
  id: string;
  title: string;
  status: string;
  detail: string | null;
  commit_ref: string | null;
  created_at: string;
  updated_at: string;
}

export interface FeedbackRow {
  id: string;
  text: string;
  platform: string | null;
  app_version: string | null;
  status: string;
  resolution: string | null;
  reply_to: string | null;
  media_path: string | null;
  created_at: string;
  updated_at: string;
  feedback_tasks: TaskRow[];
}

export interface NewFeedback {
  text: string;
  platform: string;
  app_version: string | null;
  reply_to: string | null;
  media_path: string | null;
}

/** A refusal the handler turns into a 4xx: too much feedback today, or an answer to an item not waiting for one. */
export class StoreRefused extends Error {
  constructor(readonly code: 'rate_limited' | 'not_waiting' | 'invalid') {
    super(code);
  }
}

export interface Store {
  /** True when the SHA-256 hex of an app key is in app_keys. */
  appKeyExists(hash: string): Promise<boolean>;

  /** Up to `limit` unarchived items, newest saved first, after the cursor's item. */
  readerPage(limit: number, after: Cursor | null): Promise<ReaderSummaryRow[]>;
  readerItem(id: string): Promise<ReaderRow | null>;
  /** The item saved under this exact URL, whether its markdown is empty, and whether it is archived. */
  readerByUrl(url: string): Promise<{ row: ReaderSummaryRow; empty: boolean; archived: boolean } | null>;
  /** Inserts an item; null when the URL is already saved (a concurrent save won). */
  readerInsert(url: string, content: ReaderContent): Promise<ReaderSummaryRow | null>;
  readerUpdate(id: string, content: ReaderContent): Promise<ReaderSummaryRow | null>;
  /** Sets archived_at (once). False when there is no such item. */
  readerArchive(id: string): Promise<boolean>;
  /** Clears archived_at, for a link saved again after it was archived. */
  readerUnarchive(id: string): Promise<void>;

  captureInsert(text: string, url: string | null, source: string): Promise<string>;
  /** Unfiled captures, oldest first. */
  capturesUnfiled(limit: number): Promise<CaptureRow[]>;
  /** Marks a capture filed (the first filing's time and path are kept). False when there is no such capture. */
  captureFiled(id: string, path: string): Promise<boolean>;

  /** Newest first, with tasks. */
  feedbackList(limit: number): Promise<FeedbackRow[]>;
  /** Throws StoreRefused for the rate limit or an answer to an item not waiting for input. */
  feedbackInsert(f: NewFeedback): Promise<string>;
  /** False when there is no such item. */
  feedbackSetStatus(id: string, status: string, resolution: string | null): Promise<boolean>;
  /** A signed URL the client PUTs the recording to, and its token. */
  mediaUploadUrl(path: string): Promise<{ uploadUrl: string; token: string }>;
}

export const MEDIA_BUCKET = 'feedback-media';

function failed(what: string, error: { message?: string; code?: string }): Error {
  return new Error(`${what}: ${error.code ?? ''} ${error.message ?? ''}`.trim());
}

export function liveStore(url: string, serviceRoleKey: string): Store {
  const db = createClient(url, serviceRoleKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const SUMMARY = 'id,url,title,saved_at';
  const TASKS = 'id,title,status,detail,commit_ref,created_at,updated_at';
  return {
    async appKeyExists(hash) {
      const { data, error } = await db.from('app_keys').select('hash').eq('hash', hash).maybeSingle();
      if (error) throw failed('app_keys', error);
      return data !== null;
    },

    async readerPage(limit, after) {
      let q = db.from('read_later').select(SUMMARY).is('archived_at', null);
      if (after) {
        // (saved_at, id) < (cursor): values quoted because timestamps contain ":" and ".".
        q = q.or(`saved_at.lt."${after.savedAt}",and(saved_at.eq."${after.savedAt}",id.lt.${after.id})`);
      }
      const { data, error } = await q.order('saved_at', { ascending: false }).order('id', { ascending: false }).limit(limit);
      if (error) throw failed('read_later page', error);
      return data as ReaderSummaryRow[];
    },

    async readerItem(id) {
      const { data, error } = await db.from('read_later')
        .select('id,url,title,byline,site_name,saved_at,archived_at,markdown').eq('id', id).maybeSingle();
      if (error) throw failed('read_later item', error);
      return data as ReaderRow | null;
    },

    async readerByUrl(u) {
      const { data, error } = await db.from('read_later').select(`${SUMMARY},archived_at`).eq('url', u).maybeSingle();
      if (error) throw failed('read_later by url', error);
      if (!data) return null;
      // A second small query, so a long article is not sent just to see whether it is empty.
      const { data: empty, error: e2 } = await db.from('read_later').select('id').eq('id', data.id).eq('markdown', '').maybeSingle();
      if (e2) throw failed('read_later empty', e2);
      const { archived_at, ...row } = data as ReaderSummaryRow & { archived_at: string | null };
      return { row, empty: empty !== null, archived: archived_at !== null };
    },

    async readerInsert(u, content) {
      const { data, error } = await db.from('read_later').insert({ url: u, ...content }).select(SUMMARY).single();
      if (error?.code === '23505') return null;
      if (error) throw failed('read_later insert', error);
      return data as ReaderSummaryRow;
    },

    async readerUpdate(id, content) {
      const { data, error } = await db.from('read_later').update(content).eq('id', id).select(SUMMARY).maybeSingle();
      if (error) throw failed('read_later update', error);
      return data as ReaderSummaryRow | null;
    },

    async readerArchive(id) {
      const { data, error } = await db.from('read_later').select('id,archived_at').eq('id', id).maybeSingle();
      if (error) throw failed('read_later archive', error);
      if (!data) return false;
      if (data.archived_at === null) {
        const { error: e2 } = await db.from('read_later').update({ archived_at: new Date().toISOString() })
          .eq('id', id).is('archived_at', null);
        if (e2) throw failed('read_later archive', e2);
      }
      return true;
    },

    async readerUnarchive(id) {
      const { error } = await db.from('read_later').update({ archived_at: null }).eq('id', id);
      if (error) throw failed('read_later unarchive', error);
    },

    async captureInsert(text, u, source) {
      const { data, error } = await db.from('captures').insert({ text, url: u, source }).select('id').single();
      if (error) throw failed('captures insert', error);
      return (data as { id: string }).id;
    },

    async capturesUnfiled(limit) {
      const { data, error } = await db.from('captures').select('id,text,url,source,created_at').is('filed_at', null)
        .order('created_at', { ascending: true }).order('id', { ascending: true }).limit(limit);
      if (error) throw failed('captures list', error);
      return data as CaptureRow[];
    },

    async captureFiled(id, path) {
      const { data, error } = await db.from('captures').select('id,filed_at').eq('id', id).maybeSingle();
      if (error) throw failed('captures filed', error);
      if (!data) return false;
      if (data.filed_at === null) {
        const { error: e2 } = await db.from('captures').update({ filed_at: new Date().toISOString(), filed_path: path })
          .eq('id', id).is('filed_at', null);
        if (e2) throw failed('captures filed', e2);
      }
      return true;
    },

    async feedbackList(limit) {
      const { data, error } = await db.from('feedback')
        .select(`id,text,platform,app_version,status,resolution,reply_to,media_path,created_at,updated_at,feedback_tasks(${TASKS})`)
        .order('created_at', { ascending: false })
        .order('created_at', { referencedTable: 'feedback_tasks', ascending: true })
        .limit(limit);
      if (error) throw failed('feedback list', error);
      return data as FeedbackRow[];
    },

    async feedbackInsert(f) {
      const { data, error } = await db.from('feedback').insert(f).select('id').single();
      if (error?.code === 'P0001') throw new StoreRefused('rate_limited');
      if (error?.code === '22023') throw new StoreRefused('not_waiting');
      if (error?.code === '23514' || error?.code === '23503') throw new StoreRefused('invalid');
      if (error) throw failed('feedback insert', error);
      return (data as { id: string }).id;
    },

    async feedbackSetStatus(id, status, resolution) {
      const change: Record<string, string> = { status };
      if (resolution !== null) change.resolution = resolution;
      const { data, error } = await db.from('feedback').update(change).eq('id', id).select('id').maybeSingle();
      if (error) throw failed('feedback status', error);
      return data !== null;
    },

    async mediaUploadUrl(path) {
      const { data, error } = await db.storage.from(MEDIA_BUCKET).createSignedUploadUrl(path);
      if (error || !data) throw new Error(`signed upload: ${error?.message ?? 'no data'}`);
      return { uploadUrl: data.signedUrl, token: data.token };
    },
  };
}
