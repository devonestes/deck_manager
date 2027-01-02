#!/usr/bin/env python3
"""Lines whose words and terms disagree about who or what is meant: "it", "that creature", "its power".

    python3 scripts/check_refs.py LINES.tsv          # how many lines each rule has
    python3 scripts/check_refs.py LINES.tsv RULE     # those lines

LINES.tsv is made by check_lines.exs. A rule's lines are to be read: most are right (a legendary
creature called by its first name, a token with an ability of its own), some aren't."""
import re, sys

THIS = r"~|\b[Tt]his (creature|artifact|enchantment|land|vehicle|aura|equipment|permanent|spacecraft|token|card|saga|siege|mount|spell|planeswalker|class|room|battle)\b"
GENDER = r"\b(him|her|he|she)\b"
quoted = lambda t: re.sub(r'"[^"]*"', " Q ", t)

def split(t):
    "The event or cost, and the effect."
    m = re.match(r"^(?:[^.\"]*? — )?((?:When|Whenever|At) .*?), (?!(?:or|and)\b)", t)
    if m: return m[1], t[m.end():]
    m = re.match(r"^([^.]{0,200}?): ", t)
    return (m[1], t[m.end():]) if m else ("", t)

def short_names(t, names):
    "Cards called by a part of their name."
    for n in names:
        first = re.split(r",| of the | of | the ", n)[0].strip()
        for c in {first, first.split(" ")[0], first.split(" ")[-1]}:
            if len(c) > 2 and c[0].isupper() and not re.match(r"(The|When\w*|This|That|Target|Creature|Create|Put|You|Each|All|Return|Draw|Exile|Destroy|Sacrifice|Token|Artifact)$", c):
                t = re.sub(rf"\b{re.escape(c)}\b", "~", t)
    return t

RULES = {}
def rule(f): RULES[f.__name__] = f; return f

@rule
def source_unsaid(t, m, h, e):
    "The source is acted on, but only a target or what triggered the ability was spoken of."
    m = re.sub(r"\{:delayed.*|grant_abilities.*|abilities: %\{.*|cost: \[.*?\], ", "", m)
    if not re.search(r":source\b", m) or re.search(THIS, e) or re.search(GENDER, e): return
    about_source = re.search(THIS, h) and re.search(r"fight|sacrifice it|counters? (from|on) it|block|it (gets|gains|explores|deals)|tap it", e)
    return (h == "" or "target" in e or not re.search(THIS, h)) and not about_source

@rule
def source_unused(t, m, h, e):
    "The effect names the source, its terms don't (damage is the source's without saying so)."
    e = re.sub(rf"({THIS}) deals?\b.*", "", e)
    e = re.sub(rf"(other than|until|while|as long as|for as long as|under|exiled with|cast|named) ({THIS})", "", e)
    return h and re.search(THIS, e) and "token" not in e and not re.search(r"source|this_|transform|:this|:self\b|:attach", m.split("effects:", 1)[-1])

@rule
def own_power(t, m, h, e):
    return re.search(r"(this creature|~)'s (power|toughness)", t) and re.search(r":(power|toughness|measure, :power|measure, :toughness), (:subject|\d)", m)

@rule
def power_of_another(t, m, h, e):
    return re.search(r"\b(that \w+'s|its|their) (power|toughness|mana value)", e) and re.search(r"source_(power|toughness|mana)|:measure, :\w+, :source\b", m) and not re.search(THIS, e) and not re.search(THIS, h)

@rule
def if_it_had(t, m, h, e):
    return re.search(r"[Ww]henever (a|an|another|one or more)\b.*\bif (it|that creature|they) (had|has|have|was|were|is)\b", t) and re.search(r"condition: (\{:not, )?\{:(counters_at_least|source)", m) and not re.search(r"on this|~", t.split(" if ")[-1])

@rule
def control_of_it(t, m, h, e): return re.search(r"take_control, (\d), \1\b", m)

@rule
def another_target(t, m, h, e):
    "\"Another target\" after a target is another than that one (115.3)."
    first = re.search(r"\btarget\b", e)
    second = re.search(r"\b(another|other) target", e[first.end():]) if first else None
    return second and not re.search(r":related, :\w+|:other,|reflexive|TG", m) and len(re.findall(r":another", m.split("effects:")[0] + m.split("targets: ")[-1])) > 0

@rule
def delayed_then(t, m, h, e):
    "What follows a delayed ability's sentence and is about what triggers it."
    return re.search(r"[Ww]henever [^.]*this turn, [^.]*\. (It|That|They|Those) ", t) and re.search(r"\}, :you\}, \{:(grant|pump|tap|untap|put_counters|become)", m)

@rule
def players(t, m, h, e):
    "Someone else does it, by the words; nobody else, by the terms."
    return re.search(r"(that player|that creature's controller|its controller|its owner|each player|each opponent|target player|target opponent|an opponent) (may )?(draw|create|discard|mill|lose|gain|sacrifice|reveal|search|put|exile|return)s?\b", t) and not re.search(r"player|opponent|subject|controller|owner|\b[0123]\b|event|:each|chosen", m)

def main():
    hits = {n: [] for n in RULES}
    for l in open(sys.argv[1]):
        line, terms, cards = l.rstrip("\n").split("\t")
        if terms.startswith("ERR"): continue
        names = [c.rsplit(" [", 1)[0] for c in cards.split("; ")]
        m = re.sub(r'(, )?text: "(?:[^"\\]|\\.)*"', "", terms.split(" TOK ")[0])
        t = quoted(line); t = short_names(t, names) if len(names) < 3 else t
        h, e = split(t)
        for n, f in RULES.items():
            if f(t, m, h, e): hits[n].append(f"{line}\n    {m[:500]}  [{cards[:60]}]")
    if len(sys.argv) > 2: print("\n".join(hits[sys.argv[2]]))
    else:
        for n in RULES: print(f"{len(hits[n]):5} {n}")

main()
