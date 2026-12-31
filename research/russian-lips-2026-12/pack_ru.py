"""pack_ru.py READER.pt ru.model OUT.gguf : a lip reader taught with Voice 5.1's hearing, as one file for ore_lips. Needs torch, gguf, sentencepiece.

The matrices are stored in whole numbers of 8 bits (Q8_0), norms and small layers as they are. Beside the six layers of ore_lips_set_ear it holds the
pieces of words: 0 begin, 1 nothing, 2 end, 3 unknown, then the pieces of ru.model from its fourth on."""
import re,sys
import numpy as np,torch
from gguf import GGMLQuantizationType as Q,GGUFValueType,GGUFWriter
from gguf.quants import quantize
from sentencepiece import SentencePieceProcessor
NAMES=[(r'^(face|lip)\.down\.(\d)\.0\.',r'\1.down.\2.norm.'),(r'^(face|lip)\.down\.(\d)\.1\.',r'\1.down.\2.conv.'),(r'^join\.','post_extract_proj.'),(r'^layers\.','enc.'),(r'^dec_norm\.','dec.layer_norm.'),(r'^embed\.','dec.embed_tokens.')]
CONV=dict(cn1='conv.net.0',c1='conv.net.1',dw='conv.net.4.conv',cn2='conv.net.6',c2='conv.net.8')
PLAIN=re.compile(r'(norm|gamma|dwconv|stem|net\.0|net\.4|net\.6|embed_tokens|\.bias)')
def name(k):
    for a,b in NAMES: k=re.sub(a,b,k)
    return re.sub(r'^(enc\.\d+)\.(cn1|c1|dw|cn2|c2)\.',lambda m:f'{m[1]}.{CONV[m[2]]}.',k)
def shape(k,v):
    """rows and columns the way ore_lips walks through them"""
    if k.endswith('stem.weight'): return v.reshape(len(v),-1)
    if '.down.' in k and k.endswith('conv.weight'): return v.transpose(0,2,3,1).reshape(len(v),-1)
    if k.endswith('dwconv.weight'): return v.reshape(len(v),-1).T
    if k.endswith('net.4.conv.weight'): return v[:,0].T
    return v
def main(reader,words,out):
    z=torch.load(reader,map_location='cpu',weights_only=True); s=SentencePieceProcessor(model_file=words); n=s.get_piece_size(); w=GGUFWriter(out,'flare-lips'); w.add_name('Lips and hearing to Russian words, Q8_0')
    P=['<s>','<pad>','</s>','<unk>']+[s.id_to_piece(i) for i in range(3,n)]; assert len(P)==len(z['embed.weight']),(len(P),z['embed.weight'].shape)
    w.add_array('flare.dict.pieces',P); w.add_array('flare.spm.pieces',[s.id_to_piece(i) for i in range(n)]); w.add_array('flare.spm.scores',[float(s.get_score(i)) for i in range(n)])
    w.add_key_value('flare.spm.types',[2 if s.is_unknown(i) else 3 if s.is_control(i) else 1 for i in range(n)],GGUFValueType.ARRAY,GGUFValueType.UINT32); w.add_uint32('flare.spm.model_type',1); w.add_uint32('flare.spm.unk_id',s.unk_id())
    for k,v in dict(byte_fallback=False,add_dummy_prefix=True,remove_extra_whitespaces=True,escape_whitespaces=True,treat_whitespace_as_suffix=False).items(): w.add_bool('flare.spm.'+k,v)
    w.add_string('flare.spm.normalizer_name','identity')
    for k,v in z.items():
        k=name(k); v=np.ascontiguousarray(shape(k,v.float().numpy()))
        if v.ndim==2 and k.endswith('.weight') and not PLAIN.search(k): w.add_tensor(k,quantize(v,Q.Q8_0),raw_dtype=Q.Q8_0)
        else: w.add_tensor(k,v)
    w.write_header_to_file(); w.write_kv_data_to_file(); w.write_tensors_to_file(); w.close()
if __name__=='__main__': main(*sys.argv[1:])
