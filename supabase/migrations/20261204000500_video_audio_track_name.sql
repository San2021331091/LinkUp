alter table public.videos
  add column if not exists audio_track_name text;

comment on column public.videos.audio_track_name is
  'Display name of music added to this video post, shown in the video feed.';
