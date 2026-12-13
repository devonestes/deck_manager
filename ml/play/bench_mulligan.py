"""Mulligans: does Forge's AI keep the hands strong 17Lands players kept, and mulligan the ones they sent back?

    uv run python play/bench_mulligan.py BLB [--games 20000] [--workers 6]

Every 7-card hand a strong player was offered is a decision: the last one offered was kept, the others were
mulliganed. Each hand is set up in the harness with the rest of the deck as library and Forge's AI is asked whether
it keeps (London mulligan: after n mulligans it would bottom n cards).

Writes data/play/mulligan.<set>.jsonl, one decision per line, and prints agreement by land count and by how many
mulligans came before, plus the win rate of the hands people kept split by Forge's verdict.
"""

import argparse
import time
from collections import defaultdict

from common import OUT, Cards, Pool, games, library, pct, write_jsonl


def decisions(code, n_games):
    for n, g in enumerate(games(code)):
        if n >= n_games:
            return
        hands = g.get("candidate_hands")
        if not hands:
            continue
        for i, hand in enumerate(hands):
            kept = i == len(hands) - 1
            yield {"game": f"{g['draft_id']}-{g['match']}-{g['game']}", "hand": hand, "deck": g["deck"],
                   "on_play": g["on_play"], "mulligans": i, "human_keep": kept, "won": g["won"],
                   "final_mulligans": len(hands) - 1}


def ask(h, d):
    setup = {
        "op": "setup", "seed": 1, "turn": 1, "phase": "MAIN1",
        "active": "user" if d["on_play"] else "oppo",
        "players": [
            {"name": "user", "life": 20, "hand": d["hand"], "library": library(d["deck"], d["hand"]), "fill_library": 0},
            {"name": "oppo", "life": 20, "hidden_hand": 7},
        ],
    }
    r = h.send(setup)
    if not r.get("ok"):
        return {**d, "error": r.get("error")}
    r = h.send({"op": "keep", "player": "user", "first": "user" if d["on_play"] else "oppo", "mulligans": d["mulligans"]})
    if not r.get("ok"):
        return {**d, "error": r.get("error")}
    return {**d, "forge_keep": r["keep"]}


def report(rows, cards):
    ok = [r for r in rows if "forge_keep" in r]
    print(f"\n{len(ok)} decisions ({len(rows) - len(ok)} errors)")
    hk = [r for r in ok if r["human_keep"]]
    hm = [r for r in ok if not r["human_keep"]]
    print(f"hands people kept:        Forge keeps {pct(sum(r['forge_keep'] for r in hk), len(hk))} of {len(hk)}")
    print(f"hands people mulliganed:  Forge keeps {pct(sum(r['forge_keep'] for r in hm), len(hm))} of {len(hm)}")

    print("\nby lands in hand (first 7 only):   people keep | Forge keeps | n")
    by = defaultdict(lambda: [0, 0, 0])
    for r in ok:
        if r["mulligans"]:
            continue
        lands = sum(cards.is_land(c) for c in r["hand"])
        by[lands][0] += r["human_keep"]
        by[lands][1] += r["forge_keep"]
        by[lands][2] += 1
    for k in sorted(by):
        a, b, n = by[k]
        print(f"  {k} lands: {pct(a, n):>7} | {pct(b, n):>7} | {n}")

    print("\nby mulligans already taken:   people keep | Forge keeps | n")
    bm = defaultdict(lambda: [0, 0, 0])
    for r in ok:
        bm[r["mulligans"]][0] += r["human_keep"]
        bm[r["mulligans"]][1] += r["forge_keep"]
        bm[r["mulligans"]][2] += 1
    for k in sorted(bm):
        a, b, n = bm[k]
        print(f"  {k}: {pct(a, n):>7} | {pct(b, n):>7} | {n}")

    print("\nhands people kept on 7, win rate by Forge's verdict (is Forge right to send them back?)")
    for verdict in (True, False):
        s = [r for r in hk if r["mulligans"] == 0 and r["forge_keep"] == verdict]
        print(f"  Forge {'keeps' if verdict else 'mulligans'}: won {pct(sum(r['won'] for r in s), len(s))} of {len(s)}")
    s = [r for r in ok if r["mulligans"] == 0 and not r["human_keep"]]
    print(f"  (games where people mulliganed their 7: won {pct(sum(r['won'] for r in s), len(s))} of {len(s)})")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("set")
    ap.add_argument("--games", type=int, default=20000, help="games to take hands from (all their hands)")
    ap.add_argument("--workers", type=int, default=6)
    a = ap.parse_args()
    cards = Cards()
    items = list(decisions(a.set, a.games))
    print(f"{len(items)} decisions; asking Forge with {a.workers} harnesses")
    t = time.time()
    rows = []
    with Pool(a.workers) as pool:
        for i, r in enumerate(pool.map(ask, items), 1):
            rows.append(r)
            if i % 500 == 0:
                print(f"  {i}/{len(items)} in {time.time() - t:.0f}s", flush=True)
    out = OUT / f"mulligan.{a.set}.jsonl"
    write_jsonl(out, [{k: v for k, v in r.items() if k != "deck"} for r in rows])
    print(f"wrote {out}")
    report(rows, cards)


if __name__ == "__main__":
    main()
