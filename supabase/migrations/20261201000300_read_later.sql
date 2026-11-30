-- Read Later (docs/backend-api.md, "Read Later"): saved links with the article as Markdown,
-- extracted by the `pos` function. Only that function (service role, after checking the app
-- key) reads or writes this table.
create table public.read_later (
  id          uuid primary key default gen_random_uuid(),
  url         text not null unique check (url ~ '^https?://' and length(url) <= 2048),
  title       text not null default '' check (length(title) <= 500),
  byline      text check (length(byline) <= 500),
  site_name   text check (length(site_name) <= 500),
  markdown    text not null default '' check (length(markdown) <= 2000000),
  saved_at    timestamptz not null default now(),
  archived_at timestamptz,
  updated_at  timestamptz not null default now()
);
-- The list: newest saved first, archived items left out, paged by (saved_at, id).
create index read_later_unarchived_idx on public.read_later (saved_at desc, id desc) where archived_at is null;
alter table public.read_later enable row level security;
revoke all on public.read_later from public, anon, authenticated;
create trigger read_later_stamp before update on public.read_later
  for each row execute function public.stamp_updated_at();
