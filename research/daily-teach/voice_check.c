// voice_check: for each 16 kHz mono wav in LIST, how much of the speech sounds like one given voice. Prints numbers only.
// voice_check WEIGHTS LIST embed > emb.txt      one line per clip: index seconds e0..e255
// voice_check WEIGHTS LIST scan CENTROID.f32    one line per clip: index seconds whole voicedSteps lowShare longestLowRun p05 loudLowShare
#include "ore_speaker.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
static int cmpf(const void*a,const void*b){float x=*(float*)a,y=*(float*)b;return x<y?-1:x>y;}
static float*wav(const char*p,int*n){FILE*f=fopen(p,"rb");if(!f)return 0;unsigned char h[12];if(fread(h,1,12,f)!=12){fclose(f);return 0;}
 int fmt=0,ch=0,rate=0,bits=0;for(;;){unsigned char c[8];if(fread(c,1,8,f)!=8)break;unsigned s=c[4]|c[5]<<8|c[6]<<16|(unsigned)c[7]<<24;
  if(!memcmp(c,"fmt ",4)){unsigned char*b=malloc(s);if(fread(b,1,s,f)!=s)break;fmt=b[0]|b[1]<<8;ch=b[2]|b[3]<<8;rate=b[4]|b[5]<<8|b[6]<<16;bits=b[14]|b[15]<<8;free(b);}
  else if(!memcmp(c,"data",4)){char*b=malloc(s+4);size_t g=fread(b,1,s,f);fclose(f);if(ch!=1||rate!=16000){free(b);return 0;}
   int m=g/(bits/8);float*o=malloc(sizeof(float)*(m+1));for(int i=0;i<m;i++)o[i]=bits==16?((short*)b)[i]/32768.f:((float*)b)[i];free(b);*n=m;return o;}
  else fseek(f,s+(s&1),SEEK_CUR);}fclose(f);return 0;}
int main(int c,char**v){const char*err=0;ore_speaker*s=ore_speaker_open(v[1],2,&err);if(!s){fprintf(stderr,"%s\n",err);return 1;}
 FILE*l=fopen(v[2],"r");char p[4096];int i=0;int scan=!strcmp(v[3],"scan");float cen[256];if(scan){FILE*f=fopen(v[4],"rb");if(!f||fread(cen,4,256,f)!=256)return 2;}
 for(;fgets(p,sizeof p,l);i++){p[strcspn(p,"\r\n")]=0;int n=0;float*x=wav(p,&n);if(!x||n<16000){printf("%d %.2f skip\n",i,n/16000.);free(x);continue;}
  if(!scan){float e[256];int m=n>1920000?1920000:n;if(ore_speaker_embed(s,x,m,0,e)!=ORE_OK){printf("%d %.2f skip\n",i,n/16000.);free(x);continue;}
   printf("%d %.2f",i,n/16000.);for(int k=0;k<256;k++)printf(" %.5f",e[k]);puts("");}
  else{int cap=n/1280+64,t=0;float*d=calloc(cap*4,4);float w=0;int m=n>1920000?1920000:n;ore_speaker_scan(s,x,m,cen,0,0,&w,0,0,0);
   if(ore_speaker_build_fddt(s,x,n,cen,d,cap,&t)!=ORE_OK){printf("%d %.2f skip\n",i,n/16000.);free(x);free(d);continue;}
   int vo=0,lo=0,run=0,best=0,ll=0,lv=0;float*q=malloc(4*(t+1));for(int k=0;k<t;k++){float*r=d+4*k;if(r[3]<.5f){continue;}q[vo++]=r[1];int low=r[1]<.30f;lo+=low;run=low?run+1:0;if(run>best)best=run;if(r[2]>-.3f){lv++;ll+=low;}}
   qsort(q,vo,4,cmpf);printf("%d %.2f %.3f %d %.3f %.2f %.3f %.3f\n",i,n/16000.,w,vo,vo?lo/(float)vo:0,best*.08,vo?q[vo/20]:0,lv?ll/(float)lv:0);free(q);free(d);}
  free(x);fflush(stdout);}
 return 0;}
