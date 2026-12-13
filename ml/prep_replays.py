"""Strong players' 17Lands replays as readable per-turn records: the start of
rebuilding games decision by decision (see the per-priority reconstruction).

    uv run python prep_replays.py BLB [--min-wr 0.58] [--min-games 50] [--limit N]

Writes data/17lands/processed/replays.<set>.jsonl.gz, one game per line:

    {draft_id, match, game, on_play, won, turns, mulligans, opp_mulligans,
     main, splash, opp_colors, rank, deck: {name: n}, opening_hand: [names], candidate_hands: [[names]],
     timeline: [{"turn": 1, "player": "user"|"oppo", <field>: ...}, ...]}

`timeline` is in play order (who went first follows `on_play`). Each entry is
one player's turn; its fields are 17Lands' per-turn columns with the
`<side>_turn_<n>_` prefix dropped, card ids turned into names, ability ids
into rules text, counts into numbers. Field names keep 17Lands' perspective:
`user_*` / `oppo_*` say whose cards or stats they are, whichever player's turn
it is (e.g. `user_instants_sorceries_cast` on an oppo turn are the user's
instant-speed plays during the opponent's turn).

Card ids come from data/17lands/cards.csv and abilities.csv (downloaded with
`mix mtg.seventeen_lands --kinds replay`).
"""

import argparse
import csv
import gzip
import json
import re
import sys
import time
from collections import defaultdict
from pathlib import Path

DATA = Path(__file__).resolve().parent.parent / "data" / "17lands"
OUT = DATA / "processed"
TURN = re.compile(r"^(user|oppo)_turn_(\d+)_(.+)$")
# Per-turn fields that are counts, not card-id lists.
COUNT_FIELDS = re.compile(r"(_mana_spent|_damage_taken|_life|eot_oppo_cards_in_hand|cards_drawn_or_tutored)$")


def number(v):
    if v == "":
        return None
    f = float(v)
    return int(f) if f.is_integer() else f


def load_lookups():
    cards = {int(r["id"]): r["name"] for r in csv.DictReader(open(DATA / "cards.csv"))}
    abilities = {int(r["id"]): r["text"] for r in csv.DictReader(open(DATA / "abilities.csv"))}
    return cards, abilities


def strong_decks(code, min_wr, min_games):
    """{(draft_id, build_index): {name: n}} for strong players' builds."""
    csv.field_size_limit(sys.maxsize)
    decks = {}
    with gzip.open(DATA / f"game_data_public.{code}.PremierDraft.csv.gz", "rt", newline="") as h:
        rows = csv.reader(h)
        header = next(rows)
        col = {c: i for i, c in enumerate(header)}
        deck_cols = [(i, c[5:]) for i, c in enumerate(header) if c.startswith("deck_")]
        for row in rows:
            key = (row[col["draft_id"]], row[col["build_index"]])
            if key in decks:
                continue
            try:
                if float(row[col["user_game_win_rate_bucket"]] or 0) < min_wr:
                    continue
                if int(float(row[col["user_n_games_bucket"]] or 0)) < min_games:
                    continue
            except ValueError:
                continue
            decks[key] = {name: int(float(row[i])) for i, name in deck_cols if row[i] not in ("", "0", "0.0")}
    return decks


def prep(code, min_wr, min_games, limit):
    cards, abilities = load_lookups()
    decks = strong_decks(code, min_wr, min_games)
    unknown = defaultdict(int)

    def names(v, table):
        out = []
        for t in v.split("|"):
            if t:
                i = int(float(t))
                name = table.get(i)
                if name is None:
                    unknown[i] += 1
                    name = f"#{i}"
                out.append(name)
        return out

    out_path = OUT / f"replays.{code}.jsonl.gz"
    OUT.mkdir(parents=True, exist_ok=True)
    kept = total = 0
    with gzip.open(DATA / f"replay_data_public.{code}.PremierDraft.csv.gz", "rt", newline="") as h, \
            gzip.open(out_path, "wt") as out:
        rows = csv.reader(h)
        header = next(rows)
        col = {c: i for i, c in enumerate(header)}
        turn_cols = defaultdict(list)  # (side, turn) -> [(index, field)]
        for i, c in enumerate(header):
            m = TURN.match(c)
            if m:
                turn_cols[(m.group(1), int(m.group(2)))].append((i, m.group(3)))

        for row in rows:
            total += 1
            deck = decks.get((row[col["draft_id"]], row[col["build_index"]]))
            if deck is None:
                continue
            on_play = row[col["on_play"]] in ("True", "true", "1")
            n_turns = int(float(row[col["num_turns"]] or 0))
            order = ["user", "oppo"] if on_play else ["oppo", "user"]
            timeline = []
            for t in range(1, n_turns + 1):
                for side in order:
                    entry = {"turn": t, "player": side}
                    any_data = False
                    for i, field in turn_cols.get((side, t), []):
                        v = row[i]
                        if v == "":
                            continue
                        any_data = True
                        if COUNT_FIELDS.search(field):
                            entry[field] = number(v)
                        elif field.endswith("abilities"):
                            entry[field] = names(v, abilities)
                        else:
                            entry[field] = names(v, cards)
                    if any_data:
                        timeline.append(entry)
            record = {
                "draft_id": row[col["draft_id"]],
                "match": int(float(row[col["match_number"]] or 0)),
                "game": int(float(row[col["game_number"]] or 0)),
                "on_play": on_play,
                "won": row[col["won"]] in ("True", "true", "1"),
                "turns": n_turns,
                "mulligans": number(row[col["num_mulligans"]]),
                "opp_mulligans": number(row[col["opp_num_mulligans"]]),
                "main": row[col["main_colors"]],
                "splash": row[col["splash_colors"]],
                "opp_colors": row[col["opp_colors"]],
                "rank": row[col["rank"]],
                "deck": deck,
                "opening_hand": names(row[col["opening_hand"]], cards),
                # the 7-card hands offered, in order: every one but the last was mulliganed
                "candidate_hands": [names(row[col[f"candidate_hand_{k}"]], cards)
                                    for k in range(1, 8) if row[col[f"candidate_hand_{k}"]]],
                "timeline": timeline,
            }
            out.write(json.dumps(record) + "\n")
            kept += 1
            if limit and kept >= limit:
                break
    return kept, total, unknown, out_path


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("sets", nargs="+")
    ap.add_argument("--min-wr", type=float, default=0.58)
    ap.add_argument("--min-games", type=int, default=50)
    ap.add_argument("--limit", type=int, default=0, help="stop after this many games (0: all)")
    a = ap.parse_args()
    for code in a.sets:
        started = time.time()
        kept, total, unknown, path = prep(code, a.min_wr, a.min_games, a.limit)
        top = sorted(unknown.items(), key=lambda kv: -kv[1])[:5]
        print(f"{code}: {kept:,} strong-player games of {total:,} read -> {path.relative_to(DATA.parent.parent)} "
              f"in {time.time() - started:.0f}s; unknown ids {sum(unknown.values()):,} (top {top})", flush=True)


if __name__ == "__main__":
    main()
