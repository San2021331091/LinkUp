# LinkUp recommendation model (PyTorch + GitHub Actions)

For You ranking works today in the app
(`lib/services/recommendation_service.dart`) with hand-set starting
weights: freshness/date first, then likes and comments per view,
view count, following, and affinity for creators/hashtags the viewer
liked. Following feed stays newest-first. No auto refresh: ranking
only changes on first load or when the refresh button is tapped.

Training does **not** need an always-on Python server. GitHub Actions
runs PyTorch on a schedule, publishes learned weights to Supabase,
and the Hono API serves those weights to the app:

```text
app logs interactions -> Supabase video_interactions
GitHub Actions (weekly/manual) -> train_from_supabase.py (PyTorch)
  -> Supabase recommendation_weights + committed model_weights.json
Hono GET /v1/recommendation/weights -> app ranking
```

Until the first successful training run, the API/app use the hand-set
starting weights. That fallback is intentional, not a trained model.

## One-time setup

1. In the Supabase SQL editor, run both files once:
   - `video_interactions.sql` (interaction collection + RLS)
   - `recommendation_weights.sql` (single-row trained-weights table;
     app users have no direct access)
2. Ship/run the updated app so real interactions are logged
   (`view`, `like`, `comment`, `share`, `skip`, `complete`).
3. In GitHub, open the LinkUp repository:
   **Settings -> Secrets and variables -> Actions -> New repository
   secret**, and add exactly these two secrets:
   - `SUPABASE_URL`
   - `SUPABASE_SERVICE_ROLE_KEY`

   The service role key is required because training reads all users'
   interactions; the anon key cannot do that under RLS. Never commit
   the value or put it in the Flutter app.
4. Push this repository to GitHub. The workflow file is
   `.github/workflows/train-recommendation.yml`; scheduled runs only
   work from the repository default branch.
5. Deploy the Hono API and run the updated Flutter app:

   ```powershell
   cd E:\LinkUp\api
   npm run check
   npm run deploy
   cd E:\LinkUp
   flutter analyze
   flutter test test\recommendation_service_test.dart
   flutter run
   ```

## Running training

- Automatic: every Monday at 03:17 UTC (09:17 Asia/Dhaka). GitHub may
  delay scheduled workflows, and schedules in public repositories can
  be disabled after long inactivity.
- Manual: GitHub -> **Actions** -> **Train LinkUp recommendation
  model** -> **Run workflow**.

Each run installs CPU PyTorch and runs:

```bash
python recommendation/train_from_supabase.py \
  --output recommendation/model_weights.json
```

Behavior:

- Fewer than **200 usable real interactions**, only one label class,
  or an unbalanced chronological train/test split: the run succeeds,
  publishes nothing, commits nothing, and reports how much data it
  found. Hand-set weights remain active.
- Enough balanced real data: PyTorch logistic regression trains on
  the oldest 80% and reports accuracy/AUC on the newest held-out 20%.
  Learned weights are published to Supabase
  `recommendation_weights` and committed as
  `recommendation/model_weights.json`.
- Missing GitHub secrets or a missing weights table: the run fails
  with the setup step named in the log.

Positive labels are `like`, `comment`, `share`, `complete`, and views
watched at least 15 seconds. Negative labels are `skip` and views
under 2 seconds. Creator/hashtag affinity and seen features use only
events before the current interaction, so future likes do not leak
into training rows. Following uses the current `users.following`
array because historical follow state is not stored.

Do not train on synthetic rows and do not quote training accuracy.
PyTorch cannot run inside Cloudflare Workers; serving is only the
small weighted sum in the app.

## Optional local run

```powershell
cd E:\LinkUp
pip install --extra-index-url https://download.pytorch.org/whl/cpu -r recommendation\requirements.txt
$env:SUPABASE_URL = "<set in your terminal only>"
$env:SUPABASE_SERVICE_ROLE_KEY = "<set in your terminal only>"
python recommendation\train_from_supabase.py
```

`train_recommendation.py` remains the older CSV-only experiment.
`service/` remains an optional always-on FastAPI version; it is not
needed for the GitHub Actions route.
