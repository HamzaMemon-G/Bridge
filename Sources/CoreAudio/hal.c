#include "mixer.h"
#include <stdlib.h>
#include <math.h>
#include <time.h>
#include <CoreAudio/CoreAudio.h>
#include <unistd.h>
#include <string.h>
#include <stdatomic.h>
extern void process(size_t,const float*,const float*,size_t,float*,float*,size_t,size_t);
static AudioDeviceID ids[128],active[16];
static char names[128][256],uids[128][1024];
static AudioDeviceIOProcID handles[16];
static unsigned char privateTap[128];
static int count;static double rates[16];
// Only the Main device callback writes these while the engine runs.
static _Atomic uint64_t metrics[12];
static uint64_t lastStart;
uint64_t renderMetric(int k){
 return k>=0 && k<12 ? atomic_load_explicit(&metrics[k],memory_order_relaxed):0;
}
static double nextSample;
static int tracking;
static void timeline(const AudioTimeStamp *input,unsigned frames){
 if(!frames||!input||!(input->mFlags&kAudioTimeStampSampleTimeValid)||!isfinite(input->mSampleTime)){
  tracking=0;return;
 }
 if(tracking){
  double delta=input->mSampleTime-nextSample;
  if(delta>=0.5 && delta<1e9)
    atomic_fetch_add_explicit(&metrics[6],(uint64_t)(delta+0.5),memory_order_relaxed);
  else if(delta<=-0.5 || delta>=1e9)
    atomic_fetch_add_explicit(&metrics[7],1,memory_order_relaxed);
 }
 tracking=1;
 nextSample=input->mSampleTime+frames;
 atomic_fetch_add_explicit(&metrics[8],1,memory_order_relaxed);
}
static void arrival(uint64_t now){
 uint64_t budget=renderMetric(2);
 if(lastStart && budget && now>lastStart+budget+budget/2){
  uint64_t gap=now-lastStart;
  // Partition long intervals by the preceding callback's wall time.
  uint64_t previous=renderMetric(0);
  if(previous>budget)atomic_fetch_add_explicit(&metrics[9],1,memory_order_relaxed);
  if(gap>previous && gap-previous>renderMetric(10))
    atomic_store_explicit(&metrics[10],gap-previous,memory_order_relaxed);
  atomic_fetch_add_explicit(&metrics[4],1,memory_order_relaxed);
  if(gap>renderMetric(5))atomic_store_explicit(&metrics[5],gap,memory_order_relaxed);
 }
 lastStart=now;
}
static void measure(uint64_t elapsed,unsigned frames){
 if(!frames || rates[3]<=0)return;
 uint64_t budget=(uint64_t)(frames*1e9/rates[3]);
 atomic_store_explicit(&metrics[11],renderMetric(11)+1,memory_order_relaxed);
 atomic_store_explicit(&metrics[0],elapsed,memory_order_relaxed);
 if(elapsed>renderMetric(1))atomic_store_explicit(&metrics[1],elapsed,memory_order_relaxed);
 atomic_store_explicit(&metrics[2],budget,memory_order_relaxed);
 if(elapsed>budget)atomic_fetch_add_explicit(&metrics[3],1,memory_order_relaxed);
}
static int get(UInt32 id,UInt32 sel,UInt32 scope,void*p,UInt32 n){
 AudioObjectPropertyAddress a={sel,scope,0};
 return !AudioObjectGetPropertyData(id,&a,0,NULL,&n,p);
}
int scanDevices(void){
 AudioObjectPropertyAddress a={kAudioHardwarePropertyDevices,'glob',0};
 UInt32 n=sizeof ids;
 count=0;memset(privateTap,0,sizeof privateTap);
 if(AudioObjectGetPropertyData(1,&a,0,NULL,&n,ids))return 0;
 count=n/4;
 for(int i=0;i<count;i++){
 CFStringRef s=NULL;uids[i][0]=0;
 if(get(ids[i],kAudioDevicePropertyDeviceUID,'glob',&s,sizeof s)&&s){
 if(!CFStringGetCString(s,uids[i],sizeof uids[i],kCFStringEncodingUTF8))uids[i][0]=0;
 CFRelease(s);}
 s=NULL;names[i][0]=0;
 if(get(ids[i],kAudioObjectPropertyName,'glob',&s,sizeof s)&&s){
 CFStringGetCString(s,names[i],256,kCFStringEncodingUTF8);CFRelease(s);}
 }return count;
}
// Private tap aggregates need not appear in the public HAL device list.
int bindTap(uint32_t device){
 if(!device)return -1;
 for(int i=0;i<count;i++)if(ids[i]==device){privateTap[i]=1;return i;}
 if(count>=128)return -1;
 privateTap[count]=1;ids[count]=device;
 names[count][0]=uids[count][0]=0;
 return count++;
}
static int bridgeLoopback(const char *uid){
 const char *known[]={"Bridge2Main2ch_UID","Bridge2Aux2ch_UID","Bridge2Extra2ch_UID",
 "Bridge2Mix2ch_UID","Bridge2Voice2ch_UID","Bridge2Stream2ch_UID"};
 for(unsigned i=0;i<6;i++)if(!strcmp(uid,known[i]))return 1;
 return 0;
}
static int validRate(AudioDeviceID d,double hz){
 if(hz>=44100 && hz<=96000)return 1;
 UInt32 transport=0;
 return hz>=8000&&hz<44100&&get(d,kAudioDevicePropertyTransportType,'glob',&transport,4)
   &&(transport==kAudioDeviceTransportTypeBluetooth||transport==kAudioDeviceTransportTypeBluetoothLE);
}
const char*deviceName(int i){return i>=0&&i<count?names[i]:"Off";}
const char*deviceUID(int i){return i>=0&&i<count?uids[i]:"";}
int supports(int i,int input){
 if(i<0||i>=count)return 0;
 UInt32 scope=input?kAudioDevicePropertyScopeInput:kAudioDevicePropertyScopeOutput;
 AudioStreamBasicDescription f={0};
 return get(ids[i],kAudioDevicePropertyStreamFormat,scope,&f,sizeof f)&&f.mChannelsPerFrame>0&&f.mFormatID==kAudioFormatLinearPCM&&(f.mFormatFlags&kAudioFormatFlagIsFloat)&&f.mBitsPerChannel==32;
}
static int leftChannel[16],rightChannel[16],leaders[16],order[16],used;
static int source(int i){return i<5||(i>=10&&i<=12);}
int channelCount(int index,int input){
 if(index<0||index>=count)return 0;
 AudioObjectPropertyAddress a={kAudioDevicePropertyStreamConfiguration,input?kAudioDevicePropertyScopeInput:kAudioDevicePropertyScopeOutput,0};
 UInt32 size=0;
 if(AudioObjectGetPropertyDataSize(ids[index],&a,0,NULL,&size)||!size)return 0;
 // Common mono/stereo devices fit on the control thread's stack.
 union { AudioBufferList list; unsigned char storage[sizeof(AudioBufferList)+sizeof(AudioBuffer)]; } local;
 int heap=size>sizeof local;
 AudioBufferList *list=heap?malloc(size):&local.list;if(!list)return 0;
 int channels=0;
 if(!AudioObjectGetPropertyData(ids[index],&a,0,NULL,&size,list))
 for(UInt32 j=0;j<list->mNumberBuffers;j++)channels+=list->mBuffers[j].mNumberChannels;
 if(heap)free(list);
 return channels;
}
uint64_t portFormat(int index,int input){
 int channels=channelCount(index,input);
 if(!supports(index,input)||channels<1)return 0;
 UInt32 alive=0;double hz=0;
 AudioDeviceID d=ids[index];
 return get(d,kAudioDevicePropertyDeviceIsAlive,'glob',&alive,4)&&alive&&
 get(d,kAudioDevicePropertyNominalSampleRate,'glob',&hz,8)&&validRate(d,hz)
 ? ((uint64_t)channels<<32)|(uint32_t)hz : 0;
}
static UInt32 streamChannels[16];
typedef struct{float *data;unsigned stride,frames;} Plane;
static Plane plane(const AudioBufferList*b,unsigned ch){
 for(unsigned j=0;b&&j<b->mNumberBuffers;j++){
 AudioBuffer a=b->mBuffers[j];
 if(ch<a.mNumberChannels){
 if(!a.mData)return (Plane){0};
 return (Plane){(float*)a.mData+ch,a.mNumberChannels,a.mDataByteSize/4/a.mNumberChannels};
 }
 ch-=a.mNumberChannels;
 }
 return (Plane){0};
}
static void transfer(int i,const AudioBufferList*b){
 Plane l=plane(b,leftChannel[i]);
 Plane r=rightChannel[i]<0 ? (Plane){0}:plane(b,rightChannel[i]);
 if(rightChannel[i]>=0 && !r.data)return;
 if(!l.data)return;
 int input=source(i);unsigned n=l.frames;
 if(r.data&&r.frames<n)n=r.frames;
 if((!r.data&&l.stride==1)||(r.data&&l.stride==1&&r.stride==1)||(r.data&&l.stride>1&&r.stride==l.stride&&r.data==l.data+1)){
 float*right=l.stride==1?r.data:NULL;
 if(input)process(i,l.data,right,l.stride,NULL,NULL,0,n);
 else process(i,NULL,NULL,0,l.data,right,l.stride,n);
 return;
 }
 float tmp[1024];
 for(unsigned off=0;off<n;off+=512){
 unsigned len=n-off>512?512:n-off;
 if(input){
 for(unsigned j=0;j<len;j++){
 tmp[2*j]=l.data[(off+j)*l.stride];
 tmp[2*j+1]=r.data?r.data[(off+j)*r.stride]:tmp[2*j];
 }
 process(i,tmp,NULL,2,NULL,NULL,0,len);
 }else{
 process(i,NULL,NULL,0,tmp,NULL,2,len);
 for(unsigned j=0;j<len;j++){
 l.data[(off+j)*l.stride]=r.data?tmp[2*j]:(tmp[2*j]+tmp[2*j+1])*0.5f;
 if(r.data)r.data[(off+j)*r.stride]=tmp[2*j+1];
 }
 }
 }
}
static unsigned linked;
static const int groupSlots[4]={5,6,7,13};
void hardware_group(unsigned n){
 linked=(n>=2&&n<=4)?n:0;
 sync_pairs(linked);
}
static int grouped(int i){
 for(unsigned j=0;j<linked;j++)if(i==groupSlots[j])return 1;
 return 0;
}
// Compile an input -> Main -> output plan once. Keep the original leader
// and device start order, even when a duplex output was registered first.
static int plan[16][16],counts[16],split[16];
static void planTransfers(void){
 memset(counts,0,sizeof counts);
 for(int phase=0;phase<3;phase++){
  for(int j=0;j<used;j++){
   int i=order[j],leader=leaders[i];
   if((i==3?1:source(i)?0:2)==phase)plan[leader][counts[leader]++]=i;
  }
  if(phase==1)memcpy(split,counts,sizeof split);
 }
}
// Only the control queue publishes a converter. The output callback
// acknowledges after the new buffer layout arrives and the old reader is idle.
static _Atomic unsigned pendingWidth;
static uint64_t switchStart;
int headsetSwitching(void){
 return atomic_load_explicit(&pendingWidth,memory_order_acquire)!=0 &&
     clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-switchStart<750000000;
}
static int applyHeadsetFormat(const AudioBufferList *out){
 unsigned width=atomic_load_explicit(&pendingWidth,memory_order_acquire);
 if(!width)return 1;
 // Transitional callbacks may expose empty planes or a partial stereo pair.
 // Keep the prepared reader untouched until one complete Float32 block arrives.
 if(!out||!out->mNumberBuffers||out->mNumberBuffers>width)return 0;
 unsigned channels=width==out->mNumberBuffers?1:width;
 unsigned bytes=out->mBuffers[0].mDataByteSize;
 if(!bytes||bytes%(channels*sizeof(float)))return 0;
 for(unsigned i=0;i<out->mNumberBuffers;i++){
  const AudioBuffer *a=&out->mBuffers[i];
  if(!a->mData||a->mNumberChannels!=channels||a->mDataByteSize!=bytes)return 0;
 }
 activate_headset();
 rightChannel[5]=width==2?1:-1;
 atomic_store_explicit(&pendingWidth,0,memory_order_release);
 return 1;
}
static OSStatus io(AudioDeviceID d,const AudioTimeStamp*t,const AudioBufferList*in,const AudioTimeStamp*u,AudioBufferList*out,const AudioTimeStamp*v,void*ctx){
 int leader=(int)(intptr_t)ctx;
 if(leader==5&&!applyHeadsetFormat(out))return noErr;
 uint64_t start=leader==leaders[3]&&active[3]==d?clock_gettime_nsec_np(CLOCK_UPTIME_RAW):0;
 for(int j=0;j<split[leader];j++)transfer(plan[leader][j],in);
 int skip=0;
 if(linked && leader==leaders[5]){
  unsigned frames=plane(out,leftChannel[5]).frames;
  for(unsigned j=0;j<linked;j++){
   int k=groupSlots[j];
   Plane a=plane(out,leftChannel[k]),b=plane(out,rightChannel[k]);
   if(!a.data||!b.data||a.frames!=frames||b.frames!=frames)skip=1;
  }
  if(!skip)sync_snapshot();
 }

 for(int j=split[leader];j<counts[leader];j++){
 int i=plan[leader][j];if(!skip||!grouped(i))transfer(i,out);
 }
 if(start){
  unsigned frames=plane(in,0).frames;
  arrival(start);timeline(u,frames);
  measure(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-start,frames);
 }
 return 0;
}
static int overlaps(int i,int k){
 return leftChannel[i]==leftChannel[k] || leftChannel[i]==rightChannel[k] ||
 (rightChannel[i]>=0 && (rightChannel[i]==leftChannel[k]||rightChannel[i]==rightChannel[k]));
}
int openDevice(int i,int index,int hz,int size,int left,int right){
 if(i<0||i>=16)return 1;
 int n=channelCount(index,source(i));
 if(left<0||left>=n||right < -1||right>=n||right==left)return 1;
 leftChannel[i]=left;rightChannel[i]=right;
 if(!supports(index,(i<5||(i>=10&&i<=12))))return 1;
 AudioDeviceID d=active[i]=ids[index];
 AudioObjectPropertyAddress a={kAudioDevicePropertyNominalSampleRate,'glob',0};
 double actual=0,want=hz;
 get(d,a.mSelector,'glob',&actual,8);
 int virt=bridgeLoopback(uids[index]);
 streamChannels[i]=n;
 if((virt||(privateTap[index]&&i==3)) && actual!=want){
 if(AudioObjectSetPropertyData(d,&a,0,NULL,8,&want))return 2;
 for(int k=0;k<40&&actual!=want;k++){usleep(10000);get(d,a.mSelector,'glob',&actual,8);}
 if(actual!=want)return 2;
 }
 if(virt||privateTap[index]){
 a.mSelector=kAudioDevicePropertyBufferFrameSize;
 if(AudioObjectSetPropertyData(d,&a,0,NULL,4,&size)&&virt)return 3;
 }
 rates[i]=actual;
 if(!virt){
 if(!validRate(d,actual))return 2;
 // Main is the render clock and cannot be resampled by the input queues.
 if(i==3 && actual!=want)return 2;
 UInt32 cycle=0;get(d,kAudioDevicePropertyBufferFrameSize,'glob',&cycle,4);
 int input=i<5||(i>=10&&i<=12);
 device_clock(i,input?actual:want,input?want:actual,input?cycle:(unsigned)size);
 }
 leaders[i]=i;
 for(int j=0;j<used;j++){
 int k=order[j];
 if(active[k]!=d)continue;
 if(source(k)==source(i)&&overlaps(k,i))return 1;
 leaders[i]=leaders[k];
 }
 order[used++]=i;
 return 0;
}
int startDevices(void){
 planTransfers();
 lastStart=0;tracking=0;
 for(int k=0;k<12;k++)atomic_store_explicit(&metrics[k],0,memory_order_relaxed);
 for(int j=0;j<used;j++){
 int i=order[j];if(leaders[i]!=i)continue;
 if(AudioDeviceCreateIOProcID(active[i],io,(void*)(intptr_t)i,&handles[i])||AudioDeviceStart(active[i],handles[i]))return 0;
 }
 return 1;
}
void closeDevices(void){
 for(int i=0;i<16;i++)if(handles[i]){
 AudioDeviceStop(active[i],handles[i]);AudioDeviceDestroyIOProcID(active[i],handles[i]);handles[i]=NULL;}
 atomic_store_explicit(&pendingWidth,0,memory_order_release);
 memset(active,0,sizeof active);hardware_group(0);used=0;
}
int healthy(void){
 if(atomic_load_explicit(&pendingWidth,memory_order_acquire))return 0;
 for(int i=0;i<16;i++)if(active[i] && handles[leaders[i]]){
 int index=0;while(index<count && ids[index]!=active[i])index++;
 if(index==count||!supports(index,source(i))||channelCount(index,source(i))!=streamChannels[i])return 0;
 double hz=0;UInt32 alive=0;
 if(!get(active[i],kAudioDevicePropertyDeviceIsAlive,'glob',&alive,4)||!alive||!get(active[i],kAudioDevicePropertyNominalSampleRate,'glob',&hz,8)||hz!=rates[i])return 0;}
 return 1;
}

// Only a dedicated A1 callback may change in place. A shared/duplex clock
// or grouped patch requires a coordinated restart of the original graph.
uint32_t headsetOutput(void){
 AudioDeviceID d=active[5];
 if(!d||!handles[5]||linked||leaders[5]!=5||counts[5]!=1)return 0;
 UInt32 t=0;
 if(!get(d,kAudioDevicePropertyTransportType,'glob',&t,4))return 0;
 return t==kAudioDeviceTransportTypeBluetooth||t==kAudioDeviceTransportTypeBluetoothLE?d:0;
}
// Worker thread: only the captured device ID is safe here. Read both
// fields from one HAL snapshot, without referencing mutable mixer state.
uint64_t headsetFormat(uint32_t d){
 AudioStreamBasicDescription f={0};
 if(!d||!get(d,kAudioDevicePropertyStreamFormat,kAudioDevicePropertyScopeOutput,&f,sizeof f)
    ||f.mFormatID!=kAudioFormatLinearPCM||!(f.mFormatFlags&kAudioFormatFlagIsFloat)
    ||f.mBitsPerChannel!=32||!(f.mSampleRate>=8000&&f.mSampleRate<=96000)
    ||f.mSampleRate!=(uint32_t)f.mSampleRate)return 0;
 return ((uint64_t)f.mChannelsPerFrame<<32)|(uint32_t)f.mSampleRate;
}
// Main queue only. The listener is installed for a dedicated Bluetooth A1.
int refreshHeadset(uint32_t d,uint64_t format,int hz,int frames){
 if(!d||d!=active[5]||!handles[5]||linked||leaders[5]!=5||counts[5]!=1)return -1;
 if(atomic_load_explicit(&pendingWidth,memory_order_acquire))
  return headsetSwitching()?0:-1;
 unsigned channels=format>>32,rate=(uint32_t)format;
 if(!channels||channels>2||rate<8000||rate>96000)return -1;
 if(channels==streamChannels[5] && rate==rates[5])return 0;
 prepare_headset(hz,rate,frames);
 streamChannels[5]=channels;rates[5]=rate;
 switchStart=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
 atomic_store_explicit(&pendingWidth,channels,memory_order_release);
 return 1;
}
