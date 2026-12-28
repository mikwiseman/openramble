import json,sys; sys.path.insert(0,'/root/lips/py'); from words import words,wrong
M={x['id']:x['ref'] for x in json.load(open('/root/lips/data/mosi.json'))}
for n in sys.argv[1:]:
    R=[json.loads(l) for l in open(f'/root/lips/out/lips_{n}.jsonl')]; e=[wrong(M[r['id']],r['text']) for r in R]; e=[q if isinstance(q,(int,float)) else q[0] for q in e]; w=sum(len(words(M[r['id']])) for r in R); print(n,len(R),'lips alone %.1f wrong of 100'%(100*sum(e)/w))
