"""Card features: what a card *is*, never which card it is.

The pick model sees cards only through these features (mana cost, colors,
types, stats, keywords, rules-text words), so what it learns from 17Lands
retail sets carries over to cube cards it has never seen. Deliberately left
out: name, set and popularity ranks. Rarity is optional: in retail sets it
predicts picks strongly (rare bombs go first), so a model trained without it
learns "looks like a rare" from the text instead. Trained *with* rarity and
then scored with every card set to common, the other features learn quality
within a rarity, which is the comparison a pauper cube needs.

The vocabularies (keywords, type words, text n-grams) are fitted once on all
of Scryfall and saved with the model, so a card's features are the same at
training and inference time.
"""

import json
import re
from collections import Counter
from pathlib import Path

import numpy as np

SCRYFALL = Path(__file__).resolve().parent.parent / "data" / "scryfall" / "oracle_cards.json"
COLORS = "WUBRG"
# Positions of color information in a feature row (see Featurizer.__call__):
# colored pips (W..G, /3), card colors (W..G) and mana produced (W..G).
PIP_COLS = slice(1, 6)
COLOR_COLS = slice(9, 14)
PRODUCES_COLS = slice(21, 26)

RARITIES = {"common": 0, "uncommon": 1, "rare": 2, "mythic": 3}
LAYOUTS = ["transform", "modal_dfc", "adventure", "split", "saga", "class", "prepare", "flip", "case"]


def load_scryfall(path=SCRYFALL):
    """Scryfall oracle cards keyed by full name and by front-face name."""
    cards = json.loads(Path(path).read_text())
    by_name = {}
    for c in cards:
        by_name.setdefault(c["name"], c)
        by_name.setdefault(c["name"].split(" // ")[0], c)
    return by_name


def faces(card):
    return card.get("card_faces") or [card]


def front(card, key, default=None):
    return card.get(key) or faces(card)[0].get(key) or default


def rules_text(card):
    """All faces' rules text, reminder text removed, self-references as '~'."""
    names = {card["name"]} | {f.get("name", "") for f in faces(card)}
    names |= {n.split(",")[0] for n in names if "," in n}
    text = "\n".join(f.get("oracle_text", "") for f in faces(card)) or card.get("oracle_text", "")
    for n in sorted(filter(None, names), key=len, reverse=True):
        text = text.replace(n, "~")
    return re.sub(r"\([^)]*\)", "", text).lower()


def effective_cmc(card):
    """Mana value as usually paid: delve, affinity, improvise, convoke and
    "costs {1} less for each ..." cards are cast for much less than printed,
    and a channel ability is a cheap way to use the card. Rough on purpose."""
    cmc = card.get("cmc", 0.0)
    text = rules_text(card)
    colored = len(re.findall(r"\{[wubrg](?:/[wubrgp])?\}", (front(card, "mana_cost") or "").lower()))
    floor = max(colored, 1)
    if re.search(r"^(delve|affinity for|improvise|convoke)", text, re.M) or "less to cast for each" in text:
        cmc = max(floor, cmc - (4 if "delve" in text else 3))
    m = re.search(r"channel — ((?:\{[^}]+\})+)", text)
    if m:
        cmc = min(cmc, sum(int(s) if s.isdigit() else 1 for s in re.findall(r"\{([^}]+)\}", m.group(1))))
    return float(cmc)


TOKEN = re.compile(r"\{[^}]+\}|[+\-]?[\dx*]+/[+\-]?[\dx*]+|[a-z~']+|\d+")


def text_ngrams(card):
    grams = set()
    for line in rules_text(card).split("\n"):
        toks = TOKEN.findall(line)
        grams.update(toks)
        grams.update(f"{a} {b}" for a, b in zip(toks, toks[1:]))
    return grams


def type_words(card):
    line = front(card, "type_line", "").lower().replace("—", " ")
    return set(line.split())


def pips(cost):
    """Colored pip counts (hybrid counts half to each side), generic, X, colorless."""
    counts = dict.fromkeys(COLORS, 0.0)
    generic = x = colorless = 0
    for sym in re.findall(r"\{([^}]+)\}", cost or ""):
        parts = [p for p in sym.split("/") if p != "P"]
        if sym.isdigit():
            generic += int(sym)
        elif sym == "X":
            x += 1
        elif sym == "C":
            colorless += 1
        else:
            colored = [p for p in parts if p in COLORS]
            for p in colored:
                counts[p] += 1 / len(colored)
    return [counts[c] for c in COLORS] + [generic, x, colorless]


def produces(card):
    """Colors of mana the card can add (lands, dorks, rocks, treasure)."""
    text = rules_text(card)
    out = [0.0] * 6
    if re.search(r"mana of any (one )?(color|type)|treasure token|search your library for [^.]*basic land", text):
        return [1.0] * 5 + [0.0]
    for line in text.split("\n"):
        if "add " in line:
            for i, c in enumerate(COLORS):
                if "{" + c.lower() + "}" in line:
                    out[i] = 1.0
            if "{c}" in line:
                out[5] = 1.0
    if "land" in type_words(card):
        for i, c in enumerate(COLORS):
            if c in card.get("color_identity", []):
                out[i] = 1.0
    return out


def stat(v):
    try:
        return min(float(v), 10.0) / 10.0, 0.0
    except (TypeError, ValueError):
        return (0.0, 1.0) if v is not None else (0.0, 0.0)


class Featurizer:
    """Fitted vocabularies + `__call__(card) -> np.ndarray`."""

    def __init__(self, keywords, types, grams, rarity=False):
        self.keywords = {k: i for i, k in enumerate(keywords)}
        self.types = {t: i for i, t in enumerate(types)}
        self.grams = {g: i for i, g in enumerate(grams)}
        self.rarity = rarity
        self.rarity_override = None  # e.g. "common" when scoring a pauper cube
        self.dim = 32 + len(LAYOUTS) + len(keywords) + len(types) + len(grams) + (len(RARITIES) if rarity else 0)

    @classmethod
    def fit(cls, cards, n_keywords=150, n_types=250, n_grams=4000, min_df=15, rarity=False):
        cards = list({c["name"]: c for c in cards}.values())
        kw = Counter(k for c in cards for k in c.get("keywords", []))
        ty = Counter(t for c in cards for t in type_words(c))
        gr = Counter(g for c in cards for g in text_ngrams(c))

        def top(counter, n):
            return [k for k, df in counter.most_common(n) if df >= min_df]

        return cls(top(kw, n_keywords), top(ty, n_types), top(gr, n_grams), rarity)

    def to_json(self):
        return {"keywords": list(self.keywords), "types": list(self.types), "grams": list(self.grams),
                "rarity": self.rarity}

    @classmethod
    def from_json(cls, d):
        return cls(d["keywords"], d["types"], d["grams"], d.get("rarity", False))

    def __call__(self, card):
        cost = front(card, "mana_cost", "")
        power, power_star = stat(front(card, "power"))
        tough, tough_star = stat(front(card, "toughness"))
        colors = card.get("colors") or [c for f in faces(card) for c in f.get("colors", [])]
        dense = (
            [min(card.get("cmc", 0.0), 10.0) / 10.0]
            + [p / 3.0 for p in pips(cost)]
            + [1.0 if c in colors else 0.0 for c in COLORS]
            + [1.0 if not colors else 0.0, len(set(colors)) / 5.0]
            + [1.0 if c in card.get("color_identity", []) else 0.0 for c in COLORS]
            + produces(card)
            + [power, power_star, tough, tough_star]
            + [1.0 if len(faces(card)) > 1 else 0.0]
            + [1.0 if card.get("layout") == lay else 0.0 for lay in LAYOUTS]
        )
        assert len(dense) == 32 + len(LAYOUTS), len(dense)
        v = np.zeros(self.dim, dtype=np.float32)
        v[: len(dense)] = dense
        off = len(dense)
        for k in card.get("keywords", []):
            if k in self.keywords:
                v[off + self.keywords[k]] = 1.0
        off += len(self.keywords)
        for t in type_words(card):
            if t in self.types:
                v[off + self.types[t]] = 1.0
        off += len(self.types)
        for g in text_ngrams(card):
            if g in self.grams:
                v[off + self.grams[g]] = 1.0
        off += len(self.grams)
        if self.rarity:
            r = self.rarity_override or card.get("rarity", "common")
            v[off + RARITIES.get(r, RARITIES["mythic"])] = 1.0
        return v

    def matrix(self, names, by_name):
        """Feature rows for `names`; unknown names get all zeros."""
        return np.stack([self(by_name[n]) if n in by_name else np.zeros(self.dim, np.float32) for n in names])
