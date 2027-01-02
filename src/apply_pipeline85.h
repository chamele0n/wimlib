/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Private empty staging trees only. One job owns a complete verified stream,
 * creates its file and closes it before setting timestamps and security.
 * The coordinator alone traverses the WIM and invokes progress callbacks.
 */
#define PIPE85_MAX 16
#define PIPE85_SIZE (1u << 20)
struct file85 {
	struct win32_apply_ctx local;
	struct wim_dentry *entry;
	HANDLE done;
	PTP_WORK task;
	u64 length, tag, create_ns, write_ns, meta_ns;
	int result;
	bool busy;
	u8 data[PIPE85_SIZE];
};
struct pipe85 {
	struct file85 slot[PIPE85_MAX], *current;
	unsigned limit, target, pending, peak, high, low;
	bool tune;
	u64 tick, total, idle, last_wait;
	u64 precreated, scheduled, submitted, finished, bytes, waits, reordered;
};

static void CALLBACK file85_run(PTP_CALLBACK_INSTANCE inst, void *arg, PTP_WORK work)
{
	struct file85 *s = arg;
	struct win32_apply_ctx *c = &s->local;
	struct wim_dentry *d = s->entry;
	HANDLE h;
	LARGE_INTEGER alloc = { .QuadPart = s->length };
	u64 start = wgpu_now();
	(void)inst; (void)work;
	build_extraction_path(d, c);
	/* Never supersede another job's file. Synchronous handles are required
	 * for pwrite_to_handle. Closing the data handle precedes final metadata. */
	/* Resolve DOS aliases serially. Never recreate a missing file here. */
	bool existing = dentry_has_short_name(d);
	NTSTATUS status = existing ?
		do_create_file(&h, FILE_WRITE_DATA, NULL, 0, FILE_OPEN,
			FILE_NON_DIRECTORY_FILE | FILE_SYNCHRONOUS_IO_NONALERT |
			FILE_SEQUENTIAL_ONLY, c) :
		do_create_file(&h, GENERIC_READ | GENERIC_WRITE | DELETE,
		&alloc, FILE_ATTRIBUTE_SYSTEM, FILE_CREATE, FILE_NON_DIRECTORY_FILE |
		FILE_SYNCHRONOUS_IO_NONALERT | FILE_SEQUENTIAL_ONLY, c);
	if (!NT_SUCCESS(status)) {
		winnt_error(status, L"Pipeline open/create failed for \"%ls\"", current_path(c));
		s->result = WIMLIB_ERR_OPEN;
	} else {
		int ret = existing ? 0 : adjust_compression_attribute(h, d, c);
		if (!existing && !ret) ret = set_short_name(h, d, c);
		u64 t = wgpu_now();
		s->create_ns += t - start;
		if (!ret) ret = pwrite_to_handle(h, s->data, s->length, 0);
		NtClose(h);
		start = wgpu_now();
		s->write_ns += start - t;
		if (!ret) ret = apply_metadata_to_file(d, c);
		s->meta_ns += wgpu_now() - start;
		s->result = ret;
	}
	SetEvent(s->done);
}

static int pipe85_reap(struct pipe85 *p)
{
	HANDLE events[PIPE85_MAX];
	struct file85 *jobs[PIPE85_MAX];
	unsigned n = 0;
	u64 oldest = p->submitted;
	for (unsigned i = 0; i < p->limit; i++) {
		struct file85 *s = &p->slot[i];
		if (!s->busy) continue;
		oldest = min(oldest, s->tag);
		events[n] = s->done;
		jobs[n++] = s;
	}
	u64 t = wgpu_now();
	DWORD pick = WaitForMultipleObjects(n, events, FALSE, INFINITE);
	struct file85 *s = jobs[pick < n ? pick : 0];
	WaitForThreadpoolWorkCallbacks(s->task, FALSE);
	p->waits += wgpu_now() - t;
	p->reordered += s->tag != oldest;
	p->pending--;
	p->finished++;
	s->busy = false;
	return s->result;
}

static int pipe85_begin(struct blob_descriptor *b, void *arg)
{
	struct win32_apply_ctx *ctx = arg;
	struct pipe85 *p = ctx->pipeline;
	if (!p || b->out_refcnt != 1) return win32_begin_extract_blob(b, arg);
	struct wim_dentry *d = inode_first_extraction_dentry(blob_extraction_targets(b)->inode);
	if (!d->d_pipeline85) return win32_begin_extract_blob(b, arg);
	if (p->tune && wgpu_now() - p->tick >= 1000000000ULL) {
		MEMORYSTATUSEX mem = { .dwLength = sizeof(mem) };
		int cpu = capture83_cpu(&p->total, &p->idle);
		bool valid = GlobalMemoryStatusEx(&mem) && cpu >= 0;
		p->high = valid && (cpu >= 90 || mem.dwMemoryLoad >= 75) ? p->high + 1 : 0;
		p->low = valid && cpu < 80 && mem.dwMemoryLoad < 70 &&
			p->waits - p->last_wait > (wgpu_now() - p->tick)/20 ? p->low + 1 : 0;
		if (p->high >= 3) {
			p->target = max(1u, p->target / 2);
			p->high = 0;
		} else if (p->low >= 2) {
			p->target = min(p->target + 2, p->limit);
			p->low = 0;
		}
		p->tick = wgpu_now();
		p->last_wait = p->waits;
	}
	while (p->pending >= p->target) {
		int ret = pipe85_reap(p);
		if (ret) return ret;
	}
	for (unsigned i = 0; i < p->limit; i++) {
		struct file85 *s = &p->slot[i];
		if (s->busy) continue;
		s->entry = d;
		s->length = 0;
		p->current = s;
		return 0;
	}
	return WIMLIB_ERR_WRITE;
}

static int pipe85_chunk(const struct blob_descriptor *b, u64 offset,
			const void *data, size_t size, void *arg)
{
	struct pipe85 *p = ((struct win32_apply_ctx *)arg)->pipeline;
	if (!p || !p->current) return win32_extract_chunk(b, offset, data, size, arg);
	struct file85 *s = p->current;
	if (offset != s->length || size > PIPE85_SIZE - s->length)
		return WIMLIB_ERR_WRITE;
	memcpy(s->data + offset, data, size);
	s->length += size;
	return 0;
}

static int pipe85_end(struct blob_descriptor *b, int status, void *arg)
{
	struct pipe85 *p = ((struct win32_apply_ctx *)arg)->pipeline;
	if (!p || !p->current) return win32_end_extract_blob(b, status, arg);
	struct file85 *s = p->current;
	p->current = NULL;
	if (status) return status;
	if (s->length != b->size) return WIMLIB_ERR_WRITE;
	LIVE_ADD(LV_APPLY_JOBS, 1);
	s->tag = p->submitted++;
	s->busy = true;
	p->bytes += s->length;
	p->pending++;
	p->peak = max(p->peak, p->pending);
	ResetEvent(s->done);
	SubmitThreadpoolWork(s->task);
	return 0;
}

static int pipe85_close(struct win32_apply_ctx *ctx, int ret)
{
	struct pipe85 *p = ctx->pipeline;
	if (!p) return ret;
	while (p->pending) {
		int status = pipe85_reap(p);
		if (!ret) ret = status;
	}
	if (!ret && p->scheduled != p->finished) ret = WIMLIB_ERR_WRITE;
	u64 create = 0, write = 0, meta = 0;
	for (unsigned i = 0; i < p->limit; i++) {
		struct file85 *s = &p->slot[i];
		struct win32_apply_ctx *c = &s->local;
		if (s->task) CloseThreadpoolWork(s->task);
		if (s->done) CloseHandle(s->done);
		FREE(c->pathbuf.Buffer);
		FREE(c->print_buffer);
		create += s->create_ns;
		write += s->write_ns;
		meta += s->meta_ns;
		ctx->num_object_id_failures += c->num_object_id_failures;
		ctx->num_xattr_failures += c->num_xattr_failures;
		ctx->partial_security_descriptors += c->partial_security_descriptors;
		ctx->no_security_descriptors += c->no_security_descriptors;
		ctx->num_remove_short_name_failures += c->num_remove_short_name_failures;
	}
	fwprintf(stderr, L"[pipe85] scheduled=%llu finished=%llu reordered=%llu peak=%u target=%u bytes=%llu waitNs=%llu createWorkerNs=%llu writeWorkerNs=%llu metaWorkerNs=%llu precreated=%llu status=%d\n",
		p->scheduled,p->finished,p->reordered,p->peak,p->target,p->bytes,p->waits,create,write,meta,p->precreated,ret);
	FREE(p);
	ctx->pipeline = NULL;
	return ret;
}

static void pipe85_open(struct win32_apply_ctx *ctx, unsigned workers)
{
	if (!io85_on("WIMLIB_PIPE_APPLY") || workers < 2 ||
	    (ctx->common.extract_flags & (WIMLIB_EXTRACT_FLAG_WIMBOOT | COMPACT_FLAGS |
		WIMLIB_EXTRACT_FLAG_FROM_PIPE | WIMLIB_EXTRACT_FLAG_RECOVER_DATA)))
		return;
	struct pipe85 *p = CALLOC(1, sizeof(*p));
	if (!p) return;
	ctx->pipeline = p;
	p->limit = min(workers, (unsigned)PIPE85_MAX);
	p->tune = io85_on("WIMLIB_IO_ADAPTIVE");
	p->target = p->tune ? min(4u,p->limit) : p->limit;
	p->tick = wgpu_now();
	if (p->tune) capture83_cpu(&p->total, &p->idle);
	for (unsigned i = 0; i < p->limit; i++) {
		struct file85 *s = &p->slot[i];
		struct win32_apply_ctx *c = &s->local;
		*c = *ctx;
		c->num_object_id_failures = c->num_xattr_failures = 0;
		c->partial_security_descriptors = c->no_security_descriptors = 0;
		c->num_remove_short_name_failures = 0;
		c->attr.ObjectName = &c->pathbuf;
		c->pathbuf.Buffer = MALLOC(ctx->pathbuf.MaximumLength);
		c->print_buffer = MALLOC(ctx->pathbuf.MaximumLength +
			(ctx->common.target_nchars + 2) * sizeof(wchar_t));
		s->done = CreateEventW(NULL, TRUE, FALSE, NULL);
		s->task = CreateThreadpoolWork(file85_run, s, NULL);
		if (!s->task || !s->done || !c->pathbuf.Buffer || !c->print_buffer) {
			pipe85_close(ctx, 0);
			return;
		}
	}
	struct blob_descriptor *b;
	list_for_each_entry(b, &ctx->common.blob_list, extraction_list) {
		if (!b->size || b->size > PIPE85_SIZE || b->out_refcnt != 1) continue;
		const struct blob_extraction_target *target = blob_extraction_targets(b);
		struct wim_inode *inode = target->inode;
		if (inode->i_nlink != 1 || inode->i_num_streams != 1 ||
		    !stream_is_unnamed_data_stream(target->stream) ||
		    inode->i_attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT |
		    FILE_ATTRIBUTE_SPARSE_FILE | FILE_ATTRIBUTE_ENCRYPTED | FILE_ATTRIBUTE_COMPRESSED))
			continue;
		struct wim_dentry *d = inode_first_extraction_dentry(inode);
		if (!d || dentry_is_root(d)) continue;
		struct wim_dentry *a = d->d_parent;
		while (!dentry_is_root(a) && !(a->d_inode->i_attributes & FILE_ATTRIBUTE_REPARSE_POINT))
			a = a->d_parent;
		if (a->d_inode->i_attributes & FILE_ATTRIBUTE_REPARSE_POINT) continue;
		d->d_pipeline85 = true;
		p->scheduled++;
		p->precreated += dentry_has_short_name(d);
	}
}
