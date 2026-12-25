#!/bin/bash
# one thing after another: English "when to look" first, then the Russian films
cd /root/night; export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1; P=/root/lips/env/bin/python
while [ -d /proc/11470 ]; do sleep 3; done
./en.sh read > en-read.log 2>&1; ./en.sh join > en-join.log 2>&1; ./en.sh join >> en-join.log 2>&1; echo "english read" >> night.log
$P prep.py ru 400 6 > ext.log 2>&1; $P same.py ru 0.58 >> ext.log 2>&1; $P extend.py >> ext.log 2>&1 && ./ru.sh texts > ru-texts2.log 2>&1
./ru.sh sound > ru-sound.log 2>&1; ./ru.sh lips > ru-lips.log 2>&1; echo "russian read" >> night.log
