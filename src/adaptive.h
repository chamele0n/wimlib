/* SPDX-License-Identifier: LGPL-2.1-or-later */
#pragma once
#include "live.h"
struct tuning;
enum tune_metric { FEED_IDLE, PARSER_IDLE, ORDER_WAIT, TRANSFER, DECODE_TIME, BUFFER_WAIT, TUNE_COUNT };
struct gpu_search;
struct tune_state {unsigned workers, lanes, batch, pool, depth;};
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
int wgpu_result_room(void);
struct verify_meter;
struct verify_meter *verify_meter_open(struct gpu_search *);
void verify_meter_warm(struct verify_meter *);
unsigned verify_meter_depth(struct verify_meter *);
unsigned verify_meter_duty(struct verify_meter *);
void verify_meter_close(struct verify_meter *);
void verify_control_begin(void);
void verify_control_end(void);
void verify_advance(unsigned long long);
int wgpu_adapter(struct gpu_search *,void *,char *,unsigned);
#else
#define verify_control_begin() ((void)0)
#define verify_control_end() ((void)0)
#define verify_advance(n) ((void)0)
#define tune_wait(t,m,r,s) ((void)0)
#define tune_record(t,m,n) ((void)0)
#define tune_stop(t) ((void)0)
#define tune_complete(t,n) ((void)0)
#define tune_snapshot(t,s) 0
#define tune_failed(t) ((void)0)
#endif
