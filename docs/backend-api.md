# JC Pad backend: the contract

JC Pad is one person's app. The backend is a Supabase project in the owner's personal account
(Postgres, Storage, one Edge Function). There is no sign-in: two random secrets gate everything.

| Secret | Who holds it | Can do |
| --- | --- | --- |
| **App key** (64 hex) | The owner's devices: iCloud Keychain, service `com.jmc.jcpad.personal-os`, account `capture-token`, synchronizable. Also the owner's iOS Shortcuts and the Chrome extension. | Everything under `/functions/v1/pos/api/…` below. |
| **Runner token** (64 hex) | The cloud agent environment, as `JCPAD_RUNNER_TOKEN`. | The five `runner_*` RPCs and the runner's media link. Nothing else. |

The database stores only the SHA-256 (hex) of each secret: tables `app_keys(hash text primary key, label text, created_at)`
and `runner_tokens(hash text primary key, label text, created_at)`. Revoking a secret is deleting its row.
Tables have row-level security on and no policies for `anon`/`authenticated`; only `security definer`
functions and the Edge Function (service role) touch them.

## Base URL

`https://<ref>.supabase.co/functions/v1/pos` is the "Personal OS origin" the app stores. It has a path,
so the app's origin validation must accept an HTTPS URL with a path (still no user, password, query or
fragment). Every request carries `Authorization: Bearer <app key>`. The function is deployed with
`verify_jwt = false` and checks the key itself: hash it, look it up in `app_keys`. A missing or wrong
key is `401 {"error":"unauthorized"}`. Dates are ISO 8601 with milliseconds, UTC
(`2026-11-03T14:05:00.000Z`). Ids are UUIDs (lowercase, with dashes). Errors are
`{"error":"<short fixed phrase>"}`; never echo request content in errors.

## Read Later

Table `read_later`: `id uuid`, `url text` (http/https, ≤ 2048), `title text` (≤ 500), `byline text`,
`site_name text`, `markdown text` (≤ 2,000,000 chars; empty string when extraction failed),
`saved_at timestamptz default now()`, `archived_at timestamptz`, `updated_at`. Unique on `url`:
saving a URL again returns the existing item (and re-extracts if its markdown was empty).

- `GET /api/reader?limit=<1..100, default 100>&cursor=<opaque>` → `{"items":[{"id","url","title","savedAt"}], "nextCursor": "<opaque>"|null}`
  Newest saved first, archived items excluded. The cursor is opaque to the client (e.g. base64 of `savedAt|id`).
- `GET /api/reader/<id>` → `{"item":{"id","url","title","byline":null|string,"siteName":null|string,"savedAt","archivedAt":null|date,"markdown"}}`; 404 when unknown.
- `POST /api/reader` with `{"url": "...", "title"?: "...", "html"?: "<full page html>"}` → `201 {"item":{"id","url","title","savedAt"}}`
  (200 when the URL was already saved). When `html` is given it is used instead of fetching (for pages
  behind a login, sent by the Chrome extension). Otherwise the function fetches the URL (10 s timeout,
  ≤ 5 MB, follows ≤ 5 redirects, http/https only, refuses private/loopback/link-local addresses) and
  extracts the article with Mozilla Readability, converted to Markdown (Turndown). Extraction failure
  still saves the link with empty markdown and the page `<title>` or the URL as title.
- `POST /api/reader/<id>/archive` → `{"ok":true}` (sets `archived_at`).
- Also accepts `application/x-www-form-urlencoded` `url=` for iOS Shortcuts convenience.

## Capture

Table `captures`: `id uuid`, `text text` (1..12000), `url text` null, `source text` (≤ 40, e.g.
`shortcut`, `app`, `web`, `chrome`), `created_at`, `filed_at timestamptz` null, `filed_path text` null.

- `POST /api/capture/smart/auto` and `POST /api/capture` with `{"text": "...", "url"?: "...", "source"?: "..."}`
  → `201 {"ok":true,"type":"capture","id":"<uuid>"}`. (The first path is what the app already calls.)
- `GET /api/capture/call-sheet` → `{"ok":true}`: an authenticated check that writes nothing.
- `GET /api/captures?limit=<1..200, default 100>` → `{"items":[{"id","text","url":null|string,"source","createdAt"}]}`:
  unfiled captures, oldest first. The app writes each into a note, then:
- `POST /api/captures/<id>/filed` with `{"path": "<library-relative note path>"}` → `{"ok":true}`. Idempotent.

## Feedback (the self-driving loop)

Tables (as in Panther, minus `user_id`/`email` since there is one owner):

`feedback`: `id uuid`, `text text` (1..5000), `platform text` (`ios`|`macos`), `app_version text` (≤ 40),
`status text` (`new`|`planned`|`in_progress`|`needs_input`|`done`|`wont_do`, default `new`),
`resolution text` (≤ 2000), `reply_to uuid` → feedback, `media_path text` (object path in the private
bucket `feedback-media`), `created_at`, `updated_at`.
Rate limit: 50 rows per day.

`feedback_tasks`: `id uuid`, `feedback_id uuid` → feedback on delete cascade, `title text` (1..200),
`status text` (`todo`|`doing`|`done`|`skipped`), `detail text` (≤ 2000), `commit_ref text` (≤ 64),
`created_at`, `updated_at`.

App endpoints (app key):

- `GET /api/feedback` → `{"items":[Item]}`, newest first, at most 200, where
  `Item = {"id","text","platform","appVersion","status","resolution":null|string,"replyTo":null|uuid,"hasMedia":bool,"createdAt","updatedAt","tasks":[{"id","title","status","detail":null|string,"commitRef":null|string,"updatedAt"}]}`
  (tasks oldest first).
- `POST /api/feedback` with `{"text","platform","appVersion","replyTo"?: uuid, "mediaPath"?: string}`
  → `201 {"id": "<uuid>"}`. Always inserted as `new`. When `replyTo` is set, the answered item (which
  must be `needs_input`) is set back to `planned` in the same transaction.
- `POST /api/feedback/<id>/status` with `{"status": "planned"|"wont_do"|"new", "resolution"?: string}` → `{"ok":true}`.
- `POST /api/feedback/media` → `{"path":"<uuid>.mp4","uploadUrl":"<signed upload URL>","token":"<upload token>"}`.
  The client `PUT`s the MP4 bytes (`Content-Type: video/mp4`, ≤ 200 MB) to `uploadUrl`, then sends
  `mediaPath: path` with the feedback.

Runner RPCs (PostgREST, `POST /rest/v1/rpc/<name>` with the publishable key as `apikey`; all
`security definer`, executable by `anon`, each takes the runner token first and raises on a bad one):

- `runner_queue(p_token)` → JSON array of actionable items, oldest first: every item in `new`, `planned`
  or `in_progress` (there is one owner, so all `new` items are the owner's). Each with `tasks`,
  `has_media`, and when `reply_to` is set, `question: {"id","text","resolution"}`.
- `runner_update_feedback(p_token, p_id, p_status, p_resolution default null)`
- `runner_add_task(p_token, p_feedback, p_title, p_status default 'todo')` → task id
- `runner_update_task(p_token, p_id, p_status, p_detail default null, p_commit default null)`
- `runner_media_path(p_token, p_id)` → the item's `media_path` when the item is actionable.

Edge Function `feedback-media` (`verify_jwt = false`): `POST {"token": "<runner token>", "id": "<feedback id>"}`
→ `{"url": "<10-minute signed download URL>"}` or `{"message": "..."}` with 4xx. Same as Panther's.

## What the app reads from its build

`Info.plist` key `JCPadAPIBase` (from the build setting `JCPAD_API_BASE` in
`apple/ECPad/Config/Release.xcconfig`) is the default Personal OS origin, so on a fresh install the owner
only pastes the app key in Settings. A saved origin in Settings overrides it.

## Deviations (backend)

Where the implementation (`supabase/`) goes beyond, or settles, what the contract above says:

- **Error replies.** Besides 401, the API uses: 400 for bad input (fixed phrases such as
  `bad url`, `bad text`, `bad limit`, `bad cursor`, `bad json`, `bad status`, `bad platform`,
  `bad path`), 404 `not found` (also for an id that is not a UUID), 405 `method not allowed`,
  409 `not waiting for input` (an answer whose `replyTo` item is not `needs_input`, or does not
  exist), 413 `too large` (a body over 12 MB or `html` over 5,000,000 characters), 429
  `too much feedback today` (the 51st item in 24 hours), 500 `server error`. The key is
  checked before routing, so an unknown path without a valid key is 401, not 404.
- **Read Later URLs** are stored in the WHATWG parser's normal form without the `#fragment`
  (`https://Example.com/a#b` is saved as `https://example.com/a`), so the same page is saved
  once. URLs with a user name or password are refused.
- **Saving an archived URL again** clears `archived_at`, so the item comes back to the list
  (still 200 with the existing item).
- **Title** on save: the client's `title` when given, else Readability's title, else the page's
  `<title>`, else the URL.
- **A fetch that is refused or fails** (private or loopback address, a redirect to one, more
  than 5 redirects, timeout, not HTML, over 5 MB, an HTTP error) is treated as an extraction
  failure: the link is saved with empty Markdown (201), never an error. The server never
  requests such an address. Hosts named `localhost`, `*.local`, `*.internal` or without a dot
  are refused before any lookup. Remaining gap: `fetch()` resolves the name again after the
  check, so a host whose DNS answer changes between the two lookups (DNS rebinding) is not
  fully covered; the Edge Runtime offers no way to pin the checked address.
- **Markdown links** are made absolute against the page URL; only http(s) and mailto links and
  http(s) images are kept (no `javascript:` or `data:` URLs).
- **Bodies**: every POST accepts JSON, `application/x-www-form-urlencoded` and
  `multipart/form-data` (string fields only). A body starting with `{` is read as JSON whatever
  its content type says (curl's `-d` sends a form type by default).
- **Capture**: `source` defaults to `app`; `url`, when given and not empty, must be http(s).
  `POST /api/captures/<id>/filed` keeps the first filing's time and path on repeated calls.
- **Feedback**: `appVersion` may be omitted (stored as null); `platform` is required.
  `mediaPath` must be exactly a lowercase `<uuid>.mp4`. The answered item goes back to
  `planned` in the insert trigger, so it is one statement and one transaction.
- **runner_queue** items carry, besides the listed fields: `id`, `text`, `platform`,
  `app_version`, `status`, `resolution`, `created_at`, `updated_at`, `reply_to` (uuid or null)
  and `question` (null when the item is not an answer). Tasks carry `id`, `title`, `status`,
  `detail`, `commit_ref`, `created_at`, `updated_at` (the last for the playbook's 3-hour
  overlap guard).
- **runner_add_task** has the four parameters listed (Panther's also took detail and commit);
  it refuses a blank title or one over 200 characters, and an unknown item, with a message.
  `runner_update_feedback` and `runner_update_task` raise `no such feedback` / `no such task`
  for an unknown id.
- **runner_media_path** is executable by `anon` as the contract says (Panther kept it to the
  service role). The path alone opens nothing: the bucket is private with no storage policies.
- **feedback-media** replies `{"url", "expires_in"}` on success and `{"error", "message"}` on a
  4xx, as Panther's does.
- **CORS**: the function answers `OPTIONS` without a key and sends
  `Access-Control-Allow-Origin: *` (the key is a bearer header, never a cookie).
- **Revoking a secret** by removing its row works in the dashboard's SQL editor; the migration
  guard refuses `delete from` in migrations, so a revoking migration overwrites the hash
  instead (`supabase/README.md`).
