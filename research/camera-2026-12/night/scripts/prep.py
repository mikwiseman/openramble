"""New people out of AVSpeech: language confirmed by Whisper large v3 turbo, further films of the same video fetched. prep.py ru|en MOST_PEOPLE FILMS_EACH"""
import sys,json,glob,os,subprocess,random,time,numpy as np,concurrent.futures as F; from multiprocessing import Pool; sys.path.insert(0,'/root/lips/py'); from zipfar import *
U='https://huggingface.co/datasets/global-optima-research/AVSpeech/resolve/main/avspeech-test.zip'; la,most,each=sys.argv[1],int(sys.argv[2]),int(sys.argv[3]); O=f'/root/night/{la}/'; A='/root/lips/dl/ru/mp3/'
def snd(p): r=subprocess.run(['ffmpeg','-nostdin','-v','error','-i',p,'-ac','1','-ar','16000','-f','f32le','-'],capture_output=True); return np.frombuffer(r.stdout,'f4').copy()
def start():
    global m; from faster_whisper import WhisperModel; m=WhisperModel('deepdml/faster-whisper-large-v3-turbo-ct2',device='cpu',compute_type='int8',cpu_threads=1,download_root='/root/lips/models/fw',local_files_only=True)
def sure(f): l,p,_=m.detect_language(snd(A+f.split('/')[-1])); return f,l,round(p,3)
if __name__=='__main__':
    R=[json.loads(l) for f in glob.glob('/root/night/lang-*.jsonl') for l in open(f)]; first=json.load(open('/root/night/first.json')); have={r['f']:r for r in R}
    C=[f for f in first if f in have and have[f][la]>=(.1 if la=='ru' else .9)]; C=C[:int(most*1.1)+3] if la=='en' else C
    c=O+'sure.jsonl'; done={r['f']:r for r in map(json.loads,open(c))} if os.path.exists(c) else {}
    with Pool(4,start) as p, open(c,'a') as o:
        for f,l,q in p.imap_unordered(sure,[f for f in C if f not in done]): done[f]=dict(f=f,lang=l,p=q); o.write(json.dumps(done[f])+'\n'); o.flush()
    V=[f.split('/')[1] for f in C if done[f]['lang']==la and done[f]['p']>=.9][:most]; S=set(V); print(len(C),'asked',len(V),'people sure')
    G={}
    for f,b in json.load(open('/root/lips/dl/ru/zip.json')):
        q=f.split('/')
        if len(q)==3 and q[1] in S and q[2].endswith(('_audio.mp3','.mp4')): G.setdefault(q[1],{}).setdefault(q[2].replace('_audio.mp3','').replace('_video.mp4','').replace('.mp4',''),{})[f[-3:]]=f
    X=[]
    for v in V:
        L=[]
        for k,z in sorted(G[v].items()):
            try: a,b=map(float,k[len(v)+1:].split('_')[:2])
            except ValueError: continue
            if len(z)==2 and 2.5<=b-a<=12: L.append(dict(id=k,spk=v,sec=round(b-a,2),mp3=z['mp3'],mp4=z['mp4']))
        random.Random('films'+v).shuffle(L); X+=L[:each]
    print(len(X),'films',len({x['spk'] for x in X}),'people',flush=True); [os.makedirs(O+d,exist_ok=True) for d in ('mp3','video','wav')]
    def get(part):
        z=open_far(U)
        for x in part:
            for k,d in ((x['mp3'],f"{O}mp3/{x['id']}.mp3"),(x['mp4'],f"{O}video/{x['id']}.mp4")):
                for t in range(4):
                    if os.path.exists(d): break
                    try: b=z.read(k); open(d+'.p','wb').write(b); os.replace(d+'.p',d)
                    except Exception as e: time.sleep(20*(t+1)); z=open_far(U)
    with F.ThreadPoolExecutor(6) as E: list(E.map(get,[X[i::6] for i in range(6)]))
    K=[]
    for x in X:
        if not(os.path.exists(f"{O}mp3/{x['id']}.mp3") and os.path.exists(f"{O}video/{x['id']}.mp4")): continue
        y=snd(f"{O}mp3/{x['id']}.mp3")
        if not 2.5*16000<=len(y)<=12.2*16000: continue
        np.save(f"{O}wav/{x['id']}.npy",y); K.append(dict(id=x['id'],spk=x['spk'],sec=round(len(y)/16000,3),wav=f"{O}wav/{x['id']}.npy",video=f"{O}video/{x['id']}.mp4",half='decide'))
    json.dump(K,open(O+'cand.json','w'),indent=0); print(len(K),'films ready',len({x['spk'] for x in K}),'people')
