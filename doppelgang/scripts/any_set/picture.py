#!/usr/bin/env python3
"""OUR picture of a set, from our own games alone (written before anybody looks at 17lands):
picture.py TITLE SETFILE OUT(.md/.json) RAW-FOLDER...   The first folder (free drafts) gives decks and colours; all give cards.
Cards: games won with the card in the opening hand or drawn, pulled towards its rarity's average as far as chance explains it."""
import json, glob, sys, math, itertools, collections, statistics as st
title, setfile, out, *raws = sys.argv[1:]
# Rarity by the sheet a card is printed on; among rares the ones printed half as often are mythics.
sheets = collections.defaultdict(dict); name = None
for line in open(setfile):
    p = line.rstrip('\n').split('|')
    if p[0] == 'sheet': name = p[1]
    elif p[0] == 'card' and name: sheets[name][p[1]] = float(p[2])
rarity = {}
for c in sheets['common']: rarity[c] = 'common'
for c in sheets['uncommon']: rarity.setdefault(c, 'uncommon')
top = max(sheets['rareMythic'].values(), default=1)
for c, w in sheets['rareMythic'].items(): rarity.setdefault(c, 'rare' if w > .75 * top else 'mythic')
meta = json.load(open(raws[0] + '/meta.json')); types, labels = meta['colours'], meta['labels']
pair = lambda s: ''.join(c for c in 'WUBRG' if c in (s or ''))
decks = collections.defaultdict(list); pairs = collections.defaultdict(list); colours = collections.defaultdict(list)
seen = collections.defaultdict(list); pick = collections.defaultdict(list)
for i, raw in enumerate(raws):
    for f in sorted(glob.glob(raw + '/pods_*.jsonl')):
        for line in open(f):
            p = json.loads(line)
            if 'error' in p: continue
            won = collections.defaultdict(list); held = collections.defaultdict(lambda: [0, 0])
            for g in p['games']:
                if 'bad' in g: continue
                for k, j in (('a', 0), ('b', 1)):
                    side = g['sides'][j]; s = str(g[k]); won[s].append(side['won'])
                    for c in set(side['oh'] or []) | set(side['drawn'] or []): h = held[s, c]; h[0] += 1; h[1] += side['won']
            for (s, c), h in held.items(): seen[c].append(h)
            if i == 0:
                for s, d in p['picks'].items():
                    for c, n in zip(d['pool'], d['pick_no']): pick[c].append(n)
                for s, x in won.items():
                    t = p['seats'][s]; m = st.mean(x); k = pair(types.get(t)); decks[t].append(m); pairs[k].append(m)
                    for c in k: colours[c].append(m)
def rate(x): return dict(won=round(100 * st.mean(x), 1), half=round(196 * st.stdev(x) / len(x) ** .5, 1) if len(x) > 2 else None, decks=len(x))
def ranked(d): r = {k: rate(x) for k, x in d.items() if k}; return dict(sorted(r.items(), key=lambda q: -q[1]['won']))
# A card: ratio over seats; a seat is one witness (its games share a deck).
raw_cards = {}
for c, hs in seen.items():
    if c not in rarity or len(hs) < 8: continue
    n = sum(h[0] for h in hs); r = sum(h[1] for h in hs) / n
    var = sum((h[1] - r * h[0]) ** 2 for h in hs) / n ** 2 * len(hs) / (len(hs) - 1); raw_cards[c] = (r, max(var, .25 / n), n, len(hs))
# How far cards of one rarity truly differ: one number for all rarities, the likeliest (each rarity alone has too few cards to tell).
groups = {g: {c: v for c, v in raw_cards.items() if rarity[c] == g} for g in ('common', 'uncommon', 'rare', 'mythic')}
def centre(g, t): return sum(v[0] / (t + v[1]) for v in g.values()) / sum(1 / (t + v[1]) for v in g.values())
def unlikely(t): return sum(math.log(t + v[1]) + (v[0] - m) ** 2 / (t + v[1]) for g in groups.values() if g for m in [centre(g, t)] for v in g.values())
true = min(((i / 1000) ** 2 for i in range(5, 151)), key=unlikely); cards = {}
for group, g in groups.items():
    if not g: continue
    mean = centre(g, true)
    for c, (r, var, n, k) in g.items():
        w = true / (true + var)
        cards[c] = dict(rarity=group, won=round(100 * r, 1), fair=round(100 * (mean + w * (r - mean)), 1), half=round(196 * (w * var) ** .5, 1), games=n, decks=k,
                        pick=round(st.mean(pick[c]), 1) if pick[c] else None)
res = dict(title=title, decks=ranked(decks), pairs=ranked(pairs), colours=ranked(colours), cards=cards, labels=labels)
json.dump(res, open(out + '.json', 'w'), indent=1)
L = [f'# {title}: what our games say about the set', '', 'From our own drafts and games only.', '']
def table(head, rows): L.extend(['| ' + ' | '.join(head) + ' |', '|' + '---|' * len(head)] + ['| ' + ' | '.join(map(str, r)) + ' |' for r in rows] + [''])
pm = lambda h: 'n/a' if h is None else f'+-{h}'
for head, d, nm in (('Colours', res['colours'], str), ('Colour pairs', res['pairs'], str), ('Archetypes', res['decks'], lambda k: labels.get(k, k))):
    L += [f'## {head}, best first', '']; table(['', 'Won', '', 'Decks'], [(nm(k), f"{v['won']}%", pm(v['half']), v['decks']) for k, v in d.items()])
L += ['"Fair" is the share won after allowing for chance; the lists are in its order.', '']
def lst(head, groups, n, worst=False):
    s = sorted((c for c in cards if cards[c]['rarity'] in groups), key=lambda c: cards[c]['fair'] * (1 if worst else -1))[:n]
    L.extend([f'## {head}', '']); table(['Card', 'Rarity', 'Fair', '', 'Won', 'Games', 'Average pick'],
        [(c, v['rarity'], f"{v['fair']}%", pm(v['half']), f"{v['won']}%", v['games'], v['pick']) for c in s for v in [cards[c]]])
lst('Best commons', ['common'], 15); lst('Best uncommons', ['uncommon'], 15); lst('Bombs: best rares and mythics', ['rare', 'mythic'], 20)
lst('Worst commons', ['common'], 10, True); lst('Worst uncommons', ['uncommon'], 10, True); lst('Worst rares and mythics', ['rare', 'mythic'], 10, True)
missing = sorted(c for c in rarity if c not in cards)
L += [f'Too rarely played to judge ({len(missing)}): ' + ', '.join(missing), '']
open(out + '.md', 'w').write('\n'.join(L))
