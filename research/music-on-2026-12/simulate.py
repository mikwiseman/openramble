"""A take as the microphone hears it while the loudspeakers play. A SIMULATION: rooms by the image method
(pyroomacoustics), two loudspeakers 40-60 cm from the microphone, high-pass and soft clipping before the room,
20-200 ms of delay, +-50 ppm between the two clocks, a noise floor 32 dB under the voice.
Loudness = active speech over the played sound, both measured at the microphone: +15, +5, -5 dB."""
import io, json, os, random, subprocess, sys, urllib.request, zipfile, numpy as np, soundfile as sf, pyroomacoustics as pra
from scipy.signal import butter, coherence, welch, sosfilt, resample_poly, fftconvolve
from scipy.interpolate import CubicSpline
D=os.environ['MUSIC_DIR'].rstrip('/')+'/'; HERE=os.path.dirname(os.path.abspath(__file__)); T=D+'takes/'; os.makedirs(T,exist_ok=True)
FS=16000; HIST=14400; PAD=2*FS; SPEECH=10**(-26/20)
HARD=float(sys.argv[3]) if len(sys.argv)>3 else 0  # a loudspeaker that is much less honest, and a person who moves
STEPS={'quiet':15,'normal':5,'loud':-5}; DRIVE={'quiet':0.25,'normal':0.6,'loud':1.5}
ROOMS=[('small',(3.0,2.6,2.5),.30),('middle',(5.0,4.0,2.7),.45),('large',(7.5,6.0,3.0),.60)]
speech=json.load(open(D+'speech.json')); music=json.load(open(HERE+'/tracks.json'))
songs=[m for m in music if m['kind']=='song']; ins=[m for m in music if m['kind']=='instrumental']
flv={l:sorted((lambda d:[os.path.join(r,f) for r,_,fs in os.walk(d) for f in fs if f.endswith('.wav')])(D+f'fleurs/{l}')) for l in ('en','ru')}
def rms(x): return float(np.sqrt(np.mean(x**2))+1e-12)
def active_rms(x):
    f=320; n=len(x)//f; e=(x[:n*f].reshape(n,f)**2).mean(1); return float(np.sqrt(e[e>e.max()*0.003].mean()))
class Remote(io.RawIOBase):
    """fma_small.zip (7.7 GB, Free Music Archive) read in pieces: only the songs that are needed"""
    U='https://os.unil.cloud.switch.ch/fma/fma_small.zip'
    def __init__(s): s.p=0; s.b=(0,b''); s.n=int(urllib.request.urlopen(urllib.request.Request(s.U,method='HEAD')).headers['content-length'])
    def seekable(s): return True
    def readable(s): return True
    def tell(s): return s.p
    def seek(s,o,w=0): s.p={0:0,1:s.p,2:s.n}[w]+o; return s.p
    def read(s,k=-1):
        k=min(k if k>=0 else s.n,s.n-s.p); a,b=s.b
        if k<=0: return b''
        if not (a<=s.p and s.p+k<=a+len(b)):
            q=urllib.request.Request(s.U,headers={'Range':f'bytes={s.p}-{min(s.n,s.p+max(k,1<<20))-1}'}); s.b=(s.p,urllib.request.urlopen(q,timeout=60).read()); a,b=s.b
        o=s.p-a; s.p+=k; return b[o:o+k]
def track(i):
    w=f'{D}fma/clips/{i:06d}.wav'
    if not os.path.exists(w):
        global ZIP
        try: ZIP
        except NameError: ZIP=zipfile.ZipFile(Remote())
        os.makedirs(os.path.dirname(w),exist_ok=True); t=f'{w[:-4]}.{os.getpid()}'
        open(t+'.mp3','wb').write(ZIP.read(f'fma_small/{i//1000:03d}/{i:06d}.mp3'))
        subprocess.run(['ffmpeg','-v','error','-y','-i',t+'.mp3','-ar','48000','-ac','2',t+'.wav'],check=True); os.replace(t+'.wav',w); os.remove(t+'.mp3')
    return w
def played48(kind,lang,n48,rng):
    """stereo 48 kHz, -18 dBFS, and what it was"""
    if kind=='talk':
        out=[]; k=0; names=[]
        while k<n48+4800:
            p=rng.choice(flv[lang]); x,sr=sf.read(p,dtype='float32'); assert sr==16000
            x=resample_poly(x/ max(1e-6,active_rms(x))*0.1,3,1); names.append(os.path.basename(p)); out.append(x); k+=len(x)
        x=np.concatenate(out); o=rng.randrange(0,max(1,min(len(out[0])//2,len(x)-n48))); x=x[o:o+n48]; x=np.stack([x,x],1); name='+'.join(names)
    else:
        m=rng.choice(songs if kind=='song' else ins); x,sr=sf.read(track(m['id']),dtype='float32'); assert sr==48000
        o=rng.randrange(0,max(1,len(x)-n48)); x=x[o:o+n48]; name=f"fma {m['id']} {m['artist']}: {m['title']} ({m['license']})"
        if len(x)<n48: x=np.concatenate([x,np.zeros((n48-len(x),2),'float32')])
    return x/max(1e-6,rms(x))*10**(-18/20), name
def squeezed(x):
    """What a small computer's own sound chip does after the point where the played sound can be copied: three bands,
    each turned down up to 10 dB when it gets loud (5 ms), and back up in 150 ms."""
    out=0
    for b in (butter(2,350,'low',fs=48000,output='sos'),butter(2,(350,2500),'band',fs=48000,output='sos'),butter(2,2500,'high',fs=48000,output='sos')):
        y=sosfilt(b,x); n=len(y)//48; e=np.sqrt((y[:n*48].reshape(n,48)**2).mean(1))+1e-9; g=np.empty(n); v=0.; th=20*np.log10(rms(y))-6
        for i,d in enumerate(np.clip((20*np.log10(e)-th)*.7,0,10)): v+=(d-v)*(.2 if d>v else 1/150); g[i]=v
        out=out+y*10**(-np.interp(np.arange(len(y)),np.arange(n)*48+24,g)/20)
    return out
def distortion(x,y):
    """how much of y no fixed filter can make from x, in dB under what one can"""
    f,c=coherence(x,y,48000,nperseg=4096); _,p=welch(y,48000,nperseg=4096); b=f<8000; c=np.nan_to_num(c[b]); p=p[b]
    return round(float(10*np.log10(((1-c)*p).sum()/max(1e-20,(c*p).sum()))),1)
def geometry(rng):
    name,dim,rt=rng.choice(ROOMS); ab,order=pra.inverse_sabine(rt,dim)
    mic=np.array([dim[0]*rng.uniform(.35,.65),rng.uniform(.75,1.0),.80]); r=pra.ShoeBox(dim,fs=FS,materials=pra.Material(ab),max_order=min(order,40)); r.add_microphone(mic)
    r.add_source(mic+[rng.uniform(-.1,.1),rng.uniform(.45,.6),rng.uniform(.30,.42)])      # the mouth, about 60-70 cm
    for side in (-1,1):                                                                    # loudspeakers, 40-60 cm
        d=rng.uniform(.40,.60); a=rng.uniform(.75,1.0); r.add_source(mic+[side*d*a,-d*np.sqrt(max(0,1-a*a-.01)),d*.1])
    r.compute_rir(); return name,rt,[np.asarray(h,'float64') for h in r.rir[0]]
def make(i,s,kinds_steps):
    rng=random.Random(f"{s['id']}|1"); room,rt,(hv,hl,hr)=geometry(rng); lag=rng.uniform(.020,.200); ppm=rng.uniform(-50,50); hp=rng.uniform(130,250)
    nr=np.random.default_rng(i); x,_=sf.read(s['wav'],dtype='float64'); n=len(x)+2*PAD
    v=np.zeros(n); y=fftconvolve(x,hv); m=min(len(y),n-PAD); v[PAD:PAD+m]=y[:m]; v*=SPEECH/active_rms(v[PAD:PAD+len(x)])
    def floor(k):
        w=nr.standard_normal(k); w=sosfilt(butter(1,1200,fs=FS,output='sos'),w)+.25*w; return w/rms(w)*SPEECH*10**(-32/20)
    noise=floor(n); sf.write(T+s['id']+'.none.wav',np.clip(v+noise,-1,1),FS,subtype='PCM_16')
    e,_=sf.read(s['enroll'],dtype='float64'); ep=T+s['id']+'.voice.wav'
    ey=fftconvolve(e,hv)[:len(e)]; ey*=SPEECH/active_rms(ey); sf.write(ep,np.clip(ey+floor(len(ey)),-1,1),FS,subtype='PCM_16')
    row=dict(s,take=T+s['id']+'.none.wav',voice=ep,room=room,rt60=rt,delay_ms=round(lag*1000,1),ppm=round(ppm,1),plays={})
    for kind,steps in kinds_steps.items():
        kr=random.Random(f"{s['id']}|{kind}"); p48,name=played48(kind,s['lang'],n*3+HIST,kr)  # it already played before the key
        ref=resample_poly(p48[HIST:],1,3,axis=0)[:n]; sf.write(T+f"{s['id']}.{kind}.play.wav",np.clip(ref.mean(1),-1,1),FS,subtype='PCM_16'); sf.write(T+f"{s['id']}.{kind}.play2.wav",np.clip(ref,-1,1),FS,subtype='PCM_16')
        t=np.arange(n*3+HIST)/48000; at=(np.arange(n*3)/48000-lag)*(1+ppm*1e-6)+HIST/48000; row['plays'][kind]=dict(name=name)
        for step in steps:
            g=DRIVE[step]/(4*10**(-18/20)); sp=[]                                          # peaks (12 dB over the mean) reach DRIVE
            for c in (0,1):
                z=sosfilt(butter(2,hp,'high',fs=48000,output='sos'),p48[:,c]); lin=z; z=np.tanh(g*z)/g if not HARD else np.tanh(HARD*g*(q:=squeezed(z)*rms(z)/rms(squeezed(z))))/(HARD*g)
                if c==0:
                    row['plays'][kind][step+'_distortion_db']=distortion(lin,z)
                w=CubicSpline(t,z)(np.clip(at,0,None)); sp.append(resample_poly(w,1,3)[:n])
            e2=fftconvolve(sp[0],hl)[:n]+fftconvolve(sp[1],hr)[:n]
            if HARD:  # the person moves a little in front of the loudspeakers: one more reflection whose way changes by 5 cm
                k=np.arange(n); u=k-(.0035+.000075*np.sin(2*np.pi*rng.uniform(.2,.5)*k/FS+rng.uniform(0,6)))*FS; e2=e2+.25*CubicSpline(k,e2)(np.clip(u,0,None))
            e2*=SPEECH*10**(-STEPS[step]/20)/rms(e2); sf.write(T+f"{s['id']}.{kind}.{step}.wav",np.clip(v+e2+noise,-1,1),FS,subtype='PCM_16')
    return row
if __name__=='__main__':
    from concurrent.futures import ProcessPoolExecutor
    shard,shards=(int(x) for x in sys.argv[1].split('/')); procs=int(sys.argv[2])
    todo=[]; K=('song','instrumental','talk')
    for i,s in enumerate(speech):
        if i%shards!=shard: continue
        ks={k:['normal'] for k in K}; ks[K[i%3]]=['normal'] if HARD else ['quiet','normal','loud']; todo.append((i,s,ks))
    with ProcessPoolExecutor(procs) as ex: rows=list(ex.map(make,*zip(*todo)))
    json.dump(rows,open(D+'takes.json','w'),ensure_ascii=False,indent=1); print(len(rows))
