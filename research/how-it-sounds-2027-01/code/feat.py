"""Numbers of one take, from the frames of tone.c. Every number is later compared with the person's own usual."""
import ctypes as C, io, os, sys, numpy as np, soundfile as sf
from scipy.signal import butter, sosfilt, resample_poly, fftconvolve
L=C.CDLL(os.path.join(os.path.dirname(os.path.abspath(__file__)),'dump.so'))
FP=C.POINTER(C.c_float); L.dump.argtypes=[FP,C.c_int,FP,C.c_int]
def frames(x):
    x=np.ascontiguousarray(x,np.float32); cap=len(x)//160+2; o=np.zeros((cap,20),np.float32)
    n=L.dump(x.ctypes.data_as(FP),len(x),o.ctypes.data_as(FP),cap); return o[:n]
NAMES=(['f0_med','f0_p10','f0_p90','f0_p97','f0_range','f0_std','f0_move','f0_rise','f0_end',
 'sp_p50','sp_p90','lev_up','lev_range','tilt','formant','air','bass']+[f'b{i}' for i in range(8)]+
 ['tilt_top','tilt_std','r','hp_r','voiced','active','run','peaks','jitter','b_slope_top','lo_rel','tilt_move'])
def take(x):
    F=frames(x); a=F[F[:,11]>0]
    v=a[a[:,0]>0]
    if len(a)<30 or len(v)<15: return None
    s=12*np.log2(v[:,0]/100); q=np.quantile(s,[.1,.5,.9,.97])
    act=F[:,11]>0; f=F[:,0]; both=act[1:]&act[:-1]&(f[1:]>0)&(f[:-1]>0)
    d=12*np.log2(f[1:][both]/f[:-1][both]) if both.any() else np.zeros(1); d2=np.clip(d,-1.5,1.5)
    sp=a[:,4]; p=np.quantile(sp,[.1,.5,.9]); gate=p[1]-3
    st=v[v[:,4]>gate]; st=st if len(st)>=8 else v
    top=v[v[:,4]>=np.quantile(v[:,4],.75)]
    def bands(z):
        m=z[:,12:20]; m=m/(m.sum(1,keepdims=True)+1e-24); return 10*np.log10(m.mean(0)+1e-6)
    b=bands(st); bt=bands(top)
    runs=np.diff(np.flatnonzero(np.diff(np.r_[0,((f>0)&act).astype(int),0]))) [::2]
    e=np.convolve(np.where(act,F[:,4],p[0]-6),np.hanning(9)/np.hanning(9).sum(),'same')
    pk=np.sum((e[1:-1]>e[:-2])&(e[1:-1]>=e[2:])&(e[1:-1]>p[0]))
    n3=max(5,len(s)//4)
    return np.array([q[1],q[0],q[2],q[3],q[2]-q[0],s.std(),np.abs(d2).mean()*100,(d2>0.05).mean(),np.median(s[-n3:])-q[1],
      p[1],p[2],p[2]-p[1],p[2]-p[0],st[:,7].mean(),st[:,8].mean(),10*np.log10(st[:,9].mean()+1e-6),10*np.log10(st[:,10].mean()+1e-6),*b,
      top[:,7].mean(),st[:,7].std(),a[:,1].mean(),a[:,2].mean(),len(v)/len(a),len(a)/len(F),np.log(runs.mean()+1),
      pk/(len(a)/100),(np.abs(d)>1.3).mean(),np.polyfit(np.arange(8),bt,1)[0],st[:,6].mean()-st[:,4].mean(),np.abs(np.diff(a[:,7])).mean()],np.float32)
def load(b):
    x,sr=sf.read(b if isinstance(b,str) else io.BytesIO(b),dtype='float32',always_2d=True); x=x.mean(1)
    if sr!=16000:
        g=np.gcd(sr,16000); x=resample_poly(x,16000//g,sr//g).astype(np.float32)
    return x
PH=butter(6,[300,3400],'bandpass',fs=16000,output='sos')
def room(rng):
    n=int(.4*16000); t=np.arange(n)/16000; h=rng.normal(size=n)*np.exp(-6.9*t/.4)*.06; h[0]=1
    for d in rng.integers(40,400,3): h[d]+=.4
    return h
def changed(x,kind,seed):
    rng=np.random.default_rng(seed); pk=np.abs(x).max()+1e-9; x=x*(.25/pk) if kind!='clean' else x
    if kind=='level': return x*10**(rng.uniform(-10,10)/20)
    if kind=='phone': return sosfilt(PH,x).astype(np.float32)
    if kind=='echo': y=fftconvolve(x,room(np.random.default_rng(seed%7)))[:len(x)]; return (y*.25/(np.abs(y).max()+1e-9)).astype(np.float32)
    if kind=='squeezed':
        b=io.BytesIO(); sf.write(b,x,16000,format='MP3',bitrate_mode='CONSTANT',compression_level=.95); b.seek(0); y=sf.read(b,dtype='float32')[0]; return y[:len(x)]
    return x
KINDS=['clean','level','phone','echo','squeezed']
NUM=['f0_med','f0_p10','f0_p90','f0_p97','tilt','formant','bass','air']+[f'b{i}' for i in range(8)]+['tilt_top','tilt_std','r','hp_r','voiced','b_slope_top','lo_rel']
try:
    L2=C.CDLL(os.path.join(os.path.dirname(os.path.abspath(__file__)),'num.so')); L2.num.argtypes=[FP,C.c_int,FP]
except OSError: L2=None
def numbers(x):
    x=np.ascontiguousarray(x,np.float32); o=np.zeros(23,np.float32); return o if L2.num(x.ctypes.data_as(FP),len(x),o.ctypes.data_as(FP)) else None
