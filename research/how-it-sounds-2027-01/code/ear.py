"""ear.py [dry]: "the camera teaches the ear", the kill test of MARKS.md (last section). CREMA-D, clean sound, both heads are thrown away.
Teacher and judge: the viewers of the silent face (joy chosen more than any other answer, as in smile.py); every other clip teaches "no smile".
The frozen smile line never fires on CREMA-D, so this is the best case: a perfect camera.
`ear.py` runs once and refuses a second time. `ear.py dry` walks the same code on made-up numbers and reads no file."""
import csv,os,sys,time,numpy as np
from joblib import Parallel,delayed
from sklearn.decomposition import PCA
from sklearn.linear_model import Ridge,RidgeCV
R='/srv/run/voice-tone/'
DIRECTIONS=40
ALPHAS=np.logspace(-1,4,16)   # the ridge strength is picked on the teaching part alone (RidgeCV); directions scaled to mean variance 1
LINE='cross'   # which teaching scores set the line: 'cross' = each clip scored by a head not taught its sentence (own) or actor (strangers'); 'in' = the head's own scores

def real():
    z=np.load(R+'out/cremad-in.npz'); X=z['X'][:,0].astype(np.float32); ids=z['id']
    v={x['fileName']:{k:float(x[k]) for k in 'AFHSDN'} for x in csv.DictReader(open(R+'data/tabulatedVotes.csv')) if x[''] and int(x[''])//100000==2}
    joy=np.array([i in v and v[i]['H']>max(v[i][k] for k in 'AFSDN') for i in ids])
    print('clips with inner layers',len(ids),'| without viewers',sum(i not in v for i in ids))
    return X,ids,joy,joy,np.ones(len(ids),bool)

def made_up():
    g=np.random.default_rng(0)
    ids=np.array([f'{1001+a}_S{s:02d}_{e}_XX' for a in range(91) for s in range(12) for e in('ANG','HAP','NEU','SAD')])
    X=g.normal(size=(len(ids),128)).astype(np.float32); judge=g.random(len(ids))<.15; teacher=judge&(g.random(len(ids))<.7); X[teacher,:8]+=1.5
    return X,ids,teacher,judge,g.random(len(ids))<.97

def directions(M):
    """40 directions of other actors' clips, found without labels"""
    sd=M.std(0)+1e-3; p=PCA(DIRECTIONS,svd_solver='randomized',random_state=0).fit(M/sd); s=np.sqrt(p.explained_variance_.mean())
    return lambda A:p.transform(A/sd)/s

def head(Q,y,Qt,part):
    """ridge line; marks the clips of Qt above what 1 of 100 non-smiling teaching clips reach (nothing if no smile was taught)"""
    if not y.any(): return np.zeros(len(Qt),bool)
    t=y.astype(float); m=RidgeCV(alphas=ALPHAS).fit(Q,t); sc=m.predict(Q)
    if LINE=='cross':
        for one in np.unique(part):
            k=part==one; sc[k]=Ridge(m.alpha_).fit(Q[~k],t[~k]).predict(Q[k])
    return m.predict(Qt)>np.quantile(sc[~y],.99)

def own(a,X,D,U,who,sent,fold,teacher,use):
    proj=directions(D[who!=a]); me=np.flatnonzero(who==a); mark=np.zeros(len(me),bool)
    for f in range(4):
        Q=proj(X[me]-U[a][f]); tr=use[me]&(fold[me]!=f); te=use[me]&(fold[me]==f)
        if te.any(): mark[te]=head(Q[tr],teacher[me][tr],Q[te],sent[me][tr])
    return me,mark

def strangers(g,D,who,group,teacher,use):
    mine=np.array([group[a]==g for a in who]); proj=directions(D[~mine]); tr=~mine&use; te=mine&use
    return np.flatnonzero(te),head(proj(D[tr]),teacher[tr],proj(D[te]),np.array([group[a] for a in who[tr]]))

if __name__=='__main__':
    dry=sys.argv[1:]==['dry']
    if not dry:
        assert not sys.argv[1:],sys.argv
        if os.path.exists(R+'out/ear.read'): sys.exit('already run')
    t0=time.time(); X,ids,teacher,judge,use=made_up() if dry else real()
    if not dry: open(R+'out/ear.read','w').write(time.strftime('%F %T'))
    who=np.array([i.split('_')[0] for i in ids]); sent=np.array([i.split('_')[1] for i in ids]); neutral=np.array([i.split('_')[2]=='NEU' for i in ids])
    S=sorted(set(sent)); A=sorted(set(who)); assert len(S)==12 and len(A)==91,(len(S),len(A))
    fold=np.array([S.index(s)%4 for s in sent]); group={a:i%5 for i,a in enumerate(A)}
    U={a:[np.median(X[(who==a)&neutral&(fold!=f)],0) for f in range(4)] for a in A}
    D=np.array([X[i]-U[who[i]][fold[i]] for i in range(len(ids))],np.float32); assert np.isfinite(D).all()
    mine=np.zeros(len(ids),bool); theirs=np.zeros(len(ids),bool)
    for ix,m in Parallel(n_jobs=4)(delayed(own)(a,X,D,U,who,sent,fold,teacher,use) for a in A): mine[ix]=m
    for ix,m in Parallel(n_jobs=4)(delayed(strangers)(g,D,who,group,teacher,use) for g in range(5)): theirs[ix]=m
    yes=use&judge; no=use&~judge
    pc=lambda a,b:f'{a} of {b} = {100*a/max(1,b):.2f}%'
    if dry: print('DRY RUN ON MADE-UP NUMBERS, means nothing')
    print('line:',LINE,'| run',time.strftime('%F %T'),'| actors',len(set(who[use])),'| clips',int(use.sum()),'| smiles',int(yes.sum()),'| non-smiling clips',int(no.sum()))
    rate={}
    for name,m in(('own head',mine),('strangers\' head',theirs)):
        rate[name]=(m[yes].sum()/max(1,yes.sum()),m[no].sum()/max(1,no.sum()))
        print(f'{name:16s} found {pc(int(m[yes].sum()),int(yes.sum()))} | false {pc(int(m[no].sum()),int(no.sum()))}')
    (f1,x1),(f2,_)=rate['own head'],rate['strangers\' head']
    a,b,c=f1>=.40,x1<=.01,f1-f2>=.05
    print(f'rule: own finds at least 40 of 100: {"yes" if a else "no"} | own false at most 1 of 100: {"yes" if b else "no"} | own finds at least 5 of 100 more than strangers: {"yes" if c else "no"} ({100*(f1-f2):+.2f})')
    print('LIVES' if a and b and c else 'DIES')
    print(round(time.time()-t0),'s')
