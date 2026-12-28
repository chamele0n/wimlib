// SPDX-License-Identifier: LGPL-2.1-or-later
// Optional Windows x64 plugin. Generated kernels share the OpenCL source.
#include <cuda_runtime.h>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include <new>
typedef unsigned char uchar;
typedef unsigned short ushort;
typedef unsigned int uint;
#include "lzx_kernels.cuh"

struct Lane {
    int device;
    cudaStream_t stream;
    unsigned char *input,*output,*host,*matches;
    unsigned short *links;
    unsigned stride;
};
#define EXPORT extern "C" __declspec(dllexport)
#define CHECK(expr) do { cudaError_t e=(expr); if(e!=cudaSuccess){ \
    fwprintf(stderr,L"[wim-gpu] CUDA op=%hs code=%d %hs\n",#expr,(int)e,cudaGetErrorString(e)); \
    return 0; } } while(0)

EXPORT void v7_close(Lane *p)
{
    if(!p) return;
    cudaSetDevice(p->device);
    if(p->stream) cudaStreamSynchronize(p->stream);
    if(p->input) cudaFree(p->input);
    if(p->links) cudaFree(p->links);
    if(p->output) cudaFree(p->output);
    if(p->host) cudaFreeHost(p->host);
    if(p->matches) cudaFreeHost(p->matches);
    if(p->stream) cudaStreamDestroy(p->stream);
    delete p;
}

EXPORT int v71_adapter(Lane *p,void *luid,char *name,unsigned len)
{
    cudaDeviceProp d{};
    if(cudaGetDeviceProperties(&d,p->device)!=cudaSuccess) return 0;
    snprintf(name,len,"%s",d.name);
    if(!d.luidDeviceNodeMask) return 0;
    memcpy(luid,d.luid,8);
    return 1;
}

EXPORT int v7_open(Lane **out,const char *filter,unsigned batch,unsigned stride,
                   unsigned char **host,unsigned char **matches)
{
    int n=0,selected=-1;
    long long best=-1;
    CHECK(cudaGetDeviceCount(&n));
    cudaDeviceProp winner{};
    for(int i=0;i<n;i++){
        cudaDeviceProp d{};
        if(cudaGetDeviceProperties(&d,i)!=cudaSuccess ||
           (filter && *filter && _stricmp(filter,"Auto") && !strstr(d.name,filter)) ||
           d.maxThreadsPerBlock<128 || d.sharedMemPerBlock<16896 ||
           d.major<7 || d.computeMode==cudaComputeModeProhibited) continue;
        long long score=(long long)d.multiProcessorCount*1000000+d.totalGlobalMem/1048576;
        if(score>best){winner=d;selected=i;best=score;}
    }
    if(selected<0) return 0;
    CHECK(cudaSetDevice(selected));
    size_t freeBytes,total;
    CHECK(cudaMemGetInfo(&freeBytes,&total));
    if((size_t)batch*(32772+65536+stride)>freeBytes/2) return 0;
    Lane *p=*out=new(std::nothrow) Lane{};
    if(!p) return 0;
    // Caller always closes a partially initialized lane.
    p->device=selected;
    p->stride=stride;
    CHECK(cudaStreamCreateWithFlags(&p->stream,cudaStreamNonBlocking));
    CHECK(cudaMalloc(&p->input,batch*32772u));
    CHECK(cudaMalloc(&p->links,batch*65536u));
    CHECK(cudaMalloc(&p->output,batch*stride));
    CHECK(cudaMallocHost(&p->host,batch*32772u));
    CHECK(cudaMallocHost(&p->matches,batch*stride));
    *host=p->host;
    *matches=p->matches;
    fwprintf(stderr,L"[wim-gpu] v7 device=%hs backend=CUDA SM=%d.%d units=%d\n",
             winner.name,winner.major,winner.minor,winner.multiProcessorCount);
    return 1;
}

EXPORT int v71_submit(Lane *p,unsigned count,unsigned depth,unsigned score,unsigned flags,unsigned width,unsigned transfer)
{
    CHECK(cudaSetDevice(p->device));
    CHECK(cudaMemcpyAsync(p->input,p->host,count*32772u,cudaMemcpyHostToDevice,p->stream));
    build_links<<<count*4,128,0,p->stream>>>(p->input,p->links,(unsigned *)p->output,0);
    CHECK(cudaGetLastError());
    search_lzx<<<count*32768u/width,width,0,p->stream>>>(p->input,p->links,p->output,depth,score,0,flags);
    CHECK(cudaGetLastError());
    CHECK(cudaMemcpyAsync(p->matches,p->output,transfer,cudaMemcpyDeviceToHost,p->stream));
    return 1;
}

EXPORT int v7_wait(Lane *p)
{
    CHECK(cudaSetDevice(p->device));
    CHECK(cudaStreamSynchronize(p->stream));
    return 1;
}

EXPORT int v7_links(Lane *p,unsigned i,unsigned n,unsigned short *dest)
{
    CHECK(cudaSetDevice(p->device));
    CHECK(cudaMemcpy(dest,p->links+i*32768u,n*2u,cudaMemcpyDeviceToHost));
    return 1;
}
