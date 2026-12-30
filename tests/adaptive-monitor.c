/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Native Windows sampling smoke test. No WIM, GPU or package access. */
#include <windows.h>
#include <assert.h>
#include <stdlib.h>
#include "../src/adaptive.h"
int wgpu_adapter(struct gpu_search *g,void *id,char *name,unsigned cap)
{
    (void)g;(void)id;(void)name;(void)cap;
    return 0;
}
int main(void)
{
    _putenv("WIMLIB_GPU_LIVE=1");
    live_start();
    LIVE_SET(LV_WORKERS,8);LIVE_SET(LV_TARGET,2);
    _putenv("WIMLIB_GPU_ADAPTIVE=1");
    _putenv("WIMLIB_GPU_MIN_THREADS=2");
    struct tuning *t=tune_start(8,3,64,64,NULL);
    assert(t);
    struct tune_state s;
    assert(tune_snapshot(t,&s) && s.workers==2);
    for(int i=0;i<38;i++){
        LIVE_ADD(LV_DONE,1048576);LIVE_ADD(LV_CHUNKS,32);
        tune_complete(t,1048576);
        Sleep(100);
    }
    tune_stop(t);
    _putenv("WIMLIB_GPU_CPU_ADAPTIVE=1");
    t=tune_start(8,0,32,0,NULL);
    assert(t && tune_snapshot(t,&s) && s.workers==2);
    tune_stop(t);
    live_stop();
    return 0;
}
