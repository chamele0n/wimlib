/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Included by write.c. Only the caller advances the list, updates the blob
 * table, runs progress callbacks or submits compression chunks.
 */
#include "lzx_gpu.h"
#include <stdio.h>
#include <wchar.h>

#define CAP83_MAX 64
#define CAP83_BYTES (64u << 20)
struct capture83_slot {
	PTP_WORK work;
	HANDLE done, file;
	PTP_IO io;
	OVERLAPPED op;
	u64 started, tag;
	bool retry;
	struct blob_descriptor *blob;
	u8 *data;
	u8 digest[SHA1_HASH_SIZE];
	u64 read_ns, hash_ns;
	int status;
};

static unsigned capture83_limit(void)
{
	const char *s = getenv("WIMLIB_CAPTURE_READERS");
	unsigned long n = s ? strtoul(s, NULL, 10) : 0;
	return n <= CAP83_MAX ? n : 0;
}

static bool capture83_enabled(struct list_head *list, struct write_blobs_ctx *ctx)
{
	struct blob_descriptor *b;
	bool found = false;
	if (!capture83_limit() || !ctx->blob_table || !ctx->compressor ||
	    (ctx->write_resource_flags & (WRITE_RESOURCE_FLAG_SOLID |
	     WRITE_RESOURCE_FLAG_PIPABLE | WRITE_RESOURCE_FLAG_SEND_DONE_WITH_FILE)))
		return false;
	list_for_each_entry(b, list, write_blobs_list) {
		if (b->blob_location == BLOB_IN_WIM)
			return false; /* Keep grouped resource reads. */
		if (b->blob_location == BLOB_IN_WINDOWS_FILE && b->unhashed)
			found = true;
	}
	return found;
}

static void CALLBACK capture83_task(PTP_CALLBACK_INSTANCE instance, void *arg,
				    PTP_WORK work)
{
	struct capture83_slot *s = arg;
	u64 t = wgpu_now();
	(void)instance;
	(void)work;
	s->status = read_blob_into_buf(s->blob, s->data);
	s->read_ns = wgpu_now() - t;
	if (!s->status) {
		t = wgpu_now();
		sha1(s->data, s->blob->size, s->digest);
		s->hash_ns = wgpu_now() - t;
	}
	if (s->done) SetEvent(s->done);
}

/* Windows threadpool I/O uses completion ports. Keep buffers and handles
 * alive until the corresponding callback has completely returned. */
static void CALLBACK capture85_io(PTP_CALLBACK_INSTANCE inst, void *arg,
		void *op, ULONG result, ULONG_PTR bytes, PTP_IO io)
{
	struct capture83_slot *s = arg;
	(void)inst; (void)op; (void)io;
	s->read_ns = wgpu_now() - s->started;
	s->retry = result || bytes != s->blob->size;
	if (!s->retry) {
		u64 t = wgpu_now();
		sha1(s->data, bytes, s->digest);
		s->hash_ns = wgpu_now() - t;
	}
	SetEvent(s->done);
}

static void capture85_close(struct capture83_slot *s)
{
	if (s->io) {
		WaitForThreadpoolIoCallbacks(s->io, FALSE);
		CloseThreadpoolIo(s->io);
		s->io = NULL;
	}
	if (s->file) {
		CloseHandle(s->file);
		s->file = NULL;
	}
}

static bool capture85_start(struct capture83_slot *s)
{
	s->started = wgpu_now();
	s->file = win85_open_async(s->blob->windows_file);
	if (!s->file) return false;
	s->io = CreateThreadpoolIo(s->file, capture85_io, s, NULL);
	if (s->io) {
		DWORD got;
		memset(&s->op, 0, sizeof(s->op));
		StartThreadpoolIo(s->io);
		if (ReadFile(s->file, s->data, (DWORD)s->blob->size, &got, &s->op) ||
		    GetLastError() == ERROR_IO_PENDING)
			return true;
		CancelThreadpoolIo(s->io);
	}
	capture85_close(s);
	return false;
}

#include "io_control84.h"

static int capture83_read(struct list_head *list, struct write_blobs_ctx *ctx,
			  const struct read_blob_callbacks *cbs)
{
	struct capture83_slot q[CAP83_MAX] = {0};
	struct list_head *cur = list->next;
	unsigned limit = capture83_limit(), depth = min(limit, 4u);
	bool ready = io85_on("WIMLIB_READY_CAPTURE");
	bool native = io85_on("WIMLIB_ASYNC_CAPTURE");
	bool fixed = io85_on("WIMLIB_FIXED_READERS");
	if (fixed) depth = limit;
	struct capture83_slot *order[CAP83_MAX];
	u64 next = 0, bypass = 0, issued = 0, retried = 0, longest = 0, slow = 0, long_reads = 0;
	for (unsigned i = 0; i < CAP83_MAX; i++) order[i] = &q[i];
	unsigned count = 0, high = 0, low = 0, peak = 0;
	u64 bytes = 0, buffered = 0, reads = 0, hashes = 0, waits = 0;
	u64 files = 0, skipped = 0, serial = 0, peak_bytes = 0;
	u64 tick = wgpu_now(), window_wait = 0;
	int ret = 0;
	u64 last_total = 0, last_idle = 0;
	unsigned hot = 0;
	const char *hint = getenv("WIMLIB_CAPTURE_MIB");
	unsigned long ceiling = hint ? strtoul(hint, NULL, 10) : 64;
	if (ceiling < 32 || ceiling > 512)
		ceiling = 64;
	bool adapt = getenv("WIMLIB_IO_ADAPTIVE") &&
		     !strcmp(getenv("WIMLIB_IO_ADAPTIVE"), "1");
	u64 cap = ceiling << 20, budget = adapt ? min(cap, (u64)CAP83_BYTES) : cap;
	u64 stops = 0, previous_stops = 0, previous_files = 0, previous_bytes = 0;
	unsigned saturated = 0, trial = 0, old_depth = 0, cooldown = 0;
	u64 old_budget = 0;
	double baseline = 0, score = 0, trial_size = 0;
	unsigned losses = 0;
	LIVE_SET(LV_FS_LIMIT, budget >> 20);
	LIVE_SET(LV_FS_DEPTH, depth);
	capture83_cpu(&last_total, &last_idle);

	while (cur != list || count) {
		while (cur != list && count < depth) {
			struct blob_descriptor *b = list_entry(cur, struct blob_descriptor,
							      write_blobs_list);
			struct capture83_slot *s = order[count];
			if (!b->unhashed || b->blob_location != BLOB_IN_WINDOWS_FILE ||
			    !win83_can_buffer(b->windows_file) || b->size > (8u << 20))
				break;
			if (b->size + bytes > budget) {
				stops++;
				LIVE_ADD(LV_FS_BLOCKED, 1);
				break;
			}
			if ((native || ready) && !s->done) {
				s->done = CreateEventW(NULL, TRUE, FALSE, NULL);
				if (!s->done) break;
			}
			if (s->done) ResetEvent(s->done);
			if (!s->work)
				s->work = CreateThreadpoolWork(capture83_task, s, NULL);
			if (!s->work || !(s->data = MALLOC(b->size)))
				break;
			s->blob = b;
			bytes += b->size;
			LIVE_SET(LV_FS_BYTES, bytes);
			peak_bytes = max(peak_bytes, bytes);
			cur = cur->next;
			count++;
			peak = max(peak, count);
			s->tag = next++;
			s->status = 0;
			if (native && capture85_start(s)) issued++;
			else SubmitThreadpoolWork(s->work);
		}
		if (!count) {
			/* A barrier for special streams, large data and allocation failure. */
			struct blob_descriptor *b = list_entry(cur, struct blob_descriptor,
							      write_blobs_list);
			cur = cur->next;
			serial++;
			ret = read_blob_with_sha1(b, cbs, false);
			if (ret == BEGIN_BLOB_STATUS_SKIP_BLOB)
				ret = 0;
			if (ret)
				break;
			continue;
		}

		u64 start = wgpu_now();
		unsigned pick = 0;
		/* Bound bypass to two windows. Only the coordinator mutates lists. */
		if (ready && count > 1 && next - order[0]->tag <= 2 * limit) {
			HANDLE events[CAP83_MAX];
			for (unsigned i = 0; i < count; i++) events[i] = order[i]->done;
			DWORD id = WaitForMultipleObjects(count, events, FALSE, INFINITE);
			if (id < count) pick = id;
			if (pick) bypass++;
		}
		struct capture83_slot *s = order[pick];
		struct blob_descriptor *b = s->blob;
		if (s->io) {
			capture85_close(s);
			if (s->retry) {
				retried++;
				capture83_task(NULL, s, NULL);
			}
		} else WaitForThreadpoolWorkCallbacks(s->work, FALSE);
		u64 wait = wgpu_now() - start;
		waits += wait;
		longest = max(longest, wait);
		window_wait += wait;
		if ((ret = s->status))
			break;
		files++;
		LIVE_ADD(LV_FS_FILES, 1);
		reads += s->read_ns;
		slow += s->read_ns >= 10000000ULL;
		long_reads += s->read_ns >= 100000000ULL;
		hashes += s->hash_ns;
		bytes -= b->size;
		LIVE_SET(LV_FS_BYTES, bytes);
		buffered += b->size;
		b->corrupted = 0;
		ctx->prepared_hash = s->digest;
		ret = write_blob_begin_read(b, ctx);
		ctx->prepared_hash = NULL;
		if (ret == BEGIN_BLOB_STATUS_SKIP_BLOB) {
			/* begin_read may already have freed b. */
			skipped++;
			ret = 0;
		} else if (!ret) {
			ret = write_blob_process_chunk(b, 0, s->data, b->size, ctx);
			if (!ret && b->unhashed)
				copy_hash(b->hash, s->digest);
			ret = write_blob_end_read(b, ret, ctx);
		}
		FREE(s->data);
		s->data = NULL;
		if (ret)
			break;
		for (unsigned i = pick + 1; i < count; i++) order[i - 1] = order[i];
		order[count - 1] = s;
		count--;

		u64 now = wgpu_now();
		if (now - tick >= 1000000000ULL) {
			MEMORYSTATUSEX m = { .dwLength = sizeof(m) };
			BOOL valid = GlobalMemoryStatusEx(&m);
			int cpu = capture83_cpu(&last_total, &last_idle);
			hot = cpu >= 90 ? hot + 1 : 0;
			high = valid && m.dwMemoryLoad >= 75 ? high + 1 : 0;
			low = valid && cpu >= 0 && cpu < 85 && m.dwMemoryLoad < 70 &&
				window_wait > (now - tick) / 20 ? low + 1 : 0;
			unsigned before = depth;
			u64 before_budget = budget;
			bool blocked = stops - previous_stops >= 2;
			saturated = blocked && low ? saturated + 1 : 0;
			/* Smoothed score gives small streams a fixed scheduling cost. */
			double rate = ((buffered - previous_bytes) +
					4096.0 * (files - previous_files)) / (now - tick);
			double mean = (double)(buffered - previous_bytes) / max(1ULL, files - previous_files);
			score = score ? (score + rate) / 2 : rate;
			previous_bytes = buffered;
			previous_files = files;
			previous_stops = stops;
			if (cooldown)
				cooldown--;
			if (high >= 3 || hot >= 3) {
				depth = max(1u, depth / 2);
				if (adapt && high >= 3)
					budget = max(32ULL << 20, budget / 2);
				trial = 0;
				cooldown = 3;
				high = hot = 0;
			} else if (trial) {
				/* Changes in file mix invalidate the old throughput baseline. */
				if (mean > trial_size * 2 || mean * 2 < trial_size) {
					trial = 0;
					score = rate;
				} else {
					losses = score < baseline * 0.90 ? losses + 1 : 0;
					trial--;
				}
				if (!trial && losses >= 3) {
					depth = old_depth;
					budget = old_budget;
					cooldown = 5;
				}
			} else if (fixed && low >= 2 && !cooldown && depth < limit) {
				depth = min(limit, depth + 2);
				low = 0;
			} else if (!fixed && low >= 2 && !cooldown) {
				if (adapt && saturated >= 2 && budget < cap &&
				    m.ullAvailPhys > 2 * cap + (256ULL << 20)) {
					budget = min(cap, budget + max(32ULL << 20, budget / 2));
					saturated = 0;
				} else if (!adapt || !blocked) {
					depth = min(limit, depth + (adapt ? max(2u, depth / 2) : 2u));
				}
				if (adapt && (depth != before || budget != before_budget)) {
					old_depth = before;
					old_budget = before_budget;
					baseline = score;
					trial_size = mean;
					losses = 0;
					trial = 3;
				}
				low = 0;
			}
			LIVE_SET(LV_FS_LIMIT, budget >> 20);
			LIVE_SET(LV_FS_DEPTH, depth);
			if (before != depth || budget != before_budget)
				fwprintf(stderr, L"[capture84] depth=%u cpu=%d ram=%lu budgetMiB=%llu stops=%llu\n",
					 depth, cpu, (unsigned long)m.dwMemoryLoad, budget >> 20, stops);
			tick = now;
			window_wait = 0;
		}
	}
	for (unsigned i = 0; i < CAP83_MAX; i++) {
		if (q[i].work) {
			WaitForThreadpoolWorkCallbacks(q[i].work, TRUE);
			CloseThreadpoolWork(q[i].work);
		}
		capture85_close(&q[i]);
		if (q[i].done) CloseHandle(q[i].done);
		FREE(q[i].data);
	}
	LIVE_SET(LV_FS_BYTES, 0);
	fwprintf(stderr, L"[capture85] ready=%d async=%llu bypass=%llu retries=%llu maxWaitNs=%llu reads10ms=%llu reads100ms=%llu finalReaders=%u fixed=%d\n",
		 ready, issued, bypass, retried, longest, slow, long_reads, depth, fixed);
	fwprintf(stderr, L"[capture84] capacityStops=%llu finalMiB=%llu\n", stops, budget >> 20);
	fwprintf(stderr, L"[capture83] files=%llu bytes=%llu skipped=%llu serial=%llu "
		 L"peak=%u peakBytes=%llu readWorkerNs=%llu hashWorkerNs=%llu "
		 L"orderedReadWaitNs=%llu status=%d\n", files, buffered, skipped,
		 serial, peak, peak_bytes, reads, hashes, waits, ret);
	return ret;
}
