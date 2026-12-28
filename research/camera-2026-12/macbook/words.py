"""How words are compared: small letters, no apostrophes, numbers as words, no um. Same for everybody."""
import re,unicodedata,numpy as np
from rapidfuzz.distance import Levenshtein as Lv
ONE='zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen'.split(); TEN='x x twenty thirty forty fifty sixty seventy eighty ninety'.split()
ORD={'1st':'first','2nd':'second','3rd':'third','4th':'fourth','5th':'fifth','10th':'tenth'}
def num(n):
    n=int(n)
    if n<20: return [ONE[n]]
    if n<100: return [TEN[n//10]]+([ONE[n%10]] if n%10 else [])
    if n<1000: return [ONE[n//100],'hundred']+(num(n%100) if n%100 else [])
    if 1900<=n<2000: return num(n//100)+(num(n%100) if n%100>9 else ['oh',ONE[n%100]] if n%100 else ['hundred'])
    if 2000<=n<2100: return ['two','thousand']+(num(n%100) if n%100 else [])
    if n<1000000: return num(n//1000)+['thousand']+(num(n%1000) if n%1000 else [])
    return list(str(n))
DROP={'um','uh','umm','uhh','uhm','hmm','mm','mhm','er','erm','ah','eh','hm','mmm'}
SAME={'ok':'okay','alright':'all right','cos':'because','cause':'because','cuz':'because','gonna':'going to','wanna':'want to','gotta':'got to','kinda':'kind of','sorta':'sort of','dvd':'d v d','tv':'t v','mr':'mister','dr':'doctor','vs':'versus','ya':'you','yep':'yeah','em':'them','im':'i am','ive':'i have','youre':'you are','youve':'you have','youll':'you will','hes':'he is','shes':'she is','its':'it is','thats':'that is','theres':'there is','therere':'there are','whats':'what is','whos':'who is','theyre':'they are','theyve':'they have','weve':'we have','couldve':'could have','wouldve':'would have','shouldve':'should have','lets':'let us'}
def words(t):
    t=unicodedata.normalize('NFKC',t or '').lower().replace('’',"'").replace("'",'').replace('%',' percent ').replace('&',' and '); t=re.sub(r'(\d),(\d{3})',r'\1\2',t); t=re.sub(r'\$(\d+)',r'\1 dollars',t); o=[]
    for w in re.findall(r'[^\W_]+',t):
        if w in ORD: o.append(ORD[w]); continue
        if re.fullmatch(r'\d+d',w): o+=num(w[:-1])+['d']; continue
        for q in re.findall(r'\d+|[^\W\d]+',w):
            if q.isdigit(): o+=num(q)
            elif q in DROP: continue
            else: o+=SAME.get(q,q).split()
    return o
def wrong(ref,hyp): return Lv.distance(words(ref),words(hyp))
def compare(R,a,b,draws=2000,seed=7):
    """R: clips with spk, ref. a, b: texts. Returns wrong of 100 for a and b, the gap with its paired 95% interval over whole people, and percent fewer with its interval"""
    who=sorted({r['spk'] for r in R}); at={w:i for i,w in enumerate(who)}; ix=[at[r['spk']] for r in R]; n=np.bincount(ix,[len(words(r['ref'])) for r in R],len(who)); A=np.bincount(ix,[wrong(r['ref'],t) for r,t in zip(R,a)],len(who)); B=np.bincount(ix,[wrong(r['ref'],t) for r,t in zip(R,b)],len(who))
    M=np.random.default_rng(seed).multinomial(len(who),[1/len(who)]*len(who),draws); g=np.percentile(100*(M@(B-A))/(M@n),[2.5,97.5]); f=np.percentile(100*(1-(M@B)/np.maximum(M@A,1)),[2.5,97.5])
    return dict(a=100*A.sum()/n.sum(),b=100*B.sum()/n.sum(),gap=100*(B-A).sum()/n.sum(),lo=g[0],hi=g[1],fewer=100*(1-B.sum()/max(A.sum(),1)),flo=f[0],fhi=f[1],n=len(R),words=int(n.sum()))
