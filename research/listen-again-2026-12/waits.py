"""what listening again costs and gives on a Mac and on an ordinary Windows processor, with the engine's 300 ms rule, from measured times per listen"""
from lab import *; import pickle
su=['CR-Cafe-EN','CR-Cafe-RU','H-Quiet-EN','H-Quiet-RU']; D=Dev(su,160,3); W=['slower 7%','warp 1.06']
# ms for one listen of d seconds: M4 Pro Metal 52.8 at 10 s, 133.6 at 30 s; hosted Windows, AVX2, 4 threads, 391 at 8 s and 1422 at 30 s
T={'Mac (M4 Pro)':lambda d:12+4.05*d,'Windows (4 threads, AVX2)':lambda d:16+46.9*d}
def sim(f,K,t,cap):
    ids,V=pickle.load(open(L+f'data/{f}.pkl','rb')); ref=refs(D,ids); P={}; wait=[]; un=0; n2=collections.Counter()
    for i in ids:
        P[i]=V['base'][i]['text']; w=0
        if conf(V['base'][i])/K<-.02:
            un+=1; one=t(D.sec(i)); c=[V['base'][i]]
            for v,s in zip(W,(1.07,1.)):
                if w+1.1*one>cap: break
                w+=one*s; c.append(V[v][i])
            n2[len(c)]+=1; q=[words(x['text']) for x in c]; s=[conf(x)/K-(.2*np.mean([edits(q[j],q[k])[0]/max(1,len(q[j]),len(q[k])) for j in range(len(c)) if j!=k]) if len(c)>1 else 0) for k,x in enumerate(c)]; P[i]=c[int(np.argmax(s))]['text']
        wait.append(w)
    g=lambda u,H:round(wer(score({i:ref[i] for i in ids if u in D.m[i]['suite']},{i:H[i] for i in ids if u in D.m[i]['suite']})),2); x=np.array(wait); B=texts(V['base'])
    for u in ('Cafe','Quiet'): k=np.array([u in D.m[i]['suite'] for i in ids]); y=x[k]; print('   ',u,'wrong',g(u,B),'->',g(u,P),'| waits longer:',round(100*(y>0).mean()),'of 100, those by',round(np.median(y[y>0])) if (y>0).any() else 0,'ms in the middle, 95 of 100 under',round(np.percentile(y[y>0],95)) if (y>0).any() else 0,', worst',round(y.max()))
for n,t in T.items():
    f,K=('fresh_open3',1.) if 'Mac' in n else ('beam_fresh',3.75)
    for cap in (300,600,1e9): print(n,'limit',cap if cap<1e6 else 'none'); sim(f,K,t,cap)
