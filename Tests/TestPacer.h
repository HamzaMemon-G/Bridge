// Optional synthetic PC clock. Once the socket learns Bridge's ephemeral
// localhost port, its Mic sender is independent of Laptop packet arrivals.
#include <math.h>
typedef struct {
 int fd, controlled, frames, ppm, offset, inject, failed;
 struct sockaddr_in dst;
 ProbeProgress *progress;
 _Atomic int done;
 unsigned sequence;
 uint64_t peak;
} TestPacer;
static void *send_paced(void *context){
 TestPacer *p=context;
 pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED,0);
 mach_timebase_info_data_t tb;mach_timebase_info(&tb);
 double hz=48000.*(1.+p->ppm*1e-6);
 double ticks=1e9*tb.denom/tb.numer;
 unsigned char packet[28+64*4]={'V','B','A','N',3,63,1,1,'M','i','c'};
 // A stable, alternating stereo pattern independent of any HAL input.
 for(unsigned k=0;k<64;k++){
  int16_t v[2]={k<32?2400:-2400,k<32?-2400:2400};
  memcpy(packet+28+4*k,v,sizeof v);
 }
 if(p->controlled&&!peer_deadline(1)){p->failed=1;return NULL;}
 uint64_t origin=mach_absolute_time()+llround(p->offset*ticks/1e6);
 uint64_t last=0;
 for(unsigned n=0;!atomic_load_explicit(&p->done,memory_order_relaxed);n++){
  uint64_t at=origin+llround(n*(p->frames*ticks/hz));
  mach_wait_until(at);
  if(atomic_load_explicit(&p->done,memory_order_relaxed))break;
  if(p->inject&&n==64)usleep(25000);
  uint64_t now=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  if(last&&now-last>p->peak)p->peak=now-last;
  last=now;
  for(int j=0;j<p->frames/64;j++){
   memcpy(packet+24,&p->sequence,4);
   if(sendto(p->fd,packet,sizeof packet,0,(struct sockaddr*)&p->dst,sizeof p->dst)!=sizeof packet){
    p->failed=1;break;
   }
   atomic_store_explicit(&p->progress->returned,++p->sequence,memory_order_relaxed);
  }
  if(p->failed)break;
  // Do not run an unbounded catch-up loop after a system stall.
  uint64_t t=mach_absolute_time();
  if(t>at+ticks*0.04)origin+=t-at;
 }
 if(p->controlled&&!peer_deadline(0))p->failed=1;
 return NULL;
}
