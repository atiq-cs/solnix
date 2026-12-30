/* SPDX-License-Identifier: MIT */
/*
 * vkadd.c -- a headless Vulkan compute vector add, the N3 rendering proof.
 *
 *   vkadd [spv]     (default ./vkadd.spv)
 *
 * Picks the first physical device, prints its name and driver, makes one
 * compute pipeline from vkadd.spv (c[i] = a[i] + b[i] over N uints), runs
 * it once on host-visible buffers and checks every element.  Waits on a
 * fence and on a timeline semaphore the submit signals, so both sync paths
 * the driver offers are exercised.  "vkadd: PASS" on success; exit 1
 * otherwise.  Links libvulkan (the loader) only.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

#define	N	(1u << 20)

#define	CHK(x) do { VkResult r_ = (x); if (r_ != VK_SUCCESS) { \
	fprintf(stderr, "vkadd: %s = %d\n", #x, r_); exit(1); } } while (0)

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

/* A host-visible, host-coherent memory type for bits, or exit. */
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
	fprintf(stderr, "vkadd: no host-visible memory type\n");
	exit(1);
}

int
main(int argc, char **argv)
{
	const char *spv = argc > 1 ? argv[1] : "./vkadd.spv";
	VkApplicationInfo ai = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
	    .apiVersion = VK_API_VERSION_1_3 };
	VkInstanceCreateInfo ici = { .sType =
	    VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &ai };
	VkInstance inst;
	VkPhysicalDevice pd;
	uint32_t n = 1, qf = 0, nq = 0;
	VkPhysicalDeviceDriverProperties drv = { .sType =
	    VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES };
	VkPhysicalDeviceProperties2 p2 = { .sType =
	    VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &drv };
	VkQueueFamilyProperties qfp[16];
	float prio = 1.0f;
	VkPhysicalDeviceVulkan12Features f12 = { .sType =
	    VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
	    .timelineSemaphore = VK_TRUE };
	VkDevice dev;
	VkQueue q;
	VkBuffer buf[3];
	VkDeviceMemory mem[3];
	uint32_t *ptr[3];
	VkDescriptorSetLayoutBinding bind[3];
	VkDescriptorSetLayout dsl;
	VkPipelineLayout pl;
	VkShaderModule sm;
	VkPipeline pipe;
	VkDescriptorPool dp;
	VkDescriptorSet ds;
	VkCommandPool cp;
	VkCommandBuffer cb;
	VkFence fence;
	VkSemaphore tl;
	size_t len;
	uint32_t *code, bad = 0;
	uint64_t one = 1, got = 0;

	CHK(vkCreateInstance(&ici, NULL, &inst));
	CHK(vkEnumeratePhysicalDevices(inst, &n, &pd));
	vkGetPhysicalDeviceProperties2(pd, &p2);
	printf("device: %s\ndriver: %s (%s)\n", p2.properties.deviceName,
	    drv.driverName, drv.driverInfo);

	/* A queue family with compute. */
	nq = 16;
	vkGetPhysicalDeviceQueueFamilyProperties(pd, &nq, qfp);
	for (qf = 0; qf < nq; qf++)
		if (qfp[qf].queueFlags & VK_QUEUE_COMPUTE_BIT)
			break;
	VkDeviceQueueCreateInfo qci = { .sType =
	    VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueFamilyIndex = qf,
	    .queueCount = 1, .pQueuePriorities = &prio };
	VkDeviceCreateInfo dci = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
	    .pNext = &f12, .queueCreateInfoCount = 1, .pQueueCreateInfos = &qci };
	CHK(vkCreateDevice(pd, &dci, NULL, &dev));
	vkGetDeviceQueue(dev, qf, 0, &q);

	/* a, b, c: host-visible storage buffers. */
	for (int i = 0; i < 3; i++) {
		VkBufferCreateInfo bci = { .sType =
		    VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = N * 4,
		    .usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT };
		VkMemoryRequirements mr;

		CHK(vkCreateBuffer(dev, &bci, NULL, &buf[i]));
		vkGetBufferMemoryRequirements(dev, buf[i], &mr);
		VkMemoryAllocateInfo mai = { .sType =
		    VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
		    .allocationSize = mr.size,
		    .memoryTypeIndex = memtype(pd, mr.memoryTypeBits) };
		CHK(vkAllocateMemory(dev, &mai, NULL, &mem[i]));
		CHK(vkBindBufferMemory(dev, buf[i], mem[i], 0));
		CHK(vkMapMemory(dev, mem[i], 0, N * 4, 0, (void **)&ptr[i]));
		bind[i] = (VkDescriptorSetLayoutBinding){ .binding = (uint32_t)i,
		    .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
		    .descriptorCount = 1,
		    .stageFlags = VK_SHADER_STAGE_COMPUTE_BIT };
	}
	for (uint32_t i = 0; i < N; i++) {
		ptr[0][i] = i;
		ptr[1][i] = 3 * i + 7;
		ptr[2][i] = 0xdeadbeef;
	}

	/* The pipeline. */
	VkDescriptorSetLayoutCreateInfo dlci = { .sType =
	    VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
	    .bindingCount = 3, .pBindings = bind };
	CHK(vkCreateDescriptorSetLayout(dev, &dlci, NULL, &dsl));
	VkPipelineLayoutCreateInfo plci = { .sType =
	    VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO, .setLayoutCount = 1,
	    .pSetLayouts = &dsl };
	CHK(vkCreatePipelineLayout(dev, &plci, NULL, &pl));
	code = readfile(spv, &len);
	VkShaderModuleCreateInfo smci = { .sType =
	    VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, .codeSize = len,
	    .pCode = code };
	CHK(vkCreateShaderModule(dev, &smci, NULL, &sm));
	VkComputePipelineCreateInfo cpci = { .sType =
	    VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,
	    .stage = { .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
	    .stage = VK_SHADER_STAGE_COMPUTE_BIT, .module = sm, .pName = "main" },
	    .layout = pl };
	CHK(vkCreateComputePipelines(dev, VK_NULL_HANDLE, 1, &cpci, NULL, &pipe));

	/* The descriptors. */
	VkDescriptorPoolSize ps = { VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 3 };
	VkDescriptorPoolCreateInfo dpci = { .sType =
	    VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, .maxSets = 1,
	    .poolSizeCount = 1, .pPoolSizes = &ps };
	CHK(vkCreateDescriptorPool(dev, &dpci, NULL, &dp));
	VkDescriptorSetAllocateInfo dsai = { .sType =
	    VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, .descriptorPool = dp,
	    .descriptorSetCount = 1, .pSetLayouts = &dsl };
	CHK(vkAllocateDescriptorSets(dev, &dsai, &ds));
	VkDescriptorBufferInfo dbi[3];
	VkWriteDescriptorSet w[3];
	for (int i = 0; i < 3; i++) {
		dbi[i] = (VkDescriptorBufferInfo){ buf[i], 0, VK_WHOLE_SIZE };
		w[i] = (VkWriteDescriptorSet){ .sType =
		    VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = ds,
		    .dstBinding = (uint32_t)i, .descriptorCount = 1,
		    .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
		    .pBufferInfo = &dbi[i] };
	}
	vkUpdateDescriptorSets(dev, 3, w, 0, NULL);

	/* Record, submit with a fence and a timeline signal, wait on both. */
	VkCommandPoolCreateInfo cpi = { .sType =
	    VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .queueFamilyIndex = qf };
	CHK(vkCreateCommandPool(dev, &cpi, NULL, &cp));
	VkCommandBufferAllocateInfo cbai = { .sType =
	    VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = cp,
	    .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 1 };
	CHK(vkAllocateCommandBuffers(dev, &cbai, &cb));
	VkCommandBufferBeginInfo bi = { .sType =
	    VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
	CHK(vkBeginCommandBuffer(cb, &bi));
	vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
	vkCmdBindDescriptorSets(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pl, 0, 1,
	    &ds, 0, NULL);
	vkCmdDispatch(cb, N / 64, 1, 1);
	CHK(vkEndCommandBuffer(cb));
	VkFenceCreateInfo fci = { .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
	CHK(vkCreateFence(dev, &fci, NULL, &fence));
	VkSemaphoreTypeCreateInfo stci = { .sType =
	    VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO,
	    .semaphoreType = VK_SEMAPHORE_TYPE_TIMELINE };
	VkSemaphoreCreateInfo sci = { .sType =
	    VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, .pNext = &stci };
	CHK(vkCreateSemaphore(dev, &sci, NULL, &tl));
	VkTimelineSemaphoreSubmitInfo tsi = { .sType =
	    VK_STRUCTURE_TYPE_TIMELINE_SEMAPHORE_SUBMIT_INFO,
	    .signalSemaphoreValueCount = 1, .pSignalSemaphoreValues = &one };
	VkSubmitInfo si = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .pNext = &tsi,
	    .commandBufferCount = 1, .pCommandBuffers = &cb,
	    .signalSemaphoreCount = 1, .pSignalSemaphores = &tl };
	CHK(vkQueueSubmit(q, 1, &si, fence));
	CHK(vkWaitForFences(dev, 1, &fence, VK_TRUE, 10000000000ull));
	VkSemaphoreWaitInfo swi = { .sType = VK_STRUCTURE_TYPE_SEMAPHORE_WAIT_INFO,
	    .semaphoreCount = 1, .pSemaphores = &tl, .pValues = &one };
	CHK(vkWaitSemaphores(dev, &swi, 10000000000ull));
	CHK(vkGetSemaphoreCounterValue(dev, tl, &got));
	printf("fence signalled, timeline value %llu\n", (unsigned long long)got);

	for (uint32_t i = 0; i < N; i++)
		bad += ptr[2][i] != ptr[0][i] + ptr[1][i];
	printf("checked %u elements, %u wrong\n", N, bad);

	vkDeviceWaitIdle(dev);
	vkDestroySemaphore(dev, tl, NULL);
	vkDestroyFence(dev, fence, NULL);
	vkDestroyCommandPool(dev, cp, NULL);
	vkDestroyDescriptorPool(dev, dp, NULL);
	vkDestroyPipeline(dev, pipe, NULL);
	vkDestroyShaderModule(dev, sm, NULL);
	vkDestroyPipelineLayout(dev, pl, NULL);
	vkDestroyDescriptorSetLayout(dev, dsl, NULL);
	for (int i = 0; i < 3; i++) {
		vkUnmapMemory(dev, mem[i]);
		vkDestroyBuffer(dev, buf[i], NULL);
		vkFreeMemory(dev, mem[i], NULL);
	}
	vkDestroyDevice(dev, NULL);
	vkDestroyInstance(inst, NULL);
	printf("vkadd: %s\n", bad == 0 && got >= 1 ? "PASS" : "FAIL");
	return (bad == 0 && got >= 1 ? 0 : 1);
}
