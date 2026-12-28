"""new English films: which look like a Mac's camera. en2.py cut -> crops list; en2.py pick -> cand2.json only with a face in 80% of the pictures"""
import json,sys,os,numpy as np
O='/root/night/en/'; X=json.load(open(O+'cand2.json')); m={x['spk'] for x in json.load(open('/root/lips/data/mosi.json'))}; L='/root/lips/data/lips/'
if sys.argv[1]=='pick':
    s={x['id']:float(np.load(L+x['id']+'.npz')['seen'].mean()) for x in X}; json.dump(s,open(O+'seen.json','w')); json.dump(X,open(O+'cand2-all.json','w'),indent=0)
    Y=[x for x in X if s[x['id']]>=.8]; json.dump(Y,open(O+'cand2.json','w'),indent=0); print(len(X),'films',len(Y),'with a face',len({x['spk'] for x in Y}),'people')
