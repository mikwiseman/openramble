#!/bin/bash
# "when to look" on new English people: films, texts by two outsiders, Ramble, FLARE's lips, both together
set -e; cd /root/night; export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 HF_HUB_OFFLINE=1; PY=/root/lips/env/bin/python; O=/root/night/en; L=$O/list.json; Q=/root/lips/py
case $1 in
 find) $PY prep.py en 140 3;;
 texts) $PY same.py en 0.58; $PY texts.py en
   $PY - <<'P'
import json,shutil,os
X=json.load(open('/root/night/en/agreed.json'))['clips']; m={x['spk'] for x in json.load(open('/root/lips/data/mosi.json'))}
X=[x for x in X if x['spk'] not in m and x['video_id'] not in m]
for x in X: x['half']='decide'; shutil.copy(x['wav'],f"/root/lips/data/wav/{x['id']}.npy")
json.dump(X,open('/root/night/en/list.json','w'),indent=0); print(len(X),'films',len({x['spk'] for x in X}),'people')
P
   ;;
 read) $PY $Q/mix.py $L all; $PY $Q/hear.py $L all quiet,cafe5,cafe0 0 4 $O/heard.jsonl; $PY $Q/crops.py $L 4; $PY $Q/crops.py $L 1 >/dev/null
   for i in 0 1 2 3; do $PY -c "import json;X=json.load(open('$L'));json.dump(X[$i::4],open('$O/l$i.json','w'))"; done
   sed "s#o=f'/root/lips/out/lips_{sys.argv\[2\]}.jsonl'#o='$O/lips-'+os.path.basename(sys.argv[1])+'l'#" $Q/lips.py > $O/lips_new.py
   for i in 0 1 2 3; do $PY $O/lips_new.py $O/l$i.json all 1 & done; wait;;
 join) $PY $Q/graph.py $L all quiet,cafe5,cafe0 0 own:0.7:2.1:own,wrong:0.7:2.1:other $O/fused.jsonl 4;;
esac
