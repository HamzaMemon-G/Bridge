// Exercise the actual driver callbacks in-process without installing the driver.
#include "Drivers/BlackHole.c"
#include <assert.h>
#include <stdio.h>
static void cycle(int read, double start, UInt32 n, float expected) {
    AudioServerPlugInIOCycleInfo times = {0};
    times.mInputTime.mSampleTime = times.mOutputTime.mSampleTime = start;
    Float32 samples[1024];
    for (unsigned i=0;i<2*n;i++) samples[i]=read ? -1 : expected;
    assert(!BlackHole_DoIOOperation(gAudioServerPlugInDriverRef,kObjectID_Device,
        read?kObjectID_Stream_Input:kObjectID_Stream_Output,0,
        read?kAudioServerPlugInIOOperationReadInput:kAudioServerPlugInIOOperationWriteMix,
        n,&times,samples,NULL));
    if(read) for (unsigned i=0;i<2*n;i++) assert(samples[i]==expected);
}
int main(void){
    gVolume_Master_Value=1;
    assert(!BlackHole_StartIO(gAudioServerPlugInDriverRef,kObjectID_Device,0));
    cycle(1,0,256,0);
    cycle(0,0,256,0.5f);
    cycle(1,0,256,0.5f);
    cycle(1,256,256,0);
    assert(gRingBuffer[5]==0.5f);
    cycle(0,512,256,0.25f);
    cycle(1,256,256,0);
    cycle(1,512,256,0.25f);
    cycle(0,65500,256,0.75f);
    cycle(1,65500,256,0.75f);
    cycle(1,0,256,0);
    gMute_Master_Value=true;
    cycle(1,65500,256,0);
    gMute_Master_Value=false;
    cycle(1,65500,256,0);
    cycle(0,65756,256,0.5f);
    cycle(1,65756,256,0.5f);
    assert(!BlackHole_StopIO(gAudioServerPlugInDriverRef,kObjectID_Device,0));
    assert(!BlackHole_StartIO(gAudioServerPlugInDriverRef,kObjectID_Device,0));
    cycle(1,65756,256,0);
    cycle(1,-256,256,0);
    assert(!BlackHole_StopIO(gAudioServerPlugInDriverRef,kObjectID_Device,0));
    puts("PASS • virtual driver continuity, gaps, wrap, mute and restart isolation");
}
