// Three real, independently scheduled virtual devices. Main drives the mixer,
// Mix and Voice read their live queues. Never put probe samples on a device.
// The only writes to HAL audio buffers are zeros. Do not inspect captured input.
typedef struct {
 const char *uid;
 int bus;
 AudioDeviceID device;
 AudioDeviceIOProcID handle;
 UInt32 previous;
 int changed, started;
 unsigned count, bad, skips, gaps, silent;
 uint64_t last, peak, longest;
 int tracking, played;
 double nextSample;
 float samples[512];
} TestEndpoint;
static TestEndpoint endpoints[]={
 {.uid="Bridge2Main2ch_UID",.bus=3},
 {.uid="Bridge2Mix2ch_UID",.bus=8},
 {.uid="Bridge2Voice2ch_UID",.bus=9},
};
static int separate;
static int enabled(const char *name){
 const char *value=getenv(name);
 return value&&!strcmp(value,"1");
}
static void silence_output(AudioBufferList *out){
 for(unsigned k=0;out&&k<out->mNumberBuffers;k++){
  AudioBuffer b=out->mBuffers[k];
  if(b.mData)memset(b.mData,0,b.mDataByteSize);
 }
}
static OSStatus consume(AudioDeviceID device,const AudioTimeStamp*now,const AudioBufferList*in,const AudioTimeStamp*input,AudioBufferList*out,const AudioTimeStamp*stamp,void*ctx){
 TestEndpoint *e=ctx;
 uint64_t begin=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
 silence_output(out);
 if(plane(out,0).frames!=256||device!=e->device){e->bad++;return 0;}
 if(stamp && (stamp->mFlags&kAudioTimeStampSampleTimeValid)){
  if(e->tracking && fabs(stamp->mSampleTime-e->nextSample)>.5)e->skips++;
  e->tracking=1;e->nextSample=stamp->mSampleTime+256;
 }else{e->tracking=0;e->bad++;}
 if(e->last){
  uint64_t diff=begin-e->last;
  if(diff>e->longest)e->longest=diff;
  if(diff>8000000)e->gaps++;
 }
 e->last=begin;
 process(e->bus,NULL,NULL,0,e->samples,NULL,2,256);
 // Probe routes continuous tone to both buses. Skip deliberate startup silence.
 int tone=0;
 for(unsigned j=0;j<512;j++)if(e->samples[j]!=0.f){tone=1;break;}
 if(tone)e->played=1;
 else if(e->played)e->silent++;
 uint64_t elapsed=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-begin;
 if(elapsed>e->peak)e->peak=elapsed;
 e->count++;
 return 0;
}
static int idle(AudioDeviceID d){
 UInt32 running=1;
 return get(d,kAudioDevicePropertyDeviceIsRunningSomewhere,'glob',&running,4)&&!running;
}
static int inspect_endpoints(void){
 int n=scanDevices();
 for(int j=0;j<(separate?3:1);j++){
  TestEndpoint *e=endpoints+j;
  for(int i=0;i<n;i++)if(!strcmp(deviceUID(i),e->uid)){
   if(e->device)return 0;
   e->device=ids[i];
  }
  double rate=0;
  if(!e->device||!idle(e->device)||
     !get(e->device,kAudioDevicePropertyNominalSampleRate,'glob',&rate,8)||rate!=48000||
     !get(e->device,kAudioDevicePropertyBufferFrameSize,'glob',&e->previous,4)||!e->previous){
   fprintf(stderr,"Need idle %s at 48 kHz\n",e->uid);return 0;
  }
 }
 return 1;
}
static int sizeOfBlock(AudioDeviceID d,UInt32 value);
static OSStatus start_test_endpoint(TestEndpoint *e,AudioDeviceIOProc callback){
 if(!idle(e->device))return -1;
 OSStatus status=AudioDeviceCreateIOProcID(e->device,callback,e,&e->handle);
 if(status)return status;
 e->changed=e->previous!=256;
 if(e->changed&&!sizeOfBlock(e->device,256))return -2;
 status=AudioDeviceStart(e->device,e->handle);
 e->started=!status;
 return status;
}
static void stop_test_endpoint(TestEndpoint *e){
 if(e->started)AudioDeviceStop(e->device,e->handle);
 if(e->handle)AudioDeviceDestroyIOProcID(e->device,e->handle);
}
static int restore_test_endpoint(TestEndpoint *e){
 return !e->changed||sizeOfBlock(e->device,e->previous);
}
