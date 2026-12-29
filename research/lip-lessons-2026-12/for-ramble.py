"""One lip reader taught in PyTorch, as the file that Ramble reads.   for-ramble.py WEIGHTS.pt TEMPLATE.gguf OUT.gguf
WEIGHTS: flare.pt by FLARE's own names, or what the lessons save (chosen.pt). TEMPLATE: Ramble's lips.gguf of today: its list of words, its order and its kinds stay, only the numbers change.
With flare.pt itself the result has to be the template again, bit for bit; that was tried."""
import sys,re,shutil,os,torch,numpy as np
from gguf import GGUFReader,GGMLQuantizationType as Q
from gguf.quants import quantize
def name(k):
    if not k.startswith(('encoder.w2v_model.','decoder.')):      # as the shared and personal lessons save it
        for a,b in (('cn1','conv.net.0'),('c1','conv.net.1'),('dw','conv.net.4.conv'),('cn2','conv.net.6'),('c2','conv.net.8')): k=re.sub(r'^(layers\.\d+)\.'+a+r'\.',r'\1.'+b+'.',k)
        k=re.sub(r'^layers\.','enc.',k); k=re.sub(r'^join\.','post_extract_proj.',k); k=re.sub(r'^embed\.','dec.embed_tokens.',k); k=re.sub(r'^dec_norm\.','dec.layer_norm.',k)
        return re.sub(r'down\.(\d)\.1\.',r'down.\1.conv.',re.sub(r'down\.(\d)\.0\.',r'down.\1.norm.',k))
    if k.startswith('decoder.'): return 'dec.'+k[8:].removeprefix('layers.')
    k=k.removeprefix('encoder.w2v_model.'); k=re.sub(r'^feature_extractor_video_(face|lip)\.',r'\1.',k).replace('resnet.frontend3D.0','stem').replace('resnet.frontend3D.1','stem_norm').replace('resnet.trunk.','')
    k=re.sub(r'downsample_layers\.(\d)\.0',r'down.\1.norm',k); k=re.sub(r'downsample_layers\.(\d)\.1',r'down.\1.conv',k); return re.sub(r'^encoder\.layers\.','enc.',k)
def shape(k,v):
    if k.endswith('stem.weight'): return v.reshape(96,80)
    if '.down.' in k and k.endswith('conv.weight'): return v.transpose(0,2,3,1).reshape(len(v),-1)
    if k.endswith('dwconv.weight'): return v.reshape(len(v),-1).T
    if k.endswith('net.4.conv.weight'): return v[:,0].T
    return v
def main(weights,template,out):
    S={name(k):v for k,v in torch.load(weights,weights_only=True,map_location='cpu').items()}; tmp=out+'.tmp'; shutil.copyfile(template,tmp); r=GGUFReader(template); same=0
    with open(tmp,'r+b') as f:
        for t in r.tensors:
            v=np.ascontiguousarray(shape(t.name,S[t.name].float().numpy()).astype('<f4')); assert np.isfinite(v).all(),t.name
            assert list(v.shape)==t.shape.tolist()[::-1],(t.name,v.shape,t.shape)
            b=(quantize(v,Q.Q8_0) if t.tensor_type==Q.Q8_0 else v).tobytes(); assert len(b)==t.n_bytes,t.name; same+=b==t.data.tobytes(); f.seek(int(t.data_offset)); f.write(b)
    os.replace(tmp,out); print(len(r.tensors),'tables,',same,'as they were,',os.path.getsize(out),'bytes')
if __name__=='__main__': main(*sys.argv[1:4])
