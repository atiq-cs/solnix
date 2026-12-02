/*
 * test-nvidia-zone-vadd.c (nvlx1): a CUDA driver API smoke test against NVIDIA's own libcuda.so.1, no toolkit.
 * The few prototypes it needs are declared here (CUDA's driver API is a stable C ABI: the _v2 entry points take
 * size_t sizes and 64-bit device pointers).  The kernel is hand-written PTX, JIT-compiled by libcuda.
 *   ./vadd          : cuInit, device, context, cuMemAlloc x3, H2D, launch vadd over N floats, D2H, check
 *   ./vadd managed  : the same with cuMemAllocManaged (nvidia-uvm), touching the buffers from the CPU
 * Prints one line per step with the CUresult, exits 0 only if every element of c equals a + b.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <dlfcn.h>

typedef int CUresult;
typedef int CUdevice;
typedef void *CUcontext;
typedef void *CUmodule;
typedef void *CUfunction;
typedef unsigned long long CUdeviceptr;

static const char ptx[] =
	".version 7.0\n.target sm_80\n.address_size 64\n"
	".visible .entry vadd(.param .u64 pa, .param .u64 pb, .param .u64 pc, .param .u32 pn)\n{\n"
	" .reg .pred p;\n .reg .b32 r<6>;\n .reg .b64 rd<11>;\n .reg .f32 f<4>;\n"
	" ld.param.u64 rd1, [pa];\n ld.param.u64 rd2, [pb];\n ld.param.u64 rd3, [pc];\n ld.param.u32 r1, [pn];\n"
	" mov.u32 r2, %ctaid.x;\n mov.u32 r3, %ntid.x;\n mov.u32 r4, %tid.x;\n mad.lo.s32 r5, r2, r3, r4;\n"
	" setp.ge.u32 p, r5, r1;\n @p bra DONE;\n"
	" cvta.to.global.u64 rd4, rd1;\n cvta.to.global.u64 rd5, rd2;\n cvta.to.global.u64 rd6, rd3;\n"
	" mul.wide.u32 rd7, r5, 4;\n add.s64 rd8, rd4, rd7;\n add.s64 rd9, rd5, rd7;\n add.s64 rd10, rd6, rd7;\n"
	" ld.global.f32 f1, [rd8];\n ld.global.f32 f2, [rd9];\n add.f32 f3, f1, f2;\n st.global.f32 [rd10], f3;\n"
	"DONE:\n ret;\n}\n";

static void *lib;
static CUresult (*errname)(CUresult, const char **);

/* Look up one driver API entry point; a missing one is fatal. */
static void *sym(const char *name)
{
	void *p = dlsym(lib, name);
	if (p == NULL) {
		fprintf(stderr, "dlsym %s: %s\n", name, dlerror());
		exit(2);
	}
	return p;
}

/* Print a step's result; stop the program on the first failure. */
static void check(const char *step, CUresult r)
{
	const char *s = "?";
	if (errname != NULL)
		errname(r, &s);
	printf("%-22s %d %s\n", step, r, r == 0 ? "OK" : s);
	fflush(stdout);
	if (r != 0)
		exit(1);
}

int main(int argc, char **argv)
{
	int managed = argc > 1 && strcmp(argv[1], "managed") == 0;
	unsigned int n = 1 << 20;
	size_t bytes = n * sizeof (float);
	CUdevice dev;
	CUcontext ctx;
	CUmodule mod;
	CUfunction fn;
	CUdeviceptr da, db, dc;
	char name[128];
	int count = 0, ver = 0;
	size_t total = 0;

	/* Step 1: the library itself, unmodified, from the zone's own /usr/lib. */
	lib = dlopen("libcuda.so.1", RTLD_NOW);
	if (lib == NULL) {
		fprintf(stderr, "dlopen libcuda.so.1: %s\n", dlerror());
		return 2;
	}
	errname = (CUresult (*)(CUresult, const char **))dlsym(lib, "cuGetErrorName");

	/* Step 2: init, device, context. */
	check("cuInit", ((CUresult (*)(unsigned))sym("cuInit"))(0));
	check("cuDriverGetVersion", ((CUresult (*)(int *))sym("cuDriverGetVersion"))(&ver));
	printf("driver version %d\n", ver);
	check("cuDeviceGetCount", ((CUresult (*)(int *))sym("cuDeviceGetCount"))(&count));
	printf("devices %d\n", count);
	check("cuDeviceGet", ((CUresult (*)(CUdevice *, int))sym("cuDeviceGet"))(&dev, 0));
	check("cuDeviceGetName", ((CUresult (*)(char *, int, CUdevice))sym("cuDeviceGetName"))(name, sizeof (name), dev));
	check("cuDeviceTotalMem", ((CUresult (*)(size_t *, CUdevice))sym("cuDeviceTotalMem_v2"))(&total, dev));
	printf("device 0: %s, %zu bytes\n", name, total);
	check("cuCtxCreate", ((CUresult (*)(CUcontext *, unsigned, CUdevice))sym("cuCtxCreate_v2"))(&ctx, 0, dev));

	/* Step 3: memory, plain device memory or managed (UVM). */
	float *ha = malloc(bytes), *hb = malloc(bytes), *hc = malloc(bytes);
	for (unsigned int i = 0; i < n; i++) {
		ha[i] = (float)i;
		hb[i] = 2.0f * (float)i;
	}
	if (managed) {
		CUresult (*mm)(CUdeviceptr *, size_t, unsigned) = sym("cuMemAllocManaged");
		check("cuMemAllocManaged a", mm(&da, bytes, 1));
		check("cuMemAllocManaged b", mm(&db, bytes, 1));
		check("cuMemAllocManaged c", mm(&dc, bytes, 1));
		memcpy((void *)(uintptr_t)da, ha, bytes);
		memcpy((void *)(uintptr_t)db, hb, bytes);
	} else {
		CUresult (*ma)(CUdeviceptr *, size_t) = sym("cuMemAlloc_v2");
		CUresult (*h2d)(CUdeviceptr, const void *, size_t) = sym("cuMemcpyHtoD_v2");
		check("cuMemAlloc a", ma(&da, bytes));
		check("cuMemAlloc b", ma(&db, bytes));
		check("cuMemAlloc c", ma(&dc, bytes));
		check("cuMemcpyHtoD a", h2d(da, ha, bytes));
		check("cuMemcpyHtoD b", h2d(db, hb, bytes));
	}

	/* Step 4: JIT the PTX and launch 4096 blocks of 256 threads. */
	check("cuModuleLoadData", ((CUresult (*)(CUmodule *, const void *))sym("cuModuleLoadData"))(&mod, ptx));
	check("cuModuleGetFunction",
	    ((CUresult (*)(CUfunction *, CUmodule, const char *))sym("cuModuleGetFunction"))(&fn, mod, "vadd"));
	void *args[] = { &da, &db, &dc, &n };
	check("cuLaunchKernel", ((CUresult (*)(CUfunction, unsigned, unsigned, unsigned, unsigned, unsigned, unsigned,
	    unsigned, void *, void **, void **))sym("cuLaunchKernel"))(fn, n / 256, 1, 1, 256, 1, 1, 0, NULL, args, NULL));
	check("cuCtxSynchronize", ((CUresult (*)(void))sym("cuCtxSynchronize"))());

	/* Step 5: read back and check every element. */
	if (managed)
		memcpy(hc, (void *)(uintptr_t)dc, bytes);
	else
		check("cuMemcpyDtoH c", ((CUresult (*)(void *, CUdeviceptr, size_t))sym("cuMemcpyDtoH_v2"))(hc, dc, bytes));
	unsigned int bad = 0;
	for (unsigned int i = 0; i < n; i++)
		if (hc[i] != 3.0f * (float)i)
			bad++;
	printf("%s vadd n=%u mismatches=%u %s\n", managed ? "managed" : "device", n, bad, bad == 0 ? "PASS" : "FAIL");
	return bad == 0 ? 0 : 1;
}
