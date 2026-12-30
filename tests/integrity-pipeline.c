/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Exercise real Windows pool joins with small synthetic file and digest stubs. */
#include "../src/lzx_gpu.c"
#include <assert.h>
#include <sys/types.h>
typedef unsigned char u8;
typedef unsigned u32;
#define SHA1_HASH_SIZE 20
#define INTEGRITY_CHUNK_SIZE 1024
#define MALLOC malloc
#define FREE free
#define copy_hash(a,b) memcpy(a,b,20)
#ifndef min
#define min(a,b) ((a)<(b)?(a):(b))
#endif
struct filedes {int bad;};
static int full_pread(struct filedes *fd,u8 *data,size_t size,off_t pos)
{
    if(pos==fd->bad)return 42;
    for(size_t i=0;i<size;i++)data[i]=(u8)((pos+i)/32);
    return 0;
}
static void sha1(u8 *buf,size_t size,u8 *out)
{
    if(!buf[0])Sleep(5);
    for(size_t i=0;i<size;i++)assert(buf[i]==buf[0]);
    memset(out,buf[0],20);
}
static int calculate_chunk_sha1(struct filedes *fd,size_t size,off_t pos,u8 *out)
{
    u8 b[32];
    int rc=full_pread(fd,b,size,pos);
    if(!rc)sha1(b,size,out);
    return rc;
}
#include "../src/integrity_group.h"
int main(void)
{
    _putenv("WIMLIB_GPU_INTEGRITY_THREADS=4");
    for(int trial=0;trial<4;trial++){
        _putenv(trial?"WIMLIB_GPU_PIPE_INTEGRITY=1":"WIMLIB_GPU_PIPE_INTEGRITY=0");
        struct integrity76 state={0};
        struct filedes fd={trial==2?64:-1};
        integrity_start76(&state,32,17);
        for(unsigned i=0;i<17;i++){
            u8 digest[20];
            int rc=grouped76(&state,&fd,i==16?7:32,i*32,digest,i,17);
            if(trial==2){assert(rc==42);break;}
            assert(!rc);
            for(unsigned j=0;j<20;j++)assert(digest[j]==i);
            if(trial==3)break;
        }
        integrity_end76(&state);
    }
    puts("Table order, short tail, read failure and early exit passed.");
    return 0;
}
