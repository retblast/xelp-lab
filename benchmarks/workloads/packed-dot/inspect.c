#define _POSIX_C_SOURCE 200809L

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <vulkan/vulkan.h>

static void check(VkResult result, const char *call)
{
	if (result != VK_SUCCESS) {
		fprintf(stderr, "%s failed (%d)\n", call, result);
		exit(EXIT_FAILURE);
	}
}

#define CHECK(call) check((call), #call)

static void *allocate(size_t count, size_t size)
{
	void *data = calloc(count, size);
	if (!data || !count) {
		fprintf(stderr, "Allocation or enumeration returned no data\n");
		exit(EXIT_FAILURE);
	}
	return data;
}

static void *read_binary(const char *path, size_t *size)
{
	FILE *file = fopen(path, "rb");
	if (!file || fseek(file, 0, SEEK_END)) {
		perror(path);
		exit(EXIT_FAILURE);
	}
	long bytes = ftell(file);
	if (bytes <= 0 || fseek(file, 0, SEEK_SET)) {
		fprintf(stderr, "Invalid file size for %s\n", path);
		exit(EXIT_FAILURE);
	}
	*size = (size_t)bytes;
	void *data = allocate(*size, 1);
	if (fread(data, 1, *size, file) != *size || fclose(file)) {
		fprintf(stderr, "Cannot read %s\n", path);
		exit(EXIT_FAILURE);
	}
	return data;
}

static void dump_pipeline(VkDevice device, VkPipeline pipeline)
{
	PFN_vkGetPipelineExecutableInternalRepresentationsKHR get_ir =
		(PFN_vkGetPipelineExecutableInternalRepresentationsKHR)
		vkGetDeviceProcAddr(device, "vkGetPipelineExecutableInternalRepresentationsKHR");
	PFN_vkGetPipelineExecutablePropertiesKHR get_executables =
		(PFN_vkGetPipelineExecutablePropertiesKHR)
		vkGetDeviceProcAddr(device, "vkGetPipelineExecutablePropertiesKHR");
	if (!get_ir || !get_executables) {
		fprintf(stderr, "Pipeline executable commands unavailable\n");
		exit(EXIT_FAILURE);
	}
	VkPipelineInfoKHR info = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_INFO_KHR,
		.pipeline = pipeline,
	};
	uint32_t count = 0;
	CHECK(get_executables(device, &info, &count, NULL));
	for (uint32_t index = 0; index < count; index++) {
		VkPipelineExecutableInfoKHR executable = {
			.sType = VK_STRUCTURE_TYPE_PIPELINE_EXECUTABLE_INFO_KHR,
			.pipeline = pipeline,
			.executableIndex = index,
		};
		uint32_t ir_count = 0;
		CHECK(get_ir(device, &executable, &ir_count, NULL));
		if (!ir_count)
			continue;
		VkPipelineExecutableInternalRepresentationKHR *reps =
			allocate(ir_count, sizeof(*reps));
		for (uint32_t i = 0; i < ir_count; i++)
			reps[i].sType = VK_STRUCTURE_TYPE_PIPELINE_EXECUTABLE_INTERNAL_REPRESENTATION_KHR;
		CHECK(get_ir(device, &executable, &ir_count, reps));
		for (uint32_t i = 0; i < ir_count; i++)
			reps[i].pData = allocate(reps[i].dataSize + 1, 1);
		CHECK(get_ir(device, &executable, &ir_count, reps));
		for (uint32_t i = 0; i < ir_count; i++) {
			printf("\n=== Executable %u: %s ===\n", index, reps[i].name);
			if (reps[i].isText)
				fputs(reps[i].pData, stdout);
			free(reps[i].pData);
		}
		free(reps);
	}
}

static void execute_cases(VkPhysicalDevice physical, VkDevice device, uint32_t family,
			  VkDescriptorSetLayout set_layout, VkPipelineLayout layout,
			  VkPipeline pipeline, const char *mode, uint32_t timestamp_bits,
			  float timestamp_period, uint32_t signed_offset)
{
	/* Each row contains two packed operands, accumulator, and six results. */
	static const uint32_t cases[][9] = {
		{0, 0, 0}, {0x01020304, 0x05060708, 23},
		{0x80808080, 0x80808080, INT32_MAX},
		{0x80808080, 0xffffffff, (uint32_t)INT32_MIN},
		{0x80808080, 0x7f7f7f7f, (uint32_t)INT32_MIN},
		{0xffffffff, 0xffffffff, UINT32_MAX},
		{0x7f7f7f7f, 0xfffe8180, INT32_MAX},
		{0x017f80ff, 0xf8027f80, 42},
		/* The lanes sum to zero, but a partial sum passes a signed limit in one lane order. */
		{0x81817f7f, 0x7f7f7f7f, INT32_MAX},
		{0x7f7f8181, 0x7f7f7f7f, INT32_MAX},
		{0x81817f7f, 0x7f7f7f7f, (uint32_t)INT32_MIN},
		{0x7f7f8181, 0x7f7f7f7f, (uint32_t)INT32_MIN},
		/* The sums land one past INT32_MAX, INT32_MIN and UINT32_MAX in turn. */
		{1, 1, INT32_MAX}, {0xff, 1, (uint32_t)INT32_MIN}, {1, 1, UINT32_MAX},
		/* A zero dot leaves a nonzero accumulator unchanged. */
		{0, 0xffffffff, 42},
	};
	const uint32_t case_count = sizeof(cases) / sizeof(cases[0]);
	const int timed = strcmp(mode, "--execute") != 0;
	const int control = !strcmp(mode, "--control");
	const uint32_t row_count = timed ? 32768 : case_count;
	/* Timed rows derive from the first eight cases only, so their input matches earlier runs. */
	const uint32_t seed_count = timed ? 8 : case_count;
	const uint32_t group_size = timed ? 32 : 1;
	uint32_t (*rows)[9] = allocate(row_count, sizeof(*rows));
	const size_t bytes = row_count * sizeof(*rows);
	for (uint32_t row = 0; row < row_count; row++) {
		memcpy(rows[row], cases[row % seed_count], sizeof(*rows));
		if (row >= seed_count) {
			rows[row][0] ^= row * UINT32_C(2654435761);
			rows[row][1] ^= row * UINT32_C(2246822519);
		}
	}

	VkBufferCreateInfo buffer_info = {
		.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
		.size = bytes,
		.usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,
	};
	VkBuffer buffer;
	CHECK(vkCreateBuffer(device, &buffer_info, NULL, &buffer));
	VkMemoryRequirements requirements;
	vkGetBufferMemoryRequirements(device, buffer, &requirements);
	VkPhysicalDeviceMemoryProperties memory_properties;
	vkGetPhysicalDeviceMemoryProperties(physical, &memory_properties);
	const VkMemoryPropertyFlags required =
		VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
	uint32_t type = 0;
	while (type < memory_properties.memoryTypeCount &&
	       (!(requirements.memoryTypeBits & (1u << type)) ||
		(memory_properties.memoryTypes[type].propertyFlags & required) != required))
		type++;
	if (type == memory_properties.memoryTypeCount) {
		fprintf(stderr, "No coherent host-visible buffer memory\n");
		exit(EXIT_FAILURE);
	}
	VkMemoryAllocateInfo allocation = {
		.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
		.allocationSize = requirements.size,
		.memoryTypeIndex = type,
	};
	VkDeviceMemory memory;
	CHECK(vkAllocateMemory(device, &allocation, NULL, &memory));
	CHECK(vkBindBufferMemory(device, buffer, memory, 0));
	void *mapped;
	CHECK(vkMapMemory(device, memory, 0, bytes, 0, &mapped));
	for (uint32_t row = 0; row < row_count; row++)
		for (uint32_t col = 3; col < 9; col++)
			rows[row][col] = 0xdeadbeef;
	memcpy(mapped, rows, bytes);

	VkDescriptorPoolSize pool_size = { VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1 };
	VkDescriptorPoolCreateInfo pool_info = {
		.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
		.maxSets = 1, .poolSizeCount = 1, .pPoolSizes = &pool_size,
	};
	VkDescriptorPool pool;
	CHECK(vkCreateDescriptorPool(device, &pool_info, NULL, &pool));
	VkDescriptorSetAllocateInfo set_info = {
		.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
		.descriptorPool = pool, .descriptorSetCount = 1, .pSetLayouts = &set_layout,
	};
	VkDescriptorSet set;
	CHECK(vkAllocateDescriptorSets(device, &set_info, &set));
	VkDescriptorBufferInfo descriptor = { .buffer = buffer, .range = bytes };
	VkWriteDescriptorSet write = {
		.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
		.dstSet = set, .descriptorCount = 1,
		.descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .pBufferInfo = &descriptor,
	};
	vkUpdateDescriptorSets(device, 1, &write, 0, NULL);

	VkCommandPoolCreateInfo command_pool_info = {
		.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .queueFamilyIndex = family,
	};
	VkCommandPool command_pool;
	CHECK(vkCreateCommandPool(device, &command_pool_info, NULL, &command_pool));
	VkCommandBufferAllocateInfo command_info = {
		.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
		.commandPool = command_pool, .commandBufferCount = 1,
	};
	VkCommandBuffer command;
	CHECK(vkAllocateCommandBuffers(device, &command_info, &command));
	VkQueryPool timestamps = VK_NULL_HANDLE;
	if (timed) {
		VkQueryPoolCreateInfo query_info = {
			.sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
			.queryType = VK_QUERY_TYPE_TIMESTAMP,
			.queryCount = 2,
		};
		CHECK(vkCreateQueryPool(device, &query_info, NULL, &timestamps));
	}
	VkCommandBufferBeginInfo begin = {
		.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
		.flags = timed ? 0 : VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
	};
	CHECK(vkBeginCommandBuffer(command, &begin));
	vkCmdBindPipeline(command, VK_PIPELINE_BIND_POINT_COMPUTE, pipeline);
	vkCmdBindDescriptorSets(command, VK_PIPELINE_BIND_POINT_COMPUTE, layout, 0, 1, &set, 0, NULL);
	if (timed) {
		vkCmdResetQueryPool(command, timestamps, 0, 2);
		vkCmdWriteTimestamp(command, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, timestamps, 0);
	}
	vkCmdDispatch(command, row_count / group_size, 1, 1);
	if (timed)
		vkCmdWriteTimestamp(command, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, timestamps, 1);
	VkMemoryBarrier barrier = {
		.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
		.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT,
		.dstAccessMask = VK_ACCESS_HOST_READ_BIT,
	};
	vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
			     VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &barrier, 0, NULL, 0, NULL);
	CHECK(vkEndCommandBuffer(command));

	VkQueue queue;
	vkGetDeviceQueue(device, family, 0, &queue);
	VkFenceCreateInfo fence_info = { .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
	VkFence fence;
	CHECK(vkCreateFence(device, &fence_info, NULL, &fence));
	VkSubmitInfo submit = {
		.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
		.commandBufferCount = 1, .pCommandBuffers = &command,
	};
	CHECK(vkQueueSubmit(queue, 1, &submit, fence));
	CHECK(vkWaitForFences(device, 1, &fence, VK_TRUE, UINT64_C(2000000000)));
	uint64_t ticks[2] = {0};
	if (timed) {
		CHECK(vkResetFences(device, 1, &fence));
		/* Clear the warm-up result so a missing second store fails validation. */
		memcpy(mapped, rows, bytes);
		CHECK(vkQueueSubmit(queue, 1, &submit, fence));
		CHECK(vkWaitForFences(device, 1, &fence, VK_TRUE, UINT64_C(2000000000)));
		CHECK(vkGetQueryPoolResults(device, timestamps, 0, 2, sizeof(ticks), ticks,
					   sizeof(ticks[0]), VK_QUERY_RESULT_64_BIT));
		vkDestroyQueryPool(device, timestamps, NULL);
	}

	const uint32_t (*results)[9] = mapped;
	unsigned failures = 0;
	for (uint32_t row = 0; row < row_count; row++) {
		if (timed) {
			uint32_t value = rows[row][0];
			uint32_t other = rows[row][1];
			for (unsigned iteration = 0; iteration < 64; iteration++) {
				if (control) {
					value += other;
					continue;
				}
				int32_t sum = 0;
				for (unsigned shift = 0; shift < 32; shift += 8) {
					int32_t a = (value >> shift) & 255u;
					int32_t b = (other >> shift) & 255u;
					sum += (a >= 128 ? a - 256 : a) * (b >= 128 ? b - 256 : b);
				}
				value += (uint32_t)sum;
			}
			if (value != results[row][3]) {
				if (failures == 0)
					fprintf(stderr, "Row %u: got %08x expected %08x\n",
						row, results[row][3], value);
				failures++;
			}
			continue;
		}
		int64_t dot[3] = {0};
		for (unsigned shift = 0; shift < 32; shift += 8) {
			int64_t a = (rows[row][0] >> shift) & 255u;
			int64_t b = (rows[row][1] >> shift) & 255u;
			int64_t signed_a = a >= 128 ? a - 256 : a;
			int64_t signed_b = b >= 128 ? b - 256 : b;
			dot[0] += signed_a * signed_b;
			dot[1] += a * b;
			dot[2] += signed_a * b;
		}
		for (unsigned op = 0; op < 3; op++) {
			int64_t acc = rows[row][2];
			if (op != 1 && acc > INT32_MAX)
				acc -= INT64_C(4294967296);
			int64_t saturated = dot[op] + acc;
			int64_t min = op == 1 ? 0 : INT32_MIN;
			int64_t max = op == 1 ? UINT32_MAX : INT32_MAX;
			if (saturated < min)
				saturated = min;
			if (saturated > max)
				saturated = max;
			uint32_t expected[] = { (uint32_t)dot[op], (uint32_t)saturated };
			if (op == 0)
				expected[0] += signed_offset;
			for (unsigned sat = 0; sat < 2; sat++) {
				uint32_t actual = results[row][3 + op + 3 * sat];
				if (actual != expected[sat]) {
					fprintf(stderr, "Row %u op %u saturating %u: got %08x expected %08x\n",
						row, op, sat, actual, expected[sat]);
					failures++;
				}
			}
		}
	}
	vkDestroyFence(device, fence, NULL);
	vkDestroyCommandPool(device, command_pool, NULL);
	vkDestroyDescriptorPool(device, pool, NULL);
	vkUnmapMemory(device, memory);
	vkDestroyBuffer(device, buffer, NULL);
	vkFreeMemory(device, memory, NULL);
	free(rows);
	if (failures)
		exit(EXIT_FAILURE);
	if (timed) {
		uint64_t mask = UINT64_MAX >> (64 - timestamp_bits);
		uint64_t elapsed = (ticks[1] - ticks[0]) & mask;
		if (!elapsed) {
			fprintf(stderr, "GPU timestamps have no elapsed ticks\n");
			exit(EXIT_FAILURE);
		}
		printf("sample,%s,%u,%u,64,%u,%.9g,%.0f\n", mode + 2, row_count, group_size,
		       timestamp_bits, timestamp_period, elapsed * (double)timestamp_period);
	} else {
		printf("PASS: %u packed dot results match the CPU reference\n", row_count * 6);
	}
}

static uint64_t monotonic_ns(void)
{
	struct timespec now;
	if (clock_gettime(CLOCK_MONOTONIC, &now)) {
		perror("clock_gettime");
		exit(EXIT_FAILURE);
	}
	return (uint64_t)now.tv_sec * UINT64_C(1000000000) + (uint64_t)now.tv_nsec;
}

static void benchmark_cache(VkPhysicalDevice physical, VkDevice device, uint32_t family,
			    VkDescriptorSetLayout set, VkComputePipelineCreateInfo pipeline_info,
			    const char *cache_path, int reuse, int reverse)
{
	unsigned pipeline_count = 48;
	const char *count_text = getenv("XELP_PIPELINE_COUNT");
	if (count_text) {
		char *end;
		unsigned long count = strtoul(count_text, &end, 10);
		/* strtoul also skips leading space and takes a sign, so the text must start with a digit. */
		if (count_text[0] < '0' || count_text[0] > '9' || *end || count < 2 || count > 2048) {
			fprintf(stderr, "XELP_PIPELINE_COUNT must be a decimal number in 2..2048\n");
			exit(EXIT_FAILURE);
		}
		pipeline_count = (unsigned)count;
	}
	size_t initial_size = 0;
	void *initial_data = reuse ? read_binary(cache_path, &initial_size) : NULL;
	VkPipelineCacheCreateInfo cache_info = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO,
		.initialDataSize = initial_size,
		.pInitialData = initial_data,
	};
	VkPipelineCache cache;
	CHECK(vkCreatePipelineCache(device, &cache_info, NULL, &cache));
	free(initial_data);

	VkSpecializationMapEntry entry = { .constantID = 0, .size = sizeof(uint32_t) };
	uint32_t offset = 0;
	VkSpecializationInfo specialization = {
		.mapEntryCount = 1, .pMapEntries = &entry,
		.dataSize = sizeof(offset), .pData = &offset,
	};
	VkPipelineCreationFeedback feedback;
	VkPipelineCreationFeedbackCreateInfo feedback_info = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_CREATION_FEEDBACK_CREATE_INFO,
		.pPipelineCreationFeedback = &feedback,
	};
	pipeline_info.pNext = &feedback_info;
	pipeline_info.stage.pSpecializationInfo = &specialization;
	VkPipeline pipelines[pipeline_count];
	VkPipelineCreationFeedback feedback_by_pipeline[pipeline_count];
	uint64_t elapsed_ns[pipeline_count];
	const int trace = getenv("XELP_CACHE_TRACE") != NULL;
	if (trace)
		fprintf(stderr, "BEGIN batch\n");

	for (uint32_t index = 0; index < pipeline_count; index++) {
		offset = reverse ? pipeline_count - 1 - index : index;
		feedback = (VkPipelineCreationFeedback){0};
		uint64_t start = monotonic_ns();
		VkResult result = vkCreateComputePipelines(device, cache, 1, &pipeline_info, NULL,
							 &pipelines[index]);
		elapsed_ns[index] = monotonic_ns() - start;
		CHECK(result);
		feedback_by_pipeline[index] = feedback;
	}
	if (trace)
		fprintf(stderr, "END batch\n");

	for (uint32_t index = 0; index < pipeline_count; index++) {
		feedback = feedback_by_pipeline[index];
		int valid = !!(feedback.flags & VK_PIPELINE_CREATION_FEEDBACK_VALID_BIT);
		int hit = valid && !!(feedback.flags & VK_PIPELINE_CREATION_FEEDBACK_APPLICATION_PIPELINE_CACHE_HIT_BIT);
		printf("pipeline,%u,%llu,%d,%d\n", reverse ? pipeline_count - 1 - index : index,
		       (unsigned long long)elapsed_ns[index], valid, hit);
	}

	/* These dispatches do not contribute to pipeline creation timings. */
	const uint32_t check_step = getenv("XELP_CACHE_VALIDATE_ALL") ? 1 : pipeline_count - 1;
	for (uint32_t index = 0; index < pipeline_count; index += check_step) {
		uint32_t variant = reverse ? pipeline_count - 1 - index : index;
		execute_cases(physical, device, family, set, pipeline_info.layout, pipelines[index],
			      "--execute", 0, 0, variant);
	}

	size_t cache_size = 0;
	CHECK(vkGetPipelineCacheData(device, cache, &cache_size, NULL));
	if (!reuse) {
		void *data = allocate(cache_size, 1);
		CHECK(vkGetPipelineCacheData(device, cache, &cache_size, data));
		FILE *file = fopen(cache_path, "wbx");
		if (!file) {
			perror(cache_path);
			exit(EXIT_FAILURE);
		}
		size_t written = fwrite(data, 1, cache_size, file);
		int close_result = fclose(file);
		if (written != cache_size || close_result) {
			fprintf(stderr, "Cannot write cache %s\n", cache_path);
			exit(EXIT_FAILURE);
		}
		free(data);
	}
	printf("cache,%zu,%zu\n", initial_size, cache_size);
	for (uint32_t index = 0; index < pipeline_count; index++)
		vkDestroyPipeline(device, pipelines[index], NULL);
	vkDestroyPipelineCache(device, cache, NULL);
}

static VkPipelineCache import_probe_cache(VkDevice device, size_t bytes, const void *data,
					  const char *phase, int trace)
{
	VkPipelineCacheCreateInfo info = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO,
		.initialDataSize = bytes,
		.pInitialData = data,
	};
	if (trace)
		fprintf(stderr, "BEGIN %s\n", phase);
	uint64_t start = monotonic_ns();
	VkPipelineCache cache;
	VkResult result = vkCreatePipelineCache(device, &info, NULL, &cache);
	uint64_t elapsed = monotonic_ns() - start;
	if (trace)
		fprintf(stderr, "END %s\n", phase);
	CHECK(result);
	printf("probe,%s,%llu,\n", phase, (unsigned long long)elapsed);
	return cache;
}

static long minor_faults(void)
{
	struct rusage usage;
	if (getrusage(RUSAGE_SELF, &usage)) {
		perror("getrusage");
		exit(EXIT_FAILURE);
	}
	return usage.ru_minflt;
}

static VkPipeline probe_creation(VkDevice device, VkPipelineCache cache,
				 const VkComputePipelineCreateInfo *info,
				 VkPipelineCreationFeedback *feedback, const char *phase, int trace)
{
	*feedback = (VkPipelineCreationFeedback){0};
	if (trace)
		fprintf(stderr, "BEGIN %s\n", phase);
	long faults_before = trace ? minor_faults() : 0;
	uint64_t start = monotonic_ns();
	VkPipeline pipeline;
	VkResult result = vkCreateComputePipelines(device, cache, 1, info, NULL, &pipeline);
	uint64_t elapsed = monotonic_ns() - start;
	if (trace)
		fprintf(stderr, "END %s minor_faults=%ld\n", phase, minor_faults() - faults_before);
	CHECK(result);
	const VkPipelineCreationFeedbackFlags required =
		VK_PIPELINE_CREATION_FEEDBACK_VALID_BIT |
		VK_PIPELINE_CREATION_FEEDBACK_APPLICATION_PIPELINE_CACHE_HIT_BIT;
	if ((feedback->flags & required) != required) {
		fprintf(stderr, "Expected valid application cache hit for %s\n", phase);
		exit(EXIT_FAILURE);
	}
	printf("probe,%s,%llu,1\n", phase, (unsigned long long)elapsed);
	return pipeline;
}

static void probe_import(VkPhysicalDevice physical, VkDevice device, uint32_t family,
			 VkDescriptorSetLayout set, VkComputePipelineCreateInfo info,
			 const char *cache_path)
{
	size_t bytes = 0;
	const int trace = getenv("XELP_CACHE_TRACE") != NULL;
	uint64_t start = monotonic_ns();
	void *data = read_binary(cache_path, &bytes);
	printf("probe,read,%llu,\n", (unsigned long long)(monotonic_ns() - start));
	VkPipelineCache first = import_probe_cache(device, bytes, data, "import1", trace);
	VkSpecializationMapEntry entry = { .constantID = 0, .size = sizeof(uint32_t) };
	uint32_t variant = 0;
	VkSpecializationInfo specialization = {
		.mapEntryCount = 1, .pMapEntries = &entry,
		.dataSize = sizeof(variant), .pData = &variant,
	};
	VkPipelineCreationFeedback feedback;
	VkPipelineCreationFeedbackCreateInfo feedback_info = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_CREATION_FEEDBACK_CREATE_INFO,
		.pPipelineCreationFeedback = &feedback,
	};
	info.pNext = &feedback_info;
	info.stage.pSpecializationInfo = &specialization;

	VkPipeline initial = probe_creation(device, first, &info, &feedback, "first1", trace);
	VkPipeline repeated = probe_creation(device, first, &info, &feedback, "same1", trace);
	variant = 1;
	VkPipeline distinct = probe_creation(device, first, &info, &feedback, "distinct1", trace);
	VkPipelineCache second = import_probe_cache(device, bytes, data, "import2", trace);
	free(data);
	variant = 0;
	VkPipeline reimported = probe_creation(device, second, &info, &feedback, "first2", trace);
	VkPipeline repeated2 = probe_creation(device, second, &info, &feedback, "same2", trace);
	variant = 1;
	VkPipeline distinct2 = probe_creation(device, second, &info, &feedback, "distinct2", trace);

	execute_cases(physical, device, family, set, info.layout, initial, "--execute", 0, 0, 0);
	execute_cases(physical, device, family, set, info.layout, distinct2, "--execute", 0, 0, 1);
	vkDestroyPipeline(device, distinct2, NULL);
	vkDestroyPipeline(device, repeated2, NULL);
	vkDestroyPipeline(device, reimported, NULL);
	vkDestroyPipeline(device, distinct, NULL);
	vkDestroyPipeline(device, repeated, NULL);
	vkDestroyPipeline(device, initial, NULL);
	vkDestroyPipelineCache(device, second, NULL);
	vkDestroyPipelineCache(device, first, NULL);
}

int main(int argc, char **argv)
{
	const int timed = argc == 3 &&
		(!strcmp(argv[2], "--dot") || !strcmp(argv[2], "--control"));
	const int reverse = argc == 5 && !strcmp(argv[4], "--reverse");
	const int cache_arguments = argc == 4 || reverse;
	const int import_probe = argc == 4 && !strcmp(argv[2], "--cache-probe");
	const int reuse_cache = cache_arguments && !strcmp(argv[2], "--cache-reuse");
	const int cache_benchmark = reuse_cache || (cache_arguments && !strcmp(argv[2], "--cache-fresh"));
	const int execute = cache_benchmark || import_probe || timed || (argc == 3 && !strcmp(argv[2], "--execute"));
	if (argc != 2 && !execute) {
		fprintf(stderr, "Usage: %s shader.spv [--execute|--dot|--control|--cache-fresh FILE [--reverse]|--cache-reuse FILE [--reverse]|--cache-probe FILE]\n", argv[0]);
		return EXIT_FAILURE;
	}
	VkApplicationInfo app = {
		.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
		.pApplicationName = "Xe-LP packed dot inspection",
		.apiVersion = VK_API_VERSION_1_3,
	};
	VkInstanceCreateInfo instance_info = {
		.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
		.pApplicationInfo = &app,
	};
	VkInstance instance;
	CHECK(vkCreateInstance(&instance_info, NULL, &instance));
	uint32_t device_count = 0;
	CHECK(vkEnumeratePhysicalDevices(instance, &device_count, NULL));
	if (device_count != 1) {
		fprintf(stderr, "Select one Intel ICD with VK_DRIVER_FILES\n");
		return EXIT_FAILURE;
	}
	VkPhysicalDevice physical_device;
	CHECK(vkEnumeratePhysicalDevices(instance, &device_count, &physical_device));
	VkPhysicalDeviceDriverProperties driver = {
		.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES,
	};
	VkPhysicalDeviceProperties2 properties = {
		.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2,
		.pNext = &driver,
	};
	vkGetPhysicalDeviceProperties2(physical_device, &properties);
	if (driver.driverID != VK_DRIVER_ID_INTEL_OPEN_SOURCE_MESA ||
	    properties.properties.apiVersion < VK_API_VERSION_1_3) {
		fprintf(stderr, "Intel ANV with Vulkan 1.3 is required\n");
		return EXIT_FAILURE;
	}
	printf("%s, PCI %04x:%04x, %s\n", properties.properties.deviceName,
	       properties.properties.vendorID, properties.properties.deviceID, driver.driverInfo);
	uint32_t family_count = 0;
	vkGetPhysicalDeviceQueueFamilyProperties(physical_device, &family_count, NULL);
	VkQueueFamilyProperties *families = allocate(family_count, sizeof(*families));
	vkGetPhysicalDeviceQueueFamilyProperties(physical_device, &family_count, families);
	uint32_t family = 0;
	while (family < family_count && (!(families[family].queueFlags & VK_QUEUE_COMPUTE_BIT) ||
					 (timed && !families[family].timestampValidBits)))
		family++;
	uint32_t timestamp_bits = family < family_count ? families[family].timestampValidBits : 0;
	free(families);
	if (family == family_count) {
		fprintf(stderr, "No compute queue family\n");
		return EXIT_FAILURE;
	}
	float priority = 1.0f;
	VkDeviceQueueCreateInfo queue = {
		.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
		.queueFamilyIndex = family,
		.queueCount = 1,
		.pQueuePriorities = &priority,
	};
	VkPhysicalDeviceShaderIntegerDotProductFeatures dot = {
		.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_INTEGER_DOT_PRODUCT_FEATURES,
		.shaderIntegerDotProduct = VK_TRUE,
	};
	VkPhysicalDevicePipelineExecutablePropertiesFeaturesKHR executable = {
		.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PIPELINE_EXECUTABLE_PROPERTIES_FEATURES_KHR,
		.pNext = &dot,
		.pipelineExecutableInfo = VK_TRUE,
	};
	const char *extension = VK_KHR_PIPELINE_EXECUTABLE_PROPERTIES_EXTENSION_NAME;
	VkDeviceCreateInfo device_info = {
		.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
		.pNext = execute ? (void *)&dot : (void *)&executable,
		.queueCreateInfoCount = 1,
		.pQueueCreateInfos = &queue,
		.enabledExtensionCount = execute ? 0 : 1,
		.ppEnabledExtensionNames = execute ? NULL : &extension,
	};
	VkDevice device;
	CHECK(vkCreateDevice(physical_device, &device_info, NULL, &device));
	VkDescriptorSetLayoutBinding binding = {
		.binding = 0,
		.descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
		.descriptorCount = 1,
		.stageFlags = VK_SHADER_STAGE_COMPUTE_BIT,
	};
	VkDescriptorSetLayoutCreateInfo set_info = {
		.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
		.bindingCount = 1,
		.pBindings = &binding,
	};
	VkDescriptorSetLayout set;
	CHECK(vkCreateDescriptorSetLayout(device, &set_info, NULL, &set));
	VkPipelineLayoutCreateInfo layout_info = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
		.setLayoutCount = 1,
		.pSetLayouts = &set,
	};
	VkPipelineLayout layout;
	CHECK(vkCreatePipelineLayout(device, &layout_info, NULL, &layout));
	VkShaderModuleCreateInfo shader_info = {
		.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
	};
	uint32_t *code = read_binary(argv[1], &shader_info.codeSize);
	if (shader_info.codeSize < 20 || shader_info.codeSize % sizeof(*code)) {
		fprintf(stderr, "Invalid SPIR-V file size for %s\n", argv[1]);
		free(code);
		return EXIT_FAILURE;
	}
	shader_info.pCode = code;
	VkShaderModule shader;
	CHECK(vkCreateShaderModule(device, &shader_info, NULL, &shader));
	free(code);
	VkComputePipelineCreateInfo pipeline_info = {
		.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,
		.flags = execute ? 0 : VK_PIPELINE_CREATE_CAPTURE_INTERNAL_REPRESENTATIONS_BIT_KHR,
		.stage = {
			.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
			.stage = VK_SHADER_STAGE_COMPUTE_BIT,
			.module = shader,
			.pName = "main",
		},
		.layout = layout,
	};
	if (import_probe) {
		probe_import(physical_device, device, family, set, pipeline_info, argv[3]);
	} else if (cache_benchmark) {
		benchmark_cache(physical_device, device, family, set, pipeline_info, argv[3], reuse_cache, reverse);
	} else {
		VkPipeline pipeline;
		CHECK(vkCreateComputePipelines(device, VK_NULL_HANDLE, 1, &pipeline_info, NULL, &pipeline));
		if (execute)
			execute_cases(physical_device, device, family, set, layout, pipeline, argv[2],
				      timestamp_bits, properties.properties.limits.timestampPeriod, 0);
		else
			dump_pipeline(device, pipeline);
		vkDestroyPipeline(device, pipeline, NULL);
	}
	vkDestroyShaderModule(device, shader, NULL);
	vkDestroyPipelineLayout(device, layout, NULL);
	vkDestroyDescriptorSetLayout(device, set, NULL);
	vkDestroyDevice(device, NULL);
	vkDestroyInstance(instance, NULL);
	return EXIT_SUCCESS;
}
