#!/usr/bin/env python3
"""Writes lib/doppelgang/oracle/vocabulary.ex: every subtype (with its plural and kind) and
every counter kind printed on a card, as literal atoms, for Doppelgang.Oracle.Words.

    python3 scripts/vocabulary.py [FORGE_TYPE_LISTS] [SCRYFALL_ORACLE_CARDS_JSON]

Subtypes come from Forge's res/lists/TypeLists.txt (the comprehensive rules' lists, 205.3,
with plurals), and creature types newer than it from Scryfall's type lines; counter kinds from Scryfall's oracle text ("a quest counter", "two oil
counters"). Run it again after a new set to pick up its words.
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FORGE = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/sandbox/forge/res/lists/TypeLists.txt")
SCRYFALL = sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, "../../data/scryfall/oracle_cards.json")
OUT = os.path.join(HERE, "../lib/doppelgang/oracle/vocabulary.ex")

KINDS = {
    "BasicTypes": "land", "LandTypes": "land", "CreatureTypes": "creature",
    "SpellTypes": "spell", "EnchantmentTypes": "enchantment", "ArtifactTypes": "artifact",
    "WalkerTypes": "planeswalker", "BattleTypes": "battle",
}

# Words before "counter" that aren't kinds of counter.
NOT_COUNTERS = {"additional", "more", "fewer", "that", "those", "each", "any", "kind",
                "different", "single", "other", "of", "one", "two", "five", "x", "same", "many",
                "such", "their", "its", "your", "another", "new", "total", "the", "a", "an",
                "and", "or", "no", "don't"}

NUMBER = (r"(?:a|an|one|two|three|four|five|six|seven|eight|nine|ten|x|that many|\d+|"
          r"additional|those|each|any|no|the|its|of|with|more|fewer|put)")


def atom(word):
    return ":" + word if re.fullmatch(r"[a-z_][a-z0-9_]*", word) else ':"%s"' % word


# Words on creature type lines that aren't creature types: pieces of two-word types ("Time
# Lord") and joke cards' type lines.
NOT_SUBTYPES = {"of", "the", "you", "time", "lord", "head", "proper", "elves"}


def subtypes(cards):
    kind, found = None, {}
    for line in open(FORGE, encoding="utf-8"):
        line = line.strip()
        if not line:
            continue
        if line.startswith("["):
            kind = KINDS.get(line[1:-1])
            continue
        singular, _, plural = line.partition(":")
        singular, plural = singular.lower(), (plural or singular).lower()
        # The lexer reads one word at a time: "Time Lord" isn't readable as a subtype yet.
        if kind and " " not in singular and singular not in found:
            found[singular] = (plural, kind)
    # Creature types newer than Forge's list: words only ever on creature type lines.
    creature, other = set(), set()
    for card in cards:
        if card.get("layout") in SKIP:
            continue
        for face in card["type_line"].split(" // "):
            if "\u2014" not in face:
                continue
            main, sub = face.split("\u2014", 1)
            words = {w.lower() for w in sub.split()}
            (creature if re.search(r"Creature|Kindred|Tribal", main) else other).update(words)
    for word in creature - other - NOT_SUBTYPES - set(found):
        if re.fullmatch(r"[a-z][a-z'\-]*", word):
            found[word] = (word, "creature")
    return sorted(found.items())


SKIP = ("token", "double_faced_token", "emblem", "art_series", "vanguard", "scheme", "planar")


def counters(cards):
    found = set()
    pattern = re.compile(r"\b" + NUMBER + r" ([a-z][a-z'\-]*(?: strike)?) counters?\b")
    for card in cards:
        if card.get("layout") in SKIP:
            continue
        text = re.sub(r"\([^)]*\)", "", (card.get("oracle_text") or "").lower())
        found.update(m.group(1) for m in pattern.finditer(text))
    return sorted(found - NOT_COUNTERS)


def main():
    cards = json.load(open(SCRYFALL, encoding="utf-8"))
    types = subtypes(cards)
    kinds = counters(cards)
    lines = [
        "defmodule Doppelgang.Oracle.Vocabulary do",
        '  @moduledoc """',
        "  Every subtype (205.3) and every kind of counter printed on a card, written by",
        "  `scripts/vocabulary.py` from Forge's type lists and Scryfall's oracle text: run the",
        "  script rather than editing this. `Doppelgang.Oracle.Words` decides which of them the",
        "  parser reads.",
        '  """',
        "",
        '  @doc "Subtypes: `{word, atom, plural, kind}`, kind the card type it belongs to."',
        "  def subtypes do",
        "    [",
    ]
    lines += ['      {"%s", %s, "%s", :%s},' % (w, atom(w), p, k) for w, (p, k) in types]
    lines[-1] = lines[-1].rstrip(",")
    lines += ["    ]", "  end", "", '  @doc "Kinds of counter: `{word, atom}`."', "  def counters do", "    ["]
    lines += ['      {"%s", %s},' % (w, atom(w.replace(" ", "_"))) for w in kinds]
    lines[-1] = lines[-1].rstrip(",")
    lines += ["    ]", "  end", "end", ""]
    with open(OUT, "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
    print("%d subtypes, %d counter kinds -> %s" % (len(types), len(kinds), os.path.relpath(OUT)))


if __name__ == "__main__":
    main()
