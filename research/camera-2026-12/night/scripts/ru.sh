#!/bin/bash
# the Russian test from finding the films to the choice of the weights; every step goes on where it stopped
set -e; cd /root/night; export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 HF_HUB_OFFLINE=1; PY=/root/lips/env/bin/python; A=/root/ag3/A-russian/A-russian; O=/root/night/ru; M=$O/agreed.json
case $1 in
 find) $PY prep.py ru 170 4;;
 halves) $PY $A/split_halves.py --candidates $O/cand2.json --out $O/halves.json;;
 texts) $PY texts.py ru;;
 sound) $PY $A/mix_ru.py --manifest $M --wav-dir $O/wav --demand-dir /root/lips/dl/demand --out-dir $O
        $PY $A/hear_ru.py --manifest $M --mix-root $O/mix --out-dir $O --out-jsonl $O/heard.jsonl --half all --conds quiet,cafe0,cafe5 --locks 0 --workers 4;;
 lips) $PY lipsrun.py ru;;
 choose) G="g1:0.3:1.0:own,g2:0.5:1.5:own,g3:0.7:2.1:own,g4:1.0:2.5:own,g5:1.0:3.5:own,g6:1.3:3.5:own"
        $PY joinrun.py ru choose $G g_choose
        grep '"half": "choose"' $O/heard.jsonl > $O/h_choose.jsonl
        $PY $A/choose_weights.py --manifest $M --heard-choose $O/h_choose.jsonl --fused-choose $O/g_choose.jsonl --configs $G --out $O/weights.json --lang ru --lock 0;;
 decide) C=$($PY -c "import json; print(json.load(open('$O/weights.json'))['decide_configs_command'])"); echo "$C"; $PY joinrun.py ru decide "$C" g_decide
        grep '"half": "decide"' $O/heard.jsonl > $O/h_decide.jsonl;;
 verdict) $PY $A/verdict_ru.py --manifest $M --heard-decide $O/h_decide.jsonl --fused-decide $O/g_decide.jsonl --lips-decide $O/lips.jsonl --weights $O/weights.json --out-dir $O/verdict --lang ru --dataset avspeech --lock 0;;
esac
