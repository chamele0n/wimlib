/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Private Windows range readers for ordinary WIM resources.  The writer or
 * extractor alone owns callbacks and blob lists.  No shared seek positions.
 */
#include <io.h>
#include <fcntl.h>
#include <stdio.h>
#include <wchar.h>

#define INPUT84_MAX 16
#define INPUT84_SIZE (8u * 32768u)

struct input84 {
	PTP_WORK task;
	WIMStruct reader;
	struct wim_resource_descriptor resource;
	struct blob_descriptor *blob;
	u64 ns;
	int result, saved_errno;
	u8 *data;
};

static void CALLBACK input84_run(PTP_CALLBACK_INSTANCE instance, void *arg,
				 PTP_WORK work)
{
	struct input84 *s = arg;
	void *p = s->data;
	struct consume_chunk_callback cb = { .func = bufferer_cb, .ctx = &p };
	u64 start = wgpu_now();
	(void)instance;
	(void)work;
	range85_worker = true;
	s->result = read_partial_wim_resource(&s->resource, 0,
				 s->resource.uncompressed_size, &cb, false);
	s->saved_errno = errno;
	range85_worker = false;
	s->ns = wgpu_now() - start;
}

/* Return false only before the first callback. Once started, never replay
 * an already delivered resource, including on cancellation or read failure. */
static bool input84_process(struct list_head *list, size_t offset,
			    const struct read_blob_callbacks *sink, int flags, int *status)
{
	const char *setting = getenv("WIMLIB_WIM_READERS");
	unsigned long n = setting ? strtoul(setting, NULL, 10) : 0;
	struct list_head *cur;
	WIMStruct *source = NULL;
	unsigned initialized = 0, count = 0, head = 0;
	u64 queued = 0, serial = 0, bytes = 0, wait = 0, busy = 0;
	int ret = 0;
	if (!n || n > INPUT84_MAX || (flags & RECOVER_DATA) ||
	    !(flags & VERIFY_BLOB_HASHES) || list_empty(list))
		return false;
	list_for_each(cur, list) {
		struct blob_descriptor *b = (void *)((u8 *)cur - offset);
		if (b->blob_location != BLOB_IN_WIM || b->offset_in_res ||
		    b->rdesc->is_pipable || (b->rdesc->flags & WIM_RESHDR_FLAG_SOLID) ||
		    b->size != b->rdesc->uncompressed_size || !b->size ||
		    (source && source != b->rdesc->wim))
			return false;
		source = b->rdesc->wim;
	}
	if (!source)
		return false;
	HANDLE h = (HANDLE)_get_osfhandle(source->in_fd.fd);
	if (h == INVALID_HANDLE_VALUE || GetFileType(h) != FILE_TYPE_DISK)
		return false;
	const char *size_hint = getenv("WIMLIB_RANGE_KIB");
	unsigned long kib = size_hint ? strtoul(size_hint, NULL, 10) : 256;
	size_t capacity = kib >= 256 && kib <= 4096 ? kib * 1024 : INPUT84_SIZE;
	struct input84 *q = CALLOC(n, sizeof(*q));
	if (!q)
		return false;
	for (; initialized < n; initialized++) {
		struct input84 *s = &q[initialized];
		HANDLE own = ReOpenFile(h, GENERIC_READ,
			FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, FILE_FLAG_RANDOM_ACCESS);
		if (own == INVALID_HANDLE_VALUE)
			break;
		int fd = _open_osfhandle((intptr_t)own, _O_RDONLY | _O_BINARY | _O_NOINHERIT);
		if (fd < 0) {
			CloseHandle(own);
			break;
		}
		filedes_init(&s->reader.in_fd, fd);
		s->data = MALLOC(capacity);
		if (s->data) s->task = CreateThreadpoolWork(input84_run, s, NULL);
		if (!s->task) {
			FREE(s->data);
			_close(fd);
			break;
		}
	}
	if (!initialized) {
		FREE(q);
		return false;
	}
	LIVE_SET(LV_WIM_READERS, initialized);
	cur = list->next;
	while (cur != list || count) {
		while (cur != list && count < initialized) {
			struct blob_descriptor *b = (void *)((u8 *)cur - offset);
			if (b->size > capacity ||
			    ((b->rdesc->flags & WIM_RESHDR_FLAG_COMPRESSED) &&
			     (b->rdesc->chunk_size != 32768 ||
			      b->rdesc->compression_type != WIMLIB_COMPRESSION_TYPE_LZX)))
				break;
			struct input84 *s = &q[(head + count) % initialized];
			s->blob = b;
			s->resource = *b->rdesc;
			s->resource.wim = &s->reader;
			cur = cur->next;
			count++;
			SubmitThreadpoolWork(s->task);
		}
		if (!count) {
			/* Large resources keep the existing parallel chunk decoder. */
			struct blob_descriptor *b = (void *)((u8 *)cur - offset);
			cur = cur->next;
			serial++;
			ret = read_blob_with_cbs(b, sink, false);
		} else {
			struct input84 *s = &q[head];
			u64 t = wgpu_now();
			WaitForThreadpoolWorkCallbacks(s->task, FALSE);
			wait += wgpu_now() - t;
			busy += s->ns;
			if (s->result) {
				ret = s->result;
				errno = s->saved_errno;
				break;
			}
			struct blob_descriptor *b = s->blob;
			size_t size = s->resource.uncompressed_size;
			ret = call_begin_blob(b, sink);
			if (!ret) {
				for (size_t off = 0; !ret && off < size; off += 32768)
					ret = call_continue_blob(b, off, s->data + off,
							 min(size - off, (size_t)32768), sink);
				ret = call_end_blob(b, ret, sink);
			}
			bytes += size;
			queued++;
			LIVE_ADD(LV_WIM_DONE, 1);
			count--;
			head = (head + 1) % initialized;
		}
		if (ret == BEGIN_BLOB_STATUS_SKIP_BLOB)
			ret = 0;
		if (ret)
			break;
	}
	int saved = errno;
	for (unsigned i = 0; i < initialized; i++) {
		WaitForThreadpoolWorkCallbacks(q[i].task, TRUE);
		CloseThreadpoolWork(q[i].task);
		FREE(q[i].data);
		wimlib_free_decompressor(q[i].reader.decompressor);
		_close(q[i].reader.in_fd.fd);
	}
	FREE(q);
	LIVE_SET(LV_WIM_READERS, 0);
	fwprintf(stderr, L"[input84] readers=%u queued=%llu serial=%llu bytes=%llu rangeKiB=%u "
		 L"workerNs=%llu orderedWaitNs=%llu status=%d\n",
		 initialized, queued, serial, bytes, (unsigned)(capacity >> 10), busy, wait, ret);
	*status = ret;
	errno = saved;
	return true;
}
