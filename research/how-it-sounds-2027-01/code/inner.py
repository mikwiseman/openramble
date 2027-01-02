"""inner.py SET...: averages of Voice 5's inner layers, clean and under one changed microphone (cremad: clean only, with clip ids)"""
import os,sys,subprocess,struct,numpy as np,time
from multiprocessing import Pool
import feat,extract
M='/srv/run/aim/models/voice/openramble-voice-v5-Q8_0.gguf'; P=None
def one(a):
    global P
    i,(src,*_),only_clean=a
    if P is None: P=subprocess.Popen(['/srv/run/voice-tone/code/pool',M],stdin=subprocess.PIPE,stdout=subprocess.PIPE)
    try: x=feat.load(src)[:16000*12]
    except Exception: return i,None,None
    k=feat.KINDS[1+i%4]; o=[]
    for y in[feat.changed(x,'clean',0)]+([] if only_clean else [feat.changed(x,k,i*7+feat.KINDS.index(k))]):
        y=np.asarray(y,np.float32); P.stdin.write(struct.pack('i',len(y))+y.tobytes()); P.stdin.flush(); o.append(np.frombuffer(P.stdout.read(32768),np.float32))
    return i,np.array(o,np.float16),k
if __name__=='__main__':
    for S in sys.argv[1:]:
        t=time.time(); R=extract.index(S)
        if S in('cvru','cven'):
            n={}; K=[]
            for r in R:
                n[r[1]]=n.get(r[1],0)+1
                if n[r[1]]<=6: K.append(r)
            R=K
        with Pool(6) as p: o=p.map(one,[(i,r,S=='cremad') for i,r in enumerate(R)],chunksize=16)
        ok=[i for i,v,_ in o if v is not None and np.isfinite(v).all() and np.abs(v[0]).sum()>0]
        more=dict(id=np.array([os.path.basename(R[i][0])[:-4] for i in ok])) if S=='cremad' else {}
        np.savez(f'/srv/run/voice-tone/out/{S}-in.npz',**more,X=np.array([o[i][1] for i in ok]),kind=np.array([o[i][2] for i in ok]),person=np.array([R[i][1] for i in ok]),label=np.array([R[i][2] for i in ok]),note=np.array([R[i][3] or '' for i in ok]))
        print(S,len(R),len(ok),round(time.time()-t),'s',flush=True)
