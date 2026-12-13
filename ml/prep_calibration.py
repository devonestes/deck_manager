"""Real 17Lands decks and their real results, to check how well Forge's AI
reproduces human outcomes (`mix mtg.calibrate` plays them; calibration_report.py
compares).

    uv run python prep_calibration.py BLB DSK FDN [--decks 8000] [--seed 0]

For each set writes data/calibration/<set>/:

    decks.jsonl  a random sample of deck builds (all skill levels), one per line:
                 {id, draft_id, build, main, splash, cards: {name: n} (maindeck,
                  basics included), games, wins, rank, user_wr_bucket}
    truth.json   human results over every game in the file: overall game win
                 rate, and games/wins by main colors and by maindecked card

17Lands players beat the Arena population, so their win rates average above
50%; compare relative to `mean`, not to 50%.
"""

import argparse
import csv
import gzip
import json
import random
import sys
import time
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "data" / "17lands"
OUT = ROOT / "data" / "calibration"


def count(v):
    """Card counts; some files write them as floats ("1.0")."""
    return int(float(v)) if v else 0


def prep(code, n_decks, seed, min_games):
    csv.field_size_limit(sys.maxsize)
    path = DATA / f"game_data_public.{code}.PremierDraft.csv.gz"
    decks = {}
    color_stats = defaultdict(lambda: [0, 0])
    card_stats = defaultdict(lambda: [0, 0])
    games = wins = 0

    with gzip.open(path, "rt", newline="") as h:
        rows = csv.reader(h)
        header = next(rows)
        col = {c: i for i, c in enumerate(header)}
        deck_cols = [(i, c[len("deck_"):]) for i, c in enumerate(header) if c.startswith("deck_")]
        d_i, b_i, won_i = col["draft_id"], col["build_index"], col["won"]
        main_i, splash_i = col["main_colors"], col["splash_colors"]
        rank_i, wr_i = col["rank"], col["user_game_win_rate_bucket"]

        for row in rows:
            won = row[won_i] in ("True", "true", "1")
            games += 1
            wins += won
            key = (row[d_i], row[b_i])
            deck = decks.get(key)
            if deck is None:
                cards = {name: n for i, name in deck_cols if (n := count(row[i]))}
                deck = decks[key] = {
                    "draft_id": row[d_i],
                    "build": int(float(row[b_i] or 0)),
                    "main": row[main_i],
                    "splash": row[splash_i],
                    "cards": cards,
                    "games": 0,
                    "wins": 0,
                    "rank": row[rank_i],
                    "user_wr_bucket": float(row[wr_i]) if row[wr_i] else None,
                }
            deck["games"] += 1
            deck["wins"] += won
            s = color_stats[row[main_i]]
            s[0] += 1
            s[1] += won
            for name in deck["cards"]:
                c = card_stats[name]
                c[0] += 1
                c[1] += won

    eligible = [d for d in decks.values() if d["games"] >= min_games and sum(d["cards"].values()) >= 40]
    sample = random.Random(seed).sample(eligible, min(n_decks, len(eligible)))
    out = OUT / code
    out.mkdir(parents=True, exist_ok=True)
    with open(out / "decks.jsonl", "w") as f:
        for i, d in enumerate(sample):
            f.write(json.dumps({"id": i, **d}) + "\n")
    truth = {
        "set": code,
        "games": games,
        "mean": wins / games,
        "colors": {k: {"games": g, "wins": w} for k, (g, w) in color_stats.items()},
        "cards": {k: {"games": g, "wins": w} for k, (g, w) in card_stats.items()},
    }
    (out / "truth.json").write_text(json.dumps(truth))
    return len(sample), len(eligible), len(decks), games


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("sets", nargs="+")
    ap.add_argument("--decks", type=int, default=8000)
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--min-games", type=int, default=3, help="real games a deck needs to be sampled")
    args = ap.parse_args()
    for code in args.sets:
        started = time.time()
        n, eligible, total, games = prep(code, args.decks, args.seed, args.min_games)
        print(f"{code}: sampled {n:,} of {eligible:,} eligible decks ({total:,} builds, {games:,} games) in {time.time() - started:.0f}s", flush=True)


if __name__ == "__main__":
    main()
