"""mouth_file.py AT.pt LOCK.orearlk OUT.ormouth LIPS.gguf [i8]   the small layers of one.py as the engine's ORMOUTH1 file, with the step from what the lip reader's encoder writes (768 numbers a picture) to the 256 the layers take. LIPS.gguf: the lip reader it learned with, its mark binds the two together."""
import sys,json,struct,zlib,hashlib,numpy as np,torch
def mark(f):
    """ore_lips_model_mark of the lip reader, eight bytes with the lowest first, then zeros: 32 bytes as the file wants them"""
    import os,ctypes as C; L=C.CDLL(os.environ.get('LIBORE','./libore.so')); L.ore_lips_model_open.restype=C.c_void_p; L.ore_lips_model_open.argtypes=[C.c_char_p,C.c_void_p]; L.ore_lips_model_mark.restype=C.c_uint64; L.ore_lips_model_mark.argtypes=[C.c_void_p]; m=L.ore_lips_model_open(f.encode(),None); assert m,f; return (struct.pack('<Q',L.ore_lips_model_mark(m))+bytes(24)).hex()
up=lambda n:(n+63)&~63
def main(at,lock,out,eyes,i8=False):
    q=torch.load(at,weights_only=True,map_location='cpu'); w={k:v.numpy().astype('<f4') for k,v in q['m'].items()}; L=open(lock,'rb').read(); assert L[:8]==b'OREARLK1'; T=[];D=[];o=0
    def put(n,x,mat):
        nonlocal o
        x=np.ascontiguousarray(x,'<f4')
        if mat and i8: s=np.abs(x).max(1)/127; s[s==0]=1; b=s.astype('<f4').tobytes(); b+=bytes(up(len(b))-len(b)); b+=np.clip(np.rint(x/s[:,None]),-127,127).astype(np.int8).tobytes()
        else: b=x.tobytes()
        T.append(dict(n=n,s=list(x.shape),d='i8' if mat and i8 else 'f32',o=o)); b+=bytes(up(len(b))-len(b)); D.append(b); o+=len(b)
    put('sees.norm.w',w['first.weight'],False); put('sees.norm.b',w['first.bias'],False); put('sees.w',w['proj.weight'],True); put('sees.b',w['proj.bias'],False)
    tb=max(int(k.split('.')[1]) for k in w if k.startswith('t.'))+1; la=max(int(k.split('.')[1]) for k in w if k.startswith('at.'))+1
    for i in range(tb):
        put(f't.{i}.dw.w',w[f't.{i}.dw.weight'][:,0].T,False); put(f't.{i}.dw.b',w[f't.{i}.dw.bias'],False)
        for p in ('up','dn'): put(f't.{i}.{p}.w',w[f't.{i}.{p}.weight'],True); put(f't.{i}.{p}.b',w[f't.{i}.{p}.bias'],False)
    put('norm.w',w['norm.weight'],False); put('norm.b',w['norm.bias'],False); put('inn.w',w['inn.weight'],True); put('inn.b',w['inn.bias'],False)
    for i in [*range(la),'end']:
        a='end' if i=='end' else f'at.{i}'; b=f'at.{i}'; put(b+'.norm.w',w[a+'.norm.weight'],False); put(b+'.norm.b',w[a+'.norm.bias'],False)
        for p in ('down','film'): put(f'{b}.{p}.w',w[f'{a}.{p}.weight'],True); put(f'{b}.{p}.b',w[f'{a}.{p}.bias'],False)
        put(b+'.up.w',w[a+'.up.weight'],True)
    d=b''.join(D); h=dict(layers=la,width=w['at.0.norm.weight'].size,end=w['end.norm.weight'].size,mouth=w['proj.weight'].shape[0],sees=w['proj.weight'].shape[1],adapter=w['at.0.down.weight'].shape[0],time_blocks=tb,window=9,model_table_sha256=L[64:96].hex(),lock_sha256=hashlib.sha256(L).hexdigest(),eyes_sha256=mark(eyes),steps=q['steps'],t=T)
    j=json.dumps(h,separators=(',',':')).encode(); x=b'ORMOUTH1'+struct.pack('<III',1,len(j),zlib.crc32(d))+bytes(12)+j; open(out,'wb').write(x+bytes(up(len(x))-len(x))+d)
    print(out,round((len(x)+len(d))/1e6,1),'MB')
if __name__=='__main__': main(*sys.argv[1:5],i8='i8' in sys.argv[5:])
