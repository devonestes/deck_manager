"""Deck model: given a drafted pool, which cards would a strong player
maindeck, and how many of each basic land?

    uv run python deck_model.py --holdout BLB DSK     # transfer test
    uv run python deck_model.py                       # final model, every set

Every pool card is embedded from its features (cards.py) plus its colors, a
small transformer lets each card look at the rest of the pool (what colors
are deep, what it works with), and two heads read the result: a per-card
"maindeck it?" logit and the five basic land counts.

A deck is decoded by taking the top (40 - basics) cards. Evaluated on held
out drafts: cards that differ from the strong player's deck (given their
deck size, and with the model's own), colors and splash agreement, basics.
"""

import argparse
import glob
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

import cards as card_features
from pick_model import MODELS, PROCESSED, color_table

PAD = 65535
COLORS = "WUBRG"


class DeckModel(nn.Module):
    def __init__(self, n_features, dim=128, hidden=256, layers=2, heads=4):
        super().__init__()
        # Same shape as PickModel.card so it can start from a pick model.
        self.card = nn.Sequential(
            nn.Dropout(0.0), nn.Linear(n_features, hidden), nn.GELU(), nn.Dropout(0.1), nn.Linear(hidden, dim)
        )
        self.color = nn.Linear(15, dim)
        layer = nn.TransformerEncoderLayer(dim, heads, 2 * hidden, dropout=0.1, batch_first=True, norm_first=True)
        self.encoder = nn.TransformerEncoder(layer, layers, enable_nested_tensor=False)
        self.keep = nn.Sequential(nn.Linear(dim, hidden), nn.GELU(), nn.Linear(hidden, 1))
        self.basics = nn.Sequential(nn.Linear(2 * dim, hidden), nn.GELU(), nn.Linear(hidden, 5))

    def forward(self, features, pool):
        """features [C, F]; pool [B, Q] indices into C (-1 = empty).
        Returns (keep logits [B, Q] with -inf on empty slots, basics [B, 5])."""
        emb = self.card(features) + self.color(color_table(features))
        table = torch.cat([emb, torch.zeros(1, emb.shape[1], device=emb.device)])
        empty = pool < 0
        h = self.encoder(table[pool], src_key_padding_mask=empty)
        logits = self.keep(h).squeeze(-1).masked_fill(empty, float("-inf"))
        mask = (~empty).float().unsqueeze(-1)
        mean = (h * mask).sum(1) / mask.sum(1).clamp(min=1)
        weights = torch.softmax(logits, 1).nan_to_num(0).unsqueeze(-1)  # summary of what it plans to play
        basics = F.softplus(self.basics(torch.cat([mean, (h * weights).sum(1)], -1)))
        return logits, basics


def load_decks(codes):
    names, index, parts = [], {}, []
    for code in codes:
        d = np.load(PROCESSED / f"decks.{code}.npz")
        local = list(d["names"])
        for n in local:
            if n not in index:
                index[n] = len(names)
                names.append(n)
        remap = np.array([index[n] for n in local] + [-1], dtype=np.int16)
        pool = d["pool"].astype(np.int32)
        parts.append(
            {
                "set": np.full(len(pool), len(parts), dtype=np.int8),
                "pool": remap[np.where(pool == PAD, len(local), pool)],
                "in_deck": d["in_deck"].astype(np.float32),
                "basics": d["basics"].astype(np.float32),
                "draft": d["draft"],
            }
        )
    return names, {k: np.concatenate([p[k] for p in parts]) for k in parts[0]}


def batches(data, idx, size, device, shuffle):
    if shuffle:
        idx = np.random.permutation(idx)
    for s in range(0, len(idx), size):
        b = idx[s : s + size]
        yield (
            torch.from_numpy(data["pool"][b].astype(np.int64)).to(device),
            torch.from_numpy(data["in_deck"][b]).to(device),
            torch.from_numpy(data["basics"][b]).to(device),
            b,
        )


def deck_colors(cards, colors):
    """Colors of a set of chosen cards: main = 5+ cards of that color, splash = 1-4."""
    counts = colors[cards].sum(0)
    main = "".join(c for c, n in zip(COLORS, counts) if n >= 5)
    splash = "".join(c for c, n in zip(COLORS, counts) if 0 < n < 5)
    return main, splash


def score(human, human_basics, chosen, chosen_basics, colors, same_k=None):
    """One deck's comparison with the strong player's. `chosen` is the
    builder's own maindeck (non-basics); `same_k`, if given, its top picks cut
    to the player's deck size (only a ranking model has this)."""
    k = len(human)
    hm, hs = deck_colors(human, colors)
    mm, ms = deck_colors(chosen, colors)
    return (
        k - multiset_overlap(same_k, human) if same_k is not None else np.nan,
        k - multiset_overlap(chosen, human),
        hm == mm,
        (hs == "") == (ms == ""),
        hm == mm and hs == ms,
        np.abs(np.round(chosen_basics) - human_basics).sum(),
        abs(round(float(np.sum(chosen_basics))) - human_basics.sum()),
    )


@torch.no_grad()
def evaluate(model, X, data, idx, device, codes, colors):
    model.eval()
    rows = {c: [] for c in codes}
    for pool, keep, basics, b in batches(data, idx, 1024, device, False):
        logits, b_pred = model(X, pool)
        order = logits.argsort(1, descending=True).cpu().numpy()
        b_pred = b_pred.cpu().numpy()
        pool_np, keep_np, basics_np = pool.cpu().numpy(), keep.cpu().numpy(), basics.cpu().numpy()
        for i in range(len(b)):
            human = pool_np[i][keep_np[i] > 0]
            k_model = int(np.clip(40 - round(b_pred[i].sum()), 15, 40))
            rows[codes[data["set"][b[i]]]].append(
                score(human, basics_np[i], pool_np[i][order[i][:k_model]], b_pred[i], colors,
                      same_k=pool_np[i][order[i][: len(human)]])
            )
    model.train()
    return rows


def multiset_overlap(a, b):
    ca, cb = np.bincount(a), np.bincount(b)
    n = min(len(ca), len(cb))
    return int(np.minimum(ca[:n], cb[:n]).sum())


def show(rows, label):
    print(f"\n{label}")
    print(f"{'set':<16}{'decks':>8}{'off@k':>7}{'off':>6}{'exact':>7}{'<=2 off':>9}{'colors':>8}{'main':>7}{'splash?':>9}{'basics':>8}{'lands':>7}")
    for code, r in rows.items():
        if not r:
            continue
        a = np.array(r, dtype=float)
        print(
            f"{code:<16}{len(a):>8,}{np.nanmean(a[:, 0]) if not np.isnan(a[:, 0]).all() else float('nan'):>7.2f}"
            f"{a[:, 1].mean():>6.2f}{(a[:, 1] == 0).mean():>7.1%}{(a[:, 1] <= 2).mean():>9.1%}"
            f"{a[:, 4].mean():>8.1%}{a[:, 2].mean():>7.1%}{a[:, 3].mean():>9.1%}{a[:, 5].mean():>8.2f}{a[:, 6].mean():>7.2f}"
        )
    print("off@k: the player's maindeck cards missing when choosing exactly as many cards as they did;")
    print("off: missing from the builder's own deck. exact / <=2 off: share of decks. colors: same main+splash")
    print("colors; main: same main colors; splash?: both splash or neither. basics: total miscount across")
    print("the five basics; lands: error in the number of basics.")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sets", nargs="*")
    ap.add_argument("--holdout", nargs="*", default=[])
    ap.add_argument("--epochs", type=float, default=4)
    ap.add_argument("--batch", type=int, default=256)
    ap.add_argument("--lr", type=float, default=5e-4)
    ap.add_argument("--init-cards", default=str(MODELS / "pick_model.pt"),
                    help="start the card encoder (and feature vocabulary) from this pick model ('' = fresh)")
    ap.add_argument("--out")
    args = ap.parse_args()

    torch.manual_seed(0)
    np.random.seed(0)
    device = "mps" if torch.backends.mps.is_available() else "cpu"
    codes = args.sets or sorted(Path(p).name.split(".")[1] for p in glob.glob(str(PROCESSED / "decks.*.npz")))
    names, data = load_decks(codes)

    if args.init_cards:
        ckpt = torch.load(args.init_cards, weights_only=False)
        featurizer = card_features.Featurizer.from_json(ckpt["featurizer"])
    else:
        import json
        featurizer = card_features.Featurizer.fit(json.loads(card_features.SCRYFALL.read_text()))
    feats = featurizer.matrix(names, card_features.load_scryfall())
    X = torch.from_numpy(feats).to(device)
    colors = feats[:, card_features.COLOR_COLS] > 0

    model = DeckModel(X.shape[1]).to(device)
    if args.init_cards:
        card_state = {k[len("card."):]: v for k, v in ckpt["state"].items() if k.startswith("card.")}
        model.card.load_state_dict(card_state)
        if args.holdout and set(args.holdout) & set(ckpt.get("sets", [])) - set(ckpt.get("holdout") or []):
            print(f"note: {args.init_cards} was trained on {args.holdout} drafts (pick data), so the holdout isn't fully unseen")

    test = data["draft"] % 10 == 0
    held = np.isin(data["set"], [codes.index(h) for h in args.holdout])
    train_idx, test_idx = np.flatnonzero(~test & ~held), np.flatnonzero(test)
    steps = int(args.epochs * len(train_idx) / args.batch)
    print(f"{len(codes)} sets, {len(names)} cards, {len(data['pool']):,} decks; training on {len(train_idx):,} for {steps} steps, device {device}")

    opt = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, max_lr=args.lr, total_steps=steps)
    step, started, running = 0, time.time(), []
    while step < steps:
        for pool, keep, basics, _ in batches(data, train_idx, args.batch, device, True):
            logits, b_pred = model(X, pool)
            valid = pool >= 0
            loss = F.binary_cross_entropy_with_logits(logits[valid], keep[valid]) + 0.05 * F.mse_loss(b_pred, basics)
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

    show(evaluate(model, X, data, test_idx, device, codes, colors), "Held-out drafts vs strong players' decks")
    MODELS.mkdir(parents=True, exist_ok=True)
    out = Path(args.out) if args.out else MODELS / (f"deck_model.holdout-{'-'.join(args.holdout)}.pt" if args.holdout else "deck_model.pt")
    torch.save({"state": model.state_dict(), "n_features": X.shape[1], "featurizer": featurizer.to_json(),
                "sets": codes, "holdout": args.holdout}, out)
    print(f"saved {out}")


if __name__ == "__main__":
    main()
