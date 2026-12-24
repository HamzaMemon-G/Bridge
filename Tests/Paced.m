// Simulate a scheduled 48 kHz producer. No HAL device or sockets are opened.
#import <Foundation/Foundation.h>
#include <mach/mach_time.h>
#include <mach/mach.h>
#include <mach/thread_policy.h>
#include <pthread.h>
#include "mixer.h"
#include <math.h>
#include <stdio.h>
#include <assert.h>
#include <string.h>

// Replay a measured producer timeline against an ideal virtual B1 consumer.
// The first reserve blocks are deliberately silent. Count later silent
// blocks too, including re-priming time following an underrun.
static unsigned estimate;
static int replay(const double *done, int frames, int reserve){
 finish();
 layout(2);
 output_reserve(frames*reserve);
 adaptive_reserve(reserve ? frames : 0);
 float in[1024],out[1024];
 for(int k=0;k<frames*2;k++)in[k]=0.02f;
 int p=0,silent=0;
 for(int tick=1;tick<=1125;tick++){
  while(p<1125 && done[p]<=tick){
   process(3,in,NULL,2,NULL,NULL,0,frames);
   p++;
  }
  process(8,NULL,NULL,0,out,NULL,2,frames);
  if(tick>reserve){
   int sound=0;
   for(int k=0;k<frames*2;k++)sound|=out[k]!=0;
   silent+=!sound;
  }
 }
 if(!reserve)assert(reserve_added(8)==0);
 estimate=(reserve_needed(8)+frames-1)/frames;
 printf("Replay %d startup blocks, %u underruns, %d silent blocks after startup, %u extra frames at end\n",reserve,traffic(3),silent,reserve_added(8));
 finish();
 return silent;
}
int main(int argc,char **argv) {
 const int frames=argc>1?atoi(argv[1]):256;
 if(frames!=256&&frames!=512)return 2;
 const int flat=argc==3 && strcmp(argv[2],"flat")==0;
 if(argc>2 && !flat)return 2;
 printf("Potato %s, %d frames at 48 kHz\n",flat?"flat":"EQ",frames);
 @autoreleasepool {
  const int source[]={0,1,2,10,11,4,12,3};
  const int sink[]={5,6,7,13,14,8,9,15};
  mach_timebase_info_data_t timebase;
  mach_timebase_info(&timebase);
  const double ns=(double)timebase.numer/timebase.denom;
  const double period=frames*1e9/48000.;
  float in[1024],out[1024];
  for(int j=0;j<frames*2;j++)in[j]=sinf(j*.1f)*.025f;
  layout(2);
  for(int i=0;i<16;i++){
    control(i,1,0,8,255,1,1,1,0,0);
    for(int k=0;k<6;k++)band(i,k,80<<k,flat?0:(k%2?-2:2),1);
  }
  // A deterministic two-period producer slip, then a catch-up burst.
  double slip[1125];
  for(int j=0;j<1125;j++)slip[j]=j+0.05;
  slip[100]=102.2;slip[101]=102.3;slip[102]=102.4;
  puts("Injected delay control");
  assert(replay(slip,frames,0)==2);
  int single=replay(slip,frames,1),dual=replay(slip,frames,2);
  assert(single>0 && dual==0);
  for(int j=100;j<106;j++)slip[j]=105.2+(j-100)*0.1;
  int delayed=replay(slip,frames,1);
  unsigned learned=estimate;
  assert(delayed>0 && learned==5);
  assert(replay(slip,frames,learned)==0);
  puts("PASS - five-block stall and measured reserve replay");
  for(int j=100;j<109;j++)slip[j]=108.1+(j-100)*0.08;
  int worst=replay(slip,frames,1);
  unsigned maximum=estimate;
  assert(worst>0 && maximum==8);
  assert(replay(slip,frames,maximum)==0);
  puts("PASS - eight-block stall and measured reserve replay");
  for(int trial=0;trial<3;trial++){
    // Only the offline simulator owns this thread. HAL sets the app's IO policy.
    thread_t thread=pthread_mach_thread_np(pthread_self());
    id token=nil;
    if(trial)token=[[NSProcessInfo processInfo] beginActivityWithOptions:NSActivityLatencyCritical|NSActivityUserInitiatedAllowingIdleSystemSleep reason:@"Bridge timing test"];
    if(trial==2){
      thread_time_constraint_policy_data_t policy={
       .period=(uint32_t)(period/ns),.computation=(uint32_t)(500000/ns),
       .constraint=(uint32_t)(period/ns),.preemptible=TRUE};
      kern_return_t result=thread_policy_set(thread,THREAD_TIME_CONSTRAINT_POLICY,
         (thread_policy_t)&policy,THREAD_TIME_CONSTRAINT_POLICY_COUNT);
      if(result!=KERN_SUCCESS){
        [[NSProcessInfo processInfo] endActivity:token];
        printf("Time constraint unavailable (%d)\n",result);break;
      }
    }
    double done[1125]={0};
    double maxWake=0,maxWork=0;
    int wakeMiss=0, cpuMiss=0,elapsedMiss=0,combined=0;
    int late=0,overruns=0,uncovered=0;
    uint64_t t0=mach_absolute_time();
    for(int j=0;j<1125;j++){
      uint64_t scheduled=t0+(uint64_t)(j*period/ns);
      mach_wait_until(scheduled);
      uint64_t begin=mach_absolute_time();
      uint64_t cpu0=clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
      for(int i=0;i<8;i++)process(source[i],in,NULL,2,NULL,NULL,0,frames);
      for(int i=0;i<8;i++)process(sink[i],NULL,NULL,0,out,NULL,2,frames);
      uint64_t end=mach_absolute_time();
      uint64_t cpu=clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)-cpu0;
      assert(isfinite(out[2*frames-1]));
      double wake=(begin-scheduled)*ns,work=(end-begin)*ns;
      if(wake+work>period){
        if(wake>=period)wakeMiss++;
        else if(work>period){if(cpu>period)cpuMiss++;else elapsedMiss++;}
        else combined++;
      }
      done[j]=(end-t0)*ns/period;
      maxWake=fmax(wake,maxWake);maxWork=fmax(work,maxWork);
      uncovered+=wake+work>2*period;late+=wake+work>period;overruns+=work>period;
    }
    if(trial==2){
      thread_standard_policy_data_t standard={0};
      kern_return_t result=thread_policy_set(thread,THREAD_STANDARD_POLICY,(thread_policy_t)&standard,THREAD_STANDARD_POLICY_COUNT);
      assert(result==KERN_SUCCESS);
    }
    if(token)[[NSProcessInfo processInfo] endActivity:token];
    printf("Hint %s, 1125 blocks, worst wake %.1f us, worst work %.1f us, work overruns %d, late completions %d, beyond one extra block %d\n",trial==2?"on + time constraint":trial?"on":"off",maxWake/1e3,maxWork/1e3,overruns,late,uncovered);
    assert(late==wakeMiss+cpuMiss+elapsedMiss+combined);
    printf("Already late at entry %d, render CPU above period %d, wall-only overrun %d, combined %d\n",wakeMiss,cpuMiss,elapsedMiss,combined);
    replay(done,frames,0);
    replay(done,frames,1);
    if(estimate>2 && estimate<=8) replay(done,frames,estimate);
    replay(done,frames,2);
  }
 }
}
