"""Train LinkUp's For You recommendation weights with PyTorch.

Pipeline (TikTok/Reels idea, small scale):
  1. App logs views/likes into Supabase `video_interactions`
     (see video_interactions.sql in this folder).
  2. Export a CSV with the FEATURES columns plus binary `engaged`
     (1 = liked/commented/watched long, 0 = skipped quickly).
  3. Run on a PC:  python train_recommendation.py data.csv
  4. Exports model_weights.json for the Hono API / app
     (RecommendationWeights.fromJson). Inference is a dot product;
     PyTorch cannot run inside Cloudflare Workers and does not need to.

Honesty rules: no/insufficient real data -> exits without training;
never synthetic data; metrics are held-out, never training numbers.
"""

import csv
import json
import math
import sys
from pathlib import Path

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
MIN_ROWS = 200


def load_rows(path):
    with path.open(newline="", encoding="utf-8") as handle:
        reader = csv.DictReader(handle)
        missing = [
            c for c in FEATURES + ["engaged"]
            if c not in (reader.fieldnames or [])
        ]
        if missing:
            raise SystemExit(f"CSV is missing columns: {missing}")
        rows = []
        for row in reader:
            try:
                features = [float(row[name]) for name in FEATURES]
                label = float(row["engaged"])
            except (TypeError, ValueError):
                continue
            if label in (0.0, 1.0):
                rows.append((features, label))
    return rows


def auc(scores, labels):
    positives = [s for s, y in zip(scores, labels) if y == 1.0]
    negatives = [s for s, y in zip(scores, labels) if y == 0.0]
    if not positives or not negatives:
        return None
    wins = 0.0
    for pos in positives:
        for neg in negatives:
            wins += 1.0 if pos > neg else 0.5 if pos == neg else 0.0
    return wins / (len(positives) * len(negatives))


def main():
    if len(sys.argv) < 2:
        print("Usage: python train_recommendation.py <interactions.csv>")
        return 2
    data_path = Path(sys.argv[1])
    if not data_path.exists():
        print(f"No such file: {data_path}. Nothing trained.")
        return 2
    rows = load_rows(data_path)
    if len(rows) < MIN_ROWS:
        print(f"Only {len(rows)} usable rows; need at least {MIN_ROWS}.")
        print("Keep collecting views/likes, then train again. Until then")
        print("the app uses the hand-set starting weights.")
        return 2
    try:
        import torch
    except ImportError:
        print("PyTorch missing. Run: pip install -r requirements.txt")
        return 2

    torch.manual_seed(42)
    train_rows = [r for i, r in enumerate(rows) if i % 5 != 0]
    test_rows = [r for i, r in enumerate(rows) if i % 5 == 0]
    x_train = torch.tensor([r[0] for r in train_rows], dtype=torch.float32)
    y_train = torch.tensor([r[1] for r in train_rows], dtype=torch.float32)
    x_test = torch.tensor([r[0] for r in test_rows], dtype=torch.float32)
    y_test = [r[1] for r in test_rows]

    model = torch.nn.Linear(len(FEATURES), 1)
    initial = [3.0, 0.8, 2.0, 1.2, 0.6, 0.7, 1.0, 0.8, -1.5]
    with torch.no_grad():
        model.weight.copy_(torch.tensor([initial], dtype=torch.float32))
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
    output = {
        "weights": {
            name: round(float(value), 6)
            for name, value in zip(FEATURES, model.weight.detach().tolist()[0])
        },
        "bias": round(float(model.bias.detach()), 6),
        "trained_rows": len(train_rows),
        "held_out_rows": len(test_rows),
        "held_out_accuracy": round(accuracy, 4),
        "held_out_auc": None if test_auc is None else round(test_auc, 4),
        "note": "PyTorch logistic regression on real logged interactions; "
        "metrics are held-out.",
    }
    out_path = Path(__file__).with_name("model_weights.json")
    out_path.write_text(json.dumps(output, indent=2), encoding="utf-8")
    print(f"Trained {len(train_rows)} rows, held out {len(test_rows)}.")
    print(f"Held-out accuracy {accuracy:.4f}, AUC {test_auc}")
    print(f"Weights: {out_path}")
    return 0 if math.isfinite(accuracy) else 1


if __name__ == "__main__":
    raise SystemExit(main())
