"""Strong players' deckbuilding from 17Lands game data, as compact arrays.

    uv run python prep_decks.py                  # every downloaded set
    uv run python prep_decks.py BLB DSK

One row per deck build (game data repeats it for every game). Keeps builds by
players with a game win rate of at least --min-wr over --min-games games.
Writes data/17lands/processed/decks.<set>.npz:

    names     card names; card arrays index into this
    pool      [N, 56] every non-basic card in the pool, one slot per copy (65535 = empty)
    in_deck   [N, 56] 1 if that copy was maindecked
    basics    [N, 5]  basic lands played: W U B R G
    main      [N]     17Lands' main colors, e.g. "UB"
    splash    [N]     17Lands' splash colors ("" for none)
    draft     [N]     draft id hash
"""

import argparse
import csv
import glob
import gzip
import hashlib
import re
import sys
import time
from pathlib import Path

import numpy as np

DATA = Path(__file__).resolve().parent.parent / "data" / "17lands"
OUT = DATA / "processed"
PAD = 65535
POOL = 56
BASICS = ["Plains", "Island", "Swamp", "Mountain", "Forest"]


def count(v):
    """Card counts; some files write them as floats ("1.0")."""
    return int(float(v)) if v else 0


def set_code(path):
    return re.match(r"game_data_public\.(.+)\.PremierDraft\.csv\.gz", Path(path).name).group(1)


def prep(path, min_wr, min_games):
    csv.field_size_limit(sys.maxsize)
    with gzip.open(path, "rt", newline="") as h:
        rows = csv.reader(h)
        header = next(rows)
        col = {c: i for i, c in enumerate(header)}
        names = [c[len("deck_"):] for c in header if c.startswith("deck_") and c[5:] not in BASICS + ["Wastes"]]
        cards = [(col["deck_" + n], col.get("sideboard_" + n), i) for i, n in enumerate(names)]
        basic_cols = [col["deck_" + b] for b in BASICS]
        wr_i, ng_i, d_i, b_i = col["user_game_win_rate_bucket"], col["user_n_games_bucket"], col["draft_id"], col["build_index"]
        main_i, splash_i = col["main_colors"], col["splash_colors"]

        seen, out = set(), {k: [] for k in ("pool", "in_deck", "basics", "main", "splash", "draft")}
        total = 0
        for row in rows:
            key = (row[d_i], row[b_i])
            if key in seen:
                continue
            seen.add(key)
            total += 1
            try:
                if float(row[wr_i] or 0) < min_wr or count(row[ng_i]) < min_games:
                    continue
            except ValueError:
                continue
            pool, in_deck = [], []
            for di, si, ci in cards:
                d = count(row[di])
                s = count(row[si]) if si is not None else 0
                pool += [ci] * (d + s)
                in_deck += [1] * d + [0] * s
            if len(pool) > POOL or not any(in_deck):
                continue
            out["pool"].append(pool + [PAD] * (POOL - len(pool)))
            out["in_deck"].append(in_deck + [0] * (POOL - len(in_deck)))
            out["basics"].append([count(row[i]) for i in basic_cols])
            out["main"].append(row[main_i])
            out["splash"].append(row[splash_i])
            out["draft"].append(int(hashlib.md5(row[d_i].encode()).hexdigest()[:15], 16))

    arrays = {
        "names": np.array(names),
        "pool": np.array(out["pool"], dtype=np.uint16),
        "in_deck": np.array(out["in_deck"], dtype=np.uint8),
        "basics": np.array(out["basics"], dtype=np.int8),
        "main": np.array(out["main"]),
        "splash": np.array(out["splash"]),
        "draft": np.array(out["draft"], dtype=np.int64),
    }
    return arrays, total


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("sets", nargs="*")
    ap.add_argument("--min-wr", type=float, default=0.58)
    ap.add_argument("--min-games", type=int, default=50)
    args = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    for path in sorted(glob.glob(str(DATA / "game_data_public.*.PremierDraft.csv.gz"))):
        code = set_code(path)
        if args.sets and code not in args.sets and code.replace("Cube_-_", "") not in args.sets:
            continue
        started = time.time()
        arrays, total = prep(path, args.min_wr, args.min_games)
        np.savez_compressed(OUT / f"decks.{code}.npz", **arrays)
        n = len(arrays["draft"])
        print(f"{code}: {n:,} of {total:,} deck builds kept in {time.time() - started:.0f}s", flush=True)


if __name__ == "__main__":
    main()
