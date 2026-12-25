#!/bin/bash
# the answer to "when to look" on new people, read once; beside it the first 243 films with those that show no face
cd /root/night; export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1; P=/root/lips/env/bin/python; W=/root/ag1/0-when; R="--rule /root/night/when-rule-8.json --half all --lock 0 --draws 5000 --audio-dir /root/lips/data/mix"
(cd $W; $P decide.py $R --list /root/night/en/list.json --heard /root/night/en/heard.jsonl --fused /root/night/en/fused.jsonl --out /root/night/en/verdict.json --sentences-out /root/night/en/sentences.jsonl)
$P - <<'Q'
import json,numpy as np
O='/root/night/en/'; X=json.load(open(O+'list-1.json')); F=[json.loads(l) for l in open(O+'fused.jsonl')]; H={(r['id'],r['cond']):r for r in map(json.loads,open(O+'heard.jsonl'))}
have={(r['id'],r['cond'],r['cfg']) for r in F}; ids={x['id'] for x in X}; G=[r for r in F if r['id'] in ids]; n=0
for x in X:
    for c in ('quiet','cafe5','cafe0'):
        for k in ('own','wrong'):
            if (x['id'],c,k) not in have: t=H[x['id'],c]['text']; n+=1; G.append(dict(id=x['id'],cond=c,lock=0,cfg=k,text=t,ok=False,heard=[t],best=[[t,0,0,0]],seen=[]))
open(O+'fused-1.jsonl','w').write(''.join(json.dumps(r)+'\n' for r in G)); open(O+'heard-1.jsonl','w').write(''.join(json.dumps(r)+'\n' for r in H.values() if r['id'] in ids)); print(len(X),'films,',n//6,'without lips')
Q
(cd $W; $P decide.py $R --list /root/night/en/list-1.json --heard /root/night/en/heard-1.jsonl --fused /root/night/en/fused-1.jsonl --out /root/night/en/verdict-all.json)
