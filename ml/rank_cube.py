"""First-pick ranking of a cube's cards by a trained pick model.

    uv run python rank_cube.py pauper_cube [--model data/models/pick_model.pt]
"""

import argparse
import re
from pathlib import Path

import torch

import cards as card_features
from pick_model import MODELS, ROOT, load_model

ALIASES = {"Endwalker": "Brainstorm", "Wild Rose Rebellion": "Counterspell"}


def cube_names(cube):
    names = []
    for line in (ROOT / "decks" / f"{cube}.txt").read_text().splitlines():
        m = re.match(r"^\s*(\d+)\s+(.+?)(\s+\([A-Za-z0-9]+\).*)?$", line)
        if m:
            names.append(ALIASES.get(m.group(2).strip(), m.group(2).strip()))
    return list(dict.fromkeys(names))


def load(path):
    model, featurizer, _ = load_model(path)
    return model, featurizer


@torch.no_grad()
def first_pick_scores(model, featurizer, names, scryfall):
    X = torch.from_numpy(featurizer.matrix(names, scryfall))
    pack = torch.arange(len(names)).view(1, -1)
    pool = torch.full((1, 1), -1)
    return model(X, pack, pool, torch.zeros(1))[0].tolist()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cube")
    ap.add_argument("--model", default=str(MODELS / "pick_model.pt"))
    ap.add_argument("--top", type=int, default=30)
    args = ap.parse_args()
    scryfall = card_features.load_scryfall()
    names = [n for n in cube_names(args.cube) if n in scryfall]
    model, featurizer = load(args.model)
    featurizer.rarity_override = "common"  # only matters for models trained --rarity
    ranked = sorted(zip(first_pick_scores(model, featurizer, names, scryfall), names), reverse=True)
    print(f"{len(names)} cards; top {args.top}:")
    for i, (s, n) in enumerate(ranked[: args.top], 1):
        print(f"{i:>4}. {n} ({s:.2f})")
    print("bottom 15:")
    for i, (s, n) in enumerate(ranked[-15:], len(ranked) - 14):
        print(f"{i:>4}. {n} ({s:.2f})")


if __name__ == "__main__":
    main()
