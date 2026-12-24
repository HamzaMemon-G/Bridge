// Standalone HAL timing probe. Never copy device input or publish test audio.
#import <Foundation/Foundation.h>
#include "hal.c"
#include <signal.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <mach/mach.h>
static volatile sig_atomic_t stop;
static void interrupted(int sig){stop=1;}
#include "ProbeProgress.h"
#include "LiveDevices.h"
static ProbeProgress *progress;
static float tone[512],scratch[512];
static unsigned blocks,slow,gaps,wrong,missing,invalid;
static uint64_t last,peak,interval;
static double expected;
static uint64_t origin;
static int64_t earliest=INT64_MAX,latest=INT64_MIN;
static unsigned late;
static double firstSample;
static int tracked;
// Trace only the first 32 interruptions. No logging or allocation in tick.
typedef struct {unsigned block, sent, received, dequeued, returned;uint64_t peak;} Snapshot;
static Snapshot history[4], incidents[32][4];
static unsigned saved;
static OSStatus tick(AudioDeviceID device,const AudioTimeStamp*now,const AudioBufferList*in,const AudioTimeStamp*input,AudioBufferList*out,const AudioTimeStamp*stamp,void*ctx){
 uint64_t begin=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
 silence_output(out);
 if(plane(out,0).frames!=256){wrong++;return 0;}
 if(stamp && (stamp->mFlags&kAudioTimeStampSampleTimeValid)){
  if(tracked && fabs(stamp->mSampleTime-expected)>.5)missing++;
  if(!tracked){origin=begin;firstSample=stamp->mSampleTime;}
  tracked=1;expected=stamp->mSampleTime+256;
 }else{tracked=0;invalid++;}
 if(last){
  uint64_t diff=begin-last;
  if(diff>interval)interval=diff;
  if(diff>8000000)gaps++;
 }
 last=begin;
 history[blocks%4]=(Snapshot){blocks,traffic(1),traffic(0),atomic_load_explicit(&progress->dequeued,memory_order_relaxed),atomic_load_explicit(&progress->returned,memory_order_relaxed),wake_peak_ticks()};
 unsigned before=traffic(4);
 const int src[]={1,2,10,11,4,12,3},dst[]={5,6,7,13,14,8,9,15};
 for(int j=0;j<7;j++)process(src[j],tone,NULL,2,NULL,NULL,0,256);
 for(int j=0;j<8;j++)if(!separate||(dst[j]!=8&&dst[j]!=9))process(dst[j],NULL,NULL,0,scratch,NULL,2,256);
 if(traffic(4)!=before && saved<32 && blocks>=3){
  for(unsigned j=0;j<4;j++)incidents[saved][j]=history[(blocks+1+j)%4];
  saved++;
 }
 uint64_t elapsed=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-begin;
 if(tracked){
  int64_t phase=(int64_t)(begin-origin)-llround((stamp->mSampleTime-firstSample)*1e9/48000.);
  if(phase<earliest)earliest=phase;
  if(phase>latest)latest=phase;
  if(phase+(int64_t)elapsed>5333333)late++;
 }
 if(elapsed>peak)peak=elapsed;
 if(elapsed>5333333)slow++;
 blocks++;return 0;
}
static int sizeOfBlock(AudioDeviceID d,UInt32 value){
 AudioObjectPropertyAddress a={kAudioDevicePropertyBufferFrameSize,'glob',0};
 if(AudioObjectSetPropertyData(d,&a,0,NULL,4,&value))return 0;
 for(int i=0;i<50;i++){
  UInt32 b=0;
  if(get(d,a.mSelector,'glob',&b,4)&&b==value)return 1;
  usleep(10000);
 }
 return 0;
}
int main(int argc,char**argv){@autoreleasepool{
 if(argc!=3)return 2;
 progress=probe_progress();
 if(!progress)return 6;
 (void)atomic_load_explicit(&progress->returned,memory_order_relaxed);
 int seconds=atoi(argv[1]),port=atoi(argv[2]);
 if(seconds<1||seconds>120||port<1024||port>65535)return 2;
 separate=enabled("BRIDGE_TEST_SEPARATE");
 if(!inspect_endpoints())return 2;
 UInt32 old=endpoints[0].previous;
 signal(SIGINT,interrupted);signal(SIGTERM,interrupted);signal(SIGHUP,interrupted);
 int flat=enabled("BRIDGE_TEST_FLAT");
 printf("Potato %s, 256 frames, 48 kHz, zero reserve\n",flat?"flat":"EQ");
 layout(2);output_reserve(0);adaptive_reserve(0);
 for(int j=0;j<512;j++)tone[j]=.025f*sinf(j*.1f);
 for(int i=0;i<16;i++){
  control(i,1,0,8,255,1,1,1,0,0);
  for(int k=0;k<6;k++)band(i,k,80<<k,flat?0:(k%2?-2:2),1);
 }
 int au=enabled("BRIDGE_TEST_AU"),unitFailure=0;
 if(au){
  // Two real native effects plus latency history on every active path.
  if(unit_open(3,1,48000)||unit_open(8,4,48000)||
     unit_warm(3,256)||unit_warm(8,256)||
     unit_follow(0,0x1c1f,48000,8192)||unit_follow(1,0xe3e0,48000,8192)){
   unit_close();return 7;
  }
  unit_mix(3,0.75f);unit_mix(8,0.8f);set_host(unit_render,0xffff);
 }
 network_deadline(enabled("BRIDGE_TEST_DEADLINE"));
 if(network("127.0.0.1","127.0.0.1",0,port,"Mic","Laptop",48000,1,0,1,1))return 3;
 id token=[[NSProcessInfo processInfo] beginActivityWithOptions:NSActivityLatencyCritical|NSActivityUserInitiatedAllowingIdleSystemSleep reason:@"Bridge HAL test"];
 // Start consumers first, as in the app. Quiesce them before Main so
 // teardown cannot masquerade as a playback underrun.
 OSStatus status=0;
 if(separate)for(int j=1;!status&&j<=2;j++)status=start_test_endpoint(endpoints+j,consume);
 if(!status)status=start_test_endpoint(endpoints,tick);
 uint64_t wall=clock_gettime_nsec_np(CLOCK_UPTIME_RAW),cpu=clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID);
 if(!status)for(int j=0;j<seconds*10&&!stop;j++){
  usleep(100000);
  if(au&&j%10==9&&(unit_refresh(0)<0||unit_refresh(1)<0))unitFailure=1;
 }
 cpu=clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)-cpu;
 wall=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-wall;
 task_vm_info_data_t usage={0};
 mach_msg_type_number_t length=TASK_VM_INFO_COUNT;
 int measured=task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&usage,&length)==KERN_SUCCESS;
 if(separate)for(int j=1;j<=2;j++)stop_test_endpoint(endpoints+j);
 stop_test_endpoint(endpoints);
 int restored=restore_test_endpoint(endpoints);
 int independentFailure=0;
 if(separate)for(int j=1;j<=2;j++){
  TestEndpoint *e=endpoints+j;
  int ok=restore_test_endpoint(e);
  printf("Independent %s restored %u frames %d, callbacks %u, invalid %u, peak %.3f ms, longest interval %.3f ms, gaps >8ms %u, timestamp discontinuities %u, silent after start %u, reserve added %u\n",
   e->uid,e->previous,ok,e->count,e->bad,e->peak/1e6,e->longest/1e6,e->gaps,e->skips,e->silent,reserve_added(e->bus));
  if(!ok||e->bad||!e->played||e->count<seconds*170||reserve_added(e->bus))independentFailure=1;
 }
 // Allow in-flight UDP packets to arrive after the last callback.
 int paced=getenv("BRIDGE_TEST_PEER_BLOCK")&&atoi(getenv("BRIDGE_TEST_PEER_BLOCK"))>0;
 for(int j=0;j<100&&(paced?atomic_load(&progress->dequeued):traffic(0))<blocks*4;j++)usleep(1000);
 [[NSProcessInfo processInfo] endActivity:token];
 if(au){
  printf("Live AU strip and bus errors %d %d, target frames %u %u, refresh failure %d\n",
       unit_error(3),unit_error(8),unit_group_frames(0),unit_group_frames(1),unitFailure);
  unitFailure=unitFailure||unit_error(3)||unit_error(8);
  set_host(NULL,0);unit_close();
 }
 if(wall&&measured)printf("Probe wall %.3f s, CPU %.2f%% of a core, physical footprint %.2f MiB (no GUI, peer separate)\n",
   wall/1e9,100.*cpu/wall,usage.phys_footprint/1048576.);
 printf("HAL status %d, restored %u frames %d, blocks %u, wrong size %u, peak %.3f ms, over budget %u, longest interval %.3f ms, gaps >8ms %u, timestamp discontinuities %u, unavailable %u, RX %u TX %u underruns %u added %u\n",status,old,restored,blocks,wrong,peak/1e6,slow,interval/1e6,gaps,missing,invalid,traffic(0),traffic(1),traffic(3),reserve_added(8));
 if(blocks&&!invalid)printf("Entry phase min %.3f ms max %.3f ms vs first callback, completions >1 period behind first callback cadence %u\n",earliest/1e6,latest/1e6,late);
 printf("VBAN receive starvation %u missing packets %u late %u\n",traffic(4),stream_stat(0,1),stream_stat(0,2));
 printf("RX edge shortfall %u frames, recovery silence %u frames, longest packet interval %.3f ms\n",
    stream_stat(0,4),stream_stat(0,5),stream_stat(0,6)/1000.);
 printf("TX peak queued %u frames\n",stream_stat(8,3));
 mach_timebase_info_data_t tb;mach_timebase_info(&tb);
 printf("VBAN policy status %u\n",delivery_status());
 printf("Worker notification peak %.3f ms\n",wake_peak_ticks()*(double)tb.numer/tb.denom/1e6);
 for(unsigned i=0;i<saved;i++){
  puts("RX starvation trace (at entry, 4 packets per completed block)");
  for(unsigned j=0;j<4;j++){
   Snapshot s=incidents[i][j];
   if(paced){
    printf("block %u TX %u peer received %u, independent Mic sent %u RX %u\n",s.block,s.sent,s.dequeued,s.returned,s.received);
    continue;
   }
   // Independent counters race syscalls. Do not assign a negative queue depth
   // to an endpoint if the downstream counter advanced during sampling.
   if(s.received>s.returned||s.returned>s.dequeued||s.dequeued>s.sent||s.sent>s.block*4){
    printf("block %u concurrent update, sent %u dequeued %u returned %u received %u\n",s.block,s.sent,s.dequeued,s.returned,s.received);
    continue;
   }
   printf("block %u unsent %d peer queue %d in peer %d local RX pending %d worker peak %.3f ms\n",s.block,(int)(s.block*4)-(int)s.sent,(int)s.sent-(int)s.dequeued,(int)s.dequeued-(int)s.returned,(int)s.returned-(int)s.received,s.peak*(double)tb.numer/tb.denom/1e6);
  }
 }
 int fail=unitFailure||independentFailure||status||!restored||wrong||blocks<seconds*170||invalid||!traffic(0)||!traffic(1)||reserve_added(8);
 finish();return fail;
}}
