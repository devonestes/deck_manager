"""Do the models' mana curves match strong players'?

    uv run python curve_check.py --pick PICK.pt --deck DECK.pt --sets BLB DSK FDN [--baseline 500]

Deckbuilding: average nonland cards per mana value in the model's deck vs
the player's deck for the same held-out pools (and, with --baseline N, the
simulator's heuristic deckbuilder on N pools per set).

Drafting: mana values of the cards the pick model takes vs what the player
took from the same packs, and how much more (or less) expensive the model's
choice is when they disagree. Lands are left out everywhere.
"""

import argparse
import json
import subprocess
import tempfile
from pathlib import Path

import numpy as np
import torch

import cards as card_features
import deck_model as dm
import pick_model as pm

BUCKETS = ["0-1", "2", "3", "4", "5", "6+"]


def card_info(names):
    by = card_features.load_scryfall()
    cmc = np.array([by[n].get("cmc", 0.0) if n in by else np.nan for n in names] + [np.nan])
    land = np.array(["Land" in card_features.front(by[n], "type_line", "").split("—")[0] if n in by else True for n in names] + [True])
    return cmc, land


def bucket(cmc):
    return np.clip(np.floor(cmc), 1, 6).astype(int) - 1  # 0-1 -> 0, ..., 6+ -> 5


def curve(decks, cmc, land):
    """Average nonland cards per bucket over a list of card-index arrays."""
    out = np.zeros(6)
    for d in decks:
        d = d[~land[d]]
        out += np.bincount(bucket(cmc[d]), minlength=6)
    return out / max(len(decks), 1)


def show_curves(label, rows):
    print(f"\n{label}")
    print(f"{'':<22}" + "".join(f"{b:>7}" for b in BUCKETS) + f"{'spells':>8}{'avg MV':>8}")
    for name, c, avg in rows:
        print(f"{name:<22}" + "".join(f"{x:>7.2f}" for x in c) + f"{c.sum():>8.1f}{avg:>8.2f}")


def avg_mv(decks, cmc, land):
    vals = np.concatenate([cmc[d[~land[d]]] for d in decks]) if decks else np.array([np.nan])
    return np.nanmean(vals)


@torch.no_grad()
def deck_curves(args, device):
    model, featurizer, ckpt = pm.load_model(args.pick, "cpu")  # featurizer only
    ckpt = torch.load(args.deck, weights_only=False)
    deck = dm.DeckModel(ckpt["n_features"]).to(device)
    deck.load_state_dict(ckpt["state"])
    deck.eval()
    names, data = dm.load_decks(args.sets)
    featurizer = card_features.Featurizer.from_json(ckpt["featurizer"])
    X = torch.from_numpy(featurizer.matrix(names, card_features.load_scryfall())).to(device)
    cmc, land = card_info(names)

    for s, code in enumerate(args.sets):
        idx = np.flatnonzero((data["draft"] % 10 == 0) & (data["set"] == s))
        human, mine = [], []
        for pool, keep, basics, b in dm.batches(data, idx, 1024, device, False):
            logits, b_pred = deck(X, pool)
            order = logits.argsort(1, descending=True).cpu().numpy()
            b_pred = b_pred.cpu().numpy()
            pool_np, keep_np = pool.cpu().numpy(), keep.cpu().numpy()
            for i in range(len(b)):
                human.append(pool_np[i][keep_np[i] > 0])
                k = int(np.clip(40 - round(b_pred[i].sum()), 15, 40))
                mine.append(pool_np[i][order[i][:k]])
        rows = [("strong players", curve(human, cmc, land), avg_mv(human, cmc, land)),
                ("deck model", curve(mine, cmc, land), avg_mv(mine, cmc, land))]
        if args.baseline:
            sample = np.random.default_rng(0).choice(len(idx), min(args.baseline, len(idx)), replace=False)
            base, base_human = baseline_decks(names, data, idx[sample])
            rows += [("strong players (sample)", curve(base_human, cmc, land), avg_mv(base_human, cmc, land)),
                     ("heuristic builder", curve(base, cmc, land), avg_mv(base, cmc, land))]
        show_curves(f"{code}: nonland cards per deck by mana value ({len(idx):,} held-out decks)", rows)


def baseline_decks(names, data, rows):
    index = {n: i for i, n in enumerate(names)}
    pools = [{"id": int(i), "pool": [names[c] for c in data["pool"][i][data["pool"][i] >= 0]]} for i in rows]
    with tempfile.TemporaryDirectory() as tmp:
        src, dst = Path(tmp) / "pools.json", Path(tmp) / "decks.json"
        src.write_text(json.dumps(pools))
        subprocess.run(["nice", "-n", "5", "mix", "run", "ml/baseline_decks.exs", str(src), str(dst)], cwd=pm.ROOT, check=True)
        built = json.loads(dst.read_text())
    out, human = [], []
    for d in built:
        i = d["id"]
        chosen = np.array([index.get(n, index.get(n.split(" // ")[0], -1)) for n in d["nonbasics"]])
        out.append(chosen[chosen >= 0])
        pool, keep = data["pool"][i], data["in_deck"][i]
        human.append(pool[(keep > 0) & (pool >= 0)])
    return out, human


@torch.no_grad()
def pick_curves(args, device):
    model, featurizer, ckpt = pm.load_model(args.pick, device)
    names, data = pm.load_sets(ckpt["sets"], 500_000)
    X = torch.from_numpy(featurizer.matrix(names, card_features.load_scryfall())).to(device)
    cmc, land = card_info(names)
    codes = ckpt["sets"]
    n_pack = (data["pack"] >= 0).sum(1)
    n_pool = (data["pool"] >= 0).sum(1)

    print("\nDrafting: share of picks by mana value (nonland picks; forced picks left out)")
    print(f"{'':<22}" + "".join(f"{b:>7}" for b in BUCKETS) + f"{'avg MV':>8}   when they disagree: model's MV - player's")
    for code in args.sets:
        idx = np.flatnonzero((data["draft"] % 10 == 0) & (data["set"] == codes.index(code)) & (n_pack > 1))
        choice = np.zeros(len(idx), dtype=np.int64)
        pos = 0
        for pack, pool, t, target, b in pm.batches(data, idx, 8192, device, False):
            choice[pos : pos + len(b)] = model(X, pack, pool, t).argmax(1).cpu().numpy()
            pos += len(b)
        model_card = data["pack"][idx][np.arange(len(idx)), choice]
        human_card = data["pick"][idx]
        size = np.bincount((n_pack + n_pool)[idx][n_pool[idx] <= 3]).argmax()
        pack_no = np.minimum(n_pool[idx] // size, 2)
        ok = ~land[model_card] & ~land[human_card]
        for who, cards in (("strong players", human_card), ("pick model", model_card)):
            c = cmc[cards[ok]]
            share = np.bincount(bucket(c), minlength=6) / len(c)
            extra = ""
            if who == "pick model":
                dis = ok & (model_card != human_card)
                diff = cmc[model_card[dis]] - cmc[human_card[dis]]
                by_pack = "  ".join(
                    f"p{p + 1} {np.nanmean(diff[pack_no[dis] == p]):+.2f}" for p in range(3)
                )
                extra = f"   {np.nanmean(diff):+.2f} overall ({by_pack})"
            print(f"{code + ' ' + who:<22}" + "".join(f"{x:>7.1%}" for x in share) + f"{np.nanmean(c):>8.2f}{extra}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pick", required=True)
    ap.add_argument("--deck", required=True)
    ap.add_argument("--sets", nargs="+", default=["BLB", "DSK", "FDN"])
    ap.add_argument("--baseline", type=int, default=0)
    args = ap.parse_args()
    device = "mps" if torch.backends.mps.is_available() else "cpu"
    deck_curves(args, device)
    pick_curves(args, device)


if __name__ == "__main__":
    main()
