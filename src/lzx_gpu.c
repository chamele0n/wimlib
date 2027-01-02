/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Experimental Windows LZX accelerator, v7. Device work is independent
 * per 32 KiB chunk. One shared context/program; one to three slots per worker.
 */
#define WIN32_LEAN_AND_MEAN
#define CL_TARGET_OPENCL_VERSION 120
#include <windows.h>
#if defined(__SSE2__) || defined(_M_X64)
#include <emmintrin.h>
#endif
#include "gpu_io.h"
#include "adaptive.h"
#include <CL/cl_function_types.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lzx_gpu.h"

#define CAP 32768
#define PREFIX 1284u
#define API(X) \
 X(clGetPlatformIDs) X(clGetDeviceIDs) X(clGetDeviceInfo) \
 X(clCreateContext) X(clCreateCommandQueue) X(clCreateProgramWithSource) \
 X(clBuildProgram) X(clGetProgramBuildInfo) X(clCreateKernel) \
 X(clCreateBuffer) X(clSetKernelArg) X(clEnqueueWriteBuffer) \
 X(clEnqueueNDRangeKernel) X(clEnqueueReadBuffer) X(clReleaseMemObject) \
 X(clReleaseKernel) X(clReleaseProgram) X(clReleaseCommandQueue) X(clReleaseContext) \
 X(clWaitForEvents) X(clReleaseEvent) X(clFlush) X(clFinish) \
 X(clEnqueueMapBuffer) X(clEnqueueUnmapMemObject) X(clGetEventProfilingInfo)

struct runtime {
    HMODULE dll;
#define FIELD(f) f##_fn f;
    API(FIELD)
#undef FIELD
    cl_context ctx;
    cl_program prog;
    cl_device_id device;
    unsigned refs;
    cl_ulong total, max_alloc, reserved;
};

struct slot {
    void *cuda;
    int pending;
    cl_command_queue queue;
    cl_mem in, links, out, upload, download;
    cl_event ev[4];
    unsigned char *host;
    unsigned char *matches;
    unsigned count;
};

struct gpu_search {
    HMODULE plugin;
    int (*submit)(void *,unsigned,unsigned,unsigned,unsigned,unsigned,unsigned);
    int (*cuda_wait)(void *);
    int (*links)(void *,unsigned,unsigned,unsigned short *);
    void (*close_lane)(void *);
    struct runtime *rt;
    cl_kernel kernel, build;
    struct slot slots[WGPU_MAX_SLOTS];
    unsigned nslots, use_alloc;
    cl_ulong reserved, nanos[4], prep, wait, validate, timed;
    int profile, check_links, checked;
    unsigned worker;
    unsigned batch, selected, index, depth;
    unsigned long long chunks, batches;
    int failed, picked, full;
    cl_uint score, sparse, stride, options;
    unsigned width, tile_now, threshold;
    cl_ulong tile_chunks, compact_chunks;
    int consumer, bound, quality;
    unsigned char *expanded; /* Parser-private tile offsets. */
    cl_ulong uploaded, downloaded, candidates;
};
static SRWLOCK rt_lock = SRWLOCK_INIT;
static struct runtime *shared;
static volatile LONG next_worker;
static _Thread_local int creating_consumer;
void wgpu_consumer_mode(int enable) { creating_consumer=enable; }

static int cl_failed(unsigned worker,const char *op,cl_int code)
{
    if(code==CL_SUCCESS) return 0;
    fwprintf(stderr,L"[wim-gpu] worker=%u OpenCL op=%hs code=%d\n",worker,op,(int)code);
    return 1;
}

static void host_error(unsigned worker,const char *op,unsigned long error)
{
    fwprintf(stderr,L"[wim-gpu] worker=%u host op=%hs status=%lu\n",worker,op,error);
}

void wgpu_report(struct gpu_search *g,unsigned worker,unsigned long long eligible)
{
    if(!worker) return;
    unsigned long long gpu=g ? g->chunks : 0;
    fwprintf(stderr,L"[wim-gpu] v7 worker=%u eligible=%llu gpu=%llu cpu=%llu failed=%d\n",
        worker,eligible,gpu,eligible-gpu,!g || g->failed);
}

static const char kernel_src[] =
"// Four independent shards cover the original 14-bit hash space.\n"
"// Stripe-local linked lists may be unordered. Select the largest earlier\n"
"// offset, then restore the largest position as the next stripe's head.\n"
"__kernel void build_links(__global const uchar *buf, __global ushort *links, __global uint *out, uint sparse) {\n"
"    __local uint heads[4096];\n"
"    __local uint chain[128];\n"
"    uint group=get_group_id(0), b=group/4, shard=group&3, lane=get_local_id(0);\n"
"    __global const uchar *s=buf+b*32772u;\n"
"    __global ushort *dst=links+b*32768u;\n"
"    uint n=*(__global const uint *)(s+32768) & 65535u;\n"
"    if(sparse && !lane && !shard) out[b*257u]=0;\n"
"    if (!n) return;\n"
"    for (uint j=lane; j<4096; j+=128) heads[j]=0;\n"
"    barrier(CLK_LOCAL_MEM_FENCE);\n"
"    for (uint base=0;base<n;base+=128) {\n"
"        uint i=base+lane, key=0, valid=i+2<n;\n"
"        if(valid) {\n"
"            uint v=(uint)s[i]|((uint)s[i+1]<<8)|((uint)s[i+2]<<16);\n"
"            key=(v*2654435761u)>>18;\n"
"        } else if(i<n && shard==0) dst[i]=0;\n"
"        uint mine=valid && (key>>12)==shard;\n"
"        key &= 4095u;\n"
"        // Collapse interiors of identical-byte runs. Their predecessor is\n"
"        // the preceding byte. The first and last still update the bucket.\n"
"        uint adjacent=mine && i>0 && s[i-1]==s[i] && s[i]==s[i+1] && s[i]==s[i+2];\n"
"        uint skip=adjacent && i+3<n && s[i]==s[i+3];\n"
"        uint active=mine && !skip;\n"
"        if(active) chain[lane]=atomic_xchg((volatile __local uint *)&heads[key],i+1);\n"
"        barrier(CLK_LOCAL_MEM_FENCE);\n"
"        uint top=0, largest=0, prior=0;\n"
"        if(active) {\n"
"            top=heads[key];\n"
"            uint cur=top;\n"
"            while(cur>base) {\n"
"                largest=max(largest,cur);\n"
"                if(cur<=i) prior=max(prior,cur);\n"
"                cur=chain[cur-1-base];\n"
"            }\n"
"            prior=max(prior,cur);\n"
"        }\n"
"        if(mine) dst[i]=(ushort)(adjacent ? i : prior);\n"
"        barrier(CLK_LOCAL_MEM_FENCE);\n"
"        if(active && top==i+1) heads[key]=largest;\n"
"        barrier(CLK_LOCAL_MEM_FENCE);\n"
"    }\n"
"}\n"
"__kernel void search_lzx(__global const uchar *buf, __global const ushort *links,\n"
"                         __global uchar *out, uint depth, uint score, uint sparse, uint flags) {\n"
"    uint gid=get_global_id(0), b=gid>>15, i=gid&32767u;\n"
"    __global const uchar *s=buf+b*32772u;\n"
"    __global const ushort *prev=links+b*32768u;\n"
"    uint n=*(__global const uint *)(s+32768) & 65535u;\n"
"    __local uint hits;\n"
"    uint lane=get_local_id(0), width=get_local_size(0);\n"
"    if(flags & 32u) {\n"
"        uint meta=*(__global const uint *)(s+32768);\n"
"        out+=((meta>>16)&32767u)*32768u;\n"
"        flags=(meta>>31) ? 18u : 8u;\n"
"        b=0;\n"
"    }\n"
"    if(!lane) hits=0;\n"
"    barrier(CLK_LOCAL_MEM_FENCE);\n"
"    uint cap=i<n ? min(257u,n-i) : 0, best=2, pos=cap>=3 ? prev[i] : 0;\n"
"    // A tile with a verified 128-byte predecessor can offer one anchor.\n"
"    // Optional heuristic: earlier matches may cover the anchor itself.\n"
"    __local uint covered;\n"
"    if((flags & 1u) && width==128u) {\n"
"        if(!lane) {\n"
"            uint j=pos-1, len=0;\n"
"            if(pos && j<i && cap>=128u)\n"
"                while(len<128u && s[i+len]==s[j+len]) len++;\n"
"            covered=(len==128u);\n"
"        }\n"
"        barrier(CLK_LOCAL_MEM_FENCE);\n"
"        if(covered && lane) pos=0;\n"
"    }\n"
"    uint distance=0, gain=0, winner=0, nearest=0;\n"
"    for(uint k=0; pos && k<depth; k++) {\n"
"        uint j=pos-1; if(j>=i) break;\n"
"        if(cap>best && s[j+best]==s[i+best]) {\n"
"            uint len=0; while(len<cap && s[i+len]==s[j+len]) len++;\n"
"            if(len>best) {\n"
"                // Estimate literal savings against a token and distance cost.\n"
"                // Chains go nearest first, so shorter later hits cannot win.\n"
"                uint cost=10u+(32u-clz(i-j));\n"
"                uint value=score ? 8u*len-min(8u*len,cost) : len;\n"
"                if(flags & 128u) {\n"
"                    uint bits=cost+(len>8u ? 4u : 0u);\n"
"                    value=8u*len-min(8u*len,bits)+(i-j<=16u ? 3u : 0u);\n"
"                }\n"
"                if(!nearest) nearest=i-j;\n"
"                if(flags & 4u) value=len;\n"
"                best=len;\n"
"                if(value>gain) { gain=value; winner=len; distance=i-j; }\n"
"                if(len==cap) break;\n"
"            }\n"
"        }\n"
"        pos=prev[j];\n"
"    }\n"
"    // Shortest path over literal and candidate edges inside a tile.\n"
"    // Use estimated token costs. The host still solves the LZX block.\n"
"    __local uint lengths[256], price[256], path[257];\n"
"    if(flags & 2u) {\n"
"        lengths[lane]=min(winner,width-lane);\n"
"        price[lane]=distance ? 10u+32u-clz(distance) : 0;\n"
"        barrier(CLK_LOCAL_MEM_FENCE);\n"
"        if(!lane) {\n"
"            path[width]=0;\n"
"            for(int t=(int)width-1;t>=0;t--) {\n"
"                uint l=lengths[t], cost=8u+path[t+1];\n"
"                if(l>=3u && price[t]+path[t+l]<cost) cost=price[t]+path[t+l];\n"
"                else lengths[t]=0;\n"
"                path[t]=cost;\n"
"            }\n"
"            uint next=0;\n"
"            for(uint t=0;t<width;t++) {\n"
"                if(t<next) lengths[t]=0;\n"
"                else next=t+max(1u,lengths[t]);\n"
"            }\n"
"        }\n"
"        barrier(CLK_LOCAL_MEM_FENCE);\n"
"        // Retain long or cheap alternatives for the host parser in ranked mode.\n"
"        if(!lengths[lane] && !((flags&128u) && (winner>=8u || distance<=64u))) distance=0;\n"
"    }\n"
"    // Compact output does not need the tile hit count or rank.\n"
"    if(flags & 8u) {\n"
"        __global ushort *plane=(__global ushort *)out;\n"
"        if(flags & 64u) {\n"
"            // Each group of sixteen offsets fits in fifteen words.\n"
"            lengths[lane]=distance;\n"
"            barrier(CLK_LOCAL_MEM_FENCE);\n"
"            uint k=lane&15u;\n"
"            if(k<15u) plane[b*30720u+(i>>4)*15u+k]=(ushort)(distance|(((lengths[lane|15u]>>k)&1u)<<15));\n"
"        } else {\n"
"            plane+=b*((flags & 4u)?65536u:32768u);\n"
"            plane[i]=(ushort)distance;\n"
"            if(flags & 4u) plane[32768u+i]=(ushort)(distance && nearest<distance ? nearest : 0u);\n"
"        }\n"
"        return;\n"
"    }\n"
"    // Reserve one contiguous range per nonempty group in a short list.\n"
"    __local uint first;\n"
"    uint rank=distance ? atomic_inc((volatile __local uint *)&hits) : 0;\n"
"    barrier(CLK_LOCAL_MEM_FENCE);\n"
"    // Tile parse never overlaps matches within a tile. At least 3 bytes\n"
"    // per selected start, so all triples plus the count fit in the tile.\n"
"    if(flags & 16u) {\n"
"        __global uchar *tile=out+b*32768u+(i-lane);\n"
"        if(!lane) tile[0]=(uchar)hits;\n"
"        if(distance && rank<width/3u) {\n"
"            tile[1+rank*3]=(uchar)lane;\n"
"            tile[2+rank*3]=(uchar)distance;\n"
"            tile[3+rank*3]=(uchar)(distance>>8);\n"
"        }\n"
"        return;\n"
"    }\n"
"    if(sparse) {\n"
"        __global uint *list=(__global uint *)out+b*257u;\n"
"        if(!lane) first=hits ? atomic_add((volatile __global uint *)list,hits) : 0;\n"
"        barrier(CLK_LOCAL_MEM_FENCE);\n"
"        if(distance && first+rank<256u) {\n"
"            // 15 position bits + 15 distance bits + 8 length bits need five bytes.\n"
"            // Store position and distance, with length in a separate plane.\n"
"            list[1+first+rank]=(i<<16)|distance;\n"
"            out[(get_global_size(0)>>15)*1028u+b*256u+first+rank]=(uchar)(winner-2u);\n"
"        }\n"
"        out+=(get_global_size(0)>>15)*1284u;\n"
"    }\n"
"    __global uchar *base=out+b*((flags & 4u) ? 164096u : 98560u);\n"
"    if(flags & 4u) ((__global ushort *)(base+98560u))[i]=(ushort)(distance && nearest<distance ? nearest : 0u);\n"
"    // Preserve the winning length even if a longer match scored lower.\n"
"    ((__global ushort *)base)[i]=(ushort)distance;\n"
"    base[65536u+i]=(uchar)(distance ? winner-2u : 0u);\n"
"    if(!lane) base[98304u+i/128u]=(uchar)hits;\n"
"}\n";

static int flag(const char *key)
{
    const char *v=getenv(key);
    return v && !strcmp(v,"1");
}

int wgpu_metrics_enabled(void) {return flag("WIMLIB_GPU_METRICS");}
int wgpu_quality(struct gpu_search *g) {return g ? g->quality : 0;}
int wgpu_packed(struct gpu_search *g) {return !g ? 0 : (g->options & 32u) ? (g->tile_now?16:32) : (int)(g->options & 24u);}
int wgpu_vector(void) {return !flag("WIMLIB_GPU_SCALAR");}
int wgpu_fast(void) {return flag("WIMLIB_GPU_FAST");}
int wgpu_exhaustive(struct gpu_search *g) {return g && g->full;}
void wgpu_metrics_log(const struct wgpu_metrics *m)
{
    if(m->enabled)
        fwprintf(stderr,L"[wim-gpu] cacheNs=%llu parseNs=%llu encodeNs=%llu usedMatches=%llu shortHits=%llu alternatives=%llu\n",
                 m->cache,m->parse,m->encode,m->used,m->short_hits,m->alternatives);
}

unsigned long long wgpu_transfer_ns(const struct gpu_search *g)
{
    return g ? g->nanos[0]+g->nanos[3] : 0;
}

unsigned long long wgpu_now(void)
{
    LARGE_INTEGER t,f;
    QueryPerformanceCounter(&t);
    QueryPerformanceFrequency(&f);
    return (cl_ulong)(t.QuadPart/f.QuadPart)*1000000000ULL +
        (cl_ulong)(t.QuadPart%f.QuadPart)*1000000000ULL/f.QuadPart;
}

unsigned wgpu_slots(void)
{
    const char *s=getenv("WIMLIB_GPU_SLOTS");
    unsigned n=s?(unsigned)strtoul(s,NULL,10):3;
    return n>=1 && n<=WGPU_MAX_SLOTS ? n : 3;
}

unsigned wgpu_batch_size(void)
{
    const char *enabled=getenv("WIMLIB_GPU");
    if (!enabled || strcmp(enabled,"1")) return 0;
    const char *b=getenv("WIMLIB_GPU_BATCH");
    unsigned long n=b ? strtoul(b,NULL,10) : 64;
    return (n>=1 && n<=WGPU_MAX_BATCH) ? (unsigned)n : 64;
}

static void drop_runtime(struct runtime *g,unsigned worker)
{
    if (g->prog) cl_failed(worker,"clReleaseProgram",g->clReleaseProgram(g->prog));
    if (g->ctx) cl_failed(worker,"clReleaseContext",g->clReleaseContext(g->ctx));
    if (g->dll) FreeLibrary(g->dll);
    free(g);
}

static struct runtime *make_runtime(unsigned worker,const char *src)
{
    if(flag("WIMLIB_GPU_DISABLE_OPENCL")){
        fwprintf(stderr,L"[wim-gpu] OpenCL disabled by WIMLIB_GPU_DISABLE_OPENCL\n");
        return NULL;
    }
    struct runtime *g=calloc(1,sizeof(*g));
    cl_int err=0;
    if (!g) {host_error(worker,"calloc.runtime",0);return NULL;}
    g->dll=LoadLibraryExW(L"OpenCL.dll",NULL,0x00000800 /* system32 only */);
    if (!g->dll) {host_error(worker,"LoadLibraryExW",GetLastError());goto fail;}
#define LOAD(f) g->f=(f##_fn)(void*)GetProcAddress(g->dll,#f); if(!g->f) {host_error(worker,#f,GetLastError());goto fail;}
    API(LOAD)
#undef LOAD
    cl_platform_id platforms[16];
    cl_uint count=0;
    cl_device_id dev=NULL;
    if (cl_failed(worker,"clGetPlatformIDs",g->clGetPlatformIDs(16,platforms,&count))) goto fail;
    char name[512]={0};
    const char *filter=getenv("WIMLIB_GPU_DEVICE");
    int automatic=!filter || !*filter || !_stricmp(filter,"Auto");
    cl_ulong best=0;
    for (cl_uint p=0; p<count && p<16; ++p) {
        cl_device_id devices[16];
        cl_uint num=0;
        cl_int status=g->clGetDeviceIDs(platforms[p],CL_DEVICE_TYPE_GPU,16,devices,&num);
        if(status==CL_DEVICE_NOT_FOUND) continue;
        if(cl_failed(worker,"clGetDeviceIDs",status)) continue;
        for(cl_uint i=0;i<num && i<16;i++){
            cl_device_id d=devices[i];
            char label[512]={0}, version[128]={0};
            cl_bool available,compiler,little,unified;
            cl_uint units,clock;
            cl_ulong local,mem,alloc;
            size_t group;
#define QUERY(k,v) (g->clGetDeviceInfo(d,CL_DEVICE_##k,sizeof(v),&(v),NULL)==CL_SUCCESS)
            if(!QUERY(NAME,label) || (!automatic && !strstr(label,filter))) continue;
            if(!QUERY(AVAILABLE,available) || !available ||
               !QUERY(COMPILER_AVAILABLE,compiler) || !compiler ||
               !QUERY(ENDIAN_LITTLE,little) || !little ||
               !QUERY(OPENCL_C_VERSION,version) ||
               !QUERY(MAX_WORK_GROUP_SIZE,group) || group<128 ||
               !QUERY(LOCAL_MEM_SIZE,local) || local<4096*4+128*4 ||
               !QUERY(GLOBAL_MEM_SIZE,mem) || !QUERY(MAX_MEM_ALLOC_SIZE,alloc) ||
               !QUERY(MAX_COMPUTE_UNITS,units) || !QUERY(MAX_CLOCK_FREQUENCY,clock) ||
               !QUERY(HOST_UNIFIED_MEMORY,unified)) continue;
#undef QUERY
            unsigned major,minor;
            if(sscanf(version,"OpenCL C %u.%u",&major,&minor)!=2 ||
               major<1 || (major==1 && minor<2)) continue;
            /* A deterministic preference, not a cross-vendor benchmark. */
            cl_ulong rank=(cl_ulong)units*clock+1;
            if(!unified) rank+=1ULL<<48;
            fwprintf(stderr,L"[wim-gpu] candidate=%hs %hs units=%u MHz=%u unified=%u group=%llu local=%llu global=%llu maxAlloc=%llu\n",
                     label,version,units,clock,unified,(cl_ulong)group,local,mem,alloc);
            if(rank>best){
                best=rank;
                dev=d;
                memcpy(name,label,sizeof(name));
            }
        }
    }
    if (!dev) {host_error(worker,"NoMatchingDevice",0);goto fail;}
    g->ctx=g->clCreateContext(NULL,1,&dev,NULL,NULL,&err);
    if (cl_failed(worker,"clCreateContext",err) || !g->ctx) goto fail;

    g->prog=g->clCreateProgramWithSource(g->ctx,1,&src,NULL,&err);
    if (cl_failed(worker,"clCreateProgramWithSource",err) || !g->prog) goto fail;
    if (cl_failed(worker,"clBuildProgram",g->clBuildProgram(g->prog,1,&dev,"-cl-std=CL1.2",NULL,NULL))) {
        char log[4096]={0};
        cl_failed(worker,"clGetProgramBuildInfo",g->clGetProgramBuildInfo(g->prog,dev,CL_PROGRAM_BUILD_LOG,sizeof(log)-1,log,NULL));
        fwprintf(stderr,L"[wim-gpu] compiler: %hs\n",log);
        goto fail;
    }
    if(cl_failed(worker,"clGetDeviceInfo.global",g->clGetDeviceInfo(dev,CL_DEVICE_GLOBAL_MEM_SIZE,sizeof(g->total),&g->total,NULL)) ||
       cl_failed(worker,"clGetDeviceInfo.alloc",g->clGetDeviceInfo(dev,CL_DEVICE_MAX_MEM_ALLOC_SIZE,sizeof(g->max_alloc),&g->max_alloc,NULL))) goto fail;
    g->device=dev;
    fwprintf(stderr,L"[wim-gpu] v7 device=%hs\n",name);
    return g;
fail:
    drop_runtime(g,worker);
    return NULL;
}

#define STRIDE (CAP+4u)

static void release_events(struct gpu_search *g,struct slot *s,int profile)
{
    struct runtime *r=g->rt;
    int ok=profile && g->profile;
    cl_ulong elapsed[4]={0};
    for(unsigned i=0;i<4;i++){
        if(!s->ev[i]) {ok=0; continue;}
        if(ok){
            cl_ulong t0=0,t1=0;
            if(cl_failed(g->worker,"clGetEventProfilingInfo.start",r->clGetEventProfilingInfo(s->ev[i],CL_PROFILING_COMMAND_START,sizeof(t0),&t0,NULL)) ||
               cl_failed(g->worker,"clGetEventProfilingInfo.end",r->clGetEventProfilingInfo(s->ev[i],CL_PROFILING_COMMAND_END,sizeof(t1),&t1,NULL)) || t1<t0)
                ok=0;
            else elapsed[i]=t1-t0;
        }
        cl_failed(g->worker,"clReleaseEvent",r->clReleaseEvent(s->ev[i]));
        s->ev[i]=NULL;
    }
    if(ok){
        for(unsigned i=0;i<4;i++) g->nanos[i]+=elapsed[i];
        ++g->timed;
    }
}

static unsigned list_count(struct slot *s,unsigned b)
{
    unsigned n;
    memcpy(&n,s->matches+b*1028u,4);
    return n;
}

/* Short lists arrive asynchronously. Fetch packed overflow ranges together.
 * Expand in the reserved host result space, preserving the parser interface. */
static int finish_sparse(struct gpu_search *g,struct slot *s)
{
    unsigned prefix=s->count*PREFIX;
    int queued=0;
    for(unsigned b=0;b<s->count;){
        unsigned n=list_count(s,b);
        if(n>256){
            unsigned end=b+1;
            while(end<s->count && list_count(s,end)>256) ++end;
            size_t off=prefix+b*WGPU_RESULT, bytes=(end-b)*WGPU_RESULT;
            if(cl_failed(g->worker,"clEnqueueReadBuffer.overflow",g->rt->clEnqueueReadBuffer(
                    s->queue,s->out,CL_FALSE,off,bytes,s->matches+off,0,NULL,NULL))) return 0;
            g->downloaded+=bytes;
            LIVE_ADD(LV_DOWNLOAD,bytes);
            queued=1;
            b=end;
            continue;
        }
        unsigned char *dst=s->matches+prefix+b*WGPU_RESULT;
        memset(dst,0,WGPU_RESULT);
        for(unsigned j=0;j<n;j++){
            unsigned pair;
            memcpy(&pair,s->matches+b*1028u+4u+j*4u,4);
            unsigned i=pair>>16, off=pair&65535;
            unsigned char code=s->matches[s->count*1028u+b*256u+j];
            if(i>=CAP || !code || !off || dst[2*CAP+i]) return 0;
            dst[2*i]=(unsigned char)off;
            dst[2*i+1]=(unsigned char)(off>>8);
            dst[2*CAP+i]=code;
            dst[3*CAP+i/128]++;
        }
        b++;
    }
    return !queued || !cl_failed(g->worker,"clFinish.overflow",g->rt->clFinish(s->queue));
}

static int wait_slot(struct gpu_search *g,struct slot *s)
{
    if(s->cuda && s->pending){
        cl_ulong start=wgpu_now();
        if(!g->cuda_wait(s->cuda)) return 0;
        g->wait+=wgpu_now()-start;
        s->pending=0;
    }
    if(!s->ev[3]) return 1;
    cl_ulong start=wgpu_now();
    if(cl_failed(g->worker,"clWaitForEvents.read",g->rt->clWaitForEvents(1,&s->ev[3]))) return 0;
    if(g->sparse && !finish_sparse(g,s)) return 0;
    g->wait+=wgpu_now()-start;
    release_events(g,s,1);
    return 1;
}

static void drain(struct gpu_search *g)
{
    for(unsigned i=0;i<g->nslots;i++){
        struct slot *s=&g->slots[i];
        if(s->cuda) {g->cuda_wait(s->cuda);continue;}
        if (s->queue) cl_failed(g->worker,"clFinish",g->rt->clFinish(s->queue));
        release_events(g,s,0);
    }
}

static void *stage(struct gpu_search *g,struct slot *s,cl_mem *mem,size_t bytes)
{
    if(!g->use_alloc) return calloc(1,bytes);
    struct runtime *r=g->rt;
    cl_int err=0;
    *mem=r->clCreateBuffer(r->ctx,CL_MEM_READ_WRITE|CL_MEM_ALLOC_HOST_PTR,bytes,NULL,&err);
    if(cl_failed(g->worker,"clCreateBuffer.staging",err) || !*mem) return NULL;
    void *ptr=r->clEnqueueMapBuffer(s->queue,*mem,CL_TRUE,CL_MAP_READ|CL_MAP_WRITE,0,bytes,0,NULL,NULL,&err);
    if(cl_failed(g->worker,"clEnqueueMapBuffer",err)) return NULL;
    return ptr;
}

int wgpu_adapter(struct gpu_search *g,void *luid,char *name,unsigned size)
{
    if(!g) return 0;
    if(g->plugin){
        int (*id)(void *,void *,char *,unsigned)=(void *)GetProcAddress(g->plugin,"v71_adapter");
        return id && id(g->slots[0].cuda,luid,name,size);
    }
    struct runtime *r=g->rt;
    if(!r) return 0;
    cl_bool valid=0;
    r->clGetDeviceInfo(r->device,CL_DEVICE_NAME,size,name,NULL);
    /* CL_DEVICE_LUID_VALID_KHR, CL_DEVICE_LUID_KHR */
    return !r->clGetDeviceInfo(r->device,0x106C,sizeof(valid),&valid,NULL) &&
           valid && !r->clGetDeviceInfo(r->device,0x106D,8,luid,NULL);
}

static void close_cuda(struct gpu_search *g)
{
    if(!g->plugin) return;
    for(unsigned i=0;i<g->nslots;i++){
        if(g->slots[i].cuda) g->close_lane(g->slots[i].cuda);
        memset(&g->slots[i],0,sizeof(g->slots[i]));
    }
    FreeLibrary(g->plugin);
    g->plugin=NULL;
}

/* Load only beside this libwim, never from the current directory or PATH. */
static int open_cuda(struct gpu_search *g)
{
    wchar_t path[1024];
    HMODULE module;
    if(g->sparse || !GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
         GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,(LPCWSTR)&rt_lock,&module)) return 0;
    DWORD n=GetModuleFileNameW(module,path,1024);
    if(!n || n>=1000) return 0;
    wchar_t *base=wcsrchr(path,L'\\');
    if(!base) return 0;
    wcscpy(base+1,L"wim-gpu-v8.5.dll");
    g->plugin=LoadLibraryExW(path,NULL,0x900);
    if(!g->plugin) return 0;
    int (*init)(void **,const char *,unsigned,unsigned,unsigned char **,unsigned char **);
#define IMPORT(field,name) do { field=(void*)GetProcAddress(g->plugin,name); if(!field) goto fail; } while(0)
    IMPORT(init,"v7_open");
    IMPORT(g->close_lane,"v7_close");
    IMPORT(g->submit,"v71_submit");
    IMPORT(g->cuda_wait,"v7_wait");
    IMPORT(g->links,"v7_links");
#undef IMPORT
    for(unsigned i=0;i<g->nslots;i++){
        struct slot *s=&g->slots[i];
        if(!init(&s->cuda,getenv("WIMLIB_GPU_DEVICE"),g->batch,g->stride,
                 &s->host,&s->matches)) goto fail;
        memset(s->host,0,g->batch*STRIDE);
    }
    g->use_alloc=1;
    return 1;
fail:
    close_cuda(g);
    return 0;
}

void wgpu_destroy(struct gpu_search *g)
{
    if (!g) return;
    close_cuda(g);
    struct runtime *r=g->rt;
    if (r) {
        drain(g);
        for(unsigned i=0;i<g->nslots;i++){
            struct slot *s=&g->slots[i];
            if(s->upload && s->host) cl_failed(g->worker,"clEnqueueUnmapMemObject.in",r->clEnqueueUnmapMemObject(s->queue,s->upload,s->host,0,NULL,NULL));
            if(s->download && s->matches) cl_failed(g->worker,"clEnqueueUnmapMemObject.out",r->clEnqueueUnmapMemObject(s->queue,s->download,s->matches,0,NULL,NULL));
            if(s->queue) cl_failed(g->worker,"clFinish",r->clFinish(s->queue));
            cl_mem buffers[]={s->in,s->out,s->links,s->upload,s->download};
            for(unsigned j=0;j<5;j++) if(buffers[j])
                cl_failed(g->worker,"clReleaseMemObject",r->clReleaseMemObject(buffers[j]));
            if (s->queue) cl_failed(g->worker,"clReleaseCommandQueue",r->clReleaseCommandQueue(s->queue));
            if(!g->use_alloc){free(s->host);free(s->matches);}
        }
        if(g->kernel) cl_failed(g->worker,"clReleaseKernel",r->clReleaseKernel(g->kernel));
        if(g->build) cl_failed(g->worker,"clReleaseKernel.build",r->clReleaseKernel(g->build));
        AcquireSRWLockExclusive(&rt_lock);
        r->reserved-=g->reserved;
        if (--r->refs==0) {shared=NULL; drop_runtime(r,g->worker);}
        ReleaseSRWLockExclusive(&rt_lock);
    }
    if(g->tile_chunks || g->compact_chunks)
        fwprintf(stderr,L"[wim-gpu] tileChunks=%llu compactChunks=%llu\n",g->tile_chunks,g->compact_chunks);
    if(g->batches && !g->consumer)
        fwprintf(stderr,L"[wim-gpu] active dispatcher=%u\n",g->worker);
    if(g->batches || g->chunks){
        fwprintf(stderr,L"[wim-gpu] uploaded=%llu downloaded=%llu candidates=%llu scored=%u full=%d\n",
                 g->uploaded,g->downloaded,g->candidates,g->score,g->full);
        fwprintf(stderr,L"[wim-gpu] v7 completed chunks=%llu batches=%llu capacity=%u slots=%u mapped=%u\n",
                 g->chunks,g->batches,g->batch,g->nslots,g->use_alloc);
        fwprintf(stderr,L"[wim-gpu] profile worker=%u timed=%llu uploadNs=%llu linksNs=%llu searchNs=%llu downloadNs=%llu prepNs=%llu waitNs=%llu validateNs=%llu\n",
            g->worker,g->timed,g->nanos[0],g->nanos[1],g->nanos[2],g->nanos[3],g->prep,g->wait,g->validate);
    }
    free(g->expanded);
    free(g);
}

static struct gpu_search *create_gpu(unsigned depth,unsigned *id,int lane)
{
    unsigned batch=wgpu_batch_size();
    if (!batch) return NULL;
    unsigned worker=*id=(unsigned)InterlockedIncrement(&next_worker);
    cl_int err=0;
    struct gpu_search *g=calloc(1,sizeof(*g));
    if (!g) {host_error(worker,"calloc.worker",0);goto fail;}
    g->worker=worker;
    g->sparse=flag("WIMLIB_GPU_SPARSE");
    const char *quality=getenv("WIMLIB_GPU_QUALITY");
    g->quality=quality && !strcmp(quality,"Legacy") ? 0 :
        (g->sparse || (quality && !strcmp(quality,"Short")) ? 1 : 2);
    g->stride=WGPU_RESULT+(g->sparse?PREFIX:0)+(g->quality==2 ? 2*CAP : 0);
    g->full=flag("WIMLIB_GPU_FULL");
    g->score=g->quality!=2 && !flag("WIMLIB_GPU_LONGEST");
    g->batch=batch;
    g->nslots=lane ? 1 : wgpu_slots();
    g->options=flag("WIMLIB_GPU_PRUNE") | (flag("WIMLIB_GPU_PARSE")<<1);
    if(g->quality==2) g->options |= 4;
    const char *layout=getenv("WIMLIB_GPU_LAYOUT");
    g->width=128;
    if(!g->sparse && layout && g->quality==1 &&
       (!strcmp(layout,"Tile") || !strcmp(layout,"Adaptive"))){
        const char *width=getenv("WIMLIB_GPU_TILE_SIZE");
        if(width && (!strcmp(width,"64") || !strcmp(width,"256"))) g->width=atoi(width);
        g->options |= 16u | 2u;
        g->stride=CAP;
        if(!strcmp(layout,"Adaptive")){
            g->options=32u;
            g->stride=2*CAP;
            const char *threshold=getenv("WIMLIB_GPU_TILE_THRESHOLD");
            g->threshold=threshold?(unsigned)atoi(threshold):35;
            if(g->threshold>100) g->threshold=35;
        }
        g->expanded=malloc(2*CAP);
        if(!g->expanded) goto fail;
    } else if(!g->sparse && layout && !strcmp(layout,"Compact")){
        g->options |= 8u;
        if(g->quality==1 && flag("WIMLIB_GPU_RANK"))g->options|=128u;
        g->stride=g->quality==2 ? 4*CAP : 2*CAP;
        const char *api=getenv("WIMLIB_GPU_BACKEND");
        if(g->quality==1 && flag("WIMLIB_GPU_PACK15") && (!api || _stricmp(api,"CUDA"))){
            g->options|=64u;
            g->stride=CAP*15/8;
            g->expanded=malloc(2*CAP);
            if(!g->expanded) goto fail;
        }
    }
    if(creating_consumer){
        g->consumer=1;
        g->nslots=0;
        return g;
    }
    const char *check=getenv("WIMLIB_GPU_CHECK_LINKS");
    g->check_links=check && !strcmp(check,"1");
    const char *staging=getenv("WIMLIB_GPU_PAGEABLE");
    const char *no_profile=getenv("WIMLIB_GPU_NO_PROFILE");
    g->use_alloc=!staging || strcmp(staging,"1")!=0;
    g->profile=!no_profile || strcmp(no_profile,"1")!=0;
    g->depth=depth>64?64:depth;
    const char *backend=getenv("WIMLIB_GPU_BACKEND");
    if(backend && !_stricmp(backend,"CUDA")){
        if(open_cuda(g)) return g;
        fwprintf(stderr,L"[wim-gpu] CUDA unavailable, using OpenCL\n");
    }
    AcquireSRWLockExclusive(&rt_lock);
    if (!shared) shared=make_runtime(worker,kernel_src);
    struct runtime *r=g->rt=shared;
    if (r) ++r->refs;
    ReleaseSRWLockExclusive(&rt_lock);
    if(!r) goto fail;
    fwprintf(stderr,L"[wim-gpu] layout=%hs stride=%u\n",
             (g->options&32)?"Adaptive":(g->options&16)?"Tile":(g->options&8)?"Compact":g->sparse?"Sparse":"Dense",g->stride);
    /* Count both device and mapped host allocations conservatively. */
    cl_ulong bytes=(cl_ulong)batch*g->nslots*(STRIDE+2*CAP+g->stride+(g->use_alloc?STRIDE+g->stride:0));
    AcquireSRWLockExclusive(&rt_lock);
    if((cl_ulong)batch*g->stride<=r->max_alloc && bytes+r->reserved<=r->total/2){
        g->reserved=bytes;
        r->reserved+=bytes;
    }
    ReleaseSRWLockExclusive(&rt_lock);
    if(!g->reserved){host_error(worker,"GpuMemoryBudgetMiB",(unsigned long)(bytes>>20));goto fail;}
    g->build=r->clCreateKernel(r->prog,"build_links",&err);
    if(cl_failed(worker,"clCreateKernel.build",err) || !g->build) goto fail;
    g->kernel=r->clCreateKernel(r->prog,"search_lzx",&err);
    if(cl_failed(worker,"clCreateKernel",err) || !g->kernel) goto fail;
    for(unsigned i=0;i<g->nslots;i++){
        struct slot *s=&g->slots[i];
        size_t input=batch*STRIDE, output=batch*g->stride;
        s->queue=r->clCreateCommandQueue(r->ctx,r->device,g->profile?CL_QUEUE_PROFILING_ENABLE:0,&err);
        if(cl_failed(worker,"clCreateCommandQueue",err) || !s->queue) goto fail;
        s->host=stage(g,s,&s->upload,input);
        s->matches=stage(g,s,&s->download,output);
        if(s->host) memset(s->host,0,input);
        if(!s->host || !s->matches) {host_error(worker,"hostStaging",0);goto fail;}
        s->in=r->clCreateBuffer(r->ctx,CL_MEM_READ_ONLY,input,NULL,&err);
        if(cl_failed(worker,"clCreateBuffer.input",err) || !s->in) goto fail;
        s->links=r->clCreateBuffer(r->ctx,CL_MEM_READ_WRITE,batch*CAP*sizeof(cl_ushort),NULL,&err);
        if(cl_failed(worker,"clCreateBuffer.links",err) || !s->links) goto fail;
        s->out=r->clCreateBuffer(r->ctx,CL_MEM_READ_WRITE,output,NULL,&err);
        if(cl_failed(worker,"clCreateBuffer.output",err) || !s->out) goto fail;
    }
    return g;
fail:
    fwprintf(stderr,L"[wim-gpu] v7 worker=%u initialization failed; CPU fallback\n",worker);
    wgpu_destroy(g);
    return NULL;
}

struct gpu_search *wgpu_create(unsigned depth,unsigned *id)
{
    return create_gpu(depth,id,0);
}

struct gpu_search *wgpu_lane(void)
{
    unsigned id=0;
    return create_gpu(24,&id,1);
}

static void disable_gpu(struct gpu_search *g)
{
    drain(g);
    g->failed=1;
    fwprintf(stderr,L"[wim-gpu] v7 worker=%u dispatch or validation failed; CPU fallback\n",g->worker);
}

void wgpu_reject(struct gpu_search *g,unsigned i)
{
    fwprintf(stderr,L"[wim-gpu] worker=%u invalid candidate at %u, retrying chunk\n",g->worker,i);
    --g->chunks;
    disable_gpu(g);
}

/* Sample verified repeated 8-byte strings. Dense repetition favors Tile.
 * The tag packs output offset (32 KiB units) and layout into the unused
 * high half of the existing input length. At most 4096 units per batch. */
static unsigned tile_decision(const unsigned char *s,unsigned n,unsigned threshold)
{
    unsigned short last[512]={0};
    unsigned hits=0, samples=0, required=((n>=8?(n-8)/32+1:0)*threshold+99)/100;
    if(n<8) return 0;
    if(!required) return 1;
    unsigned total=(n-8)/32+1;
    /* Keep Compact candidates for chunks
     * where repeats are concentrated in a small padding region. */
    unsigned regions=0;
    for(unsigned i=0;i+8<=n;i+=32){
        unsigned word;
        memcpy(&word,s+i,4);
        unsigned key=(word*2654435761u)>>23;
        unsigned prev=last[key];
        if(prev && !memcmp(s+prev-1,s+i,8)){
            hits++;
            regions|=1u<<((i*4)/n);
        }
        last[key]=(unsigned short)(i+1);
        samples++;
        if(hits>=required && (regions==7 || regions==11 || regions==13 ||
                              regions==14 || regions==15)) return 1;
        if(hits+total-samples<required) return 0;
    }
    return 0;
}

/* Each stripe uploads only preprocessed bytes and length. */
void wgpu_submit(struct gpu_search *g, unsigned id, unsigned char *const *inputs,
                 const unsigned *sizes, unsigned count,
                 void (*preprocess)(unsigned char *,unsigned))
{
    if(!g || g->failed || !count) return;
    struct runtime *r=g->rt;
    struct slot *slot=&g->slots[id];
    if(count>g->batch) { disable_gpu(g); return; }
    if(!wait_slot(g,slot)){disable_gpu(g);return;}
    cl_ulong start=wgpu_now();
    slot->count=count;
    unsigned eligible=0, units=0;
    for(unsigned b=0;b<count;b++){
        unsigned char *s=slot->host+b*STRIDE;
        unsigned n=sizes[b];
        if(n<4096 || n>CAP) n=0;
        if(n){
            eligible++;
            memcpy(s,inputs[b],n);
            if(preprocess) preprocess(s,n);
        }
        unsigned tag=n;
        if(g->options&32u){
            unsigned tile=tile_decision(s,n,g->threshold);
            tag|=(units<<16)|(tile<<31);
            units+=tile?1:2;
            if(n){
                g->tile_chunks+=tile;
                g->compact_chunks+=!tile;
            }
        }
        memcpy(s+CAP,&tag,4);
    }
    g->prep+=wgpu_now()-start;
    if(!eligible) return;
    size_t global=(size_t)count*CAP, local=128, build_size=(size_t)count*4*local;
    cl_uint depth=g->depth;
    size_t search_local=g->width;
    unsigned transfer=units ? units*CAP : count*(g->sparse?PREFIX:g->stride);
    if(slot->cuda){
        if(!g->submit(slot->cuda,count,depth,g->score,g->options,g->width,transfer)){
            disable_gpu(g);
            return;
        }
        slot->pending=1;
        g->uploaded+=(cl_ulong)count*STRIDE;
        g->downloaded+=transfer;
        LIVE_ADD(LV_UPLOAD,(cl_ulong)count*STRIDE);
        LIVE_ADD(LV_DOWNLOAD,transfer);
        ++g->batches;
        return;
    }
    if (cl_failed(g->worker,"clSetKernelArg.build0",r->clSetKernelArg(g->build,0,sizeof(cl_mem),&slot->in)) ||
        cl_failed(g->worker,"clSetKernelArg.build1",r->clSetKernelArg(g->build,1,sizeof(cl_mem),&slot->links)) ||
        cl_failed(g->worker,"clSetKernelArg.build2",r->clSetKernelArg(g->build,2,sizeof(cl_mem),&slot->out)) ||
        cl_failed(g->worker,"clSetKernelArg.build3",r->clSetKernelArg(g->build,3,sizeof(g->sparse),&g->sparse)) ||
        cl_failed(g->worker,"clSetKernelArg.6",r->clSetKernelArg(g->kernel,6,sizeof(g->options),&g->options)) ||
        cl_failed(g->worker,"clSetKernelArg.5",r->clSetKernelArg(g->kernel,5,sizeof(g->sparse),&g->sparse)) ||
        cl_failed(g->worker,"clSetKernelArg.0",r->clSetKernelArg(g->kernel,0,sizeof(cl_mem),&slot->in)) ||
        cl_failed(g->worker,"clSetKernelArg.1",r->clSetKernelArg(g->kernel,1,sizeof(cl_mem),&slot->links)) ||
        cl_failed(g->worker,"clSetKernelArg.2",r->clSetKernelArg(g->kernel,2,sizeof(cl_mem),&slot->out)) ||
        cl_failed(g->worker,"clSetKernelArg.3",r->clSetKernelArg(g->kernel,3,sizeof(depth),&depth)) ||
        cl_failed(g->worker,"clSetKernelArg.4",r->clSetKernelArg(g->kernel,4,sizeof(g->score),&g->score)) ||
        cl_failed(g->worker,"clEnqueueWriteBuffer",r->clEnqueueWriteBuffer(slot->queue,slot->in,CL_FALSE,0,count*STRIDE,slot->host,0,NULL,&slot->ev[0])) ||
        cl_failed(g->worker,"clEnqueueNDRangeKernel.links",r->clEnqueueNDRangeKernel(slot->queue,g->build,1,NULL,&build_size,&local,0,NULL,&slot->ev[1])) ||
        cl_failed(g->worker,"clEnqueueNDRangeKernel.search",r->clEnqueueNDRangeKernel(slot->queue,g->kernel,1,NULL,&global,&search_local,0,NULL,&slot->ev[2])) ||
        cl_failed(g->worker,"clEnqueueReadBuffer",r->clEnqueueReadBuffer(slot->queue,slot->out,CL_FALSE,0,transfer,slot->matches,0,NULL,&slot->ev[3])) ||
        cl_failed(g->worker,"clFlush",r->clFlush(slot->queue))) {
        disable_gpu(g);
        return;
    }
    g->uploaded+=(cl_ulong)count*STRIDE;
    g->downloaded+=transfer;
    LIVE_ADD(LV_UPLOAD,(cl_ulong)count*STRIDE);
    LIVE_ADD(LV_DOWNLOAD,transfer);
    ++g->batches;
}

void wgpu_pick(struct gpu_search *g,unsigned id,unsigned index)
{
    if(!g) return;
    g->selected=id;
    g->index=index;
    g->picked=1;
}

/* Optional small hardware self-check. Read at most one chunk per worker. */
static int check_chain(struct gpu_search *g,struct slot *slot,unsigned index)
{
    unsigned short actual[CAP], head[16384]={0};
    unsigned n;
    const unsigned char *p=slot->host+index*STRIDE;
    memcpy(&n,p+CAP,4); n&=65535u;
    if(n<4096 || n>CAP) return 0;
    if(slot->cuda){
        if(!g->links(slot->cuda,index,n,actual)) return 0;
    } else if(cl_failed(g->worker,"clEnqueueReadBuffer.check",g->rt->clEnqueueReadBuffer(
            slot->queue,slot->links,CL_TRUE,(size_t)index*CAP*sizeof(cl_ushort),
            n*sizeof(cl_ushort),actual,0,NULL,NULL))) return 0;
    g->downloaded+=n*sizeof(cl_ushort);
    LIVE_ADD(LV_DOWNLOAD,n*sizeof(cl_ushort));
    for(unsigned i=0;i<n;i++){
        unsigned want=0;
        if(i+2<n){
            unsigned v=p[i]|((unsigned)p[i+1]<<8)|((unsigned)p[i+2]<<16);
            unsigned key=(v*2654435761u)>>18;
            want=head[key];
            head[key]=(unsigned short)(i+1);
        }
        if(want!=actual[i]){
            fwprintf(stderr,L"[wim-gpu] worker=%u link mismatch at %u expected=%u actual=%u\n",
                     g->worker,i,want,(unsigned)actual[i]);
            return 0;
        }
    }
    g->checked=1;
    fwprintf(stderr,L"[wim-gpu] worker=%u links verified bytes=%u\n",g->worker,n);
    return 1;
}

/* A lane owns all OpenCL objects. Parsers borrow immutable staging pointers
 * only after read completion and release the batch before the lane refills. */
int wgpu_ready(struct gpu_search *g)
{
    if(!g || g->failed) return 0;
    struct slot *s=&g->slots[0];
    if(!wait_slot(g,s)) {disable_gpu(g);return 0;}
    if(g->check_links && !g->checked) {
        for(unsigned i=0;i<s->count;i++){
            unsigned n;
            memcpy(&n,s->host+i*STRIDE+CAP,4); n&=65535u;
            if(n){
                if(!check_chain(g,s,i)){disable_gpu(g);return 0;}
                break;
            }
        }
    }
    return 1;
}

void wgpu_bind(struct gpu_search *g, const struct gpu_search *owner)
{
    if(!g || !g->consumer) return;
    g->bound=owner!=NULL;
    g->picked=0;
    if(owner){
        g->slots[0].host=owner->slots[0].host;
        g->slots[0].matches=owner->slots[0].matches;
        g->slots[0].count=owner->slots[0].count;
    }
}

/* Do not touch original destructive input when a preprocessed copy exists.
 * The copy remains valid through parsing, until this worker's next message. */
const unsigned char *wgpu_input(struct gpu_search *g,size_t size)
{
    if(!g || g->failed || (g->consumer && !g->bound) || !g->picked || size<4096 || size>CAP) return NULL;
    struct slot *s=&g->slots[g->selected];
    if(g->index>=s->count || !wait_slot(g,s)){disable_gpu(g);return NULL;}
    const unsigned char *p=s->host+g->index*STRIDE;
    unsigned n;
    memcpy(&n,p+CAP,4); n&=65535u;
    if(n!=size){disable_gpu(g);return NULL;}
    return p;
}

const unsigned char *wgpu_find(struct gpu_search *g,const unsigned char *s,
                              size_t size,unsigned depth)
{
    if(!g || g->failed) return NULL;
    if(g->consumer && (!g->bound || !g->picked)) return NULL;
    int picked=g->picked;
    g->picked=0;
    if(size<4096 || size>CAP) return NULL;
    if(!picked){
        /* Standard one-chunk API and short serial operations. */
        unsigned char *one=(unsigned char *)s;
        unsigned n=(unsigned)size;
        g->depth=depth>64?64:depth;
        wgpu_submit(g,0,&one,&n,1,NULL);
        if(g->failed) return NULL;
        g->selected=0;
        g->index=0;
    }
    struct slot *slot=&g->slots[g->selected];
    if(!wait_slot(g,slot)) goto fail;
    cl_ulong start=wgpu_now();
    if(g->index>=slot->count) goto fail;
    if(g->check_links && !g->checked && !check_chain(g,slot,g->index)) goto fail;
    const unsigned char *copy=slot->host+g->index*STRIDE;
    unsigned saved;
    memcpy(&saved,copy+CAP,4);
    if((saved&65535u)!=size || (s!=copy && memcmp(s,copy,size))) goto fail;
    const unsigned char *result=slot->matches+(g->sparse?slot->count*PREFIX:0)+g->index*(g->sparse?WGPU_RESULT:g->stride);
    if(g->options&32u){
        unsigned pos=(saved>>16)&32767u;
        g->tile_now=saved>>31;
        if(pos+2-g->tile_now>2*slot->count) goto fail;
        result=slot->matches+pos*CAP;
    }
    if(g->options&64u){
        for(unsigned base=0;base<CAP;base+=16){
#if defined(__SSE2__) || defined(_M_X64)
            /* Overlap word 7 so both loads stay inside this 30-byte group. */
            const unsigned char *p=result+base*15/8;
            __m128i a=_mm_loadu_si128((const __m128i *)p);
            __m128i b=_mm_loadu_si128((const __m128i *)(p+14));
            unsigned bits=_mm_movemask_epi8(_mm_packs_epi16(_mm_srai_epi16(a,15),_mm_srai_epi16(b,15)));
            unsigned tail=(bits&127u)|((bits>>8)<<7);
            __m128i mask=_mm_set1_epi16(32767);
            _mm_storeu_si128((__m128i *)(g->expanded+2*base),_mm_and_si128(a,mask));
            _mm_storeu_si128((__m128i *)(g->expanded+2*base+14),_mm_and_si128(b,mask));
#else
            unsigned tail=0;
            for(unsigned k=0;k<15;k++){
                unsigned short value;
                memcpy(&value,result+base*15/8+2*k,2);
                tail|=(value>>15)<<k;
                value&=0x7fff;
                memcpy(g->expanded+2*(base+k),&value,2);
            }
#endif
            unsigned short last=(unsigned short)tail;
            memcpy(g->expanded+2*(base+15),&last,2);
        }
        result=g->expanded;
    }
    if(wgpu_packed(g)==16){
        unsigned width=g->width?g->width:128;
        memset(g->expanded,0,2*CAP);
        for(unsigned t=0;t<CAP;t+=width){
            const unsigned char *tile=result+t;
            if(tile[0]>width/3) goto fail;
            g->candidates+=tile[0];
            for(unsigned k=0;k<tile[0];k++){
                const unsigned char *p=tile+1+3*k;
                unsigned i=t+p[0], off=p[1]+256u*p[2];
                if(p[0]>=width || i+3>size || !off || off>i) goto fail;
                memcpy(g->expanded+2*i,p+1,2);
            }
        }
        result=g->expanded;
    }
    if(wgpu_packed(g)){
        if(g->full) for(unsigned i=0;i<size;i++){
            unsigned off=result[2*i]+256u*result[2*i+1];
            if(off && (off>i || i+3>size || memcmp(s+i,s+i-off,3))) goto fail;
            if(g->quality==2){
                const unsigned char *p=result+2*CAP+2*i;
                unsigned alt=p[0]+256u*p[1];
                if(alt && (alt>=off || memcmp(s+i,s+i-alt,3))) goto fail;
            }
        }
        g->validate+=wgpu_now()-start;
        ++g->chunks;
        return result;
    }
    if(g->full) for(unsigned i=0;i<size;i++){
        unsigned off=result[2*i]|((unsigned)result[2*i+1]<<8);
        unsigned code=result[2*CAP+i], len=code+2;
        if(g->quality==2) {
            const unsigned char *p=result+WGPU_RESULT+2*i;
            unsigned alt=p[0]|((unsigned)p[1]<<8);
            if(alt && (alt>=off || alt>i || size-i<3 || memcmp(s+i,s+i-alt,3))) goto fail;
        }
        if((off || code) && (!off || !code || off>i || len>size-i ||
                 memcmp(s+i,s+i-off,len))) goto fail;
    }
    unsigned total=0;
    for(unsigned j=0;j<CAP/128;j++) total+=result[3*CAP+j];
    g->candidates+=total;
    g->validate+=wgpu_now()-start;
    ++g->chunks;
    return result;
fail:
    disable_gpu(g);
    return NULL;
}

/* Export-only instrumentation and bounded speculative reads. Never share a
 * file pointer with the library, and drain every outstanding read on exit. */
#include <io.h>
#include <errno.h>
#define WINDOW_BYTES (512u*1024u)

/* The caller owns lane zero. Never leave a callback using stack storage. */
#include "gpu_resident.h"
#include "apply_decode85.h"

struct decode_lanes {
    void (*decode)(void *,unsigned);
    void *batch;
    LONG next,remaining;
    int watch;
    HANDLE ready;
    PTP_WORK work;
};
static VOID CALLBACK decode_task(PTP_CALLBACK_INSTANCE ci,PVOID arg,PTP_WORK work)
{
    struct decode_lanes *lanes=arg;
    (void)ci;
    (void)work;
    lanes->decode(lanes->batch,(unsigned)InterlockedIncrement(&lanes->next));
    if(lanes->watch && InterlockedDecrement(&lanes->remaining)==0 && lanes->ready)
        SetEvent(lanes->ready);
}
void wgpu_decode_four(void (*decode)(void *,unsigned),void *batch)
{
    wgpu_decode_n(decode,batch,4);
}
void wgpu_decode_n(void (*decode)(void *,unsigned),void *batch,unsigned count)
{
    struct decode_lanes *t=wgpu_team_create();
    wgpu_team_start(t,decode,batch,count,0);
    wgpu_team_free(t);
}
/* Reuse one threadpool work object throughout a resource. The caller joins
 * every submission before changing the batch or reporting callback errors. */
struct decode_lanes *wgpu_team_create(void)
{
    struct decode_lanes *t=calloc(1,sizeof(*t));
    if(t && !(t->work=CreateThreadpoolWork(decode_task,t,NULL))){free(t);return NULL;}
    return t;
}
void wgpu_team_start(struct decode_lanes *t,void (*decode)(void *,unsigned),
                     void *batch,unsigned count,int background)
{
    if(!t){for(unsigned i=0;i<count;i++)decode(batch,i);return;}
    t->decode=decode;t->batch=batch;t->next=background?-1:0;
    if(t->watch){
        if(t->ready)ResetEvent(t->ready);
        InterlockedExchange(&t->remaining,(LONG)(background?count:count?count-1:0));
    }
    for(unsigned i=background?0:1;i<count;i++)SubmitThreadpoolWork(t->work);
    if(!background)decode(batch,0);
}
/* Only the verifier opts into wait-any notifications. Ordinary compression
 * and decode teams incur no extra atomic decrement per job. */
void wgpu_team_watch(struct decode_lanes *t)
{
    if(!t || t->watch)return;
    t->watch=1;
    t->ready=CreateEventW(NULL,TRUE,FALSE,NULL);
}
void wgpu_wait_any(struct decode_lanes **teams,unsigned n)
{
    HANDLE events[8];
    if(!n || n>8)return;
    for(unsigned i=0;i<n;i++){
        if(!teams[i])return;
        if(!teams[i]->ready){Sleep(1);return;}
        events[i]=teams[i]->ready;
    }
    WaitForMultipleObjects(n,events,FALSE,100);
}
int wgpu_team_ready(struct decode_lanes *t)
{
    return !t || !InterlockedCompareExchange(&t->remaining,0,0);
}
void wgpu_team_wait(struct decode_lanes *t)
{
    if(t)WaitForThreadpoolWorkCallbacks(t->work,FALSE);
}
void wgpu_team_free(struct decode_lanes *t)
{
    if(t){wgpu_team_wait(t);CloseThreadpoolWork(t->work);if(t->ready)CloseHandle(t->ready);free(t);}
}
struct read_window {
    OVERLAPPED op;
    unsigned long long start;
    DWORD got;
    int pending;
    unsigned char data[WINDOW_BYTES];
};
static _Thread_local struct {
    int enabled, ahead, fd;
    unsigned long long values[6],hits,opened_size;
    HANDLE source;
    struct read_window *windows;
} io6;

void wgpu_io_begin(void)
{
    if(io6.enabled) { io6.enabled++; return; }
    memset(&io6,0,sizeof(io6));
    io6.ahead=flag("WIMLIB_GPU_READ_AHEAD");
    io6.enabled=io6.ahead || wgpu_metrics_enabled();
    io6.fd=-1;
}

unsigned long long wgpu_io_start(void)
{
    return io6.enabled ? wgpu_now() : 0;
}

void wgpu_io_stop(unsigned k,unsigned long long t)
{
    if(t){
        int e=errno;
        io6.values[k]+=wgpu_now()-t;
        errno=e;
    }
}

static void complete_read(struct read_window *w)
{
    if(w->pending){
        if(!GetOverlappedResult(io6.source,&w->op,&w->got,TRUE)) w->got=0;
        w->pending=0;
    }
}
static void start_read(struct read_window *w,unsigned long long pos)
{
    complete_read(w);
    memset(&w->op,0,sizeof(w->op));
    w->op.Offset=(DWORD)pos;
    w->op.OffsetHigh=(DWORD)(pos>>32);
    w->start=pos;
    w->got=0;
    if(pos>=io6.opened_size) return;
    /* A separate event identifies each operation even with two in flight. */
    w->op.hEvent=CreateEventW(NULL,TRUE,FALSE,NULL);
    if(!w->op.hEvent) return;
    DWORD got=0;
    if(ReadFile(io6.source,w->data,WINDOW_BYTES,&got,&w->op)) w->got=got;
    else if(GetLastError()==ERROR_IO_PENDING) w->pending=1;
}
static void recycle_read(struct read_window *w,unsigned long long pos)
{
    complete_read(w);
    if(w->op.hEvent) CloseHandle(w->op.hEvent);
    start_read(w,pos);
}

int wgpu_ahead(int fd,void *dst,unsigned bytes,unsigned long long pos)
{
    if(!io6.ahead || !bytes || pos>~0ULL-bytes) return 0;
    if(!io6.windows){
        HANDLE h=(HANDLE)_get_osfhandle(fd);
        if(h==INVALID_HANDLE_VALUE || GetFileType(h)!=FILE_TYPE_DISK) return 0;
        LARGE_INTEGER len;
        if(!GetFileSizeEx(h,&len) || len.QuadPart<=0) return 0;
        HANDLE src=ReOpenFile(h,GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_SHARE_DELETE,
                              FILE_FLAG_OVERLAPPED);
        if(src==INVALID_HANDLE_VALUE){io6.ahead=0;return 0;}
        io6.windows=calloc(2,sizeof(struct read_window));
        if(!io6.windows){CloseHandle(src);io6.ahead=0;return 0;}
        io6.source=src;
        io6.fd=fd;
        io6.opened_size=(unsigned long long)len.QuadPart;
        io6.windows[0].start=io6.windows[1].start=~0ULL;
    }
    if(fd!=io6.fd || pos+bytes>io6.opened_size) return 0;
    unsigned long long t=wgpu_io_start();
    while(bytes){
        unsigned long long page=pos/WINDOW_BYTES;
        unsigned offset=(unsigned)(pos%WINDOW_BYTES);
        unsigned n=WINDOW_BYTES-offset;
        if(bytes<n) n=bytes;
        struct read_window *w=&io6.windows[page&1],*next=&io6.windows[(page+1)&1];
        if(w->start!=page*WINDOW_BYTES) recycle_read(w,page*WINDOW_BYTES);
        if(next->start!=(page+1)*WINDOW_BYTES) recycle_read(next,(page+1)*WINDOW_BYTES);
        complete_read(w);
        if(w->got<offset+n){io6.ahead=0;wgpu_io_stop(0,t);return 0;}
        memcpy(dst,w->data+offset,n);
        dst=(unsigned char *)dst+n;
        bytes-=n;
        pos+=n;
        io6.hits+=n;
    }
    wgpu_io_stop(0,t);
    return 1;
}

void wgpu_io_end(void)
{
    if(!io6.enabled || --io6.enabled) return;
    int e=errno;
    if(io6.windows){
        for(unsigned i=0;i<2;i++){
            complete_read(&io6.windows[i]);
            if(io6.windows[i].op.hEvent) CloseHandle(io6.windows[i].op.hEvent);
        }
        CloseHandle(io6.source);
        free(io6.windows);
    }
    fwprintf(stderr,L"[wim-gpu] readNs=%llu writeNs=%llu decodeNs=%llu hashNs=%llu dedupNs=%llu aheadBytes=%llu\n",
        io6.values[0],io6.values[1],io6.values[2],io6.values[3],io6.values[4],io6.hits);
    memset(&io6,0,sizeof(io6));
    errno=e;
}
