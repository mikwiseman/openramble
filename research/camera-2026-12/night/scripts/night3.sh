#!/bin/bash
cd /root/night; export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
./en.sh join > en-join.log 2>&1; ./en.sh join >> en-join.log 2>&1; echo "english read" >> night.log
./night-ru.sh
