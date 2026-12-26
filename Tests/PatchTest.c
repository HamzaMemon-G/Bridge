#include "hal.c"
#include <assert.h>
#include <stdio.h>
void device_clock(uintptr_t i,double a,double b,uintptr_t n){}
static int changes;
void prepare_headset(double a,double b,uintptr_t n){}
void activate_headset(void){changes++;}
void sync_pairs(unsigned n){}
void sync_snapshot(void){}
static unsigned calls;
void process(size_t i,const float*x,const float*r,size_t c,float*y,float*s,size_t d,size_t n){
 calls++;
 for(size_t k=0;k<n;k++){
 if(x){assert(x[k*c]==3);assert((r?r[k]:x[k*c+1])==4);}
 else{y[k*d]=7;if(s)s[k]=8;else y[k*d+1]=8;}
 }
}
int main(void){
 float buffer[8]={0};
 AudioBufferList out={1,{{1,sizeof buffer,buffer}}};
 atomic_store(&pendingWidth,2);
 assert(!applyHeadsetFormat(&out));
 assert(!applyHeadsetFormat(NULL));
 AudioBufferList *pair=calloc(1,sizeof(AudioBufferList)+sizeof(AudioBuffer));
 assert(pair);
 pair->mNumberBuffers=2;
 pair->mBuffers[0]=(AudioBuffer){1,16,buffer};
 pair->mBuffers[1]=(AudioBuffer){1,16,NULL};
 assert(!applyHeadsetFormat(pair));
 pair->mBuffers[1]=(AudioBuffer){1,12,buffer+4};
 assert(!applyHeadsetFormat(pair));
 out.mBuffers[0]=(AudioBuffer){2,0,buffer};
 assert(!applyHeadsetFormat(&out));
 out.mBuffers[0]=(AudioBuffer){2,12,buffer};
 assert(!applyHeadsetFormat(&out));
 out.mBuffers[0]=(AudioBuffer){3,sizeof buffer,buffer};
 assert(!applyHeadsetFormat(&out));
 assert(!changes&&atomic_load(&pendingWidth)==2);
 out.mBuffers[0].mNumberChannels=2;
 applyHeadsetFormat(&out);applyHeadsetFormat(&out);
 assert(changes==1&&rightChannel[5]==1&&!atomic_load(&pendingWidth));
 atomic_store(&pendingWidth,1);
 assert(!applyHeadsetFormat(pair));
 out.mBuffers[0].mNumberChannels=1;
 applyHeadsetFormat(&out);
 assert(changes==2&&rightChannel[5]==-1);
 atomic_store(&pendingWidth,2);
 pair->mBuffers[1].mDataByteSize=16;
 assert(applyHeadsetFormat(pair)&&applyHeadsetFormat(pair));
 assert(changes==3&&rightChannel[5]==1&&!atomic_load(&pendingWidth));
 free(pair);
 // Simulate a result arriving after the caller switched devices.
 active[5]=42;leaders[5]=5;counts[5]=1;handles[5]=io;
 uint64_t stereo=((uint64_t)2<<32)|44100;
 assert(refreshHeadset(41,stereo,48000,256)==-1);
 assert(refreshHeadset(42,0,48000,256)==-1);
 assert(refreshHeadset(42,((uint64_t)3<<32)|48000,48000,256)==-1);
 assert(!atomic_load(&pendingWidth));
 assert(refreshHeadset(42,stereo,48000,256)==1);
 assert(refreshHeadset(42,stereo,48000,256)==0);
 out.mBuffers[0].mNumberChannels=2;
 assert(applyHeadsetFormat(&out)&&changes==4);
 assert(refreshHeadset(42,stereo,48000,256)==0);
 handles[5]=NULL;active[5]=0;counts[5]=0;
 puts("PASS • A1 rejects stale device results and coalesces duplicate profile changes");
 puts("PASS • A1 rejects incomplete transitions and switches once on planar, stereo and mono callbacks");
 assert(bridgeLoopback("Bridge2Main2ch_UID"));
 assert(!bridgeLoopback("Bridge2Unknown2ch_UID"));
 assert(!bridgeLoopback("BridgeCapture-test"));
 assert(bindTap(0)==-1);
 assert(bindTap(42)==0&&privateTap[0]&&bindTap(42)==0&&count==1);
 assert(bindTap(43)==1&&count==2);
 count=128;assert(bindTap(44)==-1);count=0;
 puts("PASS • private tap binding, duplicate registration and capacity");
 used=4;order[0]=5;order[1]=3;order[2]=1;order[3]=8;
 leaders[5]=leaders[3]=leaders[1]=5;leaders[8]=8;
 planTransfers();
 assert(counts[5]==3&&split[5]==2&&plan[5][0]==1&&plan[5][1]==3&&plan[5][2]==5);
 assert(counts[8]==1&&split[8]==0&&plan[8][0]==8);
 used=0;planTransfers();assert(counts[5]==0&&split[5]==0);
 puts("PASS • duplex input, Main, synchronized output order and isolated devices");
 rates[3]=48000;
 measure(6000000,256);measure(100000,256);
 assert(renderMetric(11)==2 && renderMetric(0)==100000&&renderMetric(1)==6000000&&renderMetric(2)==5333333&&renderMetric(3)==1);
 arrival(1);arrival(5333334);arrival(15333334);
 assert(renderMetric(4)==1&&renderMetric(5)==10000000);
 assert(renderMetric(9)==0&&renderMetric(10)==9900000);
 measure(9000000,256);arrival(25333334);
 assert(renderMetric(9)==1&&renderMetric(10)==9900000);
 puts("PASS • Main callback budget, peak and overrun count");
 AudioTimeStamp stamp={.mSampleTime=100,.mFlags=kAudioTimeStampSampleTimeValid};
 timeline(&stamp,256);stamp.mSampleTime+=256;timeline(&stamp,128);
 stamp.mSampleTime+=384;timeline(&stamp,256);
 stamp.mSampleTime=0;timeline(&stamp,256);
 timeline(NULL,256);stamp.mSampleTime=5000;timeline(&stamp,256);
 assert(renderMetric(6)==256&&renderMetric(7)==1&&renderMetric(8)==5);
 puts("PASS • timestamp gaps, resets, variable block lengths and unavailable timestamps");
 float data[256][8]={0};
 AudioBufferList list={1,{{8,sizeof data,data}}};
 for(int i=0;i<256;i++){data[i][2]=3;data[i][3]=4;}
 leftChannel[1]=2;rightChannel[1]=3;leftChannel[6]=6;rightChannel[6]=7;transfer(1,&list);transfer(6,&list);
 for(int i=0;i<256;i++){
 assert(data[i][6]==7&&data[i][7]==8&&data[i][5]==0&&data[i][2]==3);
 }
 AudioBufferList *planes=calloc(1,offsetof(AudioBufferList,mBuffers)+4*sizeof(AudioBuffer));
 float planar[4][256]={0};planes->mNumberBuffers=4;
 for(int i=0;i<4;i++){
 planes->mBuffers[i]=(AudioBuffer){1,sizeof planar[i],planar[i]};
 for(int j=0;j<256;j++)planar[i][j]=i+1;
 }
 transfer(1,planes);leftChannel[6]=2;rightChannel[6]=3;transfer(6,planes);
 assert(planar[0][255]==1&&planar[2][255]==7&&planar[3][255]==8);
 free(planes);assert(calls==4);
 leftChannel[6]=5;rightChannel[6]=1;
 transfer(6,&list);assert(data[255][5]==7 && data[255][1]==8 && data[255][4]==0);
 leftChannel[6]=0;rightChannel[6]=-1;
 transfer(6,&list);assert(data[255][0]==7.5f);
 leftChannel[1]=4;rightChannel[1]=0;
 assert(overlaps(6,1));
 for(int k=0;k<256;k++){data[k][4]=3;data[k][0]=4;}
 transfer(1,&list);
 assert(calls==7);puts("PASS • independent hardware sides, downmix and partial overlap");puts("PASS • interleaved 8-channel and planar 4-channel hardware patch");
}
