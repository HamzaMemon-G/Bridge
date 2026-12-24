#include "mixer.h"
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <assert.h>
#include <time.h>
#include <pthread/qos.h>
static double times[11250];
static int compare(const void*a,const void*b){double x=*(const double*)a,y=*(const double*)b;return (x>y)-(x<y);}
int main(){
 // This offline loop owns its thread. Keep normal time sharing and avoid
 // inheriting background build priority. Never change HAL thread policy.
 if(pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED,0))
   fprintf(stderr,"Benchmark QoS request unavailable, using inherited priority\n");
 float in[512],out[512];
 for(int k=0;k<512;k++)in[k]=sinf(k*.1f)*.025f;
 int src[][8]={{0,1,3},{0,1,2,4,3},{0,1,2,10,11,4,12,3}};
 int dst[][8]={{5,6,8},{5,6,7,8,9},{5,6,7,13,14,8,9,15}};
 int counts[]={3,5,8};
 for(int m=0;m<3;m++)for(int load=0;load<6;load++){
 layout(m);
 wet_config(load==3,250,.35,.6);
 float strengths[5]={.5,.5,.5,.5,.5};
 for(int i=0;i<16;i++){
 protect_bus(i,load==5);
 send_modes(i,load==4 ? 0x0108010801080108ULL:0);
 duck_config(i,load==4 ? 0:-1,-48,12,12,350);
 wet_level(i,.2,.2,0); dynamics(i,load==3,strengths);
 control(i,1,0,8,255,1,1,1,0,0);
 for(int k=0;k<6;k++)band(i,k,80<<k,load==1?(k%2?-2:2):0,1);
 if(load==2&&(i<3||i==10||i==11||i==13||i==14||(i>=5&&i<=7)))device_clock(i,48000,48000,256);
 }
 double peakCPU=0,atWorst=0,worst=0; int misses=0,cpuMisses=0;
 for(int n=0;n<11250;n++){
 uint64_t cpu=clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
 uint64_t start=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
 for(int i=0;i<counts[m];i++)process(src[m][i],in,NULL,2,NULL,NULL,0,256);
 for(int i=0;i<counts[m];i++)process(dst[m][i],NULL,NULL,0,out,NULL,2,256);
 times[n]=(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-start)/1000.;
 double busy=(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)-cpu)/1000.;
 if(busy>peakCPU)peakCPU=busy;
 if(times[n]>worst){worst=times[n];atWorst=busy;}
 if(times[n]>256e6/48000.){
   misses++;
   cpuMisses+=busy>256e6/48000.;
 }
 if(n>10){float peak=0;for(int k=0;k<512;k++){assert(isfinite(out[k]));peak=fmaxf(peak,fabsf(out[k]));}assert(peak>0.0001f);}
 }
 qsort(times,11250,sizeof(double),compare);
 printf("%s %s: median %.2f us, p99 %.2f us, max %.2f us, CPU there %.2f us, peak CPU %.2f us, over budget %d (CPU %d, wall only %d)\n",m==0?"Standard":m==1?"Banana":"Potato",load==0?"flat":load==1?"EQ":load==2?"clock":load==3?"shared FX + multiband":load==4?"mapped sends + ducking":"true peak",times[5625],times[11137],times[11249],atWorst,peakCPU,misses,cpuMisses,misses-cpuMisses);
 finish();
 }
}
