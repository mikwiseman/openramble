import json,sys,shutil; sys.path.insert(0,'/root/ag3/A-russian/A-russian'); from common import words_for_lang; from collections import Counter; from rapidfuzz.distance import Levenshtein as L
O='ru/'; D=json.load(open(O+'agreed.json')); V={r['id']:r for r in map(json.loads,open(O+'lips.jsonl'))}; shutil.copy(O+'agreed.json',O+'agreed-all.json')
F=[c for c in D['clips'] if V[c['id']]['status']=='ok' and V[c['id']]['seen']>=.8]; print(Counter(r['status'] for r in V.values()))
for h in ('choose','decide'): X=[c for c in F if c['half']==h]; print(h,len(X),'films with a face',len({c['spk'] for c in X}),'people',sum(len(c['ref'].split()) for c in X),'words')
e=n=0
for c in F:
    if c['half']!='choose': continue
    a=words_for_lang(c['ref'],'ru'); b=words_for_lang(V[c['id']]['text'],'ru'); e+=L.distance(a,b); n+=len(a)
print('lips alone, choosing half: %.1f wrong of 100'%(100*e/n)); json.dump(dict(D,clips=F),open(O+'agreed.json','w'),indent=0,ensure_ascii=False); shutil.copy(O+'agreed.json',O+'agreed-face.json')
