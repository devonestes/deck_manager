#!/usr/bin/env python3
"""Groups the hits of check_text.exs.   python3 hits.py OUT.tsv [WIDTH]
Left out are kinds of hits that reading showed to be right: words the rules give no meaning."""
import re,sys,collections as C
OK_WORD=set("you your each all or and card cards spell spells colorless put reveal off deal he she it's way additional his her".split())
def noise(kind,what,line,names):
    w=what.lower().strip(" .,")
    if kind=="word":
        if w in OK_WORD or "'" in w and w not in ("can't","don't","isn't","doesn't","didn't","aren't","haven't"): return True
        if w in names.lower(): return True          # part of a name
    if kind=="span" and re.fullmatch(r"(of|from|to|at|on|in|and|for|by|with|that|this|you|as|or)( \S+){1,8}",w):
        if re.fullmatch(r"(of your library|of their choice|of those cards|of them|that card|that player|this creature|this spell|for each|to that creature|under your control|from among them)( .*)?",w): return True
    if re.search(r"[Cc]ommander|Partner with|token with \"|tokens? with .*\"This token|They have \"|It has \"",line) and kind!="sentence": return True
    if w in ("instead","on the battlefield","an","from","among","from among","from among cards","among cards") or what.strip()=="instead ->": return True
    if re.search(r"(another|turn|this turn) -> (a|combat|this combat)$",what.strip()): return True
    if what.startswith(("up to ->","a graveyard -> your","one -> two","one -> three","of -> ")): return True
    if "if you search your library this way" in w or "then shuffle" in w or "reveal it" in w or "reveal them" in w or "reveal that card" in w: return True
    if kind=="swap":
        a,b=what.split(" -> ")
        if {a.lower(),b.lower()}<={"their","your","each","a"}: return True
        if a.lower() in("creature","permanent","artifact","enchantment","land","planeswalker","player","opponent","token") and re.search(r"\b(that|the|those|enchanted|equipped|sacrificed|exiled|chosen|discarded|revealed) (\w+ )?"+re.escape(a),line,re.I): return True
        if a.lower()=="colorless": return True
    if kind=="phrase" and what.strip() in("or ->  and","and ->  or"): return True
    return False
def main():
    rows=[l.rstrip("\n").split("\t") for l in open(sys.argv[1])]
    w=int(sys.argv[2]) if len(sys.argv)>2 else 300
    by=C.OrderedDict()
    for r in rows:
        if len(r)!=4 or noise(*r): continue
        by.setdefault((r[2],r[3]),[]).append(f"{r[1].strip()}")
    g=C.defaultdict(list)
    for (line,names),hs in by.items(): g[tuple(sorted(hs,key=len))[0]].append((line,names,hs))
    for k,v in sorted(g.items(),key=lambda x:-sum(len(y[1].split("; ")) for y in x[1])):
        print(f"## {k}  ({len(v)})")
        for line,names,hs in v: print(f"   {line[:w]} [{names[:50]}] :: {' | '.join(dict.fromkeys(hs))[:160]}")
if __name__=="__main__": main()
