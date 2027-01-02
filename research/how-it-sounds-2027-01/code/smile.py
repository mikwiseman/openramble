"""With a smile. smile.py line: spreads and lines from ordinary meetings (AMI, CC BY 4.0) alone. smile.py read: all of CREMA-D, once."""
import json,sys,os,csv,time,hashlib,numpy as np,glob
R=os.path.expanduser('~/.openramble/voice-tone/'); F=R+'out/face/'; OUT=F+'smile-line.json'
def clips(files):
    r={}
    for f in files:
        for l in open(f):
            try: o=json.loads(l)
            except ValueError: continue
            a=np.array(o['frames'],float).reshape(-1,4); r[o['id']]=(np.percentile(a[:,:2],75,axis=0) if len(a) else np.full(2,np.nan),len(a)/max(1,o['total']))
    return r
def relative(c,who,plain,least):
    ids=[i for i in c if i in who and np.isfinite(c[i][0]).all()]; g={}
    for i in ids: g.setdefault(who[i],[]).append(i)
    d={}
    for w,l in g.items():
        for i in l:
            o=[c[k][0] for k in l if k!=i and plain(k)]
            if len(o)>=least: d[i]=c[i][0]-np.median(o,0)
    return d
if sys.argv[1]=='line':
    c=clips([F+'face_ami.jsonl']); who=dict(l.split() for l in open(F+'ami_who.txt')); d=relative(c,who,lambda k:True,4); X=np.array(list(d.values())); sd=X.std(0); s=(X/sd).sum(1)
    n=dict(sd=sd.tolist(),smile=float(np.quantile(s,.995)),none=float(np.quantile(s,.5))); json.dump(n,open(OUT,'w')); print(len(c),'clips',len(d),'used',len({who[i] for i in d}),'people',n,'top',np.sort(s)[-6:].round(2),hashlib.sha256(open(OUT,'rb').read()).hexdigest())
else:
    if os.path.exists(OUT+'.read'): sys.exit('already read')
    c=clips(glob.glob(F+'face_c*.jsonl')); assert len(c)>7400,len(c); open(OUT+'.read','w').write(time.strftime('%F %T')); n=json.load(open(OUT)); print(time.strftime('%F %T'),hashlib.sha256(open(OUT,'rb').read()).hexdigest())
    v={}
    for x in csv.DictReader(open(R+'data/tabulatedVotes.csv')):
        if x['']and int(x[''])//100000==2: v[x['fileName']]={k:float(x[k]) for k in 'AFHSDN'}|{'n':float(x['numResponses'])}
    d=relative(c,{i:i[:4] for i in c},lambda k:'_NEU_' in k,4); ids=[i for i in d if i in v]; s=np.array([(d[i]/n['sd']).sum() for i in ids]); seen=np.array([c[i][1] for i in ids])
    joy=np.array([v[i]['H']/max(1,v[i]['n']) for i in ids]); most=np.array([v[i]['H']>max(v[i][k] for k in 'AFSDN') for i in ids]); act=np.array([i.split('_')[2] for i in ids])
    m=s>=n['smile']; z=(s<n['none'])&(seen>=.8); p=lambda a,b:f'{a} of {b} = {100*a/max(1,b):.1f}%'
    print(len(ids),'clips'); print('smile: right',p((m&most).sum(),m.sum()),'| neutral marked',p((m&(act=='NEU')).sum(),(act=='NEU').sum()),'| found',p((m&most).sum(),most.sum()))
    print('no smile: right',p((z&(joy<.2)).sum(),z.sum()),'| given to',p(z.sum(),len(ids)),'| given to true smiles',p((z&most).sum(),most.sum()))
    print('marked of 100 by what was acted',{a:round(100*m[act==a].mean(),1) for a in np.unique(act)})
    print('not for the verdict: best any line could do',[(q,p((most&(s>=t)).sum(),(s>=t).sum()),'found',round(100*(s[most]>=t).mean())) for q in(.9,.95,.97,.99) for t in[np.quantile(s[act=='NEU'],q)]])
