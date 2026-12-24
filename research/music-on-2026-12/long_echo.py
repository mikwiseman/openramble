"""A stronger canceller than the app's, to ask whether subtracting could work at all: both channels of what was played,
about 300 ms of room instead of 16 ms, the delay (up to 400 ms) and the drift of the clocks found by itself, and a
least-squares fit in every frequency that trusts a moment less the louder the voice is in it. It sees the whole take
at once, so it is what an offline canceller could reach, not a live one."""
import json, os, sys
import numpy as np
from scipy.signal import stft, istft
FS=16000; N=512; H=128
def _phat(mic,ref,ppms,lo=-320,hi=6400):
    n=len(mic); L=1<<int(np.ceil(np.log2(n+hi+N))); f0=np.fft.rfft(mic,L); best=(0,0,0.)
    t=np.arange(n)/1.0
    for p in ppms:
        x=np.interp(t*(1+p*1e-6),t,ref); c=f0*np.conj(np.fft.rfft(x,L)); w=np.abs(c); k=np.arange(len(c))*FS/L
        g=np.fft.irfft(np.where((k>200)&(k<6000),c/(w+1e-3*w.mean()),0),L); s=np.abs(np.concatenate([g[lo:],g[:hi]])); i=int(s.argmax()); z=float(s[i]/s.std())
        if z>best[2]: best=(i+lo,p,z)
    return best
def suppressed(E,Yh,over,low=.05):
    """Turns down what is left where it looks like the rest of the echo: how much is left of it in each frequency is read
    from the quieter half of the moments, so that the voice does not count as echo."""
    sm=lambda P:np.apply_along_axis(np.convolve,1,P,np.ones(3)/3,'same')
    Pe=sm(np.abs(E)**2); Py=sm(np.abs(Yh)**2); tail=Py.copy()
    for t in range(1,Py.shape[1]): tail[:,t]=np.maximum(Py[:,t],.75*tail[:,t-1])
    a=np.empty(len(E))
    for f in range(len(E)): k=tail[f]>.01*tail[f].max(); a[f]=np.percentile((Pe[f]/(tail[f]+1e-20))[k],25)
    a=np.convolve(np.pad(a,4,'edge'),np.ones(9)/9,'valid'); g=np.sqrt(np.maximum(low**2,1-over*np.minimum(a,1)[:,None]*tail/(Pe+1e-20)))
    return E*sm(g)
def cancel(mic,ref,taps_ms=300,iters=4,ridge=1e-3,mono=False,over=0):
    """mic (n,), ref (n,2) -> cleaned, report. With over > 0 what is left of the echo is turned down as well"""
    mic=np.asarray(mic,'float64'); ref=np.asarray(ref,'float64'); n=len(mic); m=ref.mean(1)
    rep=dict(applied=False)
    if np.sqrt((m**2).mean())<0.002: return mic,rep
    lag,ppm,z=_phat(mic,m,range(-100,101,10))
    lag,ppm,z=_phat(mic,m,range(ppm-8,ppm+9,2))
    rep.update(lag=lag,ppm=ppm,peak=round(z,1))
    if z<12: return mic,rep                       # nothing of it reaches the microphone
    if mono or np.sqrt(((ref[:,0]-ref[:,1])**2).mean())<1e-3*np.sqrt((m**2).mean()): ref=m[:,None]
    s=lag-64; t=np.arange(n); X=[]
    for c in range(ref.shape[1]):
        # frames of the played sound where the microphone hears them, turned by the drift
        x=np.zeros(n); a=t-s; ok=(a>=0)&(a<n); x[ok]=ref[a[ok],c]
        _,tt,S=stft(x,FS,'hann',N,N-H,boundary='zeros',padded=True); f=np.arange(S.shape[0])*FS/N
        X.append(S*np.exp(2j*np.pi*f[:,None]*(tt[None,:]*ppm*1e-6)))
    _,_,Y=stft(mic,FS,'hann',N,N-H,boundary='zeros',padded=True); F,T=Y.shape; K=int(taps_ms/1000*FS/H)+2
    A=np.zeros((F,T,K*len(X)),complex)
    for c,S in enumerate(X):
        for k in range(K):
            d=k-1                                  # one frame ahead, for the overlap of the windows
            if d<0: A[:,:T+d,c*K+k]=S[:,-d:]
            else: A[:,d:,c*K+k]=S[:,:T-d]
    prior=np.tile(10**(np.maximum(0,np.arange(K)-2)*H/FS*1000/300*2),len(X)); E=Y.copy()   # later echoes are expected weaker
    for _ in range(iters):
        P=np.abs(E)**2; P=(np.pad(P,((0,0),(1,1)),'edge')[:,:-2]+P+np.pad(P,((0,0),(1,1)),'edge')[:,2:])/3
        P=(np.pad(P,((1,1),(0,0)),'edge')[:-2]+P+np.pad(P,((1,1),(0,0)),'edge')[2:])/3
        w=1/(P+1e-3*np.mean(P,1,keepdims=True)+1e-14)
        q=np.sqrt(w); Aq=A*q[:,:,None]; Ah=Aq.conj().transpose(0,2,1); R=Ah@Aq; r=(Ah@(Y*q)[:,:,None])[:,:,0]
        d=np.einsum('fii->f',R).real/R.shape[1]+1e-20; R[:,np.arange(R.shape[1]),np.arange(R.shape[1])]+=ridge*d[:,None]*prior
        E=Y-(A@np.linalg.solve(R,r[:,:,None]))[:,:,0]
    if over: rest,E=E,suppressed(E,Y-E,over)
    _,out=istft(E,FS,'hann',N,N-H,boundary=True); out=out[:n]; rep['applied']=True
    q=lambda x:(x[:n//320*320].reshape(-1,320)**2).mean(1); b,a=q(mic),q(out)
    rep['quieter_share']=round(float((a<b/2).mean()),3)
    return out,rep
def one(r):
    import soundfile as sf
    T=os.path.dirname(r['take'])+'/'; o=[]
    def run(name,mic,played,out):
        x,_=sf.read(mic); ref=np.zeros((len(x),2)) if played is None else sf.read(played)[0]
        y,rep=cancel(x,ref)
        if rep['applied']: sf.write(out,np.clip(y,-1,1),FS,subtype='PCM_16')
        o.append(dict(id=f"{r['id']}|{name}",out=out if rep['applied'] else mic,**rep))
    run('none|none',r['take'],None,None)
    for kind,p in r['plays'].items():
        play=f"{T}{r['id']}.{kind}.play2.wav"; run(f'{kind}|headphones',r['take'],play,f"{T}{r['id']}.{kind}.headphones.long.wav")
        for step in ('normal','quiet','loud'):
            if step+'_distortion_db' in p: m=f"{T}{r['id']}.{kind}.{step}"; run(f'{kind}|{step}',m+'.wav',play,m+'.long.wav')
    return o
if __name__=='__main__':
    from concurrent.futures import ProcessPoolExecutor
    D=os.environ['MUSIC_DIR'].rstrip('/')+'/'
    with ProcessPoolExecutor(int(sys.argv[1])) as ex, open(D+'long.jsonl','w') as f:
        for o in ex.map(one,json.load(open(D+'takes.json'))):
            for x in o: f.write(json.dumps(x)+'\n')
