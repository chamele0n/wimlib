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
    struct decode_lanes *team;
    struct list_head pending;
    unsigned long long sequence;
    int active;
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
    q->failed=resident_run(q->gpu,&q->b);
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
    const char *automatic=getenv("WIMLIB_GPU_VERIFY_CHOOSE");
    int choose=!compare && automatic && !strcmp(automatic,"1");
    int ret=0,failed=0,stop=0;
    struct verify76 *slots[8]={0};
    LIST_HEAD(independent);
    struct list_head bins[3];
    unsigned limit=resident_limit(),samples=0,slow=0,allocated=0,ceiling=8;
    unsigned active=0,peak=0,bin=0;
    unsigned long long cpu_ns=0,gpu_ns=0,concurrent=0,stolen=0;
    unsigned long long matched=0,verified=0,submitted=0,reordered=0,high=0;
    unsigned long long start=0,resume=0;
    /* Compare elapsed hybrid work against the serial CPU cost for those
     * same resources. CPU helpers already check independent streams once.
     * Only GPU candidates in a measured window need a reference replay. */
    LIST_HEAD(reference);
    const char *warm=getenv("WIMLIB_GPU_VERIFY_WARM");
    int prior=choose?hint_load(&ctx->hint,ctx->progress->verify_streams.wimfile,g):0;
    if(prior==2){
        fwprintf(stderr,L"[verify-policy] cached CPU, verifying all streams on CPU\n");
        resident_close(g);
        return 0;
    }
    if(prior==1)resident_warm(g);
    int cached=choose && (prior==1 || (warm && !strcmp(warm,"1")));
    unsigned long long next_probe=cached?32:0,probe_start=0,helper_ns=0;
    unsigned long long window_bytes=0,measured=0;
    unsigned probe_left=0,rotation=0;
    int probing=0;
    for(int j=0;j<3;j++)INIT_LIST_HEAD(&bins[j]);
    ret=sort_blob_list_by_sequential_order(list,offsetof(struct blob_descriptor,extraction_list));
    /* Each descriptor belongs to exactly one list. Never subdivide a shared
     * resource. Preserve file order within each size class. */
    if(!ret)for(struct list_head *p=list->next,*next;p!=list;p=next){
        next=p->next;
        struct blob_descriptor *b=list_entry(p,struct blob_descriptor,extraction_list);
        if(eligible77(b,limit))
            list_move_tail(p,&bins[b->size<=32768?0:b->size<=131072?1:2]);
        else if(b->blob_location==BLOB_IN_WIM && b->size &&
                b->size==b->rdesc->uncompressed_size && b->size<=(64u<<20))
            list_move_tail(p,&independent);
    }
    while(!ret){
        unsigned capacity=resident_capacity(g),depth=resident_depth(g);
        if(depth>ceiling)depth=ceiling;
        /* Retire any completed job. Only the caller touches progress, file
         * handles and lists. A sequence gap is diagnostic, never a barrier. */
        for(unsigned i=0;i<allocated && !ret;i++){
            struct verify76 *q=slots[i];
            if(!q->active || !wgpu_team_ready(q->team))continue;
            wgpu_team_wait(q->team);
            q->active=0;active--;

            if(q->sequence<high)reordered++;
            else high=q->sequence;
            if(q->failed){
                failed=stop=1;
                list_splice_tail(&q->pending,list);
                fwprintf(stderr,L"[resident] device failure, returning pending work to CPU\n");
                continue;
            }
            ret=flush76(q,ctx);
            if(ret)break;
            list_splice_tail(&q->pending,probing?&reference:list);
        }
        if(probing && !active && (!probe_left || stop) && !ret){
            if(!list_empty(&reference)){
                unsigned long long before=wgpu_now();
                if(start){
                    unsigned duty=resident_duty(g);
                    resume=before+(before-start)*(100-duty)/duty;
                    start=0;
                }
                ret=cpu77(&reference,ctx);
                if(ret)break;
                INIT_LIST_HEAD(&reference);
                unsigned long long cost=helper_ns+wgpu_now()-before;
                unsigned long long elapsed=before-probe_start;
                if(!failed && elapsed && cost){
                    cpu_ns+=cost;gpu_ns+=elapsed;samples++;measured+=window_bytes;
                    slow=(double)elapsed>1.03*cost?slow+1:0;
                    fwprintf(stderr,L"[verify-window] bytes=%llu cpuNs=%llu hybridNs=%llu helperNs=%llu slow=%u\n",
                        window_bytes,cost,elapsed,helper_ns,slow);
                    if(slow>=3 || (samples==3 && (double)gpu_ns>1.08*cpu_ns))stop=1;
                }
            }
            probing=0;
            next_probe=submitted+(samples<3 && !cached?12:32);
        }
        /* Release idle high-water slots after pressure reduces the target.
         * A child folds its counters into lane zero only when it is idle. */
        if(!active)while(allocated>depth && allocated>1){
            struct verify76 *q=slots[--allocated];
            matched+=q->matched;verified+=q->verified;
            wgpu_team_free(q->team);resident_close(q->gpu);FREE(q);
        }
        bin=0;
        unsigned first_bin=probing?rotation%3:0;
        while(bin<3 && list_empty(&bins[(bin+first_bin)%3]))bin++;
        if(bin<3)bin=(bin+first_bin)%3;
        if(bin==3 && probing){probe_left=0;if(!active)continue;}
        if(ret || (!active && (stop || bin==3)))break;
        /* Pace the union of busy intervals, not each queue independently.
         * Bound bursts and drain before a calibration batch or cooldown. */
        unsigned long long now=wgpu_now();
        int due=choose && !probing && submitted>=next_probe;
        if(!active && start){
            unsigned duty=resident_duty(g);
            resume=now+(now-start)*(100-duty)/duty;
            start=0;
        }
        if(!stop && due && !active && now>=resume){
            /* Bound duplicate reference work even at depth eight. */
            probing=1;probe_left=depth<3?depth:3;probe_start=now;
            window_bytes=helper_ns=0;
            continue;
        }
        if(probing && active && (active>=depth || now-start>=250000000ULL))
            probe_left=0;
        if(!stop && bin<3 && active<depth && now>=resume && !due &&
           (!probing || probe_left) && (!active || now-start<250000000ULL)){
            unsigned i=0;
            while(i<allocated && slots[i]->active)i++;
            if(i==allocated){
                struct verify76 *q=CALLOC(1,sizeof(*q));
                if(q){
                    q->team=wgpu_team_create();
                    wgpu_team_watch(q->team);
                    q->gpu=i?(q->team?resident_lane(g):NULL):g;
                }
                if(!q || !q->gpu){
                    if(q){wgpu_team_free(q->team);FREE(q);}
                    ceiling=i;
                    if(!i)failed=stop=1;
                    continue;
                }
                slots[allocated++]=q;
            }
            struct verify76 *q=slots[i];
            q->capacity=capacity;q->crosscheck=compare || probing;
            INIT_LIST_HEAD(&q->pending);
            while(!list_empty(&bins[bin])){
                struct list_head *p=bins[bin].next;
                unsigned before=q->b.streams;
                if(queue76(q,list_entry(p,struct blob_descriptor,extraction_list)))break;
                list_move_tail(p,before==q->b.streams?list:&q->pending);
            }
            if(!q->b.streams)continue;
            if(probing){
                probe_left--;rotation=bin+1;
                window_bytes+=q->b.output;
            }
            if(!active)start=wgpu_now();
            q->sequence=++submitted;q->active=1;
            wgpu_team_start(q->team,dispatch77,q,1,1);
            if(++active>peak)peak=active;
            continue;
        }
        if(!stop && (!probing || active)){
            LIST_HEAD(cpu);
            unsigned long long bytes=0;
            struct list_head *src=&independent;
            /* Steal only unsubmitted work, leaving the current GPU bin
             * untouched until independent CPU resources are exhausted. */
            if(list_empty(src) && bin<3 && active && !compare && !probing)src=&bins[bin];
            while(!list_empty(src) && bytes<(8u<<20)){
                struct blob_descriptor *b=list_entry(src->next,struct blob_descriptor,extraction_list);
                if(bytes+b->size>(64u<<20))break;
                bytes+=b->size;
                list_move_tail(src->next,&cpu);
            }
            if(bytes){
                unsigned long long before=wgpu_now();
                ret=cpu77(&cpu,ctx);
                if(probing){helper_ns+=wgpu_now()-before;window_bytes+=bytes;}
                if(src!=&independent)stolen+=bytes;
                if(active){concurrent+=bytes;LIVE_ADD(LV_VCPU,bytes);}
                continue;
            }
        }
        if(active){
            struct decode_lanes *teams[8];
            unsigned n=0;
            for(unsigned i=0;i<allocated;i++)if(slots[i]->active)teams[n++]=slots[i]->team;
            wgpu_wait_any(teams,n);
        }else resident_pause(1);
    }
    /* Join even on cancellation or digest failure before releasing memory.
     * Child queues share the parent's program and context. */
    for(unsigned i=0;i<allocated;i++)if(slots[i]->active)wgpu_team_wait(slots[i]->team);
    while(allocated){
        struct verify76 *q=slots[--allocated];
        wgpu_team_free(q->team);
        matched+=q->matched;verified+=q->verified;
        if(q->gpu!=g)resident_close(q->gpu);
        FREE(q);
    }
    list_splice_tail(&independent,list);
    for(int i=0;i<3;i++)list_splice_tail(&bins[i],list);
    fwprintf(stderr,L"[verify-policy] warm=%d measuredBytes=%llu slow=%u\n",cached,measured,slow);
    fwprintf(stderr,L"[resident-queue] peak=%u submitted=%llu reordered=%llu stolenBytes=%llu\n",
        peak,submitted,reordered,stolen);
    fwprintf(stderr,L"[resident-choice] mode=%ls samples=%u cpuNs=%llu gpuNs=%llu concurrentBytes=%llu limitKiB=%u\n",
        failed?L"fallback":compare?L"crosscheck":!choose?L"forced":
        stop?L"cpu":!submitted?L"unavailable":L"hybrid",samples,cpu_ns,gpu_ns,concurrent,limit/1024);
    fwprintf(stderr,L"[resident] streams=%llu verified=%llu crosscheck=%d failed=%d totalBytes=%llu\n",
        matched,verified,compare,failed,(unsigned long long)ctx->progress->verify_streams.total_bytes);
    if(!ret && choose && !failed && !resident_skipped(g) &&
       samples>=3 && measured>=(16ULL<<20) && cpu_ns && gpu_ns){
        if(!stop && cpu_ns>1.03*gpu_ns)ctx->hint.decision=1;
        if(stop && gpu_ns>1.15*cpu_ns)ctx->hint.decision=2;
    }
    if(!ret && compare && (!matched || failed))ret=WIMLIB_ERR_UNSUPPORTED;
    resident_close(g);
    return ret;
}
