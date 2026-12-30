/*
 * verify.c
 *
 * Verify WIM files.
 */

/*
 * Copyright (C) 2012, 2013, 2014 Eric Biggers
 *
 * This file is free software; you can redistribute it and/or modify it under
 * the terms of the GNU Lesser General Public License as published by the Free
 * Software Foundation; either version 2.1 of the License, or (at your option)
 * any later version.
 *
 * This file is distributed in the hope that it will be useful, but WITHOUT
 * ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS
 * FOR A PARTICULAR PURPOSE. See the GNU Lesser General Public License for more
 * details.
 *
 * You should have received a copy of the GNU Lesser General Public License
 * along with this file; if not, see https://www.gnu.org/licenses/.
 */

#include "adaptive.h"
#include "gpu_io.h"
#ifdef HAVE_CONFIG_H
#  include "config.h"
#endif

#include "wimlib/blob_table.h"
#include "wimlib/dentry.h"
#include "wimlib/error.h"
#include "wimlib/metadata.h"
#include "wimlib/progress.h"
#include "wimlib/security.h"
#ifdef _WIN32
#include <stdlib.h>
#include <stdio.h>
#include <wchar.h>
#include "wimlib/file_io.h"
#include "wimlib/resource.h"
#include "wimlib/sha1.h"
#include "wimlib/endianness.h"
#include "wimlib/wim.h"
#include "wimlib/util.h"
#endif

static int
append_blob_to_list(struct blob_descriptor *blob, void *_list)
{
	list_add(&blob->extraction_list, (struct list_head *)_list);
	return 0;
}

struct verify_blob_list_ctx {
	wimlib_progress_func_t progfunc;
	void *progctx;
	union wimlib_progress_info *progress;
	u64 next_progress;
};

static int
verify_continue_blob(const struct blob_descriptor *blob, u64 offset,
		     const void *chunk, size_t size, void *_ctx)
{
	struct verify_blob_list_ctx *ctx = _ctx;
	union wimlib_progress_info *progress = ctx->progress;

	if (offset + size == blob->size)
		progress->verify_streams.completed_streams++;

	progress->verify_streams.completed_bytes += size;
    LIVE_ADD(LV_VERIFY,size);
    verify_advance(size);

	if (progress->verify_streams.completed_bytes >= ctx->next_progress) {

		int ret = call_progress(ctx->progfunc,
					WIMLIB_PROGRESS_MSG_VERIFY_STREAMS,
					progress, ctx->progctx);
		if (ret)
			return ret;

		set_next_progress(progress->verify_streams.completed_bytes,
				  progress->verify_streams.total_bytes,
				  &ctx->next_progress);
	}
	return 0;
}

#ifdef _WIN32
/* Only verify owns this temporary list. An eligible stream is removed only
 * after its full decoded digest matches. All others follow read_blob_list. */
struct verify76 {
    struct resident_batch b;
    struct blob_descriptor *blob[RES_COUNT];
    unsigned first[RES_COUNT];
    unsigned long long verified, matched;
    int crosscheck;
};
static int
queue76(struct verify76 *q, struct blob_descriptor *blob)
{
    struct resident_batch *b=&q->b;
    if(blob->blob_location!=BLOB_IN_WIM || !blob->size || blob->size>RES_LIMIT ||
       blob->offset_in_res || blob->unhashed)return 0;
    const struct wim_resource_descriptor *r=blob->rdesc;
    if(r->is_pipable || r->uncompressed_size!=blob->size ||
       r->flags!=WIM_RESHDR_FLAG_COMPRESSED || r->chunk_size!=32768 ||
       r->compression_type!=WIMLIB_COMPRESSION_TYPE_LZX ||
       !r->size_in_wim || r->size_in_wim>RES_LIMIT+32 ||
       r->offset_in_wim>0x7fffffffffffffffULL-r->size_in_wim)return 0;
    unsigned n=(unsigned)((blob->size+32767)/32768), header=4*(n-1);
    if(r->size_in_wim<=header)return 0;
    if(b->chunks+n>RES_COUNT || b->output+blob->size>RES_BYTES ||
       b->bytes+r->size_in_wim>RES_BYTES)return 1;
    u8 *p=b->input+b->bytes;
    unsigned long long tick=wgpu_io_start();
    int ret=full_pread(&r->wim->in_fd,p,r->size_in_wim,r->offset_in_wim);
    wgpu_io_stop(0,tick);
    if(ret)return 0;
    unsigned prev=0, size=(unsigned)r->size_in_wim-header;
    for(unsigned k=0;k<n;k++){
        unsigned end=size;
        if(k+1<n){
            le32 field;
            memcpy(&field,p+k*4,4);
            end=le32_to_cpu(field);
        }
        unsigned len=(unsigned)blob->size-k*32768;
        if(len>32768)len=32768;
        if(end<=prev || end>size || end-prev>len)return 0;
        unsigned *d=b->desc[b->chunks+k];
        d[0]=b->bytes+header+prev;d[1]=end-prev;
        d[2]=b->output+k*32768;d[3]=len;
        prev=end;
    }
    unsigned j=b->streams++;
    q->blob[j]=blob;q->first[j]=b->chunks;
    b->ranges[j][0]=b->output;b->ranges[j][1]=(unsigned)blob->size;
    b->chunks+=n;b->output+=(unsigned)blob->size;b->bytes+=(unsigned)r->size_in_wim;
    return 0;
}
static int
flush76(struct verify76 *q,struct resident76 *g,struct verify_blob_list_ctx *ctx,int *failed)
{
    struct resident_batch *b=&q->b;
    if(!b->streams)return 0;
    if(resident_run(g,b)){
        *failed=1;
        fwprintf(stderr,L"[resident] device failure, verifying remaining streams on CPU\n");
        return 0;
    }
    for(unsigned j=0;j<b->streams;j++){
        struct blob_descriptor *blob=q->blob[j];
        unsigned end=j+1<b->streams?q->first[j+1]:b->chunks;
        unsigned k=q->first[j];
        while(k<end && b->ok[k])k++;
        if(k<end)continue;
        if(!hashes_equal(b->hashes[j],blob->hash)){
            fwprintf(stderr,L"[resident] digest mismatch, retry with CPU verification\n");
            return WIMLIB_ERR_INVALID_RESOURCE_HASH;
        }
        q->verified+=blob->size;q->matched++;
        if(q->crosscheck)continue;
        blob->corrupted=0;
        list_del(&blob->extraction_list);
        LIVE_ADD(LV_DECODE,blob->size);
        int ret=verify_continue_blob(blob,0,NULL,(size_t)blob->size,ctx);
        if(ret)return ret;
    }
    b->streams=b->chunks=b->output=b->bytes=0;
    return 0;
}
static int
verify_resident76(struct list_head *list,struct verify_blob_list_ctx *ctx)
{
    const char *request=getenv("WIMLIB_GPU_RESIDENT");
    if(!request || strcmp(request,"1"))return 0;
    const char *mode=getenv("WIMLIB_GPU_CROSSCHECK");
    int compare=mode && !strcmp(mode,"1");
    struct resident76 *g=resident_open();
    if(!g)return compare?WIMLIB_ERR_UNSUPPORTED:0;
    struct verify76 *q=CALLOC(1,sizeof(*q));
    int ret=0,failed=0;
    if(q){
        q->crosscheck=compare;
        ret=sort_blob_list_by_sequential_order(list,offsetof(struct blob_descriptor,extraction_list));
        struct list_head *node=list->next;
        while(!ret && !failed && node!=list){
            struct blob_descriptor *blob=list_entry(node,struct blob_descriptor,extraction_list);
            if(queue76(q,blob))
                ret=flush76(q,g,ctx,&failed);
            else node=node->next;
        }
        if(!ret && !failed)ret=flush76(q,g,ctx,&failed);
        fwprintf(stderr,L"[resident] streams=%llu verified=%llu crosscheck=%d failed=%d totalBytes=%llu\n",
                 q->matched,q->verified,q->crosscheck,failed,
                 (unsigned long long)ctx->progress->verify_streams.total_bytes);
        if(!ret && compare && (!q->matched || failed)){
            fwprintf(stderr,L"[resident] cross-check requires a working GPU and eligible resources\n");
            ret=WIMLIB_ERR_UNSUPPORTED;
        }
        FREE(q);
    }else if(compare)ret=WIMLIB_ERR_NOMEM;
    resident_close(g);
    return ret;
}
#endif

static int
verify_file_data_present(struct wim_image_metadata *imd,
			 struct blob_table *blob_table)
{
	struct wim_inode *inode;
	int ret;

	image_for_each_inode(inode, imd) {
		ret = inode_resolve_streams(inode, blob_table, false);
		if (ret)
			return ret;
	}
	return 0;
}

/* API function documented in wimlib.h  */
WIMLIBAPI int
wimlib_verify_wim(WIMStruct *wim, int verify_flags)
{
	int ret;
	LIST_HEAD(blob_list);
	union wimlib_progress_info progress;
	struct verify_blob_list_ctx ctx;
	struct blob_descriptor *blob;
	struct read_blob_callbacks cbs = {
		.continue_blob	= verify_continue_blob,
		.ctx		= &ctx,
	};

	/* Check parameters  */

	if (!wim)
		return WIMLIB_ERR_INVALID_PARAM;

	if (verify_flags)
		return WIMLIB_ERR_INVALID_PARAM;

	/* Verify the images  */

	if (wim_has_metadata(wim)) {

		memset(&progress, 0, sizeof(progress));
		progress.verify_image.wimfile = wim->filename;
		progress.verify_image.total_images = wim->hdr.image_count;

		for (int i = 1; i <= wim->hdr.image_count; i++) {

			progress.verify_image.current_image = i;

			ret = call_progress(wim->progfunc, WIMLIB_PROGRESS_MSG_BEGIN_VERIFY_IMAGE,
					    &progress, wim->progctx);
			if (ret)
				return ret;

			ret = select_wim_image(wim, i);
			if (ret)
				return ret;

			ret = verify_file_data_present(wim_get_current_image_metadata(wim),
						       wim->blob_table);
			if (ret)
				return ret;

			ret = call_progress(wim->progfunc, WIMLIB_PROGRESS_MSG_END_VERIFY_IMAGE,
					    &progress, wim->progctx);
			if (ret)
				return ret;
		}
	} else {
		WARNING("\"%"TS"\" does not contain image metadata.  Skipping image verification.",
			wim->filename);
	}

	/* Verify the blobs: SHA-1 message digests must match  */

	for_blob_in_table(wim->blob_table, append_blob_to_list, &blob_list);

	memset(&progress, 0, sizeof(progress));

	progress.verify_streams.wimfile = wim->filename;
	list_for_each_entry(blob, &blob_list, extraction_list) {
		progress.verify_streams.total_streams++;
		progress.verify_streams.total_bytes += blob->size;
	}

	ctx.progfunc = wim->progfunc;
	ctx.progctx = wim->progctx;
	ctx.progress = &progress;
	ctx.next_progress = 0;

	ret = call_progress(ctx.progfunc, WIMLIB_PROGRESS_MSG_VERIFY_STREAMS,
			    ctx.progress, ctx.progctx);
	if (ret)
		return ret;

	verify_control_begin();
    wgpu_io_begin();
#ifdef _WIN32
    ret=verify_resident76(&blob_list,&ctx);
#endif
    if(!ret)ret = read_blob_list(&blob_list,
			      offsetof(struct blob_descriptor, extraction_list),
			      &cbs, VERIFY_BLOB_HASHES);
    wgpu_io_end();
    verify_control_end();
    return ret;
}
