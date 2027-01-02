#!/usr/bin/env python3
# Only OUR OWN games: read.py <title> <raw folder> <out.json> [improve/log.md]
# Per colour pair: share of games won, 95% interval (a seat of a draft is one witness), decks; pairs nobody drafted; gap; decks
# clearly or probably behind; what the training's own checks said it gained. Cards: how often picked, when, and games won with it seen.
import json, glob, re, sys, statistics as st, itertools
title, raw, out = sys.argv[1:4]; log = sys.argv[4] if len(sys.argv) > 4 else None
pair = lambda s: ''.join(c for c in 'WUBRG' if c in s)
ALL = [a + b for a, b in itertools.combinations('WUBRG', 2)]
types = json.load(open(raw + '/meta.json'))['colours']
rows = {k: [] for k in ALL}; other = []; by = {}; drafts = bad = games = many = 0; cards = {}
for f in sorted(glob.glob(raw + '/pods_*.jsonl')):
    for line in open(f):
        p = json.loads(line)
        if 'error' in p: bad += 1; print('draft', p['pod'], 'failed:', p['error'][:200]); continue
        drafts += 1; won = {}
        for g in p['games']:
            if 'bad' in g: bad += 1; continue
            games += 1
            for k, i in (('a', 0), ('b', 1)):
                side = g['sides'][i]; won.setdefault(str(g[k]), []).append(side['won'])
                for c in set(side['oh'] or []) | set(side['drawn'] or []):
                    x = cards.setdefault(c, [0, 0.0, 0, 0]); x[0] += 1; x[1] += side['won']
        for s, d in p['picks'].items():
            for c, n in zip(d['pool'], d['pick_no']): x = cards.setdefault(c, [0, 0.0, 0, 0]); x[2] += 1; x[3] += n
        for s, x in won.items():
            t = p['seats'][s]; k = pair(types.get(t) or '')
            (rows[k] if k in rows else other).append(st.mean(x)); by.setdefault(t, []).append(st.mean(x))
            many += sum(1 for c, n in p['colours'][s] if n >= 3) > 2
def stat(x): return (round(100 * st.mean(x), 2), round(196 * st.stdev(x) / len(x) ** .5, 2) if len(x) > 1 else 50.0, len(x))
res = {k: stat(x) for k, x in rows.items() if x}; order = sorted(res, key=lambda k: -res[k][0]); total = sum(map(len, rows.values())) + len(other)
print(f'## {title}: {drafts} drafts, {games} games, {bad} bad\n'); print('| Pair | Won | +- | Decks | Share |\n|---|---|---|---|---|')
for k in order: a, h, n = res[k]; print(f'| {k} | {a:.1f}% | {h:.1f} | {n} | {100 * n / total:.1f}% |')
never = [k for k in ALL if k not in res]; behind = []
for k in order:
    rest = [res[o][0] for o in res if o != k]
    if rest and (d := res[k][0] - st.mean(rest)) < -4: behind.append([k, round(d, 1), 'clearly' if d + res[k][1] < 0 else 'within chance'])
gap = round(res[order[0]][0] - res[order[-1]][0], 1) if order else None
print(f'\ngap {gap}; never drafted: {", ".join(never) or "none"}; decks of three colours or more: {many} of {total}')
print('more than 4 points below the rest:', '; '.join(f'{k} {d} ({w})' for k, d, w in behind) or 'none')
gains = []
if log:
    kind = None
    for line in open(log):
        if line.startswith('as they were'): kind = 'proven' if 'last proven' in line else 'before'
        m = re.match(r'all decks ([\d.]+)% -> ([\d.]+)%, \+?(-?[\d.]+) points \+-([\d.]+)%', line)
        if m: gains.append(dict(against=kind, gain=float(m[3]), half=float(m[4])))
    s = [g for g in gains if g['against'] == 'before']
    print(f'gain so far, by {len(s)} checks against the state before: {sum(g["gain"] for g in s):+.1f} +-{sum(g["half"] ** 2 for g in s) ** .5:.1f} points ({", ".join("%+.1f" % g["gain"] for g in s)})')
    s = [g for g in gains if g['against'] == 'proven']
    if s: print('against the last proven decks:', ', '.join('%+.1f +-%.1f' % (g['gain'], g['half']) for g in s))
json.dump(dict(title=title, drafts=drafts, games=games, bad=bad, pairs={k: dict(zip(('won', 'half', 'decks'), v)) for k, v in res.items()}, order=order, gap=gap,
    never=never, behind=behind, many_colours=many, seats=total, types={t: stat(x) for t, x in by.items()}, gains=gains,
    cards={c: dict(seen=n, won=round(100 * w / n, 2) if n else None, picked=p, pick=round(q / p, 2) if p else None) for c, (n, w, p, q) in sorted(cards.items())}),
    open(out + '.tmp', 'w'), indent=1); import os; os.rename(out + '.tmp', out)
if not drafts: sys.exit('no draft worked')
