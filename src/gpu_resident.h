/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Included only in lzx_gpu.c. Separate program so the compression path never
 * compiles the experimental decoder. One synchronous, bounded verification queue. */
static const char resident_source[] =
"// WIM 32 KiB LZX, verbatim and aligned blocks. Other layouts retry on CPU.\n"
"// All workspace belongs to one independent chunk. Read high bits of LE words.\n"
"typedef struct { __global const uchar *src; uint end,bit,bad; } bits76;\n"
"uint take76(bits76 *s,uint n) {\n"
"    if(!n)return 0;\n"
"    if(s->bit+n>s->end){s->bad=1;return 0;}\n"
"    uint i=(s->bit>>4)*2, shift=s->bit&15;\n"
"    uint x=(uint)(s->src[i]+256u*s->src[i+1])<<16;\n"
"    if(shift+n>16)x|=s->src[i+2]+256u*s->src[i+3];\n"
"    s->bit+=n;\n"
"    return (x<<shift)>>(32-n);\n"
"}\n"
"typedef struct { ushort count[17]; __private ushort *symbol,*fast; } tree76;\n"
"int build76(tree76 *h,uchar *lens,uint n) {\n"
"    ushort next[17];\n"
"    for(uint j=0;j<=16;j++)h->count[j]=0;\n"
"    for(uint j=0;j<n;j++)h->count[lens[j]]++;\n"
"    int space=1;\n"
"    uint sum=0;\n"
"    for(uint j=1;j<=16;j++){\n"
"        space=space*2-h->count[j];\n"
"        if(space<0)return 0;\n"
"        next[j]=sum;sum+=h->count[j];\n"
"    }\n"
"    if(space && sum)return 0;\n"
"    for(uint j=0;j<n;j++)if(lens[j])h->symbol[next[lens[j]]++]=j;\n"
"    if(h->fast){\n"
"        uint p=0,b=0;\n"
"        for(uint j=1;j<=7;j++)for(uint i=0;i<h->count[j];i++){\n"
"            ushort code=(j<<9)|h->symbol[b++];\n"
"            for(uint r=0;r<(128u>>j);r++)h->fast[p++]=code;\n"
"        }\n"
"        while(p<128)h->fast[p++]=0;\n"
"    }\n"
"    return 1;\n"
"}\n"
"uint sym76(bits76 *s,tree76 *h){\n"
"    if(h->fast && s->bit+7<=s->end){\n"
"        uint v=h->fast[take76(s,7)];\n"
"        s->bit-=7;\n"
"        if(v){s->bit+=v>>9;return v&511;}\n"
"    }\n"
"    uint first=0,base=0,x=0;\n"
"    for(uint j=1;j<=16;j++){\n"
"        x=2*x+take76(s,1);\n"
"        if(x-first<h->count[j])return h->symbol[base+x-first];\n"
"        base+=h->count[j];first=2*(first+h->count[j]);\n"
"    }\n"
"    s->bad=1;return 0;\n"
"}\n"
"int lens76(bits76 *s,uchar *out,uint n,tree76 *tmp){\n"
"    uchar pre[20];\n"
"    for(uint i=0;i<20;i++)pre[i]=take76(s,4);\n"
"    if(!build76(tmp,pre,20))return 0;\n"
"    for(uint i=0;i<n;){\n"
"        uint k=sym76(s,tmp),repeat=1,val=0;\n"
"        if(k==17)repeat=4+take76(s,4);\n"
"        else if(k==18)repeat=20+take76(s,5);\n"
"        else{\n"
"            if(k==19){repeat=4+take76(s,1);k=sym76(s,tmp);}\n"
"            if(k>16)return 0;\n"
"            val=(out[i]+17-k)%17;\n"
"        }\n"
"        if(s->bad || repeat>n-i)return 0;\n"
"        while(repeat--)out[i++]=val;\n"
"    }\n"
"    return 1;\n"
"}\n"
"int expand76(__global const uchar *p,uint n,__global uchar *out,uint len){\n"
"    if(n==len){for(uint i=0;i<n;i++)out[i]=p[i];return 1;}\n"
"    bits76 s={p,(n&~1u)*8,0,0};\n"
"    uchar m[496]={0},l[249]={0},a[8];\n"
"    tree76 mainTree,lenTree,aligned;\n"
"    ushort symbols[765],prefix[256];\n"
"    mainTree.symbol=symbols;lenTree.symbol=symbols+496;aligned.symbol=symbols+745;\n"
"    mainTree.fast=prefix;lenTree.fast=prefix+128;aligned.fast=0;\n"
"    uint recent[3]={1,1,1},i=0;\n"
"    while(i<len){\n"
"        uint type=take76(&s,3);\n"
"        uint block=take76(&s,1)?32768:take76(&s,16);\n"
"        if(!block || block>len-i || (type!=1 && type!=2))return 0;\n"
"        uint end=i+block;\n"
"        if(type==2)for(uint j=0;j<8;j++)a[j]=take76(&s,3);\n"
"        if(!lens76(&s,m,256,&aligned) || !lens76(&s,m+256,240,&aligned) ||\n"
"           !lens76(&s,l,249,&aligned) || !build76(&mainTree,m,496) ||\n"
"           !build76(&lenTree,l,249) || (type==2 && !build76(&aligned,a,8)))return 0;\n"
"        while(i<end){\n"
"            uint sym=sym76(&s,&mainTree);\n"
"            if(s.bad)return 0;\n"
"            if(sym<256){out[i++]=sym;continue;}\n"
"            uint slot=(sym-256)>>3,run=(sym&7)+2,dist;\n"
"            if(run==9)run+=sym76(&s,&lenTree);\n"
"            if(slot<3){dist=recent[slot];recent[slot]=recent[0];}\n"
"            else{\n"
"                uint extra=(slot>>1)-1;\n"
"                dist=((2u+(slot&1))<<extra)-2;\n"
"                if(type==2 && slot>=8){\n"
"                    dist+=take76(&s,extra-3)<<3;\n"
"                    dist+=sym76(&s,&aligned);\n"
"                }else dist+=take76(&s,extra);\n"
"                recent[2]=recent[1];recent[1]=recent[0];\n"
"            }\n"
"            if(s.bad || !dist || dist>i || run>end-i)return 0;\n"
"            recent[0]=dist;\n"
"            while(run--){out[i]=out[i-dist];i++;}\n"
"        }\n"
"    }\n"
"    for(i=0;i+10<len;){\n"
"        if(out[i++]!=232)continue;\n"
"        uint x=0;for(uint j=0;j<4;j++)x|=(uint)out[i+j]<<(8*j);\n"
"        int v=as_int(x),pos=(int)i-1;\n"
"        if(v>=0 && v<12000000)v-=pos;\n"
"        else if(v<0 && v>=-pos)v+=12000000;\n"
"        for(uint j=0;j<4;j++)out[i+j]=(uchar)(as_uint(v)>>(8*j));\n"
"        i+=4;\n"
"    }\n"
"    return 1;\n"
"}\n"
"__kernel void decode76(__global const uchar *src,__global const uint4 *desc,\n"
"                       __global uchar *out,__global uchar *ok){\n"
"    uint i=get_global_id(0);\n"
"    uint4 d=desc[i];\n"
"    ok[i]=expand76(src+d.x,d.y,out+d.z,d.w);\n"
"    if(!ok[i])for(uint j=0;j<d.w;j++)out[d.z+j]=0;\n"
"}\n"
"// Standard WIM SHA-1, one complete independent stream per work item.\n"
"// Device output is compared to the stored digest by the host.\n"
"__kernel void digest76(__global const uchar *data,__global const uint2 *ranges,\n"
"                       __global uchar *hash){\n"
"    uint id=get_global_id(0);\n"
"    uint2 r=ranges[id];\n"
"    data+=r.x;hash+=20*id;\n"
"    uint size=r.y,padded=(size+72u)&~63u;\n"
"    uint h[5]={0x67452301u,0xefcdab89u,0x98badcfeu,0x10325476u,0xc3d2e1f0u};\n"
"    for(uint pos=0;pos<padded;pos+=64){\n"
"        uint w[16];\n"
"        for(uint j=0;j<16;j++){\n"
"            uint x=0;\n"
"            for(uint k=0;k<4;k++){\n"
"                uint at=pos+4*j+k;\n"
"                x=(x<<8)|(at<size?data[at]:at==size?128u:0u);\n"
"            }\n"
"            w[j]=pos+64==padded && j==15 ? size*8u : x;\n"
"        }\n"
"        uint a=h[0],b=h[1],c=h[2],d=h[3],e=h[4];\n"
"        for(uint t=0;t<80;t++){\n"
"            uint j=t&15;\n"
"            if(t>=16)w[j]=rotate(w[(t-3)&15]^w[(t-8)&15]^w[(t-14)&15]^w[j],1u);\n"
"            uint f=t<20?((b&c)|(~b&d)):t>=40 && t<60?((b&c)|(b&d)|(c&d)):(b^c^d);\n"
"            uint k=t<20?0x5a827999u:t<40?0x6ed9eba1u:t<60?0x8f1bbcdcu:0xca62c1d6u;\n"
"            uint tmp=rotate(a,5u)+f+e+k+w[j];\n"
"            e=d;d=c;c=rotate(b,30u);b=a;a=tmp;\n"
"        }\n"
"        h[0]+=a;h[1]+=b;h[2]+=c;h[3]+=d;h[4]+=e;\n"
"    }\n"
"    for(uint i=0;i<20;i++)hash[i]=(uchar)(h[i>>2]>>(24-8*(i&3)));\n"
"}\n";

struct resident76 {
    struct runtime *r;
    cl_command_queue queue;
    struct verify_meter *meter;
    struct resident76 *parent;
    unsigned duty;
    unsigned long long decode_ns,hash_ns,copy_ns,missing,recovered;
    cl_kernel decode, digest;
    cl_mem src, dst, desc, ranges, hashes, ok;
    unsigned long long uploaded, downloaded, processed, batches, skipped;
};

void resident_close(struct resident76 *g)
{
    if(!g)return;
    if(g->parent){
        struct resident76 *p=g->parent;
        p->decode_ns+=g->decode_ns;p->hash_ns+=g->hash_ns;p->copy_ns+=g->copy_ns;
        p->recovered+=g->recovered;p->missing+=g->missing;p->batches+=g->batches;p->processed+=g->processed;
        p->uploaded+=g->uploaded;p->downloaded+=g->downloaded;p->skipped+=g->skipped;
    }else{
    verify_meter_close(g->meter);
    LIVE_SET(LV_DUTY,0);
    fwprintf(stderr,L"[resident-profile] gpuDecodeNs=%llu gpuHashNs=%llu gpuTransferNs=%llu missing=%llu recovered=%llu\n",
        g->decode_ns,g->hash_ns,g->copy_ns,g->missing,g->recovered);
    fwprintf(stderr,L"[resident] batches=%llu decoded=%llu uploaded=%llu downloaded=%llu retried=%llu\n",
        g->batches,g->processed,g->uploaded,g->downloaded,g->skipped);
    }
    struct runtime *r=g->r;
    if(r){
        if(g->queue)r->clFinish(g->queue);
        cl_mem all[]={g->src,g->dst,g->desc,g->ranges,g->hashes,g->ok};
        for(unsigned j=0;j<6;j++)if(all[j])r->clReleaseMemObject(all[j]);
        if(g->decode)r->clReleaseKernel(g->decode);
        if(g->digest)r->clReleaseKernel(g->digest);
        if(g->queue)r->clReleaseCommandQueue(g->queue);
        if(!g->parent)drop_runtime(r,0);
    }
    free(g);
}

struct resident76 *resident_lane(struct resident76 *parent)
{
    if(!flag("WIMLIB_GPU_RESIDENT"))return NULL;
    struct resident76 *g=calloc(1,sizeof(*g));
    if(!g)return NULL;
    g->parent=parent;
    struct runtime *r=g->r=parent?parent->r:make_runtime(0,resident_source);
    cl_int err=0;
    if(!r || r->max_alloc<RES_BYTES || r->total<4*RES_BYTES)goto fail;
#define OPEN76(field,call) do {g->field=(call);if(cl_failed(0,#field,err)||!g->field)goto fail;}while(0)
    OPEN76(queue,r->clCreateCommandQueue(r->ctx,r->device,CL_QUEUE_PROFILING_ENABLE,&err));
    OPEN76(decode,r->clCreateKernel(r->prog,"decode76",&err));
    OPEN76(digest,r->clCreateKernel(r->prog,"digest76",&err));
#define BUF76(field,size) OPEN76(field,r->clCreateBuffer(r->ctx,CL_MEM_READ_WRITE,size,NULL,&err))
    BUF76(src,RES_BYTES);BUF76(dst,RES_BYTES);
    BUF76(desc,16*RES_COUNT);BUF76(ranges,8*RES_COUNT);
    BUF76(ok,RES_COUNT);BUF76(hashes,20*RES_COUNT);
#undef BUF76
#undef OPEN76
    if(parent)return g;
    struct gpu_search hint={0};
    hint.rt=r;
    live_adapter(&hint);
    g->meter=verify_meter_open(&hint);
    if(!g->meter)goto fail;
    return g;
fail:
    if(parent)fwprintf(stderr,L"[resident] extra queue unavailable, limiting depth\n");
    else fwprintf(stderr,L"[resident] initialization failed, CPU verification\n");
    resident_close(g);
    return NULL;
}

int resident_identity(struct resident76 *g,char *name,char *driver,unsigned n)
{
    struct runtime *r=g->r;
    return !r->clGetDeviceInfo(r->device,CL_DEVICE_NAME,n,name,NULL) &&
           !r->clGetDeviceInfo(r->device,CL_DRIVER_VERSION,n,driver,NULL);
}
int resident_skipped(struct resident76 *g){return g->skipped!=0;}
void resident_warm(struct resident76 *g){verify_meter_warm(g->meter);}
struct resident76 *resident_open(void){return resident_lane(NULL);}
unsigned resident_limit(void)
{
    const char *s=getenv("WIMLIB_GPU_RESIDENT_KIB");
    return s && !strcmp(s,"1024")?RES_LIMIT:s && !strcmp(s,"512")?524288u:262144u;
}
unsigned resident_capacity(struct resident76 *g)
{
    g->duty=verify_meter_duty(g->meter);
    LIVE_SET(LV_DUTY,g->duty);
    return g->duty<30?128:g->duty<50?256:RES_COUNT;
}
unsigned resident_depth(struct resident76 *g)
{
    unsigned d=verify_meter_depth(g->meter);
    while(d>1 && g->r->total<(cl_ulong)d*8*RES_BYTES)d/=2;
    return d;
}
unsigned resident_duty(struct resident76 *g){return g->duty;}
void resident_pause(unsigned ms){Sleep(ms);}
/* A single in-order queue links expansion to hashing. Decoded bytes never
 * leave the device. Blocking transfers also bound host pointer lifetimes. */
int resident_run(struct resident76 *g,struct resident_batch *b)
{
    struct runtime *r=g->r;
    size_t n=b->chunks,m=b->streams;
    if(!n || !m || n>RES_COUNT || m>RES_COUNT || b->bytes>RES_BYTES || b->output>RES_BYTES)return -1;
    for(unsigned i=0;i<n;i++){
        unsigned *d=b->desc[i];
        if(!d[1] || d[1]>d[3] || d[3]>32768 || d[0]>b->bytes || d[1]>b->bytes-d[0] ||
           d[2]>b->output || d[3]>b->output-d[2] ||
           d[2]!=(i?b->desc[i-1][2]+b->desc[i-1][3]:0))return -1;
    }
    if(b->desc[n-1][2]+b->desc[n-1][3]!=b->output)return -1;
    for(unsigned i=0;i<m;i++)if(b->ranges[i][0]>b->output ||
        b->ranges[i][1]>b->output-b->ranges[i][0] || b->ranges[i][1]>RES_LIMIT)return -1;
    cl_event events[7]={0};
    unsigned ev=0;
    int status=-1;
    LIVE_ADD(LV_VQUEUE,1);
#define RUN76(expr) do{if(cl_failed(0,#expr,(expr)))goto done77;}while(0)
#define ARG76(kernel,i,field) RUN76(r->clSetKernelArg(g->kernel,i,sizeof(cl_mem),&g->field))
    ARG76(decode,0,src);ARG76(decode,1,desc);ARG76(decode,2,dst);ARG76(decode,3,ok);
    ARG76(digest,0,dst);ARG76(digest,1,ranges);ARG76(digest,2,hashes);
#define PUT76(field,size,ptr) RUN76(r->clEnqueueWriteBuffer(g->queue,g->field,CL_TRUE,0,size,ptr,0,NULL,&events[ev++]))
    PUT76(src,b->bytes,b->input);PUT76(desc,16*n,b->desc);PUT76(ranges,8*m,b->ranges);
    g->uploaded+=b->bytes+16*n+8*m;
    RUN76(r->clEnqueueNDRangeKernel(g->queue,g->decode,1,NULL,&n,NULL,0,NULL,&events[ev++]));
    RUN76(r->clEnqueueNDRangeKernel(g->queue,g->digest,1,NULL,&m,NULL,0,NULL,&events[ev++]));
    RUN76(r->clEnqueueReadBuffer(g->queue,g->ok,CL_TRUE,0,n,b->ok,0,NULL,&events[ev++]));
    RUN76(r->clEnqueueReadBuffer(g->queue,g->hashes,CL_TRUE,0,20*m,b->hashes,0,NULL,&events[ev++]));
    g->downloaded+=20*m+n;g->batches++;
    for(unsigned i=0;i<n;i++){
        if(b->ok[i])g->processed+=b->desc[i][3];
        else g->skipped++;
    }
    status=0;
done77:
    LIVE_ADD(LV_VQUEUE,-1);
    for(unsigned i=0;i<ev;i++){
        static const wchar_t *const stage[]={L"input",L"descriptors",L"ranges",L"decode",L"hash",L"status",L"output"};
        if(!events[i]){
            if(g->missing++<4)fwprintf(stderr,L"[resident-event] stage=%ls missingHandle=1\n",stage[i]);
            continue;
        }
        cl_ulong a=0,btime=0;
        cl_int rc1,rc2;
        /* A completed kernel may still lack driver timestamps. Only wait
         * on this lane and only on the uncommon profiling error path. */
        for(unsigned attempt=0;;attempt++){
            rc1=r->clGetEventProfilingInfo(events[i],CL_PROFILING_COMMAND_START,sizeof(a),&a,NULL);
            rc2=r->clGetEventProfilingInfo(events[i],CL_PROFILING_COMMAND_END,sizeof(btime),&btime,NULL);
            if(!rc1 && !rc2){
                if(attempt && btime>=a)g->recovered++;
                break;
            }
            if(status || attempt==2 ||
               (rc1 && rc1!=CL_PROFILING_INFO_NOT_AVAILABLE) ||
               (rc2 && rc2!=CL_PROFILING_INFO_NOT_AVAILABLE))break;
            if(!attempt){
                if(r->clWaitForEvents(1,&events[i]) || r->clFinish(g->queue))break;
            }else Sleep(1);
        }
        if(!status && !rc1 && !rc2 && btime>=a){
            cl_ulong ns=btime-a;
            if(i==3){g->decode_ns+=ns;LIVE_ADD(LV_VDEC,ns);}
            else if(i==4){g->hash_ns+=ns;LIVE_ADD(LV_VHASH,ns);}
            else{g->copy_ns+=ns;LIVE_ADD(LV_VCOPY,ns);}
        }else if(g->missing++<4){
            fwprintf(stderr,L"[resident-event] stage=%ls run=%d startCode=%d endCode=%d reversed=%d\n",
                stage[i],status,(int)rc1,(int)rc2,btime<a);
        }
        r->clReleaseEvent(events[i]);
    }
#undef PUT76
#undef ARG76
#undef RUN76
    return status;
}
