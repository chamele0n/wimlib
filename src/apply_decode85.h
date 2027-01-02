/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Reuse the resident LZX decoder only on the apply coordinator. Every
 * returned chunk still goes through the normal host blob digest check.
 */
static _Thread_local struct {
	struct resident76 *gpu;
	unsigned credit, failures;
	unsigned long long chunks, cpu, ns;
} ad85;

void apply85_gpu_start(void)
{
	if (!flag("WIMLIB_GPU_APPLY")) return;
	memset(&ad85, 0, sizeof(ad85));
	ad85.credit = 99;
	ad85.gpu = resident_open();
	if (!ad85.gpu)
		fwprintf(stderr, L"[decode85] OpenCL unavailable, using CPU\n");
}

void apply85_gpu_stop(void)
{
	if (!ad85.gpu) return;
	fwprintf(stderr, L"[decode85] gpuChunks=%llu cpuBatchChunks=%llu failures=%u wallNs=%llu\n",
		 ad85.chunks, ad85.cpu, ad85.failures, ad85.ns);
	resident_close(ad85.gpu);
	ad85.gpu = NULL;
}

int apply85_gpu_decode(const unsigned char *src, const unsigned *offsets,
		       unsigned n, unsigned char *dst)
{
	struct resident76 *g = ad85.gpu;
	if (!g || !n || n > 256) return 0;
	if (ad85.failures >= 3 || n > resident_capacity(g)) goto cpu;
	ad85.credit += resident_duty(g);
	if (ad85.credit < 100) goto cpu;
	ad85.credit -= 100;
	unsigned desc[256][4];
	unsigned char ok[256];
	size_t width = n;
	struct runtime *r = g->r;
	unsigned long long t = wgpu_now();
	if (offsets[0] || offsets[n] > 32768u * n) goto cpu;
	for (unsigned i = 0; i < n; i++) {
		if (offsets[i+1] <= offsets[i] || offsets[i+1]-offsets[i] > 32768) goto cpu;
		desc[i][0] = offsets[i];
		desc[i][1] = offsets[i+1] - offsets[i];
		desc[i][2] = i * 32768;
		desc[i][3] = 32768;
	}
#define DO85(expr) do { if (cl_failed(0, #expr, (expr))) goto retry; } while (0)
	cl_mem args[] = {g->src,g->desc,g->dst,g->ok};
	for (unsigned i = 0; i < 4; i++)
		DO85(r->clSetKernelArg(g->decode,i,sizeof(cl_mem),&args[i]));
	DO85(r->clEnqueueWriteBuffer(g->queue,g->src,CL_TRUE,0,offsets[n],src,0,NULL,NULL));
	DO85(r->clEnqueueWriteBuffer(g->queue,g->desc,CL_TRUE,0,n*16,desc,0,NULL,NULL));
	DO85(r->clEnqueueNDRangeKernel(g->queue,g->decode,1,NULL,&width,NULL,0,NULL,NULL));
	DO85(r->clEnqueueReadBuffer(g->queue,g->ok,CL_TRUE,0,n,ok,0,NULL,NULL));
	for (unsigned i = 0; i < n; i++) if (!ok[i]) goto retry;
	DO85(r->clEnqueueReadBuffer(g->queue,g->dst,CL_TRUE,0,n*32768,dst,0,NULL,NULL));
#undef DO85
	g->uploaded += offsets[n] + 16*n;
	g->downloaded += n*32768 + n;
	g->processed += n*32768;
	g->batches++;
	ad85.ns += wgpu_now() - t;
	ad85.chunks += n;
	return 1;
retry:
	r->clFinish(g->queue);
	ad85.failures++;
cpu:
	ad85.cpu += n;
	return 0;
}
