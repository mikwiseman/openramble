"""Teaching half only. Everything is a difference from the person's own usual."""
import numpy as np, hashlib, sys, ast, os
from sklearn.linear_model import LogisticRegression
from sklearn.neural_network import MLPClassifier
from sklearn.ensemble import HistGradientBoostingClassifier
from sklearn.preprocessing import StandardScaler
from sklearn.pipeline import make_pipeline
from sklearn.model_selection import GroupKFold
import warnings; warnings.filterwarnings('ignore')
sys.path.insert(0,'/srv/run/voice-tone/code')
O='/srv/run/voice-tone/out/'
NAMES=(['f0_med','f0_p10','f0_p90','f0_p97','f0_range','f0_std','f0_move','f0_rise','f0_end',
 'sp_p50','sp_p90','lev_up','lev_range','tilt','formant','air','bass']+[f'b{i}' for i in range(8)]+
 ['tilt_top','tilt_std','r','hp_r','voiced','active','run','peaks','jitter','b_slope_top','lo_rel','tilt_move'])
LEVEL=[NAMES.index('sp_p50'),NAMES.index('sp_p90')]
KINDS=['clean','level','phone','echo','squeezed']
teach=lambda s,p:int(hashlib.sha256((s+p).encode()).hexdigest()[0],16)<8
PLAIN={'avid':('normal',),'emoz':('neutral',),'cvru':('ordinary',),'cven':('ordinary',),'libri':('ordinary',),'lombard':('plain',),'emodb':('neutral',)}
def usual(S,half,need=1):
    """(D, abs usual, person, label, note, sec): the clip minus the median of the person's other ordinary clips"""
    z=np.load(O+S+'.npz'); X,P,Y,N,sec=z['X'],z['person'],z['label'],z['note'],z['sec']
    who={p:[] for p in np.unique(P) if half is None or teach(S,p)==half}
    for i,p in enumerate(P):
        if p in who: who[p].append(i)
    D=[];I=[];U=[]
    for p,ix in who.items():
        ix=np.array(ix); plain=ix[np.isin(Y[ix],PLAIN[S])]
        for i in ix:
            o=plain[plain!=i]; 
            if len(o)<need: continue
            u=np.nanmedian(X[o],0); D.append(X[i]-u); U.append(u); I.append(i)
    I=np.array(I); return np.array(D),np.array(U),P[I],Y[I],N[I],sec[I]
def models():
    return {'line':lambda:make_pipeline(StandardScaler(),LogisticRegression(C=.3,class_weight='balanced',max_iter=2000)),
            'net':lambda:make_pipeline(StandardScaler(),MLPClassifier((24,),alpha=3,max_iter=120,early_stopping=True,random_state=1)),
            'trees':lambda:HistGradientBoostingClassifier(max_iter=150,max_leaf_nodes=8,learning_rate=.06,l2_regularization=5,class_weight='balanced')}
