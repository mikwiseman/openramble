"""The raised voice with the numbers of the C engine.
  last.py fit    teaching half only: four folds by person, the line, the net, the header, a hash
  last.py read   deciding half and the sets that taught nothing. Once: it refuses a second time."""
import learn
from truth import *
from joblib import Parallel,delayed
import json,time
K=23; CROWD=('cvru','cven'); SETS=('avid','emoz','pe','cvru','cven'); OUT=O+'raised-net'; FA=.001
PLAIN['cremad']=('NEU',)
_truth=truth
def truth(s,mark,P,Y,N):
    if s!='cremad': return _truth(s,mark,P,Y,N)
    lev=own(np.array([float(x) for x in N]),P,Y,('NEU',)); return np.where(Y=='NEU',0,np.where(lev>=6,1,-1))
def load(s,half):
    z=np.load(O+s+'-num.npz'); X,P,Y,N=z['X'],z['person'],z['label'],z['note']
    keep=np.array([half is None or teach(s,p)==half for p in P]); X,P,Y,N=X[keep],P[keep],Y[keep],N[keep]
    T=truth(s,'raised',P,Y,N); D=np.full_like(X,np.nan)
    for p in np.unique(P):
        k=np.flatnonzero(P==p); plain=k[np.isin(Y[k],PLAIN[s])]
        for i in k:
            o=plain[plain!=i]
            if len(o)>=4: D[i]=X[i]-np.nanmedian(X[o],0)
    return D,T,np.array([s+p for p in P]),np.array([s]*len(P)),Y
def gather(sets,half):
    a=[load(s,half) for s in sets]; return [np.concatenate([x[i] for x in a]) for i in range(5)]
def net(a,y,w):
    g=np.isfinite(a).all(1); a,y,w=a[g],y[g],w[g]; sd=a.std(0); j=np.random.default_rng(0).choice(len(a),60000,p=w/w.sum()); m=[]
    for seed in(1,2): m.append(MLPClassifier((16,),alpha=1,max_iter=25,batch_size=512,learning_rate_init=3e-3,random_state=seed).fit(np.clip(a[j]/sd,-6,6),y[j]))
    return dict(scale=1/sd,inn=np.concatenate([x.coefs_[0].T for x in m]),bias=np.concatenate([x.intercepts_[0] for x in m]),out=np.concatenate([x.coefs_[1][:,0] for x in m]),line=float(sum(x.intercepts_[1][0] for x in m)))
def score(n,a):
    o=np.full(len(a),-99.); g=np.isfinite(a).all(1); x=np.clip(a[g]*n['scale'],-6,6); o[g]=np.maximum(0,x@n['inn'].T+n['bias'])@n['out']+n['line']; return o
def weigh(T,C):
    w=np.zeros(len(T))
    for t,share in((1,.5),(0,.5)):
        here=[c for c in np.unique(C) if ((C==c)&(T==t)).any()]
        for c in here: k=(C==c)&(T==t); w[k]=share/len(here)/k.sum()
    return w
def table(pr,T,C,Y,line=0):
    M=pr>=line; r={}
    def pc(a,b): return f'{a} of {b} = {100*a/max(1,b):.2f}%'
    for c,kind in enumerate(KINDS):
        m=M[:,c]; crowd=np.isin(C,CROWD); acted=(T==0)&np.isin(Y,['normal','neutral','none','NEU'])
        av=np.isin(C,('avid','cremad'))&(T>=0); a=m[av&(T==1)].sum(); b=m[av&(T==0)].sum()
        print(f'{kind:9s} found {pc(a,(av&(T==1)).sum())} | right when given {pc(a,a+b)} | en {pc(m[C=="cven"].sum(),(C=="cven").sum())} ru {pc(m[C=="cvru"].sum(),(C=="cvru").sum())} | plain takes {pc(m[acted].sum(),acted.sum())} ('+', '.join(f'{s} {pc(m[acted&(C==s)].sum(),(acted&(C==s)).sum())}' for s in('avid','emoz','pe','cremad') if (acted&(C==s)).any())+')')
        fa=m[crowd].mean(); f=m[T==1].mean(); r[kind]=dict(found=float(f),crowd=float(fa)); print(f'          daily use, 1 raised in 20: right {100*.05*f/max(1e-9,.05*f+.95*fa):.0f} of 100')
    print('loud, but less than 6 dB over the usual, marked:',pc(M[T==-1,0].sum(),(T==-1).sum())); return r
if __name__=='__main__':
    if sys.argv[1]=='fit':
        D,T,G,C,Y=gather(SETS,True); w=weigh(T,C); k=T>=0; folds=list(GroupKFold(4).split(D[k],T[k],G[k])); ix=np.flatnonzero(k); print(len(T),'takes of',len(np.unique(G)),'people teach')
        tr=lambda i:(D[i].reshape(-1,K),np.repeat(T[i],5),np.repeat(w[i],5))
        nets=Parallel(n_jobs=4)(delayed(net)(*tr(ix[a])) for a,_ in folds); pr=np.full((len(T),5),-99.)
        for (_,b),n in zip(folds,nets):
            for c in range(5): pr[ix[b],c]=score(n,D[ix[b]][:,c])
        for fa in(.002,.001,.0005): line=np.quantile(pr[np.isin(C,CROWD)],1-fa); print(f'--- teaching half, line {fa*100:.2f}% of crowd: {line:.2f}'); table(pr[k],T[k],C[k],Y[k],line)
        line=float(np.quantile(pr[np.isin(C,CROWD)],1-FA)); n=net(*tr(ix)); n['line']-=line; np.savez(OUT,**n)
        row=lambda v:'{'+', '.join(f'{x:.6g}f' if ('.' in f'{x:.6g}' or 'e' in f'{x:.6g}') else f'{x:.6g}.f' for x in v)+'}'
        h='/* Made by research/how-it-sounds-2027-01/code/last.py from AVID, Emozionalmente, ProsodyEmoji (CC BY 4.0)\n   and Common Voice (CC0). Do not edit. */\n#ifndef ORE_MANNER_NET_H\n#define ORE_MANNER_NET_H\n'
        h+=f'enum {{ ORE_RAISED_CELLS = {len(n["out"])} }};\nstatic const float k_raised_line = {n["line"]:.6g}f;\nstatic const float k_raised_scale[{K}] = {row(n["scale"])};\nstatic const float k_raised_in[ORE_RAISED_CELLS][{K}] = {{\n'+',\n'.join('    '+row(v) for v in n['inn'])+f'\n}};\nstatic const float k_raised_cell_bias[ORE_RAISED_CELLS] = {row(n["bias"])};\nstatic const float k_raised_out[ORE_RAISED_CELLS] = {row(n["out"])};\n#endif\n'
        open(OUT+'.h','w').write(h); print('frozen',time.strftime('%F %T'),hashlib.sha256(h.encode()).hexdigest())
    else:
        if os.path.exists(OUT+'.read'): sys.exit('already read')
        n={k:v for k,v in np.load(OUT+'.npz').items()}; open(OUT+'.read','w').write(time.strftime('%F %T')); print('read',time.strftime('%F %T'),hashlib.sha256(open(OUT+'.h','rb').read()).hexdigest())
        D,T,G,C,Y=gather(SETS,False); print(len(T),'takes of',len(np.unique(G)),'people who taught nothing'); pr=np.stack([score(n,D[:,c]) for c in range(5)],1); table(pr,T,C,Y)
        D,T,G,C,Y=gather(('emodb',),None); pr=np.stack([score(n,D[:,c]) for c in range(5)],1); print('EmoDB, marked of 100 by what was acted:',{y:(round(float((pr[Y==y]>=0).mean()*100),1),int((Y==y).sum())) for y in np.unique(Y)})
        D,T,G,C,Y=gather(('cremad',),None); pr=np.stack([score(n,D[:,c]) for c in range(5)],1); print('CREMA-D, a whole set that taught nothing'); table(pr,T,C,Y)
        print('CREMA-D, marked of 100 by what was acted:',{y:(round(float((pr[Y==y]>=0).mean()*100),1),int((Y==y).sum())) for y in np.unique(Y)})
