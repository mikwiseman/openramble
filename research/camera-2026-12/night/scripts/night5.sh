#!/bin/bash
cd /root/night; export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1; P=/root/lips/env/bin/python
./ru.sh texts > ru-texts2.log 2>&1; echo "russian texts" >> night.log
$P lipsrun_mv.py > mv.log 2>&1; echo "second reader" >> night.log
./ru.sh sound > ru-sound.log 2>&1; ./ru.sh lips > ru-lips.log 2>&1; echo "russian read" >> night.log
