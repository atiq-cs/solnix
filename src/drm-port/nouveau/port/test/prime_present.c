/* SPDX-License-Identifier: MIT */
/*
 * prime_present.c -- the PRIME presentation path, as Mesa's Vulkan WSI takes
 * it when the compositor's device is not NVK's (wsi_common_drm.c's
 * wsi_configure_prime_image, same_gpu false), with a smithay-style consumer
 * in another driver.
 *
 *   prime_present [spv] [iters] [xtest node]
 *
 * Producer (NVK): a 3840x2160 B8G8R8A8 image in device-local memory, tiled,
 * gets a pattern (a copy from a staging buffer stands in for rendering).
 * One submit then runs dmabuf_sync.spv on a scratch buffer (iters steps per
 * element, so the window below is long enough to look at) and blits the
 * image into a LINEAR buffer of host (non-device-local) memory exported as a
 * dma-buf, rows WSI_PRIME_LINEAR_STRIDE_ALIGN (256) bytes apart, as the
 * WSI's buffer blit does.  The submit signals a sync_fd semaphore whose
 * sync_file is imported into the dma-buf as a WRITER
 * (wsi_signal_dma_buf_from_semaphore).
 *
 * Consumer: polls the dma-buf for POLLIN before it reads, as smithay does
 * for a client buffer, then a second driver (dmabuf_xtest, i915's stand-in)
 * imports the pages by fd and checksums them.  PASS needs: the dma-buf not
 * readable while the job runs (NEG); readable after, with the Vulkan fence
 * then SUCCESS; the pattern at the linear offsets y * stride + x * 4 in the
 * dma-buf's own mmap; and xtest's checksum of the pinned pages equal to that
 * mmap's.  Blit-only submits then time the blit into the PRIME buffer and,
 * as controls, into device-local memory and as a plain buffer copy from
 * device-local memory into the PRIME buffer.
 * "prime_present: PASS" on success; exit 1 otherwise.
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
#include <sys/mman.h>
#include <vulkan/vulkan.h>

#define	W	3840u
#define	H	2160u
#define	STRIDE	((W * 4u + 255u) & ~255u)	/* WSI_PRIME_LINEAR_STRIDE_ALIGN */
#define	SCRATCH	(1u << 20)

#define	DMA_BUF_SYNC_WRITE		2u
#define	DMA_BUF_IOCTL_IMPORT_SYNC_FILE	0x40086203u
struct dmabuf_syncfile { uint32_t flags; int32_t fd; };

/* dmabuf_xtest's import (src/drm-port/dmabuf-xtest/dmabuf_xtest.c) */
#define	XTEST_IMPORT	(('x' << 8) | 1)
struct xtest_import {
	int32_t		xi_fd;
	int32_t		xi_err;
	uint64_t	xi_npages;
	uint64_t	xi_fnv;
};

#define	CHK(x) do { VkResult r_ = (x); if (r_ != VK_SUCCESS) { \
	fprintf(stderr, "prime_present: %s = %d\n", #x, r_); exit(1); } } while (0)

static int fails;
static VkDevice dev;
static VkPhysicalDevice pd;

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

static uint32_t
pattern(uint32_t x, uint32_t y)
{
	return ((x * 2654435761u) ^ (y * 40503u) ^ 0xff000000u);
}

static uint64_t
fnv64(const unsigned char *p, size_t n)
{
	uint64_t h = 0xcbf29ce484222325ULL;

	while (n-- > 0)
		h = (h ^ *p++) * 0x100000001b3ULL;
	return (h);
}

/* A memory type with all of want and none of deny, or exit. */
static uint32_t
memtype(uint32_t bits, VkMemoryPropertyFlags want, VkMemoryPropertyFlags deny)
{
	VkPhysicalDeviceMemoryProperties mp;

	vkGetPhysicalDeviceMemoryProperties(pd, &mp);
	for (uint32_t i = 0; i < mp.memoryTypeCount; i++) {
		VkMemoryPropertyFlags f = mp.memoryTypes[i].propertyFlags;

		if ((bits & (1u << i)) && (f & want) == want && (f & deny) == 0)
			return (i);
	}
	fprintf(stderr, "prime_present: no memory type 0x%x/!0x%x\n", want,
	    deny);
	exit(1);
}

static VkDeviceMemory
alloc(VkMemoryRequirements *mr, uint32_t mt, const void *pnext)
{
	VkMemoryAllocateInfo mai = { .sType =
	    VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .pNext = pnext,
	    .allocationSize = mr->size, .memoryTypeIndex = mt };
	VkDeviceMemory m;

	CHK(vkAllocateMemory(dev, &mai, NULL, &m));
	return (m);
}

static VkBuffer
mkbuf(VkDeviceSize sz, VkBufferUsageFlags use, const void *pnext,
    VkMemoryRequirements *mr)
{
	VkBufferCreateInfo bci = { .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
	    .pNext = pnext, .size = sz, .usage = use };
	VkBuffer b;

	CHK(vkCreateBuffer(dev, &bci, NULL, &b));
	vkGetBufferMemoryRequirements(dev, b, mr);
	return (b);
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
	if (fread(b, 1, *len, f) != *len)
		exit(1);
	fclose(f);
	return (b);
}

/* The pipeline that keeps the queue busy: dmabuf_sync.comp on buf. */
static VkPipeline
slow_pipe(const char *spv, VkBuffer buf, VkPipelineLayout *plp,
    VkDescriptorSet *dsp)
{
	VkDescriptorSetLayoutBinding bind = { .binding = 0,
	    .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
	    .descriptorCount = 1, .stageFlags = VK_SHADER_STAGE_COMPUTE_BIT };
	VkDescriptorSetLayoutCreateInfo dlci = { .sType =
	    VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
	    .bindingCount = 1, .pBindings = &bind };
	VkPushConstantRange pcr = { VK_SHADER_STAGE_COMPUTE_BIT, 0, 4 };
	VkDescriptorSetLayout dsl;
	VkDescriptorPoolSize ps = { VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1 };
	VkDescriptorPoolCreateInfo dpci = { .sType =
	    VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, .maxSets = 1,
	    .poolSizeCount = 1, .pPoolSizes = &ps };
	VkDescriptorPool dp;
	VkShaderModule sm;
	VkPipeline pipe;
	size_t len;
	uint32_t *code = readfile(spv, &len);

	CHK(vkCreateDescriptorSetLayout(dev, &dlci, NULL, &dsl));
	VkPipelineLayoutCreateInfo plci = { .sType =
	    VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO, .setLayoutCount = 1,
	    .pSetLayouts = &dsl, .pushConstantRangeCount = 1,
	    .pPushConstantRanges = &pcr };
	CHK(vkCreatePipelineLayout(dev, &plci, NULL, plp));
	VkShaderModuleCreateInfo smci = { .sType =
	    VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, .codeSize = len,
	    .pCode = code };
	CHK(vkCreateShaderModule(dev, &smci, NULL, &sm));
	VkComputePipelineCreateInfo cpci = { .sType =
	    VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO, .layout = *plp,
	    .stage = { .sType =
	    VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
	    .stage = VK_SHADER_STAGE_COMPUTE_BIT, .module = sm, .pName = "main" } };
	CHK(vkCreateComputePipelines(dev, VK_NULL_HANDLE, 1, &cpci, NULL, &pipe));
	CHK(vkCreateDescriptorPool(dev, &dpci, NULL, &dp));
	VkDescriptorSetAllocateInfo dsai = { .sType =
	    VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, .descriptorPool = dp,
	    .descriptorSetCount = 1, .pSetLayouts = &dsl };
	CHK(vkAllocateDescriptorSets(dev, &dsai, dsp));
	VkDescriptorBufferInfo dbi = { buf, 0, VK_WHOLE_SIZE };
	VkWriteDescriptorSet w = { .sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
	    .dstSet = *dsp, .descriptorCount = 1,
	    .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
	    .pBufferInfo = &dbi };
	vkUpdateDescriptorSets(dev, 1, &w, 0, NULL);
	return (pipe);
}

static void
barrier(VkCommandBuffer cb, VkImage img, VkImageLayout from, VkImageLayout to,
    VkPipelineStageFlags src, VkPipelineStageFlags dst)
{
	VkImageMemoryBarrier b = { .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
	    .srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT,
	    .dstAccessMask = VK_ACCESS_MEMORY_READ_BIT |
	    VK_ACCESS_MEMORY_WRITE_BIT, .oldLayout = from, .newLayout = to,
	    .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
	    .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, .image = img,
	    .subresourceRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 } };

	vkCmdPipelineBarrier(cb, src, dst, 0, 0, NULL, 0, NULL, 1, &b);
}

int
main(int argc, char **argv)
{
	const char *spv = argc > 1 ? argv[1] : "./dmabuf_sync.spv";
	uint32_t iters = argc > 2 ? (uint32_t)strtoul(argv[2], NULL, 0) : 500000;
	const char *xnode = argc > 3 ? argv[3] :
	    "/devices/pseudo/dmabuf_xtest@0:dmabuf_xtest";
	const char *dext[] = { VK_KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME,
	    VK_EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME,
	    VK_KHR_EXTERNAL_SEMAPHORE_FD_EXTENSION_NAME };
	VkApplicationInfo ai = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
	    .apiVersion = VK_API_VERSION_1_3 };
	VkInstanceCreateInfo ici = { .sType =
	    VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &ai };
	VkInstance inst;
	VkQueue q;
	VkPhysicalDeviceProperties pp;
	uint32_t n = 1, qf = 0, nq = 16, *sp, bad = 0;
	VkQueueFamilyProperties qfp[16];
	float prio = 1.0f;
	VkMemoryRequirements mr;
	int dfd, xfd, sfd = -1;
	char line[200];
	double t0;

	/* The device and the WSI's extensions. */
	CHK(vkCreateInstance(&ici, NULL, &inst));
	CHK(vkEnumeratePhysicalDevices(inst, &n, &pd));
	vkGetPhysicalDeviceProperties(pd, &pp);
	printf("device: %s; image %ux%u, linear stride %u, iters %u\n",
	    pp.deviceName, W, H, STRIDE, iters);
	vkGetPhysicalDeviceQueueFamilyProperties(pd, &nq, qfp);
	while (qf < nq && !(qfp[qf].queueFlags & VK_QUEUE_COMPUTE_BIT))
		qf++;
	VkDeviceQueueCreateInfo qci = { .sType =
	    VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueFamilyIndex = qf,
	    .queueCount = 1, .pQueuePriorities = &prio };
	VkDeviceCreateInfo dci = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
	    .queueCreateInfoCount = 1, .pQueueCreateInfos = &qci,
	    .enabledExtensionCount = 3, .ppEnabledExtensionNames = dext };
	CHK(vkCreateDevice(pd, &dci, NULL, &dev));
	vkGetDeviceQueue(dev, qf, 0, &q);
	PFN_vkGetMemoryFdKHR getmemfd = (PFN_vkGetMemoryFdKHR)
	    vkGetDeviceProcAddr(dev, "vkGetMemoryFdKHR");
	PFN_vkGetSemaphoreFdKHR getsemfd = (PFN_vkGetSemaphoreFdKHR)
	    vkGetDeviceProcAddr(dev, "vkGetSemaphoreFdKHR");

	/* The rendered image: optimal tiling, device-local. */
	VkImageCreateInfo imci = { .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
	    .imageType = VK_IMAGE_TYPE_2D, .format = VK_FORMAT_B8G8R8A8_UNORM,
	    .extent = { W, H, 1 }, .mipLevels = 1, .arrayLayers = 1,
	    .samples = VK_SAMPLE_COUNT_1_BIT, .tiling = VK_IMAGE_TILING_OPTIMAL,
	    .usage = VK_IMAGE_USAGE_TRANSFER_SRC_BIT |
	    VK_IMAGE_USAGE_TRANSFER_DST_BIT };
	VkImage img;
	CHK(vkCreateImage(dev, &imci, NULL, &img));
	vkGetImageMemoryRequirements(dev, img, &mr);
	VkDeviceMemory imem = alloc(&mr,
	    memtype(mr.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, 0),
	    NULL);
	CHK(vkBindImageMemory(dev, img, imem, 0));

	/* The staging pattern, the scratch buffer, and the PRIME buffer. */
	VkMemoryPropertyFlags hv = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
	    VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
	VkBuffer stg = mkbuf((VkDeviceSize)W * H * 4,
	    VK_BUFFER_USAGE_TRANSFER_SRC_BIT, NULL, &mr);
	VkDeviceMemory smem = alloc(&mr, memtype(mr.memoryTypeBits, hv, 0), NULL);
	CHK(vkBindBufferMemory(dev, stg, smem, 0));
	CHK(vkMapMemory(dev, smem, 0, VK_WHOLE_SIZE, 0, (void **)&sp));
	for (uint32_t y = 0; y < H; y++)
		for (uint32_t x = 0; x < W; x++)
			sp[y * W + x] = pattern(x, y);
	VkBuffer scr = mkbuf(SCRATCH * 4, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,
	    NULL, &mr);
	VkDeviceMemory cmem = alloc(&mr, memtype(mr.memoryTypeBits, 0, 0), NULL);
	CHK(vkBindBufferMemory(dev, scr, cmem, 0));
	VkExternalMemoryBufferCreateInfo xb = { .sType =
	    VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_BUFFER_CREATE_INFO,
	    .handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
	VkBuffer pbuf = mkbuf((VkDeviceSize)STRIDE * H,
	    VK_BUFFER_USAGE_TRANSFER_DST_BIT, &xb, &mr);
	VkExportMemoryAllocateInfo ex = { .sType =
	    VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO,
	    .handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
	VkMemoryDedicatedAllocateInfo ded = { .sType =
	    VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO, .buffer = pbuf };
	ex.pNext = &ded;
	VkDeviceMemory pmem = alloc(&mr, memtype(mr.memoryTypeBits, 0,
	    VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT), &ex);
	CHK(vkBindBufferMemory(dev, pbuf, pmem, 0));
	VkMemoryGetFdInfoKHR gi = { .sType =
	    VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR, .memory = pmem,
	    .handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
	CHK(getmemfd(dev, &gi, &dfd));
	off_t dsz = lseek(dfd, 0, SEEK_END);
	(void) snprintf(line, sizeof (line),
	    "PRIME buffer: host memory, exported, dma-buf size %lld >= %u",
	    (long long)dsz, STRIDE * H);
	expect(dsz >= (off_t)STRIDE * H, line);

	/* "Render": the pattern into the tiled image. */
	VkCommandPoolCreateInfo cpi = { .sType =
	    VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .queueFamilyIndex = qf };
	VkCommandPool cp;
	cpi.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
	CHK(vkCreateCommandPool(dev, &cpi, NULL, &cp));
	VkCommandBuffer cb[3];
	VkCommandBufferAllocateInfo cbai = { .sType =
	    VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = cp,
	    .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 3 };
	CHK(vkAllocateCommandBuffers(dev, &cbai, cb));
	VkCommandBufferBeginInfo bi = { .sType =
	    VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
	VkBufferImageCopy rgn = { .bufferRowLength = W,
	    .imageSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 },
	    .imageExtent = { W, H, 1 } };
	CHK(vkBeginCommandBuffer(cb[0], &bi));
	barrier(cb[0], img, VK_IMAGE_LAYOUT_UNDEFINED,
	    VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
	    VK_PIPELINE_STAGE_TRANSFER_BIT);
	vkCmdCopyBufferToImage(cb[0], stg, img,
	    VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &rgn);
	barrier(cb[0], img, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
	    VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, VK_PIPELINE_STAGE_TRANSFER_BIT,
	    VK_PIPELINE_STAGE_TRANSFER_BIT);
	CHK(vkEndCommandBuffer(cb[0]));
	VkSubmitInfo s0 = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
	    .commandBufferCount = 1, .pCommandBuffers = &cb[0] };
	CHK(vkQueueSubmit(q, 1, &s0, VK_NULL_HANDLE));
	CHK(vkQueueWaitIdle(q));

	/* The present submit: a slow job, then the WSI's buffer blit. */
	VkPipelineLayout pl;
	VkDescriptorSet ds;
	VkPipeline pipe = slow_pipe(spv, scr, &pl, &ds);
	VkBufferImageCopy blit = { .bufferRowLength = STRIDE / 4,
	    .imageSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 },
	    .imageExtent = { W, H, 1 } };
	VkMemoryBarrier mb = { .sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
	    .srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT,
	    .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT };
	CHK(vkBeginCommandBuffer(cb[1], &bi));
	vkCmdBindPipeline(cb[1], VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
	vkCmdBindDescriptorSets(cb[1], VK_PIPELINE_BIND_POINT_COMPUTE, pl, 0, 1,
	    &ds, 0, NULL);
	vkCmdPushConstants(cb[1], pl, VK_SHADER_STAGE_COMPUTE_BIT, 0, 4, &iters);
	vkCmdDispatch(cb[1], SCRATCH / 64, 1, 1);
	vkCmdPipelineBarrier(cb[1], VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
	    VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 1, &mb, 0, NULL, 0, NULL);
	vkCmdCopyImageToBuffer(cb[1], img, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
	    pbuf, 1, &blit);
	CHK(vkEndCommandBuffer(cb[1]));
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
	VkSubmitInfo s1 = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
	    .commandBufferCount = 1, .pCommandBuffers = &cb[1],
	    .signalSemaphoreCount = 1, .pSignalSemaphores = &sem };
	t0 = now_ms();
	CHK(vkQueueSubmit(q, 1, &s1, fence));

	/* wsi_signal_dma_buf_from_semaphore: the blit's fence into the dma-buf */
	VkSemaphoreGetFdInfoKHR sgi = { .sType =
	    VK_STRUCTURE_TYPE_SEMAPHORE_GET_FD_INFO_KHR, .semaphore = sem,
	    .handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT };
	CHK(getsemfd(dev, &sgi, &sfd));
	struct dmabuf_syncfile is = { .flags = DMA_BUF_SYNC_WRITE, .fd = sfd };
	expect(ioctl(dfd, (int)DMA_BUF_IOCTL_IMPORT_SYNC_FILE, &is) == 0,
	    "IMPORT_SYNC_FILE(WRITE) of the present semaphore into the dma-buf");
	(void) close(sfd);

	/* The consumer: poll before reading, as smithay. */
	struct pollfd pf = { .fd = dfd, .events = POLLIN };
	int early = poll(&pf, 1, 0);
	VkResult st = vkGetFenceStatus(dev, fence);
	if (st != VK_NOT_READY) {
		printf("FAIL the job finished before the check: raise iters\n");
		return (1);
	}
	expect(early == 0, "NEG consumer: dma-buf not readable while the job runs");
	int r = poll(&pf, 1, 30000);
	double t = now_ms() - t0;
	st = vkGetFenceStatus(dev, fence);
	(void) snprintf(line, sizeof (line),
	    "consumer: poll(POLLIN) -> %d (0x%x) at %.1f ms, Vulkan fence then %s",
	    r, pf.revents, t, st == VK_SUCCESS ? "SUCCESS" : "NOT_READY");
	expect(r == 1 && (pf.revents & POLLIN) && st == VK_SUCCESS, line);

	/* What scanout would read: linear rows STRIDE apart. */
	unsigned char *m = mmap(NULL, (size_t)dsz, PROT_READ, MAP_SHARED, dfd, 0);
	expect(m != MAP_FAILED, "mmap of the dma-buf");
	if (m == MAP_FAILED)
		return (1);
	for (uint32_t y = 0; y < H; y += 7)
		for (uint32_t x = 0; x < W; x += 13)
			if (((uint32_t *)(m + (size_t)y * STRIDE))[x] !=
			    pattern(x, y))
				bad++;
	(void) snprintf(line, sizeof (line),
	    "the dma-buf holds the image LINEAR, stride %u (%u mismatches)",
	    STRIDE, bad);
	expect(bad == 0 && ((uint32_t *)(m + (size_t)(H - 1) * STRIDE))[W - 1] ==
	    pattern(W - 1, H - 1), line);

	/* The importer in another driver: the same bytes, by its own pages. */
	struct xtest_import xi = { .xi_fd = dfd };
	if ((xfd = open(xnode, O_RDWR)) < 0) {
		perror(xnode);
		return (1);
	}
	uint64_t want = fnv64(m, (size_t)dsz);
	int xr = ioctl(xfd, XTEST_IMPORT, &xi);
	(void) snprintf(line, sizeof (line),
	    "xtest import: rc %d err %d, %llu pages, FNV %016llx = mmap's %016llx",
	    xr, xi.xi_err, (unsigned long long)xi.xi_npages,
	    (unsigned long long)xi.xi_fnv, (unsigned long long)want);
	expect(xr == 0 && xi.xi_err == 0 &&
	    xi.xi_npages * 4096 == (uint64_t)dsz && xi.xi_fnv == want, line);

	/* The blit's own cost per 4K frame (GPU), with nothing before it. */
	CHK(vkBeginCommandBuffer(cb[2], &bi));
	vkCmdCopyImageToBuffer(cb[2], img, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
	    pbuf, 1, &blit);
	CHK(vkEndCommandBuffer(cb[2]));
	VkSubmitInfo s2 = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
	    .commandBufferCount = 1, .pCommandBuffers = &cb[2] };
	for (int i = 0; i < 5; i++) {
		CHK(vkResetFences(dev, 1, &fence));
		t0 = now_ms();
		CHK(vkQueueSubmit(q, 1, &s2, fence));
		CHK(vkWaitForFences(dev, 1, &fence, VK_TRUE, 10000000000ull));
		printf("blit %d: %.3f ms submit-to-signal (%u MB)\n", i,
		    now_ms() - t0, STRIDE * H >> 20);
	}

	/* The control: the same blit into device-local (VRAM) memory. */
	VkBuffer vbuf = mkbuf((VkDeviceSize)STRIDE * H,
	    VK_BUFFER_USAGE_TRANSFER_DST_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
	    NULL, &mr);
	VkDeviceMemory vmem = alloc(&mr, memtype(mr.memoryTypeBits,
	    VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, 0), NULL);
	CHK(vkBindBufferMemory(dev, vbuf, vmem, 0));
	CHK(vkResetCommandBuffer(cb[2], 0));
	CHK(vkBeginCommandBuffer(cb[2], &bi));
	vkCmdCopyImageToBuffer(cb[2], img, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
	    vbuf, 1, &blit);
	CHK(vkEndCommandBuffer(cb[2]));
	for (int i = 0; i < 5; i++) {
		CHK(vkResetFences(dev, 1, &fence));
		t0 = now_ms();
		CHK(vkQueueSubmit(q, 1, &s2, fence));
		CHK(vkWaitForFences(dev, 1, &fence, VK_TRUE, 10000000000ull));
		printf("control blit %d into VRAM: %.3f ms submit-to-signal\n", i,
		    now_ms() - t0);
	}

	/* The second control: a plain buffer copy, VRAM to the PRIME buffer. */
	VkBufferCopy bc = { 0, 0, (VkDeviceSize)STRIDE * H };
	CHK(vkResetCommandBuffer(cb[2], 0));
	CHK(vkBeginCommandBuffer(cb[2], &bi));
	vkCmdCopyBuffer(cb[2], vbuf, pbuf, 1, &bc);
	CHK(vkEndCommandBuffer(cb[2]));
	for (int i = 0; i < 5; i++) {
		CHK(vkResetFences(dev, 1, &fence));
		t0 = now_ms();
		CHK(vkQueueSubmit(q, 1, &s2, fence));
		CHK(vkWaitForFences(dev, 1, &fence, VK_TRUE, 10000000000ull));
		printf("control buffer copy %d VRAM -> PRIME buffer: %.3f ms\n", i,
		    now_ms() - t0);
	}

	(void) munmap(m, (size_t)dsz);
	(void) close(xfd);
	(void) close(dfd);
	CHK(vkDeviceWaitIdle(dev));
	vkDestroyDevice(dev, NULL);
	vkDestroyInstance(inst, NULL);
	printf("prime_present: %s (%d failed)\n", fails ? "FAIL" : "PASS", fails);
	return (fails ? 1 : 0);
}
