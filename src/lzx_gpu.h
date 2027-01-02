/* SPDX-License-Identifier: LGPL-2.1-or-later */
#pragma once
#include <stddef.h>
struct gpu_search;
struct wimlib_compressor;
#define WGPU_MAX_BATCH 2048
#define WGPU_MAX_SLOTS 8
#define WGPU_CAP 32768u
#define WGPU_RESULT (3u*WGPU_CAP+WGPU_CAP/128u)
struct wgpu_metrics {
    unsigned long long cache, parse, encode, used, short_hits, alternatives;
    int enabled, retry, vector;
};
#ifdef _WIN32
void wgpu_consumer_mode(int);
struct gpu_search *wgpu_lane(void);
int wgpu_ready(struct gpu_search *);
void wgpu_bind(struct gpu_search *,const struct gpu_search *);
unsigned long long wgpu_now(void);
unsigned long long wgpu_transfer_ns(const struct gpu_search *);
int wgpu_metrics_enabled(void);
int wgpu_quality(struct gpu_search *);
int wgpu_packed(struct gpu_search *);
int wgpu_fast(void);
int wgpu_vector(void);
int wgpu_exhaustive(struct gpu_search *);
void wgpu_reject(struct gpu_search *,unsigned);
void wgpu_metrics_log(const struct wgpu_metrics *);
struct gpu_search *wgpu_create(unsigned depth,unsigned *id);
void wgpu_report(struct gpu_search *,unsigned,unsigned long long);
void wgpu_destroy(struct gpu_search *);
const unsigned char *wgpu_find(struct gpu_search *,const unsigned char *,size_t,unsigned int);
struct gpu_search *wgpu_from_compressor(struct wimlib_compressor *);
struct gpu_search *wgpu_from_lzx(void *);
unsigned wgpu_batch_size(void);
unsigned wgpu_slots(void);
const unsigned char *wgpu_input(struct gpu_search *,size_t);
void wgpu_submit(struct gpu_search *,unsigned,unsigned char *const *,const unsigned int *,
                 unsigned,void (*)(unsigned char *,unsigned int));
void wgpu_pick(struct gpu_search *,unsigned,unsigned);
#else
#define wgpu_now() 0ULL
#define wgpu_metrics_enabled() 0
#define wgpu_quality(g) 0
#define wgpu_packed(g) 0
#define wgpu_fast() 0
#define wgpu_vector() 0
#define wgpu_exhaustive(g) 0
#define wgpu_reject(g,i) ((void)0)
#define wgpu_metrics_log(m) ((void)0)
#define wgpu_input(g,n) NULL
#define wgpu_slots() 2
#define wgpu_create(d,id) NULL
#define wgpu_report(g,id,n) ((void)0)
#define wgpu_destroy(g) ((void)0)
#define wgpu_find(g,s,n,d) NULL
#endif
