/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Windows standalone test of list ownership, selection and error paths. */
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include "../include/wimlib/list.h"
#include "../src/gpu_io.h"
#define container_of(p,t,m) ((t *)((char *)(p)-offsetof(t,m)))
#define BLOB_IN_WIM 1
#define WIM_RESHDR_FLAG_COMPRESSED 2
#define WIMLIB_COMPRESSION_TYPE_LZX 3
#define WIMLIB_ERR_INVALID_RESOURCE_HASH 4
#define WIMLIB_ERR_UNSUPPORTED 5
#define WIMLIB_ERR_NOMEM 6
#define VERIFY_BLOB_HASHES 1
#define BLOB_LIST_ALREADY_SORTED 2
#define CALLOC calloc
#define FREE free
#define LIVE_ADD(k,v) ((void)0)
#define le32_to_cpu(x) (x)
#define hashes_equal(a,b) (!memcmp(a,b,20))
#define sort_blob_list_by_sequential_order(l,o) 0
typedef unsigned char u8;
typedef unsigned le32;
struct wim_resource_descriptor {
    unsigned is_pipable,uncompressed_size,flags,chunk_size,compression_type,size_in_wim,offset_in_wim;
    struct file {int in_fd;} *wim;
};
struct blob_descriptor {
    unsigned blob_location,size,offset_in_res,unhashed,corrupted;
    struct wim_resource_descriptor *rdesc;
    struct list_head extraction_list;
    unsigned char hash[20];
    unsigned visits;
};
#include "../src/verify_hint.h"
int resident_identity(struct resident76 *g,char *s,char *d,unsigned n){return 0;}
int resident_skipped(struct resident76 *g){return 0;}
void resident_warm(struct resident76 *g){}
struct verify_blob_list_ctx {
    struct progress {struct {unsigned total_bytes;const wchar_t *wimfile;}verify_streams;} *progress;
    struct verify_hint hint;
};
static int scenario,jobs,reads,waiting;
static unsigned long long ticks;
static int verify_continue_blob(struct blob_descriptor *b,int off,void *p,size_t n,struct verify_blob_list_ctx *ctx)
{
    assert(!b->visits++ && b->size==n);
    return scenario==6?9:0;
}
struct read_blob_callbacks {
    int (*continue_blob)(struct blob_descriptor *,int,void *,size_t,struct verify_blob_list_ctx *);
    struct verify_blob_list_ctx *ctx;
};
static int read_blob_list(struct list_head *list,size_t offset,struct read_blob_callbacks *cb,int flags)
{
    ticks+=50;
    for(struct list_head *p=list->next;p!=list;p=p->next){
        struct blob_descriptor *b=list_entry(p,struct blob_descriptor,extraction_list);
        reads++;
        int rc=cb->continue_blob(b,0,NULL,b->size,cb->ctx);
        if(rc)return rc;
    }
    return 0;
}
static int full_pread(int *fd,u8 *p,unsigned size,unsigned pos){return scenario==7;}
unsigned long long wgpu_io_start(void){return 0;}
void wgpu_io_stop(unsigned k,unsigned long long t){}
unsigned long long wgpu_now(void){return ++ticks;}
struct resident76 *resident_open(void){return scenario>=13?NULL:(struct resident76 *)&jobs;}
void resident_close(struct resident76 *g){assert(!waiting);}
unsigned resident_limit(void){return 262144;}
unsigned resident_capacity(struct resident76 *g){return 2;}
struct decode_lanes {int busy,delay;};
struct resident76 *resident_lane(struct resident76 *p){return (struct resident76 *)&reads;}
unsigned resident_depth(struct resident76 *g){return scenario>=9?4:1;}
unsigned resident_duty(struct resident76 *g){return 80;}
void resident_pause(unsigned ms){ticks+=ms;}
void wgpu_team_watch(struct decode_lanes *t){assert(t);}
void wgpu_wait_any(struct decode_lanes **teams,unsigned n){assert(n && teams[0]);ticks++;}
struct decode_lanes *wgpu_team_create(void){return calloc(1,sizeof(struct decode_lanes));}
void wgpu_team_start(struct decode_lanes *t,void (*fn)(void *,unsigned),void *p,unsigned n,int bg)
{assert(!t->busy);t->busy=1;t->delay=scenario>=9 && jobs==0?8:0;waiting++;fn(p,0);}
int wgpu_team_ready(struct decode_lanes *t){return t->delay--<=0;}
void wgpu_team_wait(struct decode_lanes *t){assert(t->busy);t->busy=0;waiting--;}
void wgpu_team_free(struct decode_lanes *t){assert(!t->busy);free(t);}
int resident_run(struct resident76 *g,struct resident_batch *b)
{
    jobs++;
    ticks+=scenario==3?100:10;
    memset(b->ok,1,b->chunks);
    if(scenario==4)b->ok[0]=0;
    if(scenario==5 || (scenario==10 && jobs==2))b->hashes[0][0]=1;
    return scenario==2 && jobs==2;
}
#include "../src/verify_resident.h"
int main(void)
{
    _putenv("WIMLIB_GPU_RESIDENT=1");
    for(scenario=0;scenario<=14;scenario++){
        _putenv(scenario==1 || scenario==9 || scenario==14?"WIMLIB_GPU_CROSSCHECK=1":"WIMLIB_GPU_CROSSCHECK=0");
        _putenv(scenario==3 || scenario==8 || scenario>=11?"WIMLIB_GPU_VERIFY_CHOOSE=1":"WIMLIB_GPU_VERIFY_CHOOSE=0");
        _putenv(scenario==12?"WIMLIB_GPU_VERIFY_WARM=1":"WIMLIB_GPU_VERIFY_WARM=0");
        jobs=reads=0;
        LIST_HEAD(list);
        struct file f={0};
        struct wim_resource_descriptor r={0,32,2,32768,3,32,0,&f};
        struct wim_resource_descriptor cpu=r;cpu.flags=0;
        int count=scenario==3 || scenario==8?82:12;
        struct blob_descriptor b[82]={0};
        struct progress progress={{(unsigned)count*32}};
        struct verify_blob_list_ctx ctx={&progress};
        for(int i=0;i<count;i++){
            b[i].blob_location=1;
            b[i].size=32;b[i].rdesc=i<count-2?&r:&cpu;
            list_add_tail(&b[i].extraction_list,&list);
        }
        int rc=verify_resident76(&list,&ctx);
        if(scenario==14){assert(rc==WIMLIB_ERR_UNSUPPORTED);continue;}
        if(scenario==13){assert(!rc && !jobs && !cpu77(&list,&ctx) && reads==count);continue;}
        if(scenario==5 || scenario==10){assert(rc==4);continue;}
        if(scenario==6){assert(rc==9);continue;}
        assert(!rc && !cpu77(&list,&ctx));
        for(int i=0;i<count;i++)assert(b[i].visits==1);
        int expected[]={2,12,10,34,7,0,0,12,8,12,0,8,2};
        assert(reads==expected[scenario]);
        if(scenario==3)assert(jobs==27);
        if(scenario==8)assert(jobs==40);
        if(scenario>=11)assert(jobs==5);
    }
    puts("Verification scheduling and fallback passed.");
    return 0;
}
