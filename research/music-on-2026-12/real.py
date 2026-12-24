"""Real rooms, real loudspeakers, real people: recordings of the Microsoft AEC Challenge (CC BY 4.0, FLAC copy
richiejp/aec-challenge-16k, real/shard_0000.tar) unpacked to $MUSIC_DIR/aec/raw. Each device recorded its microphone and,
beside it, what it played: a voice. Three recordings of a device are used: only the loudspeaker speaks; it speaks while the
person speaks; only the person speaks (this one teaches Voice Lock)."""
import glob, json, os, random, sys, numpy as np, soundfile as sf
sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)))
from long_echo import cancel
D=os.environ['MUSIC_DIR'].rstrip('/')+'/aec/'
def one(g):
    r={}; J=[]; L=[]
    def wav(name,x): p=f'{D}wav/{g}.{name}.wav'; sf.write(p,np.clip(x,-1,1),16000,subtype='PCM_16'); return p
    near,sr=sf.read(f'{D}raw/{g}_nearend_singletalk_mic.flac'); assert sr==16000; v=wav('voice',near)
    for what,f in (('far','farend_singletalk'),('both','doubletalk')):
        m,_=sf.read(f'{D}raw/{g}_{f}_mic.flac'); p,_=sf.read(f'{D}raw/{g}_{f}_lpb.flac'); n=min(len(m),len(p)); m,p=m[:n],p[:n]
        mw,pw=wav(what,m),wav(what+'.play',p); y,rep=cancel(m,np.stack([p,p],1)); xw=wav(what+'.long',y) if rep['applied'] else mw; sw=wav(what+'.more',cancel(m,np.stack([p,p],1),over=5)[0]) if rep['applied'] else mw
        db=lambda x:round(float(20*np.log10(np.sqrt((x**2).mean())+1e-9)),1)
        L.append(dict(id=f'{g}|{what}',seconds=n/16000,mic_db=db(m),play_db=db(p),after_db=db(y),near_db=db(near),near_s=len(near)/16000,**rep))
        J.append(dict(id=f'{g}|{what}|play|-',mic=pw,lock=False))
        for lock in (False,True):
            k=dict(lock=lock,enroll=v); o='on' if lock else 'off'
            J+= [dict(id=f'{g}|{what}|b|{o}',mic=mw,**k),dict(id=f'{g}|{what}|d|{o}',mic=mw,play=pw,echo=True,skip_same=True,**k),dict(id=f'{g}|{what}|x|{o}',mic=xw,**k),dict(id=f'{g}|{what}|s|{o}',mic=sw,**k)]
    # headphones: the person alone at the microphone, the other recording's sound in the ears
    p,_=sf.read(f'{D}raw/{g}_farend_singletalk_lpb.flac'); n=min(len(near),len(p)); mw,pw=wav('near',near[:n]),wav('near.play',p[:n]); y,rep=cancel(near[:n],np.stack([p[:n]]*2,1))
    L.append(dict(id=f'{g}|near',seconds=n/16000,**rep)); k=dict(lock=False); J+=[dict(id=f'{g}|near|b|off',mic=mw,**k),dict(id=f'{g}|near|d|off',mic=mw,play=pw,echo=True,skip_same=True,**k)]
    if rep['applied']: J.append(dict(id=f'{g}|near|x|off',mic=wav('near.long',y),**k))
    return J,L
if __name__=='__main__':
    from concurrent.futures import ProcessPoolExecutor
    have={os.path.basename(f)[:-5] for f in glob.glob(D+'raw/*.flac')}; need=['farend_singletalk_mic','farend_singletalk_lpb','doubletalk_mic','doubletalk_lpb','nearend_singletalk_mic']
    gs=sorted(h[:-len('_sweep_mic')] for h in have if h.endswith('_sweep_mic')); gs=[g for g in gs if all(f'{g}_{n}' in have for n in need)]
    print(len(gs),'devices'); random.Random(5).shuffle(gs); a,b=(int(x) for x in sys.argv[3].split('/')); gs=gs[:int(sys.argv[1])][a::b]
    with ProcessPoolExecutor(int(sys.argv[2])) as ex: R=list(ex.map(one,gs))
    open(D+'jobs.jsonl','w').write(''.join(json.dumps(j)+'\n' for J,_ in R for j in J)); json.dump([x for _,L in R for x in L],open(D+'real.json','w'),indent=1)
