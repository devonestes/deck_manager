"""Score the simulator's heuristic deckbuilder (lib/deck_manager/sim/
deckbuilder.ex) on held-out 17Lands pools, the same way deck_model.py
scores the learned model.

    uv run python deck_baseline.py BLB DSK FDN [--n 1000]
"""

import argparse
import json
import subprocess
import tempfile
from pathlib import Path

import numpy as np

import cards as card_features
from deck_model import load_decks, score, show
from pick_model import MODELS, ROOT

BASICS = {"Plains": 0, "Island": 1, "Swamp": 2, "Mountain": 3, "Forest": 4}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("sets", nargs="+")
    ap.add_argument("--n", type=int, default=1000, help="held-out decks per set")
    args = ap.parse_args()

    names, data = load_decks(args.sets)
    import torch
    featurizer = card_features.Featurizer.from_json(torch.load(MODELS / "pick_model.pt", weights_only=False)["featurizer"])
    feats = featurizer.matrix(names, card_features.load_scryfall())
    colors = feats[:, card_features.COLOR_COLS] > 0
    index = {n: i for i, n in enumerate(names)}

    rng = np.random.default_rng(0)
    pools = []
    for s in range(len(args.sets)):
        idx = np.flatnonzero((data["draft"] % 10 == 0) & (data["set"] == s))
        for i in rng.choice(idx, min(args.n, len(idx)), replace=False):
            pool = data["pool"][i]
            pools.append({"id": int(i), "pool": [names[c] for c in pool[pool >= 0]]})

    with tempfile.TemporaryDirectory() as tmp:
        src, dst = Path(tmp) / "pools.json", Path(tmp) / "decks.json"
        src.write_text(json.dumps(pools))
        subprocess.run(["nice", "-n", "5", "mix", "run", "ml/baseline_decks.exs", str(src), str(dst)], cwd=ROOT, check=True)
        built = json.loads(dst.read_text())

    rows = {s: [] for s in args.sets}
    for d in built:
        i = d["id"]
        pool, keep = data["pool"][i], data["in_deck"][i]
        human = pool[(keep > 0) & (pool >= 0)]
        chosen = np.array([index.get(n, index.get(n.split(" // ")[0], -1)) for n in d["nonbasics"]])
        basics = np.zeros(5)
        for b, n in d["basics"].items():
            basics[BASICS[b]] = n
        rows[args.sets[data["set"][i]]].append(score(human, data["basics"][i], chosen[chosen >= 0], basics, colors))
    show(rows, "Heuristic deckbuilder vs strong players' decks")


if __name__ == "__main__":
    main()
