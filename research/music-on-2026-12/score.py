"""Wrong words of 100 and words written while nobody dictates, from the reader's lines. python score.py DIR...
Every DIR holds takes.json, long.jsonl and read.jsonl. Intervals: 95 %, speakers drawn again 4,000 times, pairs kept together."""
import collections, json, re, sys, unicodedata, numpy as np
PAD=2.0; EDGE=.25; UNLIKE=[]
def words(t):
    t=unicodedata.normalize('NFC',t.lower()).replace('ё','е'); t=re.sub(r"[’'`]",'',t); return re.sub(r'[^\w]+',' ',t).split()
def align(r,h):
    """replaced, left out, and which words of h were added"""
    d=np.zeros((len(r)+1,len(h)+1),int); d[:,0]=range(len(r)+1); d[0]=range(len(h)+1)
    for i,a in enumerate(r,1):
        for j,b in enumerate(h,1): d[i,j]=min(d[i-1,j-1]+(a!=b),d[i-1,j]+1,d[i,j-1]+1)
    i,j=len(r),len(h); s=l=0; a=[]
    while i or j:
        if i and j and d[i,j]==d[i-1,j-1]+(r[i-1]!=h[j-1]): s+=r[i-1]!=h[j-1]; i-=1; j-=1
        elif i and d[i,j]==d[i-1,j]+1: l+=1; i-=1
        else: j-=1; a.append(j)
    return s,l,a
def load(dirs):
    takes={}; out={}; long={}
    for d in dirs:
        for t in json.load(open(f'{d}/takes.json')): takes[t['id']]=t
        for x in map(json.loads,open(f'{d}/long.jsonl')): long[x['id']]=x
        for x in map(json.loads,open(f'{d}/read.jsonl')): out[x['id']]=x
    rows={}
    for k,x in out.items():
        i,kind,step,how,lock=k.split('|'); t=takes[i]
        if x.get('text') is None: src=f"{i}|{kind}|{step if step in('normal','quiet','loud') else 'none'}|b|{lock}" if step in('normal','quiet','loud') else f'{i}|none|none|a|{lock}'; y=out[src]
        else: y=x
        r=words(t['text']); at=[(v,(a+b)/2000) for w,a,b in y['words'] for v in words(w)]; h=[v for v,_ in at]; UNLIKE.append(h!=words(y['text']))
        u,l,a=align(r,h); e=(u,l,len(a)); end=PAD+t['seconds']
        # An added word outside the sentence. By time alone would not do: the model puts the first and last words of a sentence a little outside it.
        s=sum(1 for j in a if not(PAD-EDGE<=at[j][1]<=end+EDGE)); by_time=sum(1 for _,m in at if not(PAD-EDGE<=m<=end+EDGE))
        rows[k]=dict(id=i,who=t['who'],lang=t['lang'],kind=kind,step=step,how=how,lock=lock,n=len(r),err=sum(e),sub=e[0],left=e[1],add=e[2],silent=s,by_time=by_time,quiet_s=2*(PAD-EDGE),
                     empty=not y['text'].strip(),room=t['room'],delay=t['delay_ms'],applied=x.get('applied'),same=x.get('same'),text=y['text'],ref=t['text'],echo_ms=x.get('echo_ms'))
    return takes,long,rows
class Set:
    """the same cases under several treatments"""
    def __init__(s,rows,cases,seed=1):
        s.c=cases; s.rows=rows; w=sorted({rows[next(iter(c.values()))]['who'] for c in cases}); ix={x:i for i,x in enumerate(w)}; s.who=np.array([ix[rows[next(iter(c.values()))]['who']] for c in cases])
        g=np.random.default_rng(seed); draw=g.integers(0,len(w),(4000,len(w))); s.W=np.stack([np.bincount(d,minlength=len(w)) for d in draw]).astype(float)
    def total(s,name,field):
        v=np.array([s.rows[c[name]][field] for c in s.c],float); p=np.bincount(s.who,v,minlength=s.W.shape[1]); return v.sum(),s.W@p
    def rate(s,name,field='err',per='n',k=100):
        a,A=s.total(name,field); b,B=s.total(name,per); return k*a/b,k*A/B
def ci(x): return f'{np.nanpercentile(x,2.5):.1f} to {np.nanpercentile(x,97.5):.1f}'
def table(rows,step,kinds=('song','instrumental','talk'),lang=None,keep=lambda r:True):
    cases=[]
    for k,r in rows.items():
        if r['how']=='b' and r['lock']=='off' and r['step']==step and r['kind'] in kinds and (lang is None or r['lang']==lang) and keep(r):
            i=r['id']; c={}
            for L in ('off','on'):
                c['a'+L]=f'{i}|none|none|a|{L}'
                for h in 'bdx': c[h+L]=f"{i}|{r['kind']}|{step}|{h}|{L}"
            if all(v in rows for v in c.values()): cases.append(c)
    if not cases: return None
    s=Set(rows,cases); o=dict(step=step,kinds='+'.join(kinds),lang=lang or 'en+ru',takes=len(cases),words=int(s.total('aoff','n')[0]))
    for L in ('off','on'):
        for h in 'abdx':
            p,P=s.rate(h+L); q,_=s.rate(h+L,'silent','quiet_s',60); o[h+L]=dict(wrong=round(p,2),ci=ci(P),silent_per_min=round(q,1),outside_by_time=round(s.rate(h+L,'by_time','quiet_s',60)[0],1),empty=int(s.total(h+L,'empty')[0]),
                sub=round(s.rate(h+L,'sub')[0],2),left=round(s.rate(h+L,'left')[0],2),add=round(s.rate(h+L,'add')[0],2))
        (a,A),(b,B)=s.rate('a'+L),s.rate('b'+L); o['extra_'+L]=f'{b-a:+.2f} ({ci(B-A)})'
        for h in 'dx':
            d,Dd=s.rate(h+L); o[f'{h}_removes_{L}']=f'{100*(b-d)/(b-a):.0f}% ({ci(100*(B-Dd)/(B-A))}); {d-b:+.2f} ({ci(Dd-B)})'
    return o
def show(o):
    if not o: return
    print(f"\n{o['step']} | {o['kinds']} | {o['lang']} | {o['takes']} takes, {o['words']} words")
    for L in ('off','on'):
        print(f'  Lock {L}: '+'  '.join(f"{n}={o[h+L]['wrong']} [{o[h+L]['ci']}] silent {o[h+L]['silent_per_min']}/min empty {o[h+L]['empty']} (r{o[h+L]['sub']} l{o[h+L]['left']} a{o[h+L]['add']})" for h,n in zip('abdx',('nothing','today','app canceller','long canceller'))))
        print(f"    extra {o['extra_'+L]} | app canceller removes {o['d_removes_'+L]} | long {o['x_removes_'+L]}")
if __name__=='__main__':
    takes,long,rows=load(sys.argv[1:]); A=[]
    print(len(takes),'takes',len(rows),'readings; texts that differ from their words:',sum(UNLIKE))
    for step in ('normal','quiet','loud'):
        for kinds in (('song','instrumental','talk'),('song',),('instrumental',),('talk',)):
            for lang in ((None,'en','ru') if len(kinds)>1 else (None,)): o=table(rows,step,kinds,lang); show(o); A.append(o)
    print('\nby delay, normal'); 
    for n,f in (('up to 140 ms',lambda r:r['delay']<=140),('over 150 ms',lambda r:r['delay']>150)): print(n); show(table(rows,'normal',keep=f))
    for r in ('small','middle','large'): print(r); show(table(rows,'normal',keep=lambda x:x['room']==r))
    print('\nharm: nothing playing, headphones')
    for step in ('none','headphones'):
        for h in 'dx':
            for L in ('off','on'):
                x=[r for r in rows.values() if r['step']==step and r['how']==h and r['lock']==L]
                if x: print(step,h,L,len(x),'touched',sum(not r['same'] for r in x) if h=='d' else len(x),'errors',sum(r['err'] for r in x),'against',sum(rows[f"{r['id']}|none|none|a|{L}"]['err'] for r in x))
    hp=[x for k,x in long.items() if k.endswith('|headphones')]; print('long canceller in headphones engaged',sum(x['applied'] for x in hp),'of',len(hp),'peak max',max((x.get('peak',0) for x in hp),default=0))
    n=[r for r in rows.values() if r['how']=='d' and r['lock']=='off' and r['step'] in('normal','quiet','loud')]
    for st in ('quiet','normal','loud'): y=[r for r in n if r['step']==st]; print('app canceller engaged',st,sum(bool(r['applied']) for r in y),'of',len(y))
    json.dump([o for o in A if o],open('table.json','w'),indent=1,ensure_ascii=False)
