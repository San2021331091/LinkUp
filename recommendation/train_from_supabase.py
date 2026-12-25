"""Train LinkUp's PyTorch recommendation model from Supabase data.

This is the GitHub Actions entry point. It does not need an always-on
server: a scheduled/manual workflow runs this script, the script reads
real `video_interactions` rows with the Supabase service role key,
trains only when enough usable real data exists, publishes the learned
weights to `public.recommendation_weights`, and writes the same model
JSON to `recommendation/model_weights.json` so the workflow can commit
it as a visible record.

Required environment variables (GitHub Actions secrets, never code):
  SUPABASE_URL
  SUPABASE_SERVICE_ROLE_KEY

Honesty rules:
  * Fewer than MIN_ROWS usable real interactions -> exit 0, publish
    nothing, app keeps hand-set weights.
  * Only one label class, or a chronological train/test split with
    only one class -> exit 0, publish nothing.
  * No synthetic rows. Metrics are chronological held-out metrics,
    never training accuracy.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import re
import sys
from collections import Counter, defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import httpx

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
    "share_rate",
    "skip_rate",
    "watch_quality",
    "engagement_volume",
]
INITIAL_WEIGHTS = [3.0, 0.8, 2.0, 1.2, 0.6, 0.7, 1.0, 0.8, -1.5, 1.5, -1.2, 1.0, 0.5]
MIN_ROWS = 200
PAGE_SIZE = 1000


def write_summary(lines: list[str]) -> None:
    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if not summary_path:
        return
    try:
        with open(summary_path, "a", encoding="utf-8") as summary:
            summary.write("\n".join(lines) + "\n")
    except OSError:
        pass


def supabase_config() -> tuple[str, str]:
    url = os.environ.get("SUPABASE_URL", "").strip().rstrip("/")
    key = os.environ.get("SUPABASE_SERVICE_ROLE_KEY", "").strip()
    if not url or not key:
        raise RuntimeError(
            "Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY. "
            "Add both as GitHub Actions repository secrets."
        )
    return url, key


def headers(key: str, *, prefer: str | None = None) -> dict[str, str]:
    result = {
        "apikey": key,
        "Authorization": f"Bearer {key}",
        "Content-Type": "application/json",
    }
    if prefer:
        result["Prefer"] = prefer
    return result


def fetch_table(
    client: httpx.Client,
    url: str,
    key: str,
    table: str,
    select: str,
    order: str,
) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    offset = 0
    while True:
        response = client.get(
            f"{url}/rest/v1/{table}",
            params={
                "select": select,
                "order": order,
                "limit": PAGE_SIZE,
                "offset": offset,
            },
            headers=headers(key),
        )
        if response.status_code != 200:
            detail = response.text[:300].replace("\n", " ")
            raise RuntimeError(
                f"Supabase {table} fetch failed "
                f"({response.status_code}): {detail}"
            )
        batch = response.json()
        if not isinstance(batch, list):
            raise RuntimeError(f"Supabase {table} fetch returned non-list data")
        rows.extend(row for row in batch if isinstance(row, dict))
        if len(batch) < PAGE_SIZE:
            return rows
        offset += PAGE_SIZE


def parse_time(value: Any) -> datetime | None:
    if not value:
        return None
    try:
        parsed = datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed


def hashtags(text: Any) -> set[str]:
    return {
        tag.lower()
        for tag in re.findall(r"#([\w]+)", str(text or ""), re.UNICODE)
    }


def safe_int(value: Any) -> int:
    try:
        return max(0, int(value or 0))
    except (TypeError, ValueError):
        return 0


def safe_float(value: Any) -> float | None:
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def label_of(row: dict[str, Any]) -> float | None:
    action = row.get("action")
    if action in ("like", "comment", "share", "complete"):
        return 1.0
    if action == "skip":
        return 0.0
    if action == "view":
        watch = safe_float(row.get("watch_seconds"))
        if watch is not None:
            if watch >= 15:
                return 1.0
            if watch < 2:
                return 0.0
    return None


def following_pairs(users: list[dict[str, Any]]) -> set[tuple[str, str]]:
    """LinkUp stores follows as `users.following` (array of user ids)."""
    pairs: set[tuple[str, str]] = set()
    for user in users:
        follower = user.get("uid") or user.get("id")
        following = user.get("following") or []
        if isinstance(following, str):
            try:
                following = json.loads(following)
            except ValueError:
                following = []
        if not follower or not isinstance(following, list):
            continue
        for followed in following:
            if followed:
                pairs.add((str(follower), str(followed)))
    return pairs


def build_rows(
    interactions: list[dict[str, Any]],
    videos: list[dict[str, Any]],
    follows: set[tuple[str, str]],
) -> list[tuple[list[float], float]]:
    video_by_id = {str(v["id"]): v for v in videos if v.get("id")}
    ordered = sorted(
        interactions,
        key=lambda row: (
            parse_time(row.get("created_at"))
            or datetime.min.replace(tzinfo=timezone.utc),
            safe_int(row.get("id")),
        ),
    )

    # Affinity/seen features use only events before the current row.
    # Counting future likes would leak the answer into training.
    liked_creators: dict[str, Counter[str]] = defaultdict(Counter)
    liked_tags: dict[str, Counter[str]] = defaultdict(Counter)
    seen_pairs: set[tuple[str, str]] = set()
    # Per-video aggregates from events BEFORE the current row only,
    # so share/skip/watch features never leak the future.
    video_stats: dict[str, dict[str, float]] = defaultdict(
        lambda: {"shares": 0, "skips": 0, "watch_sum": 0.0, "samples": 0}
    )
    rows: list[tuple[list[float], float]] = []

    for row in ordered:
        user = str(row.get("user_id") or "")
        video_id = str(row.get("video_id") or "")
        video = video_by_id.get(video_id)
        label = label_of(row)

        if user and video and label is not None:
            creator = str(video.get("user_id") or "")
            at = parse_time(row.get("created_at")) or datetime.now(timezone.utc)
            created = parse_time(video.get("created_at"))
            age_hours = 24 * 30.0
            if created:
                age_hours = max(0.0, (at - created).total_seconds() / 3600.0)
            views = safe_int(video.get("views_count"))
            likes = safe_int(video.get("likes_count"))
            comments = safe_int(video.get("comments_count"))
            stats = video_stats[video_id]
            shares = stats["shares"]
            avg_watch = (
                stats["watch_sum"] / stats["samples"]
                if stats["samples"] > 0
                else 0.0
            )
            tags = hashtags(video.get("description_tags"))
            tag_likes = sum(liked_tags[user][tag] for tag in tags)
            features = [
                math.exp(-age_hours / 72.0),
                1.0 if age_hours < 6 else 0.0,
                min(1.0, likes / (views + 20.0) * 5),
                min(1.0, comments / (views + 20.0) * 10),
                min(1.0, math.log(views + 1) / math.log(100000)),
                1.0 if (user, creator) in follows else 0.0,
                min(1.0, liked_creators[user][creator] / 3.0),
                0.0 if not tags else min(1.0, tag_likes / (len(tags) * 2.0)),
                1.0 if (user, video_id) in seen_pairs else 0.0,
                min(1.0, shares / (views + 20.0) * 10),
                min(1.0, stats["skips"] / (views + 20.0)),
                min(1.0, avg_watch / 30.0),
                min(
                    1.0,
                    math.log(likes + comments + shares + 1) / math.log(10000),
                ),
            ]
            rows.append((features, label))

        if video_id:
            stats = video_stats[video_id]
            action = row.get("action")
            if action == "share":
                stats["shares"] += 1
            if action == "skip":
                stats["skips"] += 1
            watch = safe_float(row.get("watch_seconds"))
            if watch is not None:
                stats["watch_sum"] += max(0.0, watch)
                stats["samples"] += 1
        if user and video_id:
            seen_pairs.add((user, video_id))
        if user and video and row.get("action") == "like":
            creator = str(video.get("user_id") or "")
            if creator:
                liked_creators[user][creator] += 1
            for tag in hashtags(video.get("description_tags")):
                liked_tags[user][tag] += 1

    return rows


def auc(scores: list[float], labels: list[float]) -> float | None:
    positives = sum(1 for label in labels if label == 1.0)
    negatives = len(labels) - positives
    if positives == 0 or negatives == 0:
        return None
    ranked = sorted(zip(scores, labels), key=lambda pair: pair[0])
    rank_sum = 0.0
    index = 0
    while index < len(ranked):
        end = index + 1
        while end < len(ranked) and ranked[end][0] == ranked[index][0]:
            end += 1
        average_rank = (index + 1 + end) / 2.0
        rank_sum += average_rank * sum(
            1 for _, label in ranked[index:end] if label == 1.0
        )
        index = end
    return (rank_sum - positives * (positives + 1) / 2.0) / (
        positives * negatives
    )


def clamp(value: float, low: float = -6.0, high: float = 6.0) -> float:
    return max(low, min(high, value))


def train(rows: list[tuple[list[float], float]]) -> dict[str, Any] | None:
    # PyTorch logistic regression. Vibe confirmed on 2026-12-26:
    # keep Torch (XGBoost was considered and dropped).
    import torch

    split = int(len(rows) * 0.8)
    train_rows = rows[:split]
    test_rows = rows[split:]
    if len({label for _, label in train_rows}) < 2:
        return None
    if len({label for _, label in test_rows}) < 2:
        return None

    torch.manual_seed(42)
    x_train = torch.tensor([row[0] for row in train_rows], dtype=torch.float32)
    y_train = torch.tensor([row[1] for row in train_rows], dtype=torch.float32)
    x_test = torch.tensor([row[0] for row in test_rows], dtype=torch.float32)
    y_test = [row[1] for row in test_rows]

    model = torch.nn.Linear(len(FEATURES), 1)
    with torch.no_grad():
        model.weight.copy_(torch.tensor([INITIAL_WEIGHTS], dtype=torch.float32))
        model.bias.zero_()
    optimizer = torch.optim.Adam(model.parameters(), lr=0.05, weight_decay=1e-3)
    loss_fn = torch.nn.BCEWithLogitsLoss()
    for _ in range(300):
        optimizer.zero_grad()
        loss = loss_fn(model(x_train).squeeze(1), y_train)
        loss.backward()
        optimizer.step()

    with torch.no_grad():
        scores = torch.sigmoid(model(x_test).squeeze(1)).tolist()
    accuracy = sum(
        1 for score, label in zip(scores, y_test)
        if (score >= 0.5) == (label == 1.0)
    ) / len(y_test)
    test_auc = auc(scores, y_test)
    learned = model.weight.detach().tolist()[0]
    return {
        "model_type": "pytorch_logistic_regression",
        "weights": {
            name: round(clamp(float(value)), 6)
            for name, value in zip(FEATURES, learned)
        },
        "bias": round(clamp(float(model.bias.detach())), 6),
        "trained": True,
        "usable_rows": len(rows),
        "trained_rows": len(train_rows),
        "held_out_rows": len(test_rows),
        "held_out_accuracy": round(accuracy, 4),
        "held_out_auc": None if test_auc is None else round(test_auc, 4),
        "trained_at": datetime.now(timezone.utc).isoformat(),
        "note": (
            "PyTorch logistic regression trained in GitHub Actions on "
            "real logged interactions; chronological held-out metrics."
        ),
    }


def publish_weights(
    client: httpx.Client,
    url: str,
    key: str,
    model: dict[str, Any],
) -> None:
    response = client.post(
        f"{url}/rest/v1/recommendation_weights",
        params={"on_conflict": "id"},
        headers=headers(
            key, prefer="resolution=merge-duplicates,return=minimal"
        ),
        json={
            "id": 1,
            "model": model,
            "updated_at": datetime.now(timezone.utc).isoformat(),
        },
    )
    if response.status_code not in (200, 201, 204):
        detail = response.text[:300].replace("\n", " ")
        raise RuntimeError(
            "Publishing recommendation weights failed "
            f"({response.status_code}): {detail}. "
            "Run recommendation/recommendation_weights.sql in Supabase first."
        )


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--output",
        default=str(Path(__file__).with_name("model_weights.json")),
        help="Where to write the trained model JSON record.",
    )
    args = parser.parse_args()

    try:
        url, key = supabase_config()
        with httpx.Client(timeout=60) as client:
            interactions = fetch_table(
                client,
                url,
                key,
                "video_interactions",
                "id,user_id,video_id,action,watch_seconds,created_at",
                "created_at.asc,id.asc",
            )
            videos = fetch_table(
                client,
                url,
                key,
                "videos",
                "id,user_id,description_tags,likes_count,comments_count,"
                "views_count,created_at",
                "id.asc",
            )
            users = fetch_table(
                client, url, key, "users", "uid,following", "uid.asc"
            )
            rows = build_rows(interactions, videos, following_pairs(users))
            labels = Counter(label for _, label in rows)
            print(
                f"Usable real interactions: {len(rows)} "
                f"(positive={labels.get(1.0, 0)}, "
                f"negative={labels.get(0.0, 0)}, needed={MIN_ROWS})"
            )
            if len(rows) < MIN_ROWS or len(labels) < 2:
                print(
                    "Not enough balanced real interaction data yet; "
                    "weights unchanged and nothing published."
                )
                write_summary([
                    "## LinkUp recommendation training",
                    "",
                    f"- Usable real interactions: **{len(rows)} / {MIN_ROWS}**",
                    f"- Positive: {labels.get(1.0, 0)}; "
                    f"negative: {labels.get(0.0, 0)}",
                    "- Result: waiting for more real data; "
                    "hand-set weights remain active.",
                ])
                return 0

            model = train(rows)
            if model is None:
                print(
                    "Chronological train/test split does not contain "
                    "both label classes yet; weights unchanged."
                )
                write_summary([
                    "## LinkUp recommendation training",
                    "",
                    f"- Usable real interactions: **{len(rows)}**",
                    "- Result: waiting for a balanced chronological "
                    "train/test split; hand-set weights remain active.",
                ])
                return 0

            publish_weights(client, url, key, model)
    except (RuntimeError, httpx.HTTPError) as error:
        print(f"Training setup error: {error}", file=sys.stderr)
        return 2

    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(model, indent=2) + "\n", encoding="utf-8")
    print(
        "Trained and published recommendation weights: "
        f"held_out_accuracy={model['held_out_accuracy']}, "
        f"held_out_auc={model['held_out_auc']}, "
        f"held_out_rows={model['held_out_rows']}"
    )
    write_summary([
        "## LinkUp recommendation training",
        "",
        f"- Usable real interactions: **{model['usable_rows']}**",
        f"- Held-out rows: {model['held_out_rows']}",
        f"- Held-out accuracy: {model['held_out_accuracy']}",
        f"- Held-out AUC: {model['held_out_auc']}",
        "- Result: trained weights published to Supabase and "
        "committed as `recommendation/model_weights.json`.",
    ])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
