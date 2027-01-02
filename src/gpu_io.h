/* SPDX-License-Identifier: LGPL-2.1-or-later */
#pragma once
#ifdef _WIN32
#define RES_COUNT 512u
#define RES_BYTES (16u*1024u*1024u)
#define RES_LIMIT (1024u*1024u)
struct resident76;
void apply85_gpu_start(void);
void apply85_gpu_stop(void);
int apply85_gpu_decode(const unsigned char *, const unsigned *, unsigned, unsigned char *);
struct decode_lanes;
unsigned long long wgpu_now(void);
unsigned resident_limit(void);
int resident_identity(struct resident76 *,char *,char *,unsigned);
int resident_skipped(struct resident76 *);
void resident_warm(struct resident76 *);
unsigned resident_capacity(struct resident76 *);
struct resident76 *resident_lane(struct resident76 *);
unsigned resident_depth(struct resident76 *);
unsigned resident_duty(struct resident76 *);
void resident_pause(unsigned);
int wgpu_team_ready(struct decode_lanes *);
struct resident_batch {
    unsigned chunks,streams,bytes,output;
    unsigned desc[RES_COUNT][4], ranges[RES_COUNT][2];
    unsigned char ok[RES_COUNT],hashes[RES_COUNT][20],input[RES_BYTES];
};
struct resident76 *resident_open(void);
int resident_run(struct resident76 *,struct resident_batch *);
void resident_close(struct resident76 *);
void wgpu_team_watch(struct decode_lanes *);
void wgpu_wait_any(struct decode_lanes **,unsigned);
struct decode_lanes *wgpu_team_create(void);
void wgpu_team_start(struct decode_lanes *,void (*)(void *,unsigned),void *,unsigned,int);
void wgpu_team_wait(struct decode_lanes *);
void wgpu_team_free(struct decode_lanes *);
void wgpu_decode_n(void (*decode)(void *,unsigned),void *batch,unsigned count);
void wgpu_decode_four(void (*decode)(void *,unsigned),void *batch);
void wgpu_io_begin(void);
void wgpu_io_end(void);
unsigned long long wgpu_io_start(void);
void wgpu_io_stop(unsigned,unsigned long long);
int wgpu_ahead(int,void *,unsigned,unsigned long long);
#else
#define wgpu_io_begin() ((void)0)
#define wgpu_io_end() ((void)0)
#define wgpu_io_start() 0ULL
#define wgpu_io_stop(k,t) ((void)(t))
#define wgpu_ahead(fd,b,n,pos) 0
#endif
