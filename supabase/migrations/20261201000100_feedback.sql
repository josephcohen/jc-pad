-- In-app feedback and the tasks the runner makes from it (docs/backend-api.md, "Feedback").
-- Ported from Panther's feedback, feedback_media and runner_token migrations, for one owner:
-- no auth.users, no user_id, no email, no app_owners. The app reaches these tables only
-- through the `pos` Edge Function (service role, after checking the app key). The runner
-- reaches them only through the runner_* functions below, with its token.

-- Stamps updated_at on every write. Shared by the tables that have one.
create function public.stamp_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;

create table public.feedback (
  id          uuid primary key default gen_random_uuid(),
  text        text not null check (length(btrim(text)) between 1 and 5000),
  platform    text check (platform in ('ios', 'macos')),
  app_version text check (length(app_version) <= 40),
  status      text not null default 'new'
              check (status in ('new', 'planned', 'in_progress', 'needs_input', 'done', 'wont_do')),
  resolution  text check (length(resolution) <= 2000),
  reply_to    uuid references public.feedback (id) on delete set null,
  media_path  text check (media_path ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.mp4$'),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index feedback_status_created_idx on public.feedback (status, created_at);
create index feedback_created_idx on public.feedback (created_at);
create index feedback_reply_to_idx on public.feedback (reply_to) where reply_to is not null;
alter table public.feedback enable row level security;
revoke all on public.feedback from public, anon, authenticated;

-- On insert: at most 50 items a day; always New with no resolution; the times are the
-- server's. An answer (reply_to) must point at an item waiting for input, which goes back to
-- Planned in the same transaction so the runner picks it up again with its answer.
-- On update: created_at never changes.
create function public.feedback_stamp() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_status text;
begin
  if tg_op = 'INSERT' then
    if (select count(*) from public.feedback where created_at > now() - interval '1 day') >= 50 then
      raise exception 'Too much feedback today. Try again tomorrow.' using errcode = 'P0001';
    end if;
    if new.reply_to is not null then
      select f.status into v_status from public.feedback f where f.id = new.reply_to for update;
      if v_status is distinct from 'needs_input' then
        raise exception 'reply_to must be an item waiting for input' using errcode = '22023';
      end if;
      update public.feedback set status = 'planned' where id = new.reply_to;
    end if;
    new.status := 'new';
    new.resolution := null;
    new.created_at := now();
  else
    new.created_at := old.created_at;
  end if;
  new.updated_at := now();
  return new;
end $$;
create trigger feedback_stamp before insert or update on public.feedback
  for each row execute function public.feedback_stamp();

create table public.feedback_tasks (
  id          uuid primary key default gen_random_uuid(),
  feedback_id uuid not null references public.feedback (id) on delete cascade,
  title       text not null check (length(btrim(title)) between 1 and 200),
  status      text not null default 'todo' check (status in ('todo', 'doing', 'done', 'skipped')),
  detail      text check (length(detail) <= 2000),
  commit_ref  text check (length(commit_ref) <= 64),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index feedback_tasks_feedback_idx on public.feedback_tasks (feedback_id, created_at);
alter table public.feedback_tasks enable row level security;
revoke all on public.feedback_tasks from public, anon, authenticated;
create trigger feedback_tasks_stamp before update on public.feedback_tasks
  for each row execute function public.stamp_updated_at();

-- ---------- the runner (selfdrive/PLAYBOOK.md, selfdrive/queue.sh) ----------
-- Five functions, each gated by the runner token (runner_ok, migration 20261201000000). The
-- token can read the actionable queue, update an item's status and note, add and update
-- tasks, and look up an actionable item's recording. Nothing else.

-- Actionable: every item that is New, Planned or In progress (one owner, so all New items are
-- the owner's), oldest first. An answer comes with the question it answers.
create function public.runner_queue(p_token text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.runner_ok(p_token) then raise exception 'not allowed' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', f.id, 'text', f.text, 'platform', f.platform, 'app_version', f.app_version,
      'status', f.status, 'resolution', f.resolution, 'created_at', f.created_at, 'updated_at', f.updated_at,
      'has_media', f.media_path is not null,
      'reply_to', f.reply_to,
      'question', case when q.id is null then null
                  else jsonb_build_object('id', q.id, 'text', q.text, 'resolution', q.resolution) end,
      'tasks', coalesce((
        select jsonb_agg(jsonb_build_object(
          'id', t.id, 'title', t.title, 'status', t.status, 'detail', t.detail, 'commit_ref', t.commit_ref,
          'created_at', t.created_at, 'updated_at', t.updated_at) order by t.created_at, t.id)
        from public.feedback_tasks t where t.feedback_id = f.id), '[]'::jsonb)
    ) order by f.created_at, f.id)
    from public.feedback f
    left join public.feedback q on q.id = f.reply_to
    where f.status in ('new', 'planned', 'in_progress')
  ), '[]'::jsonb);
end $$;

create function public.runner_update_feedback(p_token text, p_id uuid, p_status text, p_resolution text default null)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.runner_ok(p_token) then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_status is null or p_status not in ('new', 'planned', 'in_progress', 'needs_input', 'done', 'wont_do') then
    raise exception 'unknown feedback status "%": use new, planned, in_progress, needs_input, done or wont_do', p_status
      using errcode = '22023';
  end if;
  update public.feedback set status = p_status, resolution = coalesce(p_resolution, resolution) where id = p_id;
  if not found then raise exception 'no such feedback' using errcode = 'P0002'; end if;
end $$;

create function public.runner_add_task(p_token text, p_feedback uuid, p_title text, p_status text default 'todo')
returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if not public.runner_ok(p_token) then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_status is null or p_status not in ('todo', 'doing', 'done', 'skipped') then
    raise exception 'unknown task status "%": use todo, doing, done or skipped', p_status using errcode = '22023';
  end if;
  if p_title is null or length(btrim(p_title)) not between 1 and 200 then
    raise exception 'a task title is 1 to 200 characters' using errcode = '22023';
  end if;
  if not exists (select 1 from public.feedback where id = p_feedback) then
    raise exception 'no such feedback' using errcode = 'P0002';
  end if;
  insert into public.feedback_tasks (feedback_id, title, status)
  values (p_feedback, p_title, p_status) returning id into v_id;
  return v_id;
end $$;

create function public.runner_update_task(p_token text, p_id uuid, p_status text,
                                          p_detail text default null, p_commit text default null)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.runner_ok(p_token) then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_status is null or p_status not in ('todo', 'doing', 'done', 'skipped') then
    raise exception 'unknown task status "%": use todo, doing, done or skipped', p_status using errcode = '22023';
  end if;
  update public.feedback_tasks
  set status = p_status, detail = coalesce(p_detail, detail), commit_ref = coalesce(p_commit, commit_ref)
  where id = p_id;
  if not found then raise exception 'no such task' using errcode = 'P0002'; end if;
end $$;

-- The recording of an actionable item (object path in the private feedback-media bucket), or
-- null. The path alone opens nothing: the bucket is private and has no policies, so only the
-- feedback-media function (service role) can turn it into a short-lived link.
create function public.runner_media_path(p_token text, p_id uuid) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v_path text;
begin
  if not public.runner_ok(p_token) then raise exception 'not allowed' using errcode = '42501'; end if;
  select f.media_path into v_path from public.feedback f
  where f.id = p_id and f.status in ('new', 'planned', 'in_progress');
  return v_path;
end $$;

-- Callable with the publishable key (anon) and by the Edge Functions (service role); the token
-- is the gate.
revoke all on function public.runner_queue(text) from public, anon, authenticated;
revoke all on function public.runner_update_feedback(text, uuid, text, text) from public, anon, authenticated;
revoke all on function public.runner_add_task(text, uuid, text, text) from public, anon, authenticated;
revoke all on function public.runner_update_task(text, uuid, text, text, text) from public, anon, authenticated;
revoke all on function public.runner_media_path(text, uuid) from public, anon, authenticated;
grant execute on function public.runner_queue(text) to anon, service_role;
grant execute on function public.runner_update_feedback(text, uuid, text, text) to anon, service_role;
grant execute on function public.runner_add_task(text, uuid, text, text) to anon, service_role;
grant execute on function public.runner_update_task(text, uuid, text, text, text) to anon, service_role;
grant execute on function public.runner_media_path(text, uuid) to anon, service_role;

-- Trigger functions are never called directly.
revoke all on function public.stamp_updated_at() from public, anon, authenticated;
revoke all on function public.feedback_stamp() from public, anon, authenticated;
