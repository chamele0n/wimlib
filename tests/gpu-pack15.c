/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Optional OpenCL test with one full and one partial LZX block. */
#include "../src/lzx_gpu.c"
#include <assert.h>
int main(void)
{
    static unsigned char bytes[2][CAP],reference[2][2*CAP];
    unsigned char *inputs[]={bytes[0],bytes[1]};
    unsigned sizes[]={CAP,23177};
    _putenv("WIMLIB_GPU=1");
    _putenv("WIMLIB_GPU_BATCH=2");
    _putenv("WIMLIB_GPU_BACKEND=OpenCL");
    _putenv("WIMLIB_GPU_LAYOUT=Compact");
    _putenv("WIMLIB_GPU_QUALITY=Short");
    _putenv("WIMLIB_GPU_FULL=1");
    _putenv("WIMLIB_GPU_SPARSE=0");
    for(unsigned i=0;i<CAP;i++){
        bytes[0][i]=(unsigned char)((i%127)*91);
        bytes[1][i]=(unsigned char)((i*i+123*i)>>5);
        if(i>=17000 && i<18200)bytes[1][i]=bytes[1][i-17000];
    }
    for(unsigned packed=0;packed<=1;packed++){
        _putenv(packed?"WIMLIB_GPU_PACK15=1":"WIMLIB_GPU_PACK15=0");
        struct gpu_search *g=wgpu_lane();
        if(!g)return 2;
        assert(g->stride==(packed?61440:65536));
        wgpu_submit(g,0,inputs,sizes,2,NULL);
        assert(wgpu_ready(g));
        for(unsigned i=0;i<2;i++){
            wgpu_pick(g,0,i);
            const unsigned char *p=wgpu_find(g,inputs[i],sizes[i],24);
            assert(p);
            if(!packed)memcpy(reference[i],p,2*CAP);
            else assert(!memcmp(reference[i],p,2*CAP));
        }
        wgpu_destroy(g);
    }
    puts("Packed and Compact offsets match.");
    return 0;
}
