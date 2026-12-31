/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Standalone Windows test. Link adaptive.c, bcrypt, pdh, dxgi and psapi. */
#include "../src/lzx_gpu.c"
#include <bcrypt.h>
#include <assert.h>
static clGetEventProfilingInfo_fn real_info;
static int transient;
static cl_int CL_API_CALL delayed_info(cl_event e,cl_profiling_info key,size_t n,void *out,size_t *size)
{
    if(transient>0){transient--;return CL_PROFILING_INFO_NOT_AVAILABLE;}
    return real_info(e,key,n,out,size);
}
struct test_job {struct resident76 *lane;struct resident_batch *batch;int rc;};
static void run_job(void *opaque,unsigned i)
{
    struct test_job *job=opaque;
    assert(i==0);
    job->rc=resident_run(job->lane,job->batch);
}
static unsigned bit;
static void emit(unsigned char *p,unsigned value,unsigned count)
{
    while(count--){
        unsigned at=(bit/16)*2+(bit%16<8);
        p[at]|=((value>>count)&1u)<<(7-bit%8);
        bit++;
    }
}
static void lens(unsigned char *p,unsigned n,int a,int b)
{
    for(int i=0;i<20;i++)emit(p,i==0 || i==16,4);
    for(int i=0;i<(int)n;i++)emit(p,i==a || i==b,1);
}
int main(void)
{
    _putenv("WIMLIB_GPU_RESIDENT=1");
    _putenv("WIMLIB_GPU_DISABLE_OPENCL=1");
    assert(!resident_open());
    _putenv("WIMLIB_GPU_DISABLE_OPENCL=0");
    struct resident76 *g=resident_open();
    if(!g)return 2;
    struct resident_batch *b=calloc(1,sizeof(*b));
    assert(b);
    unsigned char expected[65536],md[20];
    for(unsigned j=0;j<2;j++){
        unsigned char *p=b->input+b->bytes;
        bit=0;
        emit(p,j+1,3);emit(p,1,1);
        if(j)emit(p,0,24);
        lens(p,256,65,66);lens(p,240,-1,-1);lens(p,249,-1,-1);
        for(unsigned i=0;i<32768;i++){
            emit(p,i&1,1);
            expected[j*32768+i]=(unsigned char)(65+(i&1));
        }
        unsigned *d=b->desc[j];
        d[0]=b->bytes;d[1]=((bit+15)/16)*2;d[2]=j*32768;d[3]=32768;
        b->bytes+=d[1];
    }
    b->chunks=2;b->output=b->ranges[0][1]=65536;b->streams=1;
    BCRYPT_ALG_HANDLE alg;
    assert(!BCryptOpenAlgorithmProvider(&alg,BCRYPT_SHA1_ALGORITHM,NULL,0));
    assert(!BCryptHash(alg,NULL,0,expected,65536,md,20));
    assert(!resident_run(g,b) && b->ok[0] && b->ok[1] && !memcmp(md,b->hashes[0],20));
    real_info=g->r->clGetEventProfilingInfo;
    g->r->clGetEventProfilingInfo=delayed_info;
    transient=4;
    assert(!resident_run(g,b) && g->recovered>=1 && !memcmp(md,b->hashes[0],20));
    transient=6;
    assert(!resident_run(g,b) && g->missing>=1 && !memcmp(md,b->hashes[0],20));
    g->r->clGetEventProfilingInfo=real_info;
    /* Literal followed by recent-offset matches. */
    memset(b->input,0,1024);bit=0;
    emit(b->input,1,3);emit(b->input,0,1);emit(b->input,257,16);
    lens(b->input,256,65,-1);lens(b->input,240,0,-1);lens(b->input,249,-1,-1);
    emit(b->input,0,1);
    for(int i=0;i<128;i++)emit(b->input,1,1);
    b->chunks=1;
    b->bytes=b->desc[0][1]=((bit+15)/16)*2;
    b->output=b->desc[0][3]=b->ranges[0][1]=257;
    memset(expected,65,257);
    assert(!BCryptHash(alg,NULL,0,expected,257,md,20));
    assert(!resident_run(g,b) && b->ok[0] && !memcmp(md,b->hashes[0],20));
    /* An E8 with a translated positive target at position one. */
    memset(b->input,0,1024);bit=0;
    emit(b->input,1,3);emit(b->input,0,1);emit(b->input,512,16);
    lens(b->input,256,0,232);lens(b->input,240,-1,-1);lens(b->input,249,-1,-1);
    for(int i=0;i<512;i++)emit(b->input,i==1,1);
    b->bytes=b->desc[0][1]=((bit+15)/16)*2;
    b->output=b->desc[0][3]=b->ranges[0][1]=512;
    memset(expected,0,512);expected[1]=232;memset(expected+2,255,4);
    assert(!BCryptHash(alg,NULL,0,expected,512,md,20));
    assert(!resident_run(g,b) && b->ok[0] && !memcmp(md,b->hashes[0],20));
    b->input[1]=0;
    assert(!resident_run(g,b) && !b->ok[0]);
    b->chunks=b->streams=1;
    b->desc[0][2]=0;
    memset(b->input,0xe8,128);
    for(unsigned i=1;i<=128;i++){
        b->bytes=b->output=b->desc[0][1]=b->desc[0][3]=b->ranges[0][1]=i;
        assert(!BCryptHash(alg,NULL,0,b->input,i,md,20));
        assert(!resident_run(g,b) && b->ok[0] && !memcmp(md,b->hashes[0],20));
    }
    /* Exercise the optional 1 MiB stream boundary with 32 raw chunks. */
    b->bytes=b->output=b->ranges[0][1]=RES_LIMIT;
    b->chunks=32;
    for(unsigned i=0;i<32;i++){
        b->desc[i][0]=b->desc[i][2]=i*32768;
        b->desc[i][1]=b->desc[i][3]=32768;
    }
    assert(!BCryptHash(alg,NULL,0,b->input,RES_LIMIT,md,20));
    assert(!resident_run(g,b) && !memcmp(md,b->hashes[0],20));
    struct resident76 *child=resident_lane(g);
    struct resident_batch *other=malloc(sizeof(*other));
    assert(child && other);
    memcpy(other,b,sizeof(*b));
    other->input[0]^=1;
    unsigned char md2[20];
    assert(!BCryptHash(alg,NULL,0,other->input,RES_LIMIT,md2,20));
    struct test_job jobs[2]={{g,b,-1},{child,other,-1}};
    struct decode_lanes *teams[2]={wgpu_team_create(),wgpu_team_create()};
    assert(teams[0] && teams[1]);
    for(int i=0;i<2;i++)wgpu_team_watch(teams[i]);
    for(int i=0;i<2;i++)wgpu_team_start(teams[i],run_job,jobs+i,1,1);
    wgpu_wait_any(teams,2);
    for(int i=1;i>=0;i--){
        wgpu_team_wait(teams[i]);
        assert(wgpu_team_ready(teams[i]) && !jobs[i].rc);
        assert(!memcmp(jobs[i].batch->hashes[0],i?md2:md,20));
        wgpu_team_free(teams[i]);
    }
    resident_close(child);free(other);
    b->ranges[0][1]++;
    assert(resident_run(g,b)!=0);
    BCryptCloseAlgorithmProvider(alg,0);
    resident_close(g);free(b);
    puts("Resident decoder and independent Windows digest comparisons passed.");
    return 0;
}
