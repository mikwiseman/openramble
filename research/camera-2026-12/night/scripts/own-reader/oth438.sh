#!/bin/bash
cd /root/lips; export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
env/bin/python py/graph_aavsr.py data/mosi.json choose cafe0,cafe5 1 $1 /root/own/other-438.jsonl 4 models/aavsr/438.pth 438h >> /root/own/join-438.log 2>&1; echo fertig > /root/own/oth438.done
