import json,collections as C
for m in('haiku','sonnet','opus'):
    k=json.load(open(f'key-{m}.json')); a=dict(l.split() for l in open(f'answers-{m}.txt') if l.strip())
    assert len(a)==len(k)==64
    t=C.defaultdict(C.Counter)
    for q in k:
        g=a[str(q['n'])]
        if q['kind']=='talk': t['talk',q['cond']][q['meaning'][g]]+=1
        else: t[q['kind'],q['cond']]['right' if g==q['right'] else 'wrong']+=1
    print(m)
    for c in sorted(t): print('  ',c,dict(t[c]))
