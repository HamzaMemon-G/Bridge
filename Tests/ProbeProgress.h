// Shared only by the two loopback test processes. Never store audio here.
#include <stdint.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <sys/stat.h>
typedef struct {
 _Atomic uint32_t dequeued;
 _Atomic uint32_t returned;
} ProbeProgress;
_Static_assert(ATOMIC_INT_LOCK_FREE==2,"probe counters must be lock free");
static ProbeProgress *probe_progress(void){
 const char *id=getenv("BRIDGE_PROBE_FD");
 if(!id)return NULL;
 int fd=atoi(id);
 struct stat s;
 if(fd<3||fstat(fd,&s)||s.st_size<(off_t)sizeof(ProbeProgress))return NULL;
 void *p=mmap(NULL,sizeof(ProbeProgress),PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);
 return p==MAP_FAILED?NULL:p;
}
