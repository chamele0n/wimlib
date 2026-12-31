/* SPDX-License-Identifier: LGPL-2.1-or-later */
#include "../src/adaptive.c"
#include <assert.h>
int wgpu_adapter(struct gpu_search *g,void *id,char *name,unsigned cap){return 0;}
int main(void)
{
    struct verify_meter m={0};
    m.duty=60;m.cap=65;
    double load[]={30,40,20};
    for(int i=0;i<3;i++){m.limit[i]=75;m.samples[i]=3;}
    for(int i=0;i<3;i++){
        load[i]=95;
        verify_adjust(&m,load);verify_adjust(&m,load);
        assert(m.duty==60);
        load[i]=20;verify_adjust(&m,load);
        load[i]=95;
        for(int j=0;j<3;j++)verify_adjust(&m,load);
        assert(m.duty==50);
        load[i]=20;
        for(int j=0;j<7;j++)verify_adjust(&m,load);
        assert(m.duty==60);
    }
    for(int j=0;j<8;j++)verify_adjust(&m,load);
    assert(m.duty==65);
    load[0]=-1;m.duty=40;
    for(int j=0;j<4;j++)verify_adjust(&m,load);
    assert(m.duty==40);
    m.depth=1;m.max_depth=4;m.cool=m.healthy=0;load[0]=10;
    for(int j=0;j<4;j++)verify_adjust(&m,load);
    assert(m.depth==4);
    for(int j=0;j<8;j++)verification_peak(&m,j%4?100:10);
    assert(m.saturated);
    verify_adjust(&m,load);
    assert(m.depth==2 && !m.saturated);
    for(int j=0;j<8;j++)verification_peak(&m,j%4?10:100);
    assert(!m.saturated);
    for(int j=0;j<2;j++)verification_peak(&m,10);
    for(int j=0;j<7;j++)verification_peak(&m,j==3?10:99);
    assert(m.saturated);
    verify_adjust(&m,load);
    m.balanced=1;
    for(int j=0;j<4;j++)verification_peak(&m,100);
    assert(!m.saturated);
    verification_peak(&m,-1);
    for(int j=0;j<4;j++)verification_peak(&m,99);
    assert(!m.saturated);
    verification_peak(&m,100);
    assert(m.saturated);
    puts("Verification spikes, sustained pressure, recovery and ceiling passed.");
    return 0;
}
