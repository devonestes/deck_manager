"""Flag the decisions in recorded games that are worth a human look.

Reads game files written by `mix mtg.play.record` (data/play/viewer/games/*.json),
adds `review: [{code, severity, why}]` to each flagged step, and writes the count
per game into games/index.json. The game viewer shows only flagged decisions by
default.

Severity: 3 = very likely a mistake or decided the game, 2 = probably worth a
look, 1 = sometimes right, sometimes not.

    uv run --project ml python ml/play/review_flags.py [game files...]
"""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(Path(__file__).resolve().parent))

from common import Cards  # noqa: E402

GAMES = ROOT / "data" / "play" / "viewer" / "games"
AFTER_COMBAT = {"COMBAT_END", "MAIN2", "END_OF_TURN", "CLEANUP"}
ID = re.compile(r"#(\d+)")


def cid(x):
    m = ID.search(str(x))
    return int(m.group(1)) if m else None


def flag(step, code, severity, why):
    step.setdefault("review", []).append({"code": code, "severity": severity, "why": why})


class Game:
    def __init__(self, doc, cards):
        self.doc, self.cards = doc, cards
        self.steps = doc["steps"]
        self.decks = {p["seat"]: p["decklist"] for p in doc["players"]}
        self.names = {p["seat"]: p["deck"] for p in doc["players"]}

    def player(self, board, seat):
        return next(p for p in board["players"] if p["name"] == seat)

    def other(self, seat):
        return "p1" if seat == "p0" else "p0"

    def creatures(self, board, seat=None):
        out = {}
        for p in board["players"]:
            if seat and p["name"] != seat:
                continue
            for c in p["battlefield"]:
                if "Creature" in (c.get("types") or []):
                    out[c["id"]] = c
        return out

    def on_battlefield(self, board):
        return {c["id"] for p in board["players"] for c in p["battlefield"]}

    def board_after_combat(self, i):
        """The first board after this turn's combat damage."""
        turn = self.steps[i]["turn"]
        for s in self.steps[i + 1:]:
            if s.get("board") and (s["turn"] != turn or s["phase"] in AFTER_COMBAT):
                return s["board"]
        return None

    def kw(self, c, k):
        return self.cards.keyword(c["name"], k)

    # Combat math on current power/toughness and marked damage, with first strike and
    # deathtouch; no tricks.
    def kills(self, a, b):
        return (a.get("power") or 0) > 0 and (
            self.kw(a, "Deathtouch") or (a.get("power") or 0) >= (b.get("toughness") or 0) - (b.get("damage") or 0)
        )

    def wins_fight(self, blocker, attacker):
        """The blocker kills the attacker and survives."""
        if not self.kills(blocker, attacker):
            return False
        if not self.kills(attacker, blocker):
            return True
        # Both lethal: only first strike on the blocker's side alone saves it.
        fs = lambda c: self.kw(c, "First strike") or self.kw(c, "Double strike")  # noqa: E731
        return fs(blocker) and not fs(attacker)

    def run(self):
        for s in self.steps:
            s.pop("review", None)
        for i, s in enumerate(self.steps):
            if s.get("illegal"):
                flag(s, "policy_rejected", 3, f"Our policy's choice was illegal and Forge answered instead: {s['illegal']}")
            k = s["kind"]
            if k == "attack" and s.get("board"):
                self.attack(i, s)
            elif k == "block" and s.get("board"):
                self.block(i, s)
        self.land_drops()
        self.main_two()
        self.last_attack()
        return sum(1 for s in self.steps if s.get("review"))

    def attack(self, i, s):
        board, me = s["board"], s["player"]
        opp = self.other(me)
        chosen = {cid(a["attacker"]) for a in s.get("choice") or []}
        able = {o["id"]: o for o in s.get("options") or []}
        mine = self.creatures(board, me)
        theirs = [c for c in self.creatures(board, opp).values() if not c["tapped"]]
        life = self.player(board, opp)["life"]

        # Lethal on board: everything that could attack, against no untapped creature.
        power = sum((mine.get(a) or able[a]).get("power") or 0 for a in able)
        if not theirs and power >= life and len(chosen) < len(able):
            flag(s, "missed_lethal", 3,
                 f"The opponent was at {life} with no untapped creatures, and the creatures able to attack had "
                 f"{power} power, but only {len(chosen)} of {len(able)} attacked.")

        # Free damage: the opponent had nothing untapped to block with, but some creatures stayed home.
        home = [a for a in able if a not in chosen]
        if not theirs and home:
            dmg = sum((mine.get(a) or able[a]).get("power") or 0 for a in home)
            if dmg > 0:
                flag(s, "free_attack_skipped", 1,
                     f"The opponent had no untapped creatures, but {', '.join(able[a]['name'] for a in home)} "
                     f"({dmg} power) didn't attack.")

        after = self.board_after_combat(i)
        if not after:
            return
        alive = self.on_battlefield(after)
        blocks = self.blocks_on(i)
        for a in chosen:
            att = mine.get(a)
            if not att or a in alive:
                continue
            blockers = [b for b, x in blocks.items() if x == a]
            if blockers and all(b in alive for b in blockers):
                names = ", ".join(self.creatures(board).get(b, {}).get("name", "?") for b in blockers)
                flag(s, "attack_lost_creature", 2,
                     f"{att['name']} attacked and died to {names} without killing a blocker.")

    def blocks_on(self, i):
        """{blocker id: attacker id} chosen in this turn's block step."""
        turn = self.steps[i]["turn"]
        for s in self.steps[i + 1:]:
            if s["turn"] != turn:
                break
            if s["kind"] == "block":
                return {cid(b["blocker"]): cid(b["attacker"]) for b in s.get("choice") or []}
        return {}

    def block(self, i, s):
        board, me = s["board"], s["player"]
        everyone = self.creatures(board)
        attackers = [everyone[a["attacker"]] for a in (s.get("context") or {}).get("attackers", []) if a["attacker"] in everyone]
        chosen = {cid(b["blocker"]): cid(b["attacker"]) for b in s.get("choice") or []}
        blocked = set(chosen.values())
        life = self.player(board, me)["life"]
        incoming = sum(a.get("power") or 0 for a in attackers)

        # A block that would have killed an attacker for free, not made.
        for o in s.get("options") or []:
            if o["id"] in chosen:
                continue
            blocker = everyone.get(o["id"], o)
            for a in o.get("can_block") or []:
                att = everyone.get(a)
                if att and a not in blocked and self.wins_fight(blocker, att):
                    open_mana = sum(1 for c in self.player(board, self.other(me))["battlefield"]
                                    if "Land" in (c.get("types") or []) and not c["tapped"])
                    flag(s, "missed_free_block", 2,
                         f"{blocker['name']} ({blocker.get('power')}/{blocker.get('toughness')}) could have blocked "
                         f"{att['name']} ({att.get('power')}/{att.get('toughness')}), killing it and surviving; it "
                         f"wasn't blocked. The attacker had {open_mana} untapped land(s) for a trick.")
                    break

        after = self.board_after_combat(i)
        game_over_here = self.steps[-1]["turn"] == s["turn"] and self.doc.get("winner") not in (None, self.names[me])
        if game_over_here and (after is None or self.player(after, me)["life"] <= 0):
            flag(s, "lost_in_this_combat", 3,
                 f"{self.names[me]} lost the game in this combat, facing {incoming} damage at {life} life.")
        elif after:
            alive = self.on_battlefield(after)
            left = self.player(after, me)["life"]
            unblocked = [a for a in attackers if a["id"] not in blocked]
            idle = [o for o in s.get("options") or [] if o["id"] not in chosen and o.get("can_block")]
            if left <= 5 and life - left >= 4 and unblocked and idle:
                flag(s, "big_hit_at_low_life", 2,
                     f"Went from {life} to {left} life with {', '.join(o['name'] for o in idle)} not blocking.")
            for b, a in chosen.items():
                if b not in alive and a in alive and life > 2 * incoming and life >= 10:
                    flag(s, "chump_block", 1,
                         f"{everyone[b]['name']} died blocking {everyone[a]['name']}, which survived, at {life} life "
                         f"facing {incoming} damage.")

    def last_attack(self):
        """The loser died on a turn where it had no block to make: its last attack is the decision to check."""
        winner = self.doc.get("winner")
        if not winner:
            return
        loser = next(seat for seat, name in self.names.items() if name != winner)
        last = self.steps[-1]["turn"]
        if any(s["kind"] == "block" and s["player"] == loser and s["turn"] == last for s in self.steps):
            return
        attacks = [s for s in self.steps if s["kind"] == "attack" and s["player"] == loser and s["turn"] < last]
        if attacks:
            s = attacks[-1]
            sent = ", ".join(a["attacker"].split("#")[0] for a in s.get("choice") or []) or "nothing"
            flag(s, "before_the_lethal_turn", 2,
                 f"{self.names[loser]}'s last attack (with {sent}) before losing on turn {last} "
                 f"with no creature able to block.")

    def land_drops(self):
        """The active player ended a turn holding a land without playing one."""
        by_turn = {}
        for s in self.steps:
            if s["kind"] == "priority" and s.get("board") and s["player"] == s["board"]["active"]:
                by_turn.setdefault(s["turn"], []).append(s)
        for turn, steps in by_turn.items():
            could = [s for s in steps if any(o.get("do") == "play_land" for o in s.get("options") or [])]
            played = any((s.get("choice") or {}).get("do") == "play_land" for s in steps if isinstance(s.get("choice"), dict))
            if could and not played:
                lands = sorted({o["card"] for o in could[-1]["options"] if o.get("do") == "play_land"})
                flag(could[-1], "missed_land_drop", 3, f"Ended the turn without playing a land while holding {', '.join(lands)}.")

    def main_two(self):
        """Passed the last main phase with a sorcery-speed spell it could cast."""
        for s in self.steps:
            if (s["kind"] != "priority" or s["phase"] != "MAIN2" or s.get("choice") != "pass"
                    or not s.get("board") or s["player"] != s["board"]["active"]
                    or (s.get("context") or {}).get("stack")):
                continue
            spells = sorted({o["card"] for o in s.get("options") or []
                             if o.get("do") == "cast" and not o.get("instant_speed")})
            if spells:
                flag(s, "unspent_mana", 1, f"Passed the turn able to cast {', '.join(spells)}.")


def mulligans(games):
    """Hands kept or mulliganed against what strong players do (the mulligan model)."""
    import mulligan

    model, fz = mulligan.load(), mulligan.Featurizer()
    for g in games:
        for s in g.steps:
            if s["kind"] != "mulligan" or not s.get("board"):
                continue
            hand = [c["name"] for c in g.player(s["board"], s["player"])["hand"]]
            ctx = s.get("context") or {}
            x = fz.features(hand, g.decks[s["player"]], bool(ctx.get("on_play")), ctx.get("mulligans") or 0)
            p = float(mulligan.keep_probability(model, [x])[0])
            s["keep_probability"] = round(p, 3)
            kept = s.get("choice") is True
            if kept and p < 0.35:
                flag(s, "mulligan_model", 2, f"Kept a hand that strong players keep only {p:.0%} of the time.")
            elif not kept and p > 0.65:
                flag(s, "mulligan_model", 2, f"Mulliganed a hand that strong players keep {p:.0%} of the time.")
            elif kept and p < 0.5:
                flag(s, "mulligan_model", 1, f"A close keep: strong players keep hands like this {p:.0%} of the time.")


def main(paths):
    cards = Cards()
    paths = [Path(p) for p in paths] or sorted(p for p in GAMES.glob("*.json") if p.name != "index.json")
    docs = {p: json.loads(p.read_text()) for p in paths}
    games = {p: Game(d, cards) for p, d in docs.items()}
    counts = {d["id"]: g.run() for d, g in ((docs[p], games[p]) for p in paths)}
    mulligans(games.values())
    for p, d in docs.items():
        counts[d["id"]] = sum(1 for s in d["steps"] if s.get("review"))
        p.write_text(json.dumps(d, separators=(",", ":")))
        by = {}
        for s in d["steps"]:
            for r in s.get("review", []):
                by[r["code"]] = by.get(r["code"], 0) + 1
        print(f"{d['id']}: {counts[d['id']]} of {len(d['steps'])} decisions flagged {by}")

    index = GAMES / "index.json"
    if index.exists():
        entries = json.loads(index.read_text())
        for e in entries:
            if e["id"] in counts:
                e["flags"] = counts[e["id"]]
        index.write_text(json.dumps(entries))


if __name__ == "__main__":
    main(sys.argv[1:])
