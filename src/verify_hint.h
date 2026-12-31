/* SPDX-License-Identifier: LGPL-2.1-or-later */
#pragma once
/* CLI scheduling hints only. No data, hashes or verification results are
 * cached. Collisions can evict a slot, never exempt a stream from checking. */
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
struct verify_hint {
    wchar_t path[MAX_PATH];
    unsigned long long key;
    int decision;
};
static void hint_mix(struct verify_hint *h,const void *data,size_t n)
{
    const unsigned char *p=data;
    h->key^=n;
    while(n--)h->key=(h->key^*p++)*1099511628211ULL;
}
static int hint_load(struct verify_hint *h,const wchar_t *file,struct resident76 *g)
{
    const char *enabled=getenv("WIMLIB_GPU_CLI_CACHE");
    if(!enabled || strcmp(enabled,"1") || !file)return 0;
    wchar_t base[MAX_PATH],dir[MAX_PATH],exe[MAX_PATH];
    DWORD n=GetEnvironmentVariableW(L"LOCALAPPDATA",base,MAX_PATH);
    if(!n || n>=MAX_PATH-48)return 0;
    n=GetModuleFileNameW(NULL,exe,MAX_PATH);
    if(!n || n>=MAX_PATH)return 0;
    char gpu[512]={0},driver[512]={0};
    if(!resident_identity(g,gpu,driver,sizeof(gpu)))return 0;
    h->key=14695981039346656037ULL;
    hint_mix(h,gpu,sizeof(gpu));
    hint_mix(h,driver,sizeof(driver));
    const wchar_t *names[]={file,exe};
    for(unsigned i=0;i<2;i++){
        WIN32_FILE_ATTRIBUTE_DATA a;
        if(!GetFileAttributesExW(names[i],GetFileExInfoStandard,&a))return 0;
        hint_mix(h,names[i],wcslen(names[i])*sizeof(wchar_t));
        hint_mix(h,&a.ftLastWriteTime,sizeof(FILETIME));
        hint_mix(h,&a.nFileSizeHigh,sizeof(DWORD));
        hint_mix(h,&a.nFileSizeLow,sizeof(DWORD));
    }
    const char *keys[]={"PROCESSOR_IDENTIFIER","WIMLIB_GPU_VERIFY_QUEUES",
        "WIMLIB_GPU_VERIFY_DUTY","WIMLIB_GPU_RESIDENT_KIB","WIMLIB_GPU_MAX_GPU",
        "WIMLIB_GPU_MAX_RAM","WIMLIB_GPU_MAX_VRAM","WIMLIB_GPU_NVML",
        "WIMLIB_GPU_VERIFY_BALANCED","WIMLIB_GPU_GPU_SAMPLES","WIMLIB_GPU_RAM_SAMPLES",
        "WIMLIB_GPU_VRAM_SAMPLES","WIMLIB_GPU_DEVICE"};
    for(unsigned j=0;j<sizeof(keys)/sizeof(keys[0]);j++){
        const char *v=getenv(keys[j]);
        hint_mix(h,v,v?strlen(v):0);
    }
    /* MinGW can map swprintf to the legacy unsized CRT function.
     * _snwprintf may omit the terminator at capacity. Reject truncation. */
    int len=_snwprintf(dir,MAX_PATH,L"%ls\\wimlib-8-rc1",base);
    if(len<0 || len>=MAX_PATH)return 0;
    if(!CreateDirectoryW(dir,NULL) && GetLastError()!=ERROR_ALREADY_EXISTS)return 0;
    if(GetFileAttributesW(dir)&FILE_ATTRIBUTE_REPARSE_POINT)return 0;
    len=_snwprintf(h->path,MAX_PATH,L"%ls\\%02u.hint",dir,(unsigned)(h->key%64));
    if(len<0 || len>=MAX_PATH){
        h->path[0]=0;
        return 0;
    }
    HANDLE fh=CreateFileW(h->path,GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_DELETE,
                          NULL,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,NULL);
    if(fh==INVALID_HANDLE_VALUE)return 0;
    unsigned long long record[3]={0};
    DWORD got=0;
    BOOL ok=ReadFile(fh,record,sizeof(record),&got,NULL);
    CloseHandle(fh);
    ULARGE_INTEGER now;
    FILETIME t;
    GetSystemTimeAsFileTime(&t);
    memcpy(&now,&t,sizeof(t));
    if(!ok || got!=sizeof(record) || record[0]!=h->key ||
       now.QuadPart-record[1]>=864000000000ULL)return 0;
    return record[2]==1?1:record[2]==2?2:0;
}
static void hint_save(const struct verify_hint *h)
{
    if(!h->path[0] || !h->decision)return;
    wchar_t tmp[MAX_PATH];
    int len=_snwprintf(tmp,MAX_PATH,L"%ls.%08x.tmp",h->path,(unsigned)GetCurrentThreadId());
    if(len<0 || len>=MAX_PATH)return;
    HANDLE fh=CreateFileW(tmp,GENERIC_WRITE,0,NULL,CREATE_NEW,FILE_ATTRIBUTE_NORMAL,NULL);
    if(fh==INVALID_HANDLE_VALUE)return;
    unsigned long long record[3]={h->key,0,(unsigned)h->decision};
    FILETIME t;
    GetSystemTimeAsFileTime(&t);
    memcpy(record+1,&t,sizeof(t));
    DWORD wrote=0;
    BOOL ok=WriteFile(fh,record,sizeof(record),&wrote,NULL);
    CloseHandle(fh);
    if(!ok || wrote!=sizeof(record) || !MoveFileExW(tmp,h->path,MOVEFILE_REPLACE_EXISTING))
        DeleteFileW(tmp);
}
