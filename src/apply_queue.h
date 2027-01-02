/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Included after the Win32 apply functions. Jobs have private NT path,
 * printable path and IO_STATUS_BLOCK storage. Progress stays on the caller.
 */
#define APPLY83_MAX 24
enum apply83_phase { DIR83, FILE83, META83 };
struct apply83_job {
	struct win32_apply_ctx local;
	struct wim_dentry *entry;
	enum apply83_phase phase;
	PTP_WORK work;
	int status;
};

static int apply83_one(struct win32_apply_ctx *ctx, struct wim_dentry *d,
		       enum apply83_phase phase)
{
	if (d->d_pipeline85 && (phase == META83 || !dentry_has_short_name(d))) return 0;
	if (phase == META83)
		return apply_metadata_to_file(d, ctx);
	if (phase == FILE83)
		return d == inode_first_extraction_dentry(d->d_inode) ?
			create_nondirectory(d->d_inode, ctx) : 0;
	int ret = create_directory(d, ctx);
	return ret ? ret : create_empty_streams(d, ctx);
}

static void CALLBACK apply83_task(PTP_CALLBACK_INSTANCE inst, void *arg, PTP_WORK w)
{
	struct apply83_job *j = arg;
	(void)inst;
	(void)w;
	j->status = apply83_one(&j->local, j->entry, j->phase);
}

static int apply83_finish(struct win32_apply_ctx *ctx, struct wim_dentry *d,
			  enum apply83_phase phase, int ret)
{
	ret = check_apply_error(d, ctx, ret);
	if (ret)
		return ret;
	return phase == META83 ? report_file_metadata_applied(&ctx->common) :
				 report_file_created(&ctx->common);
}

/* Create an inode and all its aliases as one unit. A short-name conflict
 * can rename another entry, so keep those groups behind a barrier. */
static bool apply84_plain_group(const struct wim_inode *inode)
{
	const struct wim_dentry *alias;
	inode_for_each_extraction_alias(alias, inode)
		if (dentry_has_short_name(alias))
			return false;
	return true;
}

static int apply83_phase_run(struct list_head *list, struct win32_apply_ctx *ctx,
			     unsigned limit, enum apply83_phase phase)
{
	struct apply83_job *jobs = NULL;
	struct list_head *cur = phase == META83 ? list->prev : list->next;
	unsigned queued = 0, parallel = 0, serial = 0;
	int ret = 0;
	bool adapt = getenv("WIMLIB_IO_ADAPTIVE") &&
		     !strcmp(getenv("WIMLIB_IO_ADAPTIVE"), "1");
	bool groups = io85_on("WIMLIB_FILE_GROUPS");
	unsigned target = adapt ? min(4u, limit) : limit;
	unsigned high = 0, low = 0, linked = 0;
	u64 tick = wgpu_now(), total = 0, idle = 0;
	if (adapt)
		capture83_cpu(&total, &idle);

	if (limit > 1 && limit <= APPLY83_MAX &&
	    !(ctx->common.extract_flags & (WIMLIB_EXTRACT_FLAG_WIMBOOT | COMPACT_FLAGS)))
		jobs = CALLOC(limit, sizeof(*jobs));
	if (!jobs)
		goto original;
	for (unsigned i = 0; i < limit; i++) {
		struct apply83_job *j = &jobs[i];
		j->phase = phase;
		j->local = *ctx;
		j->local.num_object_id_failures = 0;
		j->local.num_xattr_failures = 0;
		j->local.partial_security_descriptors = 0;
		j->local.no_security_descriptors = 0;
		j->local.num_set_short_name_failures = 0;
		j->local.num_remove_short_name_failures = 0;
		j->local.attr.ObjectName = &j->local.pathbuf;
		j->local.pathbuf.Buffer = MALLOC(ctx->pathbuf.MaximumLength);
		j->local.print_buffer = MALLOC(ctx->pathbuf.MaximumLength +
			(ctx->common.target_nchars + 2) * sizeof(wchar_t));
		j->work = CreateThreadpoolWork(apply83_task, j, NULL);
		if (!j->local.pathbuf.Buffer || !j->local.print_buffer || !j->work)
			goto original;
	}

	while (cur != list || queued) {
		struct wim_dentry *d = NULL;
		bool barrier = false;
		if (cur != list) {
			d = list_entry(cur, struct wim_dentry, d_extraction_list_node);
			struct wim_inode *inode = d->d_inode;
			bool dir = (inode->i_attributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
			if (phase != META83 && dir != (phase == DIR83)) {
				cur = cur->next;
				continue;
			}
			if (d->d_pipeline85 && (phase == META83 || !dentry_has_short_name(d))) {
				ret = apply83_finish(ctx, d, phase, 0);
				if (ret) {
					for (unsigned i = 0; i < queued; i++)
						WaitForThreadpoolWorkCallbacks(jobs[i].work, FALSE);
					break;
				}
				cur = phase == META83 ? cur->prev : cur->next;
				continue;
			}
			bool group = phase == FILE83 && groups &&
				(d != inode_first_extraction_dentry(inode) || apply84_plain_group(inode));
			barrier = dentry_is_root(d) || (!group && inode->i_nlink != 1) ||
				(inode->i_attributes & (FILE_ATTRIBUTE_REPARSE_POINT |
							FILE_ATTRIBUTE_ENCRYPTED)) ||
				(phase == META83 ? dir : dentry_has_short_name(d));
			if (!barrier && phase != META83 && !group) {
				/* No pending parent or sibling name operations. */
				for (unsigned i = 0; i < queued; i++) {
					struct wim_dentry *other = jobs[i].entry;
					if (d->d_parent == other ||
					    d->d_parent == other->d_parent)
						barrier = true;
				}
			}
			if (!barrier && queued < target) {
				if (group && inode->i_nlink > 1 && d == inode_first_extraction_dentry(inode))
					linked++;
				LIVE_ADD(LV_APPLY_JOBS, 1);
				struct apply83_job *j = &jobs[queued++];
				j->entry = d;
				SubmitThreadpoolWork(j->work);
				cur = phase == META83 ? cur->prev : cur->next;
				continue;
			}
		}
		if (queued) {
			for (unsigned i = 0; i < queued; i++) {
				struct apply83_job *j = &jobs[i];
				WaitForThreadpoolWorkCallbacks(j->work, FALSE);
				if (!ret)
					ret = apply83_finish(ctx, j->entry, phase, j->status);
			}
			parallel += queued;
			queued = 0;
			if (adapt && wgpu_now() - tick >= 1000000000ULL) {
				MEMORYSTATUSEX m = { .dwLength = sizeof(m) };
				int cpu = capture83_cpu(&total, &idle);
				bool valid = GlobalMemoryStatusEx(&m) && cpu >= 0;
				high = valid && (cpu >= 90 || m.dwMemoryLoad >= 75) ? high + 1 : 0;
				low = valid && cpu < 80 && m.dwMemoryLoad < 70 ? low + 1 : 0;
				if (high >= 3) {
					target = max(1u, target / 2);
					high = 0;
				} else if (low >= 2) {
					target = min(limit, target + 2);
					low = 0;
				}
				tick = wgpu_now();
			}
		} else if (d) {
			ret = apply83_finish(ctx, d, phase, apply83_one(ctx, d, phase));
			serial++;
			cur = phase == META83 ? cur->prev : cur->next;
		}
		if (ret)
			break;
	}
	fwprintf(stderr, L"[apply83] phase=%u queued=%u serial=%u linkedGroups=%u finalWorkers=%u\n",
		 (unsigned)phase, parallel, serial, linked, target);
	goto done;
original:
	ret = phase == DIR83 ? create_directories(list, ctx) :
	      phase == FILE83 ? create_nondirectories(list, ctx) :
				apply_metadata(list, ctx);
done:
	if (jobs) {
		for (unsigned i = 0; i < limit; i++) {
			struct apply83_job *j = &jobs[i];
			ctx->num_object_id_failures += j->local.num_object_id_failures;
			ctx->num_xattr_failures += j->local.num_xattr_failures;
			ctx->partial_security_descriptors += j->local.partial_security_descriptors;
			ctx->no_security_descriptors += j->local.no_security_descriptors;
			ctx->num_set_short_name_failures += j->local.num_set_short_name_failures;
			ctx->num_remove_short_name_failures += j->local.num_remove_short_name_failures;
			if (j->work)
				CloseThreadpoolWork(j->work);
			FREE(j->local.pathbuf.Buffer);
			FREE(j->local.print_buffer);
		}
		FREE(jobs);
	}
	return ret;
}
