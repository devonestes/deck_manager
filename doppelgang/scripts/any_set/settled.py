#!/usr/bin/env python3
"""Has our picture of the set stopped changing? settled.py NOW EARLIER...   (folders of raw check drafts, the newest first)
Only our own games. Two checks of the same networks differ by chance alone; more than that is what training changed in between.
For colour pairs and for cards: how large the differences are against chance (1 = nothing but chance) and how large a real
change that leaves, in points. Settled (status 0): against each earlier check neither differs by more than chance allows at 1 in 20
AND the drafts were enough to have seen a real change of 2 points between pairs. Else status 1; unreadable input: 2."""
import json, glob, sys, math, itertools, collections, statistics as st
ALL = [a + b for a, b in itertools.combinations('WUBRG', 2)]; SEEN = 2.0
def read(raw):
    types = json.load(open(raw + '/meta.json'))['colours']; pairs = collections.defaultdict(list); cards = collections.defaultdict(list)
    for f in sorted(glob.glob(raw + '/pods_*.jsonl')):
        for line in open(f):
            p = json.loads(line)
            if 'error' in p: continue
            won = collections.defaultdict(list); seen = collections.defaultdict(list)
            for g in p['games']:
                if 'bad' in g: continue
                for k, i in (('a', 0), ('b', 1)):
                    side = g['sides'][i]; s = str(g[k]); won[s].append(side['won'])
                    for c in set(side['oh'] or []) | set(side['drawn'] or []): seen[s, c].append(side['won'])
            for s, x in won.items():
                k = ''.join(c for c in 'WUBRG' if c in (types.get(p['seats'][s]) or ''))
                if k in ALL: pairs[k].append(100 * st.mean(x))
            # A seat of a draft is one witness, for a card as for a pair.
            for (s, c), x in seen.items(): cards[c].append(100 * st.mean(x))
    def stat(d, least): return {k: (st.mean(x), st.variance(x) / len(x), len(x)) for k, x in d.items() if len(x) >= least and st.variance(x) > 0}
    return stat(pairs, 20), stat(cards, 60)
def differ(a, b):
    ks = [k for k in a if k in b]; n = len(ks)
    if n < 3: return None
    d = [a[k][0] - b[k][0] for k in ks]; v = [a[k][1] + b[k][1] for k in ks]; m = sum(x / w for x, w in zip(d, v)) / sum(1 / w for w in v)
    chi = sum((x - m) ** 2 / w for x, w in zip(d, v)) / (n - 1)
    most = (1 - 2 / (9 * (n - 1)) + 1.645 * math.sqrt(2 / (9 * (n - 1)))) ** 3   # the 95% point of chi-square / df (Wilson, Hilferty)
    noise = st.mean(v); real = math.sqrt(max(st.mean((x - m) ** 2 for x in d) - noise, 0))
    return dict(n=n, chi=round(chi, 2), most=round(most, 2), real=round(real, 1), visible=round(math.sqrt(max(most - 1, 0) * noise) * 1.5, 1), same=chi <= most)
try: checks = [read(r) for r in sys.argv[1:]]
except Exception as e: print('unreadable:', repr(e)); sys.exit(2)
ok = len(checks) > 1
for raw, old in zip(sys.argv[2:], checks[1:]):
    for what, a, b in (('pairs', checks[0][0], old[0]), ('cards', checks[0][1], old[1])):
        r = differ(a, b)
        if r is None: print(f'{what} against {raw}: too few'); ok = False; continue
        gone = sorted(set(a) ^ set(b)) if what == 'pairs' else []
        enough = what == 'cards' or r['visible'] <= 2 * SEEN
        print(f"{what} against {raw}: {r['chi']} times chance (at most {r['most']}), real change {r['real']} points, {r['n']} compared" + (f'; only in one: {", ".join(gone)}' if gone else '') + ('' if enough else '; too few drafts to tell'))
        ok = ok and r['same'] and enough and not gone
print('SETTLED' if ok else 'still changing'); sys.exit(0 if ok else 1)
