"""Combat: does Forge's AI attack and block the way strong 17Lands players did, in the same positions?

    uv run python play/bench_combat.py BLB [--games 5000] [--workers 6] [--kind attack|block|both]

Positions come from "clean" turns, where the board at the declaration is known from the turn summaries: nobody
cast an instant or sorcery or activated a (non-mana) ability that turn, nothing died outside combat, no Auras are
on the battlefield, and no creature flashed in. Then:

- attack (the 17Lands player's turn): start-of-turn boards, plus the land and creatures they cast that turn (cast
  before combat, so summoning sick, with lands tapped for the mana they spent). The opponent's creatures that
  attacked on their last turn are still tapped (unless they have vigilance), and so are the lands they used.
  Forge's AI declares attackers; the 17Lands record says who really attacked (possibly nobody).
- block (the opponent's turn): the opponent attacks with what they really attacked with, and Forge's AI declares
  the player's blocks. The player's creatures that attacked on their own last turn are tapped (unless vigilance).

Not known, so left out: +1/+1 counters, damage, the opponent's hand (placeholders) and library, graveyards (only
instants and sorceries cast so far), and which blocker blocked which attacker (compared as sets).

Writes data/play/{attacks,blocks}.<set>.jsonl (position, what the player did, what Forge did) and prints agreement.
"""

import argparse
import json
import re
import time
from collections import Counter, defaultdict

from common import OUT, Cards, Pool, games, library, pct


def activated(text):
    """A non-mana activated ability (a cost before a colon, not a trigger)."""
    if not text or ":" not in text or re.match(r"^(When|Whenever|At the beginning|At end)", text):
        return False
    return not re.search(r":\s*Add \{", text.replace("{o", "{"))


def board(e, side):
    if e is None:
        return [], [], []
    return (list(e.get(f"eot_{side}_lands_in_play", [])), list(e.get(f"eot_{side}_creatures_in_play", [])),
            list(e.get(f"eot_{side}_non_creatures_in_play", [])))


def tapped_names(names, attacked, cards):
    """Which of `names` are still tapped from attacking: per name, as many as attacked, minus vigilance."""
    left = Counter(a for a in attacked if not cards.keyword(a, "Vigilance"))
    out = []
    for n in names:
        t = left[n] > 0
        if t:
            left[n] -= 1
        out.append(t)
    return out


def permanents(lands, creatures, other, tapped_lands=0, tapped_creatures=None, sick=()):
    sick = Counter(sick)
    bf = []
    for i, n in enumerate(lands):
        bf.append({"name": n, "tapped": i < tapped_lands})
    for i, n in enumerate(creatures):
        c = {"name": n}
        if tapped_creatures and tapped_creatures[i]:
            c["tapped"] = True
        bf.append(c)
    for n, k in sick.items():
        for _ in range(k):
            bf.append({"name": n, "sick": True})
    bf += [{"name": n} for n in other]
    return bf


def clean(e, prev, cards):
    if prev is None or "eot_user_life" not in e or "eot_user_life" not in prev:
        return False
    for k in ("user_instants_sorceries_cast", "oppo_instants_sorceries_cast", "non_creatures_cast",
              "user_creatures_killed_non_combat", "oppo_creatures_killed_non_combat"):
        if e.get(k):
            return False
    if any(activated(a) for a in e.get("user_abilities", []) + e.get("oppo_abilities", [])):
        return False
    for x in (prev, e):
        for side in ("user", "oppo"):
            if any(cards.is_aura(n) for n in x.get(f"eot_{side}_non_creatures_in_play", [])):
                return False
    return True


def graveyards(tl, i):
    u, o = [], []
    for e in tl[:i]:
        u += e.get("user_instants_sorceries_cast", [])
        o += e.get("oppo_instants_sorceries_cast", [])
    return u, o


def attack_position(g, i, cards):
    tl = g["timeline"]
    e, prev = tl[i], tl[i - 1] if i else None
    if e["player"] != "user" or not clean(e, prev, cards):
        return None
    ul, uc, uo = board(prev, "user")
    ol, oc, oo = board(prev, "oppo")
    if not uc:
        return None  # nothing could attack
    if +(Counter(e.get("eot_oppo_creatures_in_play", [])) - Counter(oc)):
        return None  # an opposing creature appeared during the turn
    attacked = e.get("creatures_attacked", [])
    cast = e.get("creatures_cast", [])
    if +(Counter(attacked) - Counter(uc) - Counter(cast)):
        return None  # an attacker we can't place
    lands = ul + e.get("lands_played", [])
    ugy, ogy = graveyards(tl, i)
    hand = e.get("eot_user_cards_in_hand", [])
    setup = {
        "op": "setup", "seed": 1, "turn": i + 1, "phase": "MAIN1", "active": "user", "token_set": g.get("set", "BLB"),
        "players": [
            {"name": "user", "life": prev["eot_user_life"], "hand": hand, "graveyard": ugy, "fill_library": 0,
             "library": library(g["deck"], hand + lands + uc + uo + cast + ugy),
             "battlefield": permanents(lands, uc, uo, tapped_lands=min(len(lands), e.get("user_mana_spent", 0)),
                                       sick=cast),
             "lands_played": len(e.get("lands_played", []))},
            {"name": "oppo", "life": prev["eot_oppo_life"], "hidden_hand": prev.get("eot_oppo_cards_in_hand", 0),
             "graveyard": ogy,
             "battlefield": permanents(ol, oc, oo, tapped_lands=min(len(ol), prev.get("oppo_mana_spent", 0)),
                                       tapped_creatures=tapped_names(oc, prev.get("creatures_attacked", []), cards))},
        ],
    }
    script = [{"do": "pass_to", "phase": "COMBAT_DECLARE_ATTACKERS"}, {"player": "user", "do": "ai"}]
    return {"kind": "attack", "id": f"{g['draft_id']}-{g['match']}-{g['game']}-{i}", "turn": e["turn"],
            "won": g["won"], "setup": setup, "script": script,
            "able": uc, "human": {"attackers": attacked}, "opp_creatures": oc}


def block_position(g, i, cards):
    tl = g["timeline"]
    e, prev = tl[i], tl[i - 1] if i else None
    if e["player"] != "oppo" or not clean(e, prev, cards):
        return None
    attackers = e.get("creatures_attacked", [])
    if not attackers:
        return None
    ul, uc, uo = board(prev, "user")
    ol, oc, oo = board(prev, "oppo")
    tapped = tapped_names(uc, prev.get("creatures_attacked", []), cards)
    if all(tapped):
        return None  # nothing could block
    if +(Counter(e.get("eot_user_creatures_in_play", [])) - Counter(uc)):
        return None  # a creature of ours appeared during their turn
    cast = e.get("creatures_cast", [])
    if +(Counter(attackers) - Counter(oc) - Counter(cast)):
        return None
    lands = ol + e.get("lands_played", [])
    ugy, ogy = graveyards(tl, i)
    hand = prev.get("eot_user_cards_in_hand", [])
    setup = {
        "op": "setup", "seed": 1, "turn": i + 1, "phase": "MAIN1", "active": "oppo", "token_set": g.get("set", "BLB"),
        "players": [
            {"name": "user", "life": prev["eot_user_life"], "hand": hand, "graveyard": ugy, "fill_library": 0,
             "library": library(g["deck"], hand + ul + uc + uo + ugy),
             "battlefield": permanents(ul, uc, uo, tapped_lands=min(len(ul), prev.get("user_mana_spent", 0)),
                                       tapped_creatures=tapped)},
            {"name": "oppo", "life": prev["eot_oppo_life"], "hidden_hand": e.get("eot_oppo_cards_in_hand", 0),
             "graveyard": ogy, "lands_played": len(e.get("lands_played", [])),
             "battlefield": permanents(lands, oc, oo, tapped_lands=min(len(lands), e.get("oppo_mana_spent", 0)),
                                       sick=cast)},
        ],
    }
    script = [{"player": "oppo", "do": "attack", "attackers": attackers},
              {"do": "pass_to", "phase": "COMBAT_DECLARE_BLOCKERS"}, {"player": "user", "do": "ai"}]
    able = [n for n, t in zip(uc, tapped) if not t]
    return {"kind": "block", "id": f"{g['draft_id']}-{g['match']}-{g['game']}-{i}", "turn": e["turn"],
            "won": g["won"], "setup": setup, "script": script, "able": able, "attackers": attackers,
            "human": {"blockers": e.get("creatures_blocking", []), "blocked": e.get("creatures_blocked", [])}}


def positions(code, n_games, kinds, cards):
    stats = Counter()
    for n, g in enumerate(games(code)):
        if n >= n_games:
            break
        g["set"] = code
        for i in range(1, len(g["timeline"])):
            stats[f"{g['timeline'][i]['player']} turns"] += 1
            for kind, f in (("attack", attack_position), ("block", block_position)):
                if kind not in kinds:
                    continue
                p = f(g, i, cards)
                if p:
                    stats[kind] += 1
                    yield p
    print("positions:", dict(stats))


def ask(h, p):
    r = h.send(p["setup"])
    if not r.get("ok"):
        return {**p, "error": "setup: " + str(r.get("error"))}
    r = h.send({"op": "apply", "actions": p["script"]})
    if not r.get("ok"):
        if p["kind"] == "block" and "the open decision is oppo's" in str(r.get("error")):
            return {**p, "no_choice": True}  # Forge found no legal block (e.g. only flyers attacked)
        return {**p, "error": "apply: " + str(r.get("error"))}
    s = h.send({"op": "state"})
    combat = s.get("combat") or []
    if p["kind"] == "attack":
        forge = {"attackers": [a["card"] for a in combat]}
    else:
        forge = {"blockers": [b for a in combat for b in a["blockers"]],
                 "blocked": [a["card"] for a in combat if a["blockers"]]}
    return {**p, "forge": forge}


def same(a, b):
    return Counter(a) == Counter(b)


def per_creature(rows, pool_key, choice_key, flag=None):
    """Counts over each creature that could act: (both, human only, forge only, neither)."""
    c = Counter()
    for r in rows:
        h, f = Counter(r["human"][choice_key]), Counter(r["forge"][choice_key])
        for n, k in Counter(r[pool_key]).items():
            if flag and not flag(n):
                continue
            hk, fk = min(h[n], k), min(f[n], k)
            both = min(hk, fk)
            c["both"] += both
            c["human only"] += hk - both
            c["forge only"] += fk - both
            c["neither"] += k - max(hk, fk)
    return c


def show_split(label, c):
    n = sum(c.values())
    if not n:
        return
    h = c["both"] + c["human only"]
    f = c["both"] + c["forge only"]
    agree = c["both"] + c["neither"]
    print(f"  {label}: people {pct(h, n)}, Forge {pct(f, n)}, same call {pct(agree, n)}  "
          f"(Forge only {c['forge only']}, people only {c['human only']}, n {n})")


def report_attacks(rows, cards):
    ok = [r for r in rows if "forge" in r]
    if not ok:
        return
    print(f"\nATTACKS: {len(ok)} positions ({len(rows) - len(ok)} errors)")
    print(f"  exactly the same attackers: {pct(sum(same(r['human']['attackers'], r['forge']['attackers']) for r in ok), len(ok))}")
    hn = sum(not r["human"]["attackers"] for r in ok)
    fn = sum(not r["forge"]["attackers"] for r in ok)
    print(f"  no attack at all: people {pct(hn, len(ok))}, Forge {pct(fn, len(ok))}")
    more = sum(len(r["forge"]["attackers"]) > len(r["human"]["attackers"]) for r in ok)
    fewer = sum(len(r["forge"]["attackers"]) < len(r["human"]["attackers"]) for r in ok)
    print(f"  Forge sends more attackers in {pct(more, len(ok))}, fewer in {pct(fewer, len(ok))}")
    print(" per creature that could attack:")
    show_split("all", per_creature(ok, "able", "attackers"))
    show_split("flying", per_creature(ok, "able", "attackers", lambda n: cards.keyword(n, "Flying")))
    show_split("not flying", per_creature(ok, "able", "attackers", lambda n: not cards.keyword(n, "Flying")))
    by = defaultdict(list)
    for r in ok:
        life = r["setup"]["players"][1]["life"]
        by["opponent at 1-5 life" if life <= 5 else "opponent at 6-10" if life <= 10 else "opponent above 10"].append(r)
    for k in ("opponent above 10", "opponent at 6-10", "opponent at 1-5 life"):
        show_split(k, per_creature(by[k], "able", "attackers"))


def report_blocks(rows, cards):
    ok = [r for r in rows if "forge" in r]
    if not ok:
        return
    nc = sum(1 for r in rows if r.get("no_choice"))
    print(f"\nBLOCKS: {len(ok)} positions ({nc} with no legal block, {len(rows) - len(ok) - nc} errors)")
    ex = sum(same(r["human"]["blockers"], r["forge"]["blockers"]) and same(r["human"]["blocked"], r["forge"]["blocked"])
             for r in ok)
    print(f"  exactly the same blockers and blocked attackers: {pct(ex, len(ok))}")
    hn = sum(not r["human"]["blockers"] for r in ok)
    fn = sum(not r["forge"]["blockers"] for r in ok)
    print(f"  no blocks at all: people {pct(hn, len(ok))}, Forge {pct(fn, len(ok))}")
    print(" per creature that could block:")
    show_split("all", per_creature(ok, "able", "blockers"))
    print(" per attacker, was it blocked:")
    show_split("all", per_creature(ok, "attackers", "blocked"))
    show_split("flying attackers", per_creature(ok, "attackers", "blocked", lambda n: cards.keyword(n, "Flying")))
    show_split("other attackers", per_creature(ok, "attackers", "blocked", lambda n: not cards.keyword(n, "Flying")))
    by = defaultdict(list)
    for r in ok:
        life = r["setup"]["players"][0]["life"]
        by["player at 1-5 life" if life <= 5 else "player at 6-10" if life <= 10 else "player above 10"].append(r)
    for k in ("player above 10", "player at 6-10", "player at 1-5 life"):
        show_split(k, per_creature(by[k], "able", "blockers"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("set")
    ap.add_argument("--games", type=int, default=5000)
    ap.add_argument("--workers", type=int, default=6)
    ap.add_argument("--kind", default="both", choices=["attack", "block", "both"])
    a = ap.parse_args()
    kinds = {"attack", "block"} if a.kind == "both" else {a.kind}
    cards = Cards()
    items = list(positions(a.set, a.games, kinds, cards))
    print(f"{len(items)} positions; asking Forge with {a.workers} harnesses", flush=True)
    t = time.time()
    rows = []
    outs = {k: OUT / f"{n}.{a.set}.jsonl" for k, n in (("attack", "attacks"), ("block", "blocks")) if k in kinds}
    OUT.mkdir(parents=True, exist_ok=True)
    files = {k: open(p, "w") for k, p in outs.items()}
    try:
        with Pool(a.workers) as pool:
            for i, r in enumerate(pool.map(ask, items), 1):
                rows.append(r)
                files[r["kind"]].write(json.dumps(r) + "\n")  # saved as it goes
                if i % 500 == 0:
                    print(f"  {i}/{len(items)} in {time.time() - t:.0f}s", flush=True)
    finally:
        for f in files.values():
            f.close()
    for p in outs.values():
        print(f"wrote {p}")
    errors = Counter(r["error"][:70] for r in rows if "error" in r)
    if errors:
        print("errors:", errors.most_common(8))
    report_attacks([r for r in rows if r["kind"] == "attack"], cards)
    report_blocks([r for r in rows if r["kind"] == "block"], cards)


if __name__ == "__main__":
    main()
