"""What Forge's card scripts say about a card: features for predicting where
Forge's AI misplays it (forge_bias.py).

Forge's AI is organised by effect type (one AI class per ApiType: DealDamage,
Pump, Dig, ...) and patched with per-card hints (AI:RemoveDeck, SVar:PlayMain1,
AILogic$ ...). So the effect types a card uses, and whether it carries hints,
are natural predictors of how well Forge plays it.

    script_features()  ->  {card name: {"flags": {...}, "api": set(...)}}

Reads Forge's cardsfolder.zip (read-only); cached in data/forge_scripts.json.
"""

import json
import re
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ZIP = Path.home() / "sandbox" / "forge" / "res" / "cardsfolder" / "cardsfolder.zip"
CACHE = ROOT / "data" / "forge_scripts.json"

AI_SVARS = ("PlayMain1", "AIPreference", "NeedsToPlay", "NeedsToPlayVar", "AttachAILogic",
            "AttachAITgts", "AIPriorityModifier", "NonStackingEffect", "HasAttackEffect", "HasCombatEffect")


def parse(text):
    lines = text.splitlines()
    names = [l[5:].strip() for l in lines if l.startswith("Name:")]
    cost = next((l[9:].strip() for l in lines if l.startswith("ManaCost:")), "")
    api = set()
    for m in re.finditer(r"\b(SP|AB|DB)\$\s*([A-Za-z]+)", text):
        api.add(f"{m.group(1)}:{m.group(2)}")
        api.add(f"any:{m.group(2)}")
    for l in lines:
        if l.startswith("T:"):
            m = re.search(r"Mode\$\s*([A-Za-z]+)", l)
            if m:
                api.add(f"trigger:{m.group(1)}")
        elif l.startswith("S:"):
            m = re.search(r"Mode\$\s*([A-Za-z]+)", l)
            if m:
                api.add(f"static:{m.group(1)}")
        elif l.startswith("K:"):
            api.add("keyword:" + l[2:].split(":")[0].strip())
        elif l.startswith("R:"):
            api.add("replacement")
    flags = {
        "remove_all": float("AI:RemoveDeck:All" in text),
        "remove_random": float("AI:RemoveDeck:Random" in text),
        "x_cost": float(bool(re.search(r"(^|\s)X(\s|$)", cost))),
        "x_paid": float("Count$xPaid" in text),
        "ai_logic": float(len(re.findall(r"AILogic\$", text))),
        "ai_svars": float(sum(bool(re.search(rf"^SVar:{s}:", text, re.M)) for s in AI_SVARS)),
        "spells": float(len(re.findall(r"^A:SP\$", text, re.M))),
        "activated": float(len(re.findall(r"^A:AB\$", text, re.M))),
        "triggers": float(sum(l.startswith("T:") for l in lines)),
        "statics": float(sum(l.startswith("S:") for l in lines)),
        "sub_abilities": float(len(re.findall(r"\bDB\$", text))),
        "faces": float(len(names)),
    }
    return names, flags, api


def script_features(refresh=False):
    if CACHE.exists() and not refresh:
        raw = json.loads(CACHE.read_text())
        return {k: {"flags": v["flags"], "api": set(v["api"])} for k, v in raw.items()}
    out = {}
    with zipfile.ZipFile(ZIP) as z:
        for n in z.namelist():
            if not n.endswith(".txt"):
                continue
            names, flags, api = parse(z.read(n).decode("utf-8", errors="ignore"))
            if not names:
                continue
            entry = {"flags": flags, "api": api}
            keys = {names[0]}
            if len(names) == 2:
                keys.add(" // ".join(names))
            for k in keys:
                out.setdefault(k, entry)
    CACHE.write_text(json.dumps({k: {"flags": v["flags"], "api": sorted(v["api"])} for k, v in out.items()}))
    return out


def lookup(features, name):
    """By full name, then front face ("A // B" -> "A")."""
    return features.get(name) or features.get(name.split(" // ")[0])


if __name__ == "__main__":
    f = script_features(refresh=True)
    print(f"{len(f):,} names")
    for n in ("Rolling Thunder", "Stargaze", "Lightning Bolt"):
        print(n, lookup(f, n))
