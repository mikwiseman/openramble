"""export.py WEIGHTS.pt VOICE.onnx OUT.bin [8]: the weights in the order voice_cleaner.c reads them. WEIGHTS.pt holds the names of the WeSep checkpoint; VOICE.onnx is only asked for the window and the 80 pitch bands of the voice part. With 8 the big blocks are stored in 8 bits, a quarter of the size."""
import os, sys, struct, numpy as np, onnx, onnx.numpy_helper, torch
S=torch.load(sys.argv[1],weights_only=True); g=lambda k:S[k].float().numpy(); P=[]; put=lambda *a:[P.append(np.ascontiguousarray(x,np.float32).ravel()) for x in a]
def small(x):      # 32 numbers in 8 bits after one scale
    if len(x)<4096: return x.astype('<f4').tobytes()
    g=np.pad(x,(0,-len(x)%32)).reshape(-1,32); s=np.maximum(np.abs(g).max(1,keepdims=True)/127,1e-30).astype('<f4'); q=np.rint(g/s).astype(np.int8); r=np.empty((len(g),36),np.uint8); r[:,:4]=s.view(np.uint8); r[:,4:]=q.view(np.uint8); return r.tobytes()[:len(g)*4+len(x)]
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
C=[onnx.numpy_helper.to_array(n.attribute[0].t) for n in onnx.load(sys.argv[2]).graph.node if n.op_type=='Constant']; one=lambda *shape:next(c for c in C if c.shape==shape)
put(one(400),one(257,80)); v='spk_model.'
def norm(k): s=g(k+'weight')/np.sqrt(g(k+'running_var')+1e-5); put(s,g(k+'bias')-g(k+'running_mean')*s)
def step(k,n): w=g(k+'weight'); put(w.transpose(2,1,0).reshape(-1,w.shape[0]),g(k+'bias')); n and norm(n)      # [steps x from, to]
step(v+'layer1.conv.',v+'layer1.bn.')
for l in (2,3,4):
    k=v+f'layer{l}.se_res2block.'; step(k+'0.conv.',k+'0.bn.')
    for j in range(7): step(k+f'1.convs.{j}.',k+f'1.bns.{j}.')
    step(k+'2.conv.',k+'2.bn.'); put(g(k+'3.linear1.weight').T,g(k+'3.linear1.bias'),g(k+'3.linear2.weight').T,g(k+'3.linear2.bias'))
step(v+'conv.',None); step(v+'pool.linear1.',None); step(v+'pool.linear2.',None); norm(v+'bn.'); put(g(v+'linear.weight').T,g(v+'linear.bias'))
n=sum(map(len,P)); eight=len(sys.argv)>4 and sys.argv[4]=='8'
with open(sys.argv[3],'wb') as f: f.write((b'CLEANER8' if eight else b'CLEANER1')+struct.pack('<i',n)+np.array(width,'<i4').tobytes()+b''.join(small(p) if eight else p.astype('<f4').tobytes() for p in P))
print('%.1f million numbers, %.1f MB'%(n/1e6,os.path.getsize(sys.argv[3])/1e6))
