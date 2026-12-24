// Process-local AUv2 fixture. Nothing is installed on the host.
#include <AudioToolbox/AudioToolbox.h>
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <unistd.h>
#include <string.h>
#include "mixer.h"
typedef struct {AudioComponentPlugInInterface api; AURenderCallbackStruct cb;} Fixture;
static int failure;
static double reported=0.002;
static OSStatus openFixture(void *p,AudioComponentInstance i){return 0;}
static OSStatus dispose(void *p){free(p);return 0;}
static OSStatus init(void *p){return 0;}
static OSStatus reset(void *p,UInt32 scope,UInt32 bus){return 0;}
static OSStatus get(void *p,UInt32 key,UInt32 scope,UInt32 bus,void *data,UInt32 *size){
 if(key!=kAudioUnitProperty_Latency)return kAudioUnitErr_InvalidProperty;
 *(double*)data=reported;
 return 0;
}
static OSStatus set(void *p,UInt32 key,UInt32 scope,UInt32 bus,const void *data,UInt32 size){
 if(key==kAudioUnitProperty_SetRenderCallback)((Fixture*)p)->cb=*(const AURenderCallbackStruct*)data;
 return 0;
}
static OSStatus render(void *p,AudioUnitRenderActionFlags *flags,const AudioTimeStamp *t,UInt32 bus,UInt32 n,AudioBufferList *out){
 AURenderCallbackStruct cb=((Fixture*)p)->cb;
 OSStatus result=cb.inputProc(cb.inputProcRefCon,flags,t,bus,n,out);
 if(result)return result;
 if(failure==2)usleep(4000);
 for(int c=0;c<2;c++)for(int j=0;j<n;j++)((float*)out->mBuffers[c].mData)[j]*=failure==1?NAN:0.5f;
 return 0;
}
static AudioComponentMethod lookup(SInt16 key){
 switch(key){
 case kAudioUnitInitializeSelect:case kAudioUnitUninitializeSelect:return (AudioComponentMethod)init;
 case kAudioUnitResetSelect:return (AudioComponentMethod)reset;
 case kAudioUnitGetPropertySelect:return (AudioComponentMethod)get;
 case kAudioUnitSetPropertySelect:return (AudioComponentMethod)set;
 case kAudioUnitRenderSelect:return (AudioComponentMethod)render;
 default:return NULL;
 }
}
static AudioComponentPlugInInterface *make(const AudioComponentDescription *desc){
 Fixture *f=calloc(1,sizeof(*f));
 f->api=(AudioComponentPlugInInterface){openFixture,dispose,lookup,NULL};
 return &f->api;
}
int main(void){
 AudioComponentDescription d={kAudioUnitType_Effect,'Half','Brdg'};
 assert(AudioComponentRegister(&d,CFSTR("Bridge: Half"),1,make));
 assert(unit_external(3,'Brdg','None',48000)!=0);
 for(int t=1;t<=2;t++){
  failure=0;
  assert(unit_external(3,'Brdg','Half',48000)==0);
  unit_mix(3,1);
  assert(!unit_warm(3,128)&&unit_latency(3)==0.002);
  float x[256]={1,-1};
  unit_render(3,x,128);
  assert(x[0]==0.5f&&x[1]==-0.5f);
  failure=t;
  for(int j=0;j<(t==1?1:3);j++){x[0]=1;unit_render(3,x,128);}
  assert(x[0]==1&&unit_error(3)==(t==1?-70002:-70001));
  unit_close();
 }
 assert(!unit_align(5,150));
 float y[256]={1,-1};
 unit_render(5,y,128);assert(y[0]==0);
 unit_render(5,y,128);assert(y[44]==1&&y[45]==-1);
 unit_close();
 failure=0;
 assert(!unit_external(3,'Brdg','Half',48000));
 assert(!unit_align(3,100));unit_mix(3,0);
 float dry[256]={1,-1};unit_render(3,dry,128);
 assert(dry[0]==0&&dry[200]==1&&dry[201]==-1);
 unit_close();
 // Drive two independent stages. A request between the first and last channel
 // of a block must never split that block between two latency targets.
 assert(!unit_external(3,'Brdg','Half',48000));
 assert(!unit_external(8,'Brdg','Half',48000));
 unit_mix(3,0);unit_mix(8,0);
 assert(unit_follow(0,1<<3,48000,256)<0);
 assert(unit_follow(1,1|(1<<8),48000,256)<0);
 assert(!unit_follow(0,1|(1<<3),48000,256));
 assert(!unit_follow(1,(1<<5)|(1<<8),48000,256));
 assert(unit_group_frames(0)==96 && unit_group_frames(1)==96);
 assert(unit_align(3,128)<0 && !unit_refresh(0));
 float a[256]={1,-1},b[256]={1,-1};
 unit_render(0,a,128);
 reported=144./48000;
 assert(unit_refresh(0)==1 && !unit_refresh(0));
 unit_render(3,b,128);
 assert(a[192]==1 && a[193]==-1 && !memcmp(a,b,sizeof a));
 assert(unit_group_frames(0)==96);
 memset(a,0,sizeof a);memset(b,0,sizeof b);
 a[0]=b[0]=1;a[1]=b[1]=-1;
 unit_render(0,a,128);unit_render(3,b,128);
 assert(unit_group_frames(0)==144&&unit_group_updates(0)==1);
 assert(unit_group_frames(1)==96&&unit_group_updates(1)==0);
 assert(!memcmp(a,b,sizeof a));
 memset(a,0,sizeof a);memset(b,0,sizeof b);
 unit_render(0,a,128);unit_render(3,b,128);
 assert(a[32]==1&&a[33]==-1&&!memcmp(a,b,sizeof a));
 reported=NAN;
 assert(unit_refresh(0)==-70003);
 reported=257./48000.;
 assert(unit_refresh(0)==-70003&&unit_group_frames(0)==144);
 reported=0;
 assert(unit_refresh(0)==1);
 for(unsigned j=0;j<256;j++)a[j]=b[j]=1;
 unit_render(0,a,128);unit_render(3,b,128);
 assert(a[0]>0 && a[0]<0.02f && a[126]==1 && a[254]==1);
 assert(!memcmp(a,b,sizeof a) && unit_group_frames(0)==0 && unit_group_updates(0)==2);
 unit_mix(3,1);
 for(unsigned j=0;j<256;j++)b[j]=1;
 unit_render(0,a,128);unit_render(3,b,128);
 assert(b[0]==0.5f&&b[254]==0.5f);
 failure=1;
 unit_render(3,b,128);
 assert(b[0]==0.5f&&unit_error(3)==-70002);
 unit_close();
 assert(!unit_group_frames(0)&&!unit_group_frames(1)&&!unit_group_updates(0));
 puts("PASS • AU live latency, block-boundary publication, delay crossfade, stage isolation and rejected updates");
 puts("PASS • cross-block compensation and delayed dry bypass");
 puts("PASS • local AUv2 fixture, latency, dry fallback for invalid samples and repeated slow renders");
}
