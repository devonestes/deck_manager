"""Correcting Forge's card win rates toward human ones.

Forge's AI misplays some kinds of cards, so a card's win rate in Forge sims is
off from what humans get with it. For sets with 17Lands data we know both:
`mix mtg.calibrate` plays real 17Lands decks in Forge, and 17Lands has the same
cards' real win rates. This script learns, across sets, a correction from what
a card *is* (its rules text, and what Forge's script and AI hints say about it)
and tests it on whole sets left out of training, which is the question for a
cube or a future set: does a correction learned elsewhere carry over?

    uv run python forge_bias.py                     # every set with default.jsonl
    uv run python forge_bias.py --sets BLB DSK FDN --experiment default

Per card and set:
    forge  = Forge win rate of decks with the card, minus 50%
    real   = 17Lands win rate of decks with the card, minus the set mean
             (game-played win rate over every 17Lands game in the set)

Models, each scored by the correlation with `real` inside a held-out set:
    forge only        Forge's number as is
    forge + script    plus Forge script features and card kinds (a few dozen)
    forge + all       plus rules-text features (thousands; ridge)
    text only         all features without Forge's number: how much is Forge
                      adding beyond reading the card?

Also: split-half reliability of Forge's card numbers (how much of the gap is
just sampling noise in the sims), and which features carry the biggest bias.
Writes reports/forge_bias.md and data/models/forge_bias.json.
"""

import argparse
import json
import math
import time
from collections import defaultdict
from pathlib import Path

import numpy as np

import cards as card_features
import forge_scripts
from calibration_report import BASICS, KINDS, forge_records

ROOT = Path(__file__).resolve().parent.parent
CAL = ROOT / "data" / "calibration"
REPORT = ROOT / "reports" / "forge_bias.md"
MODEL = ROOT / "data" / "models" / "forge_bias.json"
LAMBDAS = [1, 3, 10, 30, 100, 300, 1000]


# ---------------------------------------------------------------- data


def card_rows(code, experiment, min_decks):
    base = CAL / code
    path = base / f"{experiment}.jsonl"
    if not path.exists():
        return [], None
    decks = {d["id"]: d for d in map(json.loads, open(base / "decks.jsonl"))}
    truth = json.loads((base / "truth.json").read_text())
    pods = [r for r in map(json.loads, open(path)) if not r.get("error") and r.get("games")]
    if not pods:
        return [], None

    def rates(pod_subset):
        rec = forge_records(pod_subset)
        by_card = defaultdict(lambda: [0.0, 0, 0])
        for i, (w, g) in rec.items():
            if g == 0:
                continue
            for name in decks[i]["cards"]:
                if name not in BASICS:
                    c = by_card[name]
                    c[0] += w
                    c[1] += g
                    c[2] += 1
        return by_card

    full = rates(pods)
    halves = [rates(pods[0::2]), rates(pods[1::2])]
    rows = []
    for name, (w, g, n) in full.items():
        t = truth["cards"].get(name)
        if n < min_decks or not t or t["games"] < 200:
            continue
        h = [hh.get(name) for hh in halves]
        rows.append({
            "set": code, "name": name, "decks": n, "forge_games": g,
            "forge": w / g - 0.5,
            "real": t["wins"] / t["games"] - truth["mean"],
            "real_games": t["games"],
            "halves": [x[0] / x[1] - 0.5 if x and x[1] else None for x in h],
        })
    return rows, len(pods)


# ---------------------------------------------------------------- features


class Features:
    """Script flags, Forge API types, card kinds, basics; optionally rules text."""

    def __init__(self, rows, oracle, scripts, text, min_count=15):
        self.oracle, self.scripts = oracle, scripts
        api_counts = defaultdict(int)
        for r in rows:
            s = forge_scripts.lookup(scripts, r["name"])
            for a in (s["api"] if s else ()):
                api_counts[a] += 1
        self.api = sorted(a for a, n in api_counts.items() if n >= min_count)
        self.flags = list(next(iter(scripts.values()))["flags"])
        self.kinds = list(KINDS)
        self.text = text
        self.small_names = (["no_script"] + [f"flag:{f}" for f in self.flags] + [f"kind:{k}" for k in self.kinds]
                            + [f"api:{a}" for a in self.api]
                            + ["cmc", "rarity:uncommon", "rarity:rare", "rarity:mythic", "creature", "power", "toughness"])
        self.names = self.small_names + ([f"text:{i}" for i in range(text.dim)] if text else [])

    def small(self, name):
        card = self.oracle.get(name) or self.oracle.get(name.split(" // ")[0]) or {}
        s = forge_scripts.lookup(self.scripts, name)
        text = card_features.rules_text(card) if card else ""
        tl = card.get("type_line", "")
        v = [0.0 if s else 1.0]
        v += [math.log1p(s["flags"][f]) if s else 0.0 for f in self.flags]
        v += [1.0 if KINDS[k](text, tl) else 0.0 for k in self.kinds]
        api = s["api"] if s else set()
        v += [1.0 if a in api else 0.0 for a in self.api]
        r = card.get("rarity", "common")
        p, _ = card_features.stat(card_features.front(card, "power")) if card else (0.0, 0.0)
        t, _ = card_features.stat(card_features.front(card, "toughness")) if card else (0.0, 0.0)
        v += [min(card_features.effective_cmc(card) if card else 0.0, 10) / 10, float(r == "uncommon"), float(r == "rare"),
              float(r in ("mythic", "special", "bonus")), float("Creature" in tl), p, t]
        return np.array(v, dtype=np.float32)

    def __call__(self, name, with_text=True):
        v = self.small(name)
        if with_text and self.text:
            card = self.oracle.get(name) or self.oracle.get(name.split(" // ")[0])
            tv = self.text(card) if card else np.zeros(self.text.dim, np.float32)
            v = np.concatenate([v, tv])
        return v


# ---------------------------------------------------------------- ridge


def fit_ridge(X, y, w, lam, free):
    """Weighted ridge; columns in `free` (and the intercept) are unpenalised."""
    Xb = np.hstack([X, np.ones((len(X), 1), X.dtype)])
    pen = np.full(Xb.shape[1], lam, dtype=np.float64)
    pen[list(free)] = 1e-6
    pen[-1] = 1e-6
    A = (Xb * w[:, None]).T @ Xb + np.diag(pen)
    b = (Xb * w[:, None]).T @ y
    beta = np.linalg.solve(A, b)
    return beta


def predict(beta, X):
    return X @ beta[:-1] + beta[-1]


def wcorr(a, b, w=None):
    if len(a) < 3:
        return float("nan")
    if w is None:
        return float(np.corrcoef(a, b)[0, 1])
    w = w / w.sum()
    ma, mb = (w * a).sum(), (w * b).sum()
    cov = (w * (a - ma) * (b - mb)).sum()
    return float(cov / math.sqrt((w * (a - ma) ** 2).sum() * (w * (b - mb) ** 2).sum()))


def set_corr_mean(pred, y, sets, groups):
    cs = [wcorr(pred[sets == g], y[sets == g]) for g in groups]
    return float(np.nanmean(cs))


def choose_lambda(X, y, w, sets, free, n_folds=4):
    """Inner cross-validation over whole sets."""
    groups = np.unique(sets)
    if len(groups) < 3:
        return LAMBDAS[len(LAMBDAS) // 2]
    folds = [groups[i::n_folds] for i in range(min(n_folds, len(groups)))]
    best, best_score = None, -2.0
    for lam in LAMBDAS:
        scores = []
        for f in folds:
            te = np.isin(sets, f)
            beta = fit_ridge(X[~te], y[~te], w[~te], lam, free)
            scores.append(set_corr_mean(predict(beta, X[te]), y[te], sets[te], f))
        s = float(np.mean(scores))
        if s > best_score:
            best, best_score = lam, s
    return best


# ---------------------------------------------------------------- main


def standardise_within_set(x, sets, w):
    out = np.zeros_like(x)
    for g in np.unique(sets):
        m = sets == g
        mu = np.average(x[m], weights=w[m])
        sd = math.sqrt(np.average((x[m] - mu) ** 2, weights=w[m])) or 1.0
        out[m] = (x[m] - mu) / sd
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sets", nargs="*")
    ap.add_argument("--experiment", default="default")
    ap.add_argument("--min-decks", type=int, default=20)
    ap.add_argument("--grams", type=int, default=1500)
    ap.add_argument("--min-cards", type=int, default=100, help="sets with fewer cards are left out")
    a = ap.parse_args()

    started = time.time()
    sets = a.sets or sorted(p.name for p in CAL.iterdir() if (p / f"{a.experiment}.jsonl").exists())
    rows, pods = [], {}
    for code in sets:
        r, n = card_rows(code, a.experiment, a.min_decks)
        if r:
            rows += r
            pods[code] = n
    counts = defaultdict(int)
    for r in rows:
        counts[r["set"]] += 1
    small = [s for s in pods if counts[s] < a.min_cards]
    if small:
        print("leaving out sets with too few cards: " + ", ".join(f"{s} ({counts[s]})" for s in small))
    rows = [r for r in rows if r["set"] not in small]
    sets = [s for s in pods if s not in small]
    print(f"{len(rows):,} card rows from {len(sets)} sets: " + ", ".join(f"{s} ({pods[s]} pods)" for s in sets), flush=True)

    oracle = card_features.load_scryfall()
    scripts = forge_scripts.script_features()
    text = card_features.Featurizer.fit(oracle.values(), n_grams=a.grams)
    feats = Features(rows, oracle, scripts, text)
    X_all = np.stack([feats(r["name"]) for r in rows])
    n_small = len(feats.small_names)
    # Standardise feature columns (so one ridge penalty suits all).
    mu, sd = X_all.mean(0), X_all.std(0)
    sd[sd == 0] = 1.0
    X_all = (X_all - mu) / sd

    S = np.array([r["set"] for r in rows])
    y = np.array([r["real"] for r in rows]) * 100  # points
    w = np.array([min(r["decks"], 200) for r in rows], dtype=float)
    w = w / w.mean()
    forge_z = standardise_within_set(np.array([r["forge"] for r in rows]), S, w)

    # Reliability of Forge's card numbers: split-half correlation, Spearman-Brown.
    reliab = {}
    for code in sets:
        hs = [(r["halves"][0], r["halves"][1]) for r in rows if r["set"] == code and None not in r["halves"]]
        if len(hs) > 10:
            c = wcorr(np.array([h[0] for h in hs]), np.array([h[1] for h in hs]))
            reliab[code] = 2 * c / (1 + c) if c > -1 else float("nan")

    # How far to trust Forge's number depends on how repeatable it is in that
    # set's sims (known at prediction time too): Forge's number times reliability.
    rel_row = np.array([reliab.get(r["set"], 0.5) for r in rows])
    forge_rel = forge_z * rel_row
    designs = {
        "forge only": np.c_[forge_z],
        "forge + script & kinds": np.c_[forge_z, forge_rel, X_all[:, :n_small]],
        "forge + all features": np.c_[forge_z, forge_rel, X_all],
        "text & script only (no Forge)": X_all,
    }
    free = {"forge only": [0], "forge + script & kinds": [0, 1], "forge + all features": [0, 1],
            "text & script only (no Forge)": []}

    # Leave one set out.
    results = defaultdict(dict)
    lam_used = defaultdict(list)
    for code in sets:
        te = S == code
        for name, X in designs.items():
            if name == "forge only":
                pred = forge_z[te]
            else:
                lam = choose_lambda(X[~te], y[~te], w[~te], S[~te], free[name])
                lam_used[name].append(lam)
                beta = fit_ridge(X[~te], y[~te], w[~te], lam, free[name])
                pred = predict(beta, X[te])
            results[code][name] = wcorr(pred, y[te])
        print(f"  {code}: " + "  ".join(f"{k}={v:.3f}" for k, v in results[code].items()), flush=True)

    # Which features carry bias: residual of real on Forge, averaged by feature.
    beta0 = fit_ridge(np.c_[forge_z], y, w, 1e-6, [0])
    resid = y - predict(beta0, np.c_[forge_z])
    X_raw = np.stack([feats.small(r["name"]) for r in rows])
    feat_rows = []
    for j, fname in enumerate(feats.small_names):
        m = X_raw[:, j] > 0
        if fname in ("cmc", "power", "toughness") or m.sum() < 25 or m.sum() > len(rows) - 25:
            continue
        r_in = np.average(resid[m], weights=w[m])
        se = math.sqrt(np.average((resid[m] - r_in) ** 2, weights=w[m]) / m.sum())
        n_sets = len(set(S[m]))
        signs = [np.average(resid[m & (S == g)], weights=w[m & (S == g)]) > 0 for g in sets if (m & (S == g)).sum() >= 3]
        feat_rows.append((fname, int(m.sum()), n_sets, r_in, se, (sum(signs), len(signs))))
    feat_rows.sort(key=lambda r: r[3])
    with open(REPORT.with_name("forge_bias_features.csv"), "w") as f:
        f.write("feature,cards,sets,residual,se,sets_positive,sets_counted\n")
        for fr in feat_rows:
            f.write(f"{fr[0]},{fr[1]},{fr[2]},{fr[3]:.3f},{fr[4]:.3f},{fr[5][0]},{fr[5][1]}\n")

    # Final model on every set, for use on cube sims.
    final = {}
    for name in ("forge + script & kinds", "forge + all features"):
        lam = choose_lambda(designs[name], y, w, S, free[name])
        beta = fit_ridge(designs[name], y, w, lam, free[name])
        final[name] = {"lambda": lam, "beta": beta.tolist()}
    MODEL.parent.mkdir(parents=True, exist_ok=True)
    MODEL.write_text(json.dumps({
        "sets": sets, "experiment": a.experiment, "grams": a.grams,
        "featurizer": text.to_json(), "api": feats.api, "flags": feats.flags,
        "small_names": feats.small_names, "mu": mu.tolist(), "sd": sd.tolist(),
        "models": final, "reliability": reliab,
        "note": "inputs: forge_z = card's Forge win rate minus 50%, standardised within the sim, and forge_z times the sim's split-half reliability; output: real win rate vs average, in points",
    }))

    write_report(sets, pods, rows, results, lam_used, reliab, feat_rows, a)
    print(f"done in {time.time() - started:.0f}s; wrote {REPORT.relative_to(ROOT)}")


def write_report(sets, pods, rows, results, lam_used, reliab, feat_rows, a):
    names = list(next(iter(results.values())))
    L = ["# Correcting Forge's card win rates toward human ones", "",
         f"{len(rows):,} cards from {len(sets)} sets (experiment `{a.experiment}`, cards in ≥{a.min_decks} simulated decks).",
         "Each set is scored by a model trained on the **other** sets only: the correlation, inside that set,",
         "between the predicted and the real 17Lands win rates of its cards. Higher is better.", "",
         "| Set | pods | cards | Forge reliability | " + " | ".join(names) + " |",
         "|---|---:|---:|---:|" + "---:|" * len(names)]
    for code in sets:
        n = sum(r["set"] == code for r in rows)
        L.append(f"| {code} | {pods[code]} | {n} | {reliab.get(code, float('nan')):.2f} | "
                 + " | ".join(f"{results[code][k]:.3f}" for k in names) + " |")
    means = {k: float(np.nanmean([results[c][k] for c in sets])) for k in names}
    L.append(f"| **mean** | | | {np.nanmean(list(reliab.values())):.2f} | " + " | ".join(f"**{means[k]:.3f}**" for k in names) + " |")
    L += ["", "*Forge reliability*: split-half reliability of Forge's card win rates (how repeatable they are",
          "with this many simulated games). Correlation with the real rates can't exceed about its square root.",
          f"Ridge penalties chosen per fold by inner cross-validation over sets: "
          + "; ".join(f"{k}: {sorted(set(v))}" for k, v in lam_used.items()), "",
          "## Which features Forge gets wrong", "",
          "Residual = real win rate minus what Forge's number alone predicts, averaged over cards with the",
          "feature (points). Negative: Forge **overrates** these cards; positive: Forge **underrates** them.",
          "*Sets agreeing*: in how many sets the residual has that sign (sets with ≥3 such cards).", "",
          "| Feature | cards | sets | residual | ±2 s.e. | sets agreeing (positive / total) |", "|---|---:|---:|---:|---:|---:|"]
    shown = feat_rows[:20] + [("…", 0, 0, 0, 0, (0, 0))] + feat_rows[-20:] if len(feat_rows) > 40 else feat_rows
    for f in shown:
        if f[0] == "…":
            L.append("| … | | | | | |")
            continue
        L.append(f"| {f[0]} | {f[1]} | {f[2]} | {f[3]:+.2f} | {2 * f[4]:.2f} | {f[5][0]} / {f[5][1]} |")
    L.append("")
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text("\n".join(L))


if __name__ == "__main__":
    main()
