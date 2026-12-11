"""Strong players' picks from 17Lands draft data, as compact arrays.

    uv run python prep_drafts.py                 # every downloaded set
    uv run python prep_drafts.py TLA FDN         # just these

Streams each gzipped CSV (they're far too wide to load whole) and keeps picks
by players with a game win rate of at least --min-wr over at least
--min-games games. Writes data/17lands/processed/picks.<set>.npz:

    names     card names; every other card array indexes into this
    pack      [N, 16] cards in the pack (65535 = empty slot)
    pool      [N, 45] cards already drafted (65535 = empty slot)
    pick      [N]     the card taken
    pick_no   [N]     overall pick number, 0-based (pack * pack_size + pick)
    draft     [N]     draft id hash, for train/test splits by draft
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
PACK, POOL = 16, 45


def set_code(path):
    return re.match(r"draft_data_public\.(.+)\.PremierDraft\.csv\.gz", Path(path).name).group(1)


def prep(path, min_wr, min_games):
    csv.field_size_limit(sys.maxsize)
    with gzip.open(path, "rt", newline="") as h:
        rows = csv.reader(h)
        header = next(rows)
        col = {c: i for i, c in enumerate(header)}
        pack_cols = [(i, c[len("pack_card_"):]) for i, c in enumerate(header) if c.startswith("pack_card_")]
        names = [n for _, n in pack_cols]
        index = {n: i for i, n in enumerate(names)}
        pool_cols = [(col["pool_" + n], index[n]) for n in names if "pool_" + n in col]
        pack_cols = [(i, index[n]) for i, n in pack_cols]
        wr_i, ng_i = col["user_game_win_rate_bucket"], col["user_n_games_bucket"]
        pick_i, pn_i, pk_i, d_i = col["pick"], col["pick_number"], col["pack_number"], col["draft_id"]

        packs, pools, picks, pick_nos, drafts = [], [], [], [], []
        seen = kept = 0
        pack_size = None
        for row in rows:
            seen += 1
            try:
                if float(row[wr_i] or 0) < min_wr or int(row[ng_i] or 0) < min_games:
                    continue
            except ValueError:
                continue
            pick = index.get(row[pick_i])
            if pick is None:
                continue
            pack = [c for i, c in pack_cols if row[i] not in ("", "0") for _ in range(int(row[i]))]
            pool = [c for i, c in pool_cols if row[i] not in ("", "0") for _ in range(int(row[i]))]
            if pick not in pack or len(pack) > PACK or len(pool) > POOL:
                continue
            if int(row[pk_i]) == 0:
                # Cards left + picks already made in pack 1. Not just the P1P1
                # pack's size: some sets (TLA, Powered Cube) never record P1P1.
                pack_size = max(pack_size or 0, len(pack) + int(row[pn_i]))
            packs.append(pack + [PAD] * (PACK - len(pack)))
            pools.append(pool + [PAD] * (POOL - len(pool)))
            picks.append(pick)
            pick_nos.append((int(row[pk_i]), int(row[pn_i])))
            drafts.append(int(hashlib.md5(row[d_i].encode()).hexdigest()[:15], 16))
            kept += 1

    size = pack_size or PACK
    return {
        "names": np.array(names),
        "pack": np.array(packs, dtype=np.uint16),
        "pool": np.array(pools, dtype=np.uint16),
        "pick": np.array(picks, dtype=np.uint16),
        "pick_no": np.array([p * size + n for p, n in pick_nos], dtype=np.int16),
        "draft": np.array(drafts, dtype=np.int64),
    }, seen, kept


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("sets", nargs="*")
    ap.add_argument("--min-wr", type=float, default=0.58)
    ap.add_argument("--min-games", type=int, default=50)
    args = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)

    for path in sorted(glob.glob(str(DATA / "draft_data_public.*.PremierDraft.csv.gz"))):
        code = set_code(path)
        if args.sets and code not in args.sets and code.replace("Cube_-_", "") not in args.sets:
            continue
        started = time.time()
        arrays, seen, kept = prep(path, args.min_wr, args.min_games)
        np.savez_compressed(OUT / f"picks.{code}.npz", **arrays)
        drafts = len(np.unique(arrays["draft"]))
        print(f"{code}: {kept:,} of {seen:,} picks kept ({drafts:,} drafts) in {time.time() - started:.0f}s", flush=True)


if __name__ == "__main__":
    main()
