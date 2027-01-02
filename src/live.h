/* SPDX-License-Identifier: LGPL-2.1-or-later */
#pragma once
#if defined(_WIN32) && !defined(WIM_NO_LIVE)
enum live_field {
    LV_WORKERS, LV_TARGET, LV_LANES, LV_BATCH, LV_DEC, LV_ACTIVE,
    LV_CPUQ, LV_GPUQ, LV_BYTES, LV_DECODE, LV_VERIFY, LV_CHUNKS,
    LV_ASSIST, LV_FALLBACK, LV_UPLOAD, LV_DOWNLOAD, LV_PARSE,
    LV_BUSY, LV_WAIT, LV_HELD, LV_DONE, LV_SLOTS, LV_OCCUPIED, LV_FLIGHT,
    LV_BATCHES, LV_JOBS, LV_LATENCY, LV_DEC_ACTIVE, LV_DEC_NS, LV_VERIFY_Q,
    LV_STATE, LV_GAIN, LV_DEPTH, LV_VDEC, LV_VHASH, LV_VCOPY, LV_VCPU, LV_VQUEUE, LV_DUTY,
    LV_WIM_READERS, LV_WIM_DONE, LV_FS_DEPTH, LV_FS_BYTES, LV_FS_LIMIT, LV_FS_BLOCKED,
    LV_FS_FILES, LV_APPLY_JOBS, LV_WRITE_JOBS, LV_TOTAL
};
extern int live_enabled;
#define LIVE_ENABLED live_enabled
void live_start(void);
void live_wait(unsigned,unsigned,int);
#define LIVE_WAIT(k,r,s) do { if(live_enabled) live_wait(k,r,s); } while(0)
void live_stop(void);
void live_change(int,long long,int);
struct gpu_search;
void live_adapter(struct gpu_search *);
#define LIVE_ADD(k,x) do { if(live_enabled) live_change(k,x,0); } while(0)
#define LIVE_SET(k,x) do { if(live_enabled) live_change(k,x,1); } while(0)
#else
#define LIVE_ENABLED 0
#define LIVE_WAIT(k,r,s) ((void)0)
#define LIVE_ADD(k,x) ((void)0)
#define LIVE_SET(k,x) ((void)0)
#define live_adapter(g) ((void)0)
#endif
