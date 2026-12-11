"""Pick model: given a pack and the pool so far, which card would a strong
player take?

    uv run python pick_model.py                       # train on every prepped set
    uv run python pick_model.py --holdout BLB DSK   # transfer test: never sees those sets

Cards enter only through their features (cards.py), so the model can score
cards it never saw in training, which is what a cube needs. Each pack card
is embedded, the pool is summarised as the mean of its cards' embeddings, and
an MLP scores every pack card against that summary; softmax over the pack,
cross-entropy against the card actually taken.

Evaluated on held-out drafts (every 10th draft by id hash) as top-1 agreement
with the strong player's pick, overall and by stage of the draft.
"""

import argparse
import glob
import json
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

import cards as card_features

ROOT = Path(__file__).resolve().parent.parent
PROCESSED = ROOT / "data" / "17lands" / "processed"
MODELS = ROOT / "data" / "models"
PAD = 65535


def color_table(features):
    """Per card: colors, colored pips and mana produced, 15 numbers."""
    f = features
    return torch.cat(
        [f[:, card_features.COLOR_COLS], f[:, card_features.PIP_COLS] * 3, f[:, card_features.PRODUCES_COLS]], 1
    )


class PickModel(nn.Module):
    """arch "mean": the pool is one averaged embedding.
    arch "attn": also (1) each pack card attends over the individual pool
    cards (plus a learned "nothing yet" slot), so it can ask "how many cards
    like me / that work with me do I have?", and (2) explicit color fit: the
    pool's share of each color, pip and mana source against the card's own."""

    def __init__(self, n_features, dim=128, hidden=256, feature_dropout=0.0, arch="mean", heads=4):
        super().__init__()
        self.arch = arch
        # Feature dropout hides random parts of each card's description while
        # training, so the model can't key on one rare phrase that identifies
        # a single card: it has to learn what kinds of cards get picked.
        self.card = nn.Sequential(
            nn.Dropout(feature_dropout), nn.Linear(n_features, hidden), nn.GELU(), nn.Dropout(0.1), nn.Linear(hidden, dim)
        )
        self.pool = nn.Sequential(nn.Linear(dim + 1, hidden), nn.GELU(), nn.Linear(hidden, dim))
        extra = 0
        if arch == "attn":
            self.null = nn.Parameter(torch.zeros(1, 1, dim))
            self.attn = nn.MultiheadAttention(dim, heads, batch_first=True)
            extra = 2 * dim + 3 * 15
        self.score = nn.Sequential(
            nn.Linear(3 * dim + 1 + extra, hidden), nn.GELU(), nn.Linear(hidden, hidden), nn.GELU(), nn.Linear(hidden, 1)
        )

    def forward(self, features, pack, pool, pick_no):
        """features [C, F]; pack [B, P], pool [B, Q] indices into C (-1 = empty);
        pick_no [B] in 0..1. Returns logits [B, P], -inf on empty slots."""
        emb = self.card(features)
        zero = torch.zeros(1, emb.shape[1], device=emb.device)
        table = torch.cat([emb, zero])  # index -1 -> the zero row
        e_pack = table[pack]
        pool_mask = (pool >= 0).float().unsqueeze(-1)
        n = pool_mask.sum(1)
        e_pool = table[pool]
        mean = (e_pool * pool_mask).sum(1) / n.clamp(min=1)
        p = self.pool(torch.cat([mean, n / 45.0], -1))
        p = p.unsqueeze(1).expand_as(e_pack)
        t = pick_no.view(-1, 1, 1).expand(-1, e_pack.shape[1], 1)
        parts = [e_pack, p, e_pack * p, t]

        if self.arch == "attn":
            B = pack.shape[0]
            keys = torch.cat([self.null.expand(B, 1, -1), e_pool], 1)
            pad = torch.cat([torch.zeros(B, 1, dtype=torch.bool, device=pool.device), pool < 0], 1)
            a, _ = self.attn(e_pack, keys, keys, key_padding_mask=pad, need_weights=False)
            colors = torch.cat([color_table(features), torch.zeros(1, 15, device=emb.device)])
            share = (colors[pool] * pool_mask).sum(1) / n.clamp(min=1)  # [B, 15]
            share = share.unsqueeze(1).expand(-1, e_pack.shape[1], -1)
            mine = colors[pack]
            parts += [a, e_pack * a, mine, share, mine * share]

        logits = self.score(torch.cat(parts, -1)).squeeze(-1)
        return logits.masked_fill(pack < 0, float("-inf"))


def load_model(path, device="cpu"):
    """A saved PickModel and its Featurizer."""
    ckpt = torch.load(path, weights_only=False, map_location=device)
    config = ckpt.get("config", {})
    model = PickModel(ckpt["n_features"], arch=config.get("arch", "mean")).to(device)
    model.load_state_dict(ckpt["state"])
    model.eval()
    return model, card_features.Featurizer.from_json(ckpt["featurizer"]), ckpt


def load_sets(codes, max_per_set=None, seed=0):
    """Concatenate prepped sets onto one card table, at most `max_per_set`
    picks each (whole drafts, sampled). Card indices are int16 (-1 = empty)
    to keep tens of millions of picks in a few GB. Returns (names, data)."""
    rng = np.random.default_rng(seed)
    names, index, parts = [], {}, []
    for code in codes:
        d = np.load(PROCESSED / f"picks.{code}.npz")
        rows = np.arange(len(d["pick"]))
        if max_per_set and len(rows) > max_per_set:
            drafts = np.unique(d["draft"])
            keep = rng.choice(drafts, int(len(drafts) * max_per_set / len(rows)), replace=False)
            rows = np.flatnonzero(np.isin(d["draft"], keep))
        local = list(d["names"])
        for n in local:
            if n not in index:
                index[n] = len(names)
                names.append(n)
        remap = np.array([index[n] for n in local] + [-1], dtype=np.int16)

        def g(a):
            a = a[rows].astype(np.int32)
            return remap[np.where(a == PAD, len(local), a)]

        parts.append(
            {
                "set": np.full(len(rows), len(parts), dtype=np.int8),
                "pack": g(d["pack"]),
                "pool": g(d["pool"]),
                "pick": g(d["pick"]),
                "pick_no": d["pick_no"][rows].astype(np.float32),
                "draft": d["draft"][rows],
            }
        )
    data = {k: np.concatenate([p[k] for p in parts]) for k in parts[0]}
    return names, data


def batches(data, idx, size, device, shuffle):
    if shuffle:
        idx = np.random.permutation(idx)
    for s in range(0, len(idx), size):
        b = idx[s : s + size]
        pack = data["pack"][b]
        target = (pack == data["pick"][b, None]).argmax(1)
        yield (
            torch.from_numpy(pack.astype(np.int64)).to(device),
            torch.from_numpy(data["pool"][b].astype(np.int64)).to(device),
            torch.from_numpy(data["pick_no"][b] / 45.0).to(device),
            torch.from_numpy(target).to(device),
            b,
        )


@torch.no_grad()
def evaluate(model, X, data, idx, device, codes):
    model.eval()
    correct = np.zeros(len(idx), dtype=bool)
    chance = np.zeros(len(idx))
    pos = 0
    for pack, pool, t, target, b in batches(data, idx, 8192, device, False):
        logits = model(X, pack, pool, t)
        correct[pos : pos + len(b)] = (logits.argmax(1) == target).cpu().numpy()
        chance[pos : pos + len(b)] = 1.0 / (pack >= 0).sum(1).cpu().numpy()
        pos += len(b)
    model.train()
    sets = data["set"][idx]
    stage = data["pick_no"][idx]
    rows = []
    for i, code in enumerate(codes):
        m = sets == i
        if not m.any():
            continue
        row = {"set": code, "picks": int(m.sum()), "top1": correct[m].mean(), "chance": chance[m].mean()}
        for name, lo, hi in [("p1-5", 0, 5), ("p6-15", 5, 15), ("p16+", 15, 99)]:
            s = m & (stage >= lo) & (stage < hi)
            row[name] = correct[s].mean() if s.any() else float("nan")
        rows.append(row)
    return rows


def show(rows, label):
    print(f"\n{label}")
    print(f"{'set':<16}{'picks':>10}{'top-1':>8}{'chance':>8}{'p1-5':>8}{'p6-15':>8}{'p16+':>8}")
    for r in rows:
        print(
            f"{r['set']:<16}{r['picks']:>10,}{r['top1']:>8.1%}{r['chance']:>8.1%}"
            f"{r['p1-5']:>8.1%}{r['p6-15']:>8.1%}{r['p16+']:>8.1%}"
        )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sets", nargs="*", help="default: every prepped set")
    ap.add_argument("--holdout", nargs="*", default=[], help="train without these sets; evaluate transfer to them")
    ap.add_argument("--max-per-set", type=int, default=500_000, help="cap picks per set (0 = all)")
    ap.add_argument("--epochs", type=float, default=2)
    ap.add_argument("--batch", type=int, default=2048)
    ap.add_argument("--lr", type=float, default=1e-3)
    ap.add_argument("--weight-decay", type=float, default=1e-4)
    ap.add_argument("--feature-dropout", type=float, default=0.0)
    ap.add_argument("--grams", type=int, default=4000, help="rules-text n-gram vocabulary size")
    ap.add_argument("--rarity", action="store_true", help="train with rarity (score cubes as all-common)")
    ap.add_argument("--arch", choices=["mean", "attn"], default="attn")
    ap.add_argument("--out", default=None, help="checkpoint path (default data/models/pick_model[.holdout-X].pt)")
    args = ap.parse_args()

    torch.manual_seed(0)
    np.random.seed(0)
    device = "mps" if torch.backends.mps.is_available() else "cpu"
    codes = args.sets or sorted(Path(p).name.split(".")[1] for p in glob.glob(str(PROCESSED / "picks.*.npz")))
    names, data = load_sets(codes, args.max_per_set or None)

    scryfall = card_features.load_scryfall()
    featurizer = card_features.Featurizer.fit(json.loads(card_features.SCRYFALL.read_text()), n_grams=args.grams, rarity=args.rarity)
    X = torch.from_numpy(featurizer.matrix(names, scryfall)).to(device)
    unknown = [n for n in names if n not in scryfall]
    print(f"{len(codes)} sets, {len(names)} cards ({len(unknown)} without Scryfall data), "
          f"{len(data['pick']):,} picks, {X.shape[1]} features, device {device}")

    test = data["draft"] % 10 == 0
    held = np.isin(data["set"], [codes.index(h) for h in args.holdout])
    train_idx = np.flatnonzero(~test & ~held)
    test_idx = np.flatnonzero(test)
    if args.holdout:
        seen = np.zeros(len(names), dtype=bool)
        for a in ("pack", "pool"):
            cols = data[a][train_idx]
            seen[np.unique(cols[cols >= 0])] = True
        for h in args.holdout:
            m = data["set"] == codes.index(h)
            cards = np.unique(data["pack"][m][data["pack"][m] >= 0])
            print(f"{h}: {seen[cards].mean():.0%} of its {len(cards)} cards also appear in training sets (reprints)")

    model = PickModel(X.shape[1], feature_dropout=args.feature_dropout, arch=args.arch).to(device)
    opt = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=args.weight_decay)
    steps = int(args.epochs * len(train_idx) / args.batch)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, max_lr=args.lr, total_steps=steps)
    print(f"training on {len(train_idx):,} picks for {steps} steps")

    step, started, running = 0, time.time(), []
    while step < steps:
        for pack, pool, t, target, _ in batches(data, train_idx, args.batch, device, True):
            loss = F.cross_entropy(model(X, pack, pool, t), target)
            opt.zero_grad()
            loss.backward()
            opt.step()
            sched.step()
            running.append(loss.item())
            step += 1
            if step % 500 == 0 or step == steps:
                print(f"step {step}/{steps} loss {np.mean(running[-500:]):.3f} ({time.time() - started:.0f}s)", flush=True)
            if step == steps:
                break

    show(evaluate(model, X, data, test_idx, device, codes), "Held-out drafts (agreement with strong players' picks)")

    MODELS.mkdir(parents=True, exist_ok=True)
    out = Path(args.out) if args.out else MODELS / (f"pick_model.holdout-{'-'.join(args.holdout)}.pt" if args.holdout else "pick_model.pt")
    torch.save({"state": model.state_dict(), "n_features": X.shape[1], "featurizer": featurizer.to_json(),
                "config": {"arch": args.arch, "feature_dropout": args.feature_dropout, "grams": args.grams, "rarity": args.rarity, "weight_decay": args.weight_decay},
                "sets": codes, "holdout": args.holdout}, out)
    print(f"saved {out}")


if __name__ == "__main__":
    main()
