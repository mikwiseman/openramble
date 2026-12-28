"""small Whisper names the language of every first clip. lang.py PART OF"""
import sys,json,os,subprocess,time,numpy as np; from faster_whisper import WhisperModel
a,b=int(sys.argv[1]),int(sys.argv[2]); m=WhisperModel('/root/night/fw-base',device='cpu',compute_type='int8',cpu_threads=1); D='/root/lips/dl/ru/mp3/'; o=f'/root/night/lang-{a}.jsonl'
P=json.load(open('/root/night/first.json'))[a::b]; done={json.loads(l)['f'] for l in open(o)} if os.path.exists(o) else set(); w=time.time()
with open(o,'a') as f:
    for p in P:
        if p in done: continue
        q=D+p.split('/')[-1]
        while not os.path.exists(q) and time.time()-w<2400 and os.path.exists('/root/night/fetching'): time.sleep(2)
        if not os.path.exists(q): continue
        r=subprocess.run(['ffmpeg','-nostdin','-v','error','-i',q,'-ac','1','-ar','16000','-f','f32le','-'],capture_output=True); x=np.frombuffer(r.stdout,'f4')
        if len(x)<16000: continue
        l,pr,al=m.detect_language(x); al=dict(al); f.write(json.dumps(dict(f=p,lang=l,p=round(pr,3),ru=round(al.get('ru',0),4),en=round(al.get('en',0),4),sec=round(len(x)/16000,2)))+'\n'); f.flush()
