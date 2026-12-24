"""100 English sentences (LibriSpeech test-clean, 40 readers) and 100 Russian ones (Common Voice 17 test, 50 readers),
each with other recordings of the same reader to teach Voice Lock."""
import glob, io, json, random, re, collections, numpy as np, soundfile as sf, pyarrow.parquet as pq, os
from scipy.signal import resample_poly
from math import gcd
D=os.environ['MUSIC_DIR'].rstrip('/')+'/'; O=D+'speech/'; os.makedirs(O,exist_ok=True)
rng=random.Random(20261223)
def dec(b):
    x,sr=sf.read(io.BytesIO(b),dtype='float32'); x=x if x.ndim==1 else x.mean(1)
    if sr!=16000: g=gcd(sr,16000); x=resample_poly(x,16000//g,sr//g).astype('float32')
    return x
def trim(x):
    f=320; n=len(x)//f; e=np.sqrt((x[:n*f].reshape(n,f)**2).mean(1)); th=max(e.max()*0.03,np.percentile(e,10)*2)
    k=np.where(e>th)[0]; a=max(0,k[0]-5); b=min(n,k[-1]+6); return x[a*f:b*f]
def active(x):
    f=320; n=len(x)//f; e=(x[:n*f].reshape(n,f)**2).mean(1); return (e>e.max()*0.003).sum()*0.02
rows=[]
def take(lang,who,items,k,lo,hi):
    """items: (id, text, bytes). k sentences of lo..hi s; the rest teaches the Lock, 14 s of voice at least."""
    items=items[:]; rng.shuffle(items); test=[]; rest=[]
    for i,t,b in items:
        x=trim(dec(b)); s=len(x)/16000
        (test if len(test)<k and lo<=s<=hi and len(t.split())>=6 else rest).append((i,t,x))
    if len(test)<k: return False
    en=[]; v=0
    for i,t,x in rest:
        if len(x)<16000*1.5: continue
        x=x/np.sqrt((x**2).mean())*0.05
        en+= [x,np.zeros(4800,'float32')]; v+=active(x)
        if v>=14: break
    if v<14: return False
    ep=f'{O}{lang}-{who}-voice.wav'; sf.write(ep,np.clip(np.concatenate(en),-1,1),16000,subtype='PCM_16')
    for i,t,x in test:
        p=f'{O}{lang}-{i}.wav'; sf.write(p,np.clip(x/np.sqrt((x**2).mean())*0.05,-1,1),16000,subtype='PCM_16')
        rows.append(dict(id=f'{lang}-{i}',lang=lang,who=f'{lang}-{who}',text=t,wav=p,enroll=ep,seconds=round(len(x)/16000,2)))
    return True
by=collections.defaultdict(list)
for r in pq.read_table(D+'ls/test-clean.parquet').to_pylist(): by[r['speaker_id']].append((r['id'],r['text'].lower(),r['audio']['bytes']))
sp=sorted(by); rng.shuffle(sp); n=0
for j,s in enumerate(sp):
    k=3 if j<20 else 2
    if take('en',s,by[s],k,4,12): n+=k
print('en',n)
by=collections.defaultdict(list)
for f in sorted(glob.glob(D+'cv/*.parquet')):
    for r in pq.read_table(f,columns=['client_id','sentence','audio','up_votes','down_votes','path']).to_pylist():
        if r['down_votes']==0: by[r['client_id']].append((os.path.basename(r['audio']['path'] or r['path']).rsplit('.',1)[0],r['sentence'],r['audio']['bytes']))
sp=sorted(s for s in by if len(by[s])>=8); rng.shuffle(sp); n=0; w=0
for s in sp:
    if n>=100: break
    if take('ru',f'{w:03d}',by[s],2,3.5,12): n+=2; w+=1
print('ru',n)
json.dump(rows,open(D+'speech.json','w'),ensure_ascii=False,indent=1)
print(len(rows), np.mean([r['seconds'] for r in rows if r['lang']=='en']), np.mean([r['seconds'] for r in rows if r['lang']=='ru']), {l:sum(len(r['text'].split()) for r in rows if r['lang']==l) for l in ('en','ru')})
