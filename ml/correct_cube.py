"""Apply the Forge-bias correction (forge_bias.py) to a cube simulation.

    uv run python correct_cube.py                          # pauper_cube, learned.jsonl
    uv run python correct_cube.py --cube pauper_cube --runs learned mixed

Per card in the sims: Forge win rate of decks that played it. The correction
model maps that (standardised within the sims, and scaled by how repeatable it
is between halves of the sims) plus what the card is to an estimate of the
human 17Lands-style win rate, in points above or below the average card.

The cube is all commons, so rarity is set to common for every card: rarity
features learned on retail sets would otherwise move cards by which printing
Scryfall happens to list. Writes reports/<cube>_corrected.md and .csv.
"""

import argparse
import json
import math
from collections import defaultdict
from pathlib import Path

import numpy as np

import cards as card_features
import forge_scripts
from calibration_report import KINDS
from forge_bias import MODEL, Features, wcorr

ROOT = Path(__file__).resolve().parent.parent


def deck_results(record):
    res = defaultdict(lambda: [0.0, 0])
    for g in record["games"]:
        for side in (g["a"], g["b"]):
            res[side][1] += 1
            if g.get("winner") == side:
                res[side][0] += 1
            elif not g.get("winner"):
                res[side][0] += 0.5
    return res


def card_rates(records):
    by = defaultdict(lambda: [0.0, 0, 0])
    for r in records:
        res = deck_results(r)
        for d in r["decks"]:
            w, g = res.get(d["name"], (0, 0))
            if not g:
                continue
            for name in set(d["spells"]) | set(d.get("lands", [])):
                c = by[name]
                c[0] += w
                c[1] += g
                c[2] += 1
    return by


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cube", default="pauper_cube")
    ap.add_argument("--runs", nargs="*", default=["learned"])
    ap.add_argument("--min-decks", type=int, default=20)
    ap.add_argument("--model", default="forge + script & kinds")
    a = ap.parse_args()

    records = []
    for run in a.runs:
        path = ROOT / "data" / "sim" / a.cube / f"{run}.jsonl"
        records += [r for r in map(json.loads, open(path)) if not r.get("error") and r.get("games") and r.get("decks")]
    full = card_rates(records)
    halves = [card_rates(records[0::2]), card_rates(records[1::2])]

    names = sorted(n for n, (_, g, d) in full.items() if d >= a.min_decks)
    forge = np.array([full[n][0] / full[n][1] - 0.5 for n in names])
    w = np.array([min(full[n][2], 200) for n in names], dtype=float)
    w /= w.mean()
    hs = [(h[0][n], h[1][n]) for n in names for h in [halves] if n in h[0] and n in h[1]]
    c = wcorr(np.array([x[0][0] / x[0][1] for x in hs]), np.array([x[1][0] / x[1][1] for x in hs]))
    rel = 2 * c / (1 + c)

    m = json.loads(MODEL.read_text())
    oracle = card_features.load_scryfall()
    scripts = forge_scripts.script_features()
    feats = Features.__new__(Features)
    feats.oracle, feats.scripts, feats.text = oracle, scripts, None
    feats.api, feats.flags, feats.kinds = m["api"], m["flags"], list(KINDS)
    feats.small_names = m["small_names"]
    assert len(feats.small_names) == 1 + len(feats.flags) + len(feats.kinds) + len(feats.api) + 7, "feature layout changed"
    n_small = len(feats.small_names)
    rarity = [feats.small_names.index(k) for k in ("rarity:uncommon", "rarity:rare", "rarity:mythic")]

    X = np.stack([feats.small(n) for n in names])
    X[:, rarity] = 0.0  # all commons
    mu, sd = np.array(m["mu"][:n_small]), np.array(m["sd"][:n_small])
    Xs = (X - mu) / sd

    mu_f = np.average(forge, weights=w)
    sd_f = math.sqrt(np.average((forge - mu_f) ** 2, weights=w))
    fz = (forge - mu_f) / sd_f
    beta = np.array(m["models"][a.model]["beta"])
    forge_part = (beta[0] + beta[1] * rel) * fz
    feature_part = Xs @ beta[2:-1]
    pred = forge_part + feature_part + beta[-1]
    pred -= np.average(pred, weights=w)  # points vs the average card in this cube

    # Forge's own number on the same scale, for comparing ranks and moves.
    forge_pts = forge_part - np.average(forge_part, weights=w)
    no_script = [n for n in names if not forge_scripts.lookup(scripts, n)]
    no_oracle = [n for n in names if not (oracle.get(n) or oracle.get(n.split(" // ")[0]))]

    rank_f = {n: i + 1 for i, n in enumerate(sorted(names, key=lambda n: -forge[names.index(n)]))}
    rank_c = {n: i + 1 for i, n in enumerate(sorted(names, key=lambda n: -pred[names.index(n)]))}
    idx = {n: i for i, n in enumerate(names)}

    # Biggest feature contributions per card, for explaining moves.
    # Relative to the cube's average card, so shared offsets (rarity) drop out.
    contrib = Xs * beta[2:-1]
    contrib -= np.average(contrib, axis=0, weights=w)

    def why(n, k=3):
        i = idx[n]
        top = np.argsort(-np.abs(contrib[i]))[:k]
        return ", ".join(f"{feats.small_names[j]} {contrib[i, j]:+.1f}" for j in top if abs(contrib[i, j]) >= 0.1)

    out = ROOT / "reports" / f"{a.cube}_corrected"
    with open(out.with_suffix(".csv"), "w") as f:
        f.write("card,decks,games,forge_wr,forge_rank,corrected_pts,corrected_rank,forge_pts,adjustment\n")
        for n in sorted(names, key=lambda n: rank_c[n]):
            i = idx[n]
            f.write(f"\"{n}\",{full[n][2]},{full[n][1]},{100 * (forge[i] + 0.5):.1f},{rank_f[n]},"
                    f"{pred[i]:+.2f},{rank_c[n]},{forge_pts[i]:+.2f},{pred[i] - forge_pts[i]:+.2f}\n")

    rho = float(np.corrcoef(list(rank_f.values()), [rank_c[n] for n in rank_f])[0, 1])
    adj = pred - forge_pts
    print(f"{len(records)} pods, {sum(len(r['games']) for r in records):,} games, {len(names)} cards")
    print(f"split-half reliability of Forge card rates: {rel:.2f}; Forge sd {100 * sd_f:.2f} pts")
    print(f"weights: forge {beta[0] + beta[1] * rel:.2f} pts per sd; corrected sd {math.sqrt(np.average(pred ** 2, weights=w)):.2f}, "
          f"forge-part sd {math.sqrt(np.average(forge_pts ** 2, weights=w)):.2f}, adjustment sd {adj.std():.2f}")
    print(f"rank correlation forge vs corrected: {rho:.3f}; no script: {no_script}; no oracle: {no_oracle}")

    def table(title, sel):
        print(f"\n## {title}")
        print("| card | Forge WR | Forge rank | corrected (pts) | corrected rank | adjustment | biggest reasons |")
        for n in sel:
            i = idx[n]
            print(f"| {n} | {100 * (forge[i] + 0.5):.1f}% | {rank_f[n]} | {pred[i]:+.1f} | {rank_c[n]} | {adj[i]:+.1f} | {why(n)} |")

    order = sorted(names, key=lambda n: rank_c[n])
    table("Top 25 corrected", order[:25])
    table("Bottom 25 corrected", order[-25:])
    table("Raised most", sorted(names, key=lambda n: -adj[idx[n]])[:20])
    table("Lowered most", sorted(names, key=lambda n: adj[idx[n]])[:20])

    # Colour summary: mean over the cards of each colour (mono-coloured only).
    print("\n## By colour (mean points vs average card)")
    for col in "WUBRG":
        sel = [i for i, n in enumerate(names) if (oracle.get(n) or oracle.get(n.split(" // ")[0]) or {}).get("colors") == [col]]
        if sel:
            print(f"{col}: n={len(sel)} forge {np.mean(forge_pts[sel]):+.2f} corrected {np.mean(pred[sel]):+.2f}")
    sel = [i for i, n in enumerate(names) if len((oracle.get(n) or oracle.get(n.split(" // ")[0]) or {}).get("colors") or []) > 1]
    print(f"multi: n={len(sel)} forge {np.mean(forge_pts[sel]):+.2f} corrected {np.mean(pred[sel]):+.2f}")
    sel = [i for i, n in enumerate(names) if not (oracle.get(n) or oracle.get(n.split(" // ")[0]) or {}).get("colors")]
    print(f"colourless/lands: n={len(sel)} forge {np.mean(forge_pts[sel]):+.2f} corrected {np.mean(pred[sel]):+.2f}")


if __name__ == "__main__":
    main()
