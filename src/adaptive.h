/* SPDX-License-Identifier: LGPL-2.1-or-later */
#pragma once
#include "live.h"
struct tuning;
enum tune_metric { FEED_IDLE, PARSER_IDLE, ORDER_WAIT, TRANSFER, DECODE_TIME, TUNE_COUNT };
struct gpu_search;
struct tune_state {unsigned workers, lanes, batch, pool;};
#ifdef _WIN32
struct tuning *tune_start(unsigned,unsigned,unsigned,unsigned,struct gpu_search *);
void tune_stop(struct tuning *);
void tune_complete(struct tuning *,unsigned);
int tune_snapshot(struct tuning *,struct tune_state *);
void tune_failed(struct tuning *);
void tune_wait(struct tuning *,enum tune_metric,unsigned,int);
void tune_record(struct tuning *,enum tune_metric,unsigned long long);
void tune_decode_time(unsigned long long);
unsigned tune_capacity(void);
unsigned tune_decoders(void);
int wgpu_adapter(struct gpu_search *,void *,char *,unsigned);
#else
#define tune_wait(t,m,r,s) ((void)0)
#define tune_record(t,m,n) ((void)0)
#define tune_stop(t) ((void)0)
#define tune_complete(t,n) ((void)0)
#define tune_snapshot(t,s) 0
#define tune_failed(t) ((void)0)
#endif
