"""Why does the model disagree with strong players? Color vs card choice.

    uv run python diagnose_picks.py --model PATH [--sets BLB DSK]

For held-out picks, by pack: top-1 / top-3 agreement, and how disagreements
split between "model went off the drafter's colors" and "both stayed in the
drafter's colors but chose different cards". The drafter's colors are the
two colors with the most colored cards in their pool so far.
"""

import argparse

import numpy as np
import torch

import cards as card_features
from pick_model import batches, load_model, load_sets


@torch.no_grad()
def run(model, X, data, idx, device):
    top1, top3 = np.zeros(len(idx), int), np.zeros(len(idx), bool)
    pos = 0
    for pack, pool, t, target, b in batches(data, idx, 8192, device, False):
        logits = model(X, pack, pool, t)
        order = logits.argsort(1, descending=True)
        top1[pos : pos + len(b)] = order[:, 0].cpu().numpy()
        top3[pos : pos + len(b)] = (order[:, :3] == target[:, None]).any(1).cpu().numpy()
        pos += len(b)
    return top1, top3


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--sets", nargs="*", default=["BLB", "DSK"])
    args = ap.parse_args()
    device = "mps" if torch.backends.mps.is_available() else "cpu"
    model, featurizer, ckpt = load_model(args.model, device)
    codes = ckpt["sets"]
    names, data = load_sets(codes, 500_000)
    feats = featurizer.matrix(names, card_features.load_scryfall())
    X = torch.from_numpy(feats).to(device)
    colors = np.vstack([feats[:, card_features.COLOR_COLS] > 0, np.zeros((1, 5), bool)])  # row -1 = empty

    n_pack = (data["pack"] >= 0).sum(1)
    n_pool = (data["pool"] >= 0).sum(1)
    idx = np.flatnonzero((data["draft"] % 10 == 0) & np.isin(data["set"], [codes.index(s) for s in args.sets]) & (n_pack > 1))
    choice, top3 = run(model, X, data, idx, device)

    pack = data["pack"][idx]
    model_card = pack[np.arange(len(idx)), choice]
    human_card = data["pick"][idx]
    pool_colors = colors[data["pool"][idx]].sum(1)  # [N, 5] colored cards per color
    main = np.zeros_like(pool_colors, dtype=bool)
    top2 = np.argsort(-pool_colors, 1)[:, :2]
    main[np.arange(len(idx))[:, None], top2] = True
    committed = n_pool[idx] >= 5

    def on_color(card):
        c = colors[card]
        return ~c.any(1) | (c & main).any(1) & ~(c & ~main).any(1)  # colorless, or only main colors

    agree = model_card == human_card
    m_on, h_on = on_color(model_card), on_color(human_card)
    size = np.bincount((n_pack + n_pool)[idx][n_pool[idx] <= 3]).argmax()
    pack_no = np.minimum(n_pool[idx] // size, 2)

    print(f"{', '.join(args.sets)}: {len(idx):,} held-out picks (drafter's colors = top 2 colors in pool)\n")
    print(f"{'':<8}{'top-1':>8}{'top-3':>8}  | of disagreements:{'model off-color, human on':>27}{'both on-color':>15}{'human off-color':>17}")
    for p in range(3):
        m = (pack_no == p) & committed
        d = m & ~agree
        print(
            f"{'pack ' + str(p + 1):<8}{agree[m].mean():>8.1%}{top3[m].mean():>8.1%}  | {'':<17}"
            f"{(d & ~m_on & h_on).sum() / d.sum():>27.1%}{(d & m_on & h_on).sum() / d.sum():>15.1%}"
            f"{(d & ~h_on).sum() / d.sum():>17.1%}"
        )
    print("\n(picks with at least 5 cards already drafted)")


if __name__ == "__main__":
    main()
