"""FLARE Large in PyTorch, written from our own lips.c, so that it can learn. Names are those of its checkpoint.
Flare().load(file) ; see(lip, face) -> the pictures' row before the 18 layers ; read(row) -> what the pictures say ; write(tokens, said) -> chances of the next piece"""
import math,torch,torch.nn as nn,torch.nn.functional as F
from torch.utils.checkpoint import checkpoint
D,FF,H,KV,HD=768,3072,12,2,64
class RMS(nn.Module):
    def __init__(s,d=D): super().__init__(); s.weight=nn.Parameter(torch.ones(d))
    def forward(s,x): return x*torch.rsqrt(x.float().pow(2).mean(-1,keepdim=True)+1e-6).to(x.dtype)*s.weight
class LN2(nn.Module):  # a norm over the channels of a picture
    def __init__(s,d): super().__init__(); s.weight=nn.Parameter(torch.ones(d)); s.bias=nn.Parameter(torch.zeros(d))
    def forward(s,x): return F.layer_norm(x.permute(0,2,3,1),(len(s.weight),),s.weight,s.bias,1e-6).permute(0,3,1,2)
class Block(nn.Module):
    def __init__(s,d,k): super().__init__(); s.gamma=nn.Parameter(torch.ones(d)); s.dwconv=nn.Conv2d(d,d,k,padding=k//2,groups=d); s.norm=nn.LayerNorm(d,eps=1e-6); s.pwconv1=nn.Linear(d,4*d); s.pwconv2=nn.Linear(4*d,d)
    def forward(s,x): return x+(s.pwconv2(F.gelu(s.pwconv1(s.norm(s.dwconv(x).permute(0,2,3,1)))))*s.gamma).permute(0,3,1,2)
class Eye(nn.Module):
    def __init__(s):
        super().__init__(); C=(96,192,384,768); K=(7,7,5,3); s.stem=nn.Conv3d(1,96,(5,4,4),(1,4,4),(2,0,0),bias=False); s.stem_norm=LN2(96)
        s.down=nn.ModuleList([nn.Identity()]+[nn.Sequential(LN2(C[i-1]),nn.Conv2d(C[i-1],C[i],2,2,padding=1 if i==2 else 0)) for i in (1,2,3)]); s.stages=nn.ModuleList([nn.Sequential(Block(C[i],K[i]),Block(C[i],K[i])) for i in range(4)]); s.norm=nn.LayerNorm(D,eps=1e-5); s.proj=nn.Linear(D,D)
    def forward(s,x):  # B x T x 88 x 88
        B,T=x.shape[:2]; x=s.stem(x[:,None]).transpose(1,2).flatten(0,1); x=s.stem_norm(x)
        for i,(d,g) in enumerate(zip(s.down,s.stages)):
            f=lambda y,d=d,g=g: g(d(y))
            x=checkpoint(f,x,use_reentrant=False) if i<2 and torch.is_grad_enabled() and s.stem.weight.requires_grad else f(x)   # the first two stages need most of the memory, they are done twice instead
        return s.proj(s.norm(x.mean((2,3)))).view(B,T,D)
def turn(x):  # rotary places, base 1e6
    T=x.shape[-2]; w=1/1e6**(torch.arange(0,HD,2,device=x.device).float()/HD); a=torch.arange(T,device=x.device).float()[:,None]*w; c,s=a.cos().to(x.dtype),a.sin().to(x.dtype); u,v=x[...,:HD//2],x[...,HD//2:]; return torch.cat([u*c-v*s,v*c+u*s],-1)
class Layer(nn.Module):
    def __init__(s):
        super().__init__(); s.input_layernorm1,s.input_layernorm2,s.input_layernorm3,s.post_layernorm=RMS(),RMS(),RMS(),RMS()
        s.mlp1=nn.ModuleDict(dict(gate_proj=nn.Linear(D,FF,False),up_proj=nn.Linear(D,FF,False),down_proj=nn.Linear(FF,D,False))); s.mlp2=nn.ModuleDict(dict(gate_proj=nn.Linear(D,FF,False),up_proj=nn.Linear(D,FF,False),down_proj=nn.Linear(FF,D,False)))
        s.self_attn=nn.ModuleDict(dict(q_proj=nn.Linear(D,D),k_proj=nn.Linear(D,KV*HD),v_proj=nn.Linear(D,KV*HD),o_proj=nn.Linear(D,D,False))); s.cn1,s.c1,s.dw,s.cn2,s.c2=RMS(),nn.Linear(D,2*D),nn.Conv1d(D,D,15,padding=7,groups=D),RMS(),nn.Linear(D,D)
    def forward(s,x,on,drop=0.):
        f=lambda m,y: m['down_proj'](F.silu(m['gate_proj'](y))*m['up_proj'](y)); d=lambda y: F.dropout(y,drop,s.training)
        B,T,_=x.shape; x=x+.5*d(f(s.mlp1,s.input_layernorm1(x))); y=s.input_layernorm2(x); a=s.self_attn
        q=turn(a['q_proj'](y).view(B,T,H,HD).transpose(1,2)); k=turn(a['k_proj'](y).view(B,T,KV,HD).transpose(1,2)).repeat_interleave(H//KV,1); v=a['v_proj'](y).view(B,T,KV,HD).transpose(1,2).repeat_interleave(H//KV,1)
        x=x+d(a['o_proj'](F.scaled_dot_product_attention(q,k,v,attn_mask=on[:,None,None]).transpose(1,2).reshape(B,T,D)))
        y=F.glu(s.c1(s.cn1(x)),-1)*on[...,None]; y=s.dw(y.transpose(1,2)).transpose(1,2); x=x+d(s.c2(F.silu(s.cn2(y)))); return s.post_layernorm(x+.5*d(f(s.mlp2,s.input_layernorm3(x))))
class Att(nn.Module):
    def __init__(s): super().__init__(); s.q_proj,s.k_proj,s.v_proj,s.out_proj=(nn.Linear(D,D) for _ in range(4))
    def forward(s,x,y,mask=None,causal=False):
        f=lambda z: z.view(z.shape[0],z.shape[1],4,D//4).transpose(1,2); return s.out_proj(F.scaled_dot_product_attention(f(s.q_proj(x)),f(s.k_proj(y)),f(s.v_proj(y)),attn_mask=mask,is_causal=causal).transpose(1,2).flatten(2))
class Dec(nn.Module):
    def __init__(s): super().__init__(); s.self_attn,s.encoder_attn=Att(),Att(); s.self_attn_layer_norm,s.encoder_attn_layer_norm,s.final_layer_norm=(nn.LayerNorm(D) for _ in range(3)); s.fc1,s.fc2=nn.Linear(D,FF),nn.Linear(FF,D)
    def forward(s,x,e,on,drop=0.):
        d=lambda y: F.dropout(y,drop,s.training); y=s.self_attn_layer_norm(x); x=x+d(s.self_attn(y,y,causal=True)); x=x+d(s.encoder_attn(s.encoder_attn_layer_norm(x),e,on[:,None,None])); return x+d(s.fc2(F.relu(s.fc1(s.final_layer_norm(x)))))
class Flare(nn.Module):
    def __init__(s):
        super().__init__(); s.face,s.lip=Eye(),Eye(); s.layer_norm=nn.LayerNorm(3*D); s.join=nn.Linear(3*D,D); s.layers=nn.ModuleList([Layer() for _ in range(18)]); s.dec=nn.ModuleList([Dec() for _ in range(6)]); s.dec_norm=nn.LayerNorm(D); s.embed=nn.Embedding(1000,D); s.drop=0.
        h=D//2; w=torch.exp(torch.arange(h).float()*-(math.log(10000)/(h-1))); p=torch.arange(600).float()[:,None]*w; s.register_buffer('places',torch.cat([p.sin(),p.cos()],1),False)
    def load(s,f):
        import re; o={}
        for k,v in torch.load(f,weights_only=True).items():
            k=k.replace('encoder.w2v_model.','')
            if re.match(r'mask_emb|whisper_stat|feature_extractor_audio|linear\.w|Quantizer|decoder\.embed_positions',k): continue
            k=re.sub(r'^feature_extractor_video_(face|lip)\.',r'\1.',k).replace('resnet.frontend3D.0','stem').replace('resnet.frontend3D.1','stem_norm').replace('resnet.trunk.','').replace('downsample_layers','down'); k=re.sub(r'^post_extract_proj','join',k); k=re.sub(r'^encoder\.layers','layers',k)
            for a,b in (('conv.net.0','cn1'),('conv.net.1','c1'),('conv.net.4.conv','dw'),('conv.net.6','cn2'),('conv.net.8','c2')): k=k.replace(a+'.',b+'.')
            k=k.replace('decoder.embed_tokens','embed').replace('decoder.layer_norm','dec_norm').replace('decoder.layers','dec'); o[k]=v
        s.load_state_dict(o); return s
    def see(s,lip,face):  # pictures B x T x 88 x 88, already (x/255-.421)/.165
        return s.lay(s.lip(lip),s.face(face))
    def lay(s,lip,face): return s.join(s.layer_norm(torch.cat([torch.zeros_like(face),face,lip],-1)))
    def read(s,x,on,upto=None):
        for l in s.layers[:upto]: x=l(x,on,s.drop)
        return x
    def write(s,tok,e,on):
        x=s.embed(tok)+s.places[2:2+tok.shape[1]]
        for l in s.dec: x=l(x,e,on,s.drop)
        return F.linear(s.dec_norm(x),s.embed.weight)
def pictures(a,dy=4,dx=4,flip=False):
    """T x 96 x 96 bytes -> T x 88 x 88"""
    x=torch.as_tensor(a)[:,dy:dy+88,dx:dx+88].float(); x=(x/255-.421)/.165; return x.flip(-1) if flip else x
