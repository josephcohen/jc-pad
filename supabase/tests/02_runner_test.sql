-- The feedback queue and the runner token (selfdrive/PLAYBOOK.md, docs/backend-api.md). The
-- runner calls the runner_* functions with the publishable key (anon) and its token; the token
-- made here exists only inside this rolled-back transaction.
begin;
create extension if not exists pgtap with schema extensions;
select plan(52);

create temp table ids (name text primary key, id uuid);
grant select, insert on ids to anon, service_role;
create function pg_temp.id(p text) returns uuid language sql stable as $$ select id from ids where name = p $$;

insert into public.runner_tokens (hash, label)
values (encode(sha256(convert_to(repeat('ab', 32), 'UTF8')), 'hex'), 'test token');

-- Items in every status, oldest first, as the app would send them (the service role).
set local role service_role;
insert into public.feedback (text, platform, app_version) values ('Bigger font', 'ios', '1.0 (1)');
insert into ids select 'new', id from public.feedback where text = 'Bigger font';
insert into public.feedback (text, platform) values ('Dark mode', 'macos');
insert into ids select 'planned', id from public.feedback where text = 'Dark mode';
insert into public.feedback (text, platform) values ('Word count', 'macos');
insert into ids select 'doing', id from public.feedback where text = 'Word count';
insert into public.feedback (text, platform) values ('Which font?', 'ios');
insert into ids select 'asked', id from public.feedback where text = 'Which font?';
insert into public.feedback (text, platform) values ('Shipped already', 'ios');
insert into ids select 'done', id from public.feedback where text = 'Shipped already';
insert into public.feedback (text, platform) values ('Never', 'ios');
insert into ids select 'wont', id from public.feedback where text = 'Never';
reset role;
-- now() does not move inside one transaction, so give the items distinct times (and their
-- statuses) with the stamping trigger off for a moment; the table owner may do that.
alter table public.feedback disable trigger feedback_stamp;
update public.feedback f set created_at = now() - make_interval(mins => 60 - x.n)
from (values ('new', 1), ('planned', 2), ('doing', 3), ('asked', 4), ('done', 5), ('wont', 6)) x(name, n)
join ids on ids.name = x.name where f.id = ids.id;
update public.feedback set status = 'planned' where id = pg_temp.id('planned');
update public.feedback set status = 'in_progress' where id = pg_temp.id('doing');
update public.feedback set status = 'needs_input', resolution = 'Serif or sans?' where id = pg_temp.id('asked');
update public.feedback set status = 'done' where id = pg_temp.id('done');
update public.feedback set status = 'wont_do' where id = pg_temp.id('wont');
alter table public.feedback enable trigger feedback_stamp;

-- ---------- a wrong token gets nothing ----------
set local role anon;
select throws_ok($$select public.runner_queue('wrong-token-wrong-token-wrong-token')$$, '42501', null, 'runner_queue refuses a wrong token');
select throws_ok(format($$select public.runner_update_feedback('wrong-token-wrong-token-wrong-token', %L, 'done')$$, pg_temp.id('new')),
  '42501', null, 'runner_update_feedback refuses a wrong token');
select throws_ok(format($$select public.runner_add_task('wrong-token-wrong-token-wrong-token', %L, 'x')$$, pg_temp.id('new')),
  '42501', null, 'runner_add_task refuses a wrong token');
select throws_ok($$select public.runner_update_task('wrong-token-wrong-token-wrong-token', gen_random_uuid(), 'done')$$,
  '42501', null, 'runner_update_task refuses a wrong token');
select throws_ok(format($$select public.runner_media_path('wrong-token-wrong-token-wrong-token', %L)$$, pg_temp.id('new')),
  '42501', null, 'runner_media_path refuses a wrong token');
select throws_ok($$select public.runner_queue(null)$$, '42501', null, 'and no token at all');
select throws_ok($$select public.runner_queue('')$$, '42501', null, 'and an empty one');
select throws_ok(format($$select public.runner_queue(%L)$$, encode(sha256(convert_to(repeat('ab', 32), 'UTF8')), 'hex')),
  '42501', null, 'the stored hash is not itself a token');
select throws_ok($$select * from public.feedback$$, '42501', null, 'the publishable key alone reads no feedback');

-- ---------- the queue ----------
select is((select jsonb_agg(e ->> 'text') from jsonb_array_elements(public.runner_queue(repeat('ab', 32))) e),
  '["Bigger font", "Dark mode", "Word count"]'::jsonb, 'New, Planned and In progress, oldest first');
select is(public.runner_queue(repeat('ab', 32)) -> 0 ->> 'id', pg_temp.id('new')::text, 'with ids');
select is(public.runner_queue(repeat('ab', 32)) -> 0 ->> 'platform', 'ios', 'and platform');
select is(public.runner_queue(repeat('ab', 32)) -> 0 ->> 'app_version', '1.0 (1)', 'and app version');
select is(public.runner_queue(repeat('ab', 32)) -> 0 -> 'tasks', '[]'::jsonb, 'no tasks yet');
select is(public.runner_queue(repeat('ab', 32)) -> 0 -> 'has_media', 'false'::jsonb, 'no recording');
select is(public.runner_queue(repeat('ab', 32)) -> 0 -> 'question', 'null'::jsonb, 'not an answer');
select is(public.runner_queue(repeat('ab', 32)) -> 0 -> 'reply_to', 'null'::jsonb, 'reply_to is null');

-- ---------- statuses ----------
select lives_ok(format($$select public.runner_update_feedback(repeat('ab', 32), %L, 'in_progress')$$, pg_temp.id('new')), 'mark in progress');
select throws_ok(format($$select public.runner_update_feedback(repeat('ab', 32), %L, 'finished')$$, pg_temp.id('new')),
  '22023', 'unknown feedback status "finished": use new, planned, in_progress, needs_input, done or wont_do',
  'an unknown status says which ones exist');
select throws_ok(format($$select public.runner_update_feedback(repeat('ab', 32), %L, null)$$, pg_temp.id('new')),
  '22023', null, 'a null status is unknown too');
select throws_ok($$select public.runner_update_feedback(repeat('ab', 32), gen_random_uuid(), 'done')$$,
  'P0002', 'no such feedback', 'an unknown item is an error, not a silent no-op');
select throws_ok(format($$select public.runner_update_feedback(repeat('ab', 32), %L, 'needs_input', %L)$$, pg_temp.id('new'), repeat('x', 2001)),
  '23514', null, 'a resolution is at most 2000 characters');

-- ---------- tasks ----------
select lives_ok(format($$insert into ids select 'task', public.runner_add_task(repeat('ab', 32), %L, 'Add a size setting', 'doing')$$,
  pg_temp.id('new')), 'add a task');
select isnt(pg_temp.id('task'), null, 'it returns the task id');
select lives_ok(format($$select public.runner_add_task(repeat('ab', 32), %L, 'Test it')$$, pg_temp.id('new')), 'a task defaults to todo');
select throws_ok(format($$select public.runner_add_task(repeat('ab', 32), %L, 'x', 'started')$$, pg_temp.id('new')),
  '22023', 'unknown task status "started": use todo, doing, done or skipped', 'unknown task status');
select throws_ok(format($$select public.runner_add_task(repeat('ab', 32), %L, '   ')$$, pg_temp.id('new')),
  '22023', null, 'a blank title');
select throws_ok(format($$select public.runner_add_task(repeat('ab', 32), %L, %L)$$, pg_temp.id('new'), repeat('x', 201)),
  '22023', null, 'a title over 200 characters');
select throws_ok($$select public.runner_add_task(repeat('ab', 32), gen_random_uuid(), 'x')$$, 'P0002', 'no such feedback',
  'a task needs an item');
-- Both tasks were made at the same now(); put the first a minute earlier.
reset role;
update public.feedback_tasks set created_at = now() - interval '1 minute' where id = pg_temp.id('task');
set local role anon;
select is(public.runner_queue(repeat('ab', 32)) -> 0 -> 'tasks' -> 0 ->> 'title', 'Add a size setting', 'tasks show in the queue');
select is(public.runner_queue(repeat('ab', 32)) -> 0 -> 'tasks' -> 1 ->> 'status', 'todo', 'oldest first');
select ok(public.runner_queue(repeat('ab', 32)) -> 0 -> 'tasks' -> 0 ? 'updated_at', 'with updated_at, for the overlap guard');

select lives_ok(format($$select public.runner_update_task(repeat('ab', 32), %L, 'done', 'Added', 'abc1234')$$, pg_temp.id('task')),
  'finish a task with a note and a commit');
select is(public.runner_queue(repeat('ab', 32)) -> 0 -> 'tasks' -> 0 ->> 'commit_ref', 'abc1234', 'the commit is recorded');
select is(public.runner_queue(repeat('ab', 32)) -> 0 -> 'tasks' -> 0 ->> 'detail', 'Added', 'and the note');
select lives_ok(format($$select public.runner_update_task(repeat('ab', 32), %L, 'done')$$, pg_temp.id('task')),
  'updating the status alone keeps the note');
select is(public.runner_queue(repeat('ab', 32)) -> 0 -> 'tasks' -> 0 ->> 'detail', 'Added', 'kept');
select throws_ok(format($$select public.runner_update_task(repeat('ab', 32), %L, 'finished')$$, pg_temp.id('task')),
  '22023', null, 'unknown task status on update');
select throws_ok($$select public.runner_update_task(repeat('ab', 32), gen_random_uuid(), 'done')$$, 'P0002', 'no such task',
  'an unknown task');
select throws_ok(format($$select public.runner_update_task(repeat('ab', 32), %L, 'done', null, %L)$$, pg_temp.id('task'), repeat('a', 65)),
  '23514', null, 'a commit ref is at most 64 characters');
reset role;

-- ---------- an answer arrives with its question ----------
set local role service_role;
select throws_ok(format($$insert into public.feedback (text, platform, reply_to) values ('Hmm', 'ios', %L)$$, pg_temp.id('planned')),
  '22023', null, 'an answer must point at an item waiting for input');
select throws_ok($$insert into public.feedback (text, platform, reply_to) values ('Hmm', 'ios', gen_random_uuid())$$,
  '22023', null, 'or at an item that exists');
select lives_ok(format($$insert into public.feedback (text, platform, reply_to) values ('Sans, please', 'ios', %L)$$, pg_temp.id('asked')),
  'the owner answers');
select is((select status from public.feedback where id = pg_temp.id('asked')), 'planned', 'the question goes back to Planned');
reset role;
set local role anon;
select is((select e -> 'question' ->> 'resolution' from jsonb_array_elements(public.runner_queue(repeat('ab', 32))) e
           where e ->> 'text' = 'Sans, please'), 'Serif or sans?', 'the answer arrives with its question');
select is((select e -> 'question' ->> 'text' from jsonb_array_elements(public.runner_queue(repeat('ab', 32))) e
           where e ->> 'text' = 'Sans, please'), 'Which font?', 'and the question''s own text');
select is((select e ->> 'reply_to' from jsonb_array_elements(public.runner_queue(repeat('ab', 32))) e
           where e ->> 'text' = 'Sans, please'), pg_temp.id('asked')::text, 'and its id in reply_to');
reset role;

-- ---------- recordings ----------
set local role service_role;
insert into public.feedback (text, platform, media_path) values ('See this', 'ios', '0b5c3f0e-1111-4c6e-9d1a-aaaaaaaaaaaa.mp4');
insert into ids select 'video', id from public.feedback where text = 'See this';
select throws_ok($$insert into public.feedback (text, media_path) values ('x', '../other/file.mp4')$$, '23514', null,
  'a recording path is "<uuid>.mp4" only');
reset role;
set local role anon;
select is(public.runner_media_path(repeat('ab', 32), pg_temp.id('video')), '0b5c3f0e-1111-4c6e-9d1a-aaaaaaaaaaaa.mp4',
  'the runner gets an actionable item''s recording');
select is((select e -> 'has_media' from jsonb_array_elements(public.runner_queue(repeat('ab', 32))) e where e ->> 'text' = 'See this'),
  'true'::jsonb, 'and the queue says it has one');
select lives_ok(format($$select public.runner_update_feedback(repeat('ab', 32), %L, 'done', 'Shipped')$$, pg_temp.id('video')), 'done');
select is(public.runner_media_path(repeat('ab', 32), pg_temp.id('video')), null, 'nothing once the item is no longer actionable');
reset role;

select * from finish();
rollback;
