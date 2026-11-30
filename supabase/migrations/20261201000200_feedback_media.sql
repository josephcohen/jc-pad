-- Screen recordings attached to feedback (docs/backend-api.md, POST /api/feedback/media). A
-- private bucket with no storage policies: anon and authenticated can neither read nor write
-- it. The `pos` function (service role) hands the app a signed upload URL for a new
-- "<uuid>.mp4" object, and the `feedback-media` function hands the runner a ten-minute signed
-- download link once runner_media_path has checked its token. Additive only.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('feedback-media', 'feedback-media', false, 209715200, array['video/mp4'])
on conflict (id) do nothing;
