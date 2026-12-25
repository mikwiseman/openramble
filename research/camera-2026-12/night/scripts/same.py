"""Do two videos hold the same voice? Voice Lock's own mark of a voice, films of one video joined. same.py ru|en -> cand2.json with people joined"""
import sys,json,os,numpy as np; os.environ['LOCK_HOME']='/root/lips'; sys.path.insert(0,'/root/lips/ear'); import ear
la=sys.argv[1]; O=f'/root/night/{la}/'; X=json.load(open(O+'cand.json')); E=ear.Ear(ear.model('/root/lips/models/q8.gguf'),threads=4); V={}
def mark(L):
    y=np.concatenate([np.load(x['wav']) for x in L]); y=(y*.05/np.sqrt((y**2).mean()+1e-12)).astype('f4')[:30*16000]; v=np.zeros(256,'f4'); r=ear.lib.ear_voice(E.e,ear.fp(y),len(y),ear.fp(v)); return v/np.linalg.norm(v) if r==0 and np.linalg.norm(v)>0 else None
for x in X: V.setdefault(x['spk'],[]).append(x)
M={v:mark(L) for v,L in V.items()}; h=[]
for v,L in V.items():
    if len(L)>1:
        a,b=mark(L[::2]),mark(L[1::2])
        if a is not None and b is not None: h.append(float(a@b))
k=[v for v in M if M[v] is not None]; A=np.stack([M[v] for v in k]); S=A@A.T; np.fill_diagonal(S,-1); o=np.sort(S[np.triu_indices(len(k),1)])[::-1]
print('halves of one video: 5%% %.2f middle %.2f | two videos: middle %.2f 99%% %.2f 99.9%% %.2f highest'%(np.percentile(h,5),np.median(h),np.median(o),np.percentile(o,99),np.percentile(o,99.9)),o[:12].round(2)); np.savez(O+'voices.npz',k=k,S=S,h=h)
line=float(sys.argv[2]) if len(sys.argv)>2 else None
if line:
    p={v:v for v in M}
    def f(v):
        while p[v]!=v: v=p[v]
        return v
    for i in range(len(k)):
        for j in range(i):
            if S[i,j]>=line: p[f(k[i])]=f(k[j])
    for x in X: x['video_id']=x['spk']; x['spk']=f(x['spk'])
    n={}; Y=[]
    for x in X:
        n[x['spk']]=n.get(x['spk'],0)+1
        if n[x['spk']]<=6: Y.append(x)
    json.dump(Y,open(O+'cand2.json','w'),indent=0); print('line',line,len({x['spk'] for x in Y}),'people',len(Y),'films')
