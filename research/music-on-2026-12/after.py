"""Asked after the results were seen: how much quieter playback helps, and how many leaked words are chance. python after.py, beside kind/read-* and real/real-*"""
import sys,glob,collections,json,numpy as np
from os.path import abspath,dirname; sys.path.insert(0,dirname(abspath(__file__)))
from score import load,words
rows=load(sorted(glob.glob('kind/read-*')))[2]
c=[k.split('|')[:2] for k in rows if k.endswith('|quiet|b|off')]
for L in('off','on'):
    n=sum(rows[f'{i}|{k}|normal|b|{L}']['n'] for i,k in c); f=lambda s,h:100*sum(rows[f'{i}|{k}|{s}|{h}|{L}']['err'] for i,k in c)/n
    a=100*sum(rows[f'{i}|none|none|a|{L}']['err'] for i,_ in c)/n
    print('same cases',len(c),L,'nothing',round(a,2),'quiet',round(f('quiet','b'),2),'normal',round(f('normal','b'),2),'loud',round(f('loud','b'),2),'normal app',round(f('normal','d'),2),'normal long',round(f('normal','x'),2))
# real: how many words of the loudspeaker would match by chance
R={x['id']:x for d in glob.glob('real/real-*') for x in map(json.loads,open(d+'/read.jsonl'))}; gs=sorted({i.split('|')[0] for i in R})
t=lambda i:words(R[i]['text'] if 'text' in R[i] else R[i.replace('|d|','|b|')]['text']); C=lambda i:collections.Counter(w for w in t(i) if len(w)>3)
P=[C(g+'|both|play|-') for g in gs]; print('loudspeaker long words while both speak',sum(sum(p.values()) for p in P), 'all', sum(len(t(g+'|both|play|-')) for g in gs))
for L in('off','on'):
    for h in 'bdxs':
        T=[C(f'{g}|both|{h}|{L}') for g in gs]; own=sum(sum((a&b).values()) for a,b in zip(T,P)); ch=np.mean([sum(sum((a&P[(i+s)%len(P)]).values()) for i,a in enumerate(T)) for s in range(1,160)]); print(L,h,'leaked',own,'by chance',round(ch,1),'after chance',round(own-ch))
