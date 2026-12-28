"""Ear and lips (MultiVSR) together, four processes that share the reader. joinrun.py LANG HALF CONFIGS OUT"""
import sys,os,json,time; os.environ.update(OMP_NUM_THREADS='1',OPENBLAS_NUM_THREADS='1',MKL_NUM_THREADS='1'); sys.path.insert(0,'/root/ag3/A-russian/A-russian')
from pathlib import Path; from multiprocessing import get_context; import warnings; warnings.filterwarnings('ignore')
import torch; torch.set_num_threads(1); torch.set_grad_enabled(False); import multivsr_wrap as W, graph_mv as J
def one(i):
    torch.set_num_threads(1); return J.run_graph(O/'agreed.json',O/'proj',O/'enc',O/f'{out}-{i}.jsonl',lang=la,half=half,conds=('quiet','cafe0','cafe5'),lock=0,configs=J.parse_configs(cf),ramble_obj=J.Ramble(),lips_obj=W.SharedLips(Q,T,device='cpu'),baseline_heard_jsonl=O/'heard.jsonl',shard=(i,4))
if __name__=='__main__':
    la,half,cf,out=sys.argv[1:5]; O=Path(f'/root/night/{la}'); t=time.time(); T=W.MultiVSRTokenizer.from_pretrained('/root/lips/models/whisper-v2-tok'); Q=torch.ao.quantization.quantize_dynamic(W.load_multivsr_decoder_model('/root/lips/dl/multivsr/model.pth',device='cpu'),{torch.nn.Linear},torch.qint8)
    with get_context('fork').Pool(4) as p: print(p.map(one,range(4),chunksize=1),'%.0f s'%(time.time()-t))
    open(O/f'{out}.jsonl','w').write(''.join(open(O/f'{out}-{i}.jsonl').read() for i in range(4)))
