#!/bin/bash
# more English people, only films with a face; then "when to look" on all of them; then Russian
cd /root/night; export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1; P=/root/lips/env/bin/python; Q=/root/lips/py
while pgrep -f lips_new.py >/dev/null; do sleep 3; done
cp en/list.json en/list-1.json; cp en/agreed.json en/agreed-1.json
$P prep.py en 240 3 > en-find2.log 2>&1; $P prep.py en 240 3 >> en-find2.log 2>&1
$P same.py en 0.58 > en-texts2.log 2>&1; $P $Q/crops.py en/cand2.json 4 >> en-texts2.log 2>&1; $P en2.py pick >> en-texts2.log 2>&1
sed 's#same.py en 0.58; $PY ##' en.sh > en3.sh; chmod +x en3.sh; ./en3.sh texts >> en-texts2.log 2>&1
./en.sh read > en-read2.log 2>&1; ./en.sh join > en-join.log 2>&1; ./en.sh join >> en-join.log 2>&1; echo "english read" >> night.log
./night-ru.sh
