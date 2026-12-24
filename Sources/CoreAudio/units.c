#include <AudioToolbox/AudioToolbox.h>
#include <stdatomic.h>
#include <math.h>
#include <time.h>
#include <string.h>
#include "mixer.h"
typedef struct {
 AudioUnit au;
 double position;
 float *source, left[512], right[512];
 unsigned frames, costStrikes;
 double hz,latency;
 int external,borrowed;
 float *dryLine,*padLine;
 unsigned dryFrames,padFrames,dryPos,padPos;
 _Atomic float mix;
 atomic_int error;
} Slot;
static Slot slots[16];
#include "UnitTiming.h"

static OSStatus pull(void *ctx, AudioUnitRenderActionFlags *flags,const AudioTimeStamp *ts,UInt32 bus,UInt32 n,AudioBufferList *out){
 Slot *s=ctx;
 if(!out || out->mNumberBuffers!=2 || n!=s->frames) return kAudio_ParamError;
 for(int c=0;c<2;c++){
  AudioBuffer *b=&out->mBuffers[c];
  if(!b->mData || b->mDataByteSize<n*sizeof(float))return kAudio_ParamError;
  for(unsigned j=0;j<n;j++) ((float*)b->mData)[j]=s->source[j*2+c];
 }
 return noErr;
}
void unit_close(void){
 clearTiming();
 for(int i=0;i<16;i++){
  Slot *s=slots+i;
  if(s->au){AudioUnitUninitialize(s->au);if(!s->borrowed)AudioComponentInstanceDispose(s->au);}
  free(s->dryLine);free(s->padLine);
  s->dryLine=s->padLine=NULL;
  s->dryFrames=s->padFrames=s->dryPos=s->padPos=s->borrowed=0;
  s->au=NULL;s->position=0;s->error=0;s->latency=0;s->costStrikes=0;
 }
}
int unit_open(uintptr_t i,int kind,double hz){
 const UInt32 types[]={0,kAudioUnitSubType_LowPassFilter,kAudioUnitSubType_HighPassFilter,kAudioUnitSubType_Delay,kAudioUnitSubType_DynamicsProcessor};
 if(i>=16||kind<1||kind>4||slots[i].au)return -50;
 return unit_external(i,kAudioUnitManufacturer_Apple,types[kind],hz);
}
static int configure(Slot *s,double hz);
int unit_external(uintptr_t i,uint32_t maker,uint32_t subtype,double hz){
 if(i>=16||!maker||!subtype||slots[i].au||!isfinite(hz)||hz<8000)return -50;
 Slot *s=slots+i;
 s->hz=hz;
 s->external=maker!=kAudioUnitManufacturer_Apple;
 AudioComponentDescription desc={kAudioUnitType_Effect,subtype,maker};
 AudioComponent comp=NULL;
 while((comp=AudioComponentFindNext(comp,&desc))){
   AudioComponentDescription actual={0};
   if(!AudioComponentGetDescription(comp,&actual)&&!(actual.componentFlags&kAudioComponentFlag_IsV3AudioUnit))break;
 }
 if(!comp)return -50;
 OSStatus e=AudioComponentInstanceNew(comp,&s->au);
 if(e)return e;
 return configure(s,hz);
}
void *unit_handle(uintptr_t i){return i<16?slots[i].au:NULL;}
int unit_attach(uintptr_t i,void *au,double hz){
 if(i>=16||!au||slots[i].au||!isfinite(hz)||hz<8000)return -50;
 Slot *s=slots+i;
 s->borrowed=1;s->external=1;s->hz=hz;s->au=au;
 AudioUnitUninitialize(s->au);
 return configure(s,hz);
}
static int configure(Slot *s,double hz){
 OSStatus e;
 AudioStreamBasicDescription fmt={hz,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked|kAudioFormatFlagIsNonInterleaved,4,1,4,2,32,0};
 UInt32 max=512;
 AURenderCallbackStruct cb={pull,s};
 if((e=AudioUnitSetProperty(s->au,kAudioUnitProperty_MaximumFramesPerSlice,kAudioUnitScope_Global,0,&max,sizeof(max))))return e;
 for(int scope=1;scope<=2;scope++)
 if((e=AudioUnitSetProperty(s->au,kAudioUnitProperty_StreamFormat,scope,0,&fmt,sizeof(fmt))))return e;
 if((e=AudioUnitSetProperty(s->au,kAudioUnitProperty_SetRenderCallback,kAudioUnitScope_Input,0,&cb,sizeof(cb))))return e;
 e=AudioUnitInitialize(s->au);
 if(!e){
  UInt32 size=sizeof(double);
  double value=0;
  if(!AudioUnitGetProperty(s->au,kAudioUnitProperty_Latency,kAudioUnitScope_Global,0,&value,&size)&&isfinite(value)&&value>=0)s->latency=value;
 }
 return e;
}
double unit_latency(uintptr_t i){return i<16?slots[i].latency:0;}
int unit_warm(uintptr_t i,unsigned frames){
 if(i>=16||!slots[i].au||frames==0||frames>512)return -50;
 Slot *s=slots+i;
 float silence[1024]={0};
 unit_render(i,silence,frames);
 s->position=0;
 s->costStrikes=0;
 s->source=NULL;
 if(s->error)return s->error;
 UInt32 bytes=sizeof(double);
 double latency=0;
 if(!AudioUnitGetProperty(s->au,kAudioUnitProperty_Latency,kAudioUnitScope_Global,0,&latency,&bytes)&&isfinite(latency)&&latency>=0)s->latency=latency;
 return AudioUnitReset(s->au,kAudioUnitScope_Global,0);
}
void unit_mix(uintptr_t i,float v){if(i<16) slots[i].mix=v;}
int unit_error(uintptr_t i){return i<16?slots[i].error:-50;}
static void renderWet(uintptr_t i,float *buf,uintptr_t n){
 if(i>=16||!n||n>512)return;
 Slot *s=slots+i;
 if(!s->au||s->error)return;

 s->source=buf;s->frames=n;
 struct {UInt32 count;AudioBuffer b[2];} out={2,{{1,n*4,s->left},{1,n*4,s->right}}};
 AudioTimeStamp t={.mSampleTime=s->position,.mFlags=kAudioTimeStampSampleTimeValid};
 AudioUnitRenderActionFlags flags=0;
 uint64_t begin=s->external?clock_gettime_nsec_np(CLOCK_UPTIME_RAW):0;
 OSStatus e=AudioUnitRender(s->au,&flags,&t,0,n,(AudioBufferList*)&out);
 s->position+=n;
 if(e){s->error=e;return;}
 if(begin){
  // Retire an effect only after repeated costly renders, never on a single preemption.
  if(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-begin>0.75e9*n/s->hz){
   if(++s->costStrikes>=3){s->error=-70001;return;}
  }else s->costStrikes=0;
 }
 if(out.count!=2){s->error=-50;return;}
 if(flags&kAudioUnitRenderAction_OutputIsSilence){
  memset(s->left,0,n*sizeof(float));memset(s->right,0,n*sizeof(float));
 }else for(unsigned c=0;c<2;c++){
  float *dst=c?s->right:s->left;
  if(!out.b[c].mData||out.b[c].mDataByteSize<n*4){s->error=-50;return;}
  if(out.b[c].mData!=dst)memcpy(dst,out.b[c].mData,n*4);
  for(unsigned j=0;j<n;j++)if(!isfinite(dst[j])){s->error=-70002;return;}
 }
}
// Allocate only during stopped setup. Dry bypass keeps its latency on failure.
int unit_align(uintptr_t i,unsigned target){
 if(i>=16||target>192000)return -50;
 Slot *s=slots+i;
 double own=round(s->latency*s->hz);
 if(own>target||s->dryLine||s->padLine||lines[i].group)return -50;
 s->dryFrames=(unsigned)own;
 s->padFrames=target-s->dryFrames;
 if(s->dryFrames && !(s->dryLine=calloc(s->dryFrames,2*sizeof(float))))return -108;
 if(s->padFrames && !(s->padLine=calloc(s->padFrames,2*sizeof(float))))return -108;
 return 0;
}
static void delay(float *buf,unsigned n,float *ring,unsigned len,unsigned *pos){
 if(!len)return;
 unsigned k=*pos;
 for(unsigned j=0;j<n;j++){
  for(unsigned c=0;c<2;c++){
   float x=buf[2*j+c];buf[2*j+c]=ring[2*k+c];ring[2*k+c]=x;
  }
  if(++k==len)k=0;
 }
 *pos=k;
}
void unit_render(uintptr_t i,float *buf,uintptr_t n){
 if(i>=16||!n||n>512)return;
 Slot *s=slots+i;
 if(lines[i].group){
  if(s->au)renderWet(i,buf,n);
  followRender(i,buf,(unsigned)n);return;
 }
 if(s->au){
  renderWet(i,buf,n);
  delay(buf,n,s->dryLine,s->dryFrames,&s->dryPos);
  float wet=s->mix;
  if(!s->error&&wet>0)for(unsigned j=0;j<n;j++){
   buf[2*j]=(1-wet)*buf[2*j]+wet*s->left[j];
   buf[2*j+1]=(1-wet)*buf[2*j+1]+wet*s->right[j];
  }
 }
 delay(buf,n,s->padLine,s->padFrames,&s->padPos);
}

// Control thread only. Store scalar global parameters, never opaque executable state.
static int parameterInfo(AudioUnit au,UInt32 id,AudioUnitParameterInfo *info){
 UInt32 size=sizeof(*info);
 if(AudioUnitGetProperty(au,kAudioUnitProperty_ParameterInfo,kAudioUnitScope_Global,id,info,&size))return 0;
 if((info->flags&kAudioUnitParameterFlag_CFNameRelease)&&info->cfNameString)CFRelease(info->cfNameString);
 const UInt32 both=kAudioUnitParameterFlag_IsReadable|kAudioUnitParameterFlag_IsWritable;
 return (info->flags&both)==both && !(info->flags&kAudioUnitParameterFlag_MeterReadOnly);
}
int unit_snapshot(uintptr_t i,uint32_t *ids,float *values,unsigned capacity){
 if(i>=16||!slots[i].au||!ids||!values)return -1;
 AudioUnit au=slots[i].au;
 UInt32 size=0;
 if(AudioUnitGetPropertyInfo(au,kAudioUnitProperty_ParameterList,kAudioUnitScope_Global,0,&size,NULL)||!size||size>capacity*sizeof(UInt32))return -1;
 if(AudioUnitGetProperty(au,kAudioUnitProperty_ParameterList,kAudioUnitScope_Global,0,ids,&size))return -1;
 int count=0;
 for(unsigned j=0;j<size/sizeof(UInt32);j++){
  AudioUnitParameterInfo info={0};
  float value;
  if(!parameterInfo(au,ids[j],&info)||AudioUnitGetParameter(au,ids[j],kAudioUnitScope_Global,0,&value)||!isfinite(value))continue;
  ids[count]=ids[j];values[count++]=value;
 }
 return count;
}
int unit_recall(uintptr_t i,uint32_t id,float value){
 if(i>=16||!slots[i].au||!isfinite(value))return -50;
 AudioUnitParameterInfo info={0};
 if(!parameterInfo(slots[i].au,id,&info)||value<info.minValue||value>info.maxValue)return -50;
 return AudioUnitSetParameter(slots[i].au,id,kAudioUnitScope_Global,0,value,0);
}
