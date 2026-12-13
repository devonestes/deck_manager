"""How closely Forge's AI reproduces human results, from `mix mtg.calibrate` runs.

    uv run python calibration_report.py BLB default hardest
    uv run python calibration_report.py BLB DSK FDN --experiments default hardest

Real decks (prep_calibration.py) carry their real 17Lands record; Forge plays
them against each other in pods. For each experiment (a Forge setting) this
compares Forge's win rates with the real ones:

  - deck by deck: correlation, and Forge win rate by real record
  - by color and color pair: Forge's bias, i.e. how much better (or worse) a
    group does in Forge than it did for humans, both relative to the average
  - by card kind (instants, counterspells, flash, ...) and by card

Only pods every listed experiment has played are used, so experiments are
compared on the same decks. Real win rates are relative to the sampled decks'
mean (17Lands players beat the Arena average); Forge's to 50%.
Writes reports/calibration/<sets>.md.
"""

import argparse
import json
import math
import re
from collections import defaultdict
from pathlib import Path

import numpy as np

import cards as card_features

ROOT = Path(__file__).resolve().parent.parent
CAL = ROOT / "data" / "calibration"
BASICS = {"Plains", "Island", "Swamp", "Mountain", "Forest", "Wastes"}

KINDS = {
    "creature": lambda c, t: "Creature" in t,
    "instant": lambda c, t: "Instant" in t,
    "sorcery": lambda c, t: "Sorcery" in t,
    "enchantment (non-creature)": lambda c, t: "Enchantment" in t and "Creature" not in t,
    "artifact (non-creature)": lambda c, t: "Artifact" in t and "Creature" not in t,
    "flash creature": lambda c, t: "Creature" in t and re.search(r"\bflash\b", c, re.I),
    "counterspell": lambda c, t: re.search(r"counter target", c, re.I),
    "combat trick (pump instant)": lambda c, t: "Instant" in t and re.search(r"target creature gets \+", c, re.I),
    "removal (destroy/exile/damage)": lambda c, t: re.search(r"(destroy|exile) target (creature|nonland|permanent)|deals? \d+ damage to (any target|target creature)", c, re.I),
    "flying creature": lambda c, t: "Creature" in t and re.search(r"^flying|\bflying\b", c, re.I | re.M),
    "card draw": lambda c, t: re.search(r"draw (a|two|three) cards?", c, re.I),
}


def load(code, experiments):
    base = CAL / code
    decks = {d["id"]: d for d in map(json.loads, open(base / "decks.jsonl"))}
    truth = json.loads((base / "truth.json").read_text())
    runs = {}
    for e in experiments:
        path = base / f"{e}.jsonl"
        runs[e] = {r["pod"]: r for r in map(json.loads, open(path)) if not r.get("error")} if path.exists() else {}
    return decks, truth, runs


def forge_records(pods):
    """{deck id: [wins, games]}; draws count half."""
    rec = defaultdict(lambda: [0.0, 0])
    for pod in pods:
        for g in pod["games"]:
            for side in ("a", "b"):
                d = int(g[side][1:])
                rec[d][1] += 1
                rec[d][0] += 1.0 if g["winner"] == g[side] else 0.5 if g["winner"] is None else 0.0
    return rec


def group_rate(ids, rec, decks):
    """Forge and real win rate over a group of decks, weighted by games."""
    fw = sum(rec[i][0] for i in ids)
    fg = sum(rec[i][1] for i in ids)
    rw = sum(decks[i]["wins"] for i in ids)
    rg = sum(decks[i]["games"] for i in ids)
    return fw / max(fg, 1), fg, rw / max(rg, 1), rg


def se(p, n):
    return math.sqrt(max(p * (1 - p), 1e-9) / max(n, 1))


def pct(x):
    return f"{x * 100:+.1f}"


def corr(x, y):
    if len(x) < 3:
        return float("nan")
    return float(np.corrcoef(x, y)[0, 1])


def colors_of(d):
    return set(d["main"]) | set(d["splash"])


def analyse(code, experiments, all_pods):
    decks, truth, runs = load(code, experiments)
    common = set.intersection(*(set(r) for r in runs.values())) if runs else set()
    out = {"set": code, "experiments": {}}
    oracle = card_features.load_scryfall()

    for e in experiments:
        pods = [runs[e][p] for p in (runs[e] if all_pods else common)]
        rec = forge_records(pods)
        ids = [i for i in rec if rec[i][1] > 0]
        real_mean = sum(decks[i]["wins"] for i in ids) / max(sum(decks[i]["games"] for i in ids), 1)
        res = {"pods": len(pods), "decks": len(ids), "games": sum(len(p["games"]) for p in pods), "real_mean": real_mean}

        fwr = np.array([rec[i][0] / rec[i][1] for i in ids])
        rwr = np.array([decks[i]["wins"] / decks[i]["games"] for i in ids])
        res["deck_corr"] = corr(fwr, rwr)
        skill = [(i, decks[i]["user_wr_bucket"]) for i in ids if decks[i]["user_wr_bucket"] is not None]
        res["skill_corr"] = corr(np.array([rec[i][0] / rec[i][1] for i, _ in skill]), np.array([s for _, s in skill]))

        buckets = [("under 35%", 0, 0.35), ("35-50%", 0.35, 0.5), ("50-65%", 0.5, 0.65), ("65-80%", 0.65, 0.8), ("80%+", 0.8, 1.01)]
        res["by_real"] = []
        for label, lo, hi in buckets:
            group = [i for i in ids if lo <= decks[i]["wins"] / decks[i]["games"] < hi]
            f, fg, r, rg = group_rate(group, rec, decks)
            res["by_real"].append((label, len(group), f, fg))

        def bias_rows(groups, min_decks):
            rows = []
            for label, group in groups:
                if len(group) < min_decks:
                    continue
                f, fg, r, rg = group_rate(group, rec, decks)
                rows.append((label, len(group), f - 0.5, r - real_mean, (f - 0.5) - (r - real_mean), se(f, fg)))
            return rows

        res["colors"] = bias_rows([(c, [i for i in ids if c in colors_of(decks[i])]) for c in "WUBRG"], 20)
        pairs = defaultdict(list)
        for i in ids:
            pairs[decks[i]["main"] or "?"].append(i)
        res["pairs"] = sorted(bias_rows(sorted(pairs.items()), 30), key=lambda r: -r[4])

        by_card = defaultdict(list)
        for i in ids:
            for name in decks[i]["cards"]:
                if name not in BASICS:
                    by_card[name].append(i)

        def kind_of(name):
            card = oracle.get(name) or {}
            text = card_features.rules_text(card) if card else ""
            type_line = card.get("type_line", "")
            return [k for k, f in KINDS.items() if f(text, type_line)]

        kinds = defaultdict(set)
        for name, group in by_card.items():
            for k in kind_of(name):
                kinds[k].update(group)
        # Kinds: decks running more of a kind vs fewer would be cleaner; here,
        # per card, averaged over the kind's cards (weighted by decks).
        kind_rows = []
        card_rows = []
        for name, group in by_card.items():
            if len(group) < 25:
                continue
            f, fg, r, rg = group_rate(group, rec, decks)
            t = truth["cards"].get(name)
            real_full = t["wins"] / t["games"] - truth["mean"] if t else r - real_mean
            card_rows.append((name, len(group), f - 0.5, real_full, (f - 0.5) - real_full, kind_of(name)))
        for k in KINDS:
            rows = [c for c in card_rows if k in c[5]]
            if len(rows) < 3:
                continue
            w = np.array([c[1] for c in rows], dtype=float)
            kind_rows.append((k, len(rows), float(np.average([c[2] for c in rows], weights=w)),
                              float(np.average([c[3] for c in rows], weights=w)),
                              float(np.average([c[4] for c in rows], weights=w))))
        res["kinds"] = sorted(kind_rows, key=lambda r: r[4])
        res["card_corr"] = corr(np.array([c[2] for c in card_rows]), np.array([c[3] for c in card_rows]))
        res["cards"] = sorted(card_rows, key=lambda r: r[4])
        out["experiments"][e] = res
    return out


def report(results, experiments):
    lines = ["# Forge calibration against 17Lands", "",
             "Real 17Lands decks played against each other in Forge. **Bias** is how much",
             "better a group does in Forge than it did for humans (percentage points, each",
             "relative to its average): positive means Forge overrates it.", ""]
    for r in results:
        ex = r["experiments"]
        lines += [f"## {r['set']}", ""]
        lines += ["| | " + " | ".join(experiments) + " |", "|---|" + "---:|" * len(experiments)]
        lines.append("| pods / decks / games | " + " | ".join(f"{ex[e]['pods']} / {ex[e]['decks']} / {ex[e]['games']}" for e in experiments) + " |")
        lines.append("| deck win rate: Forge vs real (correlation) | " + " | ".join(f"{ex[e]['deck_corr']:.3f}" for e in experiments) + " |")
        lines.append("| deck win rate: Forge vs player skill (correlation) | " + " | ".join(f"{ex[e]['skill_corr']:.3f}" for e in experiments) + " |")
        lines.append("| card win rate: Forge vs real (correlation) | " + " | ".join(f"{ex[e]['card_corr']:.3f}" for e in experiments) + " |")
        lines.append("| color bias, spread (max − min) | " + " | ".join(
            f"{(max(c[4] for c in ex[e]['colors']) - min(c[4] for c in ex[e]['colors'])) * 100:.1f}" if ex[e]["colors"] else "–" for e in experiments) + " |")
        lines += ["", "**Forge win rate by the deck's real record** (a good AI rises steeply):", "",
                  "| Real record | " + " | ".join(experiments) + " |", "|---|" + "---:|" * len(experiments)]
        for k, (label, n, _, _) in enumerate(ex[experiments[0]]["by_real"]):
            lines.append(f"| {label} | " + " | ".join(f"{ex[e]['by_real'][k][2] * 100:.1f}% ({ex[e]['by_real'][k][1]})" for e in experiments) + " |")
        lines += ["", "**Bias by color** (decks playing the color, main or splash):", "",
                  "| Color | real vs avg | " + " | ".join(f"{e}: Forge vs avg | {e}: bias" for e in experiments) + " |",
                  "|---|---:|" + "---:|---:|" * len(experiments)]
        for k, row in enumerate(ex[experiments[0]]["colors"]):
            cells = []
            for e in experiments:
                c = ex[e]["colors"][k]
                cells += [pct(c[2]), f"**{pct(c[4])}** ±{c[5] * 196:.0f}"]
            lines.append(f"| {row[0]} | {pct(row[3])} | " + " | ".join(cells) + " |")
        lines += ["", "**Bias by color pair** (main colors, ≥30 decks), most overrated first:", "",
                  "| Pair | decks | real vs avg | " + " | ".join(f"{e}: bias" for e in experiments) + " |",
                  "|---|---:|---:|" + "---:|" * len(experiments)]
        pair_bias = {e: {p[0]: p for p in ex[e]["pairs"]} for e in experiments}
        for p in ex[experiments[0]]["pairs"]:
            lines.append(f"| {p[0]} | {p[1]} | {pct(p[3])} | " + " | ".join(
                pct(pair_bias[e][p[0]][4]) if p[0] in pair_bias[e] else "–" for e in experiments) + " |")
        lines += ["", "**Bias by card kind** (average over the kind's cards, ≥25 decks each), most underrated first:", "",
                  "| Kind | cards | real vs avg | " + " | ".join(f"{e}: bias" for e in experiments) + " |",
                  "|---|---:|---:|" + "---:|" * len(experiments)]
        kind_bias = {e: {k[0]: k for k in ex[e]["kinds"]} for e in experiments}
        for k in ex[experiments[0]]["kinds"]:
            lines.append(f"| {k[0]} | {k[1]} | {pct(k[3])} | " + " | ".join(
                pct(kind_bias[e][k[0]][4]) if k[0] in kind_bias[e] else "–" for e in experiments) + " |")
        first = ex[experiments[0]]["cards"]
        for title, rows in (("most underrated by Forge", first[:12]), ("most overrated by Forge", first[::-1][:12])):
            lines += ["", f"**Cards {title}** ({experiments[0]}):", "",
                      "| Card | decks | real vs avg | Forge vs avg | bias |", "|---|---:|---:|---:|---:|"]
            for c in rows:
                lines.append(f"| {c[0]} | {c[1]} | {pct(c[3])} | {pct(c[2])} | {pct(c[4])} |")
        lines.append("")
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("args", nargs="+", help="sets, then experiments (or use --experiments)")
    ap.add_argument("--experiments", nargs="+")
    ap.add_argument("--all-pods", action="store_true", help="use every pod of each experiment, not just shared ones")
    a = ap.parse_args()
    sets = [x for x in a.args if (CAL / x / "decks.jsonl").exists()]
    experiments = a.experiments or [x for x in a.args if x not in sets] or ["default"]
    results = [analyse(s, experiments, a.all_pods) for s in sets]
    text = report(results, experiments)
    out = ROOT / "reports" / "calibration" / f"{'-'.join(sets)}.md"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(text)
    print(text)
    print(f"Wrote {out.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
