#define _POSIX_C_SOURCE 200809L

#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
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

static void fail(const char *message)
{
	fprintf(stderr, "%s\n", message);
	exit(EXIT_FAILURE);
}

static uint32_t number(const char *text, uint32_t max)
{
	char *end;
	unsigned long value = strtoul(text, &end, 10);
	/* Decimal digits only: strtoul also takes space, a sign and negative wrap-around. */
	if (*text < '0' || *text > '9' || *end || value > max)
		fail("Invalid bounded scene argument");
	return (uint32_t)value;
}

static VkShaderModule shader_module(VkDevice device, const char *path)
{
	FILE *file = fopen(path, "rb");
	if (!file || fseek(file, 0, SEEK_END))
		fail("Cannot open shader module");
	long size = ftell(file);
	if (size < 20 || size % 4 || fseek(file, 0, SEEK_SET))
		fail("Invalid SPIR-V size");
	uint32_t *code = malloc((size_t)size);
	if (!code || fread(code, 1, (size_t)size, file) != (size_t)size || fclose(file))
		fail("Cannot read shader module");
	VkShaderModuleCreateInfo info = {
		.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
		.codeSize = (size_t)size, .pCode = code,
	};
	VkShaderModule shader;
	CHECK(vkCreateShaderModule(device, &info, NULL, &shader));
	free(code);
	return shader;
}

static VkDeviceMemory allocate_memory(VkPhysicalDevice physical, VkDevice device,
				      VkMemoryRequirements req, VkMemoryPropertyFlags flags)
{
	VkPhysicalDeviceMemoryProperties props;
	vkGetPhysicalDeviceMemoryProperties(physical, &props);
	for (uint32_t index = 0; index < props.memoryTypeCount; index++) {
		if (!(req.memoryTypeBits & (1u << index)) ||
		    (props.memoryTypes[index].propertyFlags & flags) != flags)
			continue;
		VkMemoryAllocateInfo info = {
			.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
			.allocationSize = req.size, .memoryTypeIndex = index,
		};
		VkDeviceMemory memory;
		CHECK(vkAllocateMemory(device, &info, NULL, &memory));
		return memory;
	}
	fail("Compatible memory type unavailable");
	return VK_NULL_HANDLE;
}

struct image_resource {
	VkImage image;
	VkDeviceMemory memory;
	VkImageView view;
};

static struct image_resource create_image(VkPhysicalDevice physical, VkDevice device,
					   VkFormat format, uint32_t width, uint32_t height,
					   VkImageUsageFlags usage)
{
	struct image_resource resource;
	VkImageCreateInfo info = {
		.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, .imageType = VK_IMAGE_TYPE_2D,
		.format = format, .extent = {width, height, 1}, .mipLevels = 1, .arrayLayers = 1,
		.samples = VK_SAMPLE_COUNT_1_BIT, .tiling = VK_IMAGE_TILING_OPTIMAL, .usage = usage,
	};
	CHECK(vkCreateImage(device, &info, NULL, &resource.image));
	VkMemoryRequirements req;
	vkGetImageMemoryRequirements(device, resource.image, &req);
	resource.memory = allocate_memory(physical, device, req, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
	CHECK(vkBindImageMemory(device, resource.image, resource.memory, 0));
	VkImageViewCreateInfo view_info = {
		.sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = resource.image,
		.viewType = VK_IMAGE_VIEW_TYPE_2D, .format = format,
		.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1},
	};
	CHECK(vkCreateImageView(device, &view_info, NULL, &resource.view));
	return resource;
}

static void destroy_image(VkDevice device, struct image_resource resource)
{
	vkDestroyImageView(device, resource.view, NULL);
	vkDestroyImage(device, resource.image, NULL);
	vkFreeMemory(device, resource.memory, NULL);
}

struct host_buffer {
	VkBuffer buffer;
	VkDeviceMemory memory;
};

static struct host_buffer create_host_buffer(VkPhysicalDevice physical, VkDevice device,
					     VkDeviceSize size, VkBufferUsageFlags usage)
{
	struct host_buffer resource;
	VkBufferCreateInfo info = {
		.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = size, .usage = usage,
	};
	CHECK(vkCreateBuffer(device, &info, NULL, &resource.buffer));
	VkMemoryRequirements req;
	vkGetBufferMemoryRequirements(device, resource.buffer, &req);
	resource.memory = allocate_memory(physical, device, req,
		VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
	CHECK(vkBindBufferMemory(device, resource.buffer, resource.memory, 0));
	return resource;
}

static void destroy_buffer(VkDevice device, struct host_buffer resource)
{
	vkDestroyBuffer(device, resource.buffer, NULL);
	vkFreeMemory(device, resource.memory, NULL);
}

static void image_barrier(VkCommandBuffer command, VkImage image,
			  VkImageLayout old_layout, VkImageLayout new_layout,
			  VkPipelineStageFlags2 src_stage, VkAccessFlags2 src_access,
			  VkPipelineStageFlags2 dst_stage, VkAccessFlags2 dst_access)
{
	VkImageMemoryBarrier2 barrier = {
		.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
		.srcStageMask = src_stage, .srcAccessMask = src_access,
		.dstStageMask = dst_stage, .dstAccessMask = dst_access,
		.oldLayout = old_layout, .newLayout = new_layout,
		.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
		.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
		.image = image,
		.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1},
	};
	VkDependencyInfo dep = {
		.sType = VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
		.imageMemoryBarrierCount = 1, .pImageMemoryBarriers = &barrier,
	};
	vkCmdPipelineBarrier2(command, &dep);
}

static uint32_t pixel_seed(uint32_t x, uint32_t y)
{
	return x * UINT32_C(747796405) + y * UINT32_C(2891336453) + 1;
}

static uint32_t source_texel(uint32_t x, uint32_t y)
{
	return pixel_seed(x, y) ^ UINT32_C(0xcc339966);
}

static void verify_pixels(const uint32_t *pixels, uint32_t width, uint32_t height,
			  uint32_t iterations, uint32_t words, uint32_t texture_side, uint32_t y_offset)
{
	static const uint32_t channel_masks[] = {0, 0xa5a5a5a5, 0x5a5a5a5a, 0xffffffff};
	for (uint32_t y = 0; y < height; y++) {
		for (uint32_t x = 0; x < width; x++) {
			uint32_t expected = pixel_seed(x, y + y_offset);
			for (uint32_t i = 0; i < iterations; i++) {
				if (texture_side) {
					uint32_t tx = (x + i * 257) % texture_side;
					uint32_t ty = (y + y_offset + i * 313) % texture_side;
					expected = (expected ^ source_texel(tx, ty)) *
						   UINT32_C(1664525) + UINT32_C(1013904223);
				} else {
					expected ^= expected << 13;
					expected ^= expected >> 17;
					expected ^= expected << 5;
				}
			}
			for (uint32_t channel = 0; channel < words; channel++) {
				uint32_t actual = pixels[((size_t)y * width + x) * words + channel];
				uint32_t channel_expected = expected ^ channel_masks[channel];
				if (actual != channel_expected) {
					fprintf(stderr, "Pixel %u,%u channel %u is %08" PRIx32
						", expected %08" PRIx32 "\n", x, y, channel, actual, channel_expected);
					exit(EXIT_FAILURE);
				}
			}
		}
	}
}

static uint64_t clock_ns(clockid_t clock)
{
	struct timespec time;
	if (clock_gettime(clock, &time))
		fail("Cannot read the benchmark clock");
	return (uint64_t)time.tv_sec * UINT64_C(1000000000) + (uint64_t)time.tv_nsec;
}

static uint64_t monotonic_ns(void)
{
	return clock_ns(CLOCK_MONOTONIC);
}

static VkPipelineCache graphics_cache(VkDevice device, const char *path, bool seed)
{
	VkPipelineCacheCreateInfo info = {.sType = VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO};
	void *data = NULL;
	if (!seed) {
		FILE *file = fopen(path, "rb");
		if (!file || fseek(file, 0, SEEK_END))
			fail("Cannot open graphics pipeline cache");
		long size = ftell(file);
		if (size <= 0 || size > 16 * 1024 * 1024 || fseek(file, 0, SEEK_SET))
			fail("Invalid graphics pipeline cache size");
		data = malloc((size_t)size);
		if (!data || fread(data, 1, (size_t)size, file) != (size_t)size || fclose(file))
			fail("Cannot read graphics pipeline cache");
		info.initialDataSize = (size_t)size;
		info.pInitialData = data;
	}
	VkPipelineCache cache;
	CHECK(vkCreatePipelineCache(device, &info, NULL, &cache));
	free(data);
	return cache;
}

static void save_graphics_cache(VkDevice device, VkPipelineCache cache, const char *path)
{
	size_t size = 0;
	CHECK(vkGetPipelineCacheData(device, cache, &size, NULL));
	void *data = malloc(size);
	if (!data)
		fail("Cannot allocate graphics pipeline cache data");
	CHECK(vkGetPipelineCacheData(device, cache, &size, data));
	FILE *file = fopen(path, "wbx");
	if (!file || fwrite(data, 1, size, file) != size || fclose(file))
		fail("Cannot write graphics pipeline cache");
	free(data);
}

int main(int argc, char **argv)
{
	enum { max_samples = 20, region_pitch = 1088, max_height = 1080 };
	_Static_assert(region_pitch >= max_height, "Each region must hold the tallest image");
	const bool discard = (argc == 9 || argc == 10) && !strcmp(argv[8], "--discard");
	const bool submit_probe = argc == 10 && discard && !strcmp(argv[9], "--submit-probe");
	const bool counter_workload = argc == 10 && discard && !strcmp(argv[9], "--imc");
	const bool rotate = argc == 10 && discard && !strcmp(argv[9], "--rotate-targets");
	const bool controlled_reuse = argc == 10 && discard &&
		(!strcmp(argv[9], "--reuse-1") || !strcmp(argv[9], "--reuse-2") || !strcmp(argv[9], "--reuse-3"));
	const bool split_regions = argc == 10 && discard && !strcmp(argv[9], "--split-regions");
	const bool split_images = argc == 10 && discard && !strcmp(argv[9], "--split-images");
	const bool region_test = split_regions || split_images ||
		(argc == 10 && discard && !strcmp(argv[9], "--single-region"));
	const bool fixed_render_area = region_test && getenv("XELP_FIXED_RENDER_AREA");
	const uint32_t region_run = fixed_render_area && getenv("XELP_BATCH_REGIONS") ? 4 : 1;
	const bool fixed_target = region_test || submit_probe || counter_workload || rotate || controlled_reuse ||
		(argc == 10 && discard && !strcmp(argv[9], "--fixed-target"));
	const bool grouped = argc == 10 && discard && !strcmp(argv[9], "--sync-grouped");
	const bool color_scope = grouped || (argc == 10 && discard && !strcmp(argv[9], "--sync-color"));
	const bool sync_probe = color_scope || (argc == 10 && discard && !strcmp(argv[9], "--sync-broad"));
	if (argc != 6 && argc != 8 && !(argc == 9 && discard) && !fixed_target && !sync_probe)
		fail("Usage: scene VERT.spv FRAG.spv WIDTH HEIGHT WORK [TARGET_WORDS TEXTURE_SIDE [--discard [--imc|--submit-probe|--single-region|--split-regions|--split-images|--rotate-targets|--reuse-1|--reuse-2|--reuse-3|--fixed-target|--sync-broad|--sync-color|--sync-grouped]]]");
#ifdef XELP_SALT_DRAWS
	if (submit_probe)
		fail("The salted build does not support --submit-probe");
#endif
	uint32_t width = number(argv[3], 1920), height = number(argv[4], max_height);
	const bool traffic = argc >= 8;
	const char *mode_name = argc == 10 ? argv[9] + 2 : argc == 9 ? "discard" : traffic ? "traffic" : "arithmetic";
	uint32_t iterations = number(argv[5], traffic ? 8 : 128);
	uint32_t words = traffic ? number(argv[6], 4) : 1;
	uint32_t texture_side = traffic ? number(argv[7], 2048) : 0;
	if ((words != 1 && words != 2 && words != 4) ||
	    (traffic && texture_side != 256 && texture_side != 2048))
		fail("Invalid target word count or texture dimensions");
	if (!width || !height)
		fail("Image dimensions must be positive");
	const uint32_t warmup_frames = (sync_probe || submit_probe || counter_workload) ? 12 : 96;
	const uint32_t sample_frames = (sync_probe || submit_probe || counter_workload) ? 6 : max_samples;
	const uint32_t draws_per_sample = sync_probe ? 4 : 1;
	enum { max_targets = 3 };
	const uint32_t target_count = region_test ? 2 : (rotate || controlled_reuse ? max_targets : 1);
	const uint32_t active_targets = region_test ? (split_images ? 2 : 1) :
		(controlled_reuse ? (uint32_t)(argv[9][8] - '0') : target_count);
	const uint32_t region_count = split_regions || split_images ? 2 : active_targets;
	/* group_index and the target and region cycle restart at the first timed draw. */
	if (warmup_frames % draws_per_sample || warmup_frames % (region_run * region_count))
		fail("Warm-up draws must end at a draw group and target cycle boundary");

	VkApplicationInfo app = {
		.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
		.pApplicationName = "Xe-LP offscreen scene", .apiVersion = VK_API_VERSION_1_3,
	};
	VkInstanceCreateInfo instance_info = {
		.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app,
	};
	VkInstance instance;
	CHECK(vkCreateInstance(&instance_info, NULL, &instance));
	uint32_t count = 0;
	CHECK(vkEnumeratePhysicalDevices(instance, &count, NULL));
	if (count != 1)
		fail("Select exactly one Intel Vulkan device");
	VkPhysicalDevice physical;
	CHECK(vkEnumeratePhysicalDevices(instance, &count, &physical));
	VkPhysicalDeviceDriverProperties driver = {
		.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES,
	};
	VkPhysicalDeviceProperties2 props = {
		.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &driver,
	};
	vkGetPhysicalDeviceProperties2(physical, &props);
	if (props.properties.apiVersion < VK_API_VERSION_1_3 ||
	    props.properties.vendorID != 0x8086 || props.properties.deviceID != 0x46a6 ||
	    driver.driverID != VK_DRIVER_ID_INTEL_OPEN_SOURCE_MESA)
		fail("This workload requires Vulkan 1.3 ANV on PCI 8086:46a6");
	printf("device,8086:46a6,%s\n", driver.driverInfo);

	vkGetPhysicalDeviceQueueFamilyProperties(physical, &count, NULL);
	VkQueueFamilyProperties *families = calloc(count, sizeof(*families));
	if (!families)
		fail("Cannot allocate queue properties");
	vkGetPhysicalDeviceQueueFamilyProperties(physical, &count, families);
	uint32_t family = 0;
	while (family < count && (!(families[family].queueFlags & VK_QUEUE_GRAPHICS_BIT) ||
				  !families[family].timestampValidBits))
		family++;
	if (family == count)
		fail("No graphics queue with timestamp support");
	uint32_t bits = families[family].timestampValidBits;
	free(families);
	double period = props.properties.limits.timestampPeriod;
	printf("clock,%u,%.9g\n", bits, period);
	printf("config,%s,fixed_render_area=%d,batch_regions=%d\n", mode_name, fixed_render_area, region_run > 1);
	float priority = 1.0f;
	VkDeviceQueueCreateInfo queue_info = {
		.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
		.queueFamilyIndex = family, .queueCount = 1, .pQueuePriorities = &priority,
	};
	VkPhysicalDeviceVulkan13Features features = {
		.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
		.dynamicRendering = VK_TRUE, .synchronization2 = VK_TRUE,
	};
	VkDeviceCreateInfo device_info = {
		.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .pNext = &features,
		.queueCreateInfoCount = 1, .pQueueCreateInfos = &queue_info,
	};
	VkDevice device;
	CHECK(vkCreateDevice(physical, &device_info, NULL, &device));
	VkQueue queue;
	vkGetDeviceQueue(device, family, 0, &queue);

	const VkFormat formats[] = {
		[1] = VK_FORMAT_R32_UINT,
		[2] = VK_FORMAT_R32G32_UINT,
		[4] = VK_FORMAT_R32G32B32A32_UINT,
	};
	const VkFormat format = formats[words];
	const VkColorComponentFlags color_masks[] = {
		[1] = VK_COLOR_COMPONENT_R_BIT,
		[2] = VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT,
		[4] = VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT |
		      VK_COLOR_COMPONENT_B_BIT | VK_COLOR_COMPONENT_A_BIT,
	};
	struct image_resource targets[max_targets];
	for (uint32_t i = 0; i < target_count; i++)
		targets[i] = create_image(physical, device, format,
			fixed_target ? 1920 : width, region_test ? 2 * region_pitch : (fixed_target ? 1080 : height),
			VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT);
	const struct image_resource target = targets[0];
	VkDeviceSize readback_size = (VkDeviceSize)width * height * words * sizeof(uint32_t);
	struct host_buffer readback = create_host_buffer(physical, device, readback_size * target_count,
							 VK_BUFFER_USAGE_TRANSFER_DST_BIT);
	struct image_resource texture = {0};
	struct host_buffer upload = {0};
	VkDescriptorSetLayout descriptor_layout = VK_NULL_HANDLE;
	VkDescriptorPool descriptor_pool = VK_NULL_HANDLE;
	VkDescriptorSet descriptors = VK_NULL_HANDLE;
	VkSampler sampler = VK_NULL_HANDLE;
	if (traffic) {
		texture = create_image(physical, device, VK_FORMAT_R32_UINT, texture_side, texture_side,
				       VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT);
		VkDeviceSize upload_size = (VkDeviceSize)texture_side * texture_side * sizeof(uint32_t);
		upload = create_host_buffer(physical, device, upload_size, VK_BUFFER_USAGE_TRANSFER_SRC_BIT);
		void *data;
		CHECK(vkMapMemory(device, upload.memory, 0, upload_size, 0, &data));
		uint32_t *texels = data;
		for (uint32_t y = 0; y < texture_side; y++)
			for (uint32_t x = 0; x < texture_side; x++)
				texels[(size_t)y * texture_side + x] = source_texel(x, y);
		vkUnmapMemory(device, upload.memory);

		VkSamplerCreateInfo sampler_info = {
			.sType = VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
			.magFilter = VK_FILTER_NEAREST, .minFilter = VK_FILTER_NEAREST,
		};
		CHECK(vkCreateSampler(device, &sampler_info, NULL, &sampler));
		VkDescriptorSetLayoutBinding binding = {
			.binding = 0, .descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
			.descriptorCount = 1, .stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT,
		};
		VkDescriptorSetLayoutCreateInfo descriptor_layout_info = {
			.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
			.bindingCount = 1, .pBindings = &binding,
		};
		CHECK(vkCreateDescriptorSetLayout(device, &descriptor_layout_info, NULL, &descriptor_layout));
		VkDescriptorPoolSize descriptor_size = {VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1};
		VkDescriptorPoolCreateInfo descriptor_pool_info = {
			.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
			.maxSets = 1, .poolSizeCount = 1, .pPoolSizes = &descriptor_size,
		};
		CHECK(vkCreateDescriptorPool(device, &descriptor_pool_info, NULL, &descriptor_pool));
		VkDescriptorSetAllocateInfo descriptor_alloc = {
			.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
			.descriptorPool = descriptor_pool, .descriptorSetCount = 1, .pSetLayouts = &descriptor_layout,
		};
		CHECK(vkAllocateDescriptorSets(device, &descriptor_alloc, &descriptors));
		VkDescriptorImageInfo descriptor_image = {
			.sampler = sampler, .imageView = texture.view, .imageLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
		};
		VkWriteDescriptorSet write = {
			.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = descriptors,
			.descriptorCount = 1, .descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
			.pImageInfo = &descriptor_image,
		};
		vkUpdateDescriptorSets(device, 1, &write, 0, NULL);
	}

#ifdef XELP_SALT_DRAWS
	/* The third word salts each draw. The check expects the salt of the last draw to each slot. */
	uint32_t push_data[] = {iterations, traffic ? texture_side - 1 : 0, 0};
#else
	uint32_t push_data[] = {iterations, traffic ? texture_side - 1 : 0};
#endif
	VkPushConstantRange push = {
		VK_SHADER_STAGE_FRAGMENT_BIT, 0, traffic ? sizeof(push_data) : sizeof(iterations),
	};
#ifdef XELP_SALT_DRAWS
	push.size = sizeof(push_data);
#endif
	VkPipelineLayoutCreateInfo layout_info = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
		.setLayoutCount = traffic ? 1 : 0, .pSetLayouts = traffic ? &descriptor_layout : NULL,
		.pushConstantRangeCount = 1, .pPushConstantRanges = &push,
	};
	VkPipelineLayout layout;
	CHECK(vkCreatePipelineLayout(device, &layout_info, NULL, &layout));
	VkPipelineShaderStageCreateInfo stages[] = {
		{.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
		 .stage = VK_SHADER_STAGE_VERTEX_BIT, .module = shader_module(device, argv[1]), .pName = "main"},
		{.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
		 .stage = VK_SHADER_STAGE_FRAGMENT_BIT, .module = shader_module(device, argv[2]), .pName = "main"},
	};
	VkPipelineVertexInputStateCreateInfo vertex = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
	};
	VkPipelineInputAssemblyStateCreateInfo input = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
		.topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST,
	};
	VkViewport viewport = {0, 0, (float)width, region_test ? 2 * region_pitch : (float)height, 0, 1};
	VkRect2D rect = {{0, 0}, {width, height}};
	VkPipelineViewportStateCreateInfo viewport_state = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO,
		.viewportCount = 1, .pViewports = &viewport, .scissorCount = 1, .pScissors = &rect,
	};
	VkPipelineRasterizationStateCreateInfo raster = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
		.polygonMode = VK_POLYGON_MODE_FILL, .lineWidth = 1.0f,
	};
	VkPipelineMultisampleStateCreateInfo samples = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
		.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT,
	};
	VkPipelineColorBlendAttachmentState color = {.colorWriteMask = color_masks[words]};
	VkPipelineColorBlendStateCreateInfo blend = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
		.attachmentCount = 1, .pAttachments = &color,
	};
	VkPipelineRenderingCreateInfo rendering_formats = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO,
		.colorAttachmentCount = 1, .pColorAttachmentFormats = &format,
	};
	const VkDynamicState dynamic_scissor = VK_DYNAMIC_STATE_SCISSOR;
	VkPipelineDynamicStateCreateInfo dynamic = {
		.sType = VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
		.dynamicStateCount = 1, .pDynamicStates = &dynamic_scissor,
	};
	VkGraphicsPipelineCreateInfo pipeline_info = {
		.sType = VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO, .pNext = &rendering_formats,
		.stageCount = 2, .pStages = stages, .pVertexInputState = &vertex, .pInputAssemblyState = &input,
		.pViewportState = &viewport_state, .pRasterizationState = &raster,
		.pMultisampleState = &samples, .pColorBlendState = &blend, .layout = layout,
		.pDynamicState = region_test ? &dynamic : NULL,
	};
	VkPipeline pipeline;
	const char *cache_path = getenv("XELP_GRAPHICS_CACHE");
	const bool seed_cache = getenv("XELP_GRAPHICS_CACHE_SEED") != NULL;
	if (cache_path) {
		VkPipelineCreationFeedback feedback;
		VkPipelineCreationFeedbackCreateInfo feedback_info = {
			.sType = VK_STRUCTURE_TYPE_PIPELINE_CREATION_FEEDBACK_CREATE_INFO,
			.pNext = pipeline_info.pNext, .pPipelineCreationFeedback = &feedback,
		};
		pipeline_info.pNext = &feedback_info;
		VkPipelineCache cache = graphics_cache(device, cache_path, seed_cache);
		const bool trace_cache = getenv("XELP_GRAPHICS_TRACE") != NULL;
		for (unsigned i = 1; i <= (seed_cache ? 1U : 2U); i++) {
			VkPipeline created;
			if (trace_cache)
				fprintf(stderr, "graphics-cache begin %u\n", i);
			uint64_t start = monotonic_ns();
			CHECK(vkCreateGraphicsPipelines(device, cache, 1, &pipeline_info, NULL, &created));
			uint64_t elapsed = monotonic_ns() - start;
			if (trace_cache)
				fprintf(stderr, "graphics-cache end %u\n", i);
			const bool hit = feedback.flags & VK_PIPELINE_CREATION_FEEDBACK_APPLICATION_PIPELINE_CACHE_HIT_BIT;
			if (!(feedback.flags & VK_PIPELINE_CREATION_FEEDBACK_VALID_BIT) || hit == seed_cache)
				fail("Unexpected graphics pipeline cache feedback");
			printf("graphics-cache,%u,%" PRIu64 ",%u\n", i, elapsed, (unsigned)hit);
			if (i == 1)
				pipeline = created;
			else
				vkDestroyPipeline(device, created, NULL);
		}
		if (seed_cache)
			save_graphics_cache(device, cache, cache_path);
		vkDestroyPipelineCache(device, cache, NULL);
	} else {
		CHECK(vkCreateGraphicsPipelines(device, VK_NULL_HANDLE, 1, &pipeline_info, NULL, &pipeline));
	}

	VkCommandPoolCreateInfo pool_info = {
		.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
		.queueFamilyIndex = family,
		.flags = submit_probe ? VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT : 0,
	};
	VkCommandPool pool;
	CHECK(vkCreateCommandPool(device, &pool_info, NULL, &pool));
	VkCommandBufferAllocateInfo cmd_info = {
		.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
		.commandPool = pool, .commandBufferCount = 1,
	};
	VkCommandBuffer command;
	CHECK(vkAllocateCommandBuffers(device, &cmd_info, &command));
	VkQueryPoolCreateInfo query_info = {
		.sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
		.queryType = VK_QUERY_TYPE_TIMESTAMP, .queryCount = 2 * sample_frames,
	};
	VkQueryPool query;
	CHECK(vkCreateQueryPool(device, &query_info, NULL, &query));
	VkFenceCreateInfo fence_info = {.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
	VkFence fence;
	CHECK(vkCreateFence(device, &fence_info, NULL, &fence));

	VkRenderingAttachmentInfo attachment = {
		.sType = VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
		.imageView = target.view, .imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
		.loadOp = fixed_render_area ? VK_ATTACHMENT_LOAD_OP_LOAD : discard ? VK_ATTACHMENT_LOAD_OP_DONT_CARE : VK_ATTACHMENT_LOAD_OP_CLEAR,
		.storeOp = VK_ATTACHMENT_STORE_OP_STORE,
		.clearValue.color.uint32 = {UINT32_MAX, 0, 0, 0},
	};
	VkRenderingInfo rendering = {
		.sType = VK_STRUCTURE_TYPE_RENDERING_INFO,
		.renderArea = rect, .layerCount = 1,
		.colorAttachmentCount = 1, .pColorAttachments = &attachment,
	};
	if (fixed_render_area)
		rendering.renderArea.extent.height = region_pitch + height;
	VkCommandBufferBeginInfo begin = {
		.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
		.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
	};
	CHECK(vkBeginCommandBuffer(command, &begin));
	vkCmdResetQueryPool(command, query, 0, 2 * sample_frames);
	if (traffic) {
		image_barrier(command, texture.image, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
			      VK_PIPELINE_STAGE_2_NONE, VK_ACCESS_2_NONE,
			      VK_PIPELINE_STAGE_2_COPY_BIT, VK_ACCESS_2_TRANSFER_WRITE_BIT);
		VkBufferImageCopy copy = {
			.imageSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1},
			.imageExtent = {texture_side, texture_side, 1},
		};
		vkCmdCopyBufferToImage(command, upload.buffer, texture.image,
				       VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &copy);
		image_barrier(command, texture.image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
			      VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
			      VK_PIPELINE_STAGE_2_COPY_BIT, VK_ACCESS_2_TRANSFER_WRITE_BIT,
			      VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT, VK_ACCESS_2_SHADER_SAMPLED_READ_BIT);
		vkCmdBindDescriptorSets(command, VK_PIPELINE_BIND_POINT_GRAPHICS, layout,
					0, 1, &descriptors, 0, NULL);
	}
	for (uint32_t frame = 0; frame < warmup_frames + sample_frames * draws_per_sample; frame++) {
		const bool timed = frame >= warmup_frames;
		const uint32_t measured_draw = timed ? frame - warmup_frames : 0;
		const uint32_t first_query = 2 * (measured_draw / draws_per_sample);
		const uint32_t group_index = frame % draws_per_sample;
		if (timed && group_index == 0) {
			vkCmdWriteTimestamp2(command, VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, query, first_query);
			if (sync_probe) {
				/* Keep timestamp ordering identical without adding a memory access scope. */
				VkMemoryBarrier2 start_barrier = {
					.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER_2,
					.srcStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
					.dstStageMask = VK_PIPELINE_STAGE_2_ALL_GRAPHICS_BIT,
				};
				VkDependencyInfo start_dep = {
					.sType = VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
					.memoryBarrierCount = 1, .pMemoryBarriers = &start_barrier,
				};
				vkCmdPipelineBarrier2(command, &start_dep);
			}
		}
		if (!grouped || group_index == 0) {
			const struct image_resource current = targets[(frame / region_run) % active_targets];
			const bool reused = frame / region_run >= active_targets || frame % region_run != 0;
			attachment.imageView = current.view;
			image_barrier(command, current.image,
				      reused ? VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL : VK_IMAGE_LAYOUT_UNDEFINED,
				      VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
				      reused ? (color_scope ? VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT :
							     VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT) : VK_PIPELINE_STAGE_2_NONE,
				      reused ? VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT : VK_ACCESS_2_NONE,
				      color_scope ? VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT :
						    VK_PIPELINE_STAGE_2_ALL_GRAPHICS_BIT,
#ifndef XELP_SEED_HAZARD
				      VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT |
				      (fixed_render_area ? VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT : 0));
#else
				      /* The validation control: the LOAD operation's read has no access scope. */
				      VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT);
#endif
			if (region_test) {
				VkRect2D scissor = rect;
				scissor.offset.y = (int32_t)(((frame / region_run) % region_count) * region_pitch);
				if (!fixed_render_area)
					rendering.renderArea = scissor;
				vkCmdSetScissor(command, 0, 1, &scissor);
			}
			vkCmdBeginRendering(command, &rendering);
			vkCmdBindPipeline(command, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline);
			vkCmdPushConstants(command, layout, VK_SHADER_STAGE_FRAGMENT_BIT, 0,
					   push.size, push_data);
		}
#ifdef XELP_SALT_DRAWS
		push_data[2] = frame + 1;
		vkCmdPushConstants(command, layout, VK_SHADER_STAGE_FRAGMENT_BIT, 0, push.size, push_data);
#endif
		vkCmdDraw(command, 3, 1, 0, 0);
		if (!grouped || group_index + 1 == draws_per_sample)
			vkCmdEndRendering(command);
		if (timed && group_index + 1 == draws_per_sample)
			vkCmdWriteTimestamp2(command, VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, query, first_query + 1);
	}

	/* Read back each target after the timed render interval. */
	for (uint32_t i = 0; i < region_count; i++) {
		VkImage image = targets[i % active_targets].image;
		if (i < active_targets)
			image_barrier(command, image, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
			      VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
			      VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT,
			      VK_PIPELINE_STAGE_2_COPY_BIT, VK_ACCESS_2_TRANSFER_READ_BIT);
		VkBufferImageCopy copy = {
			.bufferOffset = i * readback_size,
			.imageSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1},
			.imageOffset = {0, region_test ? (int32_t)(i * region_pitch) : 0, 0},
			.imageExtent = {width, height, 1},
		};
		vkCmdCopyImageToBuffer(command, image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
				       readback.buffer, 1, &copy);
	}
	VkMemoryBarrier2 host_barrier = {
		.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER_2,
		.srcStageMask = VK_PIPELINE_STAGE_2_COPY_BIT, .srcAccessMask = VK_ACCESS_2_TRANSFER_WRITE_BIT,
		.dstStageMask = VK_PIPELINE_STAGE_2_HOST_BIT, .dstAccessMask = VK_ACCESS_2_HOST_READ_BIT,
	};
	VkDependencyInfo host_dep = {
		.sType = VK_STRUCTURE_TYPE_DEPENDENCY_INFO, .memoryBarrierCount = 1, .pMemoryBarriers = &host_barrier,
	};
	vkCmdPipelineBarrier2(command, &host_dep);
	if (counter_workload || submit_probe)
		image_barrier(command, target.image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
			      VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
			      VK_PIPELINE_STAGE_2_COPY_BIT, VK_ACCESS_2_TRANSFER_READ_BIT,
			      VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT,
			      VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT);
	CHECK(vkEndCommandBuffer(command));

	VkSubmitInfo submit = {
		.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &command,
	};
	CHECK(vkQueueSubmit(queue, 1, &submit, fence));
	CHECK(vkWaitForFences(device, 1, &fence, VK_TRUE, UINT64_C(2000000000)));
	uint64_t timestamps[2 * max_samples];
	CHECK(vkGetQueryPoolResults(device, query, 0, 2 * sample_frames, sizeof(timestamps), timestamps,
				    sizeof(timestamps[0]), VK_QUERY_RESULT_64_BIT));
	uint64_t mask = UINT64_MAX >> (64 - bits);
	void *mapped;
	CHECK(vkMapMemory(device, readback.memory, 0, readback_size * target_count, 0, &mapped));
#ifdef XELP_SALT_DRAWS
	/* Strip the salt of the last draw the schedule aims at each slot. Pixels from any other draw stay wrong. */
	for (uint32_t i = 0; i < region_count; i++) {
		uint32_t salt = 0;
		for (uint32_t frame = 0; frame < warmup_frames + sample_frames * draws_per_sample; frame++)
			if ((frame / region_run) % region_count == i)
				salt = frame + 1;
		uint32_t *slot = (uint32_t *)((char *)mapped + i * readback_size);
		for (VkDeviceSize word = 0; word < readback_size / sizeof(uint32_t); word++)
			slot[word] ^= salt;
	}
#endif
	for (uint32_t i = 0; i < region_count; i++)
		verify_pixels((const uint32_t *)((const char *)mapped + i * readback_size),
			      width, height, iterations, words, texture_side, region_test ? i * region_pitch : 0);
	vkUnmapMemory(device, readback.memory);
	for (uint32_t index = 0; index < sample_frames; index++) {
		uint64_t ticks = (timestamps[2 * index + 1] - timestamps[2 * index]) & mask;
		if (!ticks)
			fail("GPU timestamps did not advance");
		if (sync_probe)
			printf("sync,%u,%u,%s,%u,%.3f\n", width, height,
			       grouped ? "grouped" : color_scope ? "color" : "broad",
			       index + 1, ticks * period / draws_per_sample);
		else if (traffic)
			printf("traffic,%u,%u,%u,%u,%u,%u,%.3f\n", width, height, iterations,
			       words * (uint32_t)sizeof(uint32_t), texture_side, index + 1, ticks * period);
		else
			printf("sample,%u,%u,%u,%u,%.3f\n", width, height, iterations, index + 1, ticks * period);
	}
	printf("PASS: %" PRIu64 " pixels match the CPU reference\n", (uint64_t)width * height * region_count);

	if (submit_probe) {
		enum { batch_size = 8, max_unused = 512, repeats = 128 };
		const char *unused_text = getenv("XELP_UNUSED_ALLOCATIONS");
		uint32_t unused_count = unused_text ? number(unused_text, max_unused) : 0;
		struct host_buffer unused[max_unused];
		for (uint32_t i = 0; i < unused_count; i++)
			unused[i] = create_host_buffer(physical, device, 4096, VK_BUFFER_USAGE_TRANSFER_DST_BIT);

		VkCommandBuffer buffers[batch_size];
		cmd_info.commandBufferCount = batch_size;
		CHECK(vkAllocateCommandBuffers(device, &cmd_info, buffers));
		begin.flags = 0;
		for (uint32_t i = 0; i < batch_size; i++) {
			VkCommandBuffer draw = buffers[i];
			CHECK(vkBeginCommandBuffer(draw, &begin));
			image_barrier(draw, target.image, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
				      VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
				      VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT,
				      VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT,
				      VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT,
				      VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT);
			vkCmdBeginRendering(draw, &rendering);
			vkCmdBindPipeline(draw, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline);
			vkCmdBindDescriptorSets(draw, VK_PIPELINE_BIND_POINT_GRAPHICS, layout,
						0, 1, &descriptors, 0, NULL);
			uint32_t draw_push[] = {iterations + (i + 1 == batch_size), push_data[1]};
			vkCmdPushConstants(draw, layout, VK_SHADER_STAGE_FRAGMENT_BIT, 0, push.size, draw_push);
			vkCmdDraw(draw, 3, 1, 0, 0);
			vkCmdEndRendering(draw);
			CHECK(vkEndCommandBuffer(draw));
		}
		for (uint32_t i = 0; i < repeats + 16; i++) {
			bool batch = (i % 2) != 0;
			uint32_t per_submit = batch ? batch_size : 1;
			CHECK(vkResetFences(device, 1, &fence));
			uint64_t start = monotonic_ns();
			uint64_t cpu = clock_ns(CLOCK_THREAD_CPUTIME_ID);
			submit.commandBufferCount = per_submit;
			for (uint32_t j = 0; j < batch_size; j += per_submit) {
				submit.pCommandBuffers = &buffers[j];
				CHECK(vkQueueSubmit(queue, 1, &submit, j + per_submit == batch_size ? fence : VK_NULL_HANDLE));
			}
			uint64_t cpu_elapsed = clock_ns(CLOCK_THREAD_CPUTIME_ID) - cpu;
			uint64_t wall = monotonic_ns() - start;
			CHECK(vkWaitForFences(device, 1, &fence, VK_TRUE, UINT64_C(2000000000)));
			if (i >= 16)
				printf("submit,%u,%u,%u,%" PRIu64 ",%" PRIu64 ",%" PRIu64 "\n",
				       unused_count, per_submit, i - 16, cpu_elapsed, wall, monotonic_ns() - start);
		}

		CHECK(vkResetCommandBuffer(command, 0));
		CHECK(vkBeginCommandBuffer(command, &begin));
		image_barrier(command, target.image, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
			      VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
			      VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT, VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT,
			      VK_PIPELINE_STAGE_2_COPY_BIT, VK_ACCESS_2_TRANSFER_READ_BIT);
		const VkBufferImageCopy final_copy = {
			.imageSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1},
			.imageExtent = {width, height, 1},
		};
		vkCmdCopyImageToBuffer(command, target.image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
				       readback.buffer, 1, &final_copy);
		vkCmdPipelineBarrier2(command, &host_dep);
		CHECK(vkEndCommandBuffer(command));
		submit.commandBufferCount = 1;
		submit.pCommandBuffers = &command;
		CHECK(vkResetFences(device, 1, &fence));
		CHECK(vkQueueSubmit(queue, 1, &submit, fence));
		CHECK(vkWaitForFences(device, 1, &fence, VK_TRUE, UINT64_C(2000000000)));
		CHECK(vkMapMemory(device, readback.memory, 0, readback_size, 0, &mapped));
		verify_pixels(mapped, width, height, iterations + 1, words, texture_side, 0);
		vkUnmapMemory(device, readback.memory);
		printf("PASS: final submitted draw matches the CPU reference\n");
		for (uint32_t i = 0; i < unused_count; i++)
			destroy_buffer(device, unused[i]);
	}

	if (counter_workload) {
		enum { draws_per_submit = 16 };
		CHECK(vkResetCommandPool(device, pool, 0));
		begin.flags = 0;
		CHECK(vkBeginCommandBuffer(command, &begin));
		vkCmdBindPipeline(command, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline);
		vkCmdBindDescriptorSets(command, VK_PIPELINE_BIND_POINT_GRAPHICS, layout,
					0, 1, &descriptors, 0, NULL);
		vkCmdPushConstants(command, layout, VK_SHADER_STAGE_FRAGMENT_BIT, 0,
				   push.size, push_data);
		for (unsigned i = 0; i < draws_per_submit; i++) {
			image_barrier(command, target.image, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
				      VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
				      VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT,
				      VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT,
				      VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT,
				      VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT);
			vkCmdBeginRendering(command, &rendering);
			vkCmdDraw(command, 3, 1, 0, 0);
			vkCmdEndRendering(command);
		}
		CHECK(vkEndCommandBuffer(command));
		uint64_t start = monotonic_ns();
		uint64_t end;
		uint32_t submits = 0;
		do {
			CHECK(vkResetFences(device, 1, &fence));
			CHECK(vkQueueSubmit(queue, 1, &submit, fence));
			CHECK(vkWaitForFences(device, 1, &fence, VK_TRUE, UINT64_C(2000000000)));
			submits++;
			end = monotonic_ns();
		} while (end - start < UINT64_C(2000000000));
		printf("window,%" PRIu64 ",%" PRIu64 ",%u\n", start, end, submits * draws_per_submit);
	}

	vkDestroyFence(device, fence, NULL);
	vkDestroyQueryPool(device, query, NULL);
	vkDestroyCommandPool(device, pool, NULL);
	vkDestroyPipeline(device, pipeline, NULL);
	for (size_t i = 0; i < sizeof(stages) / sizeof(stages[0]); i++)
		vkDestroyShaderModule(device, stages[i].module, NULL);
	vkDestroyPipelineLayout(device, layout, NULL);
	destroy_buffer(device, readback);
	for (uint32_t i = 0; i < target_count; i++)
		destroy_image(device, targets[i]);
	if (traffic) {
		vkDestroyDescriptorPool(device, descriptor_pool, NULL);
		vkDestroyDescriptorSetLayout(device, descriptor_layout, NULL);
		vkDestroySampler(device, sampler, NULL);
		destroy_buffer(device, upload);
		destroy_image(device, texture);
	}
	vkDestroyDevice(device, NULL);
	vkDestroyInstance(instance, NULL);
	return EXIT_SUCCESS;
}
