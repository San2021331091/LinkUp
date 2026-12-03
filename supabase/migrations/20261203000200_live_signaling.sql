alter table public.live_streams
  alter column cloudflare_input_id drop not null,
  alter column playback_url drop not null;
