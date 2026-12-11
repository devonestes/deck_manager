"""Agreement with strong players by pack and by pick within the pack.

    uv run python eval_picks.py --model data/models/pick_model.holdout-BLB-DSK.pt

Uses the same held-out drafts as training (every 10th draft by id hash; all
of a --holdout set's drafts were unseen anyway). Forced picks (one card
left) are left out: they can't be wrong. A blank cell means 17Lands has no
such picks (TLA and the Powered Cube files have no pack 1, pick 1).
"""

import argparse
from pathlib import Path

import numpy as np
import torch

import cards as card_features
from pick_model import batches, load_model, load_sets

STAGES = [("pick 1", 0, 1), ("2-5", 1, 5), ("6-10", 5, 10), ("11+", 10, 99)]


@torch.no_grad()
def predictions(model, X, data, idx, device):
    correct = np.zeros(len(idx), dtype=bool)
    pos = 0
    for pack, pool, t, target, b in batches(data, idx, 8192, device, False):
        correct[pos : pos + len(b)] = (model(X, pack, pool, t).argmax(1) == target).cpu().numpy()
        pos += len(b)
    return correct


def table(label, correct, pack_no, pick_in_pack):
    print(f"\n{label}")
    print(f"{'':<8}" + "".join(f"{s:>9}" for s, _, _ in STAGES) + f"{'all':>9}")
    for p in range(3):
        cells = []
        for _, lo, hi in STAGES:
            m = (pack_no == p) & (pick_in_pack >= lo) & (pick_in_pack < hi)
            cells.append(f"{correct[m].mean():>9.1%}" if m.any() else f"{'':>9}")
        m = pack_no == p
        print(f"{'pack ' + str(p + 1):<8}" + "".join(cells) + f"{correct[m].mean():>9.1%}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--sets", nargs="*", help="sets to report (default: holdouts, then a few trained sets)")
    args = ap.parse_args()

    device = "mps" if torch.backends.mps.is_available() else "cpu"
    model, featurizer, ckpt = load_model(args.model, device)
    codes = ckpt["sets"]
    names, data = load_sets(codes, 500_000)
    X = torch.from_numpy(featurizer.matrix(names, card_features.load_scryfall())).to(device)

    holdout = ckpt.get("holdout") or []
    report = args.sets or holdout + [c for c in ("FDN", "TLA", "MH3", "Cube_-_Powered") if c not in holdout]
    groups = {"unseen sets (" + ", ".join(holdout) + ")": holdout} if holdout else {}
    groups |= {f"{c}{' (unseen)' if c in holdout else ''}": [c] for c in report}

    test = data["draft"] % 10 == 0
    n_pack = (data["pack"] >= 0).sum(1)
    for label, sets in groups.items():
        in_sets = np.isin(data["set"], [codes.index(s) for s in sets])
        # Position from how many cards the drafter already has, with the set's
        # usual pack size: early in pack 1, cards left + cards drafted = pack
        # size. (Some sets, e.g. TLA and the Powered Cube, never record P1P1.)
        n_pool = (data["pool"] >= 0).sum(1)
        size = np.zeros(len(n_pack), dtype=np.int64)
        for s in sets:
            m = data["set"] == codes.index(s)
            size[m] = np.bincount((n_pack + n_pool)[m & (n_pool <= 3)]).argmax()
        idx = np.flatnonzero(test & in_sets & (n_pack > 1))
        pack_no = np.minimum(n_pool[idx] // size[idx], 2)
        pick_in_pack = n_pool[idx] - pack_no * size[idx]
        table(f"{label}: {len(idx):,} picks", predictions(model, X, data, idx, device), pack_no, pick_in_pack)


if __name__ == "__main__":
    main()
