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
 count=0;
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
 AudioBufferList *list=malloc(size);if(!list)return 0;
 int channels=0;
 if(!AudioObjectGetPropertyData(ids[index],&a,0,NULL,&size,list))
 for(UInt32 j=0;j<list->mNumberBuffers;j++)channels+=list->mBuffers[j].mNumberChannels;
 free(list);return channels;
}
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
static OSStatus io(AudioDeviceID d,const AudioTimeStamp*t,const AudioBufferList*in,const AudioTimeStamp*u,AudioBufferList*out,const AudioTimeStamp*v,void*ctx){
 int leader=(int)(intptr_t)ctx;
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
 int virt=!strncmp(names[index],"Bridge2",7);
 if(virt && actual!=want){
 if(strncmp(names[index],"Bridge",6)||AudioObjectSetPropertyData(d,&a,0,NULL,8,&want))return 2;
 for(int k=0;k<40&&actual!=want;k++){usleep(10000);get(d,a.mSelector,'glob',&actual,8);}
 if(actual!=want)return 2;
 }
 rates[i]=actual;
 if(!virt){
 if(actual<44100||actual>96000)return 2;
 UInt32 cycle=0;get(d,kAudioDevicePropertyBufferFrameSize,'glob',&cycle,4);
 int input=i<5||(i>=10&&i<=12);
 device_clock(i,input?actual:want,input?want:actual,input?cycle:(unsigned)size);
 }
 if(virt){
 a.mSelector=kAudioDevicePropertyBufferFrameSize;
 if(AudioObjectSetPropertyData(d,&a,0,NULL,4,&size))return 3;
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
 hardware_group(0);used=0;
}
int healthy(void){
 for(int i=0;i<16;i++)if(handles[i]){
 double hz=0;UInt32 alive=0;
 if(!get(active[i],kAudioDevicePropertyDeviceIsAlive,'glob',&alive,4)||!alive||!get(active[i],kAudioDevicePropertyNominalSampleRate,'glob',&hz,8)||hz!=rates[i])return 0;}
 return 1;
}
