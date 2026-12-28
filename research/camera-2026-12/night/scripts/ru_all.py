import json,sys,numpy as np; sys.path[:0]=['/root/ag3/A-russian/A-russian']; from common import words_for_lang; from rapidfuzz.distance import Levenshtein as L
import importlib.util; s=importlib.util.spec_from_file_location('wtl','/root/ag1/0-when/when_to_look.py'); W=importlib.util.module_from_spec(s); sys.modules['wtl']=W; s.loader.exec_module(W)
X=[c for c in json.load(open('ru/agreed-all.json'))['clips'] if c['half']=='decide']; F={c['id'] for c in json.load(open('ru/agreed-face.json'))['clips']}
H={(r['id'],r['cond']):r['text'] for r in map(json.loads,open('ru/heard.jsonl'))}; G={(r['id'],r['cond']):r['text'] for r in map(json.loads,open('ru/g_decide.jsonl')) if r.get('cfg')=='own'}
T=W.Thresholds(min_voice_over_room_db=8.0,min_voicing=.45); w=lambda t:words_for_lang(t,'ru'); look={}; print(len(G))
for c in X:
    for k in ('quiet','cafe5','cafe0'):
        y=np.load(f"ru/mix/{k}/{c['id']}.npy").astype('f4'); y=y/32768 if np.abs(y).max()>2 else y; look[c['id'],k]=W.decide(y,16000,T).look
def cnt(ids,ks,fn):
    P={}
    for c in X:
        if c['id'] not in ids: continue
        r=w(c['ref']); q=P.setdefault(c['spk'],np.zeros(3))
        for k in ks: a=H[c['id'],k]; b=fn(c['id'],k); q+= [L.distance(r,w(a)),L.distance(r,w(b)),len(r)]
    A=np.array(list(P.values())); rng=np.random.default_rng(1); D=[(lambda t:100*(t[1]-t[0])/t[2])(A[rng.integers(0,len(A),len(A))].sum(0)) for _ in range(5000)]; t=A.sum(0); return '%.1f -> %.1f (%.1f%% fewer) gap %+.1f (%+.1f to %+.1f)'%(100*t[0]/t[2],100*t[1]/t[2],100*(1-t[1]/t[0]),100*(t[1]-t[0])/t[2],*np.percentile(D,[2.5,97.5]))
al={c['id'] for c in X}; own=lambda i,k:G.get((i,k),H[i,k]); gate=lambda i,k: own(i,k) if look[i,k] else H[i,k]
for n,S in (('with a face',al&F),('all films',al)):
    print(n,len(S)); 
    for t,ks in (('cafe',('cafe5','cafe0')),('quiet',('quiet',))): print(' ',t,'always:',cnt(S,ks,own),'| with the 8 dB line:',cnt(S,ks,gate),'| looks at %.0f%%'%(100*np.mean([look[i,k] for i in S for k in ks])))
