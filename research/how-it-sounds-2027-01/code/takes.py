"""engine/tests/manner_takes.h: numbers of one AVID speaker who taught the net (CC BY 4.0), with the lesson's own scores"""
import numpy as np
from last import *
n=dict(np.load(OUT+'.npz')); z=np.load(O+'avid-num.npz'); X,P,Y,N=z['X'][:,0],z['person'],z['label'],z['note']
p=next(p for p in sorted(set(P)) if teach('avid',p)); k=np.flatnonzero((P==p)&np.isfinite(X).all(1)); plain=k[Y[k]=='normal']; X=np.round(X,3)
us=plain[:12]; rest=plain[12:16]; u=np.median(X[us],0); T=truth('avid','raised',P,Y,N); lo=[i for i in k if T[i]==1]; s=score(n,X[lo]-u); lo=[lo[j] for j in np.argsort(-s)[:len(s)//4:max(1,len(s)//16)]][:4]
row=lambda v:'{'+', '.join(f'{x:.3f}f' for x in v)+'}'; t=lambda name,ix:f'static const float {name}[][ORE_TONE_NUMBERS] = {{\n'+',\n'.join('    '+row(X[i]) for i in ix)+'\n};\n'
print('/* Numbers, not sound: takes of one speaker of AVID (CC BY 4.0), and the score the lesson\n   gave them. Made by research/how-it-sounds-2027-01/code/takes.py. Do not edit. */')
print(f'enum {{ TAKES_USUAL = {len(us)}, TAKES_RAISED = {len(lo)}, TAKES_PLAIN = {len(rest)} }};'); print(t('k_usual',us)+t('k_raised',lo)+t('k_plain',rest),end='')
for name,ix in(('k_raised_score',lo),('k_plain_score',rest)): print(f'static const float {name}[] = {row(score(n,X[ix]-u))};')
