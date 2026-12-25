"""LinkUp recommendation training service (PyTorch + FastAPI).

Deploy this folder separately (Hugging Face Spaces / Render / any Docker
 host). It is NOT part of the Cloudflare Worker: PyTorch cannot run there.

Flow:
  1. App logs interactions into Supabase `video_interactions`
     (see ../video_interactions.sql - run it once in Supabase).
  2. POST /train (header X-Train-Token) pulls interactions + videos from
     Supabase with the service role key, trains the PyTorch logistic
     model, and stores the learned weights.
  3. GET /weights returns the weights JSON for the Hono API / app
     (RecommendationWeights.fromJson). Until training succeeds it
     returns the hand-set starting weights, clearly labelled.

Required environment variables (set as host secrets, never in code):
  SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, TRAIN_TOKEN

Honesty rules: fewer than MIN_ROWS usable real interactions, or only
one label class, -> training refuses and weights stay hand-set.
Never synthetic data. Metrics are held-out, never training numbers.
"""

import json
import math
import os
import re
from collections import Counter, defaultdict
from datetime import datetime, timezone
from pathlib import Path

import httpx
from fastapi import FastAPI, Header, HTTPException
from fastapi.responses import JSONResponse

FEATURES = [
    "freshness",
    "new_video_boost",
    "engagement_rate",
    "comment_rate",
    "popularity",
    "following",
    "creator_affinity",
    "hashtag_affinity",
    "seen_penalty",
]
INITIAL_WEIGHTS = [3.0, 0.8, 2.0, 1.2, 0.6, 0.7, 1.0, 0.8, -1.5]
MIN_ROWS = 200
WEIGHTS_PATH = Path(__file__).with_name("model_weights.json")

app = FastAPI(title="LinkUp Recommendation Service")


def initial_weights():
    return {
        "weights": dict(zip(FEATURES, INITIAL_WEIGHTS)),
        "bias": 0.0,
        "trained": False,
        "note": "Hand-set starting weights; not trained yet. "
        "POST /train after real interactions accumulate.",
    }


def load_weights():
    if WEIGHTS_PATH.exists():
        try:
            data = json.loads(WEIGHTS_PATH.read_text(encoding="utf-8"))
            data["trained"] = True
            return data
        except (OSError, ValueError):
            pass
    return initial_weights()


@app.get("/health")
async def health():
    return {"status": "ok", "trained": load_weights()["trained"]}


@app.get("/weights")
async def weights():
    return JSONResponse(load_weights())


def supabase_config():
    url = os.environ.get("SUPABASE_URL", "").rstrip("/")
    key = os.environ.get("SUPABASE_SERVICE_ROLE_KEY", "")
    if not url or not key:
        raise HTTPException(503, "SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY not set")
    return url, key


async def fetch_table(client, url, key, table, select):
    rows = []
    page = 1000
    offset = 0
    while True:
        response = await client.get(
            f"{url}/rest/v1/{table}",
            params={"select": select, "limit": page, "offset": offset},
            headers={"apikey": key, "Authorization": f"Bearer {key}"},
        )
        if response.status_code != 200:
            raise HTTPException(
                502, f"Supabase {table} fetch failed: {response.status_code}"
            )
        batch = response.json()
        rows.extend(batch)
        if len(batch) < page:
            return rows
        offset += page


async def fetch_following(client, url, key):
    # Table name differs between projects; try the common ones and
    # treat "following" as unknown (feature 0) if none exists.
    for table in ("follows", "followers", "following"):
        try:
            rows = await fetch_table(client, url, key, table, "*")
        except HTTPException:
            continue
        pairs = set()
        for row in rows:
            follower = row.get("follower_id") or row.get("user_id")
            followed = row.get("following_id") or row.get("followed_id")
            if follower and followed:
                pairs.add((str(follower), str(followed)))
        if pairs:
            return pairs
    return set()


def parse_time(value):
    if not value:
        return None
    try:
        return datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except ValueError:
        return None


def hashtags(text):
    return {tag.lower() for tag in re.findall(r"#([\w]+)", text or "", re.UNICODE)}


def label_of(row):
    action = row.get("action")
    watch = row.get("watch_seconds")
    if action in ("like", "comment", "share", "complete"):
        return 1.0
    if action == "skip":
        return 0.0
    if action == "view" and watch is not None:
        if float(watch) >= 15:
            return 1.0
        if float(watch) < 2:
            return 0.0
    return None


def build_rows(interactions, videos, following_pairs):
    video_by_id = {str(v["id"]): v for v in videos if v.get("id")}
    liked_creators = defaultdict(Counter)
    liked_tags = defaultdict(Counter)
    for row in interactions:
        if row.get("action") != "like":
            continue
        video = video_by_id.get(str(row.get("video_id")))
        if not video:
            continue
        user = str(row.get("user_id"))
        liked_creators[user][str(video.get("user_id"))] += 1
        for tag in hashtags(video.get("description_tags")):
            liked_tags[user][tag] += 1

    rows = []
    for row in interactions:
        label = label_of(row)
        video = video_by_id.get(str(row.get("video_id")))
        if label is None or not video:
            continue
        user = str(row.get("user_id"))
        creator = str(video.get("user_id"))
        at = parse_time(row.get("created_at")) or datetime.now(timezone.utc)
        created = parse_time(video.get("created_at"))
        age_hours = 24 * 30.0
        if created:
            age_hours = max(0.0, (at - created).total_seconds() / 3600.0)
        views = max(0, int(video.get("views_count") or 0))
        likes = max(0, int(video.get("likes_count") or 0))
        comments = max(0, int(video.get("comments_count") or 0))
        tags = hashtags(video.get("description_tags"))
        tag_likes = sum(liked_tags[user][tag] for tag in tags)
        features = [
            math.exp(-age_hours / 72.0),
            1.0 if age_hours < 6 else 0.0,
            min(1.0, likes / (views + 20.0) * 5),
            min(1.0, comments / (views + 20.0) * 10),
            min(1.0, math.log(views + 1) / math.log(100000)),
            1.0 if (user, creator) in following_pairs else 0.0,
            min(1.0, liked_creators[user][creator] / 3.0),
            0.0 if not tags else min(1.0, tag_likes / (len(tags) * 2.0)),
            0.0,
        ]
        rows.append((features, label))
    return rows


def auc(scores, labels):
    positives = [s for s, y in zip(scores, labels) if y == 1.0]
    negatives = [s for s, y in zip(scores, labels) if y == 0.0]
    if not positives or not negatives:
        return None
    wins = sum(
        1.0 if pos > neg else 0.5 if pos == neg else 0.0
        for pos in positives
        for neg in negatives
    )
    return wins / (len(positives) * len(negatives))


def train(rows):
    import torch

    torch.manual_seed(42)
    train_rows = [r for i, r in enumerate(rows) if i % 5 != 0]
    test_rows = [r for i, r in enumerate(rows) if i % 5 == 0]
    x_train = torch.tensor([r[0] for r in train_rows], dtype=torch.float32)
    y_train = torch.tensor([r[1] for r in train_rows], dtype=torch.float32)
    x_test = torch.tensor([r[0] for r in test_rows], dtype=torch.float32)
    y_test = [r[1] for r in test_rows]

    model = torch.nn.Linear(len(FEATURES), 1)
    with torch.no_grad():
        model.weight.copy_(torch.tensor([INITIAL_WEIGHTS], dtype=torch.float32))
        model.bias.zero_()
    optimizer = torch.optim.Adam(model.parameters(), lr=0.05, weight_decay=1e-4)
    loss_fn = torch.nn.BCEWithLogitsLoss()
    for _ in range(300):
        optimizer.zero_grad()
        loss = loss_fn(model(x_train).squeeze(1), y_train)
        loss.backward()
        optimizer.step()

    with torch.no_grad():
        scores = torch.sigmoid(model(x_test).squeeze(1)).tolist()
    accuracy = sum(
        1 for s, y in zip(scores, y_test) if (s >= 0.5) == (y == 1.0)
    ) / max(1, len(y_test))
    test_auc = auc(scores, y_test)
    return {
        "weights": {
            name: round(float(value), 6)
            for name, value in zip(FEATURES, model.weight.detach().tolist()[0])
        },
        "bias": round(float(model.bias.detach()), 6),
        "trained_rows": len(train_rows),
        "held_out_rows": len(test_rows),
        "held_out_accuracy": round(accuracy, 4),
        "held_out_auc": None if test_auc is None else round(test_auc, 4),
        "trained_at": datetime.now(timezone.utc).isoformat(),
        "note": "PyTorch logistic regression on real logged interactions; "
        "metrics are held-out.",
    }


@app.post("/train")
async def train_endpoint(x_train_token: str = Header(default="")):
    expected = os.environ.get("TRAIN_TOKEN", "")
    if not expected or x_train_token != expected:
        raise HTTPException(401, "Missing or wrong X-Train-Token")
    url, key = supabase_config()
    async with httpx.AsyncClient(timeout=60) as client:
        interactions = await fetch_table(
            client, url, key, "video_interactions",
            "user_id,video_id,action,watch_seconds,created_at",
        )
        videos = await fetch_table(
            client, url, key, "videos",
            "id,user_id,description_tags,likes_count,comments_count,"
            "views_count,created_at",
        )
        following_pairs = await fetch_following(client, url, key)
    rows = build_rows(interactions, videos, following_pairs)
    labels = {label for _, label in rows}
    if len(rows) < MIN_ROWS or len(labels) < 2:
        return JSONResponse(
            {
                "trained": False,
                "usable_rows": len(rows),
                "needed_rows": MIN_ROWS,
                "message": "Not enough real interaction data yet; "
                "weights unchanged.",
            },
            status_code=409,
        )
    result = train(rows)
    WEIGHTS_PATH.write_text(json.dumps(result, indent=2), encoding="utf-8")
    result["trained"] = True
    return result
