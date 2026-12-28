#!/bin/bash
cd /root/lips; export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
while ! [ -f /root/own/join4.done ]; do sleep 3; done
/root/own/read438.sh
[ $(cat out/lips_438h[0-3].jsonl | wc -l) -eq 282 ] || { echo short > /root/own/all438.done; exit 1; }
mkdir -p data/enc-438h; mv -n data/enc-438h[0-3]/*.npy data/enc-438h/; cp data/enc-438h0/reader.txt data/enc-438h/; cat out/lips_438h[0-3].jsonl > out/lips_438h.jsonl
env/bin/python py/graph_aavsr.py data/mosi.json choose cafe0,cafe5 1 a:0.3:1.0:own,b:0.5:1.5:own,c:0.7:2.1:own,d:1.0:2.5:own,e:1.0:3.5:own,f:1.3:3.5:own /root/own/own-438.jsonl 4 models/aavsr/438.pth 438h >> /root/own/join-438.log 2>&1; echo fertig > /root/own/all438.done
