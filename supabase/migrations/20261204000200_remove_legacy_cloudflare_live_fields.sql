alter table public.live_streams
  drop column if exists cloudflare_input_id,
  drop column if exists playback_url;
