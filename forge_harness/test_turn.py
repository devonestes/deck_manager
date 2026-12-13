"""Replays one of the user's turns of a 17Lands game in Forge and checks the end-of-turn state.

    python3 forge_harness/test_turn.py [--game 0] [--turn 3] [--show-actions] [-v]

The state at the start of the user's turn is rebuilt from the previous timeline entry's eot_* fields (the
opponent's hidden hand becomes placeholder cards), the turn's recorded draw goes on top of the library, and the
recorded plays (land, casts, attack, blocks) are applied through the harness. The resulting end-of-turn state is
compared with the entry's own eot_* fields. Exits 0 when they match.

Build the harness first: forge_harness/build.sh
"""

import argparse
import gzip
import json
import random
import sys
from collections import Counter
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from client import Harness  # noqa: E402
REPLAYS = HERE.parent / "data" / "17lands" / "processed" / "replays.BLB.jsonl.gz"


def load_game(index):
    with gzip.open(REPLAYS, "rt") as f:
        for i, line in enumerate(f):
            if i == index:
                return json.loads(line)
    raise SystemExit(f"no game {index}")


def find_entry(game, side, turn):
    for i, e in enumerate(game["timeline"]):
        if e["player"] == side and e["turn"] == turn:
            return i, e
    raise SystemExit(f"no {side} turn {turn} in this game")


def board(entry, side):
    cards = []
    for kind in ("lands", "creatures", "non_creatures"):
        cards += entry.get(f"eot_{side}_{kind}_in_play", [])
    return cards


def start_state(game, idx):
    """Setup request for the start of timeline entry idx (a user turn), from the entry before it."""
    timeline = game["timeline"]
    prev = timeline[idx - 1] if idx > 0 else None
    entry = timeline[idx]
    if prev is None:
        user_hand, user_board, oppo_board = list(game["opening_hand"]), [], []
        user_life = oppo_life = 20
        oppo_hand = 7 - game.get("opp_mulligans", 0)
    else:
        user_hand = prev.get("eot_user_cards_in_hand", [])
        user_board, oppo_board = board(prev, "user"), board(prev, "oppo")
        user_life, oppo_life = prev["eot_user_life"], prev["eot_oppo_life"]
        oppo_hand = prev["eot_oppo_cards_in_hand"]

    # Graveyards are not recorded; approximate them with the instants and sorceries cast so far.
    user_gy, oppo_gy = [], []
    for e in timeline[:idx]:
        user_gy += e.get("user_instants_sorceries_cast", [])
        oppo_gy += e.get("oppo_instants_sorceries_cast", [])

    # Library: this turn's draws on top, then the rest of the deck in a fixed random order.
    rest = Counter(game["deck"])
    rest.subtract(Counter(user_hand + user_board + user_gy + entry.get("cards_drawn", [])))
    rest = sorted((+rest).elements())
    random.Random(0).shuffle(rest)
    library = entry.get("cards_drawn", []) + rest

    return {
        "op": "setup",
        "seed": 1,
        "players": [
            {"name": "user", "life": user_life, "hand": user_hand, "graveyard": user_gy, "library": library, "fill_library": 0,
             "battlefield": [{"name": n} for n in user_board]},
            {"name": "oppo", "life": oppo_life, "hidden_hand": oppo_hand, "graveyard": oppo_gy,
             "battlefield": [{"name": n} for n in oppo_board]},
        ],
        "active": "user",
        "turn": idx + 1,  # Forge counts both players' turns
        "phase": "UNTAP",
        "token_set": "BLB",  # names that aren't cards (Food, Rabbit...) are tokens; prefer BLB's scripts
    }


def turn_script(entry):
    """What 17Lands recorded for the turn, as harness actions. Order within the turn is not recorded:
    land, then spells, then combat."""
    actions = [{"do": "pass_to", "phase": "MAIN1"}]
    for land in entry.get("lands_played", []):
        actions.append({"player": "user", "do": "play_land", "card": land})
    for key in ("creatures_cast", "non_creatures_cast", "user_instants_sorceries_cast"):
        for card in entry.get(key, []):
            actions.append({"player": "user", "do": "cast", "card": card})
    attackers = entry.get("creatures_attacked", [])
    if attackers:
        actions.append({"player": "user", "do": "attack", "attackers": attackers})
        blocked, blocking = entry.get("creatures_blocked", []), entry.get("creatures_blocking", [])
        if blocking:
            actions.append({"player": "oppo", "do": "block",
                            "blocks": [{"blocker": b, "attacker": a} for b, a in zip(blocking, blocked)]})
    actions.append({"do": "pass_to", "phase": "END_OF_TURN"})
    unsupported = [k for k in ("user_abilities", "cards_tutored", "cards_discarded") if entry.get(k)]
    return actions, unsupported


def compare(state, entry):
    players = {p["name"]: p for p in state["players"]}

    def split(p):
        bf = p["battlefield"]
        return ([c["name"] for c in bf if c["land"]],
                [c["name"] for c in bf if c["creature"]],
                [c["name"] for c in bf if not c["land"] and not c["creature"]])

    checks = []

    def check(label, got, want):
        ok = got == want
        checks.append((ok, label, got, want))

    u_lands, u_creatures, u_other = split(players["user"])
    o_lands, o_creatures, o_other = split(players["oppo"])
    check("user hand", Counter(players["user"]["hand"]), Counter(entry.get("eot_user_cards_in_hand", [])))
    check("user lands", Counter(u_lands), Counter(entry.get("eot_user_lands_in_play", [])))
    check("user creatures", Counter(u_creatures), Counter(entry.get("eot_user_creatures_in_play", [])))
    check("user non-creatures", Counter(u_other), Counter(entry.get("eot_user_non_creatures_in_play", [])))
    check("oppo lands", Counter(o_lands), Counter(entry.get("eot_oppo_lands_in_play", [])))
    check("oppo creatures", Counter(o_creatures), Counter(entry.get("eot_oppo_creatures_in_play", [])))
    check("oppo non-creatures", Counter(o_other), Counter(entry.get("eot_oppo_non_creatures_in_play", [])))
    check("user life", players["user"]["life"], entry["eot_user_life"])
    check("oppo life", players["oppo"]["life"], entry["eot_oppo_life"])
    check("oppo hand size", len(players["oppo"]["hand"]), entry["eot_oppo_cards_in_hand"])
    return checks


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--game", type=int, default=0)
    ap.add_argument("--turn", type=int, default=3, help="the user's own turn number (17Lands numbering)")
    ap.add_argument("--show-actions", action="store_true", help="print the legal actions at the start of main 1")
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()

    game = load_game(args.game)
    idx, entry = find_entry(game, "user", args.turn)
    print(f"game {args.game} ({game['main']} vs {game['opp_colors']}, user on {'play' if game['on_play'] else 'draw'}), "
          f"user turn {args.turn} = Forge turn {idx + 1}")

    h = Harness(verbose=args.verbose)
    try:
        r = h.send(start_state(game, idx))
        if not r["ok"]:
            raise SystemExit(f"setup failed: {r['error']}")
        actions, unsupported = turn_script(entry)
        if unsupported:
            print("not replayed (unsupported in v1):", {k: entry[k] for k in unsupported})

        if args.show_actions:
            r = h.send({"op": "apply", "actions": actions[:1]})
            print("legal actions for user at", r["decision"])
            for a in h.send({"op": "actions", "player": "user"})["actions"]:
                print("  ", json.dumps(a))
            actions = actions[1:]

        print("script:")
        for a in actions:
            print("  ", json.dumps(a))
        r = h.send({"op": "apply", "actions": actions})
        if not r["ok"]:
            print("apply failed:", r["error"])
            print("decision:", r.get("decision"))
            return 1
        state = h.send({"op": "state"})
        checks = compare(state, entry)
        for ok, label, got, want in checks:
            mark = "ok  " if ok else "DIFF"
            print(f"  {mark} {label}: forge={dict(got) if isinstance(got, Counter) else got}"
                  + ("" if ok else f" 17lands={dict(want) if isinstance(want, Counter) else want}"))
        bad = [c for c in checks if not c[0]]
        print("MATCH" if not bad else f"{len(bad)} difference(s)")
        return 0 if not bad else 1
    finally:
        h.close()


if __name__ == "__main__":
    sys.exit(main())
