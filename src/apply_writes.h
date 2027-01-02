/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Only ordinary single-target streams are eligible. Writes use explicit
 * offsets and own their input until completion. Drain before closing handles.
 */
struct write83_slot {
	PTP_WORK work;
	HANDLE file;
	u64 offset;
	size_t size;
	int status;
	u8 buffer[65536];
};
struct write83_queue {
	struct write83_slot slot[4];
	unsigned count, head;
	u64 submitted, wait_ns;
};

static void CALLBACK write83_task(PTP_CALLBACK_INSTANCE inst, void *arg, PTP_WORK work)
{
	struct write83_slot *s = arg;
	(void)inst;
	(void)work;
	s->status = pwrite_to_handle(s->file, s->buffer, s->size, s->offset);
}

static int write83_pop(struct write83_queue *q)
{
	struct write83_slot *s = &q->slot[q->head];
	u64 start = wgpu_now();
	WaitForThreadpoolWorkCallbacks(s->work, FALSE);
	q->wait_ns += wgpu_now() - start;
	q->head = (q->head + 1) % 4;
	q->count--;
	return s->status;
}

static int write83_drain(struct write83_queue *q, int status)
{
	while (q && q->count) {
		int ret = write83_pop(q);
		if (!status)
			status = ret;
	}
	return status;
}

static int write83_submit(struct write83_queue *q, HANDLE file, const void *p,
			  size_t size, u64 offset)
{
	if (q->count == 4) {
		int ret = write83_pop(q);
		if (ret)
			return ret;
	}
	struct write83_slot *s = &q->slot[(q->head + q->count) % 4];
	if (!s->work)
		s->work = CreateThreadpoolWork(write83_task, s, NULL);
	if (!s->work)
		return pwrite_to_handle(file, p, size, offset);
	memcpy(s->buffer, p, size);
	s->file = file;
	s->size = size;
	s->offset = offset;
	q->count++;
	q->submitted++;
	LIVE_ADD(LV_WRITE_JOBS, 1);
	SubmitThreadpoolWork(s->work);
	return 0;
}
