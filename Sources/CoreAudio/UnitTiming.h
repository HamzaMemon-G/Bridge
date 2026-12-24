// Included by units.c. All rings belong to Main. The control thread publishes
// one complete request per stage through a single-producer, single-consumer
// mailbox. The render callback never waits, calls AudioUnitGetProperty or allocates.
typedef struct {
 unsigned target, pad[16];
} TimingPlan;
typedef struct {
 unsigned mask, rate, capacity;
 TimingPlan request;
 atomic_uint pending, applied, revisions;
} TimingGroup;
typedef struct {
 TimingGroup *group;
 float *dry, *wet;
 unsigned pos, target, pad, oldTarget, oldPad;
} TimingLine;
static TimingGroup stages[2];
static TimingLine lines[16];
_Static_assert(ATOMIC_INT_LOCK_FREE==2, "timing handoff must be lock free");

static void clearTiming(void){
 for(unsigned i=0;i<16;i++){
  free(lines[i].dry);free(lines[i].wet);
  lines[i]=(TimingLine){0};
 }
 for(unsigned j=0;j<2;j++){
  TimingGroup *g=&stages[j];
  g->mask=0;g->capacity=0;g->rate=0;
  g->pending=0;g->applied=0;g->revisions=0;
 }
}

static float *makeHistory(unsigned capacity){
 float *p=calloc((size_t)capacity+1,2*sizeof(float));
 // Fault in every page before Core Audio starts.
 if(p){
  for(unsigned j=0;j<=capacity;j+=512)((volatile float *)p)[j*2]=0;
  ((volatile float *)p)[capacity*2+1]=0;
 }
 return p;
}

// The strip order always starts at Stereo 1. The bus stage starts at A1.
int unit_follow(unsigned stage, unsigned mask, unsigned rate, unsigned span){
 if(stage>1 || rate<8000 || rate>96000 || !span || span>192000)return -50;
 unsigned allowed=stage==0?0x1c1f:0xe3e0;
 if((mask & ~allowed)||!(mask & (stage==0?1:32)))return -50;
 TimingGroup *g=stages+stage;
 if(g->mask)return -50;
 unsigned target=0,effects=0;
 for(unsigned i=0;i<16;i++)if(mask&(1u<<i)){
  Slot *s=slots+i;
  if(s->dryLine||s->padLine||lines[i].group)return -50;
  if(!s->au)continue;
  if(s->hz!=rate||!isfinite(s->latency)||s->latency<0||s->latency>2)return -50;
  unsigned own=(unsigned)round(s->latency*rate);
  if(own>target)target=own;
  effects++;
 }
 if(!effects)return -50;
 g->capacity=span>rate*2?rate*2:span;
 if(g->capacity<target)g->capacity=target;
 g->rate=rate;g->mask=mask;g->applied=target;
 for(unsigned i=0;i<16;i++)if(mask&(1u<<i)){
  Slot *s=slots+i;
  TimingLine *line=lines+i;
  line->group=g;
  line->dry=makeHistory(g->capacity);
  if(s->au)line->wet=makeHistory(g->capacity);
  if(!line->dry||(s->au&&!line->wet))return -108;
  line->target=line->oldTarget=target;
  line->pad=line->oldPad=target-(unsigned)round(s->latency*rate);
 }
 return 0;
}
unsigned unit_group_frames(unsigned stage){
 return stage<2?atomic_load_explicit(&stages[stage].applied,memory_order_relaxed):0;
}
unsigned unit_group_updates(unsigned stage){
 return stage<2?atomic_load_explicit(&stages[stage].revisions,memory_order_relaxed):0;
}
// Only called from the control thread. Ignore units that do not publish the
// latency property. Reject an entire change if one member cannot be aligned.
int unit_refresh(unsigned stage){
 if(stage>1)return -50;
 TimingGroup *g=stages+stage;
 if(!g->mask||atomic_load_explicit(&g->pending,memory_order_acquire))return 0;
 double next[16]={0};
 TimingPlan plan={0};
 int changed=0;
 for(unsigned i=0;i<16;i++)if((g->mask&(1u<<i))&&slots[i].au){
  Slot *s=slots+i;
  UInt32 bytes=sizeof(double);
  double value=0;
  OSStatus result=AudioUnitGetProperty(s->au,kAudioUnitProperty_Latency,kAudioUnitScope_Global,0,&value,&bytes);
  if(result==kAudioUnitErr_InvalidProperty)value=s->latency;
  else if(result||bytes!=sizeof(double))return -70004;
  if(!isfinite(value)||value<0||value>2||round(value*g->rate)>g->capacity)return -70003;
  next[i]=value;
  unsigned own=(unsigned)round(value*g->rate);
  if(own>plan.target)plan.target=own;
  if(own!=(unsigned)round(s->latency*g->rate))changed=1;
 }
 if(!changed)return 0;
 for(unsigned i=0;i<16;i++)if(g->mask&(1u<<i)){
  slots[i].latency=next[i];
  plan.pad[i]=plan.target-(unsigned)round(next[i]*g->rate);
 }
 g->request=plan;
 atomic_store_explicit(&g->pending,1,memory_order_release);
 return 1;
}

static void beginStage(TimingGroup *g){
 if(!atomic_load_explicit(&g->pending,memory_order_acquire))return;
 for(unsigned i=0;i<16;i++)if(g->mask&(1u<<i)){
  lines[i].target=g->request.target;
  lines[i].pad=g->request.pad[i];
 }
 atomic_store_explicit(&g->applied,g->request.target,memory_order_relaxed);
 atomic_fetch_add_explicit(&g->revisions,1,memory_order_relaxed);
 atomic_store_explicit(&g->pending,0,memory_order_release);
}
static inline unsigned tap(unsigned pos,unsigned delay,unsigned length){
 return 2*(pos>=delay?pos-delay:pos+length-delay);
}
// The dry path sees the stage delay. The effect already supplies its own
// latency, so its wet path gets only the difference. Maintain history even
// at zero delay to follow later changes without pausing the session.
static void followRender(uintptr_t i,float *buf,unsigned n){
 TimingLine *l=lines+i;
 Slot *s=slots+i;
 if(i==0||i==5)beginStage(l->group);
 const unsigned length=l->group->capacity+1;
 const int active=s->au&&!s->error;
 const float mix=active?s->mix:0;
 const unsigned fade=(l->oldTarget==l->target && l->oldPad==l->pad)?0:(n<64?n:64);
 unsigned pos=l->pos;
 for(unsigned j=0;j<n;j++){
  const unsigned dry=tap(pos,l->target,length),wet=tap(pos,l->pad,length);
  l->dry[2*pos]=buf[2*j];l->dry[2*pos+1]=buf[2*j+1];
  if(active){l->wet[2*pos]=s->left[j];l->wet[2*pos+1]=s->right[j];}
  for(unsigned c=0;c<2;c++){
   float x=l->dry[dry+c];
   if(mix>0)x=(1-mix)*x+mix*l->wet[wet+c];
   if(j<fade){
    float y=l->dry[tap(pos,l->oldTarget,length)+c];
    if(mix>0)y=(1-mix)*y+mix*l->wet[tap(pos,l->oldPad,length)+c];
    x=y+(x-y)*((j+1.f)/fade);
   }
   buf[2*j+c]=x;
  }
  if(++pos==length)pos=0;
 }
 l->oldTarget=l->target;l->oldPad=l->pad;l->pos=pos;
}
