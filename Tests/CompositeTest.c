// Offline producer -> post-fader bus -> synchronized hardware patch.
#include "mixer.h"
#include <assert.h>
#include <stdio.h>
#include <math.h>

int main(void) {
    const int pairs[] = {5, 6, 7, 13};
    const int32_t map[] = {15, 14, 14, -1, 15, 15, 14, 15};
    float in[512], out[512];
    for (int j=0;j<256;j++) {
        in[2*j]=0.4f;
        in[2*j+1]=-0.2f;
    }
    layout(2);
    for(int i=0;i<16;i++)
        control(i,1,0,8,i==3?128:0,1,1,1,0,0);
    for(int j=0;j<4;j++)device_clock(pairs[j],48000,48000,256);
    sync_pairs(4);
    assert(live_map(8,map));
    for(int block=0;block<10;block++){
        process(3,in,NULL,2,NULL,NULL,0,256);
        sync_snapshot();
        for(int j=0;j<4;j++){
            process(pairs[j],NULL,NULL,0,out,NULL,2,256);
            if(block<4)continue;
            for(int c=0;c<2;c++){
                const int lane=map[2*j+c];
                float expect=lane<0?0:in[lane%2];
                assert(fabsf(out[510+c]-expect)<0.001f);
            }
        }
        process(15,NULL,NULL,0,out,NULL,2,256);
        if(block>=4)assert(out[510]>0.39f&&out[511]<-0.19f);
    }
    finish();
    puts("PASS • 8-channel live composite and original B3 output");
}
