/* SPDX-License-Identifier: LGPL-2.1-or-later */
#include <string.h>
/* Pipeline reads on the caller, execute independent jobs in the pool and
 * retire by table index. Each slot owns its input until the join. */
struct integrity_slot78 {
    struct decode_lanes *team;
    u8 *data;
    size_t size;
    u8 digest[SHA1_HASH_SIZE];
};
static void digest78(void *p,unsigned unused)
{
    struct integrity_slot78 *s=p;
    (void)unused;
    sha1(s->data,s->size,s->digest);
}
struct integrity76 {
    struct integrity_slot78 slots[4];
    u32 next;
    int pipeline;
    struct decode_lanes *team;
    u8 *data;
    size_t size;
    u32 first,count,width;
    u8 hash[4][SHA1_HASH_SIZE];
};
static void integrity_worker76(void *p,unsigned i)
{
    struct integrity76 *a=p;
    sha1(a->data+i*a->size,a->size,a->hash[i]);
}
static void integrity_start76(struct integrity76 *a,size_t size,u32 count)
{
    const char *v=getenv("WIMLIB_GPU_INTEGRITY_THREADS");
    unsigned width=v?(unsigned)strtoul(v,NULL,10):4;
    if(width<2 || width>4 || count<width || !size || size>INTEGRITY_CHUNK_SIZE)return;
    a->data=MALLOC(width*size);
    if(a->data){
        a->size=size;a->width=width;
        const char *pipeline=getenv("WIMLIB_GPU_PIPE_INTEGRITY");
        if(!pipeline || !strcmp(pipeline,"1")){
            a->pipeline=1;
            for(unsigned i=0;i<width;i++){
                a->slots[i].team=wgpu_team_create();
                a->slots[i].data=a->data+i*size;
                a->slots[i].size=size;
            }
        }else a->team=wgpu_team_create();
    }
}
static void integrity_end76(struct integrity76 *a)
{
    if(a->pipeline)for(unsigned i=0;i<a->width;i++)wgpu_team_free(a->slots[i].team);
    wgpu_team_free(a->team);
    FREE(a->data);
}
static int grouped76(struct integrity76 *a,struct filedes *fd,size_t size,
                     off_t offset,u8 *out,u32 index,u32 total)
{
    if(!a->data || size!=a->size || index+1==total)
        return calculate_chunk_sha1(fd,size,offset,out);
    if(a->pipeline){
        while(a->next<total-1 && a->next-index<a->width){
            struct integrity_slot78 *s=&a->slots[a->next%a->width];
            off_t pos=offset+(off_t)(a->next-index)*size;
            int ret=full_pread(fd,s->data,size,pos);
            if(ret)return ret;
            wgpu_team_start(s->team,digest78,s,1,1);
            a->next++;
        }
        struct integrity_slot78 *s=&a->slots[index%a->width];
        wgpu_team_wait(s->team);
        copy_hash(out,s->digest);
        return 0;
    }
    if(!a->count || index<a->first || index-a->first>=a->count){
        a->first=index;a->count=min(a->width,total-1-index);
        int ret=full_pread(fd,a->data,a->count*size,offset);
        if(ret)return ret;
        wgpu_team_start(a->team,integrity_worker76,a,a->count,0);
        wgpu_team_wait(a->team);
    }
    copy_hash(out,a->hash[index-a->first]);
    return 0;
}
