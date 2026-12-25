# LinkUp Recommendation Service (optional legacy route)

The chosen training route is **GitHub Actions**, documented in
`../README.md`. It needs no always-on server and no Docker host:
`.github/workflows/train-recommendation.yml` runs
`../train_from_supabase.py` weekly/manual, publishes learned weights
to Supabase, and the Hono API serves them to the app.

This folder is kept only as an optional FastAPI/Docker version if an
always-on training endpoint is ever wanted later. It is not deployed
and is not required for LinkUp recommendation training.

Note: Hugging Face Docker Spaces are not a free route for this
service; creating one requires a paid plan. Do not follow older
instructions that described Docker Spaces as free.

## Endpoints in this optional service

- `GET /health` — status + whether weights are trained yet
- `GET /weights` — current weights JSON; hand-set fallback before
  training succeeds
- `POST /train` — header `X-Train-Token: <TRAIN_TOKEN>`; pulls
  `video_interactions` + `videos` from Supabase and trains only after
  at least 200 usable real interactions exist

## Secrets if this optional service is ever deployed

- `SUPABASE_URL`
- `SUPABASE_SERVICE_ROLE_KEY`
- `TRAIN_TOKEN`

Set values only in the host secret store. Never commit them or put
them in the Flutter app.
