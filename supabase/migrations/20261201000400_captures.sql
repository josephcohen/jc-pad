-- Captures (docs/backend-api.md, "Capture"): text sent from the app, iOS Shortcuts, the web or
-- the Chrome extension. The app lists the unfiled ones, writes each into a note and marks it
-- filed. Only the `pos` function (service role, after checking the app key) touches this table.
create table public.captures (
  id         uuid primary key default gen_random_uuid(),
  text       text not null check (length(text) between 1 and 12000 and length(btrim(text)) >= 1),
  url        text check (url ~ '^https?://' and length(url) <= 2048),
  source     text not null default 'app' check (length(source) between 1 and 40),
  created_at timestamptz not null default now(),
  filed_at   timestamptz,
  filed_path text check (length(filed_path) between 1 and 1024)
);
-- The inbox: unfiled, oldest first.
create index captures_unfiled_idx on public.captures (created_at, id) where filed_at is null;
alter table public.captures enable row level security;
revoke all on public.captures from public, anon, authenticated;
