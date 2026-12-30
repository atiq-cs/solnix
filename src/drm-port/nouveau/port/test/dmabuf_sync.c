/* SPDX-License-Identifier: MIT */
/*
 * dmabuf_sync.c -- implicit sync on nouveau's dma-buf fds, driven by NVK.
 *
 *   dmabuf_sync [spv] [iters]     (default ./dmabuf_sync.spv, 20000)
 *
 * The checks are Linux's dma-buf uAPI as Mesa's WSI and smithay use it:
 * DMA_BUF_IOCTL_EXPORT_SYNC_FILE, DMA_BUF_IOCTL_IMPORT_SYNC_FILE and
 * poll(2) on the dma-buf fd and on the sync_file fds those give.
 *
 *  1. Idle: a fresh exported buffer polls readable and writable at once;
 *     its exported sync_file is already signalled; DMA_BUF_IOCTL_SYNC is 0;
 *     EXPORT with no flags and IMPORT of a non-sync_file fd are EINVAL.
 *  2. Busy: one compute dispatch writes the exported buffer A, slowly
 *     (dmabuf_sync.comp).  Right after the submit, while the Vulkan fence
 *     still reads NOT_READY: A polls neither readable nor writable, and the
 *     sync_files exported from it (read and write) are not readable.
 *     Buffers made after the submit start idle (the control); B gets the
 *     job's semaphore as a sync_file imported as a READER and C gets A's
 *     sync_file imported as a WRITER, so B stays readable (only writers
 *     block a read) but not writable, and C is neither.
 *  3. Each of those fds turns readable (or writable) by a blocking poll,
 *     the Vulkan fence then reads SUCCESS, and A holds what the shader
 *     wrote.  A poll that comes back before the job finished is a FAIL.
 *
 * "dmabuf_sync: PASS" on success; exit 1 otherwise.  Links libvulkan only;
 * run it with NVK as the only ICD.
 */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <vulkan/vulkan.h>

#define	N	(1u << 20)

/* include/uapi/linux/dma-buf.h, Linux _IOC encoding (solnix userland's) */
#define	DMA_BUF_SYNC_READ	1u
#define	DMA_BUF_SYNC_WRITE	2u
#define	DMA_BUF_IOCTL_SYNC		0x40086200u
#define	DMA_BUF_IOCTL_EXPORT_SYNC_FILE	0xc0086202u
#define	DMA_BUF_IOCTL_IMPORT_SYNC_FILE	0x40086203u
struct dmabuf_syncfile { uint32_t flags; int32_t fd; };

#define	CHK(x) do { VkResult r_ = (x); if (r_ != VK_SUCCESS) { \
	fprintf(stderr, "dmabuf_sync: %s = %d\n", #x, r_); exit(1); } } while (0)

static int fails;
static VkDevice dev;
static PFN_vkGetMemoryFdKHR getmemfd;
static PFN_vkGetSemaphoreFdKHR getsemfd;

static void
expect(int ok, const char *what)
{
	printf("%s %s\n", ok ? "ok  " : "FAIL", what);
	if (!ok)
		fails++;
}

static double
now_ms(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (ts.tv_sec * 1e3 + ts.tv_nsec / 1e6);
}

/* poll(2) one fd for ev with timeout ms: the revents, or -1. */
static int
poll1(int fd, short ev, int ms)
{
	struct pollfd p = { .fd = fd, .events = ev };
	int n = poll(&p, 1, ms);

	return (n < 0 ? -1 : n == 0 ? 0 : p.revents);
}

static int
export_sync(int dfd, uint32_t flags, int *sfd)
{
	struct dmabuf_syncfile a = { .flags = flags, .fd = -1 };

	if (ioctl(dfd, (int)DMA_BUF_IOCTL_EXPORT_SYNC_FILE, &a) != 0)
		return (errno);
	*sfd = a.fd;
	return (0);
}

static int
import_sync(int dfd, uint32_t flags, int sfd)
{
	struct dmabuf_syncfile a = { .flags = flags, .fd = sfd };

	return (ioctl(dfd, (int)DMA_BUF_IOCTL_IMPORT_SYNC_FILE, &a) != 0 ?
	    errno : 0);
}

static uint32_t *
readfile(const char *path, size_t *len)
{
	FILE *f = fopen(path, "rb");
	uint32_t *b;

	if (f == NULL) {
		perror(path);
		exit(1);
	}
	fseek(f, 0, SEEK_END);
	*len = (size_t)ftell(f);
	fseek(f, 0, SEEK_SET);
	b = malloc(*len);
	if (fread(b, 1, *len, f) != *len) {
		perror("fread");
		exit(1);
	}
	fclose(f);
	return (b);
}

/* The first host-visible, host-coherent type in bits, or exit. */
static uint32_t
memtype(VkPhysicalDevice pd, uint32_t bits)
{
	VkPhysicalDeviceMemoryProperties mp;
	VkMemoryPropertyFlags want = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
	    VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;

	vkGetPhysicalDeviceMemoryProperties(pd, &mp);
	for (uint32_t i = 0; i < mp.memoryTypeCount; i++)
		if ((bits & (1u << i)) &&
		    (mp.memoryTypes[i].propertyFlags & want) == want)
			return (i);
	fprintf(stderr, "dmabuf_sync: no host-visible memory type\n");
	exit(1);
}

/* Exportable memory of size sz and type mt, and its dma-buf fd. */
static VkDeviceMemory
dmabuf_mem(VkDeviceSize sz, uint32_t mt, VkBuffer buf, int *fdp)
{
	VkExportMemoryAllocateInfo ex = { .sType =
	    VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO,
	    .handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
	VkMemoryDedicatedAllocateInfo ded = { .sType =
	    VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO, .buffer = buf };
	VkMemoryAllocateInfo mai = { .sType =
	    VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .pNext = &ex,
	    .allocationSize = sz, .memoryTypeIndex = mt };
	VkMemoryGetFdInfoKHR gi = { .sType =
	    VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR,
	    .handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
	VkDeviceMemory m;

	if (buf != VK_NULL_HANDLE)
		ex.pNext = &ded;
	CHK(vkAllocateMemory(dev, &mai, NULL, &m));
	gi.memory = m;
	CHK(getmemfd(dev, &gi, fdp));
	return (m);
}

/* The shader's value for element i, on the CPU. */
static uint32_t
lcg(uint32_t i, uint32_t iters)
{
	uint32_t x = i;

	for (uint32_t k = 0; k < iters; k++)
		x = x * 1664525u + 1013904223u;
	return (x);
}

/* 1: an idle buffer, and the argument checks. */
static void
check_idle(int fd)
{
	int sfd = -1, nfd = open("/dev/null", O_RDWR);

	expect(poll1(fd, POLLIN | POLLOUT, 0) == (POLLIN | POLLOUT),
	    "idle: A polls readable and writable at once");
	expect(export_sync(fd, DMA_BUF_SYNC_READ, &sfd) == 0 && sfd >= 0,
	    "idle: EXPORT_SYNC_FILE(READ) gives an fd");
	expect(poll1(sfd, POLLIN, 0) == POLLIN,
	    "idle: that sync_file is already signalled");
	expect(ioctl(fd, (int)DMA_BUF_IOCTL_SYNC, &(uint64_t){ 0 }) == 0,
	    "idle: DMA_BUF_IOCTL_SYNC is 0");
	expect(export_sync(fd, 0, &(int){ -1 }) == EINVAL,
	    "NEG: EXPORT_SYNC_FILE with no flags is EINVAL");
	expect(import_sync(fd, DMA_BUF_SYNC_WRITE, nfd) == EINVAL,
	    "NEG: IMPORT_SYNC_FILE of /dev/null is EINVAL");
	expect(import_sync(fd, DMA_BUF_SYNC_WRITE, fd) == EINVAL,
	    "NEG: IMPORT_SYNC_FILE of a dma-buf fd is EINVAL");
	expect(import_sync(sfd, DMA_BUF_SYNC_WRITE, sfd) == ENOTTY,
	    "NEG: IMPORT_SYNC_FILE on a sync_file fd is ENOTTY");
	(void) close(sfd);
	(void) close(nfd);
}

/* A blocking poll that must come back with want only after the fence. */
static void
wait_ready(const char *what, int fd, short ev, short want, VkFence fence,
    double t0)
{
	char line[160];
	int r = poll1(fd, ev, 30000);
	double t = now_ms() - t0;
	VkResult st = vkGetFenceStatus(dev, fence);

	(void) snprintf(line, sizeof (line),
	    "%s: poll -> 0x%x at %.1f ms, Vulkan fence then %s", what, r, t,
	    st == VK_SUCCESS ? "SUCCESS" : "NOT_READY");
	expect(r == want && st == VK_SUCCESS, line);
}

int
main(int argc, char **argv)
{
	const char *spv = argc > 1 ? argv[1] : "./dmabuf_sync.spv";
	uint32_t iters = argc > 2 ? (uint32_t)strtoul(argv[2], NULL, 0) : 20000;
	const char *dext[] = { VK_KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME,
	    VK_EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME,
	    VK_KHR_EXTERNAL_SEMAPHORE_FD_EXTENSION_NAME };
	VkApplicationInfo ai = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
	    .apiVersion = VK_API_VERSION_1_3 };
	VkInstanceCreateInfo ici = { .sType =
	    VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &ai };
	VkPhysicalDeviceDriverProperties drv = { .sType =
	    VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES };
	VkPhysicalDeviceProperties2 p2 = { .sType =
	    VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &drv };
	VkQueueFamilyProperties qfp[16];
	VkInstance inst;
	VkPhysicalDevice pd;
	VkQueue q;
	uint32_t n = 1, qf, nq = 16, mt, *ptr, bad = 0;
	float prio = 1.0f;
	size_t len;
	uint32_t *code;
	int fa, fb, fc, sfr = -1, sfw = -1, ssem = -1;
	double t0;

	/* The device: NVK, with dma-buf memory and sync_fd semaphores. */
	CHK(vkCreateInstance(&ici, NULL, &inst));
	CHK(vkEnumeratePhysicalDevices(inst, &n, &pd));
	vkGetPhysicalDeviceProperties2(pd, &p2);
	printf("device: %s\ndriver: %s (%s)\niters: %u\n",
	    p2.properties.deviceName, drv.driverName, drv.driverInfo, iters);
	vkGetPhysicalDeviceQueueFamilyProperties(pd, &nq, qfp);
	for (qf = 0; qf < nq; qf++)
		if (qfp[qf].queueFlags & VK_QUEUE_COMPUTE_BIT)
			break;
	VkDeviceQueueCreateInfo qci = { .sType =
	    VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueFamilyIndex = qf,
	    .queueCount = 1, .pQueuePriorities = &prio };
	VkDeviceCreateInfo dci = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
	    .queueCreateInfoCount = 1, .pQueueCreateInfos = &qci,
	    .enabledExtensionCount = 3, .ppEnabledExtensionNames = dext };
	CHK(vkCreateDevice(pd, &dci, NULL, &dev));
	vkGetDeviceQueue(dev, qf, 0, &q);
	getmemfd = (PFN_vkGetMemoryFdKHR)vkGetDeviceProcAddr(dev,
	    "vkGetMemoryFdKHR");
	getsemfd = (PFN_vkGetSemaphoreFdKHR)vkGetDeviceProcAddr(dev,
	    "vkGetSemaphoreFdKHR");

	/* A: the shader's output buffer, exported as a dma-buf. */
	VkExternalMemoryBufferCreateInfo xb = { .sType =
	    VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_BUFFER_CREATE_INFO,
	    .handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
	VkBufferCreateInfo bci = { .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
	    .pNext = &xb, .size = N * 4,
	    .usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT };
	VkMemoryRequirements mr;
	VkBuffer buf;
	VkDeviceMemory ma, mb, mc;
	CHK(vkCreateBuffer(dev, &bci, NULL, &buf));
	vkGetBufferMemoryRequirements(dev, buf, &mr);
	mt = memtype(pd, mr.memoryTypeBits);
	ma = dmabuf_mem(mr.size, mt, buf, &fa);
	CHK(vkBindBufferMemory(dev, buf, ma, 0));
	CHK(vkMapMemory(dev, ma, 0, VK_WHOLE_SIZE, 0, (void **)&ptr));
	memset(ptr, 0, N * 4);
	check_idle(fa);

	/* The pipeline: dmabuf_sync.comp over A, iters in a push constant. */
	VkDescriptorSetLayoutBinding bind = { .binding = 0,
	    .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
	    .descriptorCount = 1, .stageFlags = VK_SHADER_STAGE_COMPUTE_BIT };
	VkDescriptorSetLayoutCreateInfo dlci = { .sType =
	    VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
	    .bindingCount = 1, .pBindings = &bind };
	VkDescriptorSetLayout dsl;
	CHK(vkCreateDescriptorSetLayout(dev, &dlci, NULL, &dsl));
	VkPushConstantRange pcr = { .stageFlags = VK_SHADER_STAGE_COMPUTE_BIT,
	    .size = 4 };
	VkPipelineLayoutCreateInfo plci = { .sType =
	    VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO, .setLayoutCount = 1,
	    .pSetLayouts = &dsl, .pushConstantRangeCount = 1,
	    .pPushConstantRanges = &pcr };
	VkPipelineLayout pl;
	CHK(vkCreatePipelineLayout(dev, &plci, NULL, &pl));
	code = readfile(spv, &len);
	VkShaderModuleCreateInfo smci = { .sType =
	    VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, .codeSize = len,
	    .pCode = code };
	VkShaderModule sm;
	CHK(vkCreateShaderModule(dev, &smci, NULL, &sm));
	VkComputePipelineCreateInfo cpci = { .sType =
	    VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO, .layout = pl,
	    .stage = { .sType =
	    VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
	    .stage = VK_SHADER_STAGE_COMPUTE_BIT, .module = sm, .pName = "main" } };
	VkPipeline pipe;
	CHK(vkCreateComputePipelines(dev, VK_NULL_HANDLE, 1, &cpci, NULL, &pipe));
	VkDescriptorPoolSize ps = { VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1 };
	VkDescriptorPoolCreateInfo dpci = { .sType =
	    VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, .maxSets = 1,
	    .poolSizeCount = 1, .pPoolSizes = &ps };
	VkDescriptorPool dp;
	CHK(vkCreateDescriptorPool(dev, &dpci, NULL, &dp));
	VkDescriptorSetAllocateInfo dsai = { .sType =
	    VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, .descriptorPool = dp,
	    .descriptorSetCount = 1, .pSetLayouts = &dsl };
	VkDescriptorSet ds;
	CHK(vkAllocateDescriptorSets(dev, &dsai, &ds));
	VkDescriptorBufferInfo dbi = { buf, 0, VK_WHOLE_SIZE };
	VkWriteDescriptorSet w = { .sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
	    .dstSet = ds, .descriptorCount = 1,
	    .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
	    .pBufferInfo = &dbi };
	vkUpdateDescriptorSets(dev, 1, &w, 0, NULL);
	VkCommandPoolCreateInfo cpi = { .sType =
	    VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .queueFamilyIndex = qf };
	VkCommandPool cp;
	CHK(vkCreateCommandPool(dev, &cpi, NULL, &cp));
	VkCommandBufferAllocateInfo cbai = { .sType =
	    VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = cp,
	    .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 1 };
	VkCommandBuffer cb;
	CHK(vkAllocateCommandBuffers(dev, &cbai, &cb));
	VkCommandBufferBeginInfo cbbi = { .sType =
	    VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
	CHK(vkBeginCommandBuffer(cb, &cbbi));
	vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
	vkCmdBindDescriptorSets(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pl, 0, 1, &ds,
	    0, NULL);
	vkCmdPushConstants(cb, pl, VK_SHADER_STAGE_COMPUTE_BIT, 0, 4, &iters);
	vkCmdDispatch(cb, N / 64, 1, 1);
	CHK(vkEndCommandBuffer(cb));

	/* 2: submit, signalling a fence and an exportable semaphore. */
	VkExportSemaphoreCreateInfo xs = { .sType =
	    VK_STRUCTURE_TYPE_EXPORT_SEMAPHORE_CREATE_INFO,
	    .handleTypes = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT };
	VkSemaphoreCreateInfo sci = { .sType =
	    VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, .pNext = &xs };
	VkSemaphore sem;
	CHK(vkCreateSemaphore(dev, &sci, NULL, &sem));
	VkFenceCreateInfo fci = { .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
	VkFence fence;
	CHK(vkCreateFence(dev, &fci, NULL, &fence));
	VkSubmitInfo si = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
	    .commandBufferCount = 1, .pCommandBuffers = &cb,
	    .signalSemaphoreCount = 1, .pSignalSemaphores = &sem };
	t0 = now_ms();
	CHK(vkQueueSubmit(q, 1, &si, fence));

	int r_in = poll1(fa, POLLIN, 0), r_out = poll1(fa, POLLOUT, 0);
	VkResult busy = vkGetFenceStatus(dev, fence);
	printf("busy at %.1f ms: Vulkan fence %s\n", now_ms() - t0,
	    busy == VK_NOT_READY ? "NOT_READY" : "SUCCESS");
	if (busy != VK_NOT_READY) {
		printf("FAIL the job finished before the checks: raise iters\n");
		return (1);
	}
	expect(r_in == 0, "NEG busy: A does not poll readable (a writer runs)");
	expect(r_out == 0, "NEG busy: A does not poll writable");
	expect(export_sync(fa, DMA_BUF_SYNC_READ, &sfr) == 0 &&
	    poll1(sfr, POLLIN, 0) == 0,
	    "NEG busy: A's EXPORT_SYNC_FILE(READ) sync_file is not signalled");
	expect(export_sync(fa, DMA_BUF_SYNC_WRITE, &sfw) == 0 &&
	    poll1(sfw, POLLIN, 0) == 0,
	    "NEG busy: A's EXPORT_SYNC_FILE(WRITE) sync_file is not signalled");
	VkSemaphoreGetFdInfoKHR sgi = { .sType =
	    VK_STRUCTURE_TYPE_SEMAPHORE_GET_FD_INFO_KHR, .semaphore = sem,
	    .handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT };
	CHK(getsemfd(dev, &sgi, &ssem));
	expect(poll1(ssem, POLLIN, 0) == 0,
	    "NEG busy: the semaphore's sync_file is not signalled");

	/* B and C come after the submit, so the job does not touch them. */
	mb = dmabuf_mem(65536, mt, VK_NULL_HANDLE, &fb);
	mc = dmabuf_mem(65536, mt, VK_NULL_HANDLE, &fc);
	expect(poll1(fb, POLLIN | POLLOUT, 0) == (POLLIN | POLLOUT) &&
	    poll1(fc, POLLIN | POLLOUT, 0) == (POLLIN | POLLOUT),
	    "control: B and C, made after the submit, are idle");
	expect(import_sync(fb, DMA_BUF_SYNC_READ, ssem) == 0,
	    "IMPORT_SYNC_FILE(READ) of the semaphore's sync_file into B");
	expect(import_sync(fc, DMA_BUF_SYNC_WRITE, sfr) == 0,
	    "IMPORT_SYNC_FILE(WRITE) of A's sync_file into C");
	expect(poll1(fb, POLLIN, 0) == POLLIN && poll1(fb, POLLOUT, 0) == 0,
	    "busy: B (a reader) polls readable but not writable");
	expect(poll1(fc, POLLIN, 0) == 0 && poll1(fc, POLLOUT, 0) == 0,
	    "NEG busy: C (a writer) polls neither readable nor writable");

	/* 3: each fd turns ready, and only after the GPU work. */
	wait_ready("A readable", fa, POLLIN, POLLIN, fence, t0);
	wait_ready("A writable", fa, POLLOUT, POLLOUT, fence, t0);
	wait_ready("A's READ sync_file", sfr, POLLIN, POLLIN, fence, t0);
	wait_ready("A's WRITE sync_file", sfw, POLLIN, POLLIN, fence, t0);
	wait_ready("the semaphore's sync_file", ssem, POLLIN, POLLIN, fence, t0);
	wait_ready("B writable", fb, POLLOUT, POLLOUT, fence, t0);
	wait_ready("C readable", fc, POLLIN, POLLIN, fence, t0);
	CHK(vkWaitForFences(dev, 1, &fence, VK_TRUE, 10000000000ull));
	printf("job done by %.1f ms\n", now_ms() - t0);
	for (uint32_t i = 0; i < N; i += N / 64)
		if (ptr[i] != lcg(i, iters))
			bad++;
	expect(bad == 0 && ptr[N - 1] == lcg(N - 1, iters),
	    "A holds what the shader wrote (65 elements checked)");
	expect(poll1(fa, POLLIN | POLLOUT, 0) == (POLLIN | POLLOUT),
	    "idle again: A polls readable and writable at once");

	(void) close(ssem); (void) close(sfw); (void) close(sfr);
	(void) close(fa); (void) close(fb); (void) close(fc);
	vkUnmapMemory(dev, ma);
	vkDestroyFence(dev, fence, NULL);
	vkDestroySemaphore(dev, sem, NULL);
	vkDestroyCommandPool(dev, cp, NULL);
	vkDestroyDescriptorPool(dev, dp, NULL);
	vkDestroyPipeline(dev, pipe, NULL);
	vkDestroyShaderModule(dev, sm, NULL);
	vkDestroyPipelineLayout(dev, pl, NULL);
	vkDestroyDescriptorSetLayout(dev, dsl, NULL);
	vkDestroyBuffer(dev, buf, NULL);
	vkFreeMemory(dev, ma, NULL);
	vkFreeMemory(dev, mb, NULL);
	vkFreeMemory(dev, mc, NULL);
	vkDestroyDevice(dev, NULL);
	vkDestroyInstance(inst, NULL);
	printf("dmabuf_sync: %s (%d failed)\n", fails ? "FAIL" : "PASS", fails);
	return (fails ? 1 : 0);
}
