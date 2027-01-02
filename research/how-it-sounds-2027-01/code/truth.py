from learn import *
import csv,re
PLAIN['pe']=('none',)
LIV=set('excited excitement happy happiness joy joyful angry anger mad furious rage shocked shock surprised surprise hilarious celebrating celebratory celebration party wow amazed thrilled ecstatic enthusiastic scared terrified hysterical'.split())
SHA=set('angry anger mad furious rage pissed annoyed irritated'.split())
_L={r['Filename'][:-4]:float(r['L_eqAS']) for r in csv.DictReader(open('/srv/run/voice-tone/data/avid/Metadata_with_labels_SENT_fullband.csv'))}
def own(vals,P,Y,plain):
    o=np.full(len(P),np.nan)
    for p in np.unique(P):
        k=np.flatnonzero((P==p)&np.isin(Y,plain))
        for i in np.flatnonzero(P==p):
            j=k[k!=i]
            if len(j): o[i]=vals[i]-np.median(vals[j])
    return o
def truth(s,mark,P,Y,N):
    """1 true, 0 ordinary or plainly not, -1 counts for nothing"""
    if s in('cven','cvru','libri'): return np.zeros(len(Y),int)
    if s=='avid':
        lev=own(np.array([_L.get(n.rsplit('.',1)[0],np.nan) for n in N]),P,Y,('normal',))
        if mark=='raised': return np.where(np.isin(Y,['loud','veryloud'])&(lev>=6),1,np.where(Y=='normal',0,np.where(Y=='soft',0,-1)))
        if mark=='soft': return np.where((Y=='soft')&(lev<=-6),1,np.where(Y=='soft',-1,0))
        return np.where(Y=='normal',0,-1)
    if s=='emoz':
        v=[ast.literal_eval(x) for x in N]; n=np.array([max(1,sum(x.values())) for x in v]); calm=np.array([x['neutral']+x['sadness'] for x in v])/n; ang=np.array([x['anger'] for x in v])/n
        if mark=='lively': return np.where(np.isin(Y,['anger','happiness','surprise','fear'])&(calm<.5),1,np.where(Y=='neutral',0,-1))
        if mark=='sharp': return np.where((Y=='anger')&(ang>.5),1,np.where(Y!='anger',0,-1))
    if s=='pe':
        w=[[set(re.findall('[a-z]+',(a or '').lower())) for a in ast.literal_eval(x)] for x in N]; S=LIV if mark=='lively' else SHA
        if mark in('lively','sharp'): return np.array([0 if y=='none' else 1 if a&S and b&S else -1 for y,(a,b) in zip(Y,w)])
    return np.where(np.isin(Y,PLAIN.get(s,())),0,-1)
