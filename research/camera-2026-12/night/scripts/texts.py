"""Correct texts by two listeners that aren't Ramble. texts.py ru|en -> agreed.json"""
import sys,os,json,time,wave,subprocess,numpy as np; from multiprocessing import Pool; sys.path.insert(0,'/root/ag3/A-russian/A-russian'); os.environ['OMP_NUM_THREADS']='1'
la=sys.argv[1]; O=f'/root/night/{la}/'
def sw():
    global m; from faster_whisper import WhisperModel; m=WhisperModel('deepdml/faster-whisper-large-v3-turbo-ct2',device='cpu',compute_type='int8',cpu_threads=1,download_root='/root/lips/models/fw',local_files_only=True)
def w(x): s,_=m.transcribe(np.load(x['wav']),language=la,beam_size=5,condition_on_previous_text=False,without_timestamps=True); return dict(id=x['id'],text=' '.join(q.text.strip() for q in s))
def sg():
    global m; import onnx_asr,onnxruntime as ort; so=ort.SessionOptions(); so.intra_op_num_threads=1; so.inter_op_num_threads=1; m=onnx_asr.load_model('gigaam-v3-rnnt','/root/night/gigaam-v3',sess_options=so,providers=['CPUExecutionProvider'])
def g(x): return dict(id=x['id'],text=m.recognize(np.load(x['wav']),sample_rate=16000))
def stage(X,o,st,fn):
    done={json.loads(l)['id'] for l in open(o)} if os.path.exists(o) else set(); t=time.time()
    with Pool(4,st) as p, open(o,'a') as f:
        for r in p.imap_unordered(fn,[x for x in X if x['id'] not in done]): f.write(json.dumps(r,ensure_ascii=False)+'\n'); f.flush()
    print(o,'%.0f s'%(time.time()-t),flush=True)
if __name__=='__main__':
    from common import agreement_words,words_for_lang
    X=json.load(open(O+('halves.json' if la=='ru' else 'cand2.json'))); X=X['clips'] if isinstance(X,dict) else X; stage(X,O+'whisper.jsonl',sw,w)
    if la=='ru': stage(X,O+'other.jsonl',sg,g)
    else:
        os.makedirs(O+'w16',exist_ok=True)
        for x in X:
            p=O+f"w16/{x['id']}.wav"
            if not os.path.exists(p): y=np.load(x['wav']); f=wave.open(p,'w'); f.setnchannels(1); f.setsampwidth(2); f.setframerate(16000); f.writeframes((np.clip(y,-1,1)*32767).astype('<i2').tobytes()); f.close()
        P=[]
        for i in range(4): open(O+f'co{i}.txt','w').write('\n'.join(O+f"w16/{x['id']}.wav" for x in X[i::4])+'\n'); P.append(subprocess.Popen(['/root/night/cohere/reader','/root/night/cohere/c.gguf',O+f'co{i}.txt','en',O+f'co{i}.jsonl'],stderr=subprocess.DEVNULL,stdout=subprocess.DEVNULL))
        [p.wait() for p in P]; open(O+'other.jsonl','w').write(''.join(json.dumps(dict(id=(r:=json.loads(l))['file'].split('/')[-1][:-4],text=r['text']))+'\n' for i in range(4) for l in open(O+f'co{i}.jsonl')))
    A,B=({(r:=json.loads(l))['id']:r['text'] for l in open(O+f)} for f in ('whisper.jsonl','other.jsonl')); K=[]; why={}
    for x in X:
        if x['id'] not in A or x['id'] not in B: k='missing'
        else:
            s,d,n,q=agreement_words(A[x['id']],B[x['id']],lang=la); dig=any(c.isdigit() for c in A[x['id']]+B[x['id']])
            k='digit' if dig else 'short' if min(n,q)<5 else 'differ' if s<.95-1e-9 else 'ok'
        why[k]=why.get(k,0)+1
        if k=='ok': K.append(dict(x,ref=' '.join(words_for_lang(A[x['id']],la)),whisper=A[x['id']],other=B[x['id']],agree=round(s,3)))
    json.dump(dict(halves_sha256=json.load(open(O+'halves.json'))['manifest_sha256'] if la=='ru' else None,clips=K),open(O+'agreed.json','w'),indent=0,ensure_ascii=False)
    print(why,{h:(sum(x['half']==h for x in K),len({x['spk'] for x in K if x['half']==h}),sum(len(x['ref'].split()) for x in K if x['half']==h)) for h in ('choose','decide')},'(films, people, words)')
