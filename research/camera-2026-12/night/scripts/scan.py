"""First clip of every video: fetch the sound, a small Whisper names the language. Several workers."""
import sys,json,random,os,concurrent.futures as F; sys.path.insert(0,'/root/lips/py'); from zipfar import *
U='https://huggingface.co/datasets/global-optima-research/AVSpeech/resolve/main/avspeech-test.zip'
L=[f for f,_ in json.load(open('/root/lips/dl/ru/zip.json')) if f.endswith('.mp3')]; random.Random(5).shuffle(L)
mv=set(open('/root/night/ytids.txt').read().split()); seen=set(); P=[]
for f in L:
    v=f.split('/')[1]
    if v not in seen: seen.add(v); P.append(f)
print(len(P),'videos',sum(f.split('/')[1] in mv for f in P),'in the readers list',flush=True); P=[f for f in P if f.split('/')[1] not in mv]
D='/root/lips/dl/ru/mp3/'; N=[f for f in P if not os.path.exists(D+f.split('/')[-1])]; print(len(P),'to hear',len(N),'to fetch',flush=True); json.dump(P,open('/root/night/first.json','w'))
def job(part):
    z=open_far(U); n=0
    for f in part:
        try: d=z.read(f); open(D+f.split('/')[-1]+'.p','wb').write(d); os.replace(D+f.split('/')[-1]+'.p',D+f.split('/')[-1]); n+=1
        except Exception as e:
            print(f,repr(e)[:80],flush=True)
            try: z=open_far(U)
            except Exception: pass
    return n
with F.ThreadPoolExecutor(5) as E: print(sum(E.map(job,[N[i::5] for i in range(5)])),'fetched')
