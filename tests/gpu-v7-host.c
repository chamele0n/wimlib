/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Small standalone Windows test. No driver or GPU required. */
#include "../src/lzx_gpu.c"
#include <assert.h>
static void record_lane(void *arg,unsigned lane)
{
    assert(lane<16);
    ((unsigned *)arg)[lane]++;
}

int main(void)
{
    struct decode_lanes *team=wgpu_team_create();
    assert(team);
    for(unsigned count=1;count<=16;count++){
        unsigned first[16]={0},second[16]={0};
        wgpu_team_start(team,record_lane,first,count,0);
        wgpu_team_wait(team);
        wgpu_team_start(team,record_lane,second,count,1);
        wgpu_team_wait(team);
        for(unsigned i=0;i<16;i++)assert(first[i]==(i<count) && second[i]==first[i]);
    }
    wgpu_team_free(team);
    for(unsigned count=1;count<=8;count++){
        unsigned seen[8]={0};
        wgpu_decode_n(record_lane,seen,count);
        for(unsigned i=0;i<8;i++) assert(seen[i]==(i<count));
    }
    unsigned lanes[8]={0};
    wgpu_decode_four(record_lane,lanes);
    for(unsigned i=0;i<4;i++) assert(lanes[i]==1);
    unsigned char *src=calloc(1,STRIDE), *out=calloc(1,CAP*4);
    unsigned n=CAP;
    assert(src && out);
    /* Repeated and distinct samples exercise both early exits. */
    assert(tile_decision(src,CAP,35) && !tile_decision(src,CAP,100));
    for(unsigned i=0;i<CAP;i+=32) memcpy(src+i,&i,4);
    assert(!tile_decision(src,CAP,35) && tile_decision(src,CAP,0));
    memset(src,0,STRIDE);
    memcpy(src+CAP,&n,4);
    struct gpu_search g={0};
    g.consumer=g.bound=g.full=1;
    g.slots[0].host=src;
    g.slots[0].matches=out;
    g.slots[0].count=1;
    g.options=8;
    g.quality=2;
    g.stride=4*CAP;
    out[6]=3;
    out[2*CAP+6]=1;
    wgpu_pick(&g,0,0);
    assert(wgpu_find(&g,src,n,4)==out);
    memset(out,0,CAP*4);
    g.options=18;
    g.quality=1;
    g.stride=CAP;
    g.expanded=malloc(CAP*2);
    assert(g.expanded);
    g.options=72;g.stride=CAP*15/8;
    /* Reconstruct the last offset using high bits in the first 15. */
    out[7]=128;out[3]=128;out[6]=3;
    wgpu_pick(&g,0,0);
    const unsigned char *unpacked=wgpu_find(&g,src,n,4);
    assert(unpacked && unpacked[6]==3 && unpacked[30]==10);
    memset(out,0,CAP*4);g.stride=CAP;
    g.options=32;
    for(unsigned width=64;width<=256;width*=2){
        unsigned tag=n|(1u<<16)|(1u<<31);
        memcpy(src+CAP,&tag,4);
        g.width=width;
        unsigned char *tile=out+CAP+width;
        tile[0]=1;tile[1]=2;tile[2]=1;
        wgpu_pick(&g,0,0);
        const unsigned char *p=wgpu_find(&g,src,n,4);
        assert(p && p[2*(width+2)]==1 && wgpu_packed(&g)==16);
        memset(tile,0,4);
    }
    memcpy(src+CAP,&n,4);
    wgpu_pick(&g,0,0);
    assert(wgpu_find(&g,src,n,4)==out && wgpu_packed(&g)==32);
    g.options=18;
    g.width=128;
    out[128]=42;
    for(unsigned k=0;k<42;k++){
        out[129+3*k]=3*k;
        out[130+3*k]=1;
    }
    wgpu_pick(&g,0,0);
    const unsigned char *r=wgpu_find(&g,src,n,4);
    assert(r && r[256]==1 && r[2*251]==1 && r[2*252]==0);
    out[128]=43;
    wgpu_pick(&g,0,0);
    assert(!wgpu_find(&g,src,n,4) && g.failed);
    free(g.expanded);
    free(src);
    free(out);
    puts("Passed Compact, Tile, expected invalid-tile fallback and decoder lane checks.");
    return 0;
}
