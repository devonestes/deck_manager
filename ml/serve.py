"""Pick and deck models as a JSON-lines service for the Elixir simulator.

    uv run python serve.py [--pick data/models/pick_model.pt] [--deck data/models/deck_model.pt]

One request per line on stdin, one reply per line on stdout:

    {"op": "pick", "seats": [{"pack": [name, ...], "pool": [name, ...], "pick_no": 12}, ...]}
      -> {"picks": [index into each pack, ...]}
    {"op": "build", "pools": [[name, ...], ...]}
      -> {"decks": [{"cards": [name, ...], "basics": {"Plains": 7, ...}}, ...]}

Cards are named as Scryfall names them; anything not in Scryfall is scored
from an all-zero feature row. Runs on the CPU with one thread: requests are
tiny next to the Forge games they feed.
"""

import argparse
import json
import sys

import numpy as np
import torch

import cards as card_features
from deck_model import DeckModel
from pick_model import MODELS, load_model

BASICS = ["Plains", "Island", "Swamp", "Mountain", "Forest"]
BASIC_NAMES = set(BASICS) | {"Wastes"}


class Features:
    """Feature rows by card name, computed once per name."""

    def __init__(self, featurizer):
        self.featurizer = featurizer
        self.scryfall = card_features.load_scryfall()
        self.cache = {}

    def table(self, names):
        """(X [C, F] tensor, {name: row}) for the given names."""
        unique = list(dict.fromkeys(names))
        for n in unique:
            if n not in self.cache:
                self.cache[n] = self.featurizer.matrix([n], self.scryfall)[0]
        return torch.from_numpy(np.stack([self.cache[n] for n in unique])), {n: i for i, n in enumerate(unique)}


def pad(rows, width):
    return torch.tensor([r + [-1] * (width - len(r)) for r in rows], dtype=torch.long)


@torch.no_grad()
def pick(model, features, seats):
    names = [n for s in seats for n in s["pack"] + s["pool"]]
    X, index = features.table(names)
    packs = [[index[n] for n in s["pack"]] for s in seats]
    pools = [[index[n] for n in s["pool"]] for s in seats]
    t = torch.tensor([s["pick_no"] / 45.0 for s in seats], dtype=torch.float32)
    logits = model(X, pad(packs, max(map(len, packs))), pad(pools, max(max(map(len, pools)), 1)), t)
    return logits.argmax(1).tolist()


@torch.no_grad()
def build(model, features, pools):
    pools = [[n for n in p if n not in BASIC_NAMES] for p in pools]
    X, index = features.table([n for p in pools for n in p])
    idx = pad([[index[n] for n in p] for p in pools], max(map(len, pools)))
    logits, basics = model(X, idx)
    decks = []
    for p, row, b in zip(pools, logits, basics):
        b = b.numpy()
        total = int(round(b.sum()))
        k = max(0, min(len(p), 40 - total))
        order = row.argsort(descending=True)[:k].tolist()
        cards = [p[i] for i in order]
        decks.append({"cards": cards, "basics": allocate(b, 40 - len(cards))})
    return decks


def allocate(b, n):
    """Round the model's basic counts to exactly n lands (largest remainders)."""
    if n <= 0:
        return {}
    share = np.maximum(b, 0)
    share = share / share.sum() * n if share.sum() > 0 else np.full(5, n / 5)
    counts = np.floor(share).astype(int)
    for i in np.argsort(-(share - counts))[: n - counts.sum()]:
        counts[i] += 1
    return {BASICS[i]: int(c) for i, c in enumerate(counts) if c > 0}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pick", default=str(MODELS / "pick_model.pt"))
    ap.add_argument("--deck", default=str(MODELS / "deck_model.pt"))
    args = ap.parse_args()
    torch.set_num_threads(1)

    pick_model, featurizer, _ = load_model(args.pick, "cpu")
    ckpt = torch.load(args.deck, weights_only=False, map_location="cpu")
    deck_model = DeckModel(ckpt["n_features"])
    deck_model.load_state_dict(ckpt["state"])
    deck_model.eval()
    pick_features = Features(featurizer)
    deck_features = Features(card_features.Featurizer.from_json(ckpt["featurizer"]))

    print(json.dumps({"ready": True}), flush=True)
    for line in sys.stdin:
        try:
            req = json.loads(line)
            if req["op"] == "pick":
                reply = {"picks": pick(pick_model, pick_features, req["seats"])}
            elif req["op"] == "build":
                reply = {"decks": build(deck_model, deck_features, req["pools"])}
            else:
                reply = {"error": f"unknown op {req['op']}"}
        except Exception as e:  # report, keep serving
            reply = {"error": f"{type(e).__name__}: {e}"}
        print(json.dumps(reply), flush=True)


if __name__ == "__main__":
    main()
