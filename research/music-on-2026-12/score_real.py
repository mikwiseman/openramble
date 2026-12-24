"""What real.py's recordings came to. python score_real.py DIR (with real.json and read.jsonl)"""
import collections, json, sys, numpy as np
from os.path import abspath, dirname
sys.path.insert(0,dirname(abspath(__file__)))
from score import words
info={x['id']:x for d in sys.argv[1:] for x in json.load(open(d+'/real.json'))}; R={x['id']:x for d in sys.argv[1:] for x in map(json.loads,open(d+'/read.jsonl'))}
def text(i):
    x=R[i]; return words(x['text'] if 'text' in x else R[i.replace('|d|','|b|')]['text'])
gs=sorted({i.split('|')[0] for i in R}); gs=[g for g in gs if all(f'{g}|{w}|{h}|{L}' in R for w in('far','both') for h in 'bdxs' for L in('off','on'))]
rng=np.random.default_rng(1); W=np.stack([np.bincount(rng.integers(0,len(gs),len(gs)),minlength=len(gs)) for _ in range(4000)])
def ci(x): return f'{np.nanpercentile(x,2.5):.1f} to {np.nanpercentile(x,97.5):.1f}'
def leak(t,p):
    """the loudspeaker's own words of four letters and more that stand in the text"""
    a=collections.Counter(w for w in t if len(w)>3); b=collections.Counter(w for w in p if len(w)>3); return sum((a&b).values())
m=np.array([info[g+'|far']['seconds']/60 for g in gs]); mb=np.array([info[g+'|both']['seconds']/60 for g in gs]); out={}
said=np.array([len(text(f'{g}|far|play|-')) for g in gs]); print(len(gs),'devices; the loudspeaker said',said.sum(),'words in',round(m.sum(),1),'min alone')
for L in ('off','on'):
    base=None
    for h,n in (('b','today'),('d','app canceller'),('x','long canceller'),('s','long and turned down')):
        far=np.array([len(text(f'{g}|far|{h}|{L}')) for g in gs]); T=[text(f'{g}|both|{h}|{L}') for g in gs]; P=[text(f'{g}|both|play|-') for g in gs]
        lk=np.array([leak(t,p) for t,p in zip(T,P)]); own=np.array([len(t) for t in T])-lk; v=(far,lk,own); base=base or v
        o=dict(silent_words=int(far.sum()),per_min=round(far.sum()/m.sum(),1),devices_with_words=int((far>0).sum()),leaked=int(lk.sum()),other=int(own.sum()),empty_both=sum(not t for t in T))
        for k,a,b in (('silent_removed',base[0],far),('leak_removed',base[1],lk),('other_lost',base[2],own)): o[k]=f'{100*(1-b.sum()/max(1,a.sum())):.0f}% ({ci(100*(1-(W@b)/np.maximum(1,W@a)))})'
        out[f'{h}{L}']=o; print('Lock',L,n,o)
eng=[R[f'{g}|{w}|d|off'].get('applied') for g in gs for w in('far','both')]; print('app canceller engaged',sum(map(bool,eng)),'of',len(eng),'| long',sum(info[f'{g}|{w}']['applied'] for g in gs for w in('far','both')))
near=[g for g in gs if f'{g}|near|b|off' in R]; t=lambda g,h:text(f'{g}|near|{h}|off')
print('headphones,',len(near),'people: app canceller engaged',sum(bool(R[f'{g}|near|d|off'].get('applied')) for g in near),'long',sum(info[g+'|near']['applied'] for g in near))
from score import align
for h in 'dx':
    e=[(g,align(t(g,'b'),t(g,h)),len(t(g,'b'))) for g in near if f'{g}|near|{h}|off' in R]; print(' ',h,'words changed',sum(a+b+len(c) for _,(a,b,c),_ in e),'of',sum(n for *_,n in e))
json.dump(out,open('real_table.json','w'),indent=1,default=float)
