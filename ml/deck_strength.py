"""Deck strength from real results: predict a deck's win rate from its cards.

Trained on 17Lands deck builds and their real games (prep_deck_outcomes.py)
from every set except the held-out ones, seeing cards only through their
features (cards.py), so it can score decks of cards it has never seen. The
pilot's skill, play/draw and mulligans are inputs during training only; at
prediction time they are fixed to an average pilot, so the score is the deck's.

The held-out test answers: does this predict real deck results better than
Forge's simulation does? On BLB/DSK/FDN it uses the calibration decks Forge
played (data/calibration/<SET>/default.jsonl) and the same measures as
calibration_report.py: deck by deck, card by card, and by color pair. Also:

  - the noise ceiling: the best correlation any deck-only predictor could
    reach, given how few games each real deck has;
  - an in-set reference: each deck scored by its cards' real win rates in the
    same set (other decks). It knows the answers for these exact cards, so it is
    a yardstick, not a competitor.

    uv run python deck_strength.py --holdout BLB DSK FDN Cube_-_Powered [--epochs 6]
"""

import argparse
import json
import math
import time
from collections import defaultdict
from pathlib import Path

import numpy as np
import polars as pl
import torch
import torch.nn as nn

import calibration_report as cal
import cards as card_features

ROOT = Path(__file__).resolve().parent.parent
DECKS = ROOT / "data" / "deck_outcomes"
CAL = ROOT / "data" / "calibration"
MODEL = ROOT / "data" / "models" / "deck_strength.pt"
REPORT = ROOT / "reports" / "deck_strength.md"
BASICS = {"Plains", "Island", "Swamp", "Mountain", "Forest", "Wastes"}


def load_set(code, limit=None, seed=0):
    d = pl.read_parquet(DECKS / f"{code}.parquet")
    if limit and d.height > limit:
        d = d.sample(limit, seed=seed)
    return d


class Tables:
    """Card name -> row in a feature matrix shared by every set."""

    def __init__(self, featurizer, scryfall):
        self.fz, self.by_name = featurizer, scryfall
        self.index, self.rows = {}, []

    def ids(self, names):
        out = []
        for n in names:
            if n not in self.index:
                self.index[n] = len(self.rows)
                c = self.by_name.get(n)
                self.rows.append(self.fz(c) if c else np.zeros(self.fz.dim, np.float32))
            out.append(self.index[n])
        return out

    def matrix(self):
        return torch.from_numpy(np.stack(self.rows))


def tensors(df, tables, set_id, width=48):
    """Padded card ids and counts, covariates and targets for a set's decks."""
    n = df.height
    idx = np.zeros((n, width), np.int64)
    cnt = np.zeros((n, width), np.float32)
    for i, (names, counts) in enumerate(zip(df["cards"].to_list(), df["counts"].to_list())):
        ids = tables.ids(names)[:width]
        idx[i, : len(ids)] = ids
        cnt[i, : len(ids)] = counts[: len(ids)]
    skill = df["skill"].to_numpy().astype(np.float32)
    known = ~np.isnan(skill)
    cov = np.stack([np.where(known, skill, 0.0), known.astype(np.float32),
                    df["play_rate"].fill_null(0.5).to_numpy().astype(np.float32),
                    df["mull_rate"].fill_null(0.0).fill_nan(0.0).to_numpy().astype(np.float32)], 1)
    return dict(idx=torch.from_numpy(idx), cnt=torch.from_numpy(cnt), cov=torch.from_numpy(cov),
                games=torch.from_numpy(df["games"].to_numpy().astype(np.float32)),
                wins=torch.from_numpy(df["wins"].to_numpy().astype(np.float32)),
                set=torch.full((n,), set_id, dtype=torch.long))


class DeckModel(nn.Module):
    """DeepSets: each card through a shared network, summed by count, then a head."""

    def __init__(self, dim, n_sets, hidden=256, emb=128, n_cov=4, dropout=0.2):
        super().__init__()
        self.card = nn.Sequential(nn.Dropout(dropout), nn.Linear(dim, hidden), nn.ReLU(), nn.Linear(hidden, emb), nn.ReLU())
        self.head = nn.Sequential(nn.Linear(emb + n_cov, 128), nn.ReLU(), nn.Linear(128, 1))
        self.set_bias = nn.Embedding(n_sets, 1)
        nn.init.zeros_(self.set_bias.weight)

    def deck(self, table, idx, cnt):
        e = self.card(table)[idx]  # [B, L, emb]
        return (e * cnt.unsqueeze(-1)).sum(1) / 40.0

    def forward(self, table, idx, cnt, cov, set_ids=None):
        z = self.head(torch.cat([self.deck(table, idx, cnt), cov], 1)).squeeze(1)
        bias = self.set_bias(set_ids).squeeze(1) if set_ids is not None else self.set_bias.weight.mean()
        return z + bias


def reference_cov(train):
    """An average pilot: mean known skill, on the play half the time, mean mulligans."""
    cov = train["cov"]
    known = cov[:, 1] > 0
    return torch.tensor([cov[known, 0].mean(), 1.0, 0.5, cov[:, 3].mean()])


def train_model(train, table, n_sets, epochs, batch, lr, wd, device, log):
    model = DeckModel(table.shape[1], n_sets).to(device)
    opt = torch.optim.AdamW(model.parameters(), lr=lr, weight_decay=wd)
    table = table.to(device)
    n = len(train["games"])
    steps = epochs * math.ceil(n / batch)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, max_lr=lr, total_steps=steps)
    for ep in range(epochs):
        model.train()
        perm = torch.randperm(n)
        tot = gsum = 0.0
        t = time.time()
        for s in range(0, n, batch):
            b = perm[s : s + batch]
            x = {k: v[b].to(device) for k, v in train.items()}
            logit = model(table, x["idx"], x["cnt"], x["cov"], x["set"])
            # Binomial log-likelihood of the deck's record.
            loss = -(x["wins"] * nn.functional.logsigmoid(logit)
                     + (x["games"] - x["wins"]) * nn.functional.logsigmoid(-logit)).sum() / x["games"].sum()
            opt.zero_grad()
            loss.backward()
            opt.step()
            sched.step()
            tot += loss.item() * x["games"].sum().item()
            gsum += x["games"].sum().item()
        log(f"  epoch {ep + 1}: loss {tot / gsum:.4f} ({time.time() - t:.0f}s)")
    return model


@torch.no_grad()
def predict(model, table, data, ref, device, batch=8192):
    model.eval()
    table = table.to(device)
    out = []
    for s in range(0, len(data["games"]), batch):
        idx, cnt = data["idx"][s : s + batch].to(device), data["cnt"][s : s + batch].to(device)
        cov = ref.to(device).expand(len(idx), -1)
        out.append(torch.sigmoid(model(table, idx, cnt, cov)).cpu())
    return torch.cat(out).numpy()


def corr(x, y):
    x, y = np.asarray(x, float), np.asarray(y, float)
    return float(np.corrcoef(x, y)[0, 1]) if len(x) > 2 and x.std() > 0 and y.std() > 0 else float("nan")


def ceiling(wins, games):
    """sqrt(reliability) of observed deck win rates: the most any deck-only predictor can reach."""
    wr = wins / games
    p = wins.sum() / games.sum()
    noise = np.mean(p * (1 - p) / games)
    var = wr.var()
    return math.sqrt(max(0.0, 1 - noise / var)) if var > 0 else float("nan")


def card_rates(df, exclude=None):
    """Each nonbasic card's real game win rate over the given decks (minus the excluded)."""
    w, g = defaultdict(float), defaultdict(float)
    for key, names, games, wins in zip(zip(df["draft_id"], df["build"]), df["cards"].to_list(),
                                       df["games"].to_list(), df["wins"].to_list()):
        if exclude and key in exclude:
            continue
        for n in names:
            if n not in BASICS:
                w[n] += wins
                g[n] += games
    return {n: w[n] / g[n] for n in g if g[n] >= 50}


def in_set_score(names, rates, mean):
    vals = [rates[n] for n in names if n not in BASICS and n in rates]
    return float(np.mean(vals)) if vals else mean


def evaluate_calibration(code, df, pred, log):
    """Model vs Forge on the decks Forge played, with calibration_report's measures."""
    decks, truth, runs = cal.load(code, ["default"])
    pods = list(runs["default"].values())
    rec = cal.forge_records(pods)
    key_of = {(d["draft_id"], d["build"]): i for i, d in decks.items()}
    pos = {(a, b): k for k, (a, b) in enumerate(zip(df["draft_id"].to_list(), df["build"].to_list()))}
    ids = [i for i in rec if rec[i][1] > 0 and (decks[i]["draft_id"], decks[i]["build"]) in pos]
    m = np.array([pred[pos[(decks[i]["draft_id"], decks[i]["build"])]] for i in ids])
    f = np.array([rec[i][0] / rec[i][1] for i in ids])
    r = np.array([decks[i]["wins"] / decks[i]["games"] for i in ids])
    games = np.array([decks[i]["games"] for i in ids], float)
    wins = np.array([decks[i]["wins"] for i in ids], float)

    # The in-set yardstick: card win rates from every other deck in this set.
    rates = card_rates(df, exclude=set(key_of))
    ins = np.array([in_set_score(list(decks[i]["cards"]), rates, truth["mean"]) for i in ids])

    res = {"decks": len(ids), "ceiling": ceiling(wins, games),
           "deck": {"forge": corr(f, r), "model": corr(m, r), "in_set": corr(ins, r)}}

    # Card by card, as calibration_report: win rate of the decks running it vs the card's real win rate.
    by_card = defaultdict(list)
    for k, i in enumerate(ids):
        for name in decks[i]["cards"]:
            if name not in BASICS:
                by_card[name].append(k)
    rows = []
    for name, ks in by_card.items():
        t = truth["cards"].get(name)
        if len(ks) < 25 or not t:
            continue
        gw = games[ks]
        rows.append((np.average(f[ks], weights=gw), np.average(m[ks], weights=gw), np.average(ins[ks], weights=gw),
                     t["wins"] / t["games"]))
    rows = np.array(rows)
    res["card"] = {"forge": corr(rows[:, 0], rows[:, 3]), "model": corr(rows[:, 1], rows[:, 3]),
                   "in_set": corr(rows[:, 2], rows[:, 3]), "n": len(rows)}

    # Color pairs: mean over decks of each main-color combination with enough decks.
    groups = defaultdict(list)
    for k, i in enumerate(ids):
        groups[decks[i]["main"] or "?"].append(k)
    rows = []
    for c, ks in groups.items():
        if len(ks) < 40:
            continue
        gw = games[ks]
        rows.append((c, len(ks), np.average(f[ks], weights=gw), np.average(m[ks], weights=gw),
                     np.average(ins[ks], weights=gw), wins[ks].sum() / gw.sum()))
    res["pairs"] = rows
    arr = np.array([r[2:] for r in rows], float)
    res["pair"] = {"forge": corr(arr[:, 0], arr[:, 3]), "model": corr(arr[:, 1], arr[:, 3]),
                   "in_set": corr(arr[:, 2], arr[:, 3]), "n": len(rows)}
    return res


def evaluate_set(df, pred, seed=0):
    """Any held-out set: deck correlation, ceiling, and the in-set yardstick on half the decks."""
    rng = np.random.default_rng(seed)
    half = rng.random(df.height) < 0.5
    keys = list(zip(df["draft_id"].to_list(), df["build"].to_list()))
    test = [k for k, h in enumerate(half) if h]
    rates = card_rates(df, exclude={keys[k] for k in test})
    games = df["games"].to_numpy().astype(float)[test]
    wins = df["wins"].to_numpy().astype(float)[test]
    r = wins / games
    names = df["cards"].to_list()
    mean = wins.sum() / games.sum()
    ins = np.array([in_set_score(names[k], rates, mean) for k in test])
    pairs = defaultdict(list)
    mains = df["main"].to_list()
    for j, k in enumerate(test):
        pairs[mains[k] or "?"].append(j)
    prow = [(np.average(pred[test][js], weights=games[js]), np.average(ins[js], weights=games[js]), wins[js].sum() / games[js].sum())
            for c, js in pairs.items() if len(js) >= 200]
    prow = np.array(prow)
    return {"decks": len(test), "ceiling": ceiling(wins, games),
            "deck": {"model": corr(pred[test], r), "in_set": corr(ins, r)},
            "pair": {"model": corr(prow[:, 0], prow[:, 2]), "in_set": corr(prow[:, 1], prow[:, 2]), "n": len(prow)}}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--holdout", nargs="+", default=["BLB", "DSK", "FDN", "Cube_-_Powered"])
    ap.add_argument("--per-set", type=int, default=60000, help="training decks sampled per set")
    ap.add_argument("--epochs", type=int, default=6)
    ap.add_argument("--batch", type=int, default=2048)
    ap.add_argument("--lr", type=float, default=2e-3)
    ap.add_argument("--wd", type=float, default=1e-4)
    ap.add_argument("--no-skill", action="store_true", help="leave the pilot's skill out of training")
    args = ap.parse_args()

    lines = []

    def log(s):
        print(s, flush=True)
        lines.append(s)

    device = "mps" if torch.backends.mps.is_available() else "cpu"
    torch.manual_seed(0)
    scry = card_features.load_scryfall()
    fz = card_features.Featurizer.fit(json.loads(card_features.SCRYFALL.read_text()))
    tables = Tables(fz, scry)

    codes = sorted(p.stem for p in DECKS.glob("*.parquet"))
    train_codes = [c for c in codes if c not in args.holdout]
    log(f"training on {len(train_codes)} sets: {' '.join(train_codes)}; held out: {' '.join(args.holdout)}")
    parts = [tensors(load_set(c, args.per_set), tables, i) for i, c in enumerate(train_codes)]
    train = {k: torch.cat([p[k] for p in parts]) for k in parts[0]}
    if args.no_skill:
        train["cov"][:, :2] = 0.0
    log(f"{len(train['games'])} training decks, {int(train['games'].sum())} games, {len(tables.rows)} cards, device {device}")

    model = train_model(train, tables.matrix(), len(train_codes), args.epochs, args.batch, args.lr, args.wd, device, log)
    ref = reference_cov(train)
    if args.no_skill:
        ref[:2] = 0.0

    held = {}
    for code in args.holdout:
        df = load_set(code)
        data = tensors(df, tables, 0)
        pred = predict(model, tables.matrix(), data, ref, device)
        held[code] = (df, pred)

    log("\n## Held-out sets: correlation with real results (higher is better)\n")
    log("| set | measure | Forge | model | in-set yardstick | noise ceiling |")
    log("|---|---|---|---|---|---|")
    for code, (df, pred) in held.items():
        if (CAL / code / "default.jsonl").exists():
            r = evaluate_calibration(code, df, pred, log)
            log(f"| {code} | deck by deck ({r['decks']} decks Forge played) | {r['deck']['forge']:.3f} | {r['deck']['model']:.3f} | {r['deck']['in_set']:.3f} | {r['ceiling']:.3f} |")
            log(f"| {code} | card by card ({r['card']['n']} cards) | {r['card']['forge']:.3f} | {r['card']['model']:.3f} | {r['card']['in_set']:.3f} | |")
            log(f"| {code} | color combination ({r['pair']['n']}) | {r['pair']['forge']:.3f} | {r['pair']['model']:.3f} | {r['pair']['in_set']:.3f} | |")
            held[code] = held[code] + (r,)
        r = evaluate_set(df, pred)
        log(f"| {code} | deck by deck (all {r['decks']} decks, half) | | {r['deck']['model']:.3f} | {r['deck']['in_set']:.3f} | {r['ceiling']:.3f} |")
        log(f"| {code} | color combination ({r['pair']['n']}) | | {r['pair']['model']:.3f} | {r['pair']['in_set']:.3f} | |")

    for code, item in held.items():
        if len(item) < 3:
            continue
        log(f"\n### {code}: win rate by main colors, relative to the set's mean (points)\n")
        log("| colors | decks | real | Forge | model |")
        log("|---|---|---|---|---|")
        rows = item[2]["pairs"]
        real_m = np.average([x[5] for x in rows], weights=[x[1] for x in rows])
        f_m = np.average([x[2] for x in rows], weights=[x[1] for x in rows])
        m_m = np.average([x[3] for x in rows], weights=[x[1] for x in rows])
        for c, n, f, m, ins, real in sorted(rows, key=lambda x: -x[5]):
            log(f"| {c} | {n} | {100 * (real - real_m):+.1f} | {100 * (f - f_m):+.1f} | {100 * (m - m_m):+.1f} |")

    MODEL.parent.mkdir(parents=True, exist_ok=True)
    torch.save({"state": model.state_dict(), "featurizer": fz.to_json(), "n_sets": len(train_codes),
                "reference": ref.tolist(), "holdout": args.holdout, "names": list(tables.index)}, MODEL)
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text("# Deck strength model: held-out test\n\n" + "\n".join(lines) + "\n")
    print(f"\nwrote {REPORT}")


if __name__ == "__main__":
    main()
