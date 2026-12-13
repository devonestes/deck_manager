"""Full games through the v2 bridge protocol (new_game / answer), as a smoke and fuzz test.

    python3 forge_harness/test_game.py [--games 30] [--workers 3] [--modes none,forge,random] [--seed 1]
                                       [--determinism] [--transcript]

Modes: none   = no handoffs, Forge plays everything and only reports (one event per game);
       forge  = every kind handed off and answered {"forge": true};
       random = every kind handed off and answered with a random legal choice (fuzzes the protocol).
Decks are pairs from data/calibration/BLB/decks.jsonl. Exits non-zero if any game hangs, crashes or does not end.
"""

import argparse
import json
import random
import sys
import time
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from client import Harness, HarnessError, Pool  # noqa: E402

DECKS = Path(__file__).resolve().parent.parent / "data" / "calibration" / "BLB" / "decks.jsonl"
ALL = ["all"]


# Two decks full of modal, X, gift and scry cards, to exercise the rarer decision kinds (--decks modal).
MODAL = [
    {"Early Winter": 3, "Season of Gathering": 2, "Season of Loss": 2, "Hivespine Wolverine": 3, "Downwind Ambusher": 3,
     "Stargaze": 2, "Nocturnal Hunger": 2, "Longstalk Brawl": 2, "Pawpatch Formation": 2, "Rottenmouth Viper": 2,
     "Swamp": 8, "Forest": 9},
    {"Agate Assault": 3, "Season of the Bold": 2, "Warren Warleader": 2, "For the Common Good": 2, "Blooming Blast": 2,
     "Wildfire Howl": 2, "Parting Gust": 2, "Carrot Cake": 3, "Veteran Guardmouse": 3, "Rabbit Response": 2,
     "Mountain": 9, "Plains": 8},
]


def load_decks(n):
    decks = []
    with open(DECKS) as f:
        for line in f:
            decks.append(json.loads(line)["cards"])
            if len(decks) >= n:
                break
    return decks


def random_choice(d, rng):
    """A random answer that respects the decision's options and min/max (may still be illegal for attack/block)."""
    kind, opts, lo, hi = d["kind"], d["options"], d["min"], d["max"]
    ids = [o["id"] if isinstance(o, dict) else o for o in opts]
    if kind in ("mulligan", "confirm", "priority", "choose_spell"):
        return rng.choice(ids)
    if kind == "x_value":
        return rng.randint(lo, hi)
    if kind in ("bottom", "targets", "choose_cards", "mode"):
        n = rng.randint(lo, hi)
        if kind == "mode" and d.get("context", {}).get("repeat"):
            return [rng.choice(ids) for _ in range(n)]
        return rng.sample(ids, n)
    if kind in ("scry", "surveil"):
        rest = "bottom" if kind == "scry" else "graveyard"
        ids = ids[:]
        rng.shuffle(ids)
        k = rng.randint(0, len(ids))
        return {"top": ids[:k], rest: ids[k:]}
    if kind == "attack":
        out = []
        for o in opts:
            if rng.random() < 0.5:
                out.append({"attacker": o["id"], "defender": rng.choice(o["defenders"])})
        return out
    if kind == "block":
        out = []
        for o in opts:
            if rng.random() < 0.5:
                out.append({"blocker": o["id"], "attacker": rng.choice(o["can_block"])})
        return out
    if kind == "trigger_order":
        ids = ids[:]
        rng.shuffle(ids)
        return ids
    if kind == "damage_assignment":
        return random_damage(d, rng)
    if kind == "pay_mana":
        return random_payment(d, rng)
    raise ValueError(f"unknown kind {kind}")


def random_damage(d, rng):
    ctx, opts = d["context"], d["options"]
    blockers = [o for o in opts if not o.get("defender")]
    defender = next((o for o in opts if o.get("defender")), None)
    if not ctx["ordered"]:
        blockers = blockers[:]
        rng.shuffle(blockers)
    left, out = ctx["damage"], {}
    for b in blockers:
        n = min(left, b["lethal"])
        out[b["id"]] = n
        left -= n
        if left == 0:
            break
    if left > 0:
        if defender is not None and rng.random() < 0.7:
            out[defender["id"]] = left
        else:
            k = rng.choice(blockers)["id"]
            out[k] = out.get(k, 0) + left
    return [{"target": t, "amount": n} for t, n in out.items() if n > 0]


def random_payment(d, rng):
    """A random tapping that pays the cost exactly (every source needed), or None (then Forge pays)."""
    shards = d["context"]["shards"]
    srcs = [(o["id"], ab) for o in d["options"] for ab in o["abilities"] if not ab.get("fixed")]
    for _ in range(40):
        rng.shuffle(srcs)
        need = sorted(shards, key=lambda s: s == "1")
        chosen, used, spare = [], set(), []
        ok = True
        for sh in need:
            allowed = None if sh == "1" else sh.split("/")
            hit = next((i for i, u in enumerate(spare) if allowed is None or u in allowed), None)
            if hit is not None:
                spare.pop(hit)
                continue
            cands = [(cid, ab) for cid, ab in srcs
                     if cid not in used and (allowed is None or set(ab["colors"]) & set(allowed))]
            if not cands:
                ok = False
                break
            cid, ab = rng.choice(cands)
            color = rng.choice([c for c in ab["colors"] if allowed is None or c in allowed])
            used.add(cid)
            chosen.append({"source": cid, "color": color, "ability": ab["ability"]})
            spare += [color] * (ab["amount"] - 1)
        if ok:
            return chosen
    return None


def play(h, job):
    """Plays one game; returns stats. job = (index, mode, seed, deck_a, deck_b)."""
    i, mode, seed, da, db = job
    rng = random.Random(seed)
    handoff = {} if mode == "none" else {"p0": ALL, "p1": ALL}
    t0 = time.time()
    ev = h.send({"op": "new_game", "seed": seed, "first": "random", "handoff": handoff,
                 "players": [{"name": "p0", "deck": da}, {"name": "p1", "deck": db}]})
    handed, auto, invalid, events = Counter(), Counter(), 0, []
    while True:
        if not ev.get("ok"):
            return {"i": i, "mode": mode, "error": ev.get("error"), "seconds": time.time() - t0}
        for a in ev.get("auto", []):
            auto[a["kind"]] += 1
        events.append({k: v for k, v in ev.items() if k != "view"})
        if ev.get("game_over"):
            break
        d = ev["decision"]
        handed[d["kind"]] += 1
        if mode == "forge":
            ev = h.send({"op": "answer", "id": d["id"], "forge": True})
            continue
        for attempt in range(4):
            if attempt == 3:
                ev = h.send({"op": "answer", "id": d["id"], "forge": True})
                break
            choice = random_choice(d, rng)
            if choice is None:
                ev = h.send({"op": "answer", "id": d["id"], "forge": True})
                break
            ev = h.send({"op": "answer", "id": d["id"], "choice": choice})
            if ev.get("ok") or "decision" in ev or ev.get("game_over"):
                break
            invalid += 1
            if "crashed" in ev:
                break
    return {"i": i, "mode": mode, "winner": ev.get("winner"), "turns": ev.get("turns"), "reason": ev.get("reason"),
            "seconds": time.time() - t0, "handed": handed, "auto": auto, "invalid": invalid, "events": events}


def run_mode(pool, mode, games, decks, seed):
    jobs = [(i, mode, seed + i, decks[(2 * i) % len(decks)], decks[(2 * i + 1) % len(decks)]) for i in range(games)]
    results = list(pool.map(play, jobs))
    errors = [r for r in results if "error" in r]
    ok = [r for r in results if "error" not in r]
    handed, auto = Counter(), Counter()
    for r in ok:
        handed.update(r["handed"])
        auto.update(r["auto"])
    secs = sorted(r["seconds"] for r in ok)
    print(f"\n== mode {mode}: {len(ok)}/{games} games ended, {len(errors)} errors")
    if ok:
        print(f"   seconds/game mean {sum(secs) / len(secs):.2f}  median {secs[len(secs) // 2]:.2f}  max {secs[-1]:.2f}"
              f"   turns mean {sum(r['turns'] for r in ok) / len(ok):.1f}")
        print("   results:", dict(Counter(r["reason"] for r in ok)), " winners:", dict(Counter(r["winner"] for r in ok)))
        print("   handed off per kind:", dict(handed.most_common()))
        print("   reported (auto) per kind:", dict(auto.most_common()))
        if mode == "random":
            print("   invalid random answers rejected:", sum(r["invalid"] for r in ok))
    for r in errors:
        print("   ERROR game", r.get("i"), r["error"])
    return results, not errors and len(ok) == games


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--games", type=int, default=30)
    ap.add_argument("--workers", type=int, default=3)
    ap.add_argument("--modes", default="none,forge,random")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--decks", default="calibration", help="calibration (pairs from decks.jsonl) or modal")
    ap.add_argument("--determinism", action="store_true", help="replay 3 games per mode and compare transcripts")
    ap.add_argument("--transcript", action="store_true", help="print the first events of one handed-off game")
    args = ap.parse_args()
    decks = MODAL if args.decks == "modal" else load_decks(max(2, 2 * args.games))
    all_ok = True
    with Pool(workers=args.workers, timeout=900) as pool:
        for mode in args.modes.split(","):
            results, ok = run_mode(pool, mode, args.games, decks, args.seed)
            all_ok &= ok
            if args.determinism:
                again = list(pool.map(play, [(r["i"], mode, args.seed + r["i"], decks[(2 * r["i"]) % len(decks)],
                                               decks[(2 * r["i"] + 1) % len(decks)]) for r in results[:3]]))
                same = [a.get("events") == b.get("events") for a, b in zip(results[:3], again)]
                print(f"   determinism ({mode}): identical transcripts on replay: {same}")
    if args.transcript:
        with Harness(timeout=600) as h:
            ev = h.send({"op": "new_game", "seed": 7, "first": "p0", "handoff": {"p0": ALL},
                         "players": [{"name": "p0", "deck": decks[0]}, {"name": "p1", "deck": decks[1]}]})
            for _ in range(6):
                print(json.dumps({k: v for k, v in ev.items() if k != "view"})[:1500])
                print("   view:", json.dumps(ev.get("view"))[:600])
                if ev.get("game_over"):
                    break
                ev = h.send({"op": "answer", "id": ev["decision"]["id"], "forge": True})
    print("\nALL OK" if all_ok else "\nFAILURES")
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
