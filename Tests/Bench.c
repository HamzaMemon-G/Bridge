#include "mixer.h"
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <assert.h>
#include <time.h>
#include <pthread/qos.h>
#include <pthread.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
static double times[11250];
// A single-threaded test process. Read Mach counters outside the timed loop.
static int events(task_events_info_data_t *info){
 mach_msg_type_number_t n=TASK_EVENTS_INFO_COUNT;
 return task_info(mach_task_self(),TASK_EVENTS_INFO,(task_info_t)info,&n)==KERN_SUCCESS;
}
static int compare(const void*a,const void*b){double x=*(const double*)a,y=*(const double*)b;return (x>y)-(x<y);}
int main(){
 // This standalone process owns its test thread. Never change HAL policy.
 if(pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED,0))
   fprintf(stderr,"Benchmark QoS request unavailable, using inherited priority\n");
 // Bounded batches at the same cadence as a 256-frame render. Sleep
 // between batches, retaining every sample and accounting for wake jitter.
 const int continuous=getenv("BRIDGE_BENCH_CONTINUOUS")!=NULL;
 mach_timebase_info_data_t tb;
 mach_timebase_info(&tb);
 const double ns=(double)tb.numer/tb.denom;
 const uint64_t period=(uint64_t)(256e9/48000./ns);
 const uint64_t batch=(uint64_t)(750000./ns);
 thread_t thread=pthread_mach_thread_np(pthread_self());
 uint64_t began=mach_absolute_time(),worstWake=0;
 unsigned late=0,batches=0,fallbacks=0,totalMiss=0,totalCPU=0,blocks=0;
 fprintf(stderr,"Offline scheduling: %s\n",continuous?"continuous, timeshared":"paced, 256 frames at 48 kHz");
 // Touch only test storage before the run. Preserve the engine's cold start.
 if(continuous)for(size_t j=0;j<11250;j+=512)((volatile double*)times)[j]=0;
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
 int constrained=0;
 if(!continuous){
  thread_time_constraint_policy_data_t policy={
   .period=(uint32_t)period,.computation=(uint32_t)(1000000./ns),
   .constraint=(uint32_t)period,.preemptible=TRUE};
  constrained=thread_policy_set(thread,THREAD_TIME_CONSTRAINT_POLICY,
    (thread_policy_t)&policy,THREAD_TIME_CONSTRAINT_POLICY_COUNT)==KERN_SUCCESS;
  if(!constrained)fallbacks++;
 }
 task_events_info_data_t first,last;
 int tracing=continuous && events(&first);
 uint64_t burst=mach_absolute_time(),scheduled=burst;
 for(int n=0;n<11250;n++){
  if(!continuous && (!n || mach_absolute_time()-burst>=batch)){
   if(n){
    if(mach_absolute_time()-scheduled>period)late++;
    scheduled=burst+period; // Never chase an overdue batch with a catch-up burst.
    mach_wait_until(scheduled);
    burst=mach_absolute_time();
    uint64_t jitter=burst>scheduled?burst-scheduled:0;
    if(jitter>worstWake)worstWake=jitter;
   }
   batches++;
  }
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
 if(!continuous && mach_absolute_time()-scheduled>period)late++;
 if(constrained){
  thread_standard_policy_data_t normal={0};
  if(thread_policy_set(thread,THREAD_STANDARD_POLICY,(thread_policy_t)&normal,
                       THREAD_STANDARD_POLICY_COUNT)!=KERN_SUCCESS)return 2;
 }
 if(tracing && events(&last)){
  fprintf(stderr,"Trace layout=%d workload=%d switches=%d faults=%d pageins=%d misses=%d\n",
    m,load,last.csw-first.csw,last.faults-first.faults,last.pageins-first.pageins,misses);
 }
 totalMiss+=misses;totalCPU+=cpuMisses;blocks+=11250;
 qsort(times,11250,sizeof(double),compare);
 printf("%s %s: median %.2f us, p99 %.2f us, max %.2f us, CPU there %.2f us, peak CPU %.2f us, over budget %d (CPU %d, wall only %d)\n",m==0?"Core":m==1?"Plus":"Pro",load==0?"flat":load==1?"EQ":load==2?"clock":load==3?"shared FX + multiband":load==4?"mapped sends + ducking":"true peak",times[5625],times[11137],times[11249],atWorst,peakCPU,misses,cpuMisses,misses-cpuMisses);
 finish();
 }
 if(continuous){
  fprintf(stderr,"Continuous: %u blocks in %.3f s, CPU misses %u, wall-only misses %u\n",
          blocks,(mach_absolute_time()-began)*ns/1e9,totalCPU,totalMiss-totalCPU);
 }else{
  fprintf(stderr,"Elapsed %.3f s, batches %u, worst wake %.2f us, late batches %u, policy fallbacks %u\n",
          (mach_absolute_time()-began)*ns/1e9,batches,worstWake*ns/1000.,late,fallbacks);
 }
}
