"""MultiVSR on all films: cut the faces, turn pictures into numbers, write the lips' own sentences. Four at a time, the models are shared. lipsrun.py ru  (reads agreed.json)"""
import sys,os,json,time; os.environ.update(OMP_NUM_THREADS='1',OPENBLAS_NUM_THREADS='1',MKL_NUM_THREADS='1'); sys.path.insert(0,'/root/ag3/A-russian/A-russian')
from pathlib import Path; from multiprocessing import get_context; import warnings; warnings.filterwarnings('ignore')
la=sys.argv[1]; O=Path(f'/root/night/{la}'); MAN=O/'agreed.json'
def crops(i):
    import crops_mv as K; m=K.load_manifest_clips(MAN); p=O/f'man-{i}.json'; json.dump(m[i::4],open(p,'w'))
    d=O/f'part{i}'; d.mkdir(exist_ok=True); (d/'crops').exists() or os.symlink(O/'crops',d/'crops'); return K.run_crops(p,Path('/root/lips/work_a/sample_geometry.json'),d,landmarker_path=Path('/root/lips/models/face_landmarker.task'))
def models():
    global torch,W,V,M,Q,T; import torch; torch.set_num_threads(1); torch.set_grad_enabled(False); import multivsr_wrap as W
    D='/root/lips/dl/multivsr/'; T=W.MultiVSRTokenizer.from_pretrained('/root/lips/models/whisper-v2-tok'); M=W.load_multivsr_decoder_model(D+'model.pth',device='cpu'); V=W.load_multivsr_visual_encoder(D+'feature_extractor.pth',device='cpu'); Q=torch.ao.quantization.quantize_dynamic(M,{torch.nn.Linear},torch.qint8)
def look(x):
    import numpy as np; torch.set_num_threads(1); t=time.time(); r=dict(id=x['id'],spk=x['spk'],half=x['half'],lang=la)
    try:
        z=np.load(O/'crops'/f"{x['id']}.npz"); r['seen']=round(float(z['seen'].mean()),3) if len(z['seen']) else 0.
        if 'face96' not in z or not len(z['face96']): return dict(r,status='no_face',text='',nbest=[])
        E=W.encode_faces_multivsr(z['face96'],V,M,device='cpu',fp16=False); t1=time.time(); n=W.SharedLips(Q,T,device='cpu').say(E,lang=la,beam=10)
        p=O/'enc'/f"{x['id']}.npy"; np.save(str(p)+'.tmp.npy',E.astype(np.float16)); os.replace(str(p)+'.tmp.npy',p); return dict(r,status='ok',text=n[0][0] if n else '',nbest=n,sec=len(E)/25,ms=[round(1000*(t1-t)),round(1000*(time.time()-t1))])
    except Exception as e: return dict(r,status='error',error=repr(e)[:200],text='',nbest=[])
if __name__=='__main__':
    for d in ('crops','enc'): (O/d).mkdir(exist_ok=True)
    t=time.time(); c=get_context('fork')
    with c.Pool(2) as p: print(p.map(crops,range(4),chunksize=1),'%.0f s'%(time.time()-t),flush=True)
    models(); o=O/'lips.jsonl'; done={json.loads(l)['id'] for l in open(o)} if o.exists() else set(); from common import load_manifest_clips; X=[x for x in load_manifest_clips(MAN) if x['id'] not in done]
    with c.Pool(4) as p, open(o,'a') as f:
        for r in p.imap_unordered(look,X): f.write(json.dumps(r,ensure_ascii=False)+'\n'); f.flush()
    print('lips','%.0f s'%(time.time()-t))
