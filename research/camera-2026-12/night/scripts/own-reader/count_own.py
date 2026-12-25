"""How good must a reader of our own be? The six pairs chosen on one half of the people, read on the other, and the other way round. count_own.py NAME [NAME..]"""
import json,sys,hashlib,os,numpy as np; sys.path.insert(0,'/root/ag1/0-when'); import job0_common as C
M=[x for x in json.load(open('/root/lips/data/mosi.json')) if x['half']=='choose']; rd=lambda f:[json.loads(l) for l in open(f)]
H={(r['id'],r['cond']):r['text'] for r in rd('/root/lips/out/h_choose.jsonl') if r['lock']==1}; S={r['id']:r['text'] for r in rd('/root/lips/out/second_choose.jsonl')}
ref={x['id']:C.clean_text(x['ref'],H[x['id'],'quiet'],S[x['id']])[0] for x in M}; sp=sorted({x['spk'] for x in M},key=lambda s:hashlib.sha256(('own'+s).encode()).hexdigest()); half={s:i%2 for i,s in enumerate(sp)}
K=('cafe0','cafe5'); err={x['id']:{} for x in M}
def e(i,t): return C.wrong(ref[i],t)
def boot(P,Q):   # P,Q: person -> [wrong, words]
    A=np.array([[*P[s],Q[s][0]] for s in sp],float); rng=np.random.default_rng(7); f=lambda t:(100*t[0]/t[1],100*t[2]/t[1],100*(1-t[2]/t[0]),100*(t[2]-t[0])/t[1])
    B=np.array([f(A[rng.integers(0,len(A),len(A))].sum(0)) for _ in range(10000)]); a,b,p,g=f(A.sum(0)); l,h=np.percentile(B[:,2],[2.5,97.5]); gl,gh=np.percentile(B[:,3],[2.5,97.5]); return f'{a:.1f} -> {b:.1f}, {p:.0f}% fewer ({l:.0f} to {h:.0f}), gap {g:+.1f} ({gl:+.1f} to {gh:+.1f})'
def per(fn,ks=K):
    P={s:[0,0] for s in sp}
    for x in M:
        for k in ks: P[x['spk']][0]+=fn(x,k); P[x['spk']][1]+=len(C.words(ref[x['id']]))
    return P
ear=lambda x,k:e(x['id'],H[x['id'],k])
for n in sys.argv[1:]:
    R={(r['id'],r['cond'],r['cfg']):r['text'] for r in rd(f'/root/own/own-{n}.jsonl')}; cf=sorted({k[2] for k in R}); miss=sum((x['id'],k,c) not in R for x in M for k in K for c in cf)
    if miss: print(n,'missing',miss); 
    pick={}
    for h in (0,1): pick[h]=min(cf,key=lambda c:sum(e(x['id'],R.get((x['id'],k,c),H[x['id'],k])) for x in M if half[x['spk']]==h for k in K))
    own=lambda x,k:e(x['id'],R.get((x['id'],k,pick[1-half[x['spk']]]),H[x['id'],k])); print(n,'pairs chosen',pick)
    for t,ks in (('cafe',K),('as loud',K[:1]),('5 dB quieter',K[1:])): print('  %-13s'%t,boot(per(ear,ks),per(own,ks)))
    print('  every pair, cafe:',{c:round(100*(1-sum(e(x['id'],R.get((x['id'],k,c),H[x['id'],k])) for x in M for k in K)/sum(ear(x,k) for x in M for k in K)),1) for c in cf})
    f=f'/root/own/other-{n}.jsonl'
    if os.path.exists(f):
        O={(r['id'],r['cond'],r['cfg']):r['text'] for r in rd(f)}; lack=sum((x['id'],k,pick[1-half[x['spk']]]) not in O for x in M for k in K); print('   somebody elses lips: rows lacking',lack)
        if lack: continue
        oth=lambda x,k:e(x['id'],O.get((x['id'],k,pick[1-half[x['spk']]]),H[x['id'],k])); print('   today -> somebody elses lips',boot(per(ear),per(oth))); print("   somebody elses -> own",boot(per(oth),per(own)))
