/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Windows controller. Only the monitor owns the PDH query and DXGI interfaces.
 * The producer consumes a copied configuration between messages. */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
/* Define the DXGI interface IDs here. Linking the static dxguid archive
 * makes MSYS2 libtool suppress the shared libwim build. */
#include <initguid.h>
#include <dxgi1_4.h>
#include <pdh.h>
#include <psapi.h>
#include <pdhmsg.h>
#include <stdlib.h>
#include <stdio.h>
#include <wchar.h>
#include "adaptive.h"
#include "adaptive_policy.h"

/* Integrate queue occupancy over the actual active capacity. A sleeper
 * can span many samples. Parked ranks contribute neither time nor capacity. */
struct wait_meter {
    SRWLOCK lock;
    LONGLONG last;
    double time,capacity;
    unsigned limit,waiting;
    unsigned char asleep[64];
};
static void advance_meter(struct wait_meter *m,LONGLONG now)
{
    if(m->last){
        double dt=(double)(now-m->last);
        m->time+=dt*m->waiting;
        m->capacity+=dt*m->limit;
    }
    m->last=now;
}
static void meter_event(struct wait_meter *m,unsigned rank,int state)
{
    LARGE_INTEGER now;
    AcquireSRWLockExclusive(&m->lock);
    QueryPerformanceCounter(&now);
    advance_meter(m,now.QuadPart);
    if(state<0){
        m->limit=rank>64?64:rank;
        m->waiting=0;
        for(unsigned i=0;i<m->limit;i++) m->waiting+=m->asleep[i];
    }else if(rank<64 && state!=m->asleep[rank]){
        m->asleep[rank]=(unsigned char)state;
        if(rank<m->limit){
            if(state) m->waiting++; else m->waiting--;
        }
    }
    ReleaseSRWLockExclusive(&m->lock);
}
static double meter_sample(struct wait_meter *m)
{
    LARGE_INTEGER now;
    AcquireSRWLockExclusive(&m->lock);
    QueryPerformanceCounter(&now);
    advance_meter(m,now.QuadPart);
    double result=m->capacity?100*m->time/m->capacity:0;
    m->time=m->capacity=0;
    ReleaseSRWLockExclusive(&m->lock);
    return result;
}
static ULONGLONG ticks(FILETIME f)
{
    return ((ULONGLONG)f.dwHighDateTime<<32)|f.dwLowDateTime;
}
static int cpu_baseline(void)
{
    FILETIME idle,kernel,user;
    if(!GetSystemTimes(&idle,&kernel,&user)) return -1;
    ULONGLONG old_idle=ticks(idle),old_total=ticks(kernel)+ticks(user);
    double total=0;
    int count=0;
    for(int i=0;i<3;i++){
        Sleep(50);
        if(!GetSystemTimes(&idle,&kernel,&user)) break;
        ULONGLONG all=ticks(kernel)+ticks(user),sleep=ticks(idle);
        if(all>old_total && sleep>=old_idle && sleep-old_idle<=all-old_total){
            total+=100.0*(1.0-(double)(sleep-old_idle)/(all-old_total));
            count++;
        }
        old_idle=sleep;old_total=all;
    }
    return count?(int)(total/count+0.5):-1;
}

struct tuning {
    struct wait_meter meter[3];
    SRWLOCK lock;
    HANDLE stop, thread;
    struct controller c;
    struct tune_state published;
    volatile LONG dirty, failure, decoder;
    volatile LONG64 bytes, timings[TUNE_COUNT];
    LONG pipeline;
    int cpu_only;
    LUID luid;
    int identified;
    char name[512];
    struct tuning *previous;
};
static _Thread_local struct tuning *current;
static volatile LONG sequence;
void tune_wait(struct tuning *t,enum tune_metric kind,unsigned rank,int state)
{
    if(t) meter_event(&t->meter[kind],rank,state);
    if(live_enabled && kind==ORDER_WAIT && state>=0) live_wait(kind,rank,state);
}
void tune_record(struct tuning *t,enum tune_metric kind,unsigned long long ns)
{
    if(t) InterlockedAdd64(&t->timings[kind],(LONG64)ns);
}
void tune_decode_time(unsigned long long ns)
{
    tune_record(current,DECODE_TIME,ns);
}
static int setting_int(const char *key,int def,int low,int high)
{
    const char *v=getenv(key);
    if(!v || !*v) return def;
    char *end;
    long n=strtol(v,&end,10);
    return *end || n<low || n>high ? def : (int)n;
}
#define SET(key,d,l,h) setting_int("WIMLIB_GPU_" #key,d,l,h)
/* Verification is serial at the callback boundary. Poll only on that
 * thread between batches, independently of compression control. */
static _Thread_local struct verify_policy {
    unsigned limit, target, trial_target, hot, healthy, trial, cooldown, cpu_high, ram_high;
    ULONGLONG clock, total, idle, bytes, last_bytes;
    double previous, sum;
} verifier;

static int system_times(ULONGLONG *total, ULONGLONG *idle)
{
    FILETIME i,k,u;
    if(!GetSystemTimes(&i,&k,&u))return 0;
    *total=ticks(k)+ticks(u);*idle=ticks(i);
    return 1;
}
void verify_control_begin(void)
{
    memset(&verifier,0,sizeof(verifier));
    if(!SET(VERIFY_AUTO,0,0,1) || !SET(PARALLEL_DECODE,0,0,1))return;
    if(!system_times(&verifier.total,&verifier.idle))return;
    verifier.limit=SET(DECODERS,4,1,16);
    verifier.target=verifier.limit<4?verifier.limit:4;
    verifier.cpu_high=SET(MAX_CPU,85,10,100);
    verifier.ram_high=SET(MAX_RAM,75,10,100);
    verifier.clock=GetTickCount64();
    LIVE_SET(LV_STATE,5);
}
void verify_control_end(void)
{
    verifier.target=0;
    LIVE_SET(LV_STATE,0);
}
static unsigned verify_target(void)
{
    struct verify_policy *v=&verifier;
    ULONGLONG now=GetTickCount64(),total,idle;
    if(now-v->clock<1000)return v->target;
    MEMORYSTATUSEX mem={0};mem.dwLength=sizeof(mem);
    if(!system_times(&total,&idle) || !GlobalMemoryStatusEx(&mem) ||
       total<=v->total || idle<v->idle || idle-v->idle>total-v->total){
        v->healthy=v->hot=0;
        return v->target;
    }
    double cpu=100.0*(1.0-(double)(idle-v->idle)/(total-v->total));
    double rate=(double)(v->bytes-v->last_bytes)*1000.0/(now-v->clock)/1048576;
    v->clock=now;v->last_bytes=v->bytes;v->idle=idle;v->total=total;
    int high=cpu>=v->cpu_high || mem.dwMemoryLoad>=v->ram_high;
    v->hot=high?v->hot+1:0;
    v->healthy=cpu<v->cpu_high-5 && mem.dwMemoryLoad<v->ram_high-5 && rate>0?v->healthy+1:0;
    if(v->cooldown)v->cooldown--;
    if(v->hot>=3){
        if(v->target>1)v->target--;
        v->hot=v->trial=0;v->cooldown=5;
    }else if(!high && v->trial){
        v->sum+=rate;
        if(!--v->trial){
            double gain=100*(v->sum/(3*v->previous)-1);
            LIVE_SET(LV_GAIN,(LONG64)gain);
            if(gain<2){v->target=v->trial_target;v->cooldown=5;}
            v->healthy=0;
        }
    }else if(v->healthy>=2 && v->target<v->limit && !v->cooldown){
        v->trial_target=v->target;
        v->target+=v->limit-v->target>=2?2:1;
        v->trial=3;v->sum=0;v->previous=rate;v->healthy=0;
    }
    LIVE_SET(LV_STATE,v->hot?3:v->trial?2:5);
    fwprintf(stderr,L"[verify-auto] cpu=%.2f ram=%lu MiBps=%.2f target=%u trial=%u\n",
             cpu,(unsigned long)mem.dwMemoryLoad,rate,v->target,v->trial);
    return v->target;
}
void verify_advance(unsigned long long bytes){if(verifier.target)verifier.bytes+=bytes;}
int wgpu_result_room(void)
{
    MEMORYSTATUSEX m={0};m.dwLength=sizeof(m);
    ULONGLONG need=(ULONGLONG)SET(BATCH,64,1,2048)*384*1024;
    return GlobalMemoryStatusEx(&m) && m.dwMemoryLoad<(DWORD)SET(MAX_RAM,75,10,100) &&
        m.ullAvailPhys>need+1048576ULL*SET(RESERVE_RAM,256,0,1048576);
}
unsigned tune_capacity(void)
{
    return SET(DECODERS,4,1,16);
}
unsigned tune_decoders(void)
{
    if(verifier.target)return verify_target();
    if(current) return (unsigned)InterlockedCompareExchange(&current->decoder,0,0);
    return SET(DECODERS,4,1,16);
}
static void publish(struct tuning *t)
{
    struct knobs p=t->c.now;
    AcquireSRWLockExclusive(&t->lock);
    t->published=(struct tune_state){p.workers,p.lanes,p.batch,p.pool,p.depth};
    InterlockedExchange(&t->decoder,p.decode);
    InterlockedExchange(&t->dirty,1);
    ReleaseSRWLockExclusive(&t->lock);
}
int tune_snapshot(struct tuning *t,struct tune_state *s)
{
    if(!t || !InterlockedExchange(&t->dirty,0)) return 0;
    AcquireSRWLockShared(&t->lock);
    *s=t->published;
    ReleaseSRWLockShared(&t->lock);
    return 1;
}
void tune_complete(struct tuning *t,unsigned bytes)
{
    if(t) InterlockedAdd64(&t->bytes,bytes);
}
void tune_failed(struct tuning *t)
{
    if(t) InterlockedExchange(&t->failure,1);
}

enum metric { CPU, READY, AVAILABLE, COMMIT, PAGEOUT, READS, GPU, DEDICATED,
              SHARED, READ_LATENCY, WRITE_LATENCY, DISK_QUEUE, PRIVATE_BYTES, UTILITY, DISK_IN, DISK_OUT, COUNT };
static const wchar_t *paths[]={
    L"\\Processor(_Total)\\% Processor Time",
    L"\\System\\Processor Queue Length",
    L"\\Memory\\Available MBytes",
    L"\\Memory\\% Committed Bytes In Use",
    L"\\Memory\\Pages Output/sec",
    L"\\Memory\\Page Reads/sec",
    L"\\GPU Engine(*)\\Utilization Percentage",
    L"\\GPU Adapter Memory(*)\\Dedicated Usage",
    L"\\GPU Adapter Memory(*)\\Shared Usage",
    L"\\PhysicalDisk(_Total)\\Avg. Disk sec/Read",
    L"\\PhysicalDisk(_Total)\\Avg. Disk sec/Write",
    L"\\PhysicalDisk(_Total)\\Current Disk Queue Length",
    NULL,
    L"\\Processor Information(*)\\% Processor Utility",
    L"\\PhysicalDisk(_Total)\\Disk Read Bytes/sec",
    L"\\PhysicalDisk(_Total)\\Disk Write Bytes/sec"
};
struct sensors {
    PDH_HQUERY query;
    PDH_HCOUNTER counters[COUNT];
    IDXGIAdapter3 *adapter;
    wchar_t token[64];
    unsigned char *items;
    DWORD capacity;
    double dedicated_mib;
};
static void identify(struct tuning *t,struct sensors *s)
{
    IDXGIFactory1 *factory=NULL;
    if(FAILED(CreateDXGIFactory1(&IID_IDXGIFactory1,(void **)&factory))) return;
    IDXGIAdapter1 *chosen=NULL;
    DXGI_ADAPTER_DESC1 match={0};
    unsigned count=0;
    for(UINT i=0;;i++){
        IDXGIAdapter1 *a=NULL;
        if(FAILED(factory->lpVtbl->EnumAdapters1(factory,i,&a))) break;
        DXGI_ADAPTER_DESC1 desc;
        char label[512]={0};
        if(SUCCEEDED(a->lpVtbl->GetDesc1(a,&desc)) && !(desc.Flags&DXGI_ADAPTER_FLAG_SOFTWARE)){
            WideCharToMultiByte(CP_UTF8,0,desc.Description,-1,label,sizeof(label),NULL,NULL);
            if(!t->identified && !*t->name && t->pipeline==-1){
                if(!chosen || match.DedicatedVideoMemory<desc.DedicatedVideoMemory){
                    if(chosen) chosen->lpVtbl->Release(chosen);
                    chosen=a;match=desc;count=1;continue;
                }
            }else if(t->identified ? !memcmp(&t->luid,&desc.AdapterLuid,sizeof(LUID)) :
               (*label && *t->name && (!_stricmp(label,t->name) ||
                 strstr(t->name,label) || strstr(label,t->name)))){
                count++;
                if(!chosen){chosen=a;match=desc;continue;}
            }
        }
        a->lpVtbl->Release(a);
    }
    if(count==1){
        /* MinGW may map swprintf to the legacy, unsized _swprintf. */
        int len = _snwprintf(s->token, _countof(s->token),
                             L"luid_0x%08x_0x%08x_",
                             (unsigned)match.AdapterLuid.HighPart,
                             (unsigned)match.AdapterLuid.LowPart);
        if (len < 0 || (size_t)len >= _countof(s->token))
            s->token[0] = L'\0';
        s->dedicated_mib=(double)match.DedicatedVideoMemory/1048576.0;
        chosen->lpVtbl->QueryInterface(chosen,&IID_IDXGIAdapter3,(void **)&s->adapter);
    }
    if(chosen) chosen->lpVtbl->Release(chosen);
    factory->lpVtbl->Release(factory);
}
static int valid(DWORD status)
{
    return status==PDH_CSTATUS_VALID_DATA || status==PDH_CSTATUS_NEW_DATA;
}
/* Optional x64 Windows driver API. Resolve only from the system directory.
 * If two devices have the same name, do not guess which board is active. */
struct nv_usage { unsigned gpu, memory; };
struct nv_memory { unsigned long long total, free, used; };
struct nv_reader {
    HMODULE dll;
    void *device;
    int (*finish)(void);
    int (*usage)(void *,struct nv_usage *);
    int (*memory)(void *,struct nv_memory *);
    int started;
};
static void nv_close(struct nv_reader *n)
{
    if(n->started) n->finish();
    if(n->dll) FreeLibrary(n->dll);
    memset(n,0,sizeof(*n));
}
static void nv_open(struct nv_reader *n,const char *label)
{
    if(!SET(NVML,1,0,1) || !strstr(label,"NVIDIA")) return;
    n->dll=LoadLibraryExW(L"nvml.dll",NULL,LOAD_LIBRARY_SEARCH_SYSTEM32);
    if(!n->dll){
        fwprintf(stderr,L"[adaptive] nvml=unavailable windowsError=%lu\n",GetLastError());
        return;
    }
    int (*start)(void),(*count)(unsigned *),(*device)(unsigned,void **);
    int (*name)(void *,char *,unsigned);
    /* Copy function pointers without casting via data pointers. */
#define RESOLVE(dst,symbol) do { FARPROC f=GetProcAddress(n->dll,symbol); \
    memcpy(&(dst),&f,sizeof(f)); } while(0)
    RESOLVE(start,"nvmlInit_v2");
    RESOLVE(n->finish,"nvmlShutdown");
    RESOLVE(count,"nvmlDeviceGetCount_v2");
    RESOLVE(device,"nvmlDeviceGetHandleByIndex_v2");
    RESOLVE(name,"nvmlDeviceGetName");
    RESOLVE(n->usage,"nvmlDeviceGetUtilizationRates");
    RESOLVE(n->memory,"nvmlDeviceGetMemoryInfo");
#undef RESOLVE
    unsigned devices=0, matches=0;
    if(start && n->finish && count && device && name && n->usage && !start()){
        n->started=1;
        if(!count(&devices)) for(unsigned i=0;i<devices;i++){
            void *handle=NULL;
            char model[256]={0};
            if(!device(i,&handle) && !name(handle,model,sizeof(model)) &&
               !_stricmp(model,label)){
                n->device=handle;
                matches++;
            }
        }
    }
    fwprintf(stderr,L"[adaptive] nvmlMatches=%u\n",matches);
    if(matches!=1) nv_close(n);
}

/* PDH can return uppercase hexadecimal LUID digits, and instance names
 * may contain a provider prefix. Compare the entire delimited LUID. */
static const wchar_t *adapter_instance(const wchar_t *name,const wchar_t *token)
{
    if(!*token) return NULL;
    size_t len=wcslen(token);
    for(const wchar_t *p=name;*p;p++)
        if((p==name || p[-1]==L'_') && !_wcsnicmp(p,token,len))
            return p+len;
    return NULL;
}
static int engine_index(const wchar_t *p)
{
    if(!p || _wcsnicmp(p,L"phys_",5)) return -1;
    wchar_t *end;
    p+=5;
    unsigned long phys=wcstoul(p,&end,10);
    if(end==p || phys>=4 || _wcsnicmp(end,L"_eng_",5)) return -1;
    p=end+5;
    unsigned long id=wcstoul(p,&end,10);
    if(end==p || id>=128 || (*end && *end!=L'_')) return -1;
    return (int)(phys*128+id);
}
static double counter_items(int which,const wchar_t *token,
                            PDH_FMT_COUNTERVALUE_ITEM_W *v,DWORD count,
                            unsigned *matched)
{
    double peak=-1, total[512]={0};
    *matched=0;
    for(DWORD i=0;i<count;i++){
        const wchar_t *n=v[i].szName;
        if(!n || !valid(v[i].FmtValue.CStatus)) continue;
        double x=v[i].FmtValue.doubleValue;
        if(x<0) continue;
        if(which==UTILITY){
            if(!wcsstr(n,L"Total") && x>peak) peak=x;
            continue;
        }
        const wchar_t *suffix=adapter_instance(n,token);
        if(!suffix) continue;
        if(which==GPU){
            int index=engine_index(suffix);
            if(index<0) continue;
            x=(total[index]+=x);
            if(x>100) x=100;
        }else x/=1048576.0;
        (*matched)++;
        if(x>peak) peak=x;
    }
    return peak;
}
static double metric(struct sensors *s,int which,int report)
{
    PDH_HCOUNTER h=s->counters[which];
    if(!h) return -1;
    if(which!=GPU && which!=DEDICATED && which!=SHARED && which!=UTILITY){
        PDH_FMT_COUNTERVALUE v;
        if(PdhGetFormattedCounterValue(h,PDH_FMT_DOUBLE|PDH_FMT_NOCAP100,NULL,&v) ||
           !valid(v.CStatus)) return -1;
        return v.doubleValue;
    }
    if(which!=UTILITY && !s->token[0]) return -1;
    DWORD count=0;
    PDH_STATUS rc=0;
    int filled=0;
    /* Always size with a zero-byte call. PDH does not promise a valid
     * required size after a nonzero, insufficient buffer. */
    for(int retry=0;retry<3;retry++){
        DWORD size=0;
        rc=PdhGetFormattedCounterArrayW(h,PDH_FMT_DOUBLE,&size,&count,NULL);
        if(rc!=PDH_MORE_DATA || !size || size>16*1024*1024) break;
        if(size>s->capacity){
            unsigned char *p=realloc(s->items,size);
            if(!p) return -1;
            s->items=p;s->capacity=size;
        }
        size=s->capacity;
        rc=PdhGetFormattedCounterArrayW(h,PDH_FMT_DOUBLE,&size,&count,
                                       (PDH_FMT_COUNTERVALUE_ITEM_W *)s->items);
        if(rc!=PDH_MORE_DATA){filled=!rc;break;}
    }
    unsigned matched=0;
    double value=!filled || !count || !s->items ? -1 :
        counter_items(which,s->token,(void *)s->items,count,&matched);
    if(report && which!=UTILITY)
        fwprintf(stderr,L"[adaptive] counter=%ls code=0x%08lx items=%lu matched=%u\n",
                 paths[which],(unsigned long)rc,count,matched);
    return value;
}
static ULONGLONG process_ticks(void);
static DWORD WINAPI monitor(void *arg)
{
    struct tuning *t=arg;
    struct sensors s={0};
    if(!t->cpu_only)identify(t,&s);
    struct nv_reader nv={0};
    int tried_nv=0;
    int pdh_misses=0;
    PDH_STATUS open_status=PdhOpenQueryW(NULL,0,&s.query);
    if(open_status) fwprintf(stderr,L"[adaptive] open=0x%08lx\n",(unsigned long)open_status);
    if(!open_status){
        for(int i=0;i<COUNT;i++){
            if(!paths[i] || i>=DISK_IN || (t->cpu_only && (i==GPU || i==DEDICATED || i==SHARED)))continue;
            /* Use native wildcard paths on English installations and
             * English-to-local translation when the path is localized. */
            PDH_STATUS status=PDH_CSTATUS_NO_COUNTER;
            if(i==GPU || i==DEDICATED || i==SHARED)
                status=PdhAddCounterW(s.query,paths[i],0,&s.counters[i]);
            if(status) status=PdhAddEnglishCounterW(s.query,paths[i],0,&s.counters[i]);
            if(status){
                fwprintf(stderr,L"[adaptive] add=%ls code=0x%08lx\n",paths[i],(unsigned long)status);
                s.counters[i]=NULL;
            }
        }
        PdhCollectQueryData(s.query);
    }
    fwprintf(stderr,L"[adaptive] device=%hs adapter=%ls dxgi=%d pdh=%d\n",
             t->name,s.token[0]?s.token:L"unknown",s.adapter!=NULL,s.query!=NULL);
    for(int i=0;i<3;i++) (void)meter_sample(&t->meter[i]);
    SYSTEM_INFO cores;GetSystemInfo(&cores);
    ULONGLONG prior_cpu=process_ticks();
    ULONGLONG last=GetTickCount64();
    LONG64 bytes=InterlockedCompareExchange64(&t->bytes,0,0);
    while(WaitForSingleObject(t->stop,1000)==WAIT_TIMEOUT){
        double x[COUNT];
        int report=t->c.seconds==0 || t->c.seconds==2 || t->c.seconds%30==0;
        PDH_STATUS status=s.query?PdhCollectQueryData(s.query):PDH_INVALID_HANDLE;
        if(status && report) fwprintf(stderr,L"[adaptive] collect=0x%08lx\n",(unsigned long)status);
        for(int i=0;i<COUNT;i++) x[i]=status || i>=DISK_IN?-1:metric(&s,i,report);
        const char *source=x[GPU]>=0?"PDH":"unknown";
        const char *mem_source=x[DEDICATED]>=0?"PDH":"unknown";
        if(x[GPU]<0 || x[DEDICATED]<0) pdh_misses++; else pdh_misses=0;
        if(!t->cpu_only && pdh_misses>=2 && !tried_nv){
            tried_nv=1;
            nv_open(&nv,t->name);
        }
        if(nv.device && x[GPU]<0){
            struct nv_usage usage;
            int rc=nv.usage(nv.device,&usage);
            if(!rc && usage.gpu<=100){x[GPU]=usage.gpu;source="NVML";}
            else if(report) fwprintf(stderr,L"[adaptive] nvmlUsageError=%d\n",rc);
        }
        if(nv.device && nv.memory && x[DEDICATED]<0){
            struct nv_memory m;
            if(!nv.memory(nv.device,&m) && m.total && m.used<=m.total){
                x[DEDICATED]=(double)m.used/1048576;
                s.dedicated_mib=(double)m.total/1048576;
                mem_source="NVML";
            }
        }
        PROCESS_MEMORY_COUNTERS_EX pm={0};
        pm.cb=sizeof(pm);
        if(GetProcessMemoryInfo(GetCurrentProcess(),(PROCESS_MEMORY_COUNTERS *)&pm,sizeof(pm)))
            x[PRIVATE_BYTES]=(double)pm.PrivateUsage/1048576;
        MEMORYSTATUSEX ms={0};
        ms.dwLength=sizeof(ms);
        double ram=-1;
        if(GlobalMemoryStatusEx(&ms) && ms.ullTotalPhys){
            if(x[AVAILABLE]<0) x[AVAILABLE]=(double)ms.ullAvailPhys/1048576.0;
            ram=100.0*(1.0-x[AVAILABLE]*1048576.0/ms.ullTotalPhys);
        }
        double free_video=-1, vram=-1, budget=-1,used=-1;
        /* Small firmware reservations on UMA are not a VRAM ceiling. */
        if(x[DEDICATED]>=0 && s.dedicated_mib>=512){
            vram=100*x[DEDICATED]/s.dedicated_mib;
            free_video=s.dedicated_mib-x[DEDICATED];
            if(free_video<0) free_video=0;
        }
        DXGI_QUERY_VIDEO_MEMORY_INFO info;
        if(s.adapter && SUCCEEDED(s.adapter->lpVtbl->QueryVideoMemoryInfo(
             s.adapter,0,DXGI_MEMORY_SEGMENT_GROUP_LOCAL,&info)) && info.Budget){
            budget=(double)info.Budget/1048576;
            used=(double)info.CurrentUsage/1048576;
            if(100*used/budget>vram) vram=100*used/budget;
            double head=used>=budget?0:budget-used;
            if(free_video<0 || head<free_video) free_video=head;
        }
        LONG64 next=InterlockedCompareExchange64(&t->bytes,0,0);
        ULONGLONG now=GetTickCount64();
        double rate=(double)(next-bytes)*1000.0/1048576.0/(now-last);
        double span=(double)(now-last)*1000000.0;
        bytes=next;last=now;
        double use[TUNE_COUNT];
        for(int i=0;i<TUNE_COUNT;i++)
            use[i]=100.0*InterlockedExchange64(&t->timings[i],0)/span;
        ULONGLONG cpu_ticks=process_ticks();
        double external=-1;
        if(x[CPU]>=0 && prior_cpu && cpu_ticks>=prior_cpu && span>0){
            external=x[CPU]-1e4*(cpu_ticks-prior_cpu)/(span*cores.dwNumberOfProcessors);
            if(external<0)external=0;
        }
        prior_cpu=cpu_ticks;
        struct sample sample={{x[CPU],x[GPU],ram,vram},x[AVAILABLE],free_video,
            x[PAGEOUT],x[COMMIT],rate,InterlockedExchange(&t->failure,0),
            meter_sample(&t->meter[FEED_IDLE]),meter_sample(&t->meter[PARSER_IDLE]),
            meter_sample(&t->meter[ORDER_WAIT]),use[TRANSFER]/t->c.now.lanes,use[DECODE_TIME],
            use[BUFFER_WAIT]/t->c.now.lanes,external};
        struct knobs before=t->c.now;
        const char *why=control_step(&t->c,&sample);
        struct knobs p=t->c.now;
        if(memcmp(&before,&p,sizeof(p))) publish(t);
        int probing=0;
        for(int axis=0;axis<AXES;axis++)probing|=t->c.axis[axis].trial;
        int state=t->c.contention>=3?4:probing?2:
            t->c.axis[WORKERS].cool || t->c.axis[MEMORY].cool || t->c.axis[RESULTS].cool?3:1;
        LIVE_SET(LV_STATE,state);LIVE_SET(LV_GAIN,(LONG64)t->c.gain_pct);
        fwprintf(stderr,L"[adaptive] tick=%d action=%hs MiBps=%.2f cpu=%.2f gpu=%.2f ram=%.2f vram=%.2f availableMiB=%.1f commitPct=%.2f pagesOut=%.2f pageReads=%.2f dedicatedMiB=%.1f sharedMiB=%.1f budgetMiB=%.1f processVideoMiB=%.1f privateMiB=%.1f processorQueue=%.1f peakCore=%.1f diskReadSec=%.6f diskWriteSec=%.6f diskQueue=%.2f previous=%d workers=%d lanes=%d pool=%d batch=%d decode=%d pipeline=%ld gpuSource=%hs memorySource=%hs cpuAction=%hs gpuAction=%hs decodeAction=%hs memoryAction=%hs interval=%d baseline=%d workerCost=%.3f feedIdle=%.2f parserIdle=%.2f outputWait=%.2f transferPct=%.2f decodeBusy=%.2f priorBatch=%d settling=%d trial=%d history=%d warmRequest=%d resultDepth=%d bufferWait=%.2f externalCpu=%.2f state=%d gainPct=%.2f rejected=%d bufferAction=%hs\n",
            t->c.seconds,why,rate,x[CPU],x[GPU],ram,vram,x[AVAILABLE],x[COMMIT],
            x[PAGEOUT],x[READS],x[DEDICATED],x[SHARED],budget,used,x[PRIVATE_BYTES],
            x[READY],x[UTILITY],x[READ_LATENCY],x[WRITE_LATENCY],x[DISK_QUEUE],
            before.workers,p.workers,t->cpu_only?0:p.lanes,p.pool,t->cpu_only?0:p.batch,p.decode,t->pipeline,source,mem_source,
            t->c.axis[0].reason,t->c.axis[1].reason,t->c.axis[2].reason,t->c.axis[3].reason,
            period(&t->c),t->c.cfg.baseline,t->c.cost,sample.feed_idle,sample.parser_idle,
            sample.output_wait,sample.transfer,sample.decoding,before.batch,t->c.settle,
            probing,t->c.history,t->c.cfg.warm,p.depth,sample.buffer_wait,external,
            state,t->c.gain_pct,t->c.axis[WORKERS].rejected,t->c.axis[RESULTS].reason);
    }
    nv_close(&nv);
    if(s.query) PdhCloseQuery(s.query);
    if(s.adapter) s.adapter->lpVtbl->Release(s.adapter);
    free(s.items);
    return 0;
}

struct tuning *tune_start(unsigned workers,unsigned lanes,unsigned pool,unsigned batch,
                          struct gpu_search *gpu)
{
    if(!SET(ADAPTIVE,0,0,1) || !workers || !pool)return NULL;
    if(!lanes && !SET(CPU_ADAPTIVE,0,0,1))return NULL;
    struct tuning *t=calloc(1,sizeof(*t));
    if(!t) return NULL;
    struct limits l={0};
    l.hi=lesser((int)workers,SET(MAX_THREADS,64,1,64));
    l.lo=lesser(l.hi,SET(MIN_THREADS,4,1,64));
    l.depth=SET(RESULTS,1,1,4);
    l.explore=SET(EXPLORE,0,0,1);
    l.rejected=SET(REJECTED,0,0,64);
    /* One inert lane keeps timing denominators valid. No GPU queue is
     * created or used in CPU-only mode. */
    t->cpu_only=!lanes;
    if(!lanes){lanes=batch=1;l.depth=1;strcpy(t->name,"CPU");}
    l.lanes=lanes;l.pool=pool;l.batch=batch;
    t->pipeline=InterlockedIncrement(&sequence);
    l.work=lesser(l.batch,SET(WORK,4,1,256));
    l.decode=SET(PARALLEL_DECODE,0,0,1)?SET(DECODERS,4,1,16):1;
    l.max_step=SET(MAX_STEP,8,1,8);
    l.aggression=SET(AGGRESSION,100,25,150);
    l.steady=SET(STEADY,15,2,120);
    l.mem_cool=SET(MEM_COOLDOWN,15,1,120);
    l.baseline=workers>1?cpu_baseline():-1;
    l.warm_batch=SET(WARM_BATCH,0,0,2048);
    l.high[0]=SET(MAX_CPU,85,10,100);
    l.high[1]=SET(MAX_GPU,85,10,100);
    l.high[2]=SET(MAX_RAM,75,10,100);
    l.high[3]=SET(MAX_VRAM,85,10,100);
    l.samples[0]=SET(CPU_SAMPLES,3,2,60);
    l.samples[1]=SET(GPU_SAMPLES,3,2,60);
    l.samples[2]=SET(RAM_SAMPLES,3,2,60);
    l.samples[3]=SET(VRAM_SAMPLES,3,2,60);
    l.emergency=SET(EMERGENCY_SAMPLES,2,2,60);
    l.recovery=SET(RECOVERY_SAMPLES,5,2,60);
    l.cooldown=SET(COOLDOWN,10,1,120);
    l.tune=SET(TUNE_SECONDS,10,2,10);
    l.interval=SET(MONITOR_INTERVAL,10,2,60);
    l.gain=SET(GAIN,3,0,50);
    l.reserve_ram=SET(RESERVE_RAM,0,0,1048576);
    l.reserve_vram=t->cpu_only?0:SET(RESERVE_VRAM,0,0,1048576);
    l.warm=SET(WARM,0,0,64);
    l.warm_cost=SET(WARM_COST,0,0,10000);
    MEMORYSTATUSEX ms={0};
    ms.dwLength=sizeof(ms);
    if(!GlobalMemoryStatusEx(&ms) || (int)ms.dwMemoryLoad>=l.high[RAM_LOAD]-10 ||
       ms.ullAvailPhys/1048576 < (unsigned)l.reserve_ram)
        l.warm=l.warm_batch=0;
    begin_control(&t->c,l);
    tune_wait(t,ORDER_WAIT,1,-1);
    t->identified=gpu && wgpu_adapter(gpu,&t->luid,t->name,sizeof(t->name));
    publish(t);
    t->stop=CreateEventW(NULL,TRUE,FALSE,NULL);
    if(t->stop) t->thread=CreateThread(NULL,0,monitor,t,0,NULL);
    if(!t->thread){
        if(t->stop) CloseHandle(t->stop);
        free(t);
        fwprintf(stderr,L"[adaptive] monitor unavailable; fixed settings\n");
        return NULL;
    }
    t->previous=current;
    current=t;
    return t;
}
void tune_stop(struct tuning *t)
{
    if(!t) return;
    SetEvent(t->stop);
    WaitForSingleObject(t->thread,INFINITE);
    LIVE_SET(LV_STATE,0);
    if(current==t) current=t->previous;
    CloseHandle(t->thread);
    CloseHandle(t->stop);
    free(t);
}

/* Optional, process-wide imagex observation. No adaptive controller required.
 * Only the observer owns this query. Workers never wait on PDH or on stderr. */
int live_enabled;
static volatile LONG64 totals[LV_TOTAL];
static struct wait_meter live_meters[3];
void live_wait(unsigned kind,unsigned rank,int state)
{
    if(kind<3) meter_event(&live_meters[kind],rank,state);
}
static HANDLE live_stop_event,live_thread;
static SRWLOCK live_lock=SRWLOCK_INIT;
static struct tuning device_hint;
static LONG device_revision;
void live_change(int key,long long value,int replace)
{
    if(replace && key==LV_TARGET) live_wait(PARSER_IDLE,(unsigned)value,-1);
    if(replace && key==LV_LANES) live_wait(FEED_IDLE,(unsigned)value,-1);
    if(replace) InterlockedExchange64(&totals[key],value);
    else InterlockedAdd64(&totals[key],value);
}
void live_adapter(struct gpu_search *gpu)
{
    if(!live_enabled || !gpu) return;
    AcquireSRWLockExclusive(&live_lock);
    device_hint.name[0]=0;
    device_hint.identified=wgpu_adapter(gpu,&device_hint.luid,device_hint.name,sizeof(device_hint.name));
    ++device_revision;
    ReleaseSRWLockExclusive(&live_lock);
}
static double share(double amount,double capacity)
{
    return capacity<=0 || amount<=0?0:amount>=capacity?100:100*amount/capacity;
}
static ULONGLONG process_ticks(void)
{
    FILETIME c,e,k,u;
    return GetProcessTimes(GetCurrentProcess(),&c,&e,&k,&u)?ticks(k)+ticks(u):0;
}
/* Owned by the verification dispatcher, independent of live publication
 * and the CPU decoder controller. Missing counters cannot drive a ramp. */
struct verify_meter {
    struct sensors s;
    struct nv_reader nv;
    ULONGLONG last,last_nv;
    unsigned balanced,depth,max_depth,readings,peaks,windows,saturated,cool;
    int latest;
    unsigned duty,cap,hot[3],limit[3],samples[3],healthy;
};
void verify_meter_warm(struct verify_meter *m)
{
    MEMORYSTATUSEX initial={0};initial.dwLength=sizeof(initial);
    if(m && m->max_depth>=2 && m->s.dedicated_mib>=4096 &&
       GlobalMemoryStatusEx(&initial) && initial.dwMemoryLoad<60 &&
       initial.ullAvailPhys>=(4ULL<<30))m->depth=2;
}
struct verify_meter *verify_meter_open(struct gpu_search *gpu)
{
    struct verify_meter *m=calloc(1,sizeof(*m));
    if(!m)return NULL;
    struct sensors *s=&m->s;
    struct tuning hint={0};
    hint.identified=wgpu_adapter(gpu,&hint.luid,hint.name,sizeof(hint.name));
    identify(&hint,s);
    nv_open(&m->nv,hint.name);
    m->latest=-1;
    m->depth=1;
    m->max_depth=SET(VERIFY_QUEUES,8,1,8);
    if(SET(VERIFY_WARM,0,0,1))verify_meter_warm(m);
    m->balanced=SET(VERIFY_BALANCED,1,0,1);
    m->limit[0]=SET(MAX_GPU,85,10,100);
    m->limit[1]=SET(MAX_RAM,75,10,100);
    m->limit[2]=SET(MAX_VRAM,85,10,100);
    m->samples[0]=SET(GPU_SAMPLES,3,2,60);
    m->samples[1]=SET(RAM_SAMPLES,3,2,60);
    m->samples[2]=SET(VRAM_SAMPLES,3,2,60);
    m->cap=SET(VERIFY_DUTY,70,10,90);
    if(m->cap>m->limit[0])m->cap=m->limit[0];
    m->duty=m->cap<60?m->cap:60;
    if(!PdhOpenQueryW(NULL,0,&s->query)){
        int keys[]={GPU,DEDICATED};
        for(unsigned j=0;j<2;j++){
            int i=keys[j];
            if(PdhAddCounterW(s->query,paths[i],0,&s->counters[i]) &&
               PdhAddEnglishCounterW(s->query,paths[i],0,&s->counters[i]))
                s->counters[i]=NULL;
        }
        PdhCollectQueryData(s->query);
    }
    m->last=GetTickCount64();
    return m;
}
static void verify_adjust(struct verify_meter *m,double load[3])
{
    int down=m->saturated,healthy=load[0]>=0 && load[1]>=0 && !m->windows && !m->saturated;
    m->saturated=0;
    if(m->cool){m->cool--;healthy=0;}
    for(unsigned i=0;i<3;i++){
        m->hot[i]=load[i]>=m->limit[i]?m->hot[i]+1:0;
        if(load[i]>=m->limit[i]-5)healthy=0;
        if(m->hot[i]>=m->samples[i])down=1;
    }
    m->healthy=healthy?m->healthy+1:0;
    if(down){
        m->healthy=0;m->cool=3;
        if(m->depth>1)m->depth/=2;
        m->duty=m->duty>20?m->duty-10:10;
        memset(m->hot,0,sizeof(m->hot));
    }else if(m->healthy>=2){
        if(m->depth && m->depth*2<=m->max_depth)m->depth*=2;
        m->duty=m->duty+5<m->cap?m->duty+5:m->cap;
        m->healthy=0;
    }
}
unsigned verify_meter_depth(struct verify_meter *m){return m?m->depth:1;}
/* Re-evaluate the latest eight readings on every sample so a sustained
 * spike spanning two fixed windows is visible. Rearm on fresh data. */
static int high_four(unsigned bits)
{
    bits&=15;
    return bits==7 || bits==11 || bits==13 || bits==14 || bits==15;
}
static void verification_peak(struct verify_meter *m,int reading)
{
    m->latest=reading;
    if(reading<0){m->peaks=m->readings=m->windows=0;return;}
    m->peaks=((m->peaks<<1)|(reading>=95))&255;
    if(m->readings<8)m->readings++;
    m->windows=m->readings>=4 && high_four(m->peaks);
    /* Balanced reacts to five consecutive half-second peaks, while
     * still filtering isolated bursts and intermittent short spikes. */
    if((m->balanced && m->readings>=5 && (m->peaks&31)==31) ||
       (m->readings==8 && m->windows && high_four(m->peaks>>4))){
        m->saturated=1;m->readings=m->windows=m->peaks=0;
    }
}
unsigned verify_meter_duty(struct verify_meter *m)
{
    if(!m)return 40;
    ULONGLONG now=GetTickCount64();
    if(m->nv.device && now-m->last_nv>=500){
        struct nv_usage u;
        if(now-m->last_nv>1500)m->windows=m->peaks=m->readings=0;
        m->last_nv=now;
        verification_peak(m,!m->nv.usage(m->nv.device,&u) && u.gpu<=100?(int)u.gpu:-1);
    }
    if(now-m->last<1000)return m->duty;
    if(now-m->last>2500){m->healthy=0;memset(m->hot,0,sizeof(m->hot));}
    m->last=now;
    struct sensors *s=&m->s;
    MEMORYSTATUSEX mem={0};mem.dwLength=sizeof(mem);
    int ok=s->query && !PdhCollectQueryData(s->query);
    double used=ok?metric(s,DEDICATED,0):-1;
    double load[]={ok?metric(s,GPU,0):-1,GlobalMemoryStatusEx(&mem)?(double)mem.dwMemoryLoad:-1,
        used>=0 && s->dedicated_mib>=512?share(used,s->dedicated_mib):-1};
    if(s->adapter){
        DXGI_QUERY_VIDEO_MEMORY_INFO info;
        if(SUCCEEDED(s->adapter->lpVtbl->QueryVideoMemoryInfo(s->adapter,0,
           DXGI_MEMORY_SEGMENT_GROUP_LOCAL,&info)) && info.Budget){
            double pct=share((double)info.CurrentUsage,(double)info.Budget);
            if(pct>load[2])load[2]=pct;
        }
    }
    if(load[0]<0 && m->latest>=0)load[0]=m->latest;
    int peak=m->saturated;
    verify_adjust(m,load);
    fwprintf(stderr,L"[resident-control] gpu=%.1f ram=%.1f vram=%.1f duty=%u depth=%u nvml=%d saturated=%d recentMask=%u samples=%u cooldown=%u\n",
        load[0],load[1],load[2],m->duty,m->depth,m->latest,peak,m->peaks,m->readings,m->cool);
    return m->duty;
}
void verify_meter_close(struct verify_meter *m)
{
    if(!m)return;
    nv_close(&m->nv);
    if(m->s.query)PdhCloseQuery(m->s.query);
    if(m->s.adapter)m->s.adapter->lpVtbl->Release(m->s.adapter);
    free(m->s.items);free(m);
}

static DWORD WINAPI live_main(void *unused)
{
    (void)unused;
    struct sensors s={0};
    LONG version=-1;
    LONG64 prev[LV_TOTAL]={0};
    ULONGLONG last=GetTickCount64(),cpu0=process_ticks();
    SYSTEM_INFO system_info;
    GetSystemInfo(&system_info);
    unsigned cores=system_info.dwNumberOfProcessors;
    if(!PdhOpenQueryW(NULL,0,&s.query)){
        int wanted[]={CPU,GPU,DEDICATED,DISK_IN,DISK_OUT};
        for(unsigned j=0;j<_countof(wanted);j++){
            int i=wanted[j];
            if(PdhAddCounterW(s.query,paths[i],0,&s.counters[i]) &&
               PdhAddEnglishCounterW(s.query,paths[i],0,&s.counters[i]))
                s.counters[i]=NULL;
        }
        PdhCollectQueryData(s.query);
    }
    for(;;){
        struct tuning hint={0};
        AcquireSRWLockShared(&live_lock);
        LONG revision=device_revision;
        hint.pipeline=-1;
        hint.identified=device_hint.identified;
        hint.luid=device_hint.luid;
        memcpy(hint.name,device_hint.name,sizeof(hint.name));
        ReleaseSRWLockShared(&live_lock);
        if(version!=revision){
            if(s.adapter) s.adapter->lpVtbl->Release(s.adapter);
            s.adapter=NULL;s.token[0]=0;s.dedicated_mib=0;
            identify(&hint,&s);
            version=revision;
            fwprintf(stderr,L"[live-device] adapter=%ls dedicatedMiB=%.0f\n",s.token,s.dedicated_mib);
        }
        int stop=WaitForSingleObject(live_stop_event,1000)!=WAIT_TIMEOUT;
        ULONGLONG now=GetTickCount64(),cpu1=process_ticks();
        double dt=now>last?(now-last)/1000.0:0.001;
        LONG64 v[LV_TOTAL],d[LV_TOTAL];
        for(int i=0;i<LV_TOTAL;i++){
            v[i]=InterlockedCompareExchange64(&totals[i],0,0);
            d[i]=v[i]-prev[i];prev[i]=v[i];
        }
        MEMORYSTATUSEX mem={0};mem.dwLength=sizeof(mem);
        PROCESS_MEMORY_COUNTERS_EX pm={0};pm.cb=sizeof(pm);
        double ram=GlobalMemoryStatusEx(&mem)?(double)mem.dwMemoryLoad:-1;
        double priv=GetProcessMemoryInfo(GetCurrentProcess(),(PROCESS_MEMORY_COUNTERS *)&pm,sizeof(pm))?
            pm.PrivateUsage/1048576.0:-1;
        int ok=s.query && !PdhCollectQueryData(s.query);
        double cpu=ok?metric(&s,CPU,0):-1,gpu=ok?metric(&s,GPU,0):-1;
        double read=ok?metric(&s,DISK_IN,0):-1,write=ok?metric(&s,DISK_OUT,0):-1;
        double used=ok?metric(&s,DEDICATED,0):-1;
        double ns=dt*1e9, scale=dt*1048576, capacity=ns*v[LV_WORKERS];
        double pressure=used>=0 && s.dedicated_mib>=512?share(used,s.dedicated_mib):-1;
        if(s.adapter){
            DXGI_QUERY_VIDEO_MEMORY_INFO info;
            if(SUCCEEDED(s.adapter->lpVtbl->QueryVideoMemoryInfo(
                s.adapter,0,DXGI_MEMORY_SEGMENT_GROUP_LOCAL,&info)) && info.Budget){
                double budget_pct=share((double)info.CurrentUsage,(double)info.Budget);
                if(budget_pct>pressure)pressure=budget_pct;
            }
        }
        double proc=cpu0 && cpu1>=cpu0?share(cpu1-cpu0,dt*1e7*cores):-1;
        fwprintf(stderr,L"[live] ms=%llu final=%d cpu=%.2f gpu=%.2f ram=%.2f vram=%.2f privateMiB=%.2f processCpu=%.2f read=%.2f write=%.2f workers=%lld allocated=%lld active=%lld lanes=%lld batch=%lld decode=%lld cpuQueue=%lld gpuQueue=%lld chunks=%lld assisted=%lld cpuOnly=%lld fallback=%lld fallbackPct=%.2f chunksSec=%.2f compress=%.2f decompress=%.2f verify=%.2f upload=%.2f download=%.2f workerUse=%.2f workerIdle=%.2f parserBusy=%.2f parserIdle=%.2f feedIdle=%.2f outputWait=%.2f waitGpu=%.2f held=%.2f MiBps=%.2f decodedBytes=%lld verifiedBytes=%lld completedBytes=%lld resultDepth=%lld resultFree=%lld resultUsed=%lld bufferWaitMs=%.2f inFlight=%lld batchesSec=%.2f latencyUs=%.2f jobsSec=%.2f decoderActive=%lld decoderUse=%.2f verifyQueue=%lld externalCpu=%.2f controller=%lld gainPct=%lld gpuDecodeMs=%.3f gpuHashMs=%.3f gpuTransferMs=%.3f concurrentCPU=%.2f residentQueue=%lld duty=%lld wimReaders=%lld wimResources=%lld fsReaders=%lld bufferedKiB=%lld bufferMiB=%lld capacityStops=%lld fsFiles=%lld applyJobs=%lld writeJobs=%lld\n",
            now,stop,cpu,gpu,ram,pressure,
            priv,proc,read<0?-1:read/1048576,write<0?-1:write/1048576,
            v[LV_TARGET],v[LV_WORKERS],v[LV_ACTIVE],v[LV_LANES],v[LV_BATCH],v[LV_DEC],
            v[LV_CPUQ],v[LV_GPUQ],v[LV_CHUNKS],v[LV_ASSIST],v[LV_CHUNKS]-v[LV_ASSIST],
            v[LV_FALLBACK],share(v[LV_FALLBACK],v[LV_ASSIST]+v[LV_FALLBACK]),
            d[LV_CHUNKS]/dt,d[LV_BYTES]/scale,d[LV_DECODE]/scale,d[LV_VERIFY]/scale,
            d[LV_UPLOAD]/scale,d[LV_DOWNLOAD]/scale,share(d[LV_BUSY],capacity),
            capacity?100-share(d[LV_BUSY],capacity):0,share(d[LV_PARSE],capacity),
            meter_sample(&live_meters[PARSER_IDLE]),meter_sample(&live_meters[FEED_IDLE]),
            meter_sample(&live_meters[ORDER_WAIT]),
            share(d[LV_WAIT],ns*v[LV_LANES]),share(d[LV_HELD],ns*v[LV_LANES]),
            d[LV_DONE]/scale,v[LV_DECODE],v[LV_VERIFY],v[LV_DONE],
            v[LV_DEPTH],v[LV_SLOTS]>v[LV_OCCUPIED]+v[LV_FLIGHT]?v[LV_SLOTS]-v[LV_OCCUPIED]-v[LV_FLIGHT]:0,
            v[LV_OCCUPIED],d[LV_HELD]/1e6,v[LV_FLIGHT],d[LV_BATCHES]/dt,
            d[LV_JOBS]>0?d[LV_LATENCY]/(1000.0*d[LV_JOBS]):0,d[LV_JOBS]/dt,
            v[LV_DEC_ACTIVE],share(d[LV_DEC_NS],ns*v[LV_DEC]),v[LV_VERIFY_Q],
            cpu<0 || proc<0?-1:cpu>proc?cpu-proc:0,v[LV_STATE],v[LV_GAIN],
            d[LV_VDEC]/1e6,d[LV_VHASH]/1e6,d[LV_VCOPY]/1e6,d[LV_VCPU]/scale,
            v[LV_VQUEUE],v[LV_DUTY],v[LV_WIM_READERS],v[LV_WIM_DONE],v[LV_FS_DEPTH],
            v[LV_FS_BYTES]/1024,v[LV_FS_LIMIT],v[LV_FS_BLOCKED],v[LV_FS_FILES],v[LV_APPLY_JOBS],v[LV_WRITE_JOBS]);
        fflush(stderr);
        last=now;cpu0=cpu1;
        if(stop)break;
    }
    if(s.query) PdhCloseQuery(s.query);
    if(s.adapter)s.adapter->lpVtbl->Release(s.adapter);
    free(s.items);
    return 0;
}
void live_start(void)
{
    if(live_enabled || !SET(LIVE,0,0,1))return;
    memset((void *)totals,0,sizeof(totals));
    memset(&device_hint,0,sizeof(device_hint));
    memset(live_meters,0,sizeof(live_meters));
    live_wait(ORDER_WAIT,1,-1);
    live_stop_event=CreateEventW(NULL,TRUE,FALSE,NULL);
    if(!live_stop_event)return;
    live_thread=CreateThread(NULL,0,live_main,NULL,0,NULL);
    if(!live_thread){CloseHandle(live_stop_event);return;}
    live_enabled=1;
}
void live_stop(void)
{
    if(!live_enabled)return;
    SetEvent(live_stop_event);
    WaitForSingleObject(live_thread,INFINITE);
    CloseHandle(live_thread);CloseHandle(live_stop_event);
    live_enabled=0;
}
