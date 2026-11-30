-- Nothing is reachable with the publishable key (anon) or a signed-in session (authenticated)
-- except the runner_* functions: every table has row-level security on, no policies and no
-- privileges for those roles, and the recordings bucket is private with no storage policies.
begin;
create extension if not exists pgtap with schema extensions;
select plan(36);

-- Row-level security is on everywhere.
select ok((select relrowsecurity from pg_class where oid = 'public.app_keys'::regclass), 'RLS on app_keys');
select ok((select relrowsecurity from pg_class where oid = 'public.runner_tokens'::regclass), 'RLS on runner_tokens');
select ok((select relrowsecurity from pg_class where oid = 'public.feedback'::regclass), 'RLS on feedback');
select ok((select relrowsecurity from pg_class where oid = 'public.feedback_tasks'::regclass), 'RLS on feedback_tasks');
select ok((select relrowsecurity from pg_class where oid = 'public.read_later'::regclass), 'RLS on read_later');
select ok((select relrowsecurity from pg_class where oid = 'public.captures'::regclass), 'RLS on captures');
select is((select count(*)::int from pg_policies where schemaname = 'public'), 0, 'no policies in public');

-- Some rows to try to reach.
insert into public.app_keys (hash, label) values (encode(sha256(convert_to(repeat('cd', 32), 'UTF8')), 'hex'), 'test key');
insert into public.runner_tokens (hash, label) values (encode(sha256(convert_to(repeat('ab', 32), 'UTF8')), 'hex'), 'test token');
insert into public.feedback (text, platform) values ('Hidden', 'ios');
insert into public.read_later (url, title) values ('https://example.com/', 'Example');
insert into public.captures (text) values ('Hidden capture');

-- The publishable key alone.
set local role anon;
select throws_ok($$select * from public.app_keys$$, '42501', null, 'anon cannot read app_keys');
select throws_ok($$select * from public.runner_tokens$$, '42501', null, 'anon cannot read runner_tokens');
select throws_ok($$select * from public.feedback$$, '42501', null, 'anon cannot read feedback');
select throws_ok($$select * from public.feedback_tasks$$, '42501', null, 'anon cannot read feedback_tasks');
select throws_ok($$select * from public.read_later$$, '42501', null, 'anon cannot read read_later');
select throws_ok($$select * from public.captures$$, '42501', null, 'anon cannot read captures');
select throws_ok($$insert into public.app_keys (hash) values (repeat('0', 64))$$, '42501', null, 'anon cannot add an app key');
select throws_ok($$insert into public.runner_tokens (hash) values (repeat('0', 64))$$, '42501', null, 'anon cannot add a runner token');
select throws_ok($$insert into public.feedback (text) values ('x')$$, '42501', null, 'anon cannot send feedback directly');
select throws_ok($$insert into public.captures (text) values ('x')$$, '42501', null, 'anon cannot capture directly');
select throws_ok($$update public.feedback set status = 'done'$$, '42501', null, 'anon cannot change feedback');
select throws_ok($$select public.runner_ok(repeat('ab', 32))$$, '42501', null, 'anon cannot probe tokens with runner_ok');
select throws_ok($$insert into storage.objects (bucket_id, name) values ('feedback-media', 'x.mp4')$$, '42501', null,
  'anon cannot upload a recording');
select is_empty($$select name from storage.objects where bucket_id = 'feedback-media'$$, 'anon lists no recordings');
reset role;

-- A signed-in session (there is no sign-in, but the role exists) gets no more.
set local role authenticated;
select throws_ok($$select * from public.app_keys$$, '42501', null, 'authenticated cannot read app_keys');
select throws_ok($$select * from public.runner_tokens$$, '42501', null, 'authenticated cannot read runner_tokens');
select throws_ok($$select * from public.feedback$$, '42501', null, 'authenticated cannot read feedback');
select throws_ok($$select * from public.feedback_tasks$$, '42501', null, 'authenticated cannot read feedback_tasks');
select throws_ok($$select * from public.read_later$$, '42501', null, 'authenticated cannot read read_later');
select throws_ok($$select * from public.captures$$, '42501', null, 'authenticated cannot read captures');
select throws_ok($$select public.runner_queue(repeat('ab', 32))$$, '42501', null, 'authenticated cannot call the runner functions');
reset role;

-- The service role (the Edge Functions) reads them.
set local role service_role;
select is((select count(*)::int from public.app_keys where label = 'test key'), 1, 'the service role reads app_keys');
select is((select count(*)::int from public.read_later), 1, 'and read_later');
reset role;

-- The bucket is private, video only, 200 MB at most, with no storage policies of its own.
select is((select public from storage.buckets where id = 'feedback-media'), false, 'the recordings bucket is private');
select is((select file_size_limit from storage.buckets where id = 'feedback-media'), 209715200::bigint, '200 MB per recording');
select is((select allowed_mime_types from storage.buckets where id = 'feedback-media'), array['video/mp4'], 'MP4 only');
select is((select count(*)::int from pg_policies where schemaname = 'storage' and (qual like '%feedback-media%' or with_check like '%feedback-media%')),
  0, 'no storage policy opens the bucket');

-- Only hashes are stored.
select throws_ok($$insert into public.app_keys (hash) values ('not-a-hash')$$, '23514', null, 'app_keys holds only SHA-256 hex');
select throws_ok($$insert into public.runner_tokens (hash) values (upper(repeat('ab', 32)))$$, '23514', null, 'lowercase hex only');

select * from finish();
rollback;
