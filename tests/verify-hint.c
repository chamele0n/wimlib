/* SPDX-License-Identifier: LGPL-2.1-or-later */
#include <assert.h>
#include "../src/gpu_io.h"
#include "../src/verify_hint.h"
static int revision=1;
int resident_identity(struct resident76 *g,char *name,char *driver,unsigned n)
{
    name[0]='G';driver[0]=(char)revision;
    return 1;
}
int main(void)
{
    wchar_t path[MAX_PATH],folder[MAX_PATH],exe[MAX_PATH];
    assert(GetTempPathW(MAX_PATH,path));
    assert(GetTempFileNameW(path,L"wim",0,folder));
    assert(DeleteFileW(folder) && CreateDirectoryW(folder,NULL));
    assert(SetEnvironmentVariableW(L"LOCALAPPDATA",folder));
    assert(GetModuleFileNameW(NULL,exe,MAX_PATH));
    _putenv("WIMLIB_GPU_CLI_CACHE=1");
    struct verify_hint h={0},test={0};
    assert(!hint_load(&h,exe,NULL) && h.path[0]);
    h.decision=1;hint_save(&h);
    assert(hint_load(&test,exe,NULL)==1);
    revision++;
    assert(!hint_load(&test,exe,NULL));
    revision--;
    h.decision=2;hint_save(&h);
    assert(hint_load(&test,exe,NULL)==2);
    _putenv("WIMLIB_GPU_CLI_CACHE=0");
    assert(!hint_load(&test,exe,NULL));
    _putenv("WIMLIB_GPU_CLI_CACHE=1");
    FILE *f=_wfopen(h.path,L"wb");
    assert(f);
    unsigned long long old[]={h.key,1,2};
    assert(fwrite(old,sizeof(old),1,f)==1);
    fclose(f);
    assert(!hint_load(&test,exe,NULL));
    assert(DeleteFileW(h.path));
    *wcsrchr(h.path,L'\\')=0;
    assert(RemoveDirectoryW(h.path) && RemoveDirectoryW(folder));
    puts("CLI cache cold, hybrid, driver change, CPU, bypass and expiration passed.");
    return 0;
}
