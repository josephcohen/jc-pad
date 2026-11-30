# JC Pad backend (Supabase)

One owner, no sign-in. The contract is `docs/backend-api.md`. What is here:

- `migrations/`: tables `app_keys`, `runner_tokens`, `feedback`, `feedback_tasks`, `read_later`,
  `captures`; the private bucket `feedback-media`; the five `runner_*` functions. No secret or
  hash is in them: the owner adds those in two migrations of their own (below).
- `functions/pos/`: the API the app, iOS Shortcuts and the Chrome extension call
  (`/functions/v1/pos/api/...`). It checks the app key itself (`verify_jwt = false`).
- `functions/feedback-media/`: a ten-minute link to a feedback recording, for the runner.
- `tests/`: pgTAP tests. Each function folder has `deno test` unit tests.

## Set up the hosted project

1. In the Supabase dashboard (personal account), create a project. Note its ref (the
   `<ref>` in `https://<ref>.supabase.co`) and, under Project Settings, API Keys, the
   publishable key (`sb_publishable_...`).
2. Link this folder to it (from the repo root):

   ```sh
   supabase login
   supabase link --project-ref <ref>
   ```

3. Make the two secrets and their SHA-256 fingerprints. Keep the secrets out of git and out of
   chat; only the fingerprints go into migrations.

   ```sh
   KEY=$(openssl rand -hex 32)            # the app key
   TOKEN=$(openssl rand -hex 32)          # the runner token
   printf %s "$KEY" | shasum -a 256       # fingerprint of the app key
   printf %s "$TOKEN" | shasum -a 256     # fingerprint of the runner token
   ```

   On Linux, `sha256sum` does the same as `shasum -a 256`. Use `printf %s`, not `echo`: a
   trailing newline changes the hash.

4. Add two migrations with the fingerprints (64 lowercase hex characters each), with
   timestamps after the existing ones:

   `supabase/migrations/20261202000000_owner_app_key.sql`

   ```sql
   -- The owner's app key (devices, Shortcuts, Chrome extension). Only its SHA-256 is stored.
   insert into public.app_keys (hash, label)
   values ('<sha-256 of the app key>', 'owner devices')
   on conflict (hash) do nothing;
   ```

   `supabase/migrations/20261202000100_runner_token.sql`

   ```sql
   -- The cloud runner's token (JCPAD_RUNNER_TOKEN). Only its SHA-256 is stored.
   insert into public.runner_tokens (hash, label)
   values ('<sha-256 of the runner token>', 'cloud runner')
   on conflict (hash) do nothing;
   ```

5. Deploy the database and the functions:

   ```sh
   supabase db push
   supabase functions deploy pos --no-verify-jwt
   supabase functions deploy feedback-media --no-verify-jwt
   ```

6. Storage: recordings may be up to 200 MB, but the project's global upload limit (Storage
   settings) caps every bucket. The Free plan allows 50 MB; raise it where the plan allows.

7. Hand out the secrets:
   - App: Settings, Personal OS origin `https://<ref>.supabase.co/functions/v1/pos`, and the
     app key (stored in the Keychain). Shortcuts and the Chrome extension take the same two.
   - Runner: `JCPAD_RUNNER_TOKEN` in the cloud environment. Replace the two placeholders in
     `selfdrive/queue.sh` (`REPLACE_WITH_REF`, `REPLACE_WITH_PUBLISHABLE_KEY`) or set
     `JCPAD_SUPABASE_URL` and `JCPAD_SUPABASE_KEY` there too. On a Mac, a file
     `~/.config/jcpad/runner.env` with `SUPABASE_URL=`, `SUPABASE_KEY=` and `RUNNER_TOKEN=`
     takes their place.

### Revoking a secret

Remove its row in the dashboard's SQL editor (`app_keys` or `runner_tokens`). The migration
guard refuses removals in migrations, so a migration that revokes one overwrites the hash with
one nobody holds instead:

```sql
update public.app_keys
set hash = encode(sha256(convert_to(gen_random_uuid()::text || clock_timestamp()::text, 'UTF8')), 'hex'),
    label = 'revoked'
where hash = '<sha-256 of the old key>';
```

## Try it

```sh
POS=https://<ref>.supabase.co/functions/v1/pos
KEY=<the app key>

# Is the key right? (writes nothing)
curl -s "$POS/api/capture/call-sheet" -H "Authorization: Bearer $KEY"

# Save a link to Read Later (the function fetches and extracts the article)
curl -s -X POST "$POS/api/reader" -H "Authorization: Bearer $KEY" \
  -H 'Content-Type: application/json' -d '{"url": "https://example.com/some-article"}'

# The same as a form, as an iOS Shortcut would send it
curl -s -X POST "$POS/api/reader" -H "Authorization: Bearer $KEY" --data-urlencode 'url=https://example.com/'

# List Read Later, newest first; pass nextCursor back as ?cursor= for the next page
curl -s "$POS/api/reader?limit=20" -H "Authorization: Bearer $KEY"

# Capture a thought, then list the unfiled captures
curl -s -X POST "$POS/api/capture" -H "Authorization: Bearer $KEY" \
  -H 'Content-Type: application/json' -d '{"text": "Call the bank", "source": "shortcut"}'
curl -s "$POS/api/captures" -H "Authorization: Bearer $KEY"
```

The runner's side: `selfdrive/queue.sh count`, `list`, `status`, `task`, `task-status`, `media`.

## Local stack and tests

```sh
supabase start                                  # Docker; applies the migrations
supabase test db                                # pgTAP, supabase/tests
(cd supabase/functions/pos && deno test -A)     # no network or database needed
(cd supabase/functions/feedback-media && deno test -A)
```

There is no seed: the pgTAP tests make their own key and token inside a transaction that is
rolled back. To call the local functions by hand, insert a fingerprint into the local database
only (`psql postgresql://postgres:postgres@127.0.0.1:54322/postgres`).
