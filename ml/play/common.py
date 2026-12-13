"""Shared pieces of the play benchmarks: the strong-player replay corpus, card facts, and the harness client."""

import gzip
import json
import random
import sys
from collections import Counter
from pathlib import Path

ML = Path(__file__).resolve().parents[1]
ROOT = ML.parent
sys.path.insert(0, str(ML))
sys.path.insert(0, str(ROOT / "forge_harness"))

import cards as card_features  # noqa: E402
from client import Harness, Pool  # noqa: E402,F401

CORPUS = ROOT / "data" / "17lands" / "processed"
OUT = ROOT / "data" / "play"


def games(code):
    with gzip.open(CORPUS / f"replays.{code}.jsonl.gz", "rt") as f:
        for line in f:
            yield json.loads(line)


class Cards:
    def __init__(self):
        self.oracle = card_features.load_scryfall()

    def get(self, name):
        return self.oracle.get(name)

    def is_land(self, name):
        c = self.oracle.get(name)
        return bool(c) and "Land" in c.get("type_line", "").split("//")[0]

    def keyword(self, name, kw):
        c = self.oracle.get(name)
        return bool(c) and kw in (c.get("keywords") or [])

    def is_aura(self, name):
        c = self.oracle.get(name)
        return bool(c) and "Aura" in c.get("type_line", "")


def library(deck, known, seed=0):
    """The deck minus the cards already seen, in a fixed random order."""
    rest = Counter(deck)
    rest.subtract(Counter(known))
    rest = sorted((+rest).elements())
    random.Random(seed).shuffle(rest)
    return rest


def write_jsonl(path, rows):
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w") as f:
        for r in rows:
            f.write(json.dumps(r) + "\n")


def pct(a, b):
    return f"{100 * a / b:.1f}%" if b else "–"
