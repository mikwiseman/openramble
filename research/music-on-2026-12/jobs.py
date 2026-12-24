"""What the reader has to read: every take as it is (a: nothing plays, b: something plays), after the app's own
canceller (d), after the long one (x), each with the Lock off and on. Lock on without a canceller is (c)."""
import json, os
D=os.environ['MUSIC_DIR'].rstrip('/')+'/'; J=[]
long={x['id']:x for x in map(json.loads,open(D+'long.jsonl'))}
for r in json.load(open(D+'takes.json')):
    t=D+'takes/'+r['id']; silent=t+'.silent.wav'
    import soundfile as sf, numpy as np
    sf.write(silent,np.zeros(len(sf.read(r['take'])[0])),16000,subtype='PCM_16')
    for lock in (False,True):
        L='on' if lock else 'off'; k=dict(lock=lock,enroll=r['voice'])
        def j(what,how,mic,**m): J.append(dict(id=f"{r['id']}|{what}|{how}|{L}",mic=mic,**k,**m))
        j('none|none','a',r['take']); j('none|none','d',r['take'],play=silent,echo=True,skip_same=True)
        for kind,p in r['plays'].items():
            play=f'{t}.{kind}.play.wav'
            j(f'{kind}|headphones','d',r['take'],play=play,echo=True,skip_same=True)
            y=long[f"{r['id']}|{kind}|headphones"]
            if y['applied']: j(f'{kind}|headphones','x',y['out'])
            for step in ('normal','quiet','loud'):
                if step+'_distortion_db' in p:
                    j(f'{kind}|{step}','b',f'{t}.{kind}.{step}.wav'); j(f'{kind}|{step}','d',f'{t}.{kind}.{step}.wav',play=play,echo=True,skip_same=True)
                    j(f'{kind}|{step}','x',long[f"{r['id']}|{kind}|{step}"]['out'])
rank={'none':0,'normal':1,'headphones':2,'quiet':3,'loud':3}
J.sort(key=lambda x:rank[x['id'].split('|')[2]])
open(D+'jobs.jsonl','w').write(''.join(json.dumps(x)+'\n' for x in J)); print(len(J))
