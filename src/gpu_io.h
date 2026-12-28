/* SPDX-License-Identifier: LGPL-2.1-or-later */
#pragma once
#ifdef _WIN32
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
