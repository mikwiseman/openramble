#!/bin/bash
cd /root/lips; export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
for i in 0 1 2 3; do env/bin/python py/lips_aavsr.py ~/own/m$i.json choose 1 models/aavsr/438.pth 438h$i > ~/own/l438-$i.log 2>&1 & done; wait; echo fertig > ~/own/read438.done
