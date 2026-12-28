"""Lays the loudspeaker-only recording of a real device over its person-only recording, at several levels, and writes the
jobs for reader. python -I turn_down.py RAW_DIR OUT_DIR"""
import glob,json,os,random,sys,numpy as np,soundfile as sf
RAW,OUT=(p.rstrip('/')+'/' for p in sys.argv[1:3]); os.makedirs(OUT+'wav',exist_ok=True)
NEED=('farend_singletalk_mic','farend_singletalk_lpb','nearend_singletalk_mic')
every=sorted(os.path.basename(f)[:-len('_sweep_mic.flac')] for f in glob.glob(RAW+'*_sweep_mic.flac'))
every=[g for g in every if all(os.path.exists(f'{RAW}{g}_{n}.flac') for n in NEED)]
last=list(every); random.Random(5).shuffle(last); seen,fresh=last[:160],last[160:]   # real.py's own drawing, see the check below
random.Random(113).shuffle(seen); random.Random(113).shuffle(fresh)
sets=dict(choose=seen[:40],decide=fresh[:120])
db=lambda x:round(float(20*np.log10(np.sqrt((x**2).mean())+1e-9)),1)
def pauses(far,play):
    """the far recording where nothing has been played for half a second, repeated to its length; None if there is too little"""
    w=160; n=len(play)//w; e=np.sqrt((play[:n*w].reshape(n,w)**2).mean(1)); loud=e>10**(-60/20); quiet=np.ones(n,bool)
    for i in np.flatnonzero(loud): quiet[i:i+50]=False
    runs=[]; i=0
    while i<n:
        if quiet[i]:
            j=i
            while j<n and quiet[j]: j+=1
            if j-i>=30: runs.append(far[i*w:j*w])
            i=j
        else: i+=1
    if not runs or sum(map(len,runs))<8000: return None
    x=max(runs,key=len)[:]; f=np.linspace(0,1,160); y=x.copy()
    while len(y)<len(far)+16000*4: y=np.concatenate([y[:-160],y[-160:]*(1-f)+x[:160]*f,x[160:]])
    return y
info={}; jobs=dict(choose=[],decide=[])
for name,gs in sets.items():
    for g in gs:
        near,a=sf.read(f'{RAW}{g}_nearend_singletalk_mic.flac'); far,b=sf.read(f'{RAW}{g}_farend_singletalk_mic.flac'); play,c=sf.read(f'{RAW}{g}_farend_singletalk_lpb.flac'); assert a==b==c==16000
        n=len(near); m=min(len(far),len(play)); far,play=far[:m],play[:m]; over=0
        def fit(x):
            return x[:n] if len(x)>=n else np.concatenate([x,np.zeros(n-len(x))])
        def wav(k,x):
            global over
            p=f'{OUT}wav/{g}.{k}.wav'; sf.write(p,np.clip(x,-1,1),16000,subtype='PCM_16'); return p
        v=wav('nothing',near); J=[('nothing',v)]
        for d in (0,-10,-15,-20): J.append((str(d),wav(str(d),near+10**(d/20)*fit(far))))
        q=pauses(far,play)
        if q is not None: J.append(('noise',wav('noise',near+fit(q))))
        for k,p in J:
            for lock in (False,True): jobs[name].append(dict(id=f"{g}|{k}|{'on' if lock else 'off'}",mic=p,lock=lock,enroll=v))
        jobs[name].append(dict(id=f'{g}|play|off',mic=wav('play',fit(play)),lock=False))
        info[g]=dict(set=name,near_db=db(near),far_db=db(fit(far)),play_db=db(play),noise_db=None if q is None else db(q),near_s=n/16000,far_s=m/16000,clipped=float((abs(near+fit(far))>1).mean()))
for k,v in jobs.items(): open(f'{OUT}{k}.jsonl','w').write(''.join(json.dumps(j)+'\n' for j in v))
json.dump(info,open(OUT+'info.json','w'),indent=1); print({k:(len(v),len(jobs[k])) for k,v in sets.items()},'devices in all',len(every),'| with a noise control',sum(x['noise_db'] is not None for x in info.values()))
