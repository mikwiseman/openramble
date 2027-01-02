"""fit2.py MARK: numbers of the voice, Voice 5's inner layers, or both; four folds by person inside the teaching half"""
from truth import *
from sklearn.decomposition import PCA
import time
mark=sys.argv[1]; SETS=[s for s in('avid','emoz','pe','cvru','cven') if os.path.exists(O+s+'-in.npz')]
def inner(s,half):
    z=np.load(O+s+'-in.npz'); X=z['X'].astype(np.float32); P,Y,N=z['person'],z['label'],z['note']; D=[];I=[]
    for p in np.unique(P):
        if half is not None and teach(s,p)!=half: continue
        ix=np.flatnonzero(P==p); plain=ix[np.isin(Y[ix],PLAIN[s])]
        for i in ix:
            o=plain[plain!=i]
            if len(o): D.append(X[i]-np.stack([X[o,0].mean(0),X[o,0].mean(0)])); I.append(i)
    I=np.array(I); return np.array(D,np.float32),P[I],Y[I],N[I]
KEEP=[i for i in range(len(NAMES)) if i not in LEVEL]
def voice(s,half):
    D,U,P,Y,N,sec=usual(s,half); return D[:,:,KEEP],P,Y,N
def gather(mark,half,sets=SETS,src='in'):
    X=[];T=[];G=[];C=[]
    for s in sets:
        D,P,Y,N=inner(s,half) if src=='in' else voice(s,half); t=truth(s,mark,P,Y,N); k=t>=0
        X.append(D[k]);T.append(t[k]);G.append(P[k]);C.append(np.repeat(s,k.sum()))
    return np.concatenate(X),np.concatenate(T),np.concatenate(G),np.concatenate(C)
CROWD=('cven','cvru')
def weigh(T,C):
    """every set's true and plain clips weigh the same, crowd reading three times"""
    w=np.zeros(len(T))
    for s in np.unique(C):
        for t in(0,1):
            k=(C==s)&(T==t)
            if k.any(): w[k]=(3 if s in CROWD else 1)/k.sum()
    for t in(0,1): w[T==t]/=w[T==t].sum()
    return w*len(T)
def table(name,pr,T,C):
    """pr: clips x conditions; lines by what crowd reading allows"""
    o=[]
    for fa in(.007,.002,.001):
        l=max(np.quantile(pr[np.isin(C,CROWD)],1-fa),0); h=(pr>=l); f={s:round(float(h[(C==s)&(T==1)].mean()),2) for s in np.unique(C[T==1])}
        b={s:round(float(h[(C==s)&(T==0)].mean()*100),1) for s in np.unique(C) if s not in CROWD and ((C==s)&(T==0)).any()}
        o.append(f'   crowd {fa*100:.1f}%: found {f} | plain takes marked % {b}')
    print(name+'\n'+'\n'.join(o),flush=True)
if __name__=='__main__':
    from joblib import Parallel,delayed
    t0=time.time(); X,T,G,C=gather(mark,True); print(mark,X.shape,{s:(int((T[C==s]==1).sum()),int((T[C==s]==0).sum())) for s in np.unique(C)},round(time.time()-t0),'s',flush=True)
    folds=list(GroupKFold(4).split(X,T,G)); w=weigh(T,C)
    def run(b,C_):
        pr=np.zeros((len(T),2)); Z=X[:,:,b*2048:b*2048+1024]
        for tr,te in folds:
            a=Z[tr].reshape(-1,1024); m=a.mean(0)*0; sd=a.std(0)+1e-3; a=a/sd
            p=PCA(96,svd_solver='randomized',random_state=0).fit(a); q=p.transform(a); q0=p.transform(np.zeros((1,1024)))
            clf=LogisticRegression(C=C_,max_iter=400).fit((q-q0)/20,np.repeat(T[tr],2),sample_weight=np.repeat(w[tr],2))
            for c in(0,1): pr[te,c]=clf.decision_function((p.transform(Z[te][:,c]/sd)-q0)/20)
        return pr
    jobs=[(b,c) for b in range(4) for c in(.1,1)]; res=Parallel(n_jobs=3)(delayed(run)(*j) for j in jobs)
    for (b,c),pr in zip(jobs,res): table(f'block {4*b+4} C={c}',pr,T,C)
    table('mean of blocks 8+12+16',sum(res[i] for i in(3,5,7)),T,C)
    print(round(time.time()-t0),'s')
