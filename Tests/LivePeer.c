// Stand-in for the Windows peer. Python passes a loopback-only UDP socket.
#include <arpa/inet.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <pthread/qos.h>
#include <sys/socket.h>
#include <stdio.h>
#include <time.h>
#include "ProbeProgress.h"
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <pthread.h>
// A controlled comparison only. The normal peer uses user-initiated QoS.
static int peer_deadline(int on){
 thread_t thread=pthread_mach_thread_np(pthread_self());
 if(!on){
  thread_standard_policy_data_t policy={0};
  return thread_policy_set(thread,THREAD_STANDARD_POLICY,(thread_policy_t)&policy,THREAD_STANDARD_POLICY_COUNT)==KERN_SUCCESS;
 }
 mach_timebase_info_data_t tb;
 mach_timebase_info(&tb);
 double ticks=(double)tb.denom/tb.numer;
 thread_time_constraint_policy_data_t policy={
   .period=(uint32_t)(5333333*ticks),.computation=(uint32_t)(500000*ticks),
   .constraint=(uint32_t)(1000000*ticks),.preemptible=TRUE};
 return thread_policy_set(thread,THREAD_TIME_CONSTRAINT_POLICY,(thread_policy_t)&policy,THREAD_TIME_CONSTRAINT_POLICY_COUNT)==KERN_SUCCESS;
}
#include "TestPacer.h"
int main(int argc,char **argv){
 if(argc!=2)return 2;
 int fd=atoi(argv[1]);
 struct sockaddr_in src={0};
 socklen_t len=sizeof src;
 if(getsockname(fd,(struct sockaddr*)&src,&len)||src.sin_addr.s_addr!=htonl(INADDR_LOOPBACK))return 3;
 pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED,0);
 unsigned char p[1500];
 ProbeProgress *progress=probe_progress();
 if(!progress)return 6;
 unsigned count=0;
 int inject=getenv("BRIDGE_TEST_JITTER") && !strcmp(getenv("BRIDGE_TEST_JITTER"),"1");

 int controlled=getenv("BRIDGE_TEST_PEER_DEADLINE") && !strcmp(getenv("BRIDGE_TEST_PEER_DEADLINE"),"1");
 int frames=getenv("BRIDGE_TEST_PEER_BLOCK")?atoi(getenv("BRIDGE_TEST_PEER_BLOCK")):0;
 int ppm=getenv("BRIDGE_TEST_PPM")?atoi(getenv("BRIDGE_TEST_PPM")):0;
 int offset=getenv("BRIDGE_TEST_OFFSET_US")?atoi(getenv("BRIDGE_TEST_OFFSET_US")):1800;
 if((frames&&frames!=64&&frames!=128&&frames!=256&&frames!=512)||ppm < -1000||ppm>1000||offset<0||offset>10000)return 10;
 TestPacer pacer={.fd=fd,.controlled=controlled,.frames=frames,.ppm=ppm,.offset=offset,.inject=inject,.progress=progress};
 pthread_t clockThread;
 if(controlled&&!frames&&!peer_deadline(1))return 7;
 uint64_t window=0;
 unsigned requests=0;
 uint64_t last=0,worst=0;
 for(;;){
  ssize_t n=recvfrom(fd,p,sizeof p,0,(struct sockaddr*)&src,&len);
  if(n<=0)break;
  if(controlled){
   uint64_t clock=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
   if(clock-window>=5333333){window=clock;requests=0;}
   if(++requests>64){peer_deadline(0);return 8;}
  }
  if(n<28||src.sin_addr.s_addr!=htonl(INADDR_LOOPBACK)||memcmp(p,"VBAN",4)||memcmp(p+8,"Laptop\0\0\0\0\0\0\0\0\0",16))continue;
  atomic_store_explicit(&progress->dequeued,count+1,memory_order_relaxed);
  // One deliberately slow reply for regression runs only.
  if(!frames && inject && count==400)usleep(25000);
  uint64_t t=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  if(last && t-last>worst)worst=t-last;
  last=t;
  if(frames){
   if(!count){
    pacer.dst=src;
    if(pthread_create(&clockThread,NULL,send_paced,&pacer))return 11;
    if(controlled&&!peer_deadline(1))return 7;
   }
   count++;
   continue;
  }
  memset(p+8,0,16);memcpy(p+8,"Mic",3);
  if(sendto(fd,p,n,0,(struct sockaddr*)&src,len)!=n)return 4;
  count++;
  atomic_store_explicit(&progress->returned,count,memory_order_relaxed);
 }
 if(controlled && (count||!frames) && !peer_deadline(0))return 9;
 if(count&&frames){
  atomic_store(&pacer.done,1);
  pthread_join(clockThread,NULL);
  printf("Independent Mic clock %d frames, %+d ppm, %d us offset, %u packets, longest burst interval %.3f ms\n",
      frames,ppm,offset,pacer.sequence,pacer.peak/1e6);
  if(pacer.failed)return 12;
 }
 printf("Peer scheduling %s\n",controlled?"test deadline":"ordinary");
 printf("Native peer %s %u packets, longest interval %.3f ms\n",frames?"received":"returned",count,worst/1e6);
 return count?0:5;
}
