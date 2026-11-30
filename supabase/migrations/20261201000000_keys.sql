-- The two secrets that gate JC Pad's backend (docs/backend-api.md). There is no sign-in: the
-- owner's devices hold a random app key, and the cloud runner holds a random runner token.
-- Only the SHA-256 (lowercase hex) of each is stored. Revoking a secret is removing its row.
-- The owner adds the real hashes in their own later migrations (supabase/README.md); none is
-- inserted here.
--
-- Row-level security is on with no policies, and anon/authenticated have no privileges: only
-- the Edge Functions (service role) and the security definer functions below read these.

create table public.app_keys (
  hash       text primary key check (hash ~ '^[0-9a-f]{64}$'),
  label      text check (length(label) <= 200),
  created_at timestamptz not null default now()
);
alter table public.app_keys enable row level security;
revoke all on public.app_keys from public, anon, authenticated;

create table public.runner_tokens (
  hash       text primary key check (hash ~ '^[0-9a-f]{64}$'),
  label      text check (length(label) <= 200),
  created_at timestamptz not null default now()
);
alter table public.runner_tokens enable row level security;
revoke all on public.runner_tokens from public, anon, authenticated;

-- True when p_token is a runner token in runner_tokens. Used by the runner_* functions only.
create function public.runner_ok(p_token text) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_token is not null and length(p_token) >= 32 and exists (
    select 1 from public.runner_tokens
    where hash = encode(sha256(convert_to(p_token, 'UTF8')), 'hex')
  );
$$;
revoke all on function public.runner_ok(text) from public, anon, authenticated;
