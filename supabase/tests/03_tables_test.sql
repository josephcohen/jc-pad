-- What the tables enforce whoever writes to them (the Edge Function writes as the service
-- role): the daily feedback limit, New on insert, the stamps, and each column's checks.
begin;
create extension if not exists pgtap with schema extensions;
select plan(31);

set local role service_role;

-- ---------- feedback ----------
select lives_ok($$insert into public.feedback (text, platform, app_version) values ('First', 'ios', '1.0')$$, 'feedback goes in');
select is((select status from public.feedback where text = 'First'), 'new', 'as New');
select lives_ok($$insert into public.feedback (text, platform, status, resolution) values ('Sneaky', 'ios', 'done', 'yes')$$,
  'an insert that names a status');
select is((select status || '/' || coalesce(resolution, 'none') from public.feedback where text = 'Sneaky'), 'new/none',
  'is still New, with no resolution');
select throws_ok($$insert into public.feedback (text, platform) values ('   ', 'ios')$$, '23514', null, 'blank text is refused');
select throws_ok(format($$insert into public.feedback (text, platform) values (%L, 'ios')$$, repeat('x', 5001)), '23514', null,
  'text over 5000 characters is refused');
select throws_ok($$insert into public.feedback (text, platform) values ('x', 'android')$$, '23514', null, 'platform is ios or macos');
select throws_ok($$insert into public.feedback (text, platform, app_version) values ('x', 'ios', repeat('1', 41))$$, '23514', null,
  'app_version is at most 40 characters');
select throws_ok($$update public.feedback set status = 'shipped' where text = 'First'$$, '23514', null, 'status is one of the six');

-- updated_at is stamped on every write, and created_at never moves.
update public.feedback set updated_at = '2000-01-01', created_at = '2000-01-01', status = 'planned' where text = 'First';
select is((select updated_at from public.feedback where text = 'First'), now(), 'updated_at is stamped on update');
select is((select created_at from public.feedback where text = 'First'), now(), 'created_at cannot be changed');

-- Tasks.
insert into public.feedback_tasks (feedback_id, title) select id, 'A task' from public.feedback where text = 'First';
select is((select status from public.feedback_tasks where title = 'A task'), 'todo', 'a task starts as todo');
update public.feedback_tasks set updated_at = '2000-01-01', status = 'doing' where title = 'A task';
select is((select updated_at from public.feedback_tasks where title = 'A task'), now(), 'a task''s updated_at is stamped');
select throws_ok($$update public.feedback_tasks set status = 'started' where title = 'A task'$$, '23514', null, 'task status is checked');
select throws_ok($$insert into public.feedback_tasks (feedback_id, title) values (gen_random_uuid(), 'Orphan')$$, '23503', null,
  'a task belongs to an item');
select throws_ok(format($$insert into public.feedback_tasks (feedback_id, title) select id, %L from public.feedback where text = 'First'$$,
  repeat('t', 201)), '23514', null, 'a task title is at most 200 characters');
select throws_ok($$update public.feedback_tasks set detail = repeat('d', 2001) where title = 'A task'$$, '23514', null,
  'a task detail is at most 2000 characters');

-- At most 50 a day: fill up to 50, then one more is refused.
insert into public.feedback (text, platform)
select 'Filler ' || g, 'ios' from generate_series(1, 50 - (select count(*)::int from public.feedback)) g;
select is((select count(*)::int from public.feedback), 50, 'fifty items today');
select throws_ok($$insert into public.feedback (text, platform) values ('Fifty-one', 'ios')$$, 'P0001',
  'Too much feedback today. Try again tomorrow.', 'the fifty-first is refused');

-- ---------- read_later ----------
select lives_ok($$insert into public.read_later (url, title) values ('https://example.com/a', 'A')$$, 'a link is saved');
select is((select markdown from public.read_later where url = 'https://example.com/a'), '', 'with empty markdown by default');
select throws_ok($$insert into public.read_later (url, title) values ('https://example.com/a', 'Again')$$, '23505', null,
  'a URL is saved once');
select throws_ok($$insert into public.read_later (url) values ('javascript:alert(1)')$$, '23514', null, 'http and https only');
select throws_ok(format($$insert into public.read_later (url) values (%L)$$, 'https://example.com/' || repeat('a', 2048)), '23514', null,
  'a URL is at most 2048 characters');
select throws_ok($$insert into public.read_later (url, title) values ('https://example.com/t', repeat('t', 501))$$, '23514', null,
  'a title is at most 500 characters');
update public.read_later set updated_at = '2000-01-01', archived_at = now() where url = 'https://example.com/a';
select is((select updated_at from public.read_later where url = 'https://example.com/a'), now(), 'read_later updated_at is stamped');

-- ---------- captures ----------
select lives_ok($$insert into public.captures (text) values ('Call the bank')$$, 'a capture goes in');
select is((select source || '/' || (filed_at is null)::text from public.captures where text = 'Call the bank'), 'app/true',
  'from the app, unfiled');
select throws_ok($$insert into public.captures (text) values ('  ')$$, '23514', null, 'blank text is refused');
select throws_ok(format($$insert into public.captures (text) values (%L)$$, repeat('x', 12001)), '23514', null,
  'text over 12000 characters is refused');
select throws_ok($$insert into public.captures (text, source) values ('x', repeat('s', 41))$$, '23514', null,
  'a source is at most 40 characters');

reset role;
select * from finish();
rollback;
