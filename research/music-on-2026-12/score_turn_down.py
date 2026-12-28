"""Counts what turn_down.py's takes came to. python score_turn_down.py SCORE_DIR INFO.json READ.jsonl[,READ.jsonl] SET. SCORE_DIR is this folder"""
import collections,json,sys,numpy as np
sys.path.insert(0,sys.argv[1]); from score import words,align
info=json.load(open(sys.argv[2])); R={x['id']:x for f in sys.argv[3].split(',') for x in map(json.loads,open(f))}; which=sys.argv[4]
T=lambda g,k,l:words(R[f'{g}|{k}|{l}']['text'])
def lined(r,h):
    """words of h that stand on the same word of r"""
    d=np.zeros((len(r)+1,len(h)+1),int); d[:,0]=range(len(r)+1); d[0]=range(len(h)+1)
    for i,a in enumerate(r,1):
        for j,b in enumerate(h,1): d[i,j]=min(d[i-1,j-1]+(a!=b),d[i-1,j]+1,d[i,j-1]+1)
    i,j=len(r),len(h); s=set()
    while i and j:
        if d[i,j]==d[i-1,j-1]+(r[i-1]!=h[j-1]):
            if r[i-1]==h[j-1]: s.add(j-1)
            i-=1; j-=1
        elif d[i,j]==d[i-1,j]+1: i-=1
        else: j-=1
    return s
def row(g,k,l):
    r=T(g,'nothing','off'); h=T(g,k,l); s,m,a=align(r,h); ok=lined(r,h); odd=collections.Counter(w for j,w in enumerate(h) if j not in ok and len(w)>3)
    p=f'{g}|play|off'; leak=None if odd and p not in R else sum((odd&collections.Counter(w for w in T(g,'play','off') if len(w)>3)).values()) if odd else 0
    return dict(n=len(r),err=s+m+len(a),sub=s,left=m,add=len(a),leak=leak,empty=not h)
def boot(gs): rng=np.random.default_rng(1); return np.stack([np.bincount(rng.integers(0,len(gs),len(gs)),minlength=len(gs)) for _ in range(4000)])
ci=lambda x:f'{np.nanpercentile(x,2.5):.1f} to {np.nanpercentile(x,97.5):.1f}'
def table(gs,levels,title):
    W=boot(gs); n=np.array([row(g,'nothing','off')['n'] for g in gs]); print(f'\n{title}: {len(gs)} devices, {n.sum()} words')
    for l in('off','on'):
        rows={k:[row(g,k,l) for g in gs] for k in levels}; e={k:np.array([x['err'] for x in v]) for k,v in rows.items()}; z,b=e['nothing'],e['0']; X=W@(b-z)
        for k in levels:
            v=rows[k]; f=lambda q:sum(x[q] for x in v); leak=[x['leak'] for x in v]; ex=100*(e[k]-z).sum()/n.sum()
            print(f"  Lock {l:3} {k:>7}: wrong {100*e[k].sum()/n.sum():5.2f} of 100 (r{f('sub')} l{f('left')} a{f('add')}), extra {ex:+.2f} ({ci(100*(W@(e[k]-z))/(W@n))}), empty {f('empty')}, loudspeaker's words {'?' if None in leak else sum(leak)}",
                  '' if k in('nothing','0') else f"| removes {100*(b-e[k]).sum()/max(1,(b-z).sum()):.0f}% ({ci(100*(W@(b-e[k]))/np.where(X>0,X,np.nan))}) of the extra; devices better {(e[k]<b).sum()} worse {(e[k]>b).sum()}")
gs=[g for g,x in info.items() if x['set']==which and f'{g}|nothing|off' in R]
if __name__=='__main__':
    levels=[k for k in('nothing','0','-10','-15','-20') if sum(f'{g}|{k}|on' in R for g in gs)>5]; full=[g for g in gs if all(f'{g}|{k}|{l}' in R for k in levels for l in('off','on'))]
    use=[g for g in full if len(T(g,'nothing','off'))>=5]; print(len(full),'devices read,',len(use),'with 5 words or more',levels)
    table(use,levels,which); d=lambda g:info[g]['near_db']-info[g]['far_db']
    for name,f in(('loudspeaker as loud as the person or louder',lambda g:d(g)<=0),('up to 10 dB under the person',lambda g:0<d(g)<=10),('more than 10 dB under',lambda g:d(g)>10)):
        s=[g for g in use if f(g)]
        if len(s)>4: table(s,levels,name)
    c=[g for g in use if f'{g}|noise|on' in R]
    if c: table(c,[*levels[:2],'noise',*levels[2:]],'with the noise control')
