"""export.py OUT.bin (weights.pt: the "model" part of PS4 checkpoint_epoch037.pt): PS4's weights in the order voice_cleaner.c reads them"""
import sys, struct, numpy as np, torch
S=torch.load('weights.pt',weights_only=True); g=lambda k:S[k].float().numpy(); P=[]; put=lambda *a:[P.append(np.ascontiguousarray(x,np.float32).ravel()) for x in a]
width=[S[f'BN.{i}.0.weight'].numel()//2 for i in range(32)]
for i in range(32): put(g(f'BN.{i}.0.weight'),g(f'BN.{i}.0.bias'),g(f'BN.{i}.1.weight')[:,:,0].T,g(f'BN.{i}.1.bias'))
put(g('separator.separation.0.fc.linear.weight').T,g('separator.separation.0.fc.linear.bias'))
for l in range(1,7):
    for part in ('band_rnn','band_comm'):
        k=f'separator.separation.{l}.{part}.'; put(g(k+'norm.weight'),g(k+'norm.bias'))
        for d in ('','_reverse'): put(g(k+'rnn.weight_ih_l0'+d).T,g(k+'rnn.weight_hh_l0'+d).T,g(k+'rnn.bias_ih_l0'+d)+g(k+'rnn.bias_hh_l0'+d))
        put(g(k+'proj.weight').T,g(k+'proj.bias'))
for i in range(32):
    k=f'mask.{i}.'; put(g(k+'0.weight'),g(k+'0.bias'))
    for j in (1,3,5): put(g(k+f'{j}.weight')[:,:,0].T,g(k+f'{j}.bias'))
P=np.concatenate(P); open(sys.argv[1],'wb').write(b'CLEANER1'+struct.pack('<i',len(P))+np.array(width,'<i4').tobytes()+P.astype('<f4').tobytes()); print(len(P)/1e6,'M numbers',sum(width))
