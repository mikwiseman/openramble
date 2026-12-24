"""One picture: wrong words of 100 with sound from the loudspeakers. python picture.py table.json OUT.png"""
import json,sys; import matplotlib; matplotlib.use('Agg'); import matplotlib.pyplot as plt
rows=json.loads(sys.argv[3]); fig,ax=plt.subplots(figsize=(10,5.4),dpi=160); fig.patch.set_facecolor('#fff'); ax.set_facecolor('#fff')
plt.rcParams['font.family']='DejaVu Sans'
for y,(n,v,c) in enumerate(rows):
    ax.barh(-y,v,height=.42,color=c,zorder=2); ax.text(v+.6,-y,f'{v:.0f}',va='center',ha='left',fontsize=22,color='#191919',fontweight='bold')
    ax.text(-.9,-y,n,va='center',ha='right',fontsize=16,color='#191919')
ax.set_xlim(0,40); ax.set_ylim(-len(rows)+.45,.55); ax.axis('off')
fig.subplots_adjust(left=.36,right=.98,top=.76,bottom=.13)
fig.text(.03,.92,sys.argv[4],fontsize=21,color='#191919',fontweight='bold',va='center'); fig.text(.03,.835,sys.argv[5],fontsize=14,color='#666666',va='center')
fig.text(.03,.05,sys.argv[6],fontsize=11.5,color='#666666',va='center'); fig.savefig(sys.argv[2],facecolor='#fff')
