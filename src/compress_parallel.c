/*
 * compress_parallel.c
 *
 * Compress chunks of data (parallel version).
 */

/*
 * Copyright (C) 2013-2023 Eric Biggers
 *
 * This file is free software; you can redistribute it and/or modify it under
 * the terms of the GNU Lesser General Public License as published by the Free
 * Software Foundation; either version 2.1 of the License, or (at your option)
 * any later version.
 *
 * This file is distributed in the hope that it will be useful, but WITHOUT
 * ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS
 * FOR A PARTICULAR PURPOSE. See the GNU Lesser General Public License for more
 * details.
 *
 * You should have received a copy of the GNU Lesser General Public License
 * along with this file; if not, see https://www.gnu.org/licenses/.
 */

#ifdef HAVE_CONFIG_H
#  include "config.h"
#endif

#include <stdio.h>
#include <wchar.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>

#include "wimlib/assert.h"
#include "wimlib/chunk_compressor.h"
#include "wimlib/error.h"
#include "wimlib/list.h"
#include "wimlib/threads.h"
#include "wimlib/util.h"

#include "adaptive.h"
struct message_queue {
    bool ordered, output;
    unsigned depth;
    struct tuning *tuner;
    unsigned limit;
	struct list_head list;
	struct mutex lock;
	struct condvar msg_avail_cond;
	struct condvar space_avail_cond;
	bool terminating;
};

struct compressor_thread_data {
    unsigned rank;
	struct thread thread;
    unsigned long long idle, busy, jobs;
    bool profile;
	struct message_queue *chunks_to_compress_queue;
	struct message_queue *compressed_chunks_queue;
	struct wimlib_compressor *compressor;
};

#include "lzx_gpu.h"
#ifdef _WIN32
#include "wimlib.h"
#include "wimlib/lzx_common.h"
#endif
#define RESULT_LIMIT 4
struct result_slot {
    struct gpu_search *gpu;
    struct message_queue *incoming;
    unsigned pending;
};
struct lane {
    unsigned rank;
    struct tuning *tuner;
    struct result_slot results[RESULT_LIMIT];
    unsigned ceiling;
    struct thread thread;
    struct message_queue *incoming, *ready;
    bool profile;
    unsigned long long idle, held;
};

struct message {
    u8 **uncompressed_chunks, **compressed_chunks;
    u32 *uncompressed_chunk_sizes, *compressed_chunk_sizes;
    struct message *batch_next;
    struct result_slot *owner;
    u64 enqueued;
    unsigned start;
    bool accelerated;
    u64 sequence;
    size_t num_filled_chunks;
	size_t num_alloc_chunks;
	struct list_head list;
	bool complete;
	struct list_head submission_list;
};

struct parallel_chunk_compressor {
	struct chunk_compressor base;
    struct tuning *tuner;
    struct tune_state target;
    struct list_head retired;
    unsigned live, work;

	struct message_queue gpu_queue;
    struct lane lanes[WGPU_MAX_SLOTS];
    unsigned started_lanes, batch, pending_chunks;
    struct message *head, *tail;
    bool profile;
    u64 sequence;
    unsigned long long output_wait, reordered, starved, started;
    struct message_queue chunks_to_compress_queue;
	struct message_queue compressed_chunks_queue;
	struct compressor_thread_data *thread_data;
	unsigned num_thread_data;
	unsigned num_started_threads;

	struct message *msgs;
	size_t num_messages;

	struct list_head available_msgs;
	struct list_head submitted_msgs;
	struct message *next_submit_msg;
	struct message *next_ready_msg;
	size_t next_chunk_idx;
};



static int
message_queue_init(struct message_queue *q)
{
	if (!mutex_init(&q->lock))
		goto err;
	if (!condvar_init(&q->msg_avail_cond))
		goto err_destroy_lock;
	if (!condvar_init(&q->space_avail_cond))
		goto err_destroy_msg_avail_cond;
	INIT_LIST_HEAD(&q->list);
	return 0;

err_destroy_msg_avail_cond:
	condvar_destroy(&q->msg_avail_cond);
err_destroy_lock:
	mutex_destroy(&q->lock);
err:
	return WIMLIB_ERR_NOMEM;
}

static void
message_queue_destroy(struct message_queue *q)
{
	if (q->list.next != NULL) {
		mutex_destroy(&q->lock);
		condvar_destroy(&q->msg_avail_cond);
		condvar_destroy(&q->space_avail_cond);
	}
}

static void
message_queue_put(struct message_queue *q, struct message *msg)
{
	mutex_lock(&q->lock);
	/* A late older batch can bypass later ready jobs. Never block on
     * an unfinished batch or change the producer's write order. */
    struct list_head *before=&q->list;
    if(q->ordered){
        while(before->prev!=&q->list &&
              list_entry(before->prev,struct message,list)->sequence>msg->sequence)
            before=before->prev;
    }
    list_add_tail(&msg->list,before);
    if(q->limit) condvar_broadcast(&q->msg_avail_cond);
    else condvar_signal(&q->msg_avail_cond);
	mutex_unlock(&q->lock);
}

static struct message *
message_queue_get(struct message_queue *q,unsigned rank,struct lane *lane)
{
	struct message *msg;

	mutex_lock(&q->lock);
    while (!q->terminating && (list_empty(&q->list) || (q->limit && rank>=q->limit))) {
#ifdef _WIN32
        /* A parked lane may still have readers. Retire slots only after
         * their last parser releases the reference under this lock. */
        if(lane){
            for(unsigned i=0;i<RESULT_LIMIT;i++){
                struct result_slot *slot=&lane->results[i];
                if(slot->gpu && !slot->pending &&
                   ((q->limit && rank>=q->limit) || i>=q->depth)){
                    struct gpu_search *gpu=slot->gpu;
                    slot->gpu=NULL;
                    LIVE_ADD(LV_SLOTS,-1);
                    mutex_unlock(&q->lock);
                    wgpu_destroy(gpu);
                    mutex_lock(&q->lock);
                }
            }
            if(q->terminating || (!list_empty(&q->list) && (!q->limit || rank<q->limit))) continue;
        }
#else
        (void)lane;
#endif
        struct tuning *meter=q->tuner;
        if(!q->output) LIVE_WAIT(lane?FEED_IDLE:PARSER_IDLE,rank,1);
        tune_wait(meter,lane?FEED_IDLE:PARSER_IDLE,rank,1);
        condvar_wait(&q->msg_avail_cond, &q->lock);
        if(!q->output) LIVE_WAIT(lane?FEED_IDLE:PARSER_IDLE,rank,0);
        tune_wait(meter,lane?FEED_IDLE:PARSER_IDLE,rank,0);
        (void)meter;
    }
	if (!q->terminating) {
		msg = list_entry(q->list.next, struct message, list);
		list_del(&msg->list);
	} else
		msg = NULL;
	mutex_unlock(&q->lock);
	return msg;
}

static void
message_queue_terminate(struct message_queue *q)
{
	mutex_lock(&q->lock);
	q->terminating = true;
	condvar_broadcast(&q->msg_avail_cond);
    condvar_broadcast(&q->space_avail_cond);
	mutex_unlock(&q->lock);
}

static int
init_message(struct message *msg, size_t num_chunks, u32 out_chunk_size)
{
	msg->uncompressed_chunks=CALLOC(num_chunks,sizeof(u8 *));
    msg->compressed_chunks=CALLOC(num_chunks,sizeof(u8 *));
    msg->uncompressed_chunk_sizes=CALLOC(num_chunks,sizeof(u32));
    msg->compressed_chunk_sizes=CALLOC(num_chunks,sizeof(u32));
    if(!msg->uncompressed_chunks || !msg->compressed_chunks ||
       !msg->uncompressed_chunk_sizes || !msg->compressed_chunk_sizes)
        return WIMLIB_ERR_NOMEM;
    msg->num_alloc_chunks = num_chunks;
	for (size_t i = 0; i < num_chunks; i++) {
		msg->compressed_chunks[i] = MALLOC(out_chunk_size - 1);
		msg->uncompressed_chunks[i] = MALLOC(out_chunk_size);
		if (msg->compressed_chunks[i] == NULL ||
		    msg->uncompressed_chunks[i] == NULL)
			return WIMLIB_ERR_NOMEM;
	}
	return 0;
}

static void
destroy_message(struct message *msg)
{
	for (size_t i = 0; i < msg->num_alloc_chunks; i++) {
		FREE(msg->compressed_chunks[i]);
		FREE(msg->uncompressed_chunks[i]);
    }
    FREE(msg->uncompressed_chunks);
    FREE(msg->compressed_chunks);
    FREE(msg->uncompressed_chunk_sizes);
    FREE(msg->compressed_chunk_sizes);
}

static void
free_messages(struct message *msgs, size_t num_messages)
{
	if (msgs) {
		for (size_t i = 0; i < num_messages; i++)
			destroy_message(&msgs[i]);
		FREE(msgs);
	}
}

static struct message *
allocate_messages(size_t count, size_t chunks_per_msg, u32 out_chunk_size)
{
	struct message *msgs;

	msgs = CALLOC(count, sizeof(struct message));
	if (msgs == NULL)
		return NULL;
	for (size_t i = 0; i < count; i++) {
		if (init_message(&msgs[i], chunks_per_msg, out_chunk_size)) {
			free_messages(msgs, count);
			return NULL;
		}
	}
	return msgs;
}

static void
compress_chunks(struct message *msg, struct wimlib_compressor *compressor)
{

	#ifdef _WIN32
    struct gpu_search *g = wgpu_from_compressor(compressor);
    if(msg->owner) wgpu_bind(g,msg->accelerated ? msg->owner->gpu : NULL);
#endif
    for (size_t i = 0; i < msg->num_filled_chunks; i++) {
#ifdef _WIN32
        if(msg->owner) wgpu_pick(g,0,msg->start+(unsigned)i);
#endif
		wimlib_assert(msg->uncompressed_chunk_sizes[i] != 0);
		msg->compressed_chunk_sizes[i] =
			wimlib_compress(msg->uncompressed_chunks[i],
					msg->uncompressed_chunk_sizes[i],
					msg->compressed_chunks[i],
					msg->uncompressed_chunk_sizes[i] - 1,
					compressor);
	}
}

#ifdef _WIN32
static unsigned setting(const char *name,unsigned fallback,unsigned limit)
{
    const char *v=getenv(name);
    unsigned long n=v ? strtoul(v,NULL,10) : 0;
    return n && n<=limit ? (unsigned)n : fallback;
}

/* Result slots own both preprocessed input and matches. The dispatcher
 * alone creates, submits and retires them. Parsers hold one reference per
 * message until their last chunk is encoded. Depth changes never invalidate
 * borrowed pointers. A lane can start its next search while parsers work. */
static struct result_slot *reserve_result(struct lane *lane)
{
    struct message_queue *q=lane->incoming;
    u64 start=0;
    struct result_slot *slot=NULL;
    mutex_lock(&q->lock);
    for(;;){
        if(q->terminating) break;
        unsigned depth=min(q->depth,lane->ceiling);
        /* A saturated queue may not visit the idle retirement path. */
        unsigned j;
        for(j=depth;j<RESULT_LIMIT;j++){
            struct result_slot *extra=&lane->results[j];
            if(extra->gpu && !extra->pending){
                struct gpu_search *old=extra->gpu;
                extra->gpu=NULL;
                LIVE_ADD(LV_SLOTS,-1);
                mutex_unlock(&q->lock);
                wgpu_destroy(old);
                mutex_lock(&q->lock);
                break;
            }
        }
        if(j<RESULT_LIMIT)continue;
        for(unsigned i=0;i<depth;i++){
            if(!lane->results[i].pending){slot=&lane->results[i];break;}
        }
        if(slot) break;
        if(!start && (lane->profile || lane->tuner))start=wgpu_now();
        condvar_wait(&q->space_avail_cond,&q->lock);
    }
    mutex_unlock(&q->lock);
    if(start){
        u64 elapsed=wgpu_now()-start;
        lane->held+=elapsed;
        LIVE_ADD(LV_HELD,elapsed);
        tune_record(lane->tuner,BUFFER_WAIT,elapsed);
    }
    if(!slot)return NULL;
    if(!slot->gpu){
        /* Never allocate a second slot under memory pressure. On failure
         * keep the primary path and lower the ceiling for this lane. */
        if(slot==lane->results || wgpu_result_room())
            slot->gpu=wgpu_lane();
        if(slot->gpu) LIVE_ADD(LV_SLOTS,1);
        else if(slot!=lane->results){
            lane->ceiling=(unsigned)(slot-lane->results);
            if(lane->tuner)tune_failed(lane->tuner);
            return reserve_result(lane);
        }
    }
    slot->incoming=q;
    return slot;
}

static void *dispatch_proc(void *arg)
{
    struct lane *lane=arg;
    struct message_queue *q=lane->incoming;
    u8 *inputs[WGPU_MAX_BATCH];
    u32 sizes[WGPU_MAX_BATCH];
    for(;;){
        u64 t=lane->profile ? wgpu_now() : 0;
        struct message *first=message_queue_get(q,lane->rank,lane);
        if(!first) break;
        LIVE_ADD(LV_GPUQ,-1);
        if(lane->profile) {
            u64 wait=wgpu_now()-t;
            lane->idle+=wait;
        }
        struct result_slot *slot=reserve_result(lane);
        if(!slot)break;
        struct gpu_search *gpu=slot->gpu;
        unsigned count=0, refs=0;
        for(struct message *m=first;m;m=m->batch_next){
            m->start=count;
            ++refs;
            for(size_t i=0;i<m->num_filled_chunks;i++){
                inputs[count]=m->uncompressed_chunks[i];
                sizes[count++]=m->uncompressed_chunk_sizes[i];
            }
        }
        u64 prev_transfer=lane->tuner?wgpu_transfer_ns(gpu):0;
        LIVE_ADD(LV_FLIGHT,1);
        wgpu_submit(gpu,0,inputs,sizes,count,lzx_preprocess);
        u64 wait_start=lane->profile?wgpu_now():0;
        bool ready=wgpu_ready(gpu);
        LIVE_ADD(LV_FLIGHT,-1);
        if(ready)LIVE_ADD(LV_BATCHES,1);
        if(lane->profile) LIVE_ADD(LV_WAIT,wgpu_now()-wait_start);
        (void)wait_start;
        if(lane->tuner) tune_record(lane->tuner,TRANSFER,wgpu_transfer_ns(gpu)-prev_transfer);
        mutex_lock(&q->lock);
        slot->pending=refs;
        LIVE_ADD(LV_OCCUPIED,1);
        mutex_unlock(&q->lock);
        for(struct message *m=first;m;){
            struct message *next=m->batch_next;
            m->owner=slot;
            m->enqueued=LIVE_ENABLED?wgpu_now():0;
            m->accelerated=ready;
            LIVE_ADD(LV_CPUQ,1);
            message_queue_put(lane->ready,m);
            m=next;
        }
    }
    return NULL;
}
#endif

static void *
compressor_thread_proc(void *arg)
{
	struct compressor_thread_data *params = arg;
	struct message *msg;

	for(;;) {
        u64 t=params->profile ? wgpu_now() : 0;
        msg=message_queue_get(params->chunks_to_compress_queue,params->rank,NULL);
        if(!msg) break;
        if(params->profile){
            u64 now=wgpu_now();
            params->idle+=now-t;
            t=now;
        }
        LIVE_ADD(LV_CPUQ,-1);
        LIVE_ADD(LV_JOBS,1);
        LIVE_ADD(LV_LATENCY,wgpu_now()-msg->enqueued);
        LIVE_ADD(LV_ACTIVE,1);
        compress_chunks(msg, params->compressor);
        LIVE_ADD(LV_ACTIVE,-1);
        if(params->profile){
            u64 elapsed=wgpu_now()-t;
            params->busy+=elapsed;
            LIVE_ADD(LV_BUSY,elapsed);
        }
        params->jobs++;
        if(msg->owner){
            struct message_queue *q=msg->owner->incoming;
            mutex_lock(&q->lock);
            if(--msg->owner->pending==0){
                LIVE_ADD(LV_OCCUPIED,-1);
                condvar_broadcast(&q->space_avail_cond);
                condvar_broadcast(&q->msg_avail_cond);
            }
            mutex_unlock(&q->lock);
        }
        message_queue_put(params->compressed_chunks_queue, msg);
	}
	return NULL;
}

static void
parallel_chunk_compressor_destroy(struct chunk_compressor *_ctx)
{
	struct parallel_chunk_compressor *ctx = (struct parallel_chunk_compressor *)_ctx;
	unsigned i;

	if (ctx == NULL)
		return;


	if(ctx->started_lanes){
        message_queue_terminate(&ctx->gpu_queue);
        for(i=0;i<ctx->started_lanes;i++) thread_join(&ctx->lanes[i].thread);
    }
    if (ctx->num_started_threads != 0) {
		message_queue_terminate(&ctx->chunks_to_compress_queue);

		for (i = 0; i < ctx->num_started_threads; i++)
			thread_join(&ctx->thread_data[i].thread);
	}

    tune_stop(ctx->tuner);
    if(ctx->num_started_threads){
        LIVE_SET(LV_WORKERS,0);LIVE_SET(LV_TARGET,0);LIVE_SET(LV_BATCH,0);
        LIVE_SET(LV_LANES,0);LIVE_SET(LV_CPUQ,0);LIVE_SET(LV_GPUQ,0);
    }
	if(ctx->profile && ctx->started){
        unsigned long long idle=0,busy=0,jobs=0,held=0,feed=0;
        for(i=0;i<ctx->num_started_threads;i++){
            idle+=ctx->thread_data[i].idle;
            busy+=ctx->thread_data[i].busy;
            jobs+=ctx->thread_data[i].jobs;
        }
        for(i=0;i<ctx->started_lanes;i++){
            held+=ctx->lanes[i].held;
            feed+=ctx->lanes[i].idle;
        }
        fwprintf(stderr,L"[wim-gpu] pipelineNs=%llu idleNs=%llu busyNs=%llu outputWaitNs=%llu feedNs=%llu heldNs=%llu jobs=%llu reordered=%llu noBuffer=%llu lanes=%u pool=%llu work=%llu parsers=%u\n",
            wgpu_now()-ctx->started,idle,busy,ctx->output_wait,feed,held,jobs,
            ctx->reordered,ctx->starved,ctx->started_lanes,(unsigned long long)ctx->num_messages,
            (unsigned long long)ctx->msgs[0].num_alloc_chunks,ctx->num_started_threads);
    }
    for(i=0;i<WGPU_MAX_SLOTS;i++)
        for(unsigned j=0;j<RESULT_LIMIT;j++){
            struct gpu_search *gpu=ctx->lanes[i].results[j].gpu;
            if(gpu)LIVE_ADD(LV_SLOTS,-1);
            wgpu_destroy(gpu);
        }
    LIVE_SET(LV_OCCUPIED,0);LIVE_SET(LV_DEPTH,0);
    message_queue_destroy(&ctx->gpu_queue);
    message_queue_destroy(&ctx->chunks_to_compress_queue);
	message_queue_destroy(&ctx->compressed_chunks_queue);

	if (ctx->thread_data != NULL)
		for (i = 0; i < ctx->num_thread_data; i++)
			wimlib_free_compressor(ctx->thread_data[i].compressor);

	FREE(ctx->thread_data);

	free_messages(ctx->msgs, ctx->num_messages);

	FREE(ctx);
}

static void flush_batch(struct parallel_chunk_compressor *ctx)
{
    if(!ctx->head) return;
    LIVE_ADD(LV_GPUQ,1);
    message_queue_put(&ctx->gpu_queue,ctx->head);
    ctx->head=ctx->tail=NULL;
    ctx->pending_chunks=0;
}

static void
submit_compression_msg(struct parallel_chunk_compressor *ctx)
{
	struct message *msg = ctx->next_submit_msg;

	msg->complete = false;
    msg->sequence=++ctx->sequence;
	list_add_tail(&msg->submission_list, &ctx->submitted_msgs);
	if(ctx->batch){
        if(ctx->pending_chunks+msg->num_filled_chunks>ctx->batch) flush_batch(ctx);
        msg->batch_next=NULL;
        if(ctx->tail) ctx->tail->batch_next=msg;
        else ctx->head=msg;
        ctx->tail=msg;
        ctx->pending_chunks+=(unsigned)msg->num_filled_chunks;
        if(ctx->pending_chunks==ctx->batch) flush_batch(ctx);
    } else {
        LIVE_ADD(LV_CPUQ,1);
        msg->enqueued=LIVE_ENABLED?wgpu_now():0;
        message_queue_put(&ctx->chunks_to_compress_queue, msg);
    }
	ctx->next_submit_msg = NULL;
}

static void set_limit(struct message_queue *q,unsigned limit,struct tuning *t,enum tune_metric kind)
{
    mutex_lock(&q->lock);
    q->limit=limit;
    q->tuner=t;
    tune_wait(t,kind,limit,-1);
    (void)kind;
    condvar_broadcast(&q->msg_avail_cond);
    mutex_unlock(&q->lock);
}

static void apply_control(struct parallel_chunk_compressor *ctx)
{
    if(!ctx->tuner) return;
    struct tune_state *s=&ctx->target;
    if(tune_snapshot(ctx->tuner,s)){
        set_limit(&ctx->chunks_to_compress_queue,s->workers,ctx->tuner,PARSER_IDLE);
        LIVE_SET(LV_TARGET,s->workers);
        if(ctx->started_lanes){
        mutex_lock(&ctx->gpu_queue.lock);
        ctx->gpu_queue.depth=s->depth?s->depth:1;
        condvar_broadcast(&ctx->gpu_queue.space_avail_cond);
        LIVE_SET(LV_DEPTH,ctx->gpu_queue.depth);
        mutex_unlock(&ctx->gpu_queue.lock);
        set_limit(&ctx->gpu_queue,s->lanes,ctx->tuner,FEED_IDLE);
        unsigned batch=max(s->batch,ctx->work);
        if(ctx->pending_chunks>=batch) flush_batch(ctx);
        ctx->batch=batch;
        LIVE_SET(LV_BATCH,batch);LIVE_SET(LV_LANES,s->lanes);
        }
    }
    /* Only the producer touches these lists. Keep the descriptor array
     * stable and never reclaim submitted, borrowed or in-flight buffers. */
    while(ctx->live>s->pool && !list_empty(&ctx->available_msgs)){
        struct message *m=list_entry(ctx->available_msgs.next,struct message,list);
        list_del(&m->list);
        destroy_message(m);
        memset(m,0,sizeof(*m));
        list_add_tail(&m->list,&ctx->retired);
        ctx->live--;
    }
    while(ctx->live<s->pool && !list_empty(&ctx->retired)){
        struct message *m=list_entry(ctx->retired.next,struct message,list);
        if(init_message(m,ctx->work,ctx->base.out_chunk_size)){
            destroy_message(m);
            list_del(&m->list);
            memset(m,0,sizeof(*m));
            list_add_tail(&m->list,&ctx->retired);
            s->pool=ctx->live;
            tune_failed(ctx->tuner);
            break;
        }
        list_del(&m->list);
        list_add_tail(&m->list,&ctx->available_msgs);
        ctx->live++;
    }
}

static void *
parallel_chunk_compressor_get_chunk_buffer(struct chunk_compressor *_ctx)
{
	struct parallel_chunk_compressor *ctx = (struct parallel_chunk_compressor *)_ctx;
	struct message *msg;

    apply_control(ctx);
	if (ctx->next_submit_msg) {
		msg = ctx->next_submit_msg;
	} else {
		if (list_empty(&ctx->available_msgs)) {
            ctx->starved++;
            return NULL;
        }

		msg = list_entry(ctx->available_msgs.next, struct message, list);
		list_del(&msg->list);
		ctx->next_submit_msg = msg;
		msg->num_filled_chunks = 0;
	}

	return msg->uncompressed_chunks[msg->num_filled_chunks];
}

static void
parallel_chunk_compressor_signal_chunk_filled(struct chunk_compressor *_ctx, u32 usize)
{
	struct parallel_chunk_compressor *ctx = (struct parallel_chunk_compressor *)_ctx;
	struct message *msg;

	wimlib_assert(usize > 0);
	wimlib_assert(usize <= ctx->base.out_chunk_size);
	wimlib_assert(ctx->next_submit_msg);

	msg = ctx->next_submit_msg;
	msg->uncompressed_chunk_sizes[msg->num_filled_chunks] = usize;
	if (++msg->num_filled_chunks == msg->num_alloc_chunks)
		submit_compression_msg(ctx);
}

static bool
parallel_chunk_compressor_get_compression_result(struct chunk_compressor *_ctx,
						 const void **cdata_ret, u32 *csize_ret,
						 u32 *usize_ret)
{
	struct parallel_chunk_compressor *ctx = (struct parallel_chunk_compressor *)_ctx;
	struct message *msg;

	if (ctx->next_submit_msg)
		submit_compression_msg(ctx);

	if (ctx->next_ready_msg) {
		msg = ctx->next_ready_msg;
	} else {
		if (list_empty(&ctx->submitted_msgs))
			return false;

		msg=list_entry(ctx->submitted_msgs.next,struct message,submission_list);
        /* A partial batch can be held while earlier work completes. Flush
         * before waiting for its first message, including end of input. */
        if(ctx->head==msg) flush_batch(ctx);
        if(!msg->complete){
            tune_wait(ctx->tuner,ORDER_WAIT,0,1);
            u64 start=ctx->profile ? wgpu_now() : 0;
            do {
                struct message *done=message_queue_get(&ctx->compressed_chunks_queue,0,NULL);
                done->complete=true;
                if(done!=msg) ctx->reordered++;
            } while(!msg->complete);
            tune_wait(ctx->tuner,ORDER_WAIT,0,0);
            if(ctx->profile){
                u64 delta=wgpu_now()-start;
                ctx->output_wait+=delta;
            }
        }

		ctx->next_ready_msg = msg;
		ctx->next_chunk_idx = 0;
	}

	if (msg->compressed_chunk_sizes[ctx->next_chunk_idx]) {
		*cdata_ret = msg->compressed_chunks[ctx->next_chunk_idx];
		*csize_ret = msg->compressed_chunk_sizes[ctx->next_chunk_idx];
	} else {
		*cdata_ret = msg->uncompressed_chunks[ctx->next_chunk_idx];
		*csize_ret = msg->uncompressed_chunk_sizes[ctx->next_chunk_idx];
	}
	*usize_ret = msg->uncompressed_chunk_sizes[ctx->next_chunk_idx];
    LIVE_ADD(LV_DONE,*usize_ret);
    if(ctx->tuner) tune_complete(ctx->tuner,*usize_ret);

	if (++ctx->next_chunk_idx == msg->num_filled_chunks) {
		list_del(&msg->submission_list);
		list_add_tail(&msg->list, &ctx->available_msgs);
		ctx->next_ready_msg = NULL;
	}
	return true;
}

int
new_parallel_chunk_compressor(int out_ctype, u32 out_chunk_size,
			      unsigned num_threads, u64 max_memory,
			      struct chunk_compressor **compressor_ret)
{
	u64 approx_mem_required;
	size_t chunks_per_msg;
	size_t msgs_per_thread;
	struct parallel_chunk_compressor *ctx;
	unsigned i;
	int ret;
	unsigned desired_num_threads;
    unsigned gpu_batch = 0, depth=1;
#ifdef _WIN32
    if (out_ctype == WIMLIB_COMPRESSION_TYPE_LZX && out_chunk_size == 32768)
        gpu_batch = wgpu_batch_size();
#endif

	wimlib_assert(out_chunk_size > 0);

	if (num_threads == 0)
		num_threads = get_available_cpus();

	if (num_threads == 1 && !gpu_batch)
		return -1;

	if (max_memory == 0)
		max_memory = get_available_memory();

	desired_num_threads = num_threads;

	if (out_chunk_size < ((u32)1 << 23)) {
		/* Relatively small chunks.  Use 2 messages per thread, each
		 * with at least 2 chunks.  Use more chunks per message if there
		 * are lots of threads and/or the chunks are very small.  */
		chunks_per_msg = 2;
		chunks_per_msg += num_threads * (65536 / out_chunk_size) / 16;
		chunks_per_msg = max(chunks_per_msg, 2);
		chunks_per_msg = min(chunks_per_msg, 16);
		msgs_per_thread = 2;
	} else {
		/* Big chunks: Just have one buffer per thread --- more would
		 * just waste memory.  */
		chunks_per_msg = 1;
		msgs_per_thread = 1;
	}
	#ifdef _WIN32
    if (gpu_batch) {
        depth=setting("WIMLIB_GPU_RESULTS",1,RESULT_LIMIT);
        chunks_per_msg=min(gpu_batch,setting("WIMLIB_GPU_WORK",4,256));
        msgs_per_thread=setting("WIMLIB_GPU_QUEUE",8,128);
    }
#endif
    for (;;) {
        approx_mem_required =
            (u64)gpu_batch * depth * wgpu_slots() * (32768 * 6 + 260) +
			(u64)chunks_per_msg *
			(u64)msgs_per_thread * 2 *
			(u64)num_threads *
			(u64)out_chunk_size
			+ out_chunk_size
			+ 1000000
			+ num_threads * wimlib_get_compressor_needed_memory(out_ctype,
									    out_chunk_size,
									    0);
		if (approx_mem_required <= max_memory)
			break;

		if(depth>1) depth--;
        else if (chunks_per_msg > 1)
			chunks_per_msg--;
		else if (msgs_per_thread > 1)
			msgs_per_thread--;
		else if (num_threads > 1)
			num_threads--;
		else
			break;
	}

	if (num_threads < desired_num_threads) {
		WARNING("Wanted to use %u threads, but limiting to %u "
			"to fit in available memory!",
			desired_num_threads, num_threads);
	}

	if (num_threads == 1 && !gpu_batch)
		return -2;

	ret = WIMLIB_ERR_NOMEM;
	ctx = CALLOC(1, sizeof(*ctx));
	if (ctx == NULL)
		goto err;

	ctx->base.out_ctype = out_ctype;
	ctx->base.out_chunk_size = out_chunk_size;
	ctx->base.destroy = parallel_chunk_compressor_destroy;
	ctx->base.get_chunk_buffer = parallel_chunk_compressor_get_chunk_buffer;
	ctx->base.signal_chunk_filled = parallel_chunk_compressor_signal_chunk_filled;
	ctx->base.get_compression_result = parallel_chunk_compressor_get_compression_result;

	ctx->num_thread_data = num_threads;
    ctx->batch=gpu_batch;
    ctx->gpu_queue.depth=depth;
    if(gpu_batch)LIVE_SET(LV_DEPTH,depth);
    ctx->profile=wgpu_metrics_enabled();
    if(gpu_batch){
#ifdef _WIN32
        ctx->chunks_to_compress_queue.ordered=setting("WIMLIB_GPU_ORDERED",0,1);
#endif
        ret=message_queue_init(&ctx->gpu_queue);
        if(ret) goto err;
    }

	ret = message_queue_init(&ctx->chunks_to_compress_queue);
	if (ret)
		goto err;

	ctx->compressed_chunks_queue.output=true;
	ret = message_queue_init(&ctx->compressed_chunks_queue);
	if (ret)
		goto err;

	ret = WIMLIB_ERR_NOMEM;
	ctx->thread_data = CALLOC(num_threads, sizeof(ctx->thread_data[0]));
	if (ctx->thread_data == NULL)
		goto err;

	for (i = 0; i < num_threads; i++) {
		struct compressor_thread_data *dat;

		dat = &ctx->thread_data[i];

		dat->profile=ctx->profile;
        dat->rank=i;
        dat->chunks_to_compress_queue = &ctx->chunks_to_compress_queue;
		dat->compressed_chunks_queue = &ctx->compressed_chunks_queue;
		#ifdef _WIN32
        if(gpu_batch) wgpu_consumer_mode(1);
#endif
        ret = wimlib_create_compressor(out_ctype, out_chunk_size,
					       WIMLIB_COMPRESSOR_FLAG_DESTRUCTIVE,
					       &dat->compressor);
#ifdef _WIN32
        if(gpu_batch) wgpu_consumer_mode(0);
#endif
        if (ret)
			goto err;
	}

	#ifdef _WIN32
    if(gpu_batch){
        for(i=0;i<wgpu_slots();i++){
            struct lane *lane=&ctx->lanes[i];
            lane->rank=i;
            lane->incoming=&ctx->gpu_queue;
            lane->ready=&ctx->chunks_to_compress_queue;
            lane->profile=ctx->profile;
            lane->ceiling=depth;
            lane->results[0].gpu=wgpu_lane();
            if(lane->results[0].gpu)LIVE_ADD(LV_SLOTS,1);
        }
        for(i=0;i<wgpu_slots();i++){
            if(!thread_create(&ctx->lanes[i].thread,dispatch_proc,&ctx->lanes[i])){
                if(ctx->started_lanes) break;
                ret=WIMLIB_ERR_NOMEM;
                goto err;
            }
            ctx->started_lanes++;
        }
    }
#endif
    ret=WIMLIB_ERR_NOMEM;
    for (ctx->num_started_threads = 0;
	     ctx->num_started_threads < num_threads;
	     ctx->num_started_threads++)
	{
		if (!thread_create(&ctx->thread_data[ctx->num_started_threads].thread,
				   compressor_thread_proc,
				   &ctx->thread_data[ctx->num_started_threads]))
		{
			ret = WIMLIB_ERR_NOMEM;
			if (ctx->num_started_threads >= 2)
				break;
			goto err;
		}
	}

	ctx->base.num_threads = ctx->num_started_threads;

	ret = WIMLIB_ERR_NOMEM;
	ctx->num_messages = ctx->num_started_threads * msgs_per_thread;
	ctx->msgs = allocate_messages(ctx->num_messages,
				      chunks_per_msg, out_chunk_size);
#ifdef _WIN32
    while (!ctx->msgs && ctx->started_lanes && ctx->num_messages > 2 &&
           setting("WIMLIB_GPU_ADAPTIVE",0,1)) {
        ctx->num_messages = max((size_t)2,ctx->num_messages/2);
        ctx->msgs = allocate_messages(ctx->num_messages,chunks_per_msg,out_chunk_size);
    }
#endif
    if (!ctx->msgs)
        goto err;

	INIT_LIST_HEAD(&ctx->available_msgs);
	for (size_t i = 0; i < ctx->num_messages; i++)
		list_add_tail(&ctx->msgs[i].list, &ctx->available_msgs);

	INIT_LIST_HEAD(&ctx->submitted_msgs);
    INIT_LIST_HEAD(&ctx->retired);
    ctx->live=ctx->num_messages;
    ctx->work=chunks_per_msg;
    LIVE_SET(LV_WORKERS,ctx->num_started_threads);LIVE_SET(LV_TARGET,ctx->num_started_threads);
    LIVE_SET(LV_LANES,ctx->started_lanes);LIVE_SET(LV_BATCH,ctx->batch);
    if(ctx->started_lanes) live_adapter(ctx->lanes[0].results[0].gpu);
#ifdef _WIN32
    if(ctx->started_lanes)
        ctx->tuner=tune_start(ctx->num_started_threads,ctx->started_lanes,
            ctx->live,ctx->batch,ctx->lanes[0].results[0].gpu);
    else if(setting("WIMLIB_GPU_CPU_ADAPTIVE",0,1))
        ctx->tuner=tune_start(ctx->num_started_threads,0,ctx->live,0,NULL);
    /* No jobs have been submitted yet. The first queue handoff publishes
     * these pointers. Stop the sampler only after joining all workers. */
    for(i=0;i<ctx->started_lanes;i++) ctx->lanes[i].tuner=ctx->tuner;
#endif

	if(ctx->profile) ctx->started=wgpu_now();
    *compressor_ret = &ctx->base;
	return 0;

err:
	parallel_chunk_compressor_destroy(&ctx->base);
	return ret;
}
#ifdef _WIN32
/* Private benchmark entry point for this build's imagex. Caller runs in a
 * fresh process. Load and prefault both buffers before the measured loop. */
WIMLIBAPI int wimlib_gpu_memory_test(const wchar_t *, unsigned);
WIMLIBAPI int wimlib_gpu_memory_test(const wchar_t *name, unsigned threads)
{
    const int type=WIMLIB_COMPRESSION_TYPE_LZX;
    struct chunk_compressor *ctx=NULL;
    struct wimlib_decompressor *dec=NULL;
    unsigned char *src=NULL,*out=NULL,*check=NULL;
    u32 *sizes=NULL;
    int rc=1;
    size_t submitted=0,received=0,total=0;
    FILE *file=NULL;
    if(!threads || threads>64 || wimlib_global_init(0)) return 1;
    file=_wfopen(name,L"rb");
    if(!file || _fseeki64(file,0,SEEK_END)) goto done;
    long long length=_ftelli64(file);
    if(length<=0 || length>17179881185LL || _fseeki64(file,0,SEEK_SET)) goto done;
    size_t bytes=(size_t)length;
    src=malloc(bytes);
    out=malloc(bytes);
    check=malloc(32768);
    sizes=calloc((bytes+32767)/32768,sizeof(*sizes));
    if(!src || !out || !check || !sizes) goto done;
    for(size_t i=0;i<bytes;){
        size_t n=min(bytes-i,1048576u);
        if(fread(src+i,1,n,file)!=n) goto done;
        i+=n;
    }
    for(size_t i=0;i<bytes;i+=4096) ((volatile unsigned char *)out)[i]=0;
    if(wimlib_set_default_compression_level(type,50) ||
       wimlib_create_decompressor(type,32768,&dec)) goto done;
    int err=new_parallel_chunk_compressor(type,32768,threads,0,&ctx);
    if(err<0) err=new_serial_chunk_compressor(type,32768,&ctx);
    if(err || !ctx) goto done;
    unsigned long long start=wgpu_now();
    while(received<bytes){
        void *buf;
        if(submitted<bytes && (buf=ctx->get_chunk_buffer(ctx))!=NULL){
            u32 n=(u32)min(bytes-submitted,32768u);
            memcpy(buf,src+submitted,n);
            ctx->signal_chunk_filled(ctx,n);
            submitted+=n;
        } else {
            const void *data;
            u32 cs,us;
            if(!ctx->get_compression_result(ctx,&data,&cs,&us) ||
               us!=min(bytes-received,32768u) || !cs || cs>us) goto done;
            sizes[received/32768]=cs;
            memcpy(out+received,data,cs);
            total+=cs;
            received+=us;
        }
    }
    unsigned long long elapsed=wgpu_now()-start;
    ctx->destroy(ctx);
    ctx=NULL;
    for(size_t i=0;i<bytes;i+=32768){
        u32 n=(u32)min(bytes-i,32768u), cs=sizes[i/32768];
        if(cs==n) memcpy(check,out+i,n);
        else if(wimlib_decompress(out+i,cs,check,n,dec)) goto done;
        if(memcmp(src+i,check,n)) goto done;
    }
    fwprintf(stderr,L"[wim-gpu] memoryNs=%llu sourceBytes=%llu packedBytes=%llu verified=1\n",
             elapsed,(unsigned long long)bytes,(unsigned long long)total);
    rc=0;
done:
    if(ctx) ctx->destroy(ctx);
    if(dec) wimlib_free_decompressor(dec);
    if(file) fclose(file);
    free(src); free(out); free(check); free(sizes);
    if(rc) fwprintf(stderr,L"[wim-gpu] memory test failed loading, allocating, compressing or verifying\n");
    wimlib_global_cleanup();
    return rc;
}
#endif
