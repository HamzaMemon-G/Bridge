#include "Drivers/BlackHole.c"
#include <assert.h>
#include <stdio.h>
#include <time.h>
static int compare(const void *a,const void *b){
 const UInt64 x=*(const UInt64*)a,y=*(const UInt64*)b;
 return (x>y)-(x<y);
}
int main(void){
 AudioServerPlugInIOCycleInfo times={0};
 Float32 input[512],output[512];
 for(int i=0;i<512;i++)input[i]=0.5f;
 assert(!BlackHole_StartIO(gAudioServerPlugInDriverRef,kObjectID_Device,0));
 for(int gap=0;gap<2;gap++){
  UInt64 elapsed[10000];
  for(int k=0;k<10000;k++){
   times.mOutputTime.mSampleTime=k*256.;
   times.mInputTime.mSampleTime=(k+gap)*256.;
   assert(!BlackHole_DoIOOperation(gAudioServerPlugInDriverRef,kObjectID_Device,kObjectID_Stream_Output,0,kAudioServerPlugInIOOperationWriteMix,256,&times,input,NULL));
   UInt64 t=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
   OSStatus e=BlackHole_DoIOOperation(gAudioServerPlugInDriverRef,kObjectID_Device,kObjectID_Stream_Input,0,kAudioServerPlugInIOOperationReadInput,256,&times,output,NULL);
   elapsed[k]=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-t;
   assert(!e && output[511]==(gap?0.f:0.5f));
  }
  qsort(elapsed,10000,sizeof(UInt64),compare);
  printf("256-frame %s read median %llu ns, p99 %llu ns\n",gap?"gap":"normal",elapsed[5000],elapsed[9900]);
 }
 assert(!BlackHole_StopIO(gAudioServerPlugInDriverRef,kObjectID_Device,0));
}
