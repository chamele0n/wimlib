/* SPDX-License-Identifier: LGPL-2.1-or-later */
/* Only verify owns this temporary list. An eligible stream is removed only
 * after its full decoded digest matches. All others follow read_blob_list. */
struct verify76 {
    struct resident_batch b;
    struct blob_descriptor *blob[RES_COUNT];
    unsigned first[RES_COUNT];
    unsigned long long verified, matched;
    int crosscheck,failed;
    unsigned capacity;
    struct resident76 *gpu;
    unsigned long long busy;
};
static int eligible77(struct blob_descriptor *blob,unsigned limit)
{
    if(blob->blob_location!=BLOB_IN_WIM || !blob->size || blob->size>limit ||
       blob->offset_in_res || blob->unhashed)return 0;
    const struct wim_resource_descriptor *r=blob->rdesc;
    if(r->is_pipable || r->uncompressed_size!=blob->size ||
       r->flags!=WIM_RESHDR_FLAG_COMPRESSED || r->chunk_size!=32768 ||
       r->compression_type!=WIMLIB_COMPRESSION_TYPE_LZX ||
       !r->size_in_wim || r->size_in_wim>limit+124 ||
       r->offset_in_wim>0x7fffffffffffffffULL-r->size_in_wim)return 0;
    return 1;
}
static int
queue76(struct verify76 *q, struct blob_descriptor *blob)
{
    struct resident_batch *b=&q->b;
    const struct wim_resource_descriptor *r=blob->rdesc;
    unsigned n=(unsigned)((blob->size+32767)/32768), header=4*(n-1);
    if(r->size_in_wim<=header)return 0;
    if(b->chunks+n>q->capacity || b->output+blob->size>RES_BYTES ||
       b->bytes+r->size_in_wim>RES_BYTES)return 1;
    u8 *p=b->input+b->bytes;
    unsigned long long tick=wgpu_io_start();
    int ret=full_pread(&r->wim->in_fd,p,r->size_in_wim,r->offset_in_wim);
    wgpu_io_stop(0,tick);
    if(ret)return 0;
    unsigned prev=0, size=(unsigned)r->size_in_wim-header;
    for(unsigned k=0;k<n;k++){
        unsigned end=size;
        if(k+1<n){
            le32 field;
            memcpy(&field,p+k*4,4);
            end=le32_to_cpu(field);
        }
        unsigned len=(unsigned)blob->size-k*32768;
        if(len>32768)len=32768;
        if(end<=prev || end>size || end-prev>len)return 0;
        unsigned *d=b->desc[b->chunks+k];
        d[0]=b->bytes+header+prev;d[1]=end-prev;
        d[2]=b->output+k*32768;d[3]=len;
        prev=end;
    }
    unsigned j=b->streams++;
    q->blob[j]=blob;q->first[j]=b->chunks;
    b->ranges[j][0]=b->output;b->ranges[j][1]=(unsigned)blob->size;
    b->chunks+=n;b->output+=(unsigned)blob->size;b->bytes+=(unsigned)r->size_in_wim;
    return 0;
}
static void dispatch77(void *opaque,unsigned index)
{
    (void)index;
    struct verify76 *q=opaque;
    resident_pace(q->gpu);
    unsigned long long start=wgpu_now();
    q->failed=resident_run(q->gpu,&q->b);
    q->busy=wgpu_now()-start;
}

static int cpu77(struct list_head *list,struct verify_blob_list_ctx *ctx)
{
    struct read_blob_callbacks cb={.continue_blob=verify_continue_blob,.ctx=ctx};
    return read_blob_list(list,offsetof(struct blob_descriptor,extraction_list),
                          &cb,VERIFY_BLOB_HASHES|BLOB_LIST_ALREADY_SORTED);
}

static int
flush76(struct verify76 *q,struct verify_blob_list_ctx *ctx)
{
    struct resident_batch *b=&q->b;
    if(!b->streams)return 0;
    for(unsigned j=0;j<b->streams;j++){
        struct blob_descriptor *blob=q->blob[j];
        unsigned end=j+1<b->streams?q->first[j+1]:b->chunks;
        unsigned k=q->first[j];
        while(k<end && b->ok[k])k++;
        if(k<end)continue;
        if(!hashes_equal(b->hashes[j],blob->hash)){
            fwprintf(stderr,L"[resident] digest mismatch, verification aborted\n");
            return WIMLIB_ERR_INVALID_RESOURCE_HASH;
        }
        q->verified+=blob->size;q->matched++;
        if(q->crosscheck)continue;
        blob->corrupted=0;
        list_del(&blob->extraction_list);
        LIVE_ADD(LV_DECODE,blob->size);
        int ret=verify_continue_blob(blob,0,NULL,(size_t)blob->size,ctx);
        if(ret)return ret;
    }
    b->streams=b->chunks=b->output=b->bytes=0;
    return 0;
}
static int
verify_resident76(struct list_head *list,struct verify_blob_list_ctx *ctx)
{
    const char *request=getenv("WIMLIB_GPU_RESIDENT");
    if(!request || strcmp(request,"1"))return 0;
    const char *mode=getenv("WIMLIB_GPU_CROSSCHECK");
    int compare=mode && !strcmp(mode,"1");
    struct resident76 *g=resident_open();
    if(!g)return compare?WIMLIB_ERR_UNSUPPORTED:0;
    struct verify76 *q=CALLOC(1,sizeof(*q));
    int ret=0,failed=0;
    const char *automatic=getenv("WIMLIB_GPU_VERIFY_CHOOSE");
    int choose=!compare && automatic && !strcmp(automatic,"1");
    if(q){
        LIST_HEAD(candidates);
        LIST_HEAD(independent);
        struct decode_lanes *team=wgpu_team_create();
        unsigned limit=resident_limit(),samples=0,slow=0,round=0;
        unsigned long long cpu_ns=0,gpu_ns=0,concurrent=0,target=16u<<20;
        q->gpu=g;
        ret=sort_blob_list_by_sequential_order(list,offsetof(struct blob_descriptor,extraction_list));
        /* Only the caller owns file handles, lists and progress callbacks.
         * A worker consumes one immutable copy of compressed input. */
        if(!ret)for(struct list_head *p=list->next,*next;p!=list;p=next){
            next=p->next;
            struct blob_descriptor *b=list_entry(p,struct blob_descriptor,extraction_list);
            if(eligible77(b,limit))
                list_move_tail(p,&candidates);
            else if(team && b->blob_location==BLOB_IN_WIM && b->size &&
                    b->size==b->rdesc->uncompressed_size && b->size<=(64u<<20))
                list_move_tail(p,&independent);
        }
        while(!ret && !list_empty(&candidates)){
            LIST_HEAD(pending);
            LIST_HEAD(cpu);
            q->capacity=resident_capacity(g);
            int probe=choose && (samples<3 || round%16==0);
            q->crosscheck=compare || probe;
            unsigned long long start=wgpu_now();
            while(!list_empty(&candidates)){
                struct list_head *p=candidates.next;
                unsigned before=q->b.streams;
                if(queue76(q,list_entry(p,struct blob_descriptor,extraction_list)))break;
                list_move_tail(p,before==q->b.streams?list:&pending);
            }
            if(!q->b.streams)break;
            unsigned long long io=wgpu_now()-start;
            unsigned long long bytes=0;
            if(!probe)while(!list_empty(&independent) && bytes<target){
                struct blob_descriptor *b=list_entry(independent.next,struct blob_descriptor,extraction_list);
                if(bytes+b->size>(64u<<20))break;
                bytes+=b->size;
                list_move_tail(independent.next,&cpu);
            }
            start=wgpu_now();
            wgpu_team_start(team,dispatch77,q,1,1);
            if(bytes)ret=cpu77(&cpu,ctx);
            unsigned long long elapsed=wgpu_now()-start;
            wgpu_team_wait(team);
            unsigned long long scheduled=wgpu_now()-start;
            if(ret)break;
            if(q->failed){
                failed=1;
                list_splice_tail(&pending,list);
                fwprintf(stderr,L"[resident] device failure, remaining streams on CPU\n");
                break;
            }
            if(bytes && elapsed){
                concurrent+=bytes;
                LIVE_ADD(LV_VCPU,bytes);
                /* Match the next CPU portion to the measured GPU interval. */
                double estimate=(double)bytes*q->busy/elapsed;
                target=(target+(unsigned long long)(estimate>(64u<<20)?(64u<<20):estimate))/2;
                if(target<(1u<<20))target=1u<<20;
            }
            ret=flush76(q,ctx);
            if(ret)break;
            if(probe){
                /* Verify identical streams twice, publish CPU progress once.
                 * Charge input preparation to GPU and include remaining pacing delays. */
                start=wgpu_now();
                ret=cpu77(&pending,ctx);
                if(ret)break;
                unsigned long long cost=wgpu_now()-start;
                cpu_ns+=cost;gpu_ns+=scheduled+io;samples++;
                slow=scheduled+io>=cost?slow+1:0;
                if((samples==3 && gpu_ns>=cpu_ns) || slow>=3)break;
            }else list_splice_tail(&pending,list);
            round++;
        }
        list_splice_tail(&independent,list);
        list_splice_tail(&candidates,list);
        wgpu_team_free(team);
        fwprintf(stderr,L"[resident-choice] mode=%ls samples=%u cpuNs=%llu gpuNs=%llu concurrentBytes=%llu limitKiB=%u\n",
            failed?L"fallback":compare?L"crosscheck":!choose?L"forced":
            (samples<3 || slow>=3 || !round || (samples==3 && gpu_ns>=cpu_ns))?L"cpu":L"hybrid",
            samples,cpu_ns,gpu_ns,concurrent,limit/1024);
        q->crosscheck=compare;
        fwprintf(stderr,L"[resident] streams=%llu verified=%llu crosscheck=%d failed=%d totalBytes=%llu\n",
                 q->matched,q->verified,q->crosscheck,failed,
                 (unsigned long long)ctx->progress->verify_streams.total_bytes);
        if(!ret && compare && (!q->matched || failed)){
            fwprintf(stderr,L"[resident] cross-check requires a working GPU and eligible resources\n");
            ret=WIMLIB_ERR_UNSUPPORTED;
        }
        FREE(q);
    }else if(compare)ret=WIMLIB_ERR_NOMEM;
    resident_close(g);
    return ret;
}
