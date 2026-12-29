"""How long a lip lesson takes on this computer, with the finished program and nothing of a real reader or face.

    python3 pace.py artifacts/lesson-helper/ramble-lessons some/new/folder 5 15

It writes a reader of made-up numbers in the size and form of the real one (380 MB) and made-up dictations, asks the program for a lesson of 5
minutes and one of 15, and prints how long each took. What is learned is worth nothing, the work is the same. Needs only Python."""
import json,os,random,resource,struct,subprocess,sys,time
D,FF=768,3072; WORDS=['so','it','is','me','we','go','to','do']; KNOWN=['<s>','<pad>','</s>','<unk>','\u2581']+['\u2581'+w for w in WORDS]; KNOWN+=['x%d'%i for i in range(1000-len(KNOWN))]
dice=random.Random(1); POOL={}
def open_numbers(n,level,spread):
    k=(n,level,spread)
    if k not in POOL: POOL[k]=struct.pack('<%df'%n,*(level+spread*dice.uniform(-1.7,1.7) for _ in range(n)))
    return POOL[k]
def packed(into,out):  # rows of 32 small whole numbers behind one short float
    if into not in POOL: POOL[into]=b''.join(struct.pack('<e',.7/into**.5/74)+bytes(dice.randrange(256) for _ in range(32)) for _ in range(4096))
    n=into*out//32*34; return (POOL[into]*(n//len(POOL[into])+1))[:n]
def reader(path):
    T=[]; put=lambda name,sizes,level,spread: T.append((name,sizes,0,open_numbers(size(sizes),level,spread))); size=lambda s: s[0]*(s[1] if len(s)>1 else 1)
    def table(name,a,b,bias=True):
        T.append((name+'.weight',[a,b],8,packed(a,b)))
        if bias: put(name+'.bias',[b],0,.05)
    def norm(name,n,bias=True):
        put(name+'.weight',[n],1,.1)
        if bias: put(name+'.bias',[n],0,.05)
    S,K=(96,192,384,768),(7,7,5,3)
    for eye in ('face.','lip.'):
        put(eye+'stem.weight',[80,96],0,.1); norm(eye+'stem_norm',96)
        for i in range(4):
            if i: norm(f'{eye}down.{i}.norm',S[i-1]); table(f'{eye}down.{i}.conv',4*S[i-1],S[i])
            for j in range(2): p=f'{eye}stages.{i}.{j}.'; put(p+'dwconv.weight',[S[i],K[i]**2],0,.15); put(p+'dwconv.bias',[S[i]],0,.05); norm(p+'norm',S[i]); put(p+'gamma',[S[i]],.2,.1); table(p+'pwconv1',S[i],4*S[i]); table(p+'pwconv2',4*S[i],S[i])
        norm(eye+'norm',D); table(eye+'proj',D,D)
    norm('layer_norm',3*D); table('post_extract_proj',3*D,D)
    for i in range(18):
        p=f'enc.{i}.'
        for n in ('input_layernorm1','input_layernorm2','input_layernorm3','post_layernorm','conv.net.0','conv.net.6'): norm(p+n,D,False)
        put(p+'conv.net.4.conv.weight',[D,15],0,.2); put(p+'conv.net.4.conv.bias',[D],0,.05); table(p+'conv.net.1',D,2*D); table(p+'conv.net.8',D,D)
        table(p+'self_attn.q_proj',D,D); table(p+'self_attn.k_proj',D,128); table(p+'self_attn.v_proj',D,128); table(p+'self_attn.o_proj',D,D,False)
        for m in ('mlp1.','mlp2.'): table(p+m+'gate_proj',D,FF,False); table(p+m+'up_proj',D,FF,False); table(p+m+'down_proj',FF,D,False)
    for i in range(6):
        p=f'dec.{i}.'
        for a in ('self_attn','encoder_attn'):
            for n in ('q_proj','k_proj','v_proj','out_proj'): table(f'{p}{a}.{n}',D,D)
            norm(f'{p}{a}_layer_norm',D)
        table(p+'fc1',D,FF); table(p+'fc2',FF,D); norm(p+'final_layer_norm',D)
    # The last norm always gives about the same row, and the words of the lesson lie along it. So they are likely, as they are to a reader that can read: a sentence it finds impossible would teach nothing and cost no time.
    row=[dice.gauss(0,1) for _ in range(D)]; T.append(('dec.layer_norm.weight',[D],0,struct.pack('<%df'%D,*[.05]*D))); T.append(('dec.layer_norm.bias',[D],0,struct.pack('<%df'%D,*row)))
    long=sum(x*x for x in row); T.append(('dec.embed_tokens.weight',[D,1000],0,b''.join(struct.pack('<%df'%D,*((8*x/long if 5<=k<5+len(WORDS) or k==2 else 0)+dice.gauss(0,.01) for x in row)) for k in range(1000))))
    text=lambda s: struct.pack('<Q',len(s.encode()))+s.encode(); many=lambda t,n,b: struct.pack('<IIQ',9,t,n)+b
    H=[('general.architecture',struct.pack('<I',8)+text('flare-lips')),('general.alignment',struct.pack('<II',4,32)),('flare.dict.pieces',many(8,1000,b''.join(map(text,KNOWN)))),('flare.spm.pieces',many(8,1000,b''.join(map(text,KNOWN)))),
       ('flare.spm.scores',many(6,1000,struct.pack('<1000f',*(-i/100 for i in range(1000))))),('flare.spm.types',many(5,1000,struct.pack('<1000i',*([3,3,3,2]+[1]*996))))]
    head=b'GGUF'+struct.pack('<IQQ',3,len(T),len(H))+b''.join(text(k)+v for k,v in H); at=0
    for name,sizes,kind,data in T: head+=text(name)+struct.pack('<I',len(sizes))+struct.pack('<%dQ'%len(sizes),*sizes)+struct.pack('<IQ',kind,at); at+=(len(data)+31)//32*32
    with open(path,'wb') as f:
        f.write(head+bytes(-len(head)%32))
        for *_,data in T: f.write(data+bytes(-len(data)%32))
    # Which reader this is, as ore_lips_model_mark in the engine counts it: over the norms and the table of words.
    G={name:data for name,*_,data in T}; mark=14695981039346656037
    N=[f'enc.{i}.{n}.weight' for i in range(18) for n in ('input_layernorm1','input_layernorm2','input_layernorm3','post_layernorm','conv.net.0','conv.net.6')]
    N+=[f'dec.{i}.{n}.{w}' for i in range(6) for n in ('self_attn_layer_norm','encoder_attn_layer_norm','final_layer_norm') for w in ('weight','bias')]+['dec.embed_tokens.weight']
    for n in N:
        for x in G[n]: mark=(mark^x)*1099511628211&0xffffffffffffffff
    return mark
def takes(folder,minutes,mark):
    """dictations of 6 sentences: 4 seconds with 11 words, then half a second of silence"""
    row=b''.join(struct.pack('<e',dice.gauss(0,.5)) for _ in range(D*997)); L=[]
    for i in range(round(minutes*60/6/4.4)):
        times=[]; said=[]
        for s in range(6):
            for w in range(11): a=s*112+w*9; times.append((a,a+8)); said.append(dice.choice(WORDS))
        n=6*112; at=2*D*dice.randrange(200); path=f'{folder}/{i}.eyes'
        with open(path,'wb') as f: f.write(b'OREYES01'+struct.pack('<QIII',mark,D,n,len(times))+b''.join(struct.pack('<II',*t) for t in times)+row[at:at+2*D*n])
        L.append(dict(id=str(i),date=float(i),eyes=path,said=' '.join(said)))
    return L
def ask(program,job):
    start=time.time(); p=subprocess.Popen([program,'--lips'],stdin=subprocess.PIPE,stdout=subprocess.PIPE); p.stdin.write(json.dumps(job).encode()); p.stdin.close(); last=None
    for line in p.stdout:
        last=json.loads(line)
        if 'working' in last: print('\r%3.0f%% after %.0f s '%(100*last['working']['share'],time.time()-start),end='',file=sys.stderr,flush=True)
    p.wait(); return last,time.time()-start
if __name__=='__main__':
    program,folder=os.path.abspath(sys.argv[1]),os.path.abspath(sys.argv[2]); os.makedirs(folder); mark=reader(folder+'/lips.gguf')
    for m in map(float,sys.argv[3:]):
        place=f'{folder}/{m:g}'; os.makedirs(place); L=takes(place,m,mark)
        last,sec=ask(program,dict(takes=L,reader=folder+'/lips.gguf',personal=place+'/PersonalLips')); most=resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss/(1e9 if sys.platform=='darwin' else 1e6)
        print(f'{m:g} minutes: {sec:.0f} s, at most {most:.1f} GB, {json.dumps(last)}',flush=True)
