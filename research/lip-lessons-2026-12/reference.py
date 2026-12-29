"""What a lesson of the lips gives in PyTorch, for the test of the one in Packages/LessonHelper (LipReferenceTests).
reference.py lips.gguf rows.pt OUT.safetensors
rows.pt: a list of dict(rows N x T x 768, ref), as the lessons keep them. Needs torch, gguf, safetensors. OUT holds numbers of the reader and of a person's face: it stays on the machine."""
import sys,json,re,numpy as np,torch,torch.nn as nn,torch.nn.functional as F,flare
from gguf import GGUFReader
from gguf.quants import dequantize
from safetensors.torch import save_file
NORMS=['input_layernorm1','input_layernorm2','input_layernorm3','post_layernorm','cn1','cn2']; DEC=['self_attn_layer_norm','encoder_attn_layer_norm','final_layer_norm']
LINS=['mlp1.gate_proj','mlp1.up_proj','mlp1.down_proj','mlp2.gate_proj','mlp2.up_proj','mlp2.down_proj','self_attn.q_proj','self_attn.k_proj','self_attn.v_proj','self_attn.o_proj','c1','c2']
class Scale(nn.Module):
    def __init__(s,m): super().__init__(); s.m=m; d=len(m.weight); s.a=nn.Parameter(torch.zeros(d)); s.b=nn.Parameter(torch.zeros(d))
    def forward(s,x): return s.m(x)*(1+s.a)+s.b
class Lora(nn.Module):
    def __init__(s,m,r=8): super().__init__(); s.m=m; s.a=nn.Parameter(torch.zeros(r,m.in_features)); s.b=nn.Parameter(torch.zeros(m.out_features,r))
    def forward(s,x): return s.m(x)+(x@s.a.T)@s.b.T
def reader(path):
    """the reader behind its eyes, with the weights as the app has them, 8 bits and all"""
    g=GGUFReader(path); M=flare.Flare(); S=M.state_dict(); seen=set()
    for t in g.tensors:
        k=t.name
        if k.startswith(('face.','lip.','layer_norm','post_extract')): continue
        for a,b in (('conv.net.0','cn1'),('conv.net.1','c1'),('conv.net.4.conv','dw'),('conv.net.6','cn2'),('conv.net.8','c2')): k=k.replace(a+'.',b+'.')
        k=re.sub(r'^enc\.','layers.',k); k=k.replace('dec.embed_tokens','embed').replace('dec.layer_norm','dec_norm'); x=torch.from_numpy(np.array(dequantize(t.data,t.tensor_type),dtype='f4'))
        if '.dw.weight' in k: x=x.view(15,768).T[:,None]
        S[k].copy_(x.view(S[k].shape)); seen.add(k)
    miss=[k for k in S if k not in seen and not k.startswith(('face.','lip.','layer_norm','join'))]; assert not miss,miss
    P=[g.get_field('flare.dict.pieces').contents(),dict(zip(g.get_field('flare.spm.pieces').contents(),g.get_field('flare.spm.scores').contents()))]; return M.eval(),P
def cut(words,P):
    """unigram pieces -> numbers in the reader"""
    D={p:i for i,p in enumerate(P[0])}; O=[]
    for w in words:
        w='\u2581'+w; B=[(0.,0,None)]+[None]*len(w)
        for e in range(1,len(w)+1):
            for a in range(e):
                if B[a] and w[a:e] in P[1] and (B[e] is None or B[a][0]+P[1][w[a:e]]>B[e][0]): B[e]=(B[a][0]+P[1][w[a:e]],a,D[w[a:e]])
        e=len(w); o=[]
        while e: o.append(B[e][2]); e=B[e][1]
        O+=o[::-1]
    return O
def miss(M,e,on,I,smooth=.1):
    a=torch.tensor([[2]+I]); b=torch.tensor([I+[2]]); lp=M.write(a,e,on).log_softmax(-1); p=-lp.gather(-1,b[...,None]).mean(); return (1-smooth)*p-smooth*lp.mean(),p
def main(gguf,rows,out):
    M,P=reader(gguf); X=[x for x in torch.load(rows,weights_only=True) if re.fullmatch(r"[a-z' ]+",x['ref'].lower().replace(',','').replace('.',''))]; X=sorted(X,key=lambda x:x['rows'].shape[1])[:3]; assert len(X)==3
    for p in M.parameters(): p.requires_grad_(False)
    parts=[]; O={}; torch.manual_seed(1)
    for l in M.layers:
        N=[]
        for n in NORMS: q=Scale(getattr(l,n)); setattr(l,n,q); N.append(q)
        L=[]
        for n in LINS:
            *home,n=n.split('.'); h=getattr(l,home[0]) if home else l; q=Lora(h[n] if home else getattr(h,n))
            if home: h[n]=q
            else: setattr(h,n,q)
            L.append(q)
        parts.append((N,L))
    for d in M.dec:
        N=[]
        for n in DEC: q=Scale(getattr(d,n)); setattr(d,n,q); N.append(q)
        parts.append((N,[]))
    ps=[p for N,L in parts for q in N+L for p in (q.a,q.b)]
    def flat(f): # as LipPart has them: scales, shifts, then down and up of every matrix
        o=[]
        for N,L in parts: o+=[torch.stack([f(q.a) for q in N]),torch.stack([f(q.b) for q in N])]+[t for q in L for t in (f(q.a),f(q.b).T)]
        return {str(i):x.contiguous().clone() for i,x in enumerate(o)}
    with torch.no_grad():
        for N,L in parts:
            for q in N: q.a.normal_(0,.02); q.b.normal_(0,.02)
            for q in L: q.a.normal_(0,q.a.shape[1]**-.5); q.b.normal_(0,.003)
    O|={'part.'+k:v for k,v in flat(lambda p:p.detach()).items()}; S=dict(words=[],pieces=[],prices=[],plain=[]); Q=torch.optim.AdamW(ps,lr=0,weight_decay=.01,betas=(.9,.98))
    for i,x in enumerate(X):
        w=re.findall(r"[a-z']+",x['ref'].lower()); I=cut(w,P); r=x['rows'][0].float(); on=torch.ones(1,len(r),dtype=torch.bool); e=M.read(r[None],on); l,p=miss(M,e,on,I); Q.zero_grad(); l.backward()
        O[f'film.{i}']=r.contiguous().clone(); O[f'read.{i}']=e[0].detach().contiguous().clone(); O|={f'slope.{i}.'+k:v for k,v in flat(lambda q:q.grad).items()}; S['words'].append(w); S['pieces'].append(I); S['prices'].append(float(l)); S['plain'].append(float(p))
        torch.nn.utils.clip_grad_norm_(ps,1.); Q.param_groups[0]['lr']=3e-4*min(1,(i+1)/2)*(.5+.5*np.cos(np.pi*i/20)); Q.step(); print(len(r),len(I),float(l),float(p),flush=True)   # each at the part that the ones before have left
    O|={'after.'+k:v for k,v in flat(lambda p:p.detach()).items()}; save_file(O,out,dict(says=json.dumps(S)))
if __name__=='__main__': main(*sys.argv[1:])
