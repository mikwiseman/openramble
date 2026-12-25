"""More Russian films: old people keep their half, new people are split by the same program. extend.py -> halves.json"""
import json,sys,os; from pathlib import Path; from collections import defaultdict; sys.path.insert(0,'/root/ag3/A-russian/A-russian')
import split_halves as S; from common import now_timestamps,sha256_json
O='/root/night/ru/'; old=json.load(open(O+'halves-1.json')); new=json.load(open(O+'cand2.json'))
person={c['video_id']:c['spk'] for c in old['clips']}; half={c['spk']:c['half'] for c in old['clips']}; have={c['id'] for c in old['clips']}
group=defaultdict(set)
for c in new: group[c['spk']].add(c['video_id'])
n=defaultdict(int); X=[dict(c) for c in old['clips']]
for c in X: n[c['spk']]+=1
for c in new:
    if c['id'] in have: continue
    known={person[v] for v in group[c['spk']] if v in person}
    p=person.get(c['video_id']) or (sorted(known)[0] if known else c['spk'])
    if len(known)>1 and c['video_id'] not in person: continue   # sounds like two people of different halves: left out
    if n[p]>=6: continue
    n[p]+=1; X.append(dict(c,spk=p,half=half.get(p)))
fresh=[c for c in X if c['half'] is None]; m=S.assign_speaker_halves(fresh,salt=old['salt'])
for c in fresh: c['half']=m[c['spk']]
X.sort(key=lambda c:(c['spk'],c['id'])); a={c['spk'] for c in X if c['half']=='choose'}; b={c['spk'] for c in X if c['half']=='decide'}; assert not a&b and len({c['id'] for c in X})==len(X)
t=now_timestamps(); h={c['id']:c['half'] for c in X}; assert all(h[c['id']]==c['half'] for c in old['clips'])
d=dict(old,frozen_at_utc=t['utc'],frozen_at_msk=t['msk'],source_candidates=O+'cand2.json',n_clips=len(X),n_speakers=len(a|b),clips=X,first_freeze=old['manifest_sha256'])
for k,s in (('choose',a),('decide',b)): L=[c for c in X if c['half']==k]; d[k]=dict(n_clips=len(L),n_speakers=len(s),total_sec=round(sum(c['sec'] for c in L),1))
d['manifest_sha256']=sha256_json(dict(salt=old['salt'],clips=[dict(id=c['id'],spk=c['spk'],half=c['half']) for c in X])); S.verify_frozen_halves(d); json.dump(d,open(O+'halves.json','w'),indent=0,ensure_ascii=False); print(d['n_clips'],'films',d['n_speakers'],'people',d['choose'],d['decide'],d['manifest_sha256'][:12])
