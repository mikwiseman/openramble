#!/bin/bash
cd /root/lips; export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1; P="own:x"; G=a:0.3:1.0:own,b:0.5:1.5:own,c:0.7:2.1:own,d:1.0:2.5:own,e:1.0:3.5:own,f:1.3:3.5:own
for n in $*; do for k in 1 2 3; do env/bin/python py/graph_aavsr.py data/mosi.json choose cafe0,cafe5 1 $G /root/own/own-$n.jsonl 4 models/aavsr/$n.pth ${n}h >> /root/own/join-$n.log 2>&1 && break; done; done; echo fertig >> /root/own/join.done
