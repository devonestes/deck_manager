"""Pick turns from the strong-player replay corpus for a person to label: for
each of the 17Lands user's own decisions in the turn, when they most likely
made it (and in response to what, and at what target). Writes turns.json next
to this file, for the labeling page (index.html).

    uv run python labeling/make_turns.py BLB [--n 100] [--seed 1]

Only the user's actions are asked about: their hand is known, and they are
strong players. The opponent's actions are shown as context.
"""

import argparse
import gzip
import json
import random
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import cards as card_features  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
CORPUS = ROOT / "data" / "17lands" / "processed"
HERE = Path(__file__).resolve().parent

OWN_SLOTS = ["Upkeep", "Draw step", "Main 1", "Beginning of combat", "Declare attackers",
             "Declare blockers", "Combat damage", "Main 2", "End step"]
OPP_SLOTS = ["Upkeep", "Draw step", "Main 1", "Beginning of combat", "Declare attackers",
             "Declare blockers", "Combat damage", "Main 2", "End step"]
MAIN = ["Main 1", "Main 2"]


def activated(text):
    """Activated abilities (a cost before a colon), not triggers or statics."""
    return ":" in text and not re.match(r"^(When|Whenever|At the beginning|At end)", text)


def arena_text(text):
    """17Lands ability text in Scryfall's notation: {o1oB} -> {1}{B}, CARDNAME -> ~."""
    text = re.sub(r"\{o([^}]*)\}", lambda m: "".join("{" + x + "}" for x in m.group(1).split("o") if x), text)
    return text.replace("CARDNAME", "~")


def ability_source(text, candidates, oracle):
    """The card among `candidates` whose rules text contains this ability."""
    want = re.sub(r"\s+", " ", arena_text(text)).strip().rstrip(".").lower()
    # rules_text is lowercased and may say "this creature"/"this land" for the card's name.
    pattern = re.compile(re.escape(want).replace(r"\~", r"(~|this \w+)"))
    for name in candidates:
        c = oracle.get(name)
        if c and pattern.search(re.sub(r"\s+", " ", card_features.rules_text(c))):
            return name
    return None


def speed(card):
    if not card:
        return "sorcery"
    t = card.get("type_line", "")
    text = card_features.rules_text(card)
    if "Instant" in t or re.search(r"(^|\n)Flash\b", text):
        return "instant"
    return "sorcery"


def info(card):
    if not card:
        return None
    faces = card.get("card_faces") or [card]
    return {
        "cost": " // ".join(f.get("mana_cost", "") for f in faces if f.get("mana_cost")) or card.get("mana_cost", ""),
        "type": card.get("type_line", ""),
        "text": "\n//\n".join(f.get("oracle_text", "") for f in faces),
        "pt": f"{card['power']}/{card['toughness']}" if card.get("power") is not None else "",
    }


def board(e, who):
    if e is None:
        return {"lands": [], "creatures": [], "other": []}
    return {
        "lands": e.get(f"eot_{who}_lands_in_play", []),
        "creatures": e.get(f"eot_{who}_creatures_in_play", []),
        "other": e.get(f"eot_{who}_non_creatures_in_play", []),
    }


def turn_record(g, i, oracle):
    tl = g["timeline"]
    e = tl[i]
    prev = tl[i - 1] if i > 0 else None
    mine = e["player"] == "user"
    hand_start = list(prev["eot_user_cards_in_hand"]) if prev and "eot_user_cards_in_hand" in prev else list(g["opening_hand"])
    drawn = e.get("cards_drawn", []) if mine else []
    actions = []

    def add(kind, card, ability=None):
        c = oracle.get(card)
        if kind == "land":
            slots = MAIN
        elif kind == "ability":
            slots = OWN_SLOTS if mine else OPP_SLOTS
        else:
            slots = (OWN_SLOTS if mine else OPP_SLOTS) if speed(c) == "instant" else MAIN
        if not mine and slots == MAIN:
            return  # sorcery-speed plays can't happen on the opponent's turn
        text = card_features.rules_text(c) if c else ""
        targeted = bool(re.search(r"\btarget\b", ability or text))
        actions.append({"kind": kind, "card": card, "ability": ability, "slots": slots, "targeted": targeted})

    if mine:
        for x in e.get("lands_played", []):
            add("land", x)
        for x in e.get("creatures_cast", []) + e.get("non_creatures_cast", []):
            add("spell", x)
    else:
        start = set(board(prev, "user")["creatures"])
        for x in e.get("eot_user_creatures_in_play", []):
            if x not in start and speed(oracle.get(x)) == "instant":
                add("spell", x)  # a flash creature cast on the opponent's turn
    for x in e.get("user_instants_sorceries_cast", []):
        add("spell", x)
    yours = hand_start + drawn + sum(board(prev, "user").values(), []) + sum(board(e, "user").values(), []) \
        + e.get("creatures_cast", []) + e.get("non_creatures_cast", [])
    for a in e.get("user_abilities", []):
        text = arena_text(a)
        if not activated(a) or re.search(r":\s*Add \{", text):
            continue  # triggers and mana abilities aren't decisions to label
        if text.startswith("{2}, {T}, Sacrifice ~: You gain 3 life"):
            source = "Food token"
        else:
            source = ability_source(a, dict.fromkeys(yours + list(g["deck"])), oracle) or "(unknown card)"
        add("ability", source, text)

    names = set(hand_start + drawn + e.get("eot_user_cards_in_hand", []))
    for side in ("user", "oppo"):
        for k in ("lands", "creatures", "other"):
            names |= set(board(prev, side)[k]) | set(board(e, side)[k])
    for k in ("creatures_cast", "non_creatures_cast", "user_instants_sorceries_cast", "oppo_instants_sorceries_cast",
              "creatures_attacked", "creatures_blocking", "user_creatures_killed_combat", "oppo_creatures_killed_combat",
              "user_creatures_killed_non_combat", "oppo_creatures_killed_non_combat"):
        names |= set(e.get(k, []))
    happened = {k: v for k, v in e.items() if k not in ("turn", "player") and not k.startswith("eot_")}
    return {
        "id": f"{g['draft_id'][:10]}-{g['match']}-{g['game']}-t{e['turn']}-{e['player']}",
        "game": {"main": g["main"], "opp_colors": g["opp_colors"], "on_play": g["on_play"], "won": g["won"], "rank": g["rank"]},
        "turn": e["turn"],
        "whose": "yours" if mine else "opponent's",
        "start": {
            "hand": hand_start,
            "drawn": drawn,
            "you": board(prev, "user"),
            "opp": board(prev, "oppo"),
            "life": [prev.get("eot_user_life", 20) if prev else 20, prev.get("eot_oppo_life", 20) if prev else 20],
            "opp_hand": prev.get("eot_oppo_cards_in_hand", 7) if prev else 7,
        },
        "happened": happened,
        "end": {
            "hand": e.get("eot_user_cards_in_hand", []),
            "you": board(e, "user"),
            "opp": board(e, "oppo"),
            "life": [e.get("eot_user_life"), e.get("eot_oppo_life")],
            "opp_hand": e.get("eot_oppo_cards_in_hand"),
        },
        "opp_spells": e.get("oppo_instants_sorceries_cast", []) + ([] if mine else e.get("creatures_cast", []) + e.get("non_creatures_cast", [])),
        "actions": actions,
        "cards": {n: info(oracle.get(n)) for n in sorted(names) if oracle.get(n)},
    }


def category(t):
    acts = t["actions"]
    instant = [a for a in acts if a["kind"] != "land" and len(a["slots"]) > 2]
    if len(acts) >= 4 or (instant and t["opp_spells"]):
        return "busy"
    if t["whose"] == "opponent's" and instant:
        return "instant on their turn"
    if instant:
        return "instant on your turn"
    if len(acts) >= 2:
        return "simple"
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("set")
    ap.add_argument("--n", type=int, default=100)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--games", type=int, default=20000, help="games to sample turns from")
    a = ap.parse_args()
    oracle = card_features.load_scryfall()
    quota = {"simple": 15, "instant on your turn": 25, "instant on their turn": 35, "busy": 25}
    scale = a.n / sum(quota.values())
    quota = {k: round(v * scale) for k, v in quota.items()}
    pools = {k: [] for k in quota}
    for n, line in enumerate(gzip.open(CORPUS / f"replays.{a.set}.jsonl.gz", "rt")):
        if n >= a.games:
            break
        g = json.loads(line)
        for i, e in enumerate(g["timeline"]):
            if e["turn"] < 2:
                continue
            t = turn_record(g, i, oracle)
            c = category(t)
            if c:
                pools[c].append(t)
    rng = random.Random(a.seed)
    picked = []
    for c, k in quota.items():
        for t in rng.sample(pools[c], min(k, len(pools[c]))):
            t["category"] = c
            picked.append(t)
    rng.shuffle(picked)
    cards = {}
    for t in picked:
        cards.update(t.pop("cards"))
    out = HERE / "turns.json"
    out.write_text(json.dumps({"set": a.set, "cards": cards, "turns": picked}, separators=(",", ":")))
    print(f"{len(picked)} turns -> {out.relative_to(ROOT)} ({out.stat().st_size / 1024:.0f} KB); "
          + ", ".join(f"{c}: {len(p):,} available" for c, p in pools.items()))


if __name__ == "__main__":
    main()
