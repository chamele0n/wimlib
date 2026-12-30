/* SPDX-License-Identifier: LGPL-2.1-or-later */
#include "../src/adaptive_policy.h"
#include <stdio.h>
#define CHECK(x) do { if(!(x)){fprintf(stderr,"Failure at %d: %s\n",__LINE__,#x);return 1;} }while(0)
int main(void)
{
    struct controller c;
    struct limits l={4,20,3,160,128,4,4,{85,90,75,85},{3,3,3,3},
                     2,5,10,10,10,3,0,0,0,8,100,15,15,0,0};
    struct sample s={{5,20,40,20},9000,5000,0,25,100,0,0,0,0,0,0};
    begin_control(&c,l);
    CHECK(c.now.workers==4);
    for(int i=0;i<6;i++){
        s.value[0]=i<2?5:i<4?30:50;
        s.rate=100+50*(i/2);
        control_step(&c,&s);
        if(i==1) CHECK(c.now.workers==12 && c.now.batch==96);
        if(i==3) CHECK(c.now.workers==18 && c.now.batch==128);
    }
    CHECK(c.now.workers==20 && c.cost>0);
    s.value[0]=95;
    for(int i=0;i<2;i++) control_step(&c,&s);
    CHECK(c.now.workers==20);
    s.value[0]=-1;control_step(&c,&s);
    s.value[0]=88;
    for(int i=0;i<3;i++) control_step(&c,&s);
    CHECK(c.now.workers==18 && c.now.decode==4 && c.axis[WORKERS].cool==10);
    CHECK(!c.axis[DISPATCH].cool);
    s.value[0]=65;s.value[1]=95;
    for(int i=0;i<3;i++) control_step(&c,&s);
    CHECK(c.now.lanes==2 && c.now.workers==18 && c.axis[WORKERS].cool==7);
    s.value[1]=20;
    s.value[2]=86;
    control_step(&c,&s);
    CHECK(c.now.pool==160);
    control_step(&c,&s);
    CHECK(c.now.pool==80 && c.now.lanes==1 && c.now.decode==3);
    s.value[2]=40;
    for(int i=0;i<10;i++) control_step(&c,&s);
    CHECK(c.now.pool==80);
    begin_control(&c,l);
    s.value[0]=5;
    CHECK(c.now.batch==64);
    c.seconds=11;
    c.axis[DISPATCH].due=100;
    for(int i=0;i<5;i++) control_step(&c,&s);
    CHECK(c.axis[WORKERS].trial && c.now.workers==8);
    s.rate=20;
    for(int i=0;i<6;i++) control_step(&c,&s);
    CHECK(c.now.workers==8 && c.axis[WORKERS].losses==1);
    for(int i=0;i<5;i++) control_step(&c,&s);
    CHECK(c.now.workers==4 && !strcmp(c.axis[WORKERS].reason,"rollback"));
    c.axis[DISPATCH].due=0;
    s.rate=100;
    for(int i=0;i<6;i++) control_step(&c,&s);
    CHECK(c.now.batch==96 && c.axis[WORKERS].cool==4);
    for(int i=0;i<6;i++) control_step(&c,&s);
    CHECK(c.now.batch==64 && !strcmp(c.axis[DISPATCH].reason,"inconclusive"));
    begin_control(&c,l);
    s.feed_idle=95;
    for(int i=0;i<90;i++){
        control_step(&c,&s);
        CHECK(period(&c)==(i<9?2:i<69?10:15));
    }
    CHECK(c.now.workers==4 && c.now.batch==64);
    l.warm=20;l.baseline=76;
    begin_control(&c,l);CHECK(c.now.workers==4);
    l.baseline=5;l.warm_cost=320;begin_control(&c,l);CHECK(c.now.workers==20 && c.cost==3.2);
    l.baseline=31;begin_control(&c,l);CHECK(c.now.workers==15);
    l.baseline=44;begin_control(&c,l);CHECK(c.now.workers==10);
    l.baseline=60;begin_control(&c,l);CHECK(c.now.workers==4);
    l.baseline=15;begin_control(&c,l);CHECK(c.now.workers==18);
    s.feed_idle=0;s.value[0]=88;s.value[1]=12;
    for(int i=0;i<3;i++) control_step(&c,&s);
    CHECK(c.now.workers==16 && c.now.decode==4);
    for(int i=0;i<10000;i++){
        s.value[0]=(i*7)%101;s.value[1]=(i*17)%101;
        s.value[2]=i%43<4?78:50;s.value[3]=i%97<2?96:55;
        s.rate=(i*31)%450;
        control_step(&c,&s);
        CHECK(c.now.workers>=4 && c.now.workers<=20 && c.now.decode>=1 && c.now.decode<=4);
        CHECK(c.now.lanes>=1 && c.now.lanes<=3 && c.now.pool>=2 && c.now.pool<=160);
        CHECK(c.now.batch>=4 && c.now.batch<=128);
    }
    l.lo=18;l.hi=20;l.warm=0;l.baseline=0;l.batch=64;l.explore=1;l.depth=3;
    s=(struct sample){{82,20,40,20},9000,5000,0,25,100};
    begin_control(&c,l);
    for(int i=0;i<35 && c.now.workers==18;i++)control_step(&c,&s);
    CHECK(c.now.workers==19 && c.axis[WORKERS].trial);
    s.rate=60;
    for(int i=0;i<18 && c.axis[WORKERS].trial;i++)control_step(&c,&s);
    CHECK(c.now.workers==18 && c.axis[WORKERS].rejected==19);
    s.external=20;
    begin_control(&c,l);
    for(int i=0;i<35;i++)control_step(&c,&s);
    CHECK(c.now.workers==18);
    l.hi=18;s.external=0;s.buffer_wait=50;s.value[0]=60;
    begin_control(&c,l);
    for(int i=0;i<35 && c.now.depth==1;i++)control_step(&c,&s);
    CHECK(c.now.depth==2);
    s.value[2]=78;
    for(int i=0;i<3;i++)control_step(&c,&s);
    CHECK(c.now.depth==1);
    puts("Predictive scaling, clocks, pressure, recovery and rollback tests passed.");
    return 0;
}
