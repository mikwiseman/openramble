import json,sys,numpy as np; sys.path.insert(0,'/root/ag1/0-when'); import job0_common as C
from rapidfuzz.distance import Levenshtein as L
def norm(t): return C.words(t) if hasattr(C,'words') else t.lower().split()
def wer(P):
    e=sum(L.distance(norm(a),norm(b)) for a,b in P); n=sum(len(norm(a)) for a,_ in P); return round(100*e/n,1),n
M={x['id']:x for x in json.load(open('/root/lips/data/mosi.json'))}; A={x['id']:x for x in json.load(open('en/list.json'))}
import glob
R={}
for f in glob.glob('/root/lips/out/lips_*.jsonl')+glob.glob('en/lips-l*.jsonl'):
    for l in open(f): r=json.loads(l); t=r['text']; t=t if isinstance(t,str) else (t[0][0] if t and isinstance(t[0],(list,tuple)) else str(t)); R[r['id']]=t
for n,S in (('MOSI choose',{k:x for k,x in M.items() if x['half']=='choose'}),('new AVSpeech',A)):
    P=[(x['ref'],R[k]) for k,x in S.items() if k in R]; w=[wer([p])[0] for p in P]; print(n,len(P),wer(P),'whole film right: %.0f%%'%(100*np.mean([v==0 for v in w])))
V={r['id']:r for r in map(json.loads,open('mv/lips.jsonl'))}; S=json.load(open('mv/agreed.json'))['clips']
for s in ('mosi','av'):
    Y=[x for x in S if x['set']==s and V.get(x['id'],{}).get('status')=='ok' and x['id'] in R]; f=[(x['ref'],R[x['id']]) for x in Y]; m=[(x['ref'],V[x['id']]['text']) for x in Y]
    rng=np.random.default_rng(1); sp=sorted({x['spk'] for x in Y}); ix={k:[i for i,x in enumerate(Y) if x['spk']==k] for k in sp}; e=lambda P:np.array([[L.distance(norm(a),norm(b)),len(norm(a))] for a,b in P],float); ef,em=e(f),e(m); q=[]
    for _ in range(3000):
        i=[j for k in rng.choice(len(sp),len(sp)) for j in ix[sp[k]]]; q.append(ef[i,0].sum()/em[i,0].sum())
    print(s,len(Y),'films',len(sp),'people | FLARE',wer(f),'whole films right %d%%'%(100*np.mean(ef[:,0]==0)),'| MultiVSR',wer(m),'whole %d%%'%(100*np.mean(em[:,0]==0)),'| FLARE/MultiVSR %.2f (%.2f to %.2f)'%(ef[:,0].sum()/em[:,0].sum(),*np.percentile(q,[2.5,97.5])))
