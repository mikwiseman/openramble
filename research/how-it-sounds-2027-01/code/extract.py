"""extract.py SET: writes out/SET.npz with the numbers of every clip under five kinds of microphone"""
import sys,csv,glob,os,hashlib,collections,numpy as np,time
from multiprocessing import Pool
import feat
NUM=os.environ.get('NUM'); D='/srv/run/voice-tone/data/'; sha=lambda s:hashlib.sha256(s.encode()).hexdigest()
def index(S):
    r=[]
    if S=='emoz':
        A=D+'emozionalmente-audb/'; t={x['file']:dict(x) for x in csv.DictReader(open(A+'db.files.csv'))}
        for k in ('desired','votes'):
            for f in glob.glob(A+f'db.emotion.categories.*.{k}.csv'):
                for x in csv.DictReader(open(f)): t[x['file']][k]=x['emotion'] if k=='desired' else {a:int(b) for a,b in x.items() if a!='file'}
        for f,x in t.items(): r.append((A+f,x['speaker'],x['desired'],repr(x['votes'])))
    elif S=='avid': r=[(f,os.path.basename(f).split('_')[0],f.split('_')[-1][:-5],os.path.basename(f)) for f in sorted(glob.glob(D+'avid/*.flac'))]
    elif S=='pe':
        for x in csv.DictReader(open(D+'pe/metadata.csv')):
            f=D+'pe/'+x['file_name']
            if os.path.exists(f): r.append((f,x['participant_id'],x['emoji'] or 'none',repr((x['ex1_intent'],x['ex2_interpretation']))))
    elif S=='emodb': 
        A=D+'emodb-audb/'; r=[(f,os.path.basename(f)[:2],{'W':'anger','L':'boredom','E':'disgust','A':'fear','F':'happiness','T':'sadness','N':'neutral'}[os.path.basename(f)[5]],'') for f in sorted(glob.glob(A+'wav/*.wav'))]
    elif S=='cremad':
        for f in sorted(glob.glob('/srv/run/tone/data/cremad/AudioWAV/*.wav')):
            b=os.path.basename(f)[:-4].split('_')
            try: x=feat.load(f)
            except Exception: continue
            e=np.sort((x[:len(x)//800*800].reshape(-1,800)**2).mean(1)) if len(x)>1600 else np.zeros(1)
            r.append((f,b[0],b[2],repr(float(10*np.log10(e[int(.9*len(e))]+1e-12)))))
    elif S in('libri','lombard'):
        for f in sorted(glob.glob(D+('libritts-dev' if S=='libri' else 'lombard')+'/**/*.flac',recursive=True)):
            b=os.path.basename(f); r.append((f,b.split('_')[0],('plain' if '_p_' in b else 'noise') if S=='lombard' else 'ordinary',b))
    elif S in('cven','cvru'):
        import pyarrow.parquet as pq
        n=0
        for p in sorted(glob.glob(D+f'cv/t{S[2:]}-*.parquet')):
            c=pq.read_table(p,columns=['client_id','audio','path']).to_pylist(); g=collections.defaultdict(list)
            for x in c: g[x['client_id']].append(x)
            for k,v in g.items():
                if len(v)>=6: r+=[(x['audio']['bytes'],k,'ordinary',x['path']) for x in sorted(v,key=lambda x:sha(x['path'] or ''))[:10]]
    elif S=='resd':
        import pyarrow.parquet as pq
        for p in sorted(glob.glob(D+'resd/*.parquet')):
            for x in pq.read_table(p).to_pylist(): r.append((x['speech']['bytes'],x['path'].split('/')[0]+'|'+x['emotion'],x['emotion'],x['name']))
    return r
def one(a):
    i,(src,*_)=a
    try: x=feat.load(src)
    except Exception as e: return i,None,0
    if len(x)>16000*20: x=x[:16000*20]
    out=[]
    for k in feat.KINDS:
        y=(feat.numbers if NUM else feat.take)(feat.changed(x,k,i*7+feat.KINDS.index(k))); out.append(y if y is not None else np.full(23 if NUM else len(feat.NAMES),np.nan,np.float32))
    return i,np.array(out),len(x)/16000
if __name__=='__main__':
    for S in sys.argv[1:]:
        t=time.time(); R=index(S)
        with Pool(int(os.environ.get('N','3'))) as p: o=p.map(one,list(enumerate(R)),chunksize=32)
        ok=[i for i,v,_ in o if v is not None]
        np.savez_compressed(f'/srv/run/voice-tone/out/{S}{"-num" if NUM else ""}.npz',X=np.array([o[i][1] for i in ok]),sec=np.array([o[i][2] for i in ok]),
          person=np.array([R[i][1] for i in ok]),label=np.array([R[i][2] for i in ok]),note=np.array([R[i][3] or '' for i in ok]))
        print(S,len(R),'clips',len(ok),'read',len({R[i][1] for i in ok}),'people',round(time.time()-t),'s',flush=True)
