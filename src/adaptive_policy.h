/* SPDX-License-Identifier: LGPL-2.1-or-later */
#pragma once
#include <string.h>
enum sensor { CPU_LOAD, GPU_LOAD, RAM_LOAD, VRAM_LOAD, SENSOR_COUNT };
enum axis { WORKERS, DISPATCH, DECODER, MEMORY, AXES };
struct limits {
    int lo, hi, lanes, pool, batch, decode, work;
    int high[4], samples[4], emergency, recovery, cooldown, tune, interval, gain;
    int reserve_ram, reserve_vram, warm, max_step, aggression, steady, mem_cool;
    int baseline, warm_batch;
};
struct sample {
    double value[4]; /* Negative means unavailable. */
    double available, free_video, page_out, commit, rate;
    int allocation_failed;
    double feed_idle, parser_idle, output_wait, transfer, decoding;
};
struct knobs { int workers, lanes, batch, pool, decode; };
struct axis_state {
    int cool, good, due, trial, prior, count, recovering, lane_trial;
    double sum, reference, load, transfer;
    const char *reason;
};
struct controller {
    struct limits cfg;
    struct knobs now;
    struct axis_state axis[AXES];
    int streak[4], urgent[4], seconds, valid, decode_hot, video_cool;
    double cost, rate, load;
};
static int lesser(int a,int b){return a<b?a:b;}
static int greater(int a,int b){return a>b?a:b;}
static int period(const struct controller *c)
{
    return c->seconds<c->cfg.tune ? 2 :
           c->seconds<c->cfg.tune+60 ? c->cfg.interval : c->cfg.steady;
}
static void begin_control(struct controller *c,struct limits l)
{
    memset(c,0,sizeof(*c));
    c->cfg=l;
    int warm=l.warm>=l.lo && l.warm<=l.hi && l.baseline>=0 &&
             l.baseline<l.high[CPU_LOAD]-20;
    c->now.workers=warm?greater(l.lo,l.warm*3/4):l.lo;
    c->now.lanes=l.lanes;
    c->now.batch=greater(l.work,lesser(l.batch,warm && l.warm_batch>0?l.warm_batch:32));
    c->now.pool=l.pool;
    c->now.decode=l.decode;
    for(int i=0;i<AXES;i++) c->axis[i].due=2;
}
static int predict(const struct controller *c,double cpu)
{
    const struct limits *l=&c->cfg;
    double headroom=l->high[CPU_LOAD]-5-cpu;
    if(headroom<=0 || c->now.workers>=l->hi) return 0;
    int cap=cpu<20?8:cpu<40?6:cpu<60?4:cpu<75?2:1;
    cap=lesser(cap,l->max_step);
    if(c->seconds>l->tune) cap=lesser(cap,c->seconds<=l->tune+60?4:2);
    double cost=c->cost;
    if(cost<0.25 && l->baseline>=0 && cpu>l->baseline)
        cost=(cpu-l->baseline)/c->now.workers;
    if(cost<0.25) cost=1;
    int step=(int)(headroom*0.8*l->aggression/(100*cost));
    return lesser(l->hi-c->now.workers,lesser(cap,greater(1,step)));
}
static void backoff(struct axis_state *a,int seconds,const char *why)
{
    a->reason=why;
    a->cool=seconds;
    a->trial=a->count=a->good=0;
    a->recovering=1;
}
static void probe(struct axis_state *a,int *target,int next,
                  const struct controller *c,const struct sample *s,const char *why)
{
    a->prior=*target;
    a->reference=c->rate;
    a->load=c->load;
    a->transfer=s->transfer;
    a->trial=1;
    a->sum=0;
    a->count=0;
    a->reason=why;
    *target=next;
}
static const char *control_step(struct controller *c,const struct sample *s)
{
    struct limits *l=&c->cfg;
    struct knobs *p=&c->now;
    struct axis_state *a=c->axis;
    int over[4], hot[4], emergency[4], changed=0;
    int *target[]={&p->workers,&p->batch,&p->decode,&p->pool};
    double cpu=s->value[CPU_LOAD],gpu=s->value[GPU_LOAD];
    c->seconds++;
    if(c->video_cool) c->video_cool--;
    for(int i=0;i<AXES;i++){
        if(a[i].cool) a[i].cool--;
        a[i].reason=a[i].cool?"cooldown":"hold";
    }
    for(int i=0;i<SENSOR_COUNT;i++){
        double x=s->value[i];
        int reserve=(i==RAM_LOAD && s->available>=0 && s->available<l->reserve_ram) ||
                    (i==VRAM_LOAD && s->free_video>=0 && s->free_video<l->reserve_vram);
        int paging=i==RAM_LOAD && s->page_out>0 && s->commit>=90;
        over[i]=x>=l->high[i] || reserve || paging;
        int urgent=(i==RAM_LOAD && x>=85) || (i==VRAM_LOAD && x>=95);
        c->streak[i]=over[i]?c->streak[i]+1:0;
        c->urgent[i]=urgent?c->urgent[i]+1:0;
        emergency[i]=c->urgent[i]>=l->emergency;
        hot[i]=c->streak[i]>=l->samples[i] || emergency[i];
        if(hot[i]) c->streak[i]=c->urgent[i]=0;
    }
    int ram=hot[RAM_LOAD] || s->allocation_failed;
    int video=hot[VRAM_LOAD];
    int hard=emergency[RAM_LOAD] || s->allocation_failed;
    int clear_ram=s->value[RAM_LOAD]>=0 && !over[RAM_LOAD] &&
                  s->value[RAM_LOAD]<l->high[RAM_LOAD]-10;
    int clear_video=!over[VRAM_LOAD] && s->value[VRAM_LOAD]<l->high[VRAM_LOAD]-10;
    /* Only learn from intervals with actual completed work. */
    if(s->rate>=1 && cpu>=0 && s->feed_idle<90){
        c->rate=c->valid?(c->rate+s->rate)*0.5:s->rate;
        c->load=c->valid?(c->load+cpu)*0.5:cpu;
        c->valid++;
    }else c->valid=0;
    int clear[]={cpu>=0 && cpu<l->high[0]-5,
                 gpu>=0 && gpu<l->high[1]-5 && clear_video && !c->video_cool,
                 cpu>=0 && cpu<l->high[0]-5,clear_ram};
    for(int i=0;i<AXES;i++)
        a[i].good=clear[i] && clear_ram && !a[i].cool && c->valid ? a[i].good+1:0;

    /* Protection always runs, even while another axis is probing. */
    if(ram){
        p->pool=greater(lesser(2,l->pool),p->pool*(hard?2:3)/4);
        backoff(&a[MEMORY],l->mem_cool,s->allocation_failed?"allocation":"ram");
        changed=1;
    }
    if(hot[CPU_LOAD] || hard){
        p->workers=greater(l->lo,p->workers-(hard?greater(2,(p->workers+3)/4):2));
        backoff(&a[WORKERS],l->cooldown,hard?"memory":"cpu");
        changed=1;
    }
    if(video || hot[GPU_LOAD] || hard){
        if(video || hard) c->video_cool=l->mem_cool;
        if(p->lanes>1) p->lanes--;
        else p->batch=greater(l->work,p->batch/2);
        backoff(&a[DISPATCH],c->video_cool?l->mem_cool:l->cooldown,
                video?"vram":hard?"memory":"gpu");
        changed=1;
    }
    /* A CPU excursion alone must not take away decoder capacity. */
    c->decode_hot=over[0] && s->decoding>60 && s->feed_idle<10 ?
                  c->decode_hot+1:0;
    if(hard || (c->decode_hot>=l->samples[0]+2 && !hot[CPU_LOAD])){
        p->decode=greater(1,p->decode-1);
        c->decode_hot=0;
        backoff(&a[DECODER],l->cooldown,hard?"memory":"decode");
        changed=1;
    }

    int busy=0;
    for(int i=0;i<AXES;i++){
        struct axis_state *b=&a[i];
        if(!b->trial) continue;
        /* A competing protection event invalidates the comparison. */
        if(changed || !c->valid || over[RAM_LOAD] ||
           (i==WORKERS && over[0]) || (i==DISPATCH && (gpu<0 || over[1] || over[3]))){
            b->trial=0;
            b->reason="interrupted";
            continue;
        }
        b->sum+=s->rate;
        if(++b->count<2){busy=1;continue;}
        b->trial=0;
        double rate=b->sum/b->count;
        if(i==WORKERS && p->workers>b->prior && c->load>b->load){
            double delta=(c->load-b->load)/(p->workers-b->prior);
            c->cost=c->cost?0.6*c->cost+0.4*delta:delta;
        }
        /* A transfer regression is tolerable only with a real speedup. */
        int transfer_cost=i==DISPATCH && b->transfer>0 &&
            s->transfer*b->reference > 1.25*b->transfer*rate;
        if(rate*100 < b->reference*(100+l->gain+(transfer_cost?2:0))){
            if(i==DISPATCH && b->lane_trial) p->lanes=b->prior;
            else *target[i]=b->prior;
            backoff(b,i==MEMORY?l->mem_cool:l->cooldown,"rollback");
            changed=1;
        }else{
            b->reason="accepted";
            b->recovering=0;
        }
    }
    /* Independent clocks. Serialize experiments to attribute throughput. */
    for(int i=0;i<AXES;i++){
        struct axis_state *b=&a[i];
        if(b->cool || (!b->recovering && c->seconds<b->due)) continue;
        if(b->recovering && (b->good<l->recovery ||
           (b->good-l->recovery)%5!=0)) continue;
        if(busy || changed) continue;
        b->due=c->seconds+(b->recovering?5:period(c));
        if(b->good<(b->recovering?l->recovery:2) || c->valid<2) continue;
        if(i==WORKERS){
            int step=predict(c,cpu>c->load?cpu:c->load);
            if(!step || s->parser_idle>60 || s->output_wait>95) continue;
            probe(b,&p->workers,p->workers+step,c,s,"ramp");
        }else if(i==DISPATCH){
            if(s->feed_idle>35 || s->output_wait>90){
                b->reason="starved";continue;
            }
            if(p->lanes<l->lanes){
                b->lane_trial=1;
                probe(b,&p->lanes,p->lanes+1,c,s,"restoreLane");
            }else{
                if(p->batch>=l->batch) continue;
                int pct=gpu<20?100:gpu<40?50:gpu<60?25:12;
                int n=p->batch+greater(l->work,p->batch*pct/100);
                n=lesser(l->batch,((n+l->work-1)/l->work)*l->work);
                b->lane_trial=0;
                probe(b,&p->batch,n,c,s,"batch");
            }
        }else if(i==DECODER){
            if(p->decode>=l->decode || s->decoding<5 || s->feed_idle<5) continue;
            probe(b,&p->decode,p->decode+1,c,s,"decodeUp");
        }else{
            if(p->pool>=l->pool) continue;
            probe(b,&p->pool,lesser(l->pool,p->pool+greater(1,l->pool/4)),c,s,"pool");
        }
        busy=1;
    }
    if(ram) return s->allocation_failed?"allocation":hard?"emergency":"ram";
    if(video) return "vram";
    if(hot[0]) return "cpu";
    if(hot[1]) return "gpu";
    for(int i=0;i<AXES;i++)
        if(strcmp(a[i].reason,"hold") && strcmp(a[i].reason,"cooldown"))
            return a[i].reason;
    for(int i=0;i<4;i++) if(over[i]) return "pending";
    return busy?"sample":"stable";
}
