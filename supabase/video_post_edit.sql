-- Facebook-style post edit: title, description, audio name, date,
-- and replacing the video file itself. Run once in Supabase SQL editor.
create or replace function public.update_own_video_full(
  p_video_id text,
  p_title text,
  p_description text,
  p_audio_track_name text default null,
  p_video_url text default null,
  p_thumbnail_url text default null,
  p_created_at timestamptz default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'Not signed in.';
  end if;
  update public.videos
  set artist_song_name = coalesce(nullif(trim(p_title), ''), artist_song_name),
      description_tags = coalesce(p_description, description_tags),
      audio_track_name = case
        when p_audio_track_name is null then audio_track_name
        when trim(p_audio_track_name) = '' then null
        else trim(p_audio_track_name)
      end,
      video_url = coalesce(nullif(trim(p_video_url), ''), video_url),
      thumbnail_url = coalesce(nullif(trim(p_thumbnail_url), ''), thumbnail_url),
      created_at = coalesce(p_created_at, created_at)
  where id::text = p_video_id
    and user_id::text = (select auth.uid())::text;
  if not found then
    raise exception 'Video not found or not yours.';
  end if;
end;
$$;
revoke all on function public.update_own_video_full(text, text, text, text, text, text, timestamptz) from public, anon;
grant execute on function public.update_own_video_full(text, text, text, text, text, text, timestamptz) to authenticated;
notify pgrst, 'reload schema';
