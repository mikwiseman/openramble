"""A smile heard in the voice, taught by free recordings only (MARKS.md, last section). joy.py fit: teaching halves, folds by person, line, frozen. joy.py read: once."""
import sys; what=sys.argv[1]; sys.argv[1]='lively'
from fit2 import *
import csv,hashlib
HAPPY=set('happy happiness joy joyful excited excitement hilarious celebrating celebration party ecstatic'.split()); F=O+'joy-head.npz'; PLAIN['cremad']=('NEU',)
def label(s,Y,N):
    if s=='emoz':
        v=[ast.literal_eval(x) for x in N]; h=np.array([x['happiness']/max(1,sum(x.values())) for x in v]); return np.where((Y=='happiness')&(h>.5),1,np.where(Y!='happiness',0,-1))
    if s=='pe':
        w=[[set(re.findall('[a-z]+',(a or '').lower()))&HAPPY for a in ast.literal_eval(x)] for x in N]; return np.array([0 if y=='none' else 1 if a and b else -1 if a or b else 0 for y,(a,b) in zip(Y,w)])
    return np.zeros(len(Y),int)
def get(half,sets=('avid','emoz','pe','cvru','cven')):
    o=[[],[],[],[],[]]
    for s in sets:
        D,P,Y,N=inner(s,half); t=label(s,Y,N); k=t>=0; plain=np.isin(Y[k],PLAIN[s])
        for a,b in zip(o,(D[k],t[k],np.array([s+p for p in P[k]]),np.repeat(s,k.sum()),plain)): a.append(b)
    return [np.concatenate(a) for a in o]
def head(D,T,w):
    n=D.shape[1]; a=D.reshape(-1,D.shape[2]); sd=a.std(0)+1e-3; p=PCA(80,svd_solver='randomized',random_state=0).fit(a/sd); V=p.components_/np.sqrt(p.explained_variance_.mean())
    c=LogisticRegression(C=.1,max_iter=400).fit(a/sd@V.T,np.repeat(T,n),sample_weight=np.repeat(w,n)); return (c.coef_[0]@V)/sd,float(c.intercept_[0])
def show(pr,T,C,plain):
    m=pr>=0; pc=lambda a,b:f'{a} of {b} = {100*a/max(1,b):.2f}%'
    for c in range(pr.shape[1]):
        q=m[:,c]; print(('clean','changed microphone')[c])
        for s in np.unique(C):
            k=C==s; y=k&(T==1); z=k&(T==0); acted=z&~plain
            print('  ',s,*(['| found',pc(q[y].sum(),y.sum()),'| right',pc(q[y].sum(),q[k].sum())] if y.any() else []),'| ordinary marked',pc(q[z&plain].sum(),(z&plain).sum()),*(['| acted without joy marked',pc(q[acted].sum(),acted.sum())] if acted.any() else []))
if what=='fit':
    D,T,G,C,plain=get(True); w=weigh(T,C); print(D.shape,{s:(int((T[C==s]==1).sum()),int((T[C==s]==0).sum())) for s in np.unique(C)},flush=True); pr=np.zeros(D.shape[:2])
    for tr,te in GroupKFold(4).split(D,T,G): W,b=head(D[tr],T[tr],w[tr]); pr[te]=D[te]@W+b
    crowd=np.isin(C,CROWD); acted=(T==0)&~plain&(C!='avid'); a=np.quantile(pr[crowd],.998); z=np.quantile(pr[acted],.99); line=max(a,z); print('lines: crowd',round(a,2),'acted',round(z,2)); show(pr-line,T,C,plain)
    W,b=head(D,T,w); np.savez(F,W=W,b=b-line); print('frozen',time.strftime('%F %T'),hashlib.sha256(open(F,'rb').read()).hexdigest())
else:
    if os.path.exists(F+'.read'): sys.exit('already read')
    open(F+'.read','w').write(time.strftime('%F %T')); z=np.load(F); D,T,G,C,plain=get(False); show(D@z['W']+z['b'],T,C,plain)
    z2=np.load(O+'cremad-in.npz'); v={x['fileName']:x for x in csv.DictReader(open('/srv/run/voice-tone/data/tabulatedVotes.csv')) if x[''] and int(x[''])//100000==2}
    X=z2['X'][:,0].astype(np.float32); ids=z2['id']; who=np.array([i[:4] for i in ids]); e=np.array([i.split('_')[2] for i in ids]); s=np.zeros(len(ids))
    for p in np.unique(who):
        k=np.flatnonzero(who==p); pl=k[e[k]=='NEU']
        for i in k: s[i]=(X[i]-X[pl[pl!=i]].mean(0))@z['W']+z['b']
    joy=np.array([float(v[i]['H'])>max(float(v[i][k]) for k in 'AFSDN') for i in ids]); show(s[:,None],joy.astype(int),np.repeat('cremad',len(ids)),e=='NEU'); print('marked of 100',{a:round(100*float((s[e==a]>=0).mean()),1) for a in np.unique(e)})
