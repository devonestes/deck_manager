"""Keep or mulligan: a small model of what strong 17Lands players do with a 7-card hand.

    uv run python play/mulligan.py train BLB [--epochs 8]     # -> data/models/mulligan.pt
    uv run python play/mulligan.py eval BLB                    # held-out accuracy, vs Forge's choices

Features describe the hand against its deck: lands, spells, which spells the hand's lands can cast (colours, and
by mana value), colours the spells need that the lands don't make and how much of the library could fix that,
the expected lands in the next draws, on the play or the draw, and mulligans already taken.
Games are split into train and held-out by draft id, so a player's games never straddle the split.
"""

import argparse
import hashlib
import re
import sys
from collections import Counter
from pathlib import Path

import numpy as np
import torch
from torch import nn

sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import ROOT, Cards, games, pct  # noqa: E402

import cards as card_features  # noqa: E402

MODEL = ROOT / "data" / "models" / "mulligan.pt"
COLORS = "WUBRG"


class Featurizer:
    def __init__(self, cards=None):
        self.cards = cards or Cards()
        self.memo = {}

    def card(self, name):
        """(is_land, mana value, colours it needs (set), colours it makes (set))."""
        if name not in self.memo:
            c = self.cards.get(name)
            if c is None:
                self.memo[name] = (False, 3, set(), set())
            else:
                land = self.cards.is_land(name)
                cost = c.get("mana_cost") or (c.get("card_faces") or [{}])[0].get("mana_cost", "")
                needs = set()
                for sym in re.findall(r"\{([^}]+)\}", cost):
                    cols = [p for p in sym.split("/") if p in COLORS]
                    if len(cols) == 1:
                        needs.add(cols[0])
                    elif cols:
                        needs.add("/".join(sorted(cols)))  # hybrid: either colour will do
                makes = {COLORS[i] for i, v in enumerate(card_features.produces(c)[:5]) if v}
                self.memo[name] = (land, c.get("cmc") or 0, needs, makes)
        return self.memo[name]

    @staticmethod
    def payable(needs, have):
        return all(any(p in have for p in n.split("/")) for n in needs)

    def features(self, hand, deck, on_play, mulligans):
        info = [self.card(n) for n in hand]
        lands = [i for i in info if i[0]]
        spells = [i for i in info if not i[0]]
        have = set().union(*(i[3] for i in lands)) if lands else set()
        n_lands = len(lands)
        castable = [s for s in spells if self.payable(s[2], have)]
        on_curve = [s for s in castable if s[1] <= max(n_lands, 1)]
        needed = set()
        for s in spells:
            for n in s[2]:
                if not any(p in have for p in n.split("/")):
                    needed |= set(n.split("/"))
        library = Counter(deck)
        library.subtract(Counter(hand))
        lib = list((+library).elements())
        lib_size = max(len(lib), 1)
        lib_lands = sum(self.card(n)[0] for n in lib)
        fixers = sum(1 for n in lib if self.card(n)[0] and self.card(n)[3] & needed)
        mv = Counter(min(int(s[1]), 5) for s in spells)
        f = [1.0 * (n_lands == k) for k in range(8)]
        f += [len(spells) / 7, len(castable) / 7, len(on_curve) / 7, (len(spells) - len(castable)) / 7]
        f += [mv[k] / 7 for k in range(6)]
        f += [sum(1 for s in castable if s[1] <= 2) / 7, sum(1 for s in castable if s[1] <= 3) / 7]
        f += [len(have) / 5, len(needed) / 5, fixers / lib_size * 10, lib_lands / lib_size]
        f += [lib_lands / lib_size * 3 + n_lands]  # lands expected by the 4th card drawn
        f += [1.0 * on_play, 1.0 * (mulligans == 0), 1.0 * (mulligans == 1), 1.0 * (mulligans >= 2)]
        return f


def split(draft_id):
    return int(hashlib.md5(draft_id.encode()).hexdigest(), 16) % 10 == 0  # 10% held out


def dataset(code, fz, held_out):
    X, y, meta = [], [], []
    for g in games(code):
        if split(g["draft_id"]) != held_out:
            continue
        hands = g.get("candidate_hands") or []
        for i, hand in enumerate(hands):
            X.append(fz.features(hand, g["deck"], g["on_play"], i))
            y.append(1.0 * (i == len(hands) - 1))
            meta.append((g["draft_id"], g["match"], g["game"], i))
    return np.array(X, dtype=np.float32), np.array(y, dtype=np.float32), meta


def net(width):
    return nn.Sequential(nn.Linear(width, 64), nn.ReLU(), nn.Linear(64, 32), nn.ReLU(), nn.Linear(32, 1))


def train(code, epochs):
    fz = Featurizer()
    X, y, _ = dataset(code, fz, held_out=False)
    print(f"{len(y):,} hands, {pct(int((1 - y).sum()), len(y))} mulliganed")
    torch.manual_seed(0)
    model = net(X.shape[1])
    opt = torch.optim.Adam(model.parameters(), lr=1e-3)
    Xt, yt = torch.from_numpy(X), torch.from_numpy(y)
    for epoch in range(epochs):
        perm = torch.randperm(len(yt))
        total = 0.0
        for b in range(0, len(yt), 1024):
            idx = perm[b:b + 1024]
            logits = model(Xt[idx]).squeeze(1)
            loss = nn.functional.binary_cross_entropy_with_logits(logits, yt[idx])
            opt.zero_grad()
            loss.backward()
            opt.step()
            total += loss.item() * len(idx)
        print(f"  epoch {epoch + 1}: loss {total / len(yt):.4f}")
    MODEL.parent.mkdir(parents=True, exist_ok=True)
    torch.save({"state": model.state_dict(), "width": X.shape[1], "set": code, "threshold": 0.5}, MODEL)
    print(f"saved {MODEL}")


def load():
    ck = torch.load(MODEL, weights_only=True)
    model = net(ck["width"])
    model.load_state_dict(ck["state"])
    model.eval()
    model.threshold = ck.get("threshold", 0.5)
    return model


@torch.no_grad()
def keep_probability(model, X):
    """P(a strong player keeps this hand). Keep when >= model.threshold."""
    return torch.sigmoid(model(torch.from_numpy(np.asarray(X, dtype=np.float32))).squeeze(1)).numpy()


def evaluate(code):
    fz = Featurizer()
    X, y, meta = dataset(code, fz, held_out=True)
    model = load()
    p = keep_probability(model, X)
    for t in (0.3, 0.4, 0.5, 0.6):
        k = p >= t
        print(f"  cut-off {t}: agree {pct(int((k == (y > 0)).sum()), len(y))}, mulligans {pct(int((~k).sum()), len(y))}"
              f" (people {pct(int((y == 0).sum()), len(y))}), catches {pct(int((~k[y == 0]).sum()), int((y == 0).sum()))}"
              f" of people's mulligans")
    keep = p >= model.threshold
    print(f"held out: {len(y):,} hands, people mulliganed {pct(int((1 - y).sum()), len(y))}")
    print(f"  model agrees with people on {pct(int((keep == (y > 0)).sum()), len(y))} of hands")
    print(f"  of hands people kept, model keeps {pct(int(keep[y > 0].sum()), int((y > 0).sum()))}")
    print(f"  of hands people mulliganed, model mulligans {pct(int((~keep[y == 0]).sum()), int((y == 0).sum()))}")
    # Same hands Forge was asked about in the benchmark, where they overlap.
    import json
    forge = {}
    bench = ROOT / "data" / "play" / f"mulligan.{code}.jsonl"
    if bench.exists():
        for line in open(bench):
            r = json.loads(line)
            if "forge_keep" in r:
                forge[(r["game"], r["mulligans"])] = r["forge_keep"]
    rows = [(k, y[i] > 0, forge.get((f"{m[0]}-{m[1]}-{m[2]}", m[3])))
            for i, (k, m) in enumerate(zip(keep, meta))]
    rows = [r for r in rows if r[2] is not None]
    if rows:
        agree_m = sum(r[0] == r[1] for r in rows)
        agree_f = sum(r[2] == r[1] for r in rows)
        print(f"  on {len(rows):,} held-out hands Forge was also asked about: "
              f"model matches people {pct(agree_m, len(rows))}, Forge {pct(agree_f, len(rows))}")
        mulled = [r for r in rows if not r[1]]
        print(f"  hands people mulliganed: model mulligans {pct(sum(not r[0] for r in mulled), len(mulled))}, "
              f"Forge {pct(sum(not r[2] for r in mulled), len(mulled))}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["train", "eval"])
    ap.add_argument("set")
    ap.add_argument("--epochs", type=int, default=8)
    a = ap.parse_args()
    torch.set_num_threads(2)
    if a.cmd == "train":
        train(a.set, a.epochs)
    else:
        evaluate(a.set)


if __name__ == "__main__":
    main()
