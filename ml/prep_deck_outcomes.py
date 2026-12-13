"""Every 17Lands deck build with its real results, for the deck-strength model.

Reads data/17lands/game_data_public.<SET>.PremierDraft.csv.gz and writes
data/deck_outcomes/<SET>.parquet, one row per deck build (draft_id, build_index):

    draft_id, build, games, wins, play_rate, mull_rate, skill (the pilot's
    17Lands game win rate bucket, null if unknown), main, splash,
    cards (list of names, basics included), counts (list of ints)

    uv run python prep_deck_outcomes.py [SET ...]   # default: every downloaded set
"""

import sys
import time
from pathlib import Path

import polars as pl

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "data" / "17lands"
OUT = ROOT / "data" / "deck_outcomes"


def prep(code):
    path = DATA / f"game_data_public.{code}.PremierDraft.csv.gz"
    header = pl.read_csv(path, n_rows=0).columns
    deck_cols = [c for c in header if c.startswith("deck_")]
    keep = ["draft_id", "build_index", "won", "on_play", "num_mulligans", "user_game_win_rate_bucket",
            "main_colors", "splash_colors"] + deck_cols
    # Card counts as numbers (some files write "1.0"), the rest as text and cast below.
    schema = {c: pl.Float32 for c in deck_cols} | {c: pl.Utf8 for c in keep[:8]}
    df = pl.read_csv(path, columns=keep, schema_overrides=schema, infer_schema_length=0)

    num = lambda c: pl.col(c).cast(pl.Float64, strict=False)  # noqa: E731
    truthy = lambda c: pl.col(c).str.to_lowercase().is_in(["true", "1", "1.0"]).cast(pl.Float64)  # noqa: E731
    g = (
        df.with_columns(won=truthy("won"), on_play=truthy("on_play"), mull=num("num_mulligans"),
                        skill=num("user_game_win_rate_bucket"), *[pl.col(c).fill_null(0).cast(pl.Int16) for c in deck_cols])
        .group_by("draft_id", "build_index")
        .agg(games=pl.len(), wins=pl.col("won").sum(), play_rate=pl.col("on_play").mean(),
             mull_rate=pl.col("mull").mean(), skill=pl.col("skill").first(),
             main=pl.col("main_colors").first(), splash=pl.col("splash_colors").first(),
             *[pl.col(c).first() for c in deck_cols])
    )
    names = [c[len("deck_"):] for c in deck_cols]
    counts = g.select(deck_cols).to_numpy()
    cards, cnts = [], []
    for row in counts:
        idx = row.nonzero()[0]
        cards.append([names[i] for i in idx])
        cnts.append(row[idx].astype(int).tolist())
    out = g.select("draft_id", pl.col("build_index").cast(pl.Int32).alias("build"), "games", "wins", "play_rate",
                   "mull_rate", "skill", "main", "splash").with_columns(
        cards=pl.Series(cards, dtype=pl.List(pl.Utf8)), counts=pl.Series(cnts, dtype=pl.List(pl.Int16)))
    OUT.mkdir(parents=True, exist_ok=True)
    out.write_parquet(OUT / f"{code}.parquet")
    return out.height, int(out["games"].sum())


def main(codes):
    codes = codes or sorted(p.name.split(".")[1] for p in DATA.glob("game_data_public.*.PremierDraft.csv.gz"))
    for code in codes:
        t = time.time()
        decks, games = prep(code)
        print(f"{code}: {decks} decks, {games} games ({time.time() - t:.0f}s)", flush=True)


if __name__ == "__main__":
    main(sys.argv[1:])
