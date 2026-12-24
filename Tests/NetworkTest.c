// Byte fixtures are independent of the Rust encoder. All UDP stays on localhost.
#include "mixer.h"
#include <arpa/inet.h>
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

static const char ip[]="127.0.0.1";
static int peer;
static struct sockaddr_in src,dst;
static const int rows[]={0,1,2,10},bits[]={0,1,2,5},buses[]={5,6,7,13};
static float silence[512],audio[512];
static const int32_t map[]={0,1,10,11,4,5,2,3};

static int bind_local(struct sockaddr_in *addr){
    int s=socket(AF_INET,SOCK_DGRAM,0);
    *addr=(struct sockaddr_in){.sin_family=AF_INET,.sin_addr.s_addr=htonl(INADDR_LOOPBACK)};
    assert(s>=0&&!bind(s,(struct sockaddr*)addr,sizeof *addr));
    socklen_t n=sizeof *addr;
    assert(!getsockname(s,(struct sockaddr*)addr,&n));
    return s;
}
static int start(int rx,int tx){
    int temp=bind_local(&dst);
    close(temp);
    return network(ip,ip,ntohs(dst.sin_port),ntohs(src.sin_port),"Channels","Send",48000,0,0,rx,tx);
}
static void setup(void){
    layout(2);
    clear_links();
    for(int i=0;i<16;i++){
        stream_option(i,0,-1);
        control(i,1,0,8,0,1,1,1,0,0);
    }
    for(int j=0;j<4;j++)control(rows[j],1,0,8,1<<bits[j],1,1,1,0,0);
}
static float value(int lane){return (lane+1)*0.05f;}
static void send_input(void){
    unsigned char p[1052]={'V','B','A','N',3,31,7,4};
    memcpy(p+8,"Channels",8);
    for(int j=0;j<256;j++){
        float x=value(j%8);
        memcpy(p+28+4*j,&x,4);
    }
    for(unsigned k=0;k<16;k++){
        memcpy(p+24,&k,4);
        assert(sendto(peer,p,sizeof p,0,(struct sockaddr*)&dst,sizeof dst)==sizeof p);
    }
    for(int j=0;j<1000&&traffic(0)<16;j++)usleep(1000);
    assert(traffic(0)==16);
}
static void check_output(int i,float l,float r){
    process(i,NULL,NULL,0,audio,NULL,2,256);
    assert(fabsf(audio[510]-l)<0.001f&&fabsf(audio[511]-r)<0.001f);
}
static void render(void){process(3,silence,NULL,2,NULL,NULL,0,256);}
static void check_transmit(int first,int muted){
    const int order[]={0,1,6,7,4,5,2,3};
    unsigned char packet[1500];
    for(unsigned k=0;k<4;k++){
        ssize_t n=recv(peer,packet,sizeof packet,0);
        assert(n==1052&&!memcmp(packet,"VBAN",4)&&!memcmp(packet+8,"Send",4));
        assert(packet[4]==3&&packet[5]==63&&packet[6]==7&&packet[7]==1);
        unsigned seq;
        memcpy(&seq,packet+24,4);
        assert(seq==k+first);
        for(int lane=0;lane<8;lane++){
            int16_t sample;
            memcpy(&sample,packet+28+2*(63*8+lane),2);
            if(muted)assert(sample==0);
            else if(k==3)assert(fabsf(sample/32768.f-value(order[lane]))<0.001f);
        }
    }
}
int main(void){
    peer=bind_local(&src);
    struct timeval timeout={2,0};
    assert(!setsockopt(peer,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof timeout));
    setup();
    for(int j=1;j<4;j++){
        int32_t lanes[]={2*j,2*j+1};
        assert(stream_patch(rows[j],2,lanes));
        assert(!add_link(rows[j],0,ip,"Channels",6980));
    }
    assert(!start(1,0));
    send_input();
    render();
    for(int j=0;j<4;j++){
        assert(stream_stat(rows[j],0)==16);
        assert(received_format(rows[j])==0x804);
        check_output(buses[j],value(2*j),value(2*j+1));
    }
    finish();
    assert(!received_format(0));
    puts("PASS • one eight-channel Float32 packet stream feeds four stereo strips");

    setup();
    assert(stream_patch(8,8,map));
    assert(!start(0,1));
    assert(!stream_patch(8,0,NULL));
    for(int j=0;j<4;j++){
        for(int k=0;k<512;k++)audio[k]=value(2*j+k%2);
        process(rows[j],audio,NULL,2,NULL,NULL,0,256);
    }
    render();
    check_transmit(0,0);
    control(8,1,0,9,0,1,1,1,0,0);
    for(int j=0;j<4;j++)process(rows[j],audio,NULL,2,NULL,NULL,0,256);
    render();
    check_transmit(4,1);
    finish();
    puts("PASS • eight-channel PCM16 mapping, sequence, owner mute and frozen patch");

    setup();
    assert(stream_patch(8,8,map));
    control(0,1,0,8,255,1,1,1,0,0);
    assert(!start(1,1));
    send_input();
    render();
    check_transmit(0,1);
    for(int j=0;j<4;j++)check_output(buses[j],0,0);
    check_output(9,value(0),value(1));
    finish();
    puts("PASS • same-peer protection covers all four source buses and preserves B2");

    setup();
    assert(!stream_rate(16,48000)&&!stream_rate(0,12345));
    assert(stream_rate(0,24000));
    for(int j=1;j<4;j++){
        int32_t lanes[]={2*j,2*j+1};
        assert(stream_patch(rows[j],2,lanes));
        assert(stream_rate(rows[j],24000));
        assert(!add_link(rows[j],0,ip,"Channels",6980));
    }
    // One 24 kHz split RX and two independent TX rates share a 48 kHz mix.
    assert(stream_rate(8,96000)&&stream_rate(15,16000));
    assert(stream_patch(8,4,(int32_t[]){6,7,6,-1}));
    assert(!add_link(7,1,ip,"Other",ntohs(src.sin_port)));
    control(3,1,0,8,(1<<3)|(1<<7),1,1,1,0,0);
    assert(!start(1,1));
    assert(!stream_rate(8,48000));
    unsigned char p[1052]={'V','B','A','N',2,31,7,4};
    memcpy(p+8,"Channels",8);
    for(int k=0;k<256;k++){
        float x=value(k%8);
        memcpy(p+28+4*k,&x,4);
    }
    // The wrong sample-rate code must never be decoded at the selected rate.
    p[4]=3;
    assert(sendto(peer,p,sizeof p,0,(struct sockaddr*)&dst,sizeof dst)==sizeof p);
    p[4]=2;
    for(unsigned k=0;k<8;k++){
        memcpy(p+24,&k,4);
        assert(sendto(peer,p,sizeof p,0,(struct sockaddr*)&dst,sizeof dst)==sizeof p);
    }
    for(int k=0;k<1000&&(traffic(0)<8||traffic(2)<1);k++)usleep(1000);
    assert(traffic(0)==8 && traffic(2)==1);
    for(int k=0;k<512;k++)audio[k]=k%2?-0.125f:0.25f;
    process(3,audio,NULL,2,NULL,NULL,0,256);
    for(int j=0;j<4;j++)check_output(buses[j],value(2*j),value(2*j+1));
    // Compare against actual bus samples, including the mixer gain ramp.
    // The 64-tap and 192-tap kernels have 32 and 96 frames of input delay.
    float mix[512],stream[512];
    process(8,NULL,NULL,0,mix,NULL,2,256);
    process(15,NULL,NULL,0,stream,NULL,2,256);
    assert(fabsf(mix[510]-0.25f)<0.001f&&fabsf(stream[511]+0.125f)<0.001f);
    unsigned high=0,low=0;
    for(int k=0;k<9;k++){
        unsigned char packet[1500];
        ssize_t n=recv(peer,packet,sizeof packet,0);
        assert(n>=28&&packet[5]==63&&packet[7]==1);
        unsigned seq=0; memcpy(&seq,packet+24,4);
        int16_t values[4]={0};
        if(packet[4]==4){
            assert(n==540&&packet[6]==3&&!memcmp(packet+8,"Send",4)&&seq==high++);
            memcpy(values,packet+28+63*8,8);
            assert(values[3]==0);
            assert(values[2]==values[0]);
            if(seq>0)for(int c=0;c<2;c++){
                int pos=(int)seq*32-1;
                float reference=(mix[pos*2+c]+mix[(pos+1)*2+c])*0.5f;
                assert(fabsf(values[c]-32768.f*reference)<4);
            }
        }else{
            assert(packet[4]==8&&n==284&&packet[6]==1&&!memcmp(packet+8,"Other",5)&&seq==low++);
            memcpy(values,packet+28+63*4,4);
            for(int c=0;c<2;c++)assert(fabsf(values[c]-32768.f*stream[(63*3-96)*2+c])<4);
        }
    }
    assert(high==8&&low==1);
    finish();
    puts("PASS • 24 kHz split RX, 48 kHz mixer, 96 + 16 kHz TX, packet counts, phase and channel order");
    setup();
    assert(stream_rate(1,44100));
    assert(!add_link(1,0,ip,"Channels",6980));
    assert(stream_patch(1,2,(int32_t[]){2,3}));
    assert(start(1,0)==6);
    finish();

    setup();
    assert(!add_link(1,0,ip,"Channels",6980));
    assert(start(1,0)==6);
    finish();
    setup();
    assert(!add_link(1,0,ip,"Channels",6980));
    assert(stream_patch(1,2,(int32_t[]){2,3}));
    stream_option(1,0,3);
    assert(start(1,0)==6);
    finish();
    layout(0);
    assert(!stream_patch(8,8,map));
    assert(!stream_patch(0,2,(int32_t[]){0,8}));
    assert(!stream_patch(0,1,map));
    assert(!stream_patch(8,9,map));
    close(peer);
    puts("PASS • invalid stream assignments and mismatched split timing rejected");
    return 0;
}
